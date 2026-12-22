const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;
const builtin = @import("builtin");

const atoms = @import("atom");
const elf_relocatable = @import("elf_relocatable");
const ir = @import("ir");
const memory = @import("memory");
const objects = @import("objects");

const Session = @import("Session.zig");
const x86 = @import("x86.zig");

pub const native = builtin.os.tag == .linux and builtin.cpu.arch == .x86_64;

test "constant rows with byte slices iterate at runtime and comptime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const Row = struct { weight: u64, text: []const u8 };
        \\const rows = [_]Row{ .{ .weight = 3, .text = "" }, .{ .text = "ab", .weight = 7 } };
        \\fn sum() u64 {
        \\    var n: u64 = 0;
        \\    for (rows) |row| {
        \\        n += row.weight * row.text.len;
        \\        for (row.text) |byte| n += byte;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u64 { return sum() + (comptime sum()); }
    , "start", 418);
}

test "copying a partially initialized field before overwriting it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const R = struct { x: u64, y: u64 };
        \\fn copy(r: *R) R { return .{ .x = r.x, .y = r.y }; }
        \\fn run() u64 {
        \\    var a = R{ .x = undefined, .y = 7 };
        \\    var b = copy(&a);
    ;
    const suffix =
        \\    return b.x + b.y;
        \\}
        \\export fn start() u64 { return comptime run(); }
    ;
    try checkSource(&s, prefix ++ " b.x = 11;" ++ suffix, "start", 18);
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ " b.y = 11;" ++ suffix, "start"));
}

test "compile logs distinguish undefined overflow lanes from the Debug fill byte" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("tmp.zig", null);
    try testing.expectError(error.ComptimeError, s.supply(
        \\comptime {
        \\    const a: @Vector(4, u8) = .{ 170, undefined, 250, 0 };
        \\    const b: @Vector(4, u8) = .{ 0, 2, 7, undefined };
        \\    @compileLog(@addWithOverflow(a, b));
        \\}
    ));
    try testing.expectEqualStrings("@as(struct { @Vector(4, u8), @Vector(4, u1) }, .{ .{ 170, undefined, 1, undefined }, .{ 0, undefined, 1, undefined } })\n", s.diagnostic.?.compile_log);
}

test "compile logs collapse fully undefined and runtime vectors inside tuples" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("tmp.zig", null);
    try testing.expectError(error.ComptimeError, s.supply(
        \\export fn show(x: u8) void {
        \\    const a: @Vector(2, u8) = .{ 170, undefined };
        \\    const b: @Vector(2, u8) = .{ undefined, undefined };
        \\    const c: @Vector(2, u8) = .{ 1, x };
        \\    @compileLog(a, b, c);
        \\    @compileLog(@addWithOverflow(a, b));
        \\    @compileLog(@addWithOverflow(c, a));
        \\    @compileLog(@addWithOverflow(x, 1));
        \\}
    ));
    try testing.expectEqualStrings(
        \\@as(@Vector(2, u8), .{ 170, undefined }), @as(@Vector(2, u8), undefined), @as(@Vector(2, u8), [runtime value])
        \\@as(struct { @Vector(2, u8), @Vector(2, u1) }, undefined)
        \\@as(struct { @Vector(2, u8), @Vector(2, u1) }, [runtime value])
        \\@as(struct { u8, u1 }, [runtime value])
        \\
    , s.diagnostic.?.compile_log);
}

test "compile logs group repeated generic instantiations and preserve iterations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("tmp.zig", null);
    try testing.expectError(error.ComptimeError, s.supply(
        \\export fn entry() void { inner(2); inner(1); inner(2); }
        \\fn inner(comptime n: usize) void {
        \\    comptime var i = 0;
        \\    inline while (i < n) : (i += 1) {
        \\        @compileLog("step", i);
        \\    }
        \\}
    ));
    var text: Io.Writer.Allocating = .init(testing.allocator);
    defer text.deinit();
    try s.diagnostic.?.write(&text.writer);
    try testing.expectEqualStrings(
        \\tmp.zig:5:9: error: found compile log statement
        \\tmp.zig:5:9: note: also here
        \\
        \\Compile Log Output:
        \\@as(*const [4:0]u8, "step"), @as(comptime_int, 0)
        \\@as(*const [4:0]u8, "step"), @as(comptime_int, 1)
        \\@as(*const [4:0]u8, "step"), @as(comptime_int, 0)
        \\
    , text.written());
}

test "compile logs deduplicate type calls by argument across exports" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("tmp.zig", null);
    try testing.expectError(error.ComptimeError, s.supply(
        \\fn log(comptime T: type) type { @compileLog(@typeName(T)); return T; }
        \\export fn first() void { _ = log(i32); _ = @typeName(log(i32)); }
        \\export fn second() void { _ = log(i32); _ = log(u8); }
    ));
    try testing.expectEqualStrings("@as(*const [3:0]u8, \"i32\")\n@as(*const [2:0]u8, \"u8\")\n", s.diagnostic.?.compile_log);
}

test "compile logs distinguish folded aggregate arguments from runtime parameters" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("sample.zig", null);
    try testing.expectError(error.ComptimeError, s.supply(
        \\const U = union(enum(u32)) { n: i32 = 3 };
        \\const E = enum(i8) { red, blue = -3 };
        \\fn show(x: U) void { @compileLog(x); }
        \\fn describe(text: []const u8, tag: E) void { @compileLog(text, tag); }
        \\export fn go() void {
        \\    comptime show(U{ .n = -7 });
        \\    comptime describe("hey", .blue);
        \\    _ = &show;
        \\    _ = &describe;
        \\}
    ));
    try testing.expectEqualStrings(
        \\@as(sample.U, .{ .n = -7 })
        \\@as([]const u8, "hey"[0..3]), @as(sample.E, .blue)
        \\@as(sample.U, [runtime value])
        \\@as([]const u8, [runtime value]), @as(sample.E, [runtime value])
        \\
    , s.diagnostic.?.compile_log);
}

test "compile logs resolve sparse tags and erased function addresses through bindings" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("sample.zig", null);
    try testing.expectError(error.ComptimeError, s.supply(
        \\const E = enum(u8) { red, blue = 7 };
        \\export fn go() void {
        \\    const ptr = @as(*const anyopaque, @ptrCast(&go));
        \\    @compileLog(E.blue, .red, ptr);
        \\    @compileError("broken");
        \\}
    ));
    try testing.expectEqualStrings("broken", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings(
        \\@as(sample.E, .blue), @as(@EnumLiteral(), .red), @as(*const anyopaque, @as(*const anyopaque, @ptrCast(&sample.go)))
        \\
    , s.diagnostic.?.compile_log);
}

test "compile logs accompany a later compile error without replacing it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("tmp.zig", null);
    try testing.expectError(error.ComptimeError, s.supply(
        \\comptime {
        \\    const a: i16 = undefined;
        \\    const b: u16 = @bitCast(a);
        \\    @compileLog(a +% 1, b, @as(i8, -2) -| 3);
        \\    @compileError("broken");
        \\}
    ));
    try testing.expectEqualStrings("broken", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("@as(i16, undefined), @as(u16, undefined), @as(i8, -5)\n", s.diagnostic.?.compile_log);
}

pub inline fn repeat(comptime text: []const u8, comptime n: usize) []const u8 {
    return comptime if (n == 0) "" else if (n % 2 == 0) repeat(text ++ text, n / 2) else text ++ repeat(text, n - 1);
}

test {
    _ = @import("asm_tests.zig");
    _ = @import("atomic_tests.zig");
    _ = @import("conditional_assignment_tests.zig");
    _ = @import("global_tests.zig");
    _ = @import("memcpy_tests.zig");
    _ = @import("memset_tests.zig");
    _ = @import("pointer_tests.zig");
    _ = @import("subscript_tests.zig");
    _ = @import("string_tests.zig");
    _ = @import("switch_tests.zig");
}

// The simulations replay thousands of allocations. Keep Debug's ownership
// and leak checks without collecting a stack trace per allocation.
pub fn simulationHeap() std.heap.SafeAllocator {
    return .init(std.heap.smp_allocator, .{ .stack_trace_frames = 0 });
}

pub fn execute(image: []const u8, expected: std.process.Child.Term) !void {
    try executeOutput(image, expected, null);
}

pub fn executeOutput(image: []const u8, expected: std.process.Child.Term, output: ?[]const u8) !void {
    return executeEnv(image, expected, output, null);
}

pub fn executeEnv(image: []const u8, expected: std.process.Child.Term, output: ?[]const u8, env: ?*const std.process.Environ.Map) !void {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
    const result = try std.process.run(gpa, testing.io, .{ .argv = &.{"./app"}, .cwd = .{ .dir = tmp.dir }, .environ_map = env });
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    try testing.expectEqual(expected, result.term);
    if (output) |bytes| try testing.expectEqualStrings(bytes, result.stdout);
}

pub fn compareFresh(allocator: Allocator, source: [:0]const u8, entry: []const u8, actual: []const u8) !void {
    var clean = Session.init(allocator);
    defer clean.deinit();
    const image = try clean.compile(source, entry);
    defer allocator.free(image);
    try testing.expectEqualSlices(u8, image, actual);
}

/// Zig accepts some edits whose execution could read expired storage.
/// Compare the edited and clean images without executing either one.
pub fn checkCompileOnly(s: *Session, source: [:0]const u8, entry: []const u8) !void {
    const image = try s.compile(source, entry);
    defer s.gpa.free(image);
    try compareFresh(s.gpa, source, entry, image);
}

pub const Outcome = error{ Overflow, OutOfRange, OutOfBounds, ReachedUnreachable, UnexpectedRemainder, DivisionByZero, Uninitialized }!u64;

pub fn checkSource(s: *Session, source: [:0]const u8, entry: []const u8, expected: Outcome) !void {
    try checkFiles(s, &.{.{ .path = "root.zig", .bytes = source }}, entry, expected);
}

/// Borrow a fresh attempt's ready bodies before codegen. Replay with the
/// same memory, without resetting it while static data is bound.
pub fn prepareGraph(fresh: *Session, entry: []const u8, mem: *memory.Memory) !ir.Program.Replay {
    const arena = fresh.state.building.arena.allocator();
    const units = &fresh.state.building.units;
    const data = &fresh.state.building.data;
    const addresses = try arena.alloc(u64, data.count());
    // Lay out all objects before resolving forward references. Only the
    // allocation cursor is temporary; input seals the relocated copy.
    var layout = mem.*;
    for (data.values(), addresses) |atom, *address| {
        try atom.validate();
        address.* = try layout.alloc(atom.size(), atom.alignment);
    }
    for (data.values(), addresses) |atom, address| {
        var bytes = atom.bytes;
        if (atom.pointers.len != 0) {
            const copy = try arena.dupe(u8, bytes);
            for (atom.pointers) |p| {
                if (p.encoding == .pc32 or p.weak_addend != null) return error.UnsupportedData;
                const value = if (units.getIndex(p.target)) |index| blk: {
                    if (p.target_offset != 0) return error.UnsupportedData;
                    break :blk ir.Program.functionToken(@intCast(index));
                } else blk: {
                    const index = data.getIndex(p.target) orelse return error.MissingSymbol;
                    if (p.encoding == .callback64) return error.WrongSymbolKind;
                    if (p.target_offset > data.values()[index].size()) return error.InvalidAtom;
                    break :blk addresses[index] + p.target_offset;
                };
                std.mem.writeInt(u64, copy[p.offset..][0..8], value, .little);
            }
            bytes = copy;
        }
        if (atom.kind == .rodata) {
            _ = try mem.input(bytes, atom.alignment);
        } else {
            _ = try mem.alloc(atom.size(), atom.alignment);
            for (0..atom.size()) |i| try mem.store(address + i, 1, if (atom.kind == .bss) 0 else bytes[i]);
        }
    }
    const defs = try arena.alloc(ir.Program.Definition, units.count());
    for (units.values(), defs) |unit, *def| {
        const body = unit.state.ready.*;
        const calls = try arena.alloc(ir.Program.Target, unit.relocations.len);
        // A .data slot counts all preceding relocations, including calls.
        const slots = try arena.alloc(u64, unit.relocations.len);
        var call_count: usize = 0;
        var n: usize = 0;
        for (body.values, 0..) |v, site| {
            const runtime: ?[]const u8 = switch (v.kind) {
                .float_unary => |u| u.op.libcall(v.width),
                .float_binary => |b| b.op.libcall(v.width),
                .mul_add => ir.mulAddSymbol(v.width),
                .extended_narrow => |op| op.libcall(v.width),
                inline .extended_binary, .extended_unary, .extended_mul_add, .extended_cast, .extended_widen => |op| op.libcall(),
                .divmod => "__udivmodti4",
                .word_math => "__bs_word_math",
                else => null,
            };
            if (runtime) |name| {
                if (n == unit.relocations.len or unit.relocations[n].kind != .call or !std.mem.eql(u8, name, unit.relocations[n].target)) return error.RelocationMismatch;
                n += 1;
                continue;
            }
            if (v.kind != .call and v.kind != .data and v.kind != .tls_address) continue;
            if (v.kind == .call and v.kind.call.target != null) continue;
            if (n == unit.relocations.len) return error.RelocationMismatch;
            const rel = unit.relocations[n];
            switch (rel.kind) {
                .abs32s, .abs64 => return error.RelocationMismatch,
                .call => {
                    if (v.kind != .call) return error.CallMismatch;
                    calls[call_count] = .{ .site = @intCast(site), .function = @intCast(units.getIndex(rel.target) orelse return error.MissingCallee) };
                    call_count += 1;
                },
                .code_address => {
                    if (v.kind != .data or v.kind.data != n) return error.DataMismatch;
                    // Graph-local identities, outside the simulator's low memory.
                    const index = units.getIndex(rel.target) orelse return error.MissingCallee;
                    slots[n] = ir.Program.functionToken(@intCast(index));
                },
                .data, .tpoff32 => {
                    const tls = rel.kind == .tpoff32;
                    if (tls) {
                        if (v.kind != .tls_address or v.kind.tls_address != n) return error.DataMismatch;
                    } else if (v.kind != .data or v.kind.data != n) return error.DataMismatch;
                    const index = data.getIndex(rel.target) orelse return error.MissingData;
                    if (data.values()[index].is_tls != tls) return error.DataMismatch;
                    slots[n] = addresses[index] + rel.target_offset;
                },
            }
            n += 1;
        }
        try testing.expectEqual(unit.relocations.len, n);
        def.* = .{ .body = body, .calls = calls[0..call_count], .data = slots };
    }
    const graph: ir.Program = .{ .functions = defs };
    return graph.prepareReplay(@intCast(units.getIndex(entry) orelse return error.MissingEntry));
}

test "graph relocates forward data pointers separately from function tokens" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin("export fn start() u8 { return 0; }", "start");
    const snap = &s.state.building;
    const arena = snap.arena.allocator();
    var refs = [_]atoms.Pointer{
        .{ .offset = 0, .target = "start", .encoding = .callback64, .target_offset = 0 },
        .{ .offset = 8, .target = "bytes", .encoding = .abs64, .target_offset = 2 },
    };
    try snap.data.put(arena, "ops", .initialized("ops", .rodata, "................", 8, &refs));
    try snap.data.put(arena, "bytes", .rodata("bytes", "abc", 32));
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    _ = try prepareGraph(&s, "start", &mem);
    try testing.expectEqual(ir.Program.functionToken(0), try mem.load(mem.base, 8));
    try testing.expectEqual('c', try mem.load(try mem.load(mem.base + 8, 8), 1));
    try testing.expectEqualStrings("................", snap.data.values()[0].bytes);
    mem.reset();
    refs[0].target = "bytes";
    try testing.expectError(error.WrongSymbolKind, prepareGraph(&s, "start", &mem));
}

pub fn checkFiles(s: *Session, files: []const Session.Source, entry: []const u8, expected: Outcome) !void {
    const image = try s.compileFiles(files, entry);
    defer s.gpa.free(image);
    try checkTargetImage(s, files, entry, expected, image);
}

pub fn checkImage(files: []const Session.Source, entry: []const u8, expected: Outcome, image: []const u8) !void {
    try checkTargetImage(null, files, entry, expected, image);
}

// The committed files outlive fresh. Share only immutable syntax, checking
// each independent request against the fixture, including raw embed reads.
fn beginFresh(fresh: *Session, target: *const Session, files: []const Session.Source, entry: []const u8) !void {
    var next: ?[]const u8 = try fresh.request("root.zig", entry);
    while (next) |path| {
        const bytes = for (files) |file| {
            if (std.mem.eql(u8, path, file.path)) break file.bytes;
        } else return error.MissingFile;
        if (fresh.wantsBytes()) {
            next = try fresh.supply(bytes);
            continue;
        }
        const file = target.committed.?.files.by_path.get(path) orelse return error.MissingFile;
        const program = &file.program;
        try testing.expectEqualStrings(bytes, program.tree.source);
        next = try fresh.supplySyntax(&.{ .tree = program.tree, .zir = program.zir });
    }
}

// Reused units retain machine code, not IR. Execute the clean graph before
// codegen and require the incremental build to produce that exact image.
fn checkTargetImage(target: ?*const Session, files: []const Session.Source, entry: []const u8, expected: Outcome, image: []const u8) !void {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var fresh = Session.init(heap.allocator());
    defer fresh.deinit();
    if (target) |s| {
        fresh.abi = s.abi;
        fresh.cpu = s.cpu;
        fresh.single_threaded = s.single_threaded;
        fresh.link_libc = s.link_libc;
        fresh.pie = s.pie;
        fresh.linux_range = s.linux_range;
        fresh.glibc = s.glibc;
        try beginFresh(&fresh, s, files, entry);
    } else try fresh.beginFiles(files, entry);
    // Mutually recursive functions can now take a frame on both edges.
    var frames: [16]ir.Frame = undefined;
    var scratch: [512]u64 = undefined;
    // Replay retains every call's storage, including batched multiword operands.
    var cells: [4096]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try prepareGraph(&fresh, entry, &mem);
    const actual = graph.execute(&.{}, &frames, &scratch, .{ .blocks = 128 }, &mem);
    if (expected) |value| try testing.expectEqual(value, try actual) else |err| try testing.expectError(err, actual);
    try fresh.generate();
    const clean = try fresh.finish();
    defer fresh.gpa.free(clean);
    // Compare whole images in chunks. Only locate the first differing byte on failure.
    if (!std.mem.eql(u8, clean, image)) try testing.expectEqualSlices(u8, clean, image);
}

test "private calls return records into the caller's frame" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn get(v: u8) R { return .{ .n = v }; }
        \\export fn answer(v: u8) u8 { return get(v).n; }
        \\export fn main() u8 { return answer(37); }
    , "main", 37);
}

test "array assignment stores record call results once in source order" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try checkSource(&s,
        \\const Pair = struct { id: u8, value: u64 };
        \\var trace: u32 = 0;
        \\fn make(id: u8) Pair {
        \\    trace = trace * 10 + id;
        \\    return .{ .id = id, .value = @as(u64, id) * 10000000000 };
        \\}
        \\export fn start() u8 {
        \\    var pairs: [2]Pair = undefined;
        \\    pairs = .{ make(3), make(7) };
        \\    if (trace != 37) return 1;
        \\    if (pairs[0].id != 3 or pairs[0].value != 30000000000) return 2;
        \\    if (pairs[1].id != 7 or pairs[1].value != 70000000000) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "record byte views preserve aliases across private calls and layout edits" {
    const first = "const Buffer = struct { dst: []u8, src: []const u8, end: usize = 1 };\n";
    const second = "const Buffer = struct { src: []const u8, dst: []u8, end: usize = 2 };\n";
    const body =
        \\fn init(bytes: []u8) Buffer { return .{ .dst = bytes[1..], .src = bytes }; }
        \\fn copy(b: Buffer) Buffer { return b; }
        \\fn view(b: Buffer) []u8 { return b.dst; }
        \\export fn main() usize {
        \\    var a = [_]u8{ 7, 11, 13, 17 };
        \\    const b: Buffer = copy(init(&a));
        \\    const dst = view(b);
        \\    dst[b.end] = 31;
        \\    return b.src[2] + a[3] + b.src.len + b.dst.len;
        \\}
    ;
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try checkSource(&s, first ++ body, "main", 55);
    try checkSource(&s, second ++ body, "main", 51);
    const readonly = "const Buffer = struct { src: []const u8, dst: []const u8, end: usize = 2 };\n";
    try testing.expectError(error.TypeMismatch, s.begin(readonly ++ body, "main"));
    try checkSource(&s, first ++ body, "main", 55);
    if (native) {
        const image = try s.compile(first ++ body, "main");
        defer s.gpa.free(image);
        try execute(image, .{ .exited = 55 });
    }
}

test "record byte views let a method write the caller's buffer" {
    const source =
        \\const Buffer = struct {
        \\    bytes: []u8,
        \\    end: usize = 0,
        \\    fn put(self: *@This(), byte: u8) void {
        \\        self.bytes[self.end] = byte;
        \\        self.end += 1;
        \\    }
        \\};
        \\fn init(bytes: []u8) Buffer { return .{ .bytes = bytes }; }
        \\export fn main() usize {
        \\    var a = [_]u8{ 3, 5, 7, 9 };
        \\    const original = init(a[1..3]);
        \\    var b: Buffer = original;
        \\    var c = original;
        \\    c.put(13);
        \\    if (original.bytes[0] != 13) return 1;
        \\    b.put(11);
        \\    b.put(17);
        \\    if (original.end != 0 or c.end != 1) return 2;
        \\    return a[0] + a[1] + a[2] + a[3] + b.end;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s, source, "main", 42);
    if (native) {
        const image = try s.compile(source, "main");
        defer s.gpa.free(image);
        try execute(image, .{ .exited = 42 });
    }
}

test "record arguments snapshot owned fields and keep slice and pointer aliases" {
    const source =
        \\const R = struct {
        \\    n: u8, data: [2]u8, view: []u8,
        \\    fn change(self: *@This()) u8 {
        \\        self.n = 37;
        \\        self.data[1] = 23;
        \\        self.view[0] = 43;
        \\        return 2;
        \\    }
        \\    fn value(self: @This(), x: u8) u8 { return self.n + x; }
        \\    fn borrow(self: *const @This(), x: u8) u8 { return self.n + x; }
        \\};
        \\fn read(r: R, x: u8) u8 { return r.n + r.data[1] + r.view[0] + x; }
        \\fn write(dst: []u8, r: R) u8 { dst[1] = 47; return r.data[1]; }
        \\export fn main() u8 {
        \\    var a = [_]u8{5, 17};
        \\    var r = R{ .n = 7, .data = .{11, 13}, .view = &a };
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s, source ++ "return read(r, r.change()); }", "main", 65);
    try checkSource(&s, source ++ "return r.value(r.change()); }", "main", 9);
    try checkSource(&s, source ++ "return r.borrow(r.change()); }", "main", 39);
    try checkSource(&s, source ++ "return write(&r.data, r); }", "main", 13);
}

test "a record result preserves the byte views written by a setter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const R = struct { a: []u8, b: []const u8 };
        \\fn validate(r: *R, seen: *[2]u8) !void {
        \\    if (seen[0] == 0) return error.Bad;
    ;
    const body =
        \\}
        \\fn fill(x: []u8) !R {
        \\    var r: R = undefined;
        \\    r.a = x;
        \\    r.b = "str";
        \\    var seen = [_]u8{ 1, 0 };
        \\    try validate(&r, &seen);
        \\    return r;
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 1, 2 };
        \\    const r = fill(&buf) catch return 1;
        \\    r.a[0] = 42;
        \\    if (r.b.len != 6) return 2;
        \\    return buf[0];
        \\}
    ;
    const safe = prefix ++ "if (seen[1] == 0) r.b = \"backup\";" ++ body;
    try checkSource(&s, safe, "start", 42);
    try checkCompileOnly(&s, prefix ++ "r.b = seen;" ++ body, "start");
    try checkCompileOnly(&s, prefix ++ "r.a = seen;" ++ body, "start");
    try checkSource(&s, safe, "start", 42);
}

test "record byte views allow local backing and reject const writes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const R = struct { buf: []const u8 }; fn view(r: R) []const u8 { return r.buf; } ";
    const local = "var a = [_]u8{1}; a[0] = 3; ";
    try checkCompileOnly(&s, prefix ++ "fn bad() R { " ++ local ++ "return .{ .buf = &a }; } export fn main() u8 { return bad().buf[0]; }", "main");
    try checkCompileOnly(&s, prefix ++ "fn bad() []const u8 { " ++ local ++ "return view(.{ .buf = &a }); } export fn main() u8 { return bad()[0]; }", "main");
    const wrap = "fn wrap(bytes: []const u8) R { return .{ .buf = bytes }; } ";
    const copy = "fn copy(r: R) R { return r; } ";
    try checkCompileOnly(&s, prefix ++ copy ++ "fn bad() R { " ++ local ++ "const r = R{ .buf = &a }; return copy(r); } export fn main() u8 { return bad().buf[0]; }", "main");
    try checkCompileOnly(&s, prefix ++ wrap ++ "fn bad() R { " ++ local ++ "const r: R = wrap(&a); return r; } export fn main() u8 { return bad().buf[0]; }", "main");
    try checkCompileOnly(&s, prefix ++ wrap ++ "fn bad() []const u8 { " ++ local ++ "return wrap(&a).buf; } export fn main() u8 { return bad()[0]; }", "main");
    try checkSource(&s, prefix ++ wrap ++ "fn safe() []const u8 { return wrap(\"abc\").buf; } export fn main() u8 { return safe()[1]; }", "main", 'b');
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "export fn main() u8 { const r = R{ .buf = \"abc\" }; r.buf[0] = 1; return 0; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin("const R = struct { buf: []u8 }; export fn main() u8 { const r = R{ .buf = \"abc\" }; return r.buf[0]; }", "main"));
}

test "recursive record results survive sibling calls, forwarding and layout edits" {
    const auto = "const R = struct { tag: u8, n: u64, k: u16 = 11 };\n";
    const reordered = "const R = extern struct { tag: u8, n: u64, k: u16 = 11 };\n";
    const body =
        \\fn get(v: u8) R {
        \\    if (v == 0) return .{ .n = 4294967301, .tag = 2 };
        \\    const prev = get(v - 1);
        \\    return .{ .tag = prev.tag + 3, .k = prev.k + 7, .n = prev.n + 13 };
        \\}
        \\fn forward(v: u8) R { return get(v); }
        \\fn identity(r: R) R { return r; }
        \\export fn main() u64 {
        \\    const a: R = forward(2);
        \\    const b = identity(get(1));
        \\    return a.n - 4294967296 + a.tag + a.k + b.tag + b.k;
        \\}
    ;
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_][:0]const u8{ auto ++ body, reordered ++ body, reordered ++ body, auto ++ body }, [_]usize{ 0, 0, 4, 0 }) |source, reused| {
        try checkSource(&s, source, "main", 87);
        try testing.expectEqual(reused, s.committed.?.reused);
    }
    if (native) {
        const image = try s.compile(auto ++ body, "main");
        defer s.gpa.free(image);
        try execute(image, .{ .exited = 87 });
    }
}

test "record returns require nominal identity and private linkage" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const types = "const R = struct { n: u8 }; const S = struct { n: u8 }; ";
    const caller = "fn wrap() R { return get(); } export fn main() u8 { return wrap().n; }";
    try checkSource(&s, "const R = struct { n: u8 = 17 }; fn get() R { return .{}; }" ++ caller, "main", 17);
    try checkSource(&s, types ++ "fn get() R { return R{ .n = 9 }; }" ++ caller, "main", 9);
    try testing.expectError(error.TypeMismatch, s.compile(types ++ "fn get() S { return S{ .n = 9 }; }" ++ caller, "main"));
    try testing.expectError(error.UnsupportedSignature, s.compile(types ++ "export fn get() R { return .{ .n = 9 }; }" ++ caller, "main"));
    try testing.expectError(error.UnsupportedSignature, s.compile(types ++ "extern fn get() R;" ++ caller, "main"));
}

test "record fields, methods and slice strides survive independent layout and body edits" {
    const first = "const Point = struct { x: u8, y: u32, ";
    const resized = "const Point = struct { x: u64, y: u32, ";
    const add = "fn score(self: Point, k: u64) u64 { return self.x + self.y * k; } };\n";
    const sub = "fn score(self: Point, k: u64) u64 { return self.y * k - self.x; } };\n";
    const body =
        \\fn fold(points: []const Point, scale: u64) u64 {
        \\    var n: u64 = 0;
        \\    for (points) |point| n += point.score(scale);
        \\    return n;
        \\}
        \\export fn main() u64 {
        \\    const a = [_]Point{ .{ .y = 9, .x = 3 }, .{ .x = 5, .y = 8 } };
        \\    return fold(&a, 2);
        \\}
    ;
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const cases = [_]struct { [:0]const u8, u8, usize }{
        .{ first ++ add ++ body, 42, 0 },
        .{ first ++ sub ++ body, 26, 2 },
        .{ resized ++ sub ++ body, 26, 0 },
        .{ resized ++ add ++ body, 42, 2 },
        .{ first ++ add ++ body, 42, 0 },
    };
    for (cases, 0..) |case, i| {
        const source, const result, const reused = case;
        const files = [_]Session.Source{.{ .path = "root.zig", .bytes = source }};
        const image = try s.compileFiles(&files, "main");
        defer s.gpa.free(image);
        try testing.expectEqual(reused, s.committed.?.reused);
        try checkImage(&files, "main", result, image);
        // Exercise the resized record ABI with reused callers.
        if (native and i == 3) try execute(image, .{ .exited = result });
    }
}

test "one read-only array feeds indexing, iteration and slices across revisions" {
    const auto = "const Row = struct { x: u8, y: u32 };\n";
    const external = "const Row = extern struct { x: u8, y: u32 };\n";
    const first = "const rows = [_]Row{ .{ .y = 5, .x = 2 }, .{ .x = 7, .y = 13 } };\n";
    const edited = "const rows = [_]Row{ .{ .y = 5, .x = 2 }, .{ .x = 9, .y = 17 } };\n";
    const short = "const rows = [_]Row{ .{ .y = 5, .x = 2 } };\n";
    const body =
        \\fn total() u32 {
        \\    var n: u32 = 0;
        \\    for (rows) |row| n += row.x;
        \\    return n;
        \\}
        \\fn tail(xs: []const Row) u32 {
        \\    var n: u32 = 0;
        \\    for (xs) |row| n += row.y;
        \\    return n;
        \\}
        \\export fn main() u32 { return total() + rows[0].y + tail(rows[1..]); }
    ;
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const cases = [_]struct { [:0]const u8, u8, usize }{
        .{ auto ++ first ++ body, 27, 0 },
        .{ auto ++ edited ++ body, 33, 3 },
        .{ external ++ edited ++ body, 33, 0 },
        .{ external ++ short ++ body, 7, 1 },
    };
    for (cases, 0..) |case, i| {
        const source, const result, const reused = case;
        const files = [_]Session.Source{.{ .path = "root.zig", .bytes = source }};
        const image = try s.compileFiles(&files, "main");
        defer s.gpa.free(image);
        try testing.expectEqual(1, s.committed.?.data.count());
        try testing.expectEqual(reused, s.committed.?.reused);
        try checkImage(&files, "main", result, image);
        // Load the edited array through reused code on Linux.
        if (native and i == 1) try execute(image, .{ .exited = result });
    }
}

test "array lengths follow scalar edits and recover without replacing committed data" {
    const three = "const N: usize = 3;";
    const four = "const N: usize = 4;";
    const global = "const xs: [N]u8 = .{1, 2, 3}; export fn main() u8 { return xs[2]; }";
    const local = "export fn main() u8 { const xs: [N]u8 = .{1, 2, 3}; return xs[2]; }";
    const explicit = "export fn main() u8 { const xs = [N]u8{1, 2, 3}; return xs[2]; }";
    const layout = "const bytes = @sizeOf([N]u8); export fn main() u8 { const n = bytes; const xs: [n]u8 = .{1, 2, 3}; return xs[2]; }";
    inline for (.{ global, local, explicit, layout }) |body| {
        var heap = simulationHeap();
        defer assert(heap.deinit() == 0);
        const gpa = heap.allocator();
        var s = Session.init(gpa);
        defer s.deinit();
        const original = try s.compile(three ++ body, "main");
        defer gpa.free(original);
        try testing.expectError(error.ArrayLengthMismatch, s.compile(four ++ body, "main"));
        const recovered = try s.compile("const N: usize = 1 + 2;" ++ body, "main");
        defer gpa.free(recovered);
        try testing.expectEqualSlices(u8, original, recovered);
        try testing.expectEqual(1, s.committed.?.reused);
    }
}

test "a resized local array rebuilds only its consumer" {
    const body =
        \\fn size() usize {
        \\    var xs: [N]u8 = undefined;
        \\    xs[2] = 1;
        \\    return xs.len;
        \\}
        \\export fn main() usize { return size(); }
    ;
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const first = try s.compile("const N = 3;" ++ body, "main");
    defer gpa.free(first);
    try testing.expectError(error.IndexOutOfBounds, s.compile("const N = 2;" ++ body, "main"));
    const edit = "const N = 5;" ++ body;
    const resized = try s.compile(edit, "main");
    defer gpa.free(resized);
    try testing.expect(!std.mem.eql(u8, first, resized));
    try testing.expectEqual(1, s.committed.?.reused);
    try compareFresh(gpa, edit, "main", resized);
}

test "an invalid scalar edit cannot replace committed data and empty arrays remain borrowable" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn sum(values: []const u8) u8 {
        \\    var n: u8 = 0;
        \\    for (values) |x| n += x;
        \\    return n;
        \\}
        \\export fn main() u8 { return sum(&xs); }
    ;
    const good = "const xs = [_]u8{123};" ++ body;
    const original = try s.compile(good, "main");
    defer gpa.free(original);
    try testing.expectError(error.OutOfRange, s.compile("const xs = [_]u8{256};" ++ body, "main"));
    const again = try s.compile(good, "main");
    defer gpa.free(again);
    try testing.expectEqualSlices(u8, original, again);
    const empty = try s.compile("const xs = [_]u8{};" ++ body, "main");
    defer gpa.free(empty);
    if (native) try execute(empty, .{ .exited = 0 });
    try testing.expectError(error.IndexOutOfBounds, s.compile("const xs = [_]u8{}; export fn main() u8 { return xs[0]; }", "main"));
}

test "local and direct records retain distinct identities and replay their own defaults" {
    const body =
        \\fn local() u32 {
        \\    const S = struct { a: u32 = base };
        \\    _ = S{ .a = 1 };
        \\    const r = S{};
        \\    return r.a;
        \\}
        \\export fn main() u32 {
        \\    const r: extern struct { x: u8, y: u32 } = .{ .y = 7, .x = 3 };
        \\    return local() + r.x + r.y + @sizeOf(struct { a: u32 });
        \\}
    ;
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try checkSource(&s, "const base = 9;" ++ body, "main", 23);
    try checkSource(&s, "const base = 12;" ++ body, "main", 26);
    try testing.expectEqual(1, s.committed.?.reused);
    // The first record now has the old layout and default value, but no
    // dependency on base. Replaying local against it would miss this edit.
    const shifted = "fn other() u32 { const r = (struct { a: u32 = 12 }){}; return r.a; }";
    try checkSource(&s, shifted ++ "const base = 12;" ++ body, "main", 26);
    try testing.expectEqual(2, s.committed.?.reused);
    try checkSource(&s, shifted ++ "const base = 17;" ++ body, "main", 31);
    try testing.expectEqual(1, s.committed.?.reused);
    try checkSource(&s, "const base = 17;" ++ body, "main", 31);
    try testing.expectEqual(2, s.committed.?.reused);
    try checkSource(&s, shifted ++ "export fn main() u32 { return other(); }", "main", 12);
    try testing.expectError(error.TypeMismatch, s.compile(
        \\export fn main() u32 {
        \\    const A = struct { a: u32 };
        \\    const B = struct { a: u32 };
        \\    const r: A = B{ .a = 3 };
        \\    return r.a;
        \\}
    , "main"));
    try checkSource(&s,
        \\export fn main() u8 {
        \\    const @":1" = struct { a: u8 = @as(u8, 3) };
        \\    const B = struct { a: u8 = 5 };
        \\    const r = @":1"{};
        \\    const b = B{};
        \\    return r.a * 10 + b.a;
        \\}
    , "main", 35);
}

test "stack buffers append independently across capacity edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Mode = enum { raw, framed };
        \\const Buffer = struct {
        \\    bytes: [16]u8 = undefined,
        \\    used: usize = 0,
        \\    limit: ?usize = null,
        \\    mode: Mode = .framed,
        \\    fn append(self: *@This(), src: []const u8) void {
        \\        const end = self.used + src.len;
        \\        if (end > (self.limit orelse self.bytes.len)) return;
        \\        @memcpy(self.bytes[self.used..end], src);
        \\        self.used = end;
        \\    }
        \\    fn last(self: *const @This()) u8 {
        \\        if (self.mode == .raw) return self.bytes[0];
        \\        return self.bytes[self.used - 1];
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var a = Buffer{ .limit = capacity };
        \\    var b = Buffer{ .mode = .raw };
        \\    a.append("hi");
        \\    b.append("!?");
        \\    a.append("123");
        \\    a.append("w");
        \\    return a.last() + b.last();
        \\}
    ;
    try checkSource(&s, "const capacity = 5;" ++ body, "start", '3' + '!');
    try checkSource(&s, "const capacity = 2;" ++ body, "start", 'i' + '!');
    try testing.expectEqual(2, s.committed.?.reused);
    try checkSource(&s, "const capacity = 16;" ++ body, "start", 'w' + '!');
    try testing.expectEqual(2, s.committed.?.reused);
}

test "auto record layout matches Zig for optional integers and named tags" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ u8, u16, u32, usize }) |T| {
        const R = struct { fill: u8, width: ?T, alignment: enum { left, center, right } };
        try checkSource(&s, "const R = struct { fill: u8, width: ?" ++ @typeName(T) ++ ", alignment: Alignment };" ++
            \\const Alignment = enum { left, center, right };
            \\export fn start() usize {
            \\    return @sizeOf(R)*1000000 + @alignOf(R)*10000 + @offsetOf(R,"fill")*100 + @offsetOf(R,"alignment");
            \\}
        , "start", @sizeOf(R) * 1000000 + @alignOf(R) * 10000 + @offsetOf(R, "fill") * 100 + @offsetOf(R, "alignment"));
    }
}

test "private record calls replay optional and enum defaults across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const default_fill = ' ';
        \\fn score(o: Options) usize {
        \\    if (o.precision != null) return 99;
        \\    if (o.width == null) return o.fill + @as(usize, @backingInt(o.alignment));
        \\    return o.width.? + @as(usize, @backingInt(o.alignment));
        \\}
        \\export fn start() usize {
        \\    const opts = Options{};
        \\    return score(opts) + score(.{ .width = 0, .alignment = .center });
        \\}
    ;
    const revisions = [_]struct { width: []const u8, value: []const u8, alignment: []const u8, expected: usize, reused: usize }{
        .{ .width = "usize", .value = "null", .alignment = "right", .expected = 35, .reused = 0 },
        .{ .width = "usize", .value = "0", .alignment = "right", .expected = 3, .reused = 1 },
        .{ .width = "usize", .value = "7", .alignment = "left", .expected = 8, .reused = 1 },
        .{ .width = "u16", .value = "null", .alignment = "left", .expected = 33, .reused = 0 },
    };
    inline for (revisions) |rev| {
        const source = "const Alignment = enum { left, center, right }; const default_alignment = ." ++ rev.alignment ++ ";" ++
            "const Options = struct { precision: ?usize = null, width: ?" ++ rev.width ++ " = " ++ rev.value ++ ", alignment: Alignment = default_alignment, fill: u8 = default_fill };" ++ body;
        try checkSource(&s, source, "start", rev.expected);
        try testing.expectEqual(rev.reused, s.committed.?.reused);
    }
}

test "overrides recheck optional ranges and nominal enum types on replay" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const enums = "const E = enum { a, b }; const F = enum { a, b };";
    const body =
        \\export fn start() usize {
        \\    const r = R{ .n = 0, .tag = E.a };
        \\    return r.n.? + @as(usize, @backingInt(r.tag));
        \\}
    ;
    const valid = enums ++ "const R = struct { n: ?u8 = 255, tag: E = E.b };" ++ body;
    try checkSource(&s, valid, "start", 0);
    try testing.expectError(error.OutOfRange, s.compile(enums ++ "const R = struct { n: ?u8 = 256, tag: E = E.b };" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(enums ++ "const R = struct { n: ?u8 = 255, tag: F = F.b };" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(enums ++ "const R = struct { n: ?u8 = 255, tag: E = F.b };" ++ body, "start"));
    try checkSource(&s, valid, "start", 0);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "mixed record methods mutate only the returned copy across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const Row = struct { mark: u8 = 3, words: [2]";
    const rest =
        \\    width: ?usize = initial,
        \\    mode: Mode = .high,
        \\    fn bump(self: *@This()) void {
        \\        self.words[1] = 11;
        \\        self.mark += 1;
        \\        self.width = 9;
        \\        self.mode = .low;
        \\    }
        \\    fn score(self: *const @This()) usize {
        \\        return self.width.? + self.words[1] + self.mark + @backingInt(self.mode);
        \\    }
        \\};
        \\fn copy(r: Row) Row { return r; }
        \\export fn start() usize {
        \\    const a = Row{ .words = .{ 1, 7 } };
        \\    var b = copy(a);
        \\    b.bump();
        \\    return a.score() + 2 * b.score();
        \\}
    ;
    const body = prefix ++ "u16," ++ rest;
    const mode = "const Mode = enum { low, high };";
    try checkSource(&s, mode ++ "const initial = 5;" ++ body, "start", 64);
    try checkSource(&s, mode ++ "const initial = 0;" ++ body, "start", 59);
    try testing.expectEqual(3, s.committed.?.reused);
    const reordered = "const Mode = enum { high, low }; const initial = 0;";
    try checkSource(&s, reordered ++ body, "start", 60);
    // The size and alignment stay the same, but mark and mode move.
    try checkSource(&s, reordered ++ prefix ++ "u8," ++ rest, "start", 60);
    try testing.expectEqual(0, s.committed.?.reused);
    try checkSource(&s,
        \\const Row = struct { words: [2]u16 };
        \\fn leak() []const u16 {
        \\    const row = Row{ .words = .{ 1, 2 } };
        \\    return row.words[0..];
        \\}
        \\export fn start() usize { return leak().len; }
    , "start", 2);
}

test "record copies preserve high payload bits and recheck named tag numbering" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const R = struct { n: ?usize = null, tag: E = .b, small: ?i8 = -7 };
        \\fn copy(r: R) R { return r; }
        \\export fn start() usize {
        \\    const a = copy(.{});
        \\    const b = copy(.{ .n = 9223372036854775813, .tag = .a, .small = 0 });
        \\    if (a.n != null) return 99;
        \\    if (a.small.? != -7) return 98;
        \\    if (b.small.? != 0) return 97;
        \\    if (b.tag != .a) return 96;
        \\    return b.n.? - 9223372036854775808 + @as(usize, @backingInt(a.tag));
        \\}
    ;
    const first = "const E = enum { a, b };" ++ body;
    try checkSource(&s, first, "start", 6);
    try checkSource(&s, "const E = enum { b, a };" ++ body, "start", 5);
    try testing.expectError(error.MissingMember, s.compile("const E = enum { a, c };" ++ body, "start"));
    try checkSource(&s, first, "start", 6);
    if (native) {
        const image = try s.compile(first, "start");
        defer s.gpa.free(image);
        try execute(image, .{ .exited = 6 });
    }
}

test "@TypeOf record literals follow defaults across edits and rollback" {
    const body =
        \\fn read(c: C) u8 { return @field(@TypeOf(c){}, "limit"); }
        \\export fn main() u8 { return read(.{ .limit = 42 }); }
    ;
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try checkSource(&s, "const C = struct { limit: u8 = 17 };\n" ++ body, "main", 17);
    try testing.expectError(error.MissingMember, s.compile("const C = struct { limit: u8 };\n" ++ body, "main"));
    try checkSource(&s, "const C = struct { limit: u8 = 29 };\n" ++ body, "main", 29);
}

test "only omitted record fields depend on defaults across edits and rollback" {
    const body =
        \\fn explicit() u32 {
        \\    const r: R = .{ .y = 4, .x = 3 };
        \\    return r.x + r.y;
        \\}
        \\export fn main() u32 {
        \\    const a = R{};
        \\    const b: R = .{};
        \\    const c = R{ .x = 2 };
        \\    return a.x + b.y + c.x + c.y + explicit();
        \\}
    ;
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const revisions = [_]struct { base: u8, x: ?u16, reused: usize = 0 }{
        .{ .base = 8, .x = 11 },
        .{ .base = 8, .x = 19, .reused = 1 },
        .{ .base = 8, .x = null },
        .{ .base = 8, .x = 256 },
        .{ .base = 8, .x = 19, .reused = 2 },
        .{ .base = 5, .x = 19, .reused = 1 },
        .{ .base = 8, .x = 11, .reused = 1 },
    };
    for (revisions) |rev| {
        var buf: [512]u8 = undefined;
        var literal: [16]u8 = undefined;
        const default = if (rev.x) |x| try std.mem.print(&literal, " = {d}", .{x}) else "";
        const source = try std.mem.printSentinel(&buf, "const base = {d}; const R = struct {{ x: u8{s}, y: u16 = base + 1 }};\n{s}", .{ rev.base, default, body }, 0);
        const x = rev.x orelse {
            try testing.expectError(error.MissingMember, s.compile(source, "main"));
            continue;
        };
        if (x > 255) {
            try testing.expectError(error.OutOfRange, s.compile(source, "main"));
            continue;
        }
        const y = rev.base + 1;
        try checkSource(&s, source, "main", x + y + 2 + y + 3 + 4);
        try testing.expectEqual(rev.reused, s.committed.?.reused);
    }
}

test "undefined records check defaults when layout is needed" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix = "export fn main() u8 {\n    const S = struct { x: u32 = \"bad default\" };\n";
    try checkSource(&s, prefix ++ "    _ = S; return 0; }", "main", 0);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "    const v: S = undefined; _ = v; return 0; }", "main"));
    try testing.expectEqual(2, s.diagnostic.?.location.line);
    try testing.expectEqual(33, s.diagnostic.?.location.column);
    try testing.expectEqual(11, s.diagnostic.?.reason.found_string.len);

    const decl = "const S = struct { x: u8 = ";
    const use = " }; export fn main() u8 { const v: S = undefined; _ = v; return 0; }";
    try checkSource(&s, "fn get() u8 { return 1; } " ++ decl ++ "get(), const unused: u8 = true;" ++ use, "main", 0);
    try checkSource(&s, decl ++ "@sizeOf(T) }; const T = struct { y: u8 = @sizeOf(S)" ++ use, "main", 0);
    try checkSource(&s, decl ++ "255" ++ use, "main", 0);
    try testing.expectError(error.OutOfRange, s.compile(decl ++ "256" ++ use, "main"));
    try testing.expectError(error.TypeMismatch, s.compile(decl ++ "true }; export fn main() u8 { return @sizeOf(S); }", "main"));
}

test "an explicit override still checks the default on replay" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const R = struct { x: u8 = ";
    const body = " }; export fn main() u8 { var r = R{ .x = 4 }; _ = &r; return r.x; }";
    try checkSource(&s, prefix ++ "123" ++ body, "main", 4);
    try testing.expectError(error.OutOfRange, s.compile(prefix ++ "256" ++ body, "main"));
    try testing.expectEqual(prefix.len + 1, s.diagnostic.?.location.column);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "true" ++ body, "main"));
    try checkSource(&s, prefix ++ "255" ++ body, "main", 4);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "partial records preserve explicit call order and signed and boolean defaults" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\var count: u8 = 0;
        \\fn next() u8 { count += 1; return count; }
        \\const R = struct { x: u8, ok: bool = true, y: u8 = 9, delta: i8 = -3 };
        \\export fn main() u8 {
        \\    const a: R = .{ .y = next(), .x = next() };
        \\    const b = R{ .ok = false, .x = next() };
        \\    if (!a.ok or b.ok or b.delta != -3) return 0;
        \\    return a.x * 10 + a.y + b.x + b.y;
        \\}
    , "main");
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 33 });
    try testing.expectError(error.MissingMember, s.compile("const R = struct { x: u8, y: u8 = 1 }; export fn main() u8 { const a: R = .{ .y = 2 }; return a.y; }", "main"));
    try testing.expectEqualStrings("missing struct field: x", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(1, s.diagnostic.?.notes.len);
    try testing.expectEqualStrings("struct declared here", s.diagnostic.?.notes[0].message);
}

test "typed locals initialize in place in source order, including mixed record literals" {
    const source =
        \\const R = struct { x: u8, y: u32 };
        \\fn id(x: u8) u8 { return x; }
        \\export fn main() u32 {
        \\    const rows: [2]R = .{ .{ .y = id(11), .x = id(3) }, R{ .x = id(7), .y = id(19) } };
        \\    var a: [2]u8 = .{ rows[1].x, id(5) };
        \\    a[1] = a[0] + a[1];
        \\    return rows[0].y + rows[0].x + rows[1].y + a[1];
        \\}
    ;
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(source, "main");
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 45 });

    var fresh = Session.init(gpa);
    defer fresh.deinit();
    try fresh.begin(source, "main");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const input = (try fresh.next(arena.allocator())).?.input;
    var allocations: usize = 0;
    var calls: std.ArrayList(u64) = .empty;
    for (input.values) |v| switch (v.kind) {
        .alloc => allocations += 1,
        .call => |call| try calls.append(arena.allocator(), input.values[input.arguments[call.start]].kind.constant),
        else => {},
    };
    try testing.expectEqual(2, allocations);
    try testing.expectEqualSlices(u64, &.{ 11, 3, 7, 19, 5 }, calls.items);
}

test "typed aggregate addresses feed read-only arguments and iteration without granting writes" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\const R = struct { x: u8, y: u32 };
        \\fn score(r: R, xs: []const u8) u32 { return r.x + r.y + xs[0]; }
        \\export fn main() u32 {
        \\    const a: [2]u8 = .{ 13, 17 };
        \\    const b: [0]u8 = .{};
        \\    const c: R = .{ .x = a[1], .y = 3 };
        \\    var d: R = .{ .y = 5, .x = 7 };
        \\    _ = &d;
        \\    var n: u32 = 0;
        \\    for (a) |x| n += x;
        \\    if (b.len != 0) return 1;
        \\    return n + score(c, &a) + d.x;
        \\}
    , "main");
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 70 });
    const prefix = "const R = struct { x:u8, y:u32 }; export fn main() u8 { ";
    try testing.expectError(error.MissingMember, s.compile(prefix ++ "const a:[1]R=.{.{.x=1}}; return a[0].x; }", "main"));
    try testing.expectError(error.ArrayLengthMismatch, s.compile(prefix ++ "var a:[2]u8=.{1}; _=&a; return a[0]; }", "main"));
    try testing.expectError(error.UnsupportedBody, s.compile(prefix ++ "const a:[1]u8=.{1}; a[0]=2; return a[0]; }", "main"));
    try checkSource(&s, prefix ++ "const a=[_]u8{1}; var b:[1]u8=a; b[0]=2; return a[0]; }", "main", 1);
    try checkSource(&s, prefix ++ "var a:[1]u8=.{1}; const b=a; a[0]=2; return b[0]; }", "main", 1);
    try checkSource(&s, prefix ++ "var a:[2]u8=.{3,5}; var n:u8=0; for(a)|x| { n+=x; a[1]=11; } return n+a[1]; }", "main", 19);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "const a:[1]u8=[_]u16{3}; return a[0]; }", "main"));
    const explicit = try s.compile(prefix ++ "const r:R=R{.x=7,.y=3}; var a:[2]u8=[_]u8{1,5}; a[0]=r.x; var n:u8=0; for(a)|x| n+=x; return n; }", "main");
    defer gpa.free(explicit);
    if (native) try execute(explicit, .{ .exited = 12 });
}

test "internal aggregate parameters use scalar slots without exporting a private ABI" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const shape = "const Pair = struct { a: u32, b: u16 };";
    try testing.expectError(error.UnsupportedSignature, s.compile(shape ++ "export fn use(p: Pair) u32 { return p.a; } export fn main() u8 { return 0; }", "main"));
    const empty = "const a = [_]u8{};";
    const three = "fn n(a: []const u8, b: []const u8, c: []const u8) usize { return a.len + b.len + c.len; }";
    const image = try s.compile(three ++ "export fn main() usize { " ++ empty ++ " return n(&a, &a, &a); }", "main");
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 0 });
    const four = "fn n(a: []const u8, b: []const u8, c: []const u8, d: u8) usize { return a.len + b.len + c.len + d; }";
    const stack = try s.compile(four ++ "export fn main() usize { " ++ empty ++ " return n(&a, &a, &a, 1); }", "main");
    defer gpa.free(stack);
    if (native) try execute(stack, .{ .exited = 1 });
}

test "a constant slice splits across R9 and the stack before mixed signed and unsigned arguments" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\const data = [_]u8{99, 17, 42};
        \\fn check(a:i8,b:u8,c:u16,d:i32,e:u64,xs:[]const u8,f:i8,g:u8,h:i16,i:u16,j:i32,k:u32,l:i64,m:u64,n:i8) u8 {
        \\    if (a != -7 or b != 210 or c != 500 or d != -40000 or e != 5) unreachable;
        \\    if (xs.len != 2 or xs[0] != 17) unreachable;
        \\    if (f != -128 or g != 255 or h != -300 or i != 60000) unreachable;
        \\    if (j != -70000 or k != 4000000000 or l != -5000000000 or m != 6000000000) unreachable;
        \\    const sum: i64 = n;
        \\    if (sum + f != -131) unreachable;
        \\    return xs[1];
        \\}
        \\export fn main() u8 {
        \\    return check(-7,210,500,-40000,5,data[1..],-128,255,-300,60000,-70000,4000000000,-5000000000,6000000000,-3);
        \\}
    , "main");
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
}

test "extern prototypes bind calls without demanding a body" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expect(try s.supply(
        \\extern fn mix(u8, u16, u32, u64, usize, u8) u32;
        \\export fn wrap() u32 { return mix(1, 2, 3, 4, 5, 6); }
    ) == null);
    try s.generate();
    const obj = try s.finish();
    defer gpa.free(obj);
    try testing.expectEqual(1, s.committed.?.units.count());
    try testing.expectEqualStrings("mix", s.committed.?.units.get("wrap").?.relocations[0].target);
    try testing.expect(std.mem.find(u8, obj, "\x00mix\x00") != null);
}

test "an imported switch alias preserves the selected extern function value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\export fn readByte(x: u8) u8 { return x + 7; }
        \\export fn other(x: u8) u8 { return x - 3; }
        \\export fn main() u8 {
        \\    if (@TypeOf(api.selected) != void) {
        \\        const f = if (@import("builtin").os.tag == .linux) api.selected else unreachable;
        \\        return f(30);
        \\    }
        \\    return 12;
        \\}
    ;
    const api =
        \\const Box = struct { extern fn readByte(u8) u8; };
        \\extern fn other(u8) u8;
        \\pub const selected = switch (@import("builtin").os.tag) {
        \\    .linux => if (first) Box.readByte else other,
        \\    else => {},
        \\};
    ;
    inline for (.{ true, false, true }, .{ 37, 27, 37 }) |first, expected| {
        const image = try s.compileFiles(&.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "api.zig", .bytes = api ++ if (first) "const first = true;" else "const first = false;" },
        }, "main");
        defer testing.allocator.free(image);
        if (native) try execute(image, .{ .exited = expected });
    }
}

test "translated integer typedef edits replay the resolved extern signature" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const caller = "export fn wrap() u16 { return @import(\"api.zig\").add(201); }";
    const api = "pub const Value = Raw; pub extern fn add(x: Value) Value;";
    inline for (.{ "u8", "c_ushort", "Value", "c_ushort", "u8" }, [_]?usize{ 0, 0, null, 1, 0 }) |ty, reused| {
        _ = try s.request("root.zig", null);
        try testing.expectEqualStrings("api.zig", (try s.supply(caller)).?);
        const result = s.supply("pub const Raw = " ++ ty ++ ";" ++ api);
        if (reused == null) {
            try testing.expectError(error.UnsupportedSignature, result);
        } else {
            try testing.expectEqual(null, try result);
            try s.generate();
            gpa.free(try s.finish());
            try testing.expectEqual(reused, s.committed.?.reused);
        }
    }
}

test "extern aliases replay edits in the selected dependency" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const caller = "export fn wrap() u16 { return @import(\"api.zig\").add(201); }";
    const api =
        \\const types = @import("types.zig");
        \\pub const Value = switch (@import("builtin").os.tag) { .linux => types.Raw, else => void };
        \\pub extern fn add(x: Value) Value;
    ;
    inline for (.{ "u8", "u8", "u16", "u8" }, [_]usize{ 0, 1, 0, 0 }) |ty, reused| {
        _ = try s.request("root.zig", null);
        try testing.expectEqualStrings("api.zig", (try s.supply(caller)).?);
        try testing.expectEqualStrings("types.zig", (try s.supply(api)).?);
        try testing.expectEqual(null, try s.supply("pub const Raw = " ++ ty ++ ";"));
        try s.generate();
        gpa.free(try s.finish());
        try testing.expectEqual(reused, s.committed.?.reused);
    }
}

test "extern integer pointer results preserve direct and aliased pointees" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\const Code = c_int;
        \\extern fn location() *c_int;
        \\extern fn current() *const Code;
        \\export fn wrap() c_int { location().* = 73; return current().*; }
    ));
    try s.generate();
    testing.allocator.free(try s.finish());
}

test "extern parameters resolve imported enum, array and record aliases" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqualStrings("types.zig", (try s.supply(
        \\const types = @import("types.zig");
        \\const Tag = types.Tag;
        \\const Set = types.Set;
        \\const Vec = types.Vec;
        \\extern fn submit(Tag, *Set, [*]const Vec, *Tag, *const Tag) types.Status;
        \\export fn wrap() c_int {
        \\    var set: Set = undefined;
        \\    var vec: [1]Vec = undefined;
        \\    var output: Tag = undefined;
        \\    var input: Tag = .read;
        \\    return submit(.read, &set, &vec, &output, &input);
        \\}
    )).?);
    try testing.expectEqual(null, try s.supply(
        \\pub const Status = c_int;
        \\pub const Tag = enum(u32) { read = 7 };
        \\pub const Set = [2]usize;
        \\pub const Vec = extern struct { base: [*]u8, len: usize };
    ));
    try s.generate();
    testing.allocator.free(try s.finish());
}

test "extern callback aliases require a C prototype" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Visit = *const fn (usize, ?*anyopaque) ";
    const tail =
        \\c_int;
        \\extern fn walk(Visit, ?*anyopaque) c_int;
        \\fn visit(_: usize, _: ?*anyopaque) callconv(.c) c_int { return 73; }
        \\export fn wrap() c_int { return walk(visit, null); }
    ;
    _ = try s.request("root.zig", null);
    try testing.expectError(error.UnsupportedSignature, s.supply(head ++ tail));
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(head ++ "callconv(.c) " ++ tail));
    try s.generate();
    testing.allocator.free(try s.finish());
}

test "unused declarations keep their names and visibility across demand and replay" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const unused = "const lib = @import(\"lib.zig\"); export fn main() u8 { return 2; }";
    const call = "export fn main() u8 { return @import(\"lib.zig\").f(); }";
    const read = "export fn main() u8 { return @import(\"lib.zig\").f; }";
    const aligned = "pub fn f() align(64) u8 { return 17; }";
    const external = "pub extern var f: u8;";
    const repaired = "pub fn f() u8 { return 17; }";
    const cases = [_]struct { [:0]const u8, [:0]const u8, ?anyerror, usize }{
        .{ unused, external, null, 0 },
        .{ read, external, error.UnsupportedDeclaration, 0 },
        .{ read, "pub const f: u8 = 17;", null, 0 },
        .{ read, external, error.UnsupportedDeclaration, 0 },
        .{ unused, aligned, null, 0 },
        .{ call, aligned, null, 0 },
        .{ call, repaired, null, 0 },
        .{ call, aligned, null, 0 },
        .{ call, external, error.UnsupportedDeclaration, 0 },
        .{ call, "extern var f: u8;", error.PrivateFunction, 0 },
        .{ call, "fn f() align(8) u8 { return 17; }", error.PrivateFunction, 0 },
        .{ call, aligned ++ "extern var other: u8;", null, 2 },
    };
    for (cases) |case| {
        const root, const lib, const failure, const reused = case;
        const inputs = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "lib.zig", .bytes = lib },
        };
        var fresh = Session.init(s.gpa);
        defer fresh.deinit();
        if (failure) |err| {
            try testing.expectError(err, s.beginFiles(&inputs, "main"));
            try testing.expectError(err, fresh.beginFiles(&inputs, "main"));
            continue;
        }
        const image = try s.compileFiles(&inputs, "main");
        defer s.gpa.free(image);
        const clean = try fresh.compileFiles(&inputs, "main");
        defer fresh.gpa.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
        try testing.expectEqual(reused, s.committed.?.reused);
    }
}

test "alignment-only edits move callback addresses and invalidate their consumers" {
    const gpa = testing.allocator;
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn main() u8 {
        \\    if (@TypeOf(leaf) != fn () u8) return 1;
        \\    const p: *align(1) const fn () u8 = &leaf;
        \\    return invoke(p) + @as(u8, @intFromBool(@TypeOf(&leaf) == *align(4096) const fn () u8));
        \\}
        \\fn invoke(p: *align(1) const fn () u8) u8 {
        \\    const checked: *align(4096) const fn () u8 = @alignCast(p);
        \\    return checked();
        \\}
        \\fn leaf() align(
    ;
    const suffix = ") u8 { return 29; }";
    const edits = [_]struct { [:0]const u8, u64, std.process.Child.Term }{
        .{ prefix ++ "4096" ++ suffix, 0x401000, .{ .exited = 30 } },
        .{ prefix ++ "8192" ++ suffix, 0x402000, .{ .exited = 29 } },
        .{ prefix ++ "1024" ++ suffix, 0x400400, .{ .signal = .ILL } },
    };
    for (edits, 0..) |edit, i| {
        const source, const address, const term = edit;
        const image = try s.compile(source, "main");
        defer gpa.free(image);
        try compareFresh(gpa, source, "main", image);
        try testing.expectEqual(@intFromBool(i != 0), s.committed.?.reused);
        const Elf = std.elf.Elf64;
        const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
        const sections = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
        for (sections) |table| {
            if (table.type != .SYMTAB) continue;
            const names = image[sections[table.link].offset..];
            for (std.mem.bytesAsSlice(Elf.Sym, image[table.offset..][0..table.size])) |sym| {
                if (!std.mem.eql(u8, std.mem.sliceTo(names[sym.name..], 0), "root.zig:leaf")) continue;
                try testing.expectEqual(address, sym.value);
                break;
            } else return error.MissingSymbol;
            break;
        } else return error.MissingSymbol;
        if (native) try execute(image, term);
    }
}

test "callback equality weakens alignment without changing the inferred address type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn strong() align(32) u8 { return 7; }
        \\fn weak() align(1) u8 { return 9; }
        \\fn check(a: *align(32) const fn () u8, b: *align(1) const fn () u8) u8 {
        \\    if (a != b or b != a) return 1;
        \\    if (a == &weak or &weak == a) return 2;
        \\    return a();
        \\}
        \\export fn main() u8 {
        \\    const p = &strong;
        \\    if (@TypeOf(p) != *align(32) const fn () u8) return 3;
        \\    if (p != &strong) return 4;
        \\    return check(p, p);
        \\}
    ;
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    if (native) try execute(image, .{ .exited = 7 });
}

test "callback alignment diagnostics point at the address or implicit argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\comptime { _ = @as(*align(2) const fn () u8, &leaf); }
        \\fn take(p: *align(8) const fn () u8) u8 { return p(); }
        \\export fn start() u8 { return take(leaf); }
    ;
    inline for (.{ "1", "4" }, .{ "2", "8" }, .{ "&leaf", "leaf" }) |actual, wanted, site| {
        const source = "fn leaf() align(" ++ actual ++ ") u8 { return 42; }\n" ++ body;
        try testing.expectError(error.TypeMismatch, s.begin(source, "start"));
        const d = s.diagnostic.?;
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings("expected type '*align(" ++ wanted ++ ") const fn () u8', found '*align(" ++ actual ++ ") const fn () u8'", d.reason.lowering);
        try testing.expectEqual(std.mem.findLast(u8, source, site).?, d.span.main);
        try testing.expectEqualStrings(site, source[d.span.start..d.span.end]);
        try testing.expectEqual(1, d.notes.len);
        try testing.expectEqual(d.span, d.notes[0].span);
        try testing.expectEqualStrings("pointer alignment '" ++ actual ++ "' cannot cast into pointer alignment '" ++ wanted ++ "'", d.notes[0].message);
    }
    try checkSource(&s, "fn leaf() align(8) u8 { return 42; }\n" ++ body, "start", 42);
}

test "callback alignment cannot increase implicitly or change the prototype" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn f() align(1) u8 { return 3; } fn take(p: *align(4) const fn () u8) u8 { return p(); } ";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "export fn main() u8 { return take(f); }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "export fn main() u8 { const p = &f; return take(p); }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "export fn main() u8 { return take(@alignCast(f)); }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "fn g() u16 { return 4; } export fn main() u8 { return take(@alignCast(&g)); }", "main"));
}

test "unused declarations still undergo lowering and cannot hide required roots" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const main = "export fn main() u8 { return 2; }";
    try testing.expectError(error.Lowering, s.begin("extern var f: u8; fn f() void {}" ++ main, "main"));
    try testing.expectError(error.UnsupportedName, s.begin("extern var @\"a:b\": u8;" ++ main, "main"));
    try testing.expectError(error.OutOfRange, s.begin("export var x: u8 = 256;" ++ main, "main"));
    try testing.expectError(error.UnsupportedDeclaration, s.begin("export fn f() linksection(\"custom\") u8 { return 1; }" ++ main, "main"));
    try testing.expectError(error.UnsupportedDeclaration, s.begin("extern fn f() align(32) u8; export fn main() u8 { return f(); }", "main"));
    try testing.expectError(error.UnsupportedDeclaration, s.begin("const a align(32) = [_]u8{1,2}; export fn main() u8 { return a[0]; }", "main"));
    try testing.expectError(error.UnsupportedDeclaration, s.begin("const a align(32) = \"abc\"; export fn main() u8 { return a[0]; }", "main"));
    try testing.expectError(error.OutOfRange, s.begin("export fn main() u8 { const S = struct { fn f() align(3) u8 { return 1; } }; return S.f(); }", "main"));
    _ = try s.requestMain("root.zig");
    try testing.expectError(error.OutOfRange, s.supply("pub fn main() align(0) u8 { return 1; }"));
}

test "a C callback occupies one integer slot and preserves its own calling convention" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn apply(f: *const fn (usize) callconv(.c) u8, a: usize, b: u32, c: usize, d: ?*i32, e: usize, g: ?*i32) callconv(.c) u8 {
        \\    if (d != null or g == null) return 1;
        \\    return f(a + b + c + e) + @as(u8, @intCast(g.?.*));
        \\}
        \\export fn start() u8 {
        \\    var id: i32 = 7;
        \\    return @as(*const fn (*const fn (usize) callconv(.c) u8, usize, u32, usize, ?*i32, usize, ?*i32) callconv(.c) u8, &apply)(add, 1, 3, 9, null, 17, &id);
        \\}
    ;
    const image = try s.compile(body ++ "fn add(n: usize) callconv(.c) u8 { return @intCast(n + 5); }", "start");
    defer testing.allocator.free(image);
    if (native) try execute(image, .{ .exited = 42 });
    try testing.expectError(error.TypeMismatch, s.begin(body ++ "fn add(n: usize) u8 { return @intCast(n + 5); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(body ++ "fn add(n: u32) callconv(.c) u8 { return @intCast(n + 5); }", "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin(
        \\fn apply(f: *const fn () u8) callconv(.c) u8 { return f(); }
        \\fn add() u8 { return 1; }
        \\export fn start() u8 { return apply(add); }
    , "start"));
}

test "extern declarations enforce the supported C signature before linking" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const caller = "export fn main() u8 { return f(); }";
    inline for (.{ "(" ++ repeat("u8,", 64) ++ "u8) u8", "(...) u8", "() i128", "(*bool) u8", "([]const u8) u8", "() callconv(.naked) u8" }) |sig| {
        try testing.expectError(error.UnsupportedSignature, s.begin("extern fn f" ++ sig ++ ";" ++ caller, "main"));
    }
    try testing.expectError(error.ArgumentCount, s.begin("extern fn f(u32) u8;" ++ caller, "main"));
    inline for (.{
        "struct { x: u8 }",
        "extern struct { a: i8, b: i16 }",
        "extern struct { x: f32 }",
        "extern struct { x: u24 }",
        "extern struct { x: u128 }",
        "extern struct { x: f32, y: f32 }",
        "extern struct { x: u64, y: f64 }",
        "extern struct { x: u16, y: u32 align(1), z: u16 }",
    }) |record| {
        const prefix = "const R = " ++ record ++ "; extern fn f";
        try testing.expectError(error.UnsupportedSignature, s.begin(prefix ++ "(R) u8;" ++ caller, "main"));
        try testing.expectError(error.UnsupportedSignature, s.begin(prefix ++ "() R;" ++ caller, "main"));
    }
    const large = "const R = extern struct { a: u64, b: u64, c: u64 }; ";
    try testing.expectError(error.ArgumentCount, s.begin(large ++ "extern fn f(R) u8;" ++ caller, "main"));
    try testing.expectError(error.UnsupportedSignature, s.begin(large ++ "extern fn f(R, ...) u8;" ++ caller, "main"));
    try testing.expectError(error.UnsupportedSignature, s.begin(large ++ "export fn f(_: R) u8 { return 1; }" ++ caller, "main"));
    try testing.expectError(error.UnsupportedSignature, s.begin("const R = extern struct { a: u64, b: f64, c: u64 }; extern fn f(R) u8;" ++ caller, "main"));
    try testing.expectError(error.UnsupportedSignature, s.begin("const R = extern struct { a: u64 align(16), b: u64, c: u64 }; extern fn f(R) u8;" ++ caller, "main"));
    try testing.expectError(error.UnsupportedSignature, s.begin(large ++ "extern fn f(u64, ...) R;" ++ caller, "main"));
    try testing.expectError(error.UnsupportedSignature, s.begin(large ++ "export fn f() R { unreachable; }" ++ caller, "main"));
    try testing.expectError(error.UnsupportedDeclaration, s.begin("extern const f: u8;" ++ caller, "main"));
    try testing.expectError(error.UnsupportedDeclaration, s.begin("extern \"c\" fn f() u8;" ++ caller, "main"));
}

test "SysV Point occupies one INTEGER slot alongside a MEMORY Node" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\const Point = extern struct { row: u32, column: u32 };
        \\const Node = extern struct { context: [4]u32, id: ?*const anyopaque, tree: ?*const anyopaque };
        \\extern fn probe(Node, Point) Point;
        \\export fn wrap(p: Point) Point {
        \\    const n = Node{ .context = .{ p.column, 7, 9, p.row }, .id = null, .tree = null };
        \\    const r = probe(n, p);
        \\    return .{ .row = r.column + 1, .column = r.row + 3 };
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    try testing.expectEqualSlices(u32, &.{ 32, 0 }, for (job.input.values) |v| {
        if (v.kind == .call) break v.kind.call.abi.memory;
    } else return error.MissingCall);
    if (!native) return;
    const Point = extern struct { row: u32, column: u32 };
    const Probe = struct {
        const Node = extern struct { context: [4]u32, id: ?*const anyopaque, tree: ?*const anyopaque };
        fn probe(n: Node, p: Point) callconv(.c) Point {
            if (n.context[0] != p.column or n.context[3] != p.row) return .{ .row = 0, .column = 0 };
            return .{ .row = p.row + 10, .column = p.column + 20 };
        }
    };
    const page = try x86.testWrapper((try job.run()).code, @intFromPtr(&Probe.probe));
    defer std.posix.munmap(page);
    const run: *const fn (Point) callconv(.c) Point = @ptrCast(page.ptr);
    try testing.expectEqual(Point{ .row = 0xeacb1035, .column = 0x81234574 }, run(.{ .row = 0x81234567, .column = 0xeacb1020 }));
}

test "SysV INTEGER pair spills whole and leaves R9 available" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\const Triple = extern struct { a: u32, b: u32, c: u32 };
        \\const Pair = extern struct { a: u64, b: u64 };
        \\extern fn probe(Pair, u64, u64, u64, Triple, u64, u64) Triple;
        \\export fn wrap(n: u32) u32 {
        \\    const p = Pair{ .a = 0xf0123456789abcde, .b = n };
        \\    const t = Triple{ .a = n, .b = 77, .c = 99 };
        \\    const r = probe(p, 11, 12, 13, t, 14, 15);
        \\    return r.a + 3 * r.b + 5 * r.c;
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    for (job.input.values) |v| {
        if (v.kind != .call) continue;
        try testing.expectEqualSlices(u32, &.{ 16, 0, 0, 0, 12, 0, 0 }, v.kind.call.abi.memory);
        try testing.expectEqual(.dword, v.kind.call.abi.high_result.?);
        break;
    } else return error.MissingCall;
    if (!native) return;
    const Probe = struct {
        const Pair = extern struct { a: u64, b: u64 };
        const Triple = extern struct { a: u32, b: u32, c: u32 };
        fn probe(p: Pair, a: u64, b: u64, c: u64, t: Triple, d: u64, e: u64) callconv(.c) Triple {
            if (p.a != 0xf0123456789abcde or p.b != 55 or a != 11 or b != 12 or c != 13 or d != 14 or e != 15) return std.mem.zeroes(Triple);
            return t;
        }
    };
    const page = try x86.testWrapper((try job.run()).code, @intFromPtr(&Probe.probe));
    defer std.posix.munmap(page);
    const run: *const fn (u32) callconv(.c) u32 = @ptrCast(page.ptr);
    try testing.expectEqual(781, run(55));
}

test "SysV memory arguments interleave with spills after the hidden result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\const Row = extern struct { a: u64, b: u64, c: u64 };
        \\extern fn probe(u64, Row, f64, i8, u64, u64, u64, u64, Row, f32, u64) Row;
        \\export fn wrap(n: u64, x: f64, y: f32) u64 {
        \\    const a = Row{ .a = n, .b = 2, .c = 3 };
        \\    const b = Row{ .a = 5, .b = 7, .c = n };
        \\    const r = probe(n, a, x, -7, 13, 17, 19, 23, b, y, 29);
        \\    return r.a + 2 * r.b + 3 * r.c;
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    for (job.input.values) |v| {
        if (v.kind != .call) continue;
        try testing.expectEqualSlices(u32, &.{ 0, 0, 24, 0, 0, 0, 0, 0, 0, 24, 0, 0 }, v.kind.call.abi.memory);
        break;
    } else return error.MissingCall;
    if (!native) return;
    const Probe = struct {
        const Row = extern struct { a: u64, b: u64, c: u64 };
        fn probe(n: u64, a: Row, x: f64, i: i8, c: u64, d: u64, e: u64, g: u64, b: Row, y: f32, h: u64) callconv(.c) Row {
            if (n != 11 or x != 3.5 or i != -7 or c != 13 or d != 17 or e != 19 or y != 6.25 or
                a.a != 11 or a.b != 2 or a.c != 3 or b.a != 5 or b.b != 7 or b.c != 11) return std.mem.zeroes(Row);
            return .{ .a = n, .b = g, .c = h };
        }
    };
    const page = try x86.testWrapper((try job.run()).code, @intFromPtr(&Probe.probe));
    defer std.posix.munmap(page);
    const run: *const fn (u64, f64, f32) callconv(.c) u64 = @ptrCast(page.ptr);
    try testing.expectEqual(144, run(11, 3.5, 6.25));
}

test "SysV memory return with array and nullable pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\const Node = extern struct { context: [4]u32, id: ?*const anyopaque, tree: ?*const anyopaque };
        \\extern fn node() Node;
        \\export fn wrap() u32 { const n = node(); return n.context[3]; }
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    try testing.expectEqual(1, job.input.arguments.len);
    try testing.expectEqual(32, job.input.values[job.input.arguments[0]].kind.alloc.size);
}

test "SysV memory return precedes mixed register and stack arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\const Row = extern struct { a: u64, b: u64, c: u64 };
        \\extern fn probe(u64, f64, i8, u64, u64, u64, u64, f32, u64) Row;
        \\export fn wrap(n: u64, x: f64, y: f32) u64 {
        \\    const r = probe(n, x, -7, 13, 17, 19, 23, y, 29);
        \\    return r.a + 2 * r.b + 3 * r.c;
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const f = job.input;
    for (f.values) |v| {
        if (v.kind != .call) continue;
        const call = v.kind.call;
        try testing.expectEqual(10, call.len);
        try testing.expectEqual(24, f.values[f.arguments[call.start]].kind.alloc.size);
        try testing.expectEqual(0b100000100, call.abi.floats.args.mask);
        try testing.expect(call.abi.signed.isSet(3));
        break;
    } else return error.MissingCall;
    if (!native) return;
    const Probe = struct {
        const Row = extern struct { a: u64, b: u64, c: u64 };
        fn probe(n: u64, x: f64, b: i8, c: u64, d: u64, e: u64, g: u64, y: f32, h: u64) callconv(.c) Row {
            if (x != 3.5 or b != -7 or c != 13 or d != 17 or e != 19 or y != 6.25) return std.mem.zeroes(Row);
            return .{ .a = n, .b = g, .c = h };
        }
    };
    const page = try x86.testWrapper((try job.run()).code, @intFromPtr(&Probe.probe));
    defer std.posix.munmap(page);
    const run: *const fn (u64, f64, f32) callconv(.c) u64 = @ptrCast(page.ptr);
    try testing.expectEqual(144, run(11, 3.5, 6.25));
}

test "a C function returns its sibling extern record by value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const ExternBar = extern struct { handle: i32 };
        \\        fn makeBar(t: i32) callconv(.c) ExternBar {
        \\            return ExternBar{ .handle = t };
        \\        }
        \\    };
        \\    const x = S.makeBar(10);
        \\    if (x.handle != 10) unreachable;
        \\    return 42;
        \\}
    , "start", 42);
}

test "changing only the convention invalidates record argument and return transfers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const bar = "const Bar = extern struct { handle: i32 };";
    const start = "export fn start() u8 { return read(make(42)); }";
    const make = "fn make(n: i32) Bar { return .{ .handle = n }; }";
    const read = "fn read(b: Bar) u8 { return @intCast(b.handle); }";
    try checkSource(&s, bar ++ start ++ make ++ read, "start", 42);
    try checkSource(&s, bar ++ start ++ "fn make(n: i32) callconv(.c) Bar { return .{ .handle = n }; }" ++ read, "start", 42);
    try checkSource(&s, bar ++ start ++ make ++ read, "start", 42);
    try checkSource(&s, bar ++ start ++ make ++ "fn read(b: Bar) callconv(.c) u8 { return @intCast(b.handle); }", "start", 42);
}

test "C integer records cross the last GP register, first stack slot and RAX by value" {
    if (!native) return error.SkipZigTest;
    inline for (.{ i8, u8, i16, u16, i32, u32, i64, u64 }) |T| try checkIntegerRecord(T);
}

fn checkIntegerRecord(comptime T: type) !void {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply("const Bar = extern struct { handle: " ++ @typeName(T) ++ " };\n" ++
        \\extern fn probe(i32, i32, i32, i32, i32, Bar, Bar, i32) Bar;
        \\export fn wrap(a: i32, b: i32, c: i32, d: i32, e: i32, x: Bar, y: Bar) Bar {
        \\    const z = probe(a, b, c, d, e, y, x, 88);
        \\    return Bar{ .handle = z.handle + 1 };
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    // A native callee could silently ignore a trailing hidden argument.
    try testing.expectEqual(@bitSizeOf(T), @backingInt(job.input.result));
    var params: usize = 0;
    for (job.input.values) |v| switch (v.kind) {
        .parameter => params += 1,
        .call => |call| try testing.expectEqual(8, call.len),
        else => {},
    };
    try testing.expectEqual(7, params);
    const Bar = extern struct { handle: T };
    const x_bytes = "\xa8\x96\xb4\xc2\xe1\x85\xf7\xd3"[0..@sizeOf(T)];
    const y_bytes = "\x90\xb2\xd4\xf6\x87\xa5\xc3\xe1"[0..@sizeOf(T)];
    const Probe = struct {
        fn probe(a: i32, b: i32, c: i32, d: i32, e: i32, y: Bar, x: Bar, tail: i32) callconv(.c) Bar {
            if (a != 11 or b != 22 or c != 33 or d != 44 or e != 55 or tail != 88) return .{ .handle = 0 };
            if (!std.mem.eql(u8, std.mem.asBytes(&x), x_bytes)) return .{ .handle = 0 };
            if (!std.mem.eql(u8, std.mem.asBytes(&y), y_bytes)) return .{ .handle = 0 };
            return .{ .handle = std.mem.readInt(T, "\xef\xcd\xab\x89\xf1\xd2\xb3\x94"[0..@sizeOf(T)], .little) };
        }
    };
    const page = try x86.testWrapper((try job.run()).code, @intFromPtr(&Probe.probe));
    defer std.posix.munmap(page);
    const run: *const fn (i32, i32, i32, i32, i32, Bar, Bar) callconv(.c) Bar = @ptrCast(page.ptr);
    const result = run(11, 22, 33, 44, 55, .{ .handle = std.mem.readInt(T, x_bytes, .little) }, .{ .handle = std.mem.readInt(T, y_bytes, .little) });
    try testing.expectEqualSlices(u8, "\xf0\xcd\xab\x89\xf1\xd2\xb3\x94"[0..@sizeOf(T)], std.mem.asBytes(&result));
}

test "extern bool results decode as a boolean byte" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\const Flag = bool;
        \\extern fn ready(x: u64) callconv(.c) Flag;
        \\export fn check(x: u64) u64 { return @intFromBool(!ready(x)); }
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const f = job.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    const inputs = [_]u64{ 0xdead_beef_1234_5600, 0xffff_ffff_ffff_ff01 };
    for (inputs, 0..) |x, bit| {
        try testing.expectEqual(1 - bit, try f.execute(&.{x}, &.{.{ .arguments = &.{x}, .result = bit }}, scratch, 8));
    }
    if (!native) return;
    const Probe = struct {
        // SysV defines AL as 0 or 1. Leave the rest of RAX dirty.
        fn ready(x: u64) callconv(.c) u64 {
            return x;
        }
    };
    const page = try x86.testWrapper((try job.run()).code, @intFromPtr(&Probe.ready));
    defer std.posix.munmap(page);
    const run: *const fn (u64) callconv(.c) u64 = @ptrCast(page.ptr);
    for (inputs, 0..) |x, bit| try testing.expectEqual(1 - bit, run(x));
}

test "extern bool arguments share integer registers and stack slots" {
    if (!native) return error.SkipZigTest;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\const Flag = bool;
        \\extern fn probe(bool, u64, bool, u64, u64, Flag, bool, u64) u32;
        \\export fn wrap(x: u64) u32 {
        \\    return probe(x == 0, 12, true, 34, 56, false, x != 0, 78);
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    // Check the entire boolean byte without assuming anything about padding.
    const Probe = struct {
        fn check(a: u8, b: u64, c: u8, d: u64, e: u64, f: u8, g: u8, h: u64) callconv(.c) u32 {
            if (b != 12 or c != 1 or d != 34 or e != 56 or f != 0 or h != 78) return 0;
            if (a == 1 and g == 0) return 1;
            return if (a == 0 and g == 1) 2 else 0;
        }
    };
    const page = try x86.testWrapper((try job.run()).code, @intFromPtr(&Probe.check));
    defer std.posix.munmap(page);
    const run: *const fn (u64) callconv(.c) u32 = @ptrCast(page.ptr);
    try testing.expectEqual(1, run(0));
    try testing.expectEqual(2, run(256));
}

test "C calls extend narrow values in registers, stack slots and exported results" {
    if (!native) return error.SkipZigTest;
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expect(try s.supply(
        \\extern fn probe(i8, i16, i8, i16, u8, u16, i8, i16, u8, u16) i8;
        \\export fn wrap(x: i32, y: u32) i8 {
        \\    return probe(@truncate(x), @truncate(x), -128, -32768, @truncate(y), @truncate(y), @truncate(x), -2, @truncate(y), @truncate(y));
        \\}
    ) == null);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const code = (try job.run()).code;
    // Observe whole dwords, unlike a C callee that can discard padding.
    const Probe = struct {
        fn check(a: i32, b: i32, c: i32, d: i32, e: u32, f: u32, g: i32, h: i32, i: u32, j: u32) callconv(.c) u32 {
            if (a != -127 or b != -32639 or c != -128 or d != -32768 or e != 129 or f != 32897 or g != -127 or h != -2 or i != 129 or j != 32897) return 0;
            return 0xdeadbe80;
        }
    };
    const page = try x86.testWrapper(code, @intFromPtr(&Probe.check));
    defer std.posix.munmap(page);
    const run: *const fn (i32, u32) callconv(.c) i32 = @ptrCast(page.ptr);
    try testing.expectEqual(-128, run(0x12348081, 0xdead8081));
}

test "signed stack arguments and extern results use only their declared bits" {
    if (!native) return error.SkipZigTest;
    const Probe = struct {
        fn probe(x: i64) callconv(.c) i64 {
            return if (x < 0) 0x1234_5678_8000_8081 else -0x1234_5678_8000_8081;
        }
    };
    inline for (.{ i8, i16, i32, i64 }) |T| {
        var heap = simulationHeap();
        defer assert(heap.deinit() == 0);
        const gpa = heap.allocator();
        var s = Session.init(gpa);
        defer s.deinit();
        _ = try s.request("root.zig", null);
        const ty = @typeName(T);
        try testing.expect(try s.supply("extern fn probe(i64) " ++ ty ++ "; export fn wrap(_: i8, _: i8, _: i8, _: i8, _: i8, _: i8, x: " ++ ty ++ ") i64 { return probe(x); }") == null);
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const job = (try s.next(arena.allocator())).?;
        const page = try x86.testWrapper((try job.run()).code, @intFromPtr(&Probe.probe));
        defer std.posix.munmap(page);
        const run: *const fn (u8, u8, u8, u8, u8, u8, i64) callconv(.c) i64 = @ptrCast(page.ptr);
        for ([_]i64{ 0x1234_5678_8000_8081, -0x1234_5678_8000_8081, -1, 0 }) |x| {
            const arg: T = @truncate(x);
            const expected: T = @truncate(Probe.probe(arg));
            try testing.expectEqual(@as(i64, expected), run(0, 0, 0, 0, 0, 0, x));
        }
    }
}

test "@extern binary80 passes a stack value and pops each x87 result" {
    if (!native) return error.SkipZigTest;
    const gpa = testing.allocator;
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn start() u8 {
        \\    const f = @extern(*const fn (f80) callconv(.c) f80, .{ .name = "negate" });
        \\    var i: u8 = 0;
        \\    while (i < 10) : (i += 1) {
        \\        const bits: u80 = @bitCast(f(0x1.0000000000000002p0));
        \\        if (bits != 0xbfff8000000000000001) return i;
        \\    }
        \\    return i;
        \\}
    , "start");
    try s.generate();
    // fldt 8(%rsp); fchs; ret. The ninth call overflows an unpopped x87 stack.
    const obj = try elf_relocatable.link(gpa, &.{.{
        .name = "negate",
        .code = "\xdb\x6c\x24\x08\xd9\xe0\xc3",
        .calls = &.{},
        .file = "negate.s",
        .line = 1,
    }}, &.{});
    defer gpa.free(obj);
    const image = try s.finishWithInputs(&.{.{ .name = "negate.o", .bytes = obj }}, &.{});
    defer gpa.free(image);
    try execute(image, .{ .exited = 10 });
}

test "@extern binary128 takes both halves from the C register bank" {
    if (!native) return error.SkipZigTest;
    const gpa = testing.allocator;
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn start() u8 {
        \\    const f = @extern(*const fn (f128, f128) callconv(.c) f128, .{ .name = "mix" });
        \\    const bits: u128 = @bitCast(f(0x1.000000000000000000000000002ap0, 2.5));
        \\    return @intFromBool(bits == 0x4000400000000000000000000000002a);
        \\}
    , "start");
    try s.generate();
    // shufpd xmm0, xmm1, 2; ret. Keep the first low word and the second high word.
    const obj = try elf_relocatable.link(gpa, &.{.{
        .name = "mix",
        .code = "\x66\x0f\xc6\xc1\x02\xc3",
        .calls = &.{},
        .file = "mix.s",
        .line = 1,
    }}, &.{});
    defer gpa.free(obj);
    const image = try s.finishWithInputs(&.{.{ .name = "mix.o", .bytes = obj }}, &.{});
    defer gpa.free(image);
    try execute(image, .{ .exited = 1 });
}

test "extern calls zero-extend narrow arguments in C registers" {
    if (!native) return error.SkipZigTest;
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\extern fn clean(u8, u16) u32;
        \\fn check(x: u32) u32 { return clean(@truncate(x), @truncate(x)); }
        \\export fn main() u32 { return check(0xdeadbe31); }
    , "main");
    try s.generate();
    // Compare the full EDI and ESI with 0x31 and 0xbe31. Return 1 iff both match.
    const obj = try elf_relocatable.link(gpa, &.{.{
        .name = "clean",
        .code = "\x31\xc0\x83\xff\x31\x75\x09\x81\xfe\x31\xbe\x00\x00\x0f\x94\xc0\xc3",
        .calls = &.{},
        .file = "clean.s",
        .line = 1,
    }}, &.{});
    defer gpa.free(obj);
    const image = try s.finishWithInputs(&.{.{ .name = "clean.o", .bytes = obj }}, &.{});
    defer gpa.free(image);
    try execute(image, .{ .exited = 1 });
}

test "relink observes replacement objects and failed links preserve the last Zig generation" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const caller = "export fn main() u8 { return leaf(); }";
    const src = "extern fn leaf() callconv(.c) u8;" ++ caller;
    const local = "fn leaf() u8 { return 1; }" ++ caller;
    const baseline = try s.compile(local, "main");
    defer gpa.free(baseline);
    try testing.expectError(error.MissingSymbol, s.compile(src, "main"));
    try s.begin(local, "main");
    try testing.expect(s.state == .relink);
    s.cancel();

    for ([_]u8{ 7, 93 }, 0..) |answer, revision_index| {
        const code = [_]u8{ 0xb0, answer, 0xc3 };
        const obj = try elf_relocatable.link(gpa, &.{.{ .name = "leaf", .code = &code, .calls = &.{}, .file = "leaf.s", .line = 1 }}, &.{});
        defer gpa.free(obj);
        const input: Session.LinkInput = .{ .name = "leaf.o", .bytes = obj };
        try s.begin(src, "main");
        // Switching from a Zig leaf to a C symbol removes main's trace.
        // Replacing only the object still needs no code generation.
        if (revision_index == 0) {
            try testing.expectEqual(null, s.state.building.units.get("main").?.state.ready.trace);
            try s.generate();
        }
        try testing.expectEqual(null, try s.next(gpa));
        const image = try s.finishWithInputs(&.{input}, &.{});
        defer gpa.free(image);
        try testing.expectEqual(revision_index, s.committed.?.reused);
        try testing.expectEqual(1, s.committed.?.units.count());
        try testing.expect(std.mem.find(u8, image, &code) != null);
        try s.begin(src, "main");
        try testing.expectError(error.DuplicateSymbol, s.finishWithInputs(&.{ input, input }, &.{}));
        try s.begin(src, "main");
        try testing.expectError(error.InvalidArchive, s.finishWithInputs(&.{}, &.{input}));
        try s.begin(src, "main");
        try testing.expect(s.state == .relink);
        try testing.expectError(error.MissingSymbol, s.finish());
    }
    const restored = try s.compile(local, "main");
    defer gpa.free(restored);
    try testing.expectEqualSlices(u8, baseline, restored);
    try testing.expectEqual(0, s.committed.?.reused);
}

test "unreachable traps on exactly the taken branch" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const source = "export fn check(x: u8) u8 { if (x != 42) unreachable; return x; }";
    try s.begin(source ++ "export fn main() u8 { return check(42); }", "main");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const check = (try s.next(arena.allocator())).?;
    var values: [8]u64 = undefined;
    for (0..256) |x| {
        const result = check.input.execute(&.{x}, &.{}, &values, 2);
        if (x == 42) try testing.expectEqual(42, try result) else try testing.expectError(error.ReachedUnreachable, result);
    }
    try testing.expect(try s.accept(try check.run()));
    try s.generate();
    const ok = try s.finish();
    defer gpa.free(ok);
    if (native) try execute(ok, .{ .exited = 42 });
    const bad = try s.compile(source ++ "export fn main() u8 { return check(43); }", "main");
    defer gpa.free(bad);
    if (native) try execute(bad, .{ .signal = .ILL });
}

fn revision(comptime config: []const u8, comptime leaf: []const u8) [:0]const u8 {
    return "const Config = struct { " ++ config ++ " };\nfn leaf() u8 { return " ++ leaf ++ "; }\n" ++
        \\export fn answer() u8 {
        \\    return if (@hasDecl(Config, "alt")) Config.alt else leaf();
        \\}
    ;
}

// These revisions either return a folded scalar or forward a single
// zero-argument leaf. Only a fresh build issues IR for reused functions.
// Check the leaf independently and probe the caller with a different value
// so a discarded call followed by a constant return cannot pass.
pub fn checkScalarRevision(fresh: *Session, image: []const u8, expected: u8, leaf: ?[]const u8) !void {
    const snapshot = &fresh.state.building;
    try testing.expectEqual(@as(usize, if (leaf != null) 2 else 1), snapshot.units.count());
    var worker = std.heap.ArenaAllocator.init(fresh.gpa);
    defer worker.deinit();
    while (try fresh.next(worker.allocator())) |job| {
        const name = snapshot.units.keys()[job.ticket.index];
        const caller = std.mem.eql(u8, name, snapshot.entry.?);
        var scratch: [16]u64 = undefined;
        if (caller and leaf != null) {
            const calls = snapshot.units.values()[job.ticket.index].relocations;
            try testing.expectEqual(1, calls.len);
            try testing.expectEqualStrings(leaf.?, calls[0].target);
            for ([_]u8{ expected, ~expected }) |result| {
                try testing.expectEqual(result, try job.input.execute(&.{}, &.{.{ .arguments = &.{}, .result = result }}, &scratch, 1));
            }
        } else {
            if (!caller) try testing.expectEqualStrings(leaf.?, name);
            try testing.expectEqual(expected, try job.input.execute(&.{}, &.{}, &scratch, 1));
        }
        try testing.expect(try fresh.accept(try job.run()));
    }
    const clean = try fresh.finish();
    defer fresh.gpa.free(clean);
    try testing.expectEqualSlices(u8, clean, image);
}

test "incremental and clean builds agree through loss of demand, error and recovery" {
    const alt = "pub const alt: u8 = 42;";
    const steps = comptime [_]struct { [:0]const u8, ?u8, usize, bool }{
        .{ revision("", "7"), 7, 0, true },
        .{ revision("", "9"), 9, 1, true },
        .{ revision("pub const x = 1;", "9"), 9, 2, true },
        .{ revision("pub extern var other: u8;", "9"), 9, 2, true },
        .{ revision(alt, "9"), 42, 0, false },
        .{ revision(alt, "256"), 42, 1, false },
        .{ revision("", "256"), null, 0, false },
        .{ revision("", "7"), 7, 0, true },
        .{ revision("const alt: u8 = 12;", "7"), 7, 2, true },
        .{ revision(alt, "7"), 42, 0, false },
        .{ revision("pub const alt: u8 = 23;", "7"), 23, 0, false },
        .{ "\n\n" ++ revision("pub const alt: u8 = 23;", "7"), 23, 1, false },
    };
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for (steps, 0..) |step, i| {
        errdefer print("revision {d}\n", .{i});
        const source, const exit, const reused, const needs_leaf = step;
        var fresh = Session.init(s.gpa);
        defer fresh.deinit();
        if (exit == null) {
            try testing.expectError(error.OutOfRange, s.compile(source, "answer"));
            try testing.expectError(error.OutOfRange, fresh.compile(source, "answer"));
            try testing.expectEqualDeep(fresh.diagnostic, s.diagnostic);
            try testing.expectEqual(2, s.diagnostic.?.location.line);
            try testing.expectEqual(23, s.diagnostic.?.location.column);
            try testing.expectEqual(256, s.diagnostic.?.reason.out_of_range.value);
            continue;
        }
        const image = try s.compile(source, "answer");
        defer s.gpa.free(image);
        try testing.expectEqual(null, s.diagnostic);
        try testing.expectEqual(reused, s.committed.?.reused);
        try testing.expectEqual(needs_leaf, s.committed.?.units.contains("root.zig:leaf"));
        try fresh.begin(source, "answer");
        try checkScalarRevision(&fresh, image, exit.?, if (needs_leaf) "root.zig:leaf" else null);
    }
}

test "root scalar reads invalidate only consumers, including through boolean negation" {
    const body =
        \\fn score() u8 { const one = 1; const sum = base + one; return if (sum == 11 and mark == '\'') 42 else 7; }
        \\export fn main() u8 { const enabled = inverted; return if (!enabled) 3 else score(); }
        \\const inverted = !flag;
        \\
    ;
    const steps = [_]struct { [:0]const u8, u8, usize }{
        .{ body ++ "const base = 10; const mark = '\\''; const flag = false;", 42, 0 },
        .{ body ++ "const base = 10; const mark = '\\''; const flag = false; const unused = 99;", 42, 2 },
        .{ body ++ "const base: u8 = 10; const mark = '\\''; const flag = false;", 42, 1 },
        .{ body ++ "const base: u8 = 10; const mark = 'x'; const flag = false;", 7, 1 },
        .{ body ++ "const base: u8 = 11; const mark = 'x'; const flag = false;", 7, 1 },
        .{ body ++ "const base: u8 = 11; const mark = 'y'; const flag = false;", 7, 2 },
        .{ body ++ "const base: u8 = 11; const mark = 'y'; const flag: bool = true;", 3, 0 },
    };
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for (steps, 0..) |step, index| {
        errdefer print("revision {d}\n", .{index});
        const source, const exit, const reused = step;
        const image = try s.compile(source, "main");
        defer s.gpa.free(image);
        try testing.expectEqual(reused, s.committed.?.reused);
        var fresh = Session.init(s.gpa);
        defer fresh.deinit();
        try fresh.begin(source, "main");
        try checkScalarRevision(&fresh, image, exit, if (exit == 3) null else "root.zig:score");
    }
}

test "root constant checks survive failed edits and reject effects" {
    const body = "export fn main() i8 { return value; }\n";
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compile(body ++ "const value: i8 = -128;", "main"));
    try testing.expectError(error.RuntimeArgument, s.compile(body ++ "var state: i8 = -128; const value = state;", "main"));
    try testing.expectEqualStrings("unable to resolve comptime value", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(2, s.diagnostic.?.location.line);
    try testing.expectEqual(37, s.diagnostic.?.location.column);
    try testing.expectError(error.OutOfRange, s.compile(body ++ "const value: i8 = -129;", "main"));
    try testing.expectEqual(-129, s.diagnostic.?.reason.out_of_range.value);
    try testing.expectEqual(2, s.diagnostic.?.location.line);
    try testing.expectEqual(19, s.diagnostic.?.location.column);
    try testing.expectError(error.ComptimeError, s.compile(body ++ "const value: i8 = blk: { @compileLog(42); break :blk -128; };", "main"));
    try testing.expectEqualStrings("@as(comptime_int, 42)\n", s.diagnostic.?.compile_log);
    try testing.expectError(error.TypeMismatch, s.compile(body ++ "const value = true;", "main"));
    try testing.expectEqualStrings("", s.diagnostic.?.compile_log);
    try testing.expectEqual(8, s.diagnostic.?.reason.found_bool.bits);
    try testing.expect(s.diagnostic.?.reason.found_bool.signed);
    try testing.expectEqualStrings("value", body[s.diagnostic.?.span.start..s.diagnostic.?.span.end]);
    try testing.expectError(error.Lowering, s.compile(body, "main"));
    try testing.expect(s.diagnostic.?.reason == .lowering);
    try testing.expectError(error.ExpressionTooDeep, s.compile(body ++ "const value = !flag; const flag = !value;", "main"));
    try testing.expect(s.diagnostic.?.reason == .constant_depth);
    gpa.free(try s.compile(body ++ "const value: i8 = -128;", "main"));
    try testing.expectEqual(1, s.committed.?.reused);
}

test "source locations include the declaration offset only on the first line" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "\nfn a() u8 { return 1; }  ";
    const header = "export fn b() u8 { return ";
    try testing.expectError(error.OutOfRange, s.compile(prefix ++ header ++ "256; }", "b"));
    try testing.expectEqual(2, s.diagnostic.?.location.line);
    try testing.expectEqual(prefix.len + header.len, s.diagnostic.?.location.column);
    try testing.expectError(error.OutOfRange, s.compile(prefix ++ header ++ "\n\n   256; }", "b"));
    try testing.expectEqual(4, s.diagnostic.?.location.line);
    try testing.expectEqual(4, s.diagnostic.?.location.column);
    const image = try s.compile(prefix ++ header ++ "\n\n   12; }", "b");
    defer gpa.free(image);
    const unit = s.committed.?.units.get("b").?;
    try testing.expectEqual(2, unit.line);
    try testing.expectEqual(4, unit.line + unit.rows[0].line_delta);
}

test "executable and object rows follow call instructions through line-only edits" {
    const head = "export fn main() u8 {\n    ping();\n";
    const tail = "    pong();\n    return 7;\n}\nfn ping() void {}\nfn pong() void {}";
    const edits = [_]struct { src: [:0]const u8, reused: usize, lines: [4]i64 }{
        .{ .src = head ++ tail, .reused = 0, .lines = .{ 1, 2, 3, 4 } },
        .{ .src = "\n\n" ++ head ++ tail, .reused = 3, .lines = .{ 3, 4, 5, 6 } },
        .{ .src = head ++ "\n" ++ tail, .reused = 2, .lines = .{ 1, 2, 4, 5 } },
    };
    for ([_]?[]const u8{ "main", null }) |entry| {
        var heap = simulationHeap();
        defer assert(heap.deinit() == 0);
        const gpa = heap.allocator();
        var s = Session.init(gpa);
        defer s.deinit();
        for (edits) |edit| {
            _ = try s.request("root.zig", entry);
            try testing.expectEqual(null, try s.supply(edit.src));
            try s.generate();
            const image = try s.finish();
            defer gpa.free(image);
            try testing.expectEqual(edit.reused, s.committed.?.reused);
            try checkLines(image, edit.lines);
        }
    }
}

test "direct and archived text retain the same line program as in-memory functions" {
    const gpa = testing.allocator;
    const elf = @import("elf");
    const functions = [_]atoms.Atom{
        .{ .name = "leaf", .file = "src/lib.zig", .line = 140, .alignment = 256, .code = "abc", .calls = &.{}, .rows = &.{.{ .offset = 2, .line_delta = 3 }} },
        .{ .name = "lib:helper", .file = "other.zig", .line = 7, .code = "de", .calls = &.{} },
        .{ .name = "last", .file = "src/lib.zig", .line = 23, .alignment = 128, .code = "f", .calls = &.{} },
    };
    // Both optional data relocation sections follow the DWARF sections.
    const pointers = &[_]atoms.Pointer{.{ .offset = 0, .target = "leaf", .encoding = .abs64, .target_offset = 0 }};
    const data = [_]atoms.Data{
        .initialized("table", .rodata, "........", 8, pointers),
        .initialized("slot", .data, "........", 8, pointers),
    };
    for ([_][]const u8{ "short", "a longer caller" }, 0..) |code, i| {
        const caller: atoms.Atom = .{ .name = "main", .file = "app.zig", .line = 9, .code = code, .calls = &.{.call("leaf", 1)} };
        const expected = try elf.link(gpa, &(.{caller} ++ functions), "main");
        defer gpa.free(expected);
        for ([_][]const atoms.Data{ &.{}, data[0..1], data[1..], &data }) |sections| {
            const obj = try elf_relocatable.link(gpa, &functions, sections);
            defer gpa.free(obj);
            const lib = if (i == 1) try Session.writeArchive(gpa, obj, &.{}) else null;
            defer if (lib) |bytes| gpa.free(bytes);
            const direct: []const objects.Input = if (i == 0) &.{.{ .name = "part.o", .bytes = obj }} else &.{};
            const archives: []const objects.Input = if (lib) |bytes| &.{.{ .name = "part.a", .bytes = bytes }} else &.{};
            var result = try objects.resolve(gpa, &.{caller}, direct, archives, "main");
            defer result.deinit();
            const image = try elf.link(gpa, result.atoms, "main");
            defer gpa.free(image);
            try testing.expectEqualSlices(u8, lineSection(expected), lineSection(image));
        }
    }
}

fn lineSection(image: []const u8) []const u8 {
    const Elf = std.elf.Elf64;
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
    const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
    const strings = image[sh[h.shstrndx].offset..];
    for (sh) |s| if (std.mem.eql(u8, std.mem.sliceTo(strings[s.name..], 0), ".debug_line")) return image[s.offset..][0..s.size];
    unreachable;
}

// Decode the writer's DWARF 4 subset independently of IR and relocation offsets.
// The unrelocated object's address base is zero, just like its .text address.
fn checkLines(image: []const u8, expected: [4]i64) !void {
    const Elf = std.elf.Elf64;
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
    const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
    const strings = image[sh[h.shstrndx].offset..];
    const addresses: [4]u64 = for (sh) |section| {
        const name = std.mem.sliceTo(strings[section.name..], 0);
        if (!std.mem.eql(u8, name, ".text")) continue;
        const text = image[section.offset..][0..section.size];
        // A C entry can set up the error trace between its prologue and ping.
        const mov = std.mem.find(u8, text, "\xb0\x07") orelse return error.MissingReturn;
        if (mov < 10 or text[mov - 10] != 0xe8 or text[mov - 5] != 0xe8) return error.MissingCall;
        const start = std.mem.findLast(u8, text[0 .. mov - 10], "\x55\x48\x89\xe5") orelse return error.MissingPrologue;
        const ret = section.addr + mov;
        break .{ section.addr + start, ret - 10, ret - 5, ret };
    } else return error.MissingText;
    var r = Io.Reader.fixed(lineSection(image));
    r.toss(6);
    const header = try r.takeInt(u32, .little);
    r.toss(header);
    try testing.expectEqualSlices(u8, "\x00\x09\x02", try r.take(3));
    var pc = try r.takeInt(u64, .little);
    var line: i64 = 1;
    var actual: [4]i64 = @splat(0);
    while (true) switch (try r.takeByte()) {
        0 => break,
        1 => for (addresses, &actual) |address, *at| {
            if (pc <= address) at.* = line;
        },
        2 => pc += try r.takeLeb128(u64),
        3 => line += try r.takeLeb128(i64),
        else => return error.UnexpectedOpcode,
    };
    try testing.expectEqualSlices(i64, &expected, &actual);
}

test "discard evaluates non-void calls and checks arithmetic on mutable locals" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn check(n: u8) u8 { if (n == 10) unreachable; return n; }
        \\export fn start() u8 {
        \\    var n = @as(u8, number());
        \\    _ = &n;
        \\    const a: u64 = 245;
        \\    _ = &a;
        \\    var b: u8 = a;
        \\    _ = &b;
        \\    _ = check(n);
        \\    _ = b + n;
        \\    return 42;
        \\}
    ;
    inline for (.{ 9, 10, 11 }) |n| {
        const source = std.fmt.comptimePrint("fn number() u8 {{ return {d}; }}", .{n}) ++ body;
        const expected: Outcome = if (n == 10) error.ReachedUnreachable else if (245 + n > 255) error.Overflow else 42;
        try checkSource(&s, source, "start", expected);
    }
}

test "discarded void calls retain only the demanded u0 checks across edits" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const enabled = !skip;
        \\const zero: u0 = 0;
        \\fn checked(n: i8) u0 { return @intCast(n); }
        \\fn check() void { _ = enabled and checked(input) == zero; }
        \\export fn start() u8 { _ = check(); return 42; }
    ;
    const steps = [_]struct { bool, i16, usize }{
        .{ true, 128, 0 },
        .{ true, -1, 2 },
        .{ false, -1, 1 },
        .{ false, 0, 2 },
    };
    inline for (steps) |step| {
        const skip, const input, const hits = step;
        const source = body ++ std.fmt.comptimePrint("const skip = {}; const input: i8 = {d};", .{ skip, input });
        try checkSource(&s, source, "start", if (skip or input == 0) 42 else error.OutOfRange);
        try testing.expectEqual(hits, s.committed.?.reused);
    }
    try testing.expectError(error.ArgumentOutOfRange, s.compile(body ++ "const skip = false; const input: i8 = 128;", "start"));
    try testing.expectEqual(128, s.diagnostic.?.reason.out_of_range.value);
}

test "only explicit discards of supported non-error expressions are accepted" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.UnsupportedExpression, s.compile("export fn start() u8 { var n: u8 = 1; _ = &n.missing; return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, s.compile("fn fail() !void { return error.Bad; } export fn start() u8 { _ = fail(); return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, s.compile("fn f() u8 { return 1; } export fn start() u8 { f(); return 0; }", "start"));
}

test "Debug byte addition traps on overflow only" {
    if (!native) return error.SkipZigTest;
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const root = "export fn start() u8 { return number() + 1; }";
    const safe = try s.compile("fn number() u8 { return 254; } " ++ root, "start");
    defer gpa.free(safe);
    try execute(safe, .{ .exited = 255 });
    const overflow = try s.compile("fn number() u8 { return 255; } " ++ root, "start");
    defer gpa.free(overflow);
    try execute(overflow, .{ .signal = .ILL });
}

test "signed locals retain their sign on both incoming edges and loop iterations" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\export fn choose(x: i8, y: i16) i64 {
        \\    const a = if (x < 0) x else y;
        \\    const b = if (x >= 0) y else x;
        \\    var total: i32 = a + b;
        \\    while (total < -200) { total += 5; }
        \\    return total;
        \\}
        \\export fn start() u8 {
        \\    if (choose(-128, 3) != -196) unreachable;
        \\    if (choose(1, -8) != -16) unreachable;
        \\    return 42;
        \\}
    ;
    try s.begin(source, "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    var scratch: [32]u64 = undefined;
    for (0..256) |bits| {
        const x: i8 = @bitCast(@as(u8, @intCast(bits)));
        var expected: i64 = if (x < 0) x else -8;
        expected *= 2;
        while (expected < -200) expected += 5;
        try testing.expectEqual(@as(u64, @bitCast(expected)), try job.input.execute(&.{ bits, 0xfff8 }, &.{}, &scratch, 64));
    }
    try testing.expect(try s.accept(try job.run()));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
}

test "Debug signed arithmetic and casts trap at the operand boundaries" {
    if (!native) return error.SkipZigTest;
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn calc(x: i8, y: i8) i64 { return x * y - 1; }
        \\fn neg(x: i64) i64 { return -x; }
        \\fn small(x: i64) i8 { return @intCast(x); }
        \\fn unsigned(x: i16) u32 { return @intCast(x); }
        \\fn signed(x: u32) i16 { return @intCast(x); }
        \\export fn start() u8 { return if (
    ;
    const suffix = ") 42 else 1; }";
    const ok = try s.compile(prefix ++ "calc(-63, 2) == -127 and small(-128) < 0 and small(127) > 0 and signed(unsigned(32767)) == 32767" ++ suffix, "start");
    defer gpa.free(ok);
    try execute(ok, .{ .exited = 42 });
    inline for (.{ "calc(-64, 2)", "calc(-128, -1)", "neg(-9223372036854775808)", "small(-129)", "small(128)", "unsigned(-1)", "signed(32768)" }) |expr| {
        const bad = try s.compile(prefix ++ expr ++ " == 0" ++ suffix, "start");
        defer gpa.free(bad);
        try execute(bad, .{ .signal = .ILL });
    }
}

test "u0 truncation and private returns are typed known zeros after evaluation" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn zero() u0 { return 0; }
        \\fn check(x: i8) u8 {
        \\    const a: u0 = @truncate(0);
        \\    const n: usize = 0;
        \\    const b: u0 = @truncate(n);
        \\    var v: u8 = 2;
        \\    _ = &v;
        \\    const z: u0 = @truncate(v);
        \\    const c: u0 = @truncate(x);
        \\    const d: u8 = zero();
        \\    const e: u8 = @truncate(c);
        \\    return if (a == 0 and b == 0 and z == 0 and c == 0 and d == 0 and e == 0) 42 else 1;
        \\}
        \\export fn start() u8 { return
    ;
    const image = try s.compile(prefix ++ " check(-2); }", "start");
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
    try testing.expectError(error.DivisionByZero, s.compile(prefix ++ " @as(u8, 1) / @as(u8, zero()); }", "start"));
    try testing.expectError(error.DivisionByZero, s.compile(prefix ++ " @as(u0, @truncate(1 / 0)); }", "start"));
    try testing.expectError(error.UnsupportedTruncate, s.compile("export fn start() i8 { return @truncate(@as(u0, 0)); }", "start"));
    try testing.expectError(error.OutOfRange, s.compile(prefix ++ " @as(u0, @intCast(1)); }", "start"));
    try testing.expectError(error.OutOfRange, s.compile("fn bad() u0 { return 1; } export fn start() u8 { return bad(); }", "start"));
    try testing.expectError(error.NarrowingReturn, s.compile("fn bad(x: u8) u0 { return x; } export fn start() u8 { return bad(0); }", "start"));
}

test "u0 folding retains checked narrowing and calls even when their results are known" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn checked(x: u64) u0 { return @intCast(x); }
        \\fn signed(x: i8) u8 { return @as(u0, @intCast(x)); }
        \\fn small(x: i8) u8 { return @intCast(x); }
        \\fn drop(x: i8) u0 { return @truncate(small(x)); }
        \\export fn start() u8 { return if (
    ;
    const suffix = " == 0) 42 else 1; }";
    const ok = try s.compile(prefix ++ "checked(0) == 0 and signed(0) == 0 and drop(7) == 0 or drop(-1)" ++ suffix, "start");
    defer gpa.free(ok);
    if (native) try execute(ok, .{ .exited = 42 });
    inline for (.{ "checked(1)", "checked(1099511627776)", "signed(-1)", "drop(-1)" }) |expr| {
        const bad = try s.compile(prefix ++ expr ++ suffix, "start");
        defer gpa.free(bad);
        if (native) try execute(bad, .{ .signal = .ILL });
    }
}

test "signedness invalidates equal-width signatures and constants keep mathematical values" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const root = "export fn start() u8 { return if (take(-1) < 0) 42 else 0; } ";
    try checkSource(&s, root ++ "fn take(x: i8) i8 { return x; }", "start", 42);
    try testing.expectError(error.ArgumentOutOfRange, s.compile(root ++ "fn take(x: u8) i8 { return @intCast(x); }", "start"));
    try checkSource(&s, root ++ "fn take(x: i8) u8 { return if (x < 0) 255 else 0; }", "start", 0);
    try testing.expectEqual(0, s.committed.?.reused);
    try checkSource(&s,
        \\const C = struct { pub const low: i8 = -128; };
        \\export fn start() u8 {
        \\    const n: i64 = C.low + 1;
        \\    return if (n < -126) 42 else 0;
        \\}
    , "start", 42);
    try testing.expectError(error.OutOfRange, s.compile("export fn start() i8 { return -129; }", "start"));
    try testing.expectEqual(-129, s.diagnostic.?.reason.out_of_range.value);
    try testing.expect(s.diagnostic.?.reason.out_of_range.signed);
    try testing.expectError(error.Overflow, s.compile("export fn start() i16 { return @as(i8, -128) - 1; }", "start"));
    try testing.expectError(error.UnsupportedSignedDivision, s.compile(root ++ "fn take(x: i8) i8 { return x / 2; }", "start"));
}

test "multiplication checks or wraps at operand width before widening" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn triple(x: u8) u16 { return x ";
    const suffix = " 3; } export fn start() u8 { return if (triple(100) == 44) 42 else 0; }";
    const wrapped = try s.compile(prefix ++ "*%" ++ suffix, "start");
    defer gpa.free(wrapped);
    const checked = try s.compile(prefix ++ "*" ++ suffix, "start");
    defer gpa.free(checked);
    try testing.expectEqual(1, s.committed.?.reused);
    if (native) {
        try execute(wrapped, .{ .exited = 42 });
        try execute(checked, .{ .signal = .ILL });
    }
    try testing.expectError(error.OutOfRange, s.compile("export fn start() u8 { return 16 *% 16; }", "start"));
    try testing.expectError(error.Overflow, s.compile("export fn start() u8 { return @as(u8, 255) + 1; }", "start"));
    const folded = try s.compile(
        \\fn unused() u8 { return 256; }
        \\export fn start() u8 { return if (@as(u8, 16) *% 16 == 0) @as(u16, 42) else unused(); }
    , "start");
    defer gpa.free(folded);
    try testing.expectEqual(1, s.committed.?.units.count());
}

test "boolean and byte signatures invalidate callers despite identical storage" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { return lib.take(lib.pred(21)); }
    };
    const pred = "pub fn pred(x: u8) bool { if (x == 0) return false; return 100 / x > 2; } ";
    const take = "pub fn take(ok: bool) u8 { return if (ok) 42 else 1; }";
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compileFiles(&.{ root, library(pred ++ take) }, "start");
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
    try testing.expectError(error.UnsupportedCondition, s.compileFiles(&.{ root, library("pub fn pred(x: u8) u8 { return x; } " ++ take) }, "start"));
    try testing.expectError(error.UnsupportedExpression, s.compileFiles(&.{ root, library(pred ++ "pub fn take(ok: u8) u8 { return ok; }") }, "start"));
    const recovered = try s.compileFiles(&.{ root, library(pred ++ take) }, "start");
    defer gpa.free(recovered);
    try testing.expectEqualSlices(u8, image, recovered);
    const bytes = "pub fn pred(x: u8) u8 { return x; } ";
    const integers = try s.compileFiles(&.{ root, library(bytes ++ "pub fn take(ok: u8) u8 { return ok; }") }, "start");
    defer gpa.free(integers);
    try testing.expectError(error.UnsupportedCondition, s.compileFiles(&.{ root, library(bytes ++ take) }, "start"));
}

test "a narrowing argument follows its imported parameter across revisions" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn number() u32 { return 298; }
        \\export fn start() u8 {
        \\    const n = lib.take(@intCast(number()));
        \\    return @truncate(n);
        \\}
    };
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ u16, u8 }) |T| {
        const lib = library("pub fn take(n: " ++ @typeName(T) ++ ") u32 { return n; }");
        try checkFiles(&s, &.{ root, lib }, "start", if (std.math.cast(T, 298)) |n| @as(u8, @truncate(n)) else error.OutOfRange);
    }
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.OutOfRange, s.compile("export fn start() u8 { return @intCast(256); }", "start"));
}

test "explicit panic dispatch follows the current root and forwards the message" {
    if (!native) return error.SkipZigTest;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const trigger =
        \\fn stop(msg: []const u8) noreturn { @panic(msg); }
        \\export fn start() u8 { stop("stop"); }
    ;
    const legacy =
        \\pub fn panic(msg: []const u8, trace: ?*anyopaque, addr: ?usize) noreturn {
        \\    if (msg.len == 4 and msg[2] == 'o' and trace != null and addr == null) @breakpoint();
        \\    @trap();
        \\}
    ;
    const modern =
        \\pub const panic = struct {
        \\    pub fn call(msg: []const u8, addr: ?usize) noreturn {
        \\        if (msg.len == 4 and msg[0] == 's' and addr == null) @breakpoint();
        \\        @trap();
        \\    }
        \\};
    ;
    inline for (.{ "", legacy, modern, "" }) |handler| {
        const image = try s.compile(handler ++ trigger, "start");
        defer testing.allocator.free(image);
        try execute(image, .{ .signal = if (handler.len == 0) .ILL else .TRAP });
    }
}

test "a runtime breakpoint raises SIGTRAP only on the taken edge" {
    if (!native) return error.SkipZigTest;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn hit(enabled: bool) u8 {
        \\    if (enabled) @breakpoint();
        \\    return 42;
        \\}
    ;
    const skipped = try s.compile(prefix ++ "export fn start() u8 { return hit(false); }", "start");
    defer testing.allocator.free(skipped);
    try execute(skipped, .{ .exited = 42 });
    const taken = try s.compile(prefix ++ "export fn start() u8 { return hit(true); }", "start");
    defer testing.allocator.free(taken);
    try execute(taken, .{ .signal = .TRAP });
}

test "division clears high product bits and checks zero at the first known stage" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn ratio(x: u8, y: u8) u8 {
        \\    const a = x *% 3;
        \\    const b = y *% 3;
        \\    return a / b + a % b;
        \\}
    ;
    // 300 and 261 become 44 and 5. The quotient is 8 and the remainder is 4.
    const image = try s.compile(prefix ++ "export fn start() u8 { return ratio(100, 87); }", "start");
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 12 });
    const trap = try s.compile(prefix ++ "export fn start() u8 { return ratio(100, 0); }", "start");
    defer gpa.free(trap);
    if (native) try execute(trap, .{ .signal = .ILL });
    try testing.expectError(error.DivisionByZero, s.compile("export fn start() u8 { return 10 % 0; }", "start"));
    try testing.expectError(error.DivisionByZero, s.compile("fn f(x: u8) u8 { return x / (@as(u8, 1) - 1); } export fn start() u8 { return f(3); }", "start"));
    try testing.expectEqual(.division_by_zero, s.diagnostic.?.reason);
}

test "unary diagnostics precede vector ABI rejection without enabling that ABI" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn f(x: @Vector(4, u32)) @Vector(4, u32) { return ";
    _ = try s.requestLibrary("root.zig");
    try testing.expectError(error.TypeMismatch, s.supply(prefix ++ "-(-%x); }"));
    try testing.expectEqual(prefix.len + 1, s.diagnostic.?.location.column);
    try testing.expectEqualStrings("negation of type '@Vector(4, u32)'", s.diagnostic.?.reason.lowering);
    _ = try s.requestLibrary("root.zig");
    try testing.expectError(error.UnsupportedSignature, s.supply(prefix ++ "-%x; }"));
}

test "saturation, masks, joined products and typed locals use the operand width before widening" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const image = try s.compile(
        \\fn saturate(x: u8, y: u8) u16 {
        \\    if (x +| y != 255) return 1;
        \\    if (y -| x != 0) return 2;
        \\    return x *| 2;
        \\}
        \\fn clamped() u8 { return if (saturate(200, 100) == 255) @as(u8, 250) +| 10 else 0; }
        \\fn mask(x: u8, y: u8) u32 {
        \\    if (@bitReverse(x) != 0x55) return 4;
        \\    if (@byteSwap(@as(u16, y)) != 0xcc00) return 5;
        \\    if (@bitReverse(@as(u32, y)) != 0x33000000) return 6;
        \\    if (@byteSwap(@as(u32, 0x12345678)) != 0x78563412) return 7;
        \\    if (@as(u32, ~x) != 0x55) return 3;
        \\    if ((x & y) != 0x88) return 1;
        \\    if ((x | y) != 0xee) return 2;
        \\    return (((x ^ y) & 0x3f) | 0x80) ^ 0x8c;
        \\}
        \\fn mixed(x: u8, y: u16) u16 {
        \\    const a = if (x == 100) x *% 3 else y;
        \\    const b = if (x == 100) y else x *% 3;
        \\    return a + b;
        \\}
        \\fn byte() u8 { return 255; }
        \\export fn start() u8 {
        \\    if (clamped() != 255) return 1;
        \\    if (mask(0xaa, 0xcc) != 42) return 2;
        \\    if (mixed(100, 1000) != 1044) return 3;
        \\    if (mixed(101, 1000) != 1047) return 4;
        \\    const wide: u16 = byte();
        \\    const narrow: u8 = 255;
        \\    if (wide + 1 != 256) return 5;
        \\    return narrow +% 43;
        \\}
    , "start");
    defer heap.allocator().free(image);
    if (native) try execute(image, .{ .exited = 42 });
    try testing.expectError(error.OutOfRange, s.compile("export fn start() u8 { return 16 *| 16; }", "start"));
    try testing.expectError(error.OutOfRange, s.compile("export fn start() u16 { const x: u8 = 256; return x; }", "start"));
    try testing.expectError(error.UntypedBitNot, s.compile("export fn start() u8 { return ~42; }", "start"));
    try testing.expectEqual(32, s.diagnostic.?.location.column);
    try testing.expectError(error.UntypedReversal, s.compile("export fn start() u8 { return @bitReverse(42); }", "start"));
    try testing.expectError(error.UntypedReversal, s.compile("export fn start() u8 { return @byteSwap(42); }", "start"));
    try testing.expectError(error.Overflow, s.compile("export fn start() u8 { return @bitReverse(@as(u8, 1)) + 128; }", "start"));
}

test "pointer-sized words preserve their high bits through swaps, calls and casts" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn id(x: usize) usize { return x; }
        \\fn mix(a: u64, b: u64, turns: u8) u64 {
        \\    var left = a;
        \\    var right = b;
        \\    var n = turns;
        \\    while (n > 0) : (n -= 1) {
        \\        const old = left;
        \\        left = right;
        \\        right = old;
        \\    }
        \\    return id(left) - right;
        \\}
        \\export fn start() u8 {
        \\    const difference = mix(0x7ffffffffffffff0, 0x800000000000001a, 3);
        \\    if (id(0x8000000000000000) *| 2 != 0xffffffffffffffff) return 9;
        \\    if (@bitReverse(id(1)) != 0x8000000000000000) return 8;
        \\    if (id(0xffffffffffffffff) / 0x100000000 != 0xffffffff) return 7;
        \\    return @intCast(difference);
        \\}
    ;
    const image = try s.compile(source, "start");
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
    try testing.expectError(error.Overflow, s.compile("export fn start() u64 { return @as(u64, 0x8000000000000000) * 2; }", "start"));
    const narrow = try s.compile("fn id(x: usize) usize { return x; } export fn start() u8 { return @intCast(id(0x10000002a)); }", "start");
    defer gpa.free(narrow);
    if (native) try execute(narrow, .{ .signal = .ILL });
}

test "failed or cancelled revisions cannot publish, and signatures are dependencies" {
    const root = "export fn start() u8 { return other(); }";
    const base = root ++ "fn other() u8 { return 5; }";
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const original = try s.compile(base, "start");
    defer gpa.free(original);
    try testing.expectError(error.NarrowingReturn, s.compile(root ++ "fn other() u16 { return 5; }", "start"));
    try testing.expectError(error.NarrowingReturn, s.compile(root ++ "fn other() i17 { return 5; }", "start"));
    try testing.expectError(error.NarrowingReturn, s.compile(root ++ "fn other() i65 { return 5; }", "start"));
    try testing.expectError(error.UnsupportedSignature, s.compile(root ++ "fn other() ?u256 { return 5; }", "start"));
    try testing.expectError(error.TypeMismatch, s.compile(root ++ "fn other() ?u8 { return null; }", "start"));
    try testing.expectError(error.Syntax, s.compile(base ++ "fn unused() u8 { return (; }", "start"));
    try s.begin("export fn start() u8 { return other(5, 3); } fn other(a: u8, b: u8) u8 { return a - b; }", "start");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const late = (try s.next(worker.allocator())).?;
    try testing.expectEqual(2, late.input.arguments.len);
    try testing.expectError(error.Pending, s.finish());
    try testing.expectError(error.Busy, s.begin(base, "start"));
    s.cancel();
    try s.begin(root ++ "fn other() u8 { return 3; }", "start");
    const current = (try s.next(worker.allocator())).?;
    try testing.expect(!try s.accept(try late.run()));
    const completion = try current.run();
    try testing.expect(try s.accept(completion));
    try testing.expect(!try s.accept(completion));
    s.cancel();
    const recovered = try s.compile(base, "start");
    defer gpa.free(recovered);
    try testing.expectEqual(2, s.committed.?.reused);
    try testing.expectEqualSlices(u8, original, recovered);
}

test "archive indexes only definitions and extracts duplicate basenames independently" {
    const gpa = testing.allocator;
    const obj = try elf_relocatable.link(gpa, &.{
        .{ .name = "root:f", .file = "a", .line = 1, .code = "\xe8....\xc3", .calls = &.{.call("external", 1)} },
        .{ .name = "api", .file = "a", .line = 2, .code = "\xc3", .calls = &.{} },
    }, &.{ .rodata("root:d", "x", 1), .bss("zero", 8, 8) });
    defer gpa.free(obj);
    const leaf = try elf_relocatable.link(gpa, &.{.{ .name = "leaf", .file = "b", .line = 1, .code = "\xc3", .calls = &.{} }}, &.{});
    defer gpa.free(leaf);
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestLibrary("root.zig");
    try testing.expectEqual(null, try s.supply("extern fn leaf() void; export fn start() void { leaf(); }"));
    try s.generate();
    const image = try s.finishWithInputs(&.{ .{ .name = "a/x.o", .bytes = obj }, .{ .name = "b/x.o", .bytes = leaf } }, &.{});
    defer gpa.free(image);
    const index = image[68..];
    try testing.expectEqual(4, std.mem.readInt(u32, index[0..4], .big));
    try testing.expectStringStartsWith(index[20..], "start\x00api\x00zero\x00leaf\x00");
    var result = try objects.resolve(gpa, &.{}, &.{}, &.{.{ .name = "lib.a", .bytes = image }}, "start");
    defer result.deinit();
    try testing.expectEqual(2, result.atoms.len);
    try testing.expectEqualStrings("leaf", result.atoms[1].name);
}

test "archive edits move the requested export and retire its old neighbor" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const alloc = heap.allocator();
    var producer = Session.init(alloc);
    defer producer.deinit();
    var consumer = Session.init(alloc);
    defer consumer.deinit();
    const main = "export fn main() u8 { return api(); }";
    const caller = "extern fn api() u8;" ++ main;
    const api = "export fn api() u8 { return hook(); }";
    const hook = "export fn hook() u8 { return 42; }";
    const before = "export fn z() u8 { return 3; }" ++ api;
    const after = api ++ "export fn aa() u8 { return 9; }";
    const external = "extern fn hook() u8;";
    // Count, two member offsets (86 or 88), then six name bytes or seven plus a NUL pad.
    const edits = [_]struct { [:0]const u8, [:0]const u8, []const u8 }{
        .{ external ++ before, main ++ hook ++ before, "18        `\n\x00\x00\x00\x02\x00\x00\x00\x56\x00\x00\x00\x56z\x00api\x00" },
        .{ external ++ after, main ++ hook ++ after, "20        `\n\x00\x00\x00\x02\x00\x00\x00\x58\x00\x00\x00\x58api\x00aa\x00\x00" },
    };
    for (edits, 0..) |edit, i| {
        const src, const whole, const index = edit;
        _ = try producer.request("root.zig", null);
        try testing.expectEqual(null, try producer.supply(src));
        try producer.generate();
        const obj = try producer.finish();
        defer alloc.free(obj);
        try testing.expectEqual(i, producer.committed.?.reused);
        _ = try producer.requestLibrary("root.zig");
        try testing.expectEqual(null, try producer.supply(src));
        try testing.expectEqual(null, try producer.next(alloc));
        const lib = try producer.finish();
        defer alloc.free(lib);
        try testing.expectEqualSlices(u8, index, lib[56..][0..index.len]);
        try testing.expectEqualSlices(u8, obj, lib[56 + index.len + 60 ..]);

        const archives = [_]Session.LinkInput{
            .{ .name = "lib.a", .bytes = lib },
            .{ .name = "unneeded.a", .bytes = "invalid" },
        };
        if (i == 1) {
            try consumer.begin("extern fn z() u8; export fn main() u8 { return z(); }" ++ hook, "main");
            try consumer.generate();
            try testing.expectError(error.MissingSymbol, consumer.finishWithInputs(&.{}, archives[0..1]));
        }
        try consumer.begin(caller ++ hook, "main");
        if (i == 1) try testing.expect(consumer.state == .relink);
        try consumer.generate();
        const image = try consumer.finishWithInputs(&.{}, &archives);
        defer alloc.free(image);
        // A single compilation has the same functions and call destinations,
        // without any archive search, undefined symbols or ELF input relocations.
        var clean = Session.init(alloc);
        defer clean.deinit();
        const expected = try clean.compile(whole, "main");
        defer alloc.free(expected);
        try testing.expectEqualSlices(u8, expected, image);
    }
}

test "object relinks reuse exports and local calls without bypassing executable entry checks" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const exports = "export fn a() u8 { return leaf(); } export fn b() u8 { return a(); }";
    const src = exports ++ "fn leaf() u8 { return 7; }";
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(src));
    try s.generate();
    const first = try s.finish();
    defer gpa.free(first);
    const Elf = std.elf.Elf64;
    try testing.expect(std.mem.bytesAsValue(Elf.Ehdr, first[0..@sizeOf(Elf.Ehdr)]).type == .REL);
    try testing.expectError(error.MissingEntry, s.compile(src, "main"));

    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(src));
    try testing.expect(s.state == .relink);
    const again = try s.finish();
    defer gpa.free(again);
    try testing.expectEqualSlices(u8, first, again);
    try testing.expectEqual(3, s.committed.?.reused);

    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(exports ++ "fn leaf() u8 { return 8; }"));
    try s.generate();
    const edited = try s.finish();
    defer gpa.free(edited);
    try testing.expect(!std.mem.eql(u8, first, edited));
    try testing.expectEqual(2, s.committed.?.reused);
}

test "identical inputs relink without borrowing caller storage or changing the baseline on cancel" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const src = "export fn a() u8 { return 7; } export fn b() u8 { return 8; }";
    var buf = src.*;
    try s.begin(&buf, "a");
    @memset(&buf, ' ');
    try s.generate();
    const first = try s.finish();
    defer gpa.free(first);
    try s.begin(src, "a");
    try testing.expect(s.state == .relink);
    try testing.expectEqual(null, try s.next(testing.failing_allocator));
    try testing.expectError(error.Busy, s.begin(src, "b"));
    s.cancel();
    try testing.expectEqual(0, s.committed.?.reused);
    try testing.expectError(error.MissingEntry, s.compile(src, "other"));
    const second = try s.compile(src, "b");
    defer gpa.free(second);
    try testing.expect(!std.mem.eql(u8, first, second));
    try compareFresh(gpa, src, "b", second);
    const again = try s.compile(src, "b");
    defer gpa.free(again);
    try testing.expectEqualSlices(u8, second, again);
    try testing.expectEqual(2, s.committed.?.reused);
}

const importing: Session.Source = .{ .path = "root.zig", .bytes =
    \\const lib = @import("lib.zig");
    \\export fn answer() u8 { return lib.leaf() + 1; }
};

fn library(bytes: [:0]const u8) Session.Source {
    return .{ .path = "lib.zig", .bytes = bytes };
}

test "the session requests each reachable sibling once and releases the driver's input" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const cycle = "const root = @import(\"app.zig\"); pub fn leaf() u8 { return 31; }";
    try testing.expectError(error.NotRequested, s.supply(cycle));
    var root = "app.zig".*;
    const first = try s.request(&root, "answer");
    @memset(&root, 'x');
    try testing.expectEqualStrings("app.zig", first);
    var input = importing.bytes[0..importing.bytes.len :0].*;
    const second = (try s.supply(&input)).?;
    @memset(&input, ' ');
    try testing.expectEqualStrings("lib.zig", second);
    try testing.expectError(error.Busy, s.request("other.zig", "answer"));
    try testing.expectError(error.Pending, s.finish());
    try testing.expectEqual(null, try s.next(testing.failing_allocator));
    try testing.expectEqual(null, try s.supply(cycle));
    try testing.expectError(error.NotRequested, s.supply(cycle));
    try s.generate();
    const initial = try s.finish();
    defer gpa.free(initial);
    try testing.expectEqual(2, s.committed.?.files.parsed);
    for (0..2) |cut| {
        _ = try s.request("app.zig", "answer");
        if (cut == 1) _ = try s.supply(importing.bytes);
        s.cancel();
        try testing.expectError(error.NotRequested, s.supply(cycle));
        _ = try s.request("app.zig", "answer");
        _ = try s.supply(importing.bytes);
        try testing.expectEqual(null, try s.supply(cycle));
        try testing.expect(s.state == .relink);
        const again = try s.finish();
        defer gpa.free(again);
        try testing.expectEqualSlices(u8, initial, again);
    }
    _ = try s.request("app.zig", "answer");
    try testing.expectError(error.UnsupportedImport, s.supply("const bad = @import(\"../outside.zig\");"));
    try testing.expect(s.state == .idle);
}

test "frontend diagnostics outlive failed discovery until the next request" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("app.zig", "answer");
    _ = try s.supply(importing.bytes);
    try testing.expectError(error.Syntax, s.supply("\npub fn leaf("));
    try testing.expectEqualStrings("lib.zig", s.diagnostic.?.file);
    try testing.expect(s.diagnostic.?.reason == .syntax);
    try testing.expectEqual(2, s.diagnostic.?.location.line);
    try testing.expectEqual(13, s.diagnostic.?.location.column);
    try testing.expectEqual(13, s.diagnostic.?.span.main);
    var buf: [128]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try s.diagnostic.?.write(&w);
    try testing.expectEqualStrings("lib.zig:2:13: error: expected type expression, found 'EOF'\n", w.buffered());
    _ = try s.request("app.zig", "answer");
    try testing.expectEqual(null, s.diagnostic);
    try testing.expectError(error.Lowering, s.supply("pub fn leaf() u8 { var a = 1; return 1; }"));
    try testing.expectEqualStrings("app.zig", s.diagnostic.?.file);
    try testing.expect(s.diagnostic.?.reason == .lowering);
    try testing.expectEqual(24, s.diagnostic.?.location.column);
    w = Io.Writer.fixed(&buf);
    try s.diagnostic.?.writeMessage(&w);
    try testing.expectEqualStrings("unused local variable\n", w.buffered());
    s.cancel();
    try testing.expectEqual(null, s.diagnostic);
}

test "frontend errors and notes match Zig Debug even after releasing the input" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, anyerror, []const u8 }{
        .{ "const a = 1;\nconst a = 2;", error.Lowering, "app.zig:1:7: error: duplicate struct member name 'a'\n" ++
            "app.zig:2:7: note: duplicate name here\n" ++
            "app.zig:1:1: note: struct declared here\n" },
        .{ "const S = struct {\n a: u8,\n const x = 1;\n b: u8,\n};", error.Syntax, "app.zig:3:2: error: declarations are not allowed between container fields\n" ++
            "app.zig:2:2: note: field before declarations here\n" ++
            "app.zig:4:2: note: field after declarations here\n" },
        .{ "test missing {}", error.Lowering, "app.zig:1:6: error: use of undeclared identifier 'missing'\n" },
        .{ "const name = \"abc", error.Syntax, "app.zig:1:18: error: string literal contains invalid byte: '\\x00'\n" },
    }) |case| {
        _ = try s.requestTests("app.zig", &.{});
        {
            const bytes = try gpa.dupeSentinel(u8, case[0], 0);
            defer gpa.free(bytes);
            try testing.expectError(case[1], s.supply(bytes));
        }
        var buf: [256]u8 = undefined;
        var w = Io.Writer.fixed(&buf);
        try s.diagnostic.?.write(&w);
        try testing.expectEqualStrings(case[2], w.buffered());
    }
}

test "alignment errors point at the declared expression even through calls and type queries" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.OutOfRange, s.supply(
        \\extern fn foo() align(3) void;
        \\const data: [100]u8 align(5) = undefined;
        \\export fn a() void { return foo(); }
        \\export fn b() usize { return @sizeOf(@TypeOf(data)); }
        \\export fn c() void { var l: u8 align(0) = 0; _ = &l; }
        \\export fn d() void { _ = @as(struct { f: i32 align(0) }, undefined); }
        \\export fn e() usize { return @sizeOf(union { x: u8, y: i32 align(7) }); }
    ));
    for ([_][]const u8{
        "obj.zig:1:23: error: alignment value '3' is not a power of two\n",
        "obj.zig:2:27: error: alignment value '5' is not a power of two\n",
        "obj.zig:5:38: error: alignment must be >= 1\n",
        "obj.zig:6:52: error: alignment must be >= 1\n",
        "obj.zig:7:66: error: alignment value '7' is not a power of two\n",
    }, 0..) |expected, i| {
        var buf: [128]u8 = undefined;
        var w = Io.Writer.fixed(&buf);
        try s.diagnosticAt(i).?.write(&w);
        try testing.expectEqualStrings(expected, w.buffered());
    }
    try testing.expect(s.diagnosticAt(5) == null);
}

test "alignment errors survive a bad export and use the alignment operand" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.OutOfRange, s.supply(
        \\var n: u29 = 4;
        \\export fn a() void { _ = *align(0) u8; }
        \\export fn b() align(3) void {}
        \\export fn c() void { _ = []align(false) u16; }
        \\export fn d() void { _ = *align(@as(f32, 2.5)) u8; }
        \\export fn e() u8 { const x: u8 align(n), const y = .{ 1, 2 }; return x | y; }
    ));
    var buf: [512]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    var i: usize = 0;
    while (s.diagnosticAt(i)) |d| : (i += 1) try d.write(&w);
    try testing.expectEqualStrings(
        \\obj.zig:2:33: error: alignment must be >= 1
        \\obj.zig:3:21: error: alignment value '3' is not a power of two
        \\obj.zig:4:34: error: expected type 'u29', found 'bool'
        \\obj.zig:5:33: error: fractional component prevents float value '2.5' from coercion to type 'u29'
        \\obj.zig:6:38: error: unable to resolve comptime value
        \\obj.zig:6:38: note: alignment must be comptime-known
        \\
    , w.buffered());
}

test "comptime alignment casts check the target address and preserve its bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\comptime { const x: *align(1) u16 = @ptrFromInt(0x1a); const y: *align(8) u16 = @alignCast(x); _ = y; }
    ));
    var buf: [128]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try s.diagnostic.?.write(&w);
    try testing.expectEqualStrings("obj.zig:1:92: error: pointer address 0x1A is not aligned to 8 bytes\n", w.buffered());
    _ = try s.request("obj.zig", null);
    _ = try s.supply(
        \\comptime {
        \\    const x: *align(1) u16 = @ptrFromInt(0x18);
        \\    const y: *align(8) u16 = @alignCast(x);
        \\    if (@intFromPtr(y) != 24) @compileError("changed address");
        \\}
    );
}

test "object diagnostics follow export order across a failed edit and revert" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const good = "export fn keep() u8 { return 7; }\n";
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    try testing.expectEqual(null, try s.supplyAndGenerate(good));
    const before = try s.finish();
    defer gpa.free(before);

    var source: Io.Writer.Allocating = .init(gpa);
    defer source.deinit();
    try source.writer.writeAll(good);
    for (0..65) |i| try source.writer.print("export fn bad{d}() void {{ @compileError(\"bad{d}\"); }}\n", .{ i, i });
    for ([_]usize{ 1, 64 }, [_]bool{ false, true }) |count, collect| {
        s.collect_object_errors = collect;
        _ = try s.request("obj.zig", null);
        try testing.expect(s.diagnosticAt(0) == null and s.diagnosticAt(1) == null);
        {
            const bytes = try gpa.dupeSentinel(u8, source.written(), 0);
            defer gpa.free(bytes);
            try testing.expectError(error.ComptimeError, s.supply(bytes));
        }
        try testing.expect(s.state == .idle);
        for (0..count) |i| {
            const d = s.diagnosticAt(i).?;
            try testing.expectEqual(i + 2, d.location.line);
            var buf: [16]u8 = undefined;
            try testing.expectEqualStrings(try std.mem.print(&buf, "bad{d}", .{i}), d.reason.lowering);
        }
        try testing.expect(s.diagnosticAt(count) == null);
    }
    _ = try s.request("obj.zig", null);
    try testing.expect(s.diagnosticAt(0) == null and s.diagnosticAt(1) == null);
    try testing.expectEqual(null, try s.supply(good));
    try testing.expect(s.state == .relink);
    const after = try s.finish();
    defer gpa.free(after);
    try testing.expectEqualSlices(u8, before, after);
}

test "compile logs discard a partial unit on embed retry and keep earlier units" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("obj.zig", null);
    try testing.expectEqualStrings("data", (try s.supply(
        \\comptime { @compileLog(4); }
        \\export fn lazy() usize { @compileLog(9); return @embedFile("data").len; }
    )).?);
    try testing.expect(s.diagnostic == null);
    try testing.expectError(error.ComptimeError, s.supply("bytes"));
    try testing.expectEqualStrings("@as(comptime_int, 4)\n@as(comptime_int, 9)\n", s.diagnostic.?.compile_log);
    try testing.expectEqual(1, s.diagnostic.?.notes.len);
}

test "mixed frontend errors keep their notes and publish atomically" {
    const Scenario = struct {
        fn run(a: Allocator) !void {
            var s = Session.init(a);
            defer s.deinit();
            s.collect_object_errors = true;
            _ = try s.request("obj.zig", null);
            _ = s.supply(
                \\export fn f(n: u8) void { _ = @intCast(n); }
                \\export fn g() void { _ = unknown; }
                \\export fn h() void { var n: u8 = 1; _ = n; }
                \\export fn k() void { @compileError("body"); }
                \\comptime { @compileError("check"); }
            ) catch |err| {
                try testing.expect(s.state == .idle);
                if (err == error.OutOfMemory) {
                    try testing.expect(s.diagnosticAt(0) == null and s.diagnosticAt(1) == null);
                    return err;
                }
                try testing.expectEqual(error.Lowering, err);
                try testing.expectEqual(3, s.frontend_count);
                try testing.expect(s.diagnosticAt(4) != null and s.diagnosticAt(5) == null);
                var buf: [512]u8 = undefined;
                var w = Io.Writer.fixed(&buf);
                for (0..5) |i| try s.diagnosticAt(i).?.write(&w);
                try testing.expectEqualStrings(
                    "obj.zig:1:31: error: @intCast must have a known result type\n" ++
                        "obj.zig:1:31: note: use @as to provide explicit result type\n" ++
                        "obj.zig:2:26: error: use of undeclared identifier 'unknown'\n" ++
                        "obj.zig:3:26: error: local variable is never mutated\n" ++
                        "obj.zig:3:26: note: consider using 'const'\n" ++
                        "obj.zig:5:12: error: check\n" ++
                        "obj.zig:4:22: error: body\n",
                    w.buffered(),
                );
                return;
            };
            return error.ExpectedDiagnostic;
        }
    };
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    try testing.checkAllAllocationFailures(heap.allocator(), Scenario.run, .{});
}

test "partial ZIR diagnoses demanded constants but never continues past parse errors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.Lowering, s.supply(
        \\const broken = missing;
        \\const used: i16 = "a\x42cd";
        \\const unused: u8 = "unused";
        \\comptime { _ = broken; @compileError("dependent"); }
        \\comptime { _ = used; @compileError("unreached"); }
    ));
    try testing.expectEqualStrings("use of undeclared identifier 'missing'", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("expected type 'i16', found '*const [4:0]u8'", s.diagnosticAt(1).?.reason.lowering);
    try testing.expect(s.diagnosticAt(2) == null);
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.Syntax, s.supply("comptime { @compileError(\"hidden\"); }\nconst broken = ;"));
    try testing.expect(s.diagnostic.?.reason == .syntax and s.diagnosticAt(1) == null);
}

test "partial ZIR keeps the comptime call site and skips abandoned switch payloads" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.Lowering, s.supply(
        \\const T = Build(u8);
        \\fn Build(comptime E: type) type {
        \\    const bad = @compileError("inside");
        \\    _ = E;
        \\    return struct { field: bad };
        \\}
        \\export fn broken() void { switch (0) { else => |*_| {}, } }
        \\export fn run() void { const x: T = undefined; _ = x; }
    ));
    try testing.expectEqual(2, s.frontend_count);
    var buf: [128]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try s.diagnosticAt(2).?.write(&w);
    try testing.expectEqualStrings("obj.zig:3:17: error: inside\nobj.zig:1:16: note: called at comptime here\n", w.buffered());
    try testing.expect(s.diagnosticAt(3) == null);
}

test "cast diagnostics keep separate result locations and stop at explicit types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.Lowering, s.supply(
        \\export fn f(n: u8) void { _ = @intCast(n); }
        \\export fn g() void { const x: u8, const y: u8 = @intCast(4); _ = x + y; }
    ));
    try testing.expectEqual(1, s.diagnosticAt(0).?.notes.len);
    const destructure = s.diagnosticAt(1).?;
    try testing.expectEqual(2, destructure.notes.len);
    try testing.expectEqual(47, destructure.notes[0].location.column);
    try testing.expectEqual(49, destructure.notes[1].location.column);

    _ = try s.request("obj.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\fn accept(_: anytype) void {}
        \\export fn f(n: u8) void { accept(.{ .v = .{ .field = @intCast(n) } }); }
        \\export fn g(n: u8) void { const p: *const anyopaque = &.{ .v = @floatFromInt(n) }; _ = p; }
    ));
    const generic = s.diagnosticAt(0).?;
    try testing.expectEqualStrings("@intCast must have a known result type", generic.reason.lowering);
    try testing.expectEqual(33, generic.notes[0].location.column);
    const pointer = s.diagnosticAt(1).?;
    try testing.expectEqualStrings("result type is unknown due to opaque pointer type", pointer.notes[0].message);
    try testing.expectEqual(57, pointer.notes[0].location.column);
    try testing.expectEqual(64, pointer.notes[1].location.column);

    _ = try s.request("obj.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\fn accept(_: anytype) void {}
        \\export fn f(n: u8) void { accept(@as(u32, @intCast(n))); }
        \\export fn g(n: u8) void { const p: *const anyopaque = &@as(u32, @intCast(n)); _ = p; }
    ));
    try testing.expect(s.diagnosticAt(0) == null and s.diagnosticAt(1) == null);
}

test "failed object checks skip unavailable files without losing later diagnostics" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.ComptimeError, s.supply(
        \\comptime { @compileLog(1); @compileError("first"); }
        \\comptime { @compileLog(2); _ = @embedFile("data").len; }
        \\comptime { @compileLog(3); @compileError("last"); }
    ));
    try testing.expectEqualStrings("first", s.diagnosticAt(0).?.reason.lowering);
    try testing.expectEqualStrings("", s.diagnosticAt(0).?.compile_log);
    try testing.expectEqual(3, s.diagnosticAt(1).?.location.line);
    try testing.expectEqualStrings("last", s.diagnosticAt(1).?.reason.lowering);
    try testing.expectEqualStrings("@as(comptime_int, 1)\n@as(comptime_int, 3)\n", s.diagnosticAt(1).?.compile_log);
    try testing.expect(s.diagnosticAt(2) == null);
    _ = try s.request("obj.zig", null);
    try testing.expectEqualStrings("data", (try s.supply("comptime { _ = @embedFile(\"data\").len; }")).?);
    try testing.expect(s.diagnosticAt(0) == null);
}

test "failed object checks resolve local field loads without loading the callee" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.MissingMember, s.supply(
        \\const S = struct { a: u8, b: u8 = 3 };
        \\export fn first() void { var v: S = undefined; v.bad = 3; }
        \\export fn second() void {
        \\    const T = struct { fn method() void {} };
        \\    const v: T = undefined;
        \\    @import("std").debug.print("{}{}", .{ v.method, v.method });
        \\}
        \\fn unused() void { _ = S{ .bad = 1 }; }
    ));
    try testing.expectEqualStrings("no field named 'bad' in struct 'obj.S'", s.diagnosticAt(0).?.reason.lowering);
    const d = s.diagnosticAt(1).?;
    try testing.expectEqualStrings("no field named 'method' in struct 'obj.second.T'", d.reason.lowering);
    try testing.expectEqual(6, d.location.line);
    try testing.expectEqual(4, d.notes[0].location.line);
    try testing.expect(s.diagnosticAt(2) == null);
}

test "missing fields preserve declaration and comptime call sites" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_][:0]const u8{
        "const R = struct { a: u8, b: comptime_int,\nfn run() R { return .{ .a = 2 }; } };\ncomptime { _ = R.run(); }",
        "const R = struct { a: u8, b: u8 = 7 };\nfn run() u8 { const s = R{.a=2}; return s.bad; }\ncomptime { _ = run(); }",
    }) |source| {
        _ = try s.requestLibrary("root.zig");
        try testing.expectError(error.MissingMember, s.supply(source));
        const d = s.diagnostic.?;
        try testing.expectEqual(2, d.location.line);
        try testing.expectEqual(2, d.notes.len);
        try testing.expectEqualStrings("struct declared here", d.notes[0].message);
        try testing.expectEqual(1, d.notes[0].location.line);
        try testing.expectEqualStrings("called at comptime here", d.notes[1].message);
        try testing.expectEqual(3, d.notes[1].location.line);
    }
}

test "object diagnostics skip unavailable embeds and survive allocation failure atomically" {
    const Scenario = struct {
        fn run(a: Allocator) !void {
            var s = Session.init(a);
            defer s.deinit();
            s.collect_object_errors = true;
            _ = try s.request("obj.zig", null);
            _ = s.supply(
                \\export fn first() void { @compileLog(15); @compileError("first"); }
                \\export fn lazy() usize { @compileLog(20); return @embedFile("data").len; }
                \\export fn second(x: @Vector(4, u32)) @Vector(4, u32) { return -x; }
                \\export fn third(x: [10]u8) void { _ = x; }
                \\export fn last() void { @compileLog(30); }
            ) catch |err| {
                try testing.expect(s.state == .idle);
                if (err == error.OutOfMemory) {
                    try testing.expect(s.diagnosticAt(0) == null and s.diagnosticAt(1) == null);
                    return err;
                }
                try testing.expectEqual(error.ComptimeError, err);
                try testing.expectEqual(1, s.diagnosticAt(0).?.location.line);
                try testing.expectEqual(3, s.diagnosticAt(1).?.location.line);
                try testing.expectEqual(4, s.diagnosticAt(2).?.location.line);
                try testing.expectEqualStrings("arrays are not allowed as a parameter type", s.diagnosticAt(2).?.notes[0].message);
                try testing.expectEqualStrings("@as(comptime_int, 15)\n@as(comptime_int, 30)\n", s.diagnosticAt(2).?.compile_log);
                try testing.expect(s.diagnosticAt(3) == null);
                s.cancel();
                return testing.expect(s.diagnosticAt(0) == null and s.diagnosticAt(1) == null);
            };
            return error.ExpectedDiagnostic;
        }
    };
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    try testing.checkAllAllocationFailures(heap.allocator(), Scenario.run, .{});
}

test "allocation failure cannot publish a partial frontend diagnostic" {
    const Scenario = struct {
        fn run(a: Allocator, source: [:0]const u8, expected: anyerror) !void {
            var s = Session.init(a);
            defer s.deinit();
            s.begin(source, "leaf") catch |err| {
                if (err == expected) return testing.expect(s.diagnostic != null);
                try testing.expectEqual(null, s.diagnostic);
                return err;
            };
            return error.ExpectedDiagnostic;
        }
    };
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    try testing.checkAllAllocationFailures(heap.allocator(), Scenario.run, .{ "pub fn leaf(", error.Syntax });
    try testing.checkAllAllocationFailures(heap.allocator(), Scenario.run, .{ "const a = 1;\nconst a = 2;", error.Lowering });
    try testing.checkAllAllocationFailures(heap.allocator(), Scenario.run, .{ "export fn leaf() u8 { return 256; }", error.OutOfRange });
    try testing.checkAllAllocationFailures(heap.allocator(), Scenario.run, .{ "const bad = 1; export fn leaf() u8 { return bad.pick(); }", error.ExpectedNamespace });
}

test "an import edit reparses one file and validates the cached caller" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const first = library("pub fn leaf() u8 { return 7; }");
    const cycle = library("const root = @import(\"root.zig\"); pub fn leaf() u8 { return 12; }");
    const initial = try s.compileFiles(&.{ importing, first }, "answer");
    defer gpa.free(initial);
    try testing.expectEqual(2, s.committed.?.files.parsed);
    if (native) try execute(initial, .{ .exited = 8 });
    try testing.expectError(error.MissingFile, s.compileFiles(&.{importing}, "answer"));
    try testing.expectError(error.DuplicateFile, s.compileFiles(&.{ importing, first, first }, "answer"));
    try testing.expectError(error.PrivateFunction, s.compileFiles(&.{ importing, library("fn leaf() u8 { return 7; }") }, "answer"));
    try testing.expectError(error.NarrowingReturn, s.compileFiles(&.{ importing, library("pub fn leaf() u16 { return 7; }") }, "answer"));
    try testing.expectError(error.OutOfRange, s.compileFiles(&.{ importing, library("pub fn leaf() u8 { return 256; }") }, "answer"));
    try testing.expectEqualStrings("lib.zig", s.diagnostic.?.file);
    try testing.expectEqual(27, s.diagnostic.?.location.column);
    try s.beginFiles(&.{ cycle, importing }, "answer");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const late = (try s.next(worker.allocator())).?;
    try testing.expectEqual(null, try s.next(worker.allocator()));
    s.cancel();
    const edited = try s.compileFiles(&.{ cycle, importing }, "answer");
    defer gpa.free(edited);
    try testing.expect(!try s.accept(try late.run()));
    try testing.expectEqual(1, s.committed.?.files.parsed);
    try testing.expectEqual(1, s.committed.?.reused);
    if (native) try execute(edited, .{ .exited = 13 });
    var fresh = Session.init(gpa);
    defer fresh.deinit();
    const clean = try fresh.compileFiles(&.{ importing, cycle }, "answer");
    defer gpa.free(clean);
    try testing.expectEqualSlices(u8, clean, edited);
    const extra: Session.Source = .{ .path = "unused.zig", .bytes = "invalid" };
    const unchanged = try s.compileFiles(&.{ importing, extra, cycle }, "answer");
    defer gpa.free(unchanged);
    try testing.expectEqual(0, s.committed.?.files.parsed);
    try testing.expectEqualSlices(u8, edited, unchanged);
}

test "a signature edit changes checked arithmetic before a widening return" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn answer() u32 { return lib.leaf() + 1; }
    };
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    comptime var previous: ?type = null;
    inline for (.{ @as(u8, 255), @as(u16, 255), @as(u16, 65535), @as(u32, 65535), @as(u32, 4294967295) }) |n| {
        const T = @TypeOf(n);
        const body = std.fmt.comptimePrint("pub fn leaf() {s} {{ return {d}; }}", .{ @typeName(T), n });
        const sum = @as(u64, n) + 1;
        try checkFiles(&s, &.{ root, library(body) }, "answer", if (sum > std.math.maxInt(T)) error.Overflow else sum);
        try testing.expectEqual(@as(usize, @intFromBool(previous == T)), s.committed.?.reused);
        previous = T;
    }
}

test "a failed replay diagnoses the outer call before its arguments" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig"); export fn answer() u8 { return lib.outer(lib.inner()); }
    };
    const before = library("pub fn outer(x: u8) u8 { return x; } pub fn inner() u8 { return 3; }");
    const after = library("pub fn outer() u8 { return 4; } fn inner() u8 { return 3; }");
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    var fresh = Session.init(gpa);
    defer fresh.deinit();
    const initial = try s.compileFiles(&.{ root, before }, "answer");
    defer gpa.free(initial);
    for ([_]*Session{ &fresh, &s }) |session| {
        try testing.expectError(error.ArgumentCount, session.beginFiles(&.{ root, after }, "answer"));
        const diag = session.diagnostic.?;
        try testing.expectEqualStrings("root.zig", diag.file);
        try testing.expectEqual(67, diag.location.column);
        try testing.expectEqual(1, diag.notes.len);
        try testing.expectEqualStrings("lib.zig", diag.notes[0].file.?);
        try testing.expectEqual(5, diag.notes[0].location.column);
        try testing.expectEqualStrings("function declared here", diag.notes[0].message);
        try testing.expectEqual(0, diag.reason.argument_count.expected);
        try testing.expectEqual(1, diag.reason.argument_count.found);
    }
    const recovered = try s.compileFiles(&.{ root, before }, "answer");
    defer gpa.free(recovered);
    try testing.expectEqualSlices(u8, initial, recovered);
}

test "an imported parameter edit rechecks the argument even with the same result type" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn answer() u32 { return lib.leaf(300) - 260; }
    };
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try checkFiles(&s, &.{ root, library("pub fn leaf(x: u16) u32 { return x + 2; }") }, "answer", 300 + 2 - 260);
    try testing.expectError(error.ArgumentOutOfRange, s.compileFiles(&.{ root, library("pub fn leaf(x: u8) u32 { return x + 2; }") }, "answer"));
    try testing.expectEqualStrings("root.zig", s.diagnostic.?.file);
    try testing.expectEqual(300, s.diagnostic.?.reason.out_of_range.value);
    try testing.expectEqual(8, s.diagnostic.?.reason.out_of_range.bits);
    try testing.expectError(error.ArgumentCount, s.compileFiles(&.{ root, library("pub fn leaf() u32 { return 300; }") }, "answer"));
    const files = [_]Session.Source{ root, library("pub fn leaf(x: u16) u32 { return x - 3; }") };
    try checkFiles(&s, &files, "answer", 300 - 3 - 260);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "nested calls preserve earlier stack operands and reuse the outgoing area" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\fn sum(a:u64,b:u64,c:u64,d:u64,e:u64,f:u64,g:u64) u64 { return a+b+c+d+e+f+g; }
        \\fn mix(a:u64,b:u64,c:u64,d:u64,e:u64,f:u64,g:u64,h:u64) u64 {
        \\    return sum(h,f,e,d,c,b,a) - g;
        \\}
        \\export fn main() u64 {
        \\    return mix(1,2,3,4,5,6,sum(1,2,3,4,5,6,7),sum(6,5,4,3,2,1,28));
        \\}
    , "main");
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
}

test "six arguments survive nested calls, register reversal and a late signature edit" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn delta(a: u8, b: u8) u8 { return a - b; }
        \\fn reverse(a: u16, b: u8, c: u32, d: u32, e: u8, f: u8) u32 {
        \\    const n = lib.pack(f, e, d, c, b, a);
        \\    return n + c - d;
        \\}
        \\export fn answer() u8 {
        \\    const n = reverse(300, delta(9, 7), 3, 4, delta(8, 3), 6);
        \\    return if (n == 654619) 42 else 0;
        \\}
    };
    const pack = "pub fn pack(a: u8, b: u8, c: u32, d: u32, e: u8, f: u16) u32 { return @as(u32, a) * 100000 + @as(u32, b) * 10000 + c * 1000 + d * 100 + e * 10 + f; }";
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compileFiles(&.{ root, library(pack) }, "answer");
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
    const narrow = "pub fn pack(a: u8, b: u8, c: u32, d: u32, e: u8, f: u8) u32 { return a + b + c + d + e + f; }";
    try testing.expectError(error.NarrowingReturn, s.compileFiles(&.{ root, library(narrow) }, "answer"));
    try testing.expectError(error.ArgumentCount, s.compileFiles(&.{ root, library("pub fn pack(a: u8, b: u8) u32 { return a + b; }") }, "answer"));
    try testing.expectEqual(2, s.diagnostic.?.reason.argument_count.expected);
    try testing.expectEqual(6, s.diagnostic.?.reason.argument_count.found);
}

test "parameter arithmetic checks before widening and the entry has no argument" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn f(x: u8) u32 { return x + 1; } export fn answer() u32 { return f(";
    const image = try s.compile(prefix ++ "255); }", "answer");
    defer gpa.free(image);
    if (native) try execute(image, .{ .signal = .ILL });
    try testing.expectError(error.UnsupportedEntry, s.compile(prefix ++ "255); }", "f"));
    try testing.expectError(error.ArgumentCount, s.compile(prefix ++ "); }", "answer"));
    try testing.expectError(error.NarrowingReturn, s.compile("fn f(x: u32) u8 { return x; } export fn answer() u8 { return f(0); }", "answer"));
    const wide = try s.compile("fn f(x: u32) u32 { return x - 4294967253; } export fn answer() u32 { return f(4294967295); }", "answer");
    defer gpa.free(wide);
    if (native) try execute(wide, .{ .exited = 42 });
}

test "widened results preserve high bits and subtraction checks borrow" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const root = "fn wide() u32 { return leaf(); } export fn answer() u32 { return wide() - 65500; }";
    const good = try s.compile(root ++ "fn leaf() u16 { return 65535; }", "answer");
    defer gpa.free(good);
    const bad = try s.compile(root ++ "fn leaf() u16 { return 65499; }", "answer");
    defer gpa.free(bad);
    if (native) {
        try execute(good, .{ .exited = 35 });
        try execute(bad, .{ .signal = .ILL });
    }
    try testing.expectError(error.OutOfRange, s.compile("fn a() u8 { return 0; } export fn answer() u16 { return a() + 256; }", "answer"));
    try testing.expectEqual(256, s.diagnostic.?.reason.out_of_range.value);
    try testing.expectError(error.OutOfRange, s.compile("export fn answer() u32 { return 4294967296; }", "answer"));
}

test "a local function alias rebinds a reused call through a public name" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn answer() u8 { const f = lib.f; return f(); }
    };
    const functions = "fn left() u8 { return 7; } fn right() u8 { return 23; }";
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const first = try s.compileFiles(&.{ root, library(functions ++ "pub const f = left;") }, "answer");
    defer gpa.free(first);
    try testing.expect(s.committed.?.units.contains("lib.zig:left"));
    try testing.expectError(error.PrivateFunction, s.beginFiles(&.{ root, library("fn f() u8 { return 0; }") }, "answer"));
    const files = [_]Session.Source{ root, library(functions ++ "pub const f = right;") };
    const edited = try s.compileFiles(&files, "answer");
    defer gpa.free(edited);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expect(s.committed.?.units.contains("lib.zig:right"));
    try testing.expect(!s.committed.?.units.contains("lib.zig:left"));
    var clean = Session.init(gpa);
    defer clean.deinit();
    const expected = try clean.compileFiles(&files, "answer");
    defer gpa.free(expected);
    try testing.expectEqualSlices(u8, expected, edited);
    if (native) try execute(edited, .{ .exited = 23 });
}

test "changing an import alias rebinds a reused call and drops the old file" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const original = try s.compileFiles(&.{ importing, library("pub fn leaf() u8 { return 7; }") }, "answer");
    defer gpa.free(original);
    const renamed: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("other.zig");
        \\export fn answer() u8 { return lib.leaf() + 1; }
    };
    const other: Session.Source = .{ .path = "other.zig", .bytes = "pub fn leaf() u8 { return 23; }" };
    const edited = try s.compileFiles(&.{ other, renamed }, "answer");
    defer gpa.free(edited);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expect(!s.committed.?.files.by_path.contains("lib.zig"));
    try testing.expect(s.committed.?.units.contains("other.zig:leaf"));
    if (native) try execute(edited, .{ .exited = 24 });
}

test "imports keep equal local names distinct across a transitive edit" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const left = @import("left.zig");
        \\const right = @import("right.zig");
        \\export fn a() u8 { return left.pick(); }
        \\export fn b() u8 { return right.pick(); }
    };
    const left: Session.Source = .{ .path = "left.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\pub fn pick() u8 { return lib.leaf(); }
    };
    const right: Session.Source = .{ .path = "right.zig", .bytes = "pub fn pick() u8 { return 12; }" };
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const one = library("pub fn leaf() u8 { return 7; }");
    const two = library("pub fn leaf() u8 { return 8; }");
    const first = try s.compileFiles(&.{ root, left, right, one }, "a");
    defer gpa.free(first);
    try testing.expectEqual(5, s.committed.?.units.count());
    try testing.expectError(error.Syntax, s.compileFiles(&.{ root, left, right, library("pub fn leaf() u8 { return (; }") }, "a"));
    const edited = try s.compileFiles(&.{ right, two, left, root }, "a");
    defer gpa.free(edited);
    try testing.expectEqual(1, s.committed.?.files.parsed);
    try testing.expectEqual(4, s.committed.?.reused);
    const switched = try s.compileFiles(&.{ root, left, right, two }, "b");
    defer gpa.free(switched);
    try testing.expectEqual(0, s.committed.?.files.parsed);
    try testing.expectEqual(5, s.committed.?.reused);
    if (native) {
        try execute(first, .{ .exited = 7 });
        try execute(edited, .{ .exited = 8 });
        try execute(switched, .{ .exited = 12 });
    }
}

test "every allocation failure releases the attempt" {
    const Scenario = struct {
        backing: Allocator,
        offset: usize,

        const Self = @This();

        // Arena chunks need only 8-byte alignment, but a 16-byte value
        // inside can cost another chunk. Replay each layout separately.
        fn padding(self: Self, alignment: std.mem.Alignment) usize {
            return if (alignment.toByteUnits() < 16) self.offset else 0;
        }

        fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
            const self: *Self = @ptrCast(@alignCast(ctx));
            const pad = self.padding(alignment);
            const size = std.math.add(usize, len, pad) catch return null;
            const ptr = self.backing.rawAlloc(size, alignment.max(.@"16"), ra) orelse return null;
            return ptr + pad;
        }

        fn free(ctx: *anyopaque, bytes: []u8, alignment: std.mem.Alignment, ra: usize) void {
            const self: *Self = @ptrCast(@alignCast(ctx));
            const pad = self.padding(alignment);
            self.backing.rawFree((bytes.ptr - pad)[0 .. bytes.len + pad], alignment.max(.@"16"), ra);
        }

        fn check(base: []const Session.Source, edit: []const Session.Source) !void {
            var heap = simulationHeap();
            defer assert(heap.deinit() == 0);
            // Recovery must still reject frees from the failing heap and vice versa.
            var recovery = std.heap.SafeAllocator.init(std.heap.smp_allocator, .{ .stack_trace_frames = 0, .canary = 0xb52 });
            defer assert(recovery.deinit() == 0);
            for ([_]usize{ 0, 8 }) |offset| {
                var layout: Self = .{ .backing = heap.allocator(), .offset = offset };
                const backing: Allocator = .{ .ptr = &layout, .vtable = &.{
                    .alloc = alloc,
                    .free = free,
                    .resize = Allocator.noResize,
                    .remap = Allocator.noRemap,
                } };
                try testing.checkAllAllocationFailures(backing, run, .{ recovery.allocator(), base, edit });
            }
        }

        fn emitEdit(s: *Session, edit: []const Session.Source) ![]u8 {
            var request: ?[]const u8 = try s.request("root.zig", "answer");
            for (edit) |file| {
                try testing.expectEqualStrings(file.path, request.?);
                request = try s.supplyAndGenerate(file.bytes);
            }
            try testing.expectEqual(null, request);
            return s.finish();
        }

        fn run(allocator: Allocator, recovery: Allocator, base: []const Session.Source, edit: []const Session.Source) !void {
            var s = Session.init(allocator);
            defer s.deinit();
            const initial = try s.compileFiles(base, "answer");
            defer allocator.free(initial);
            const edited = emitEdit(&s, edit) catch |err| {
                try testing.expect(s.state == .idle);
                s.gpa = recovery;
                const recovered = try s.compileFiles(base, "answer");
                defer recovery.free(recovered);
                try testing.expectEqual(2, s.committed.?.reused);
                try testing.expectEqualSlices(u8, initial, recovered);
                return err;
            };
            defer allocator.free(edited);
        }
    };
    const base = [_]Session.Source{ importing, library("pub fn leaf() u8 { return 10; }") };
    const edit = [_]Session.Source{ importing, library("pub fn leaf() u8 { return 11; }") };
    try Scenario.check(&base, &edit);
    try Scenario.check(&base, &base);
    const before = [_]Session.Source{.{ .path = "root.zig", .bytes = revision("", "10") }};
    const after = [_]Session.Source{.{ .path = "root.zig", .bytes = revision("", "11") }};
    try Scenario.check(&before, &after);
    // The caller is already emitted when the callee requests a lazy import.
    try Scenario.check(&before, &.{
        .{ .path = "root.zig", .bytes =
        \\export fn answer() u8 { return pick(); }
        \\fn pick() u8 { return @import("std").value; }
        },
        .{ .path = "std:std.zig", .bytes = "pub const value: u8 = 17;" },
    });
    // During rollback a prefix of the ZON documents may already own ZOIR,
    // even when every Zig file still belongs to the previous snapshot.
    const zon: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn leaf() u8 { return @as(u8, @import("a.zon")) + @as(u8, @import("b.zon")); }
        \\export fn answer() u8 { return leaf(); }
    };
    const first: Session.Source = .{ .path = "a.zon", .bytes = "2" };
    const old = [_]Session.Source{ zon, first, .{ .path = "b.zon", .bytes = "3" } };
    const new = [_]Session.Source{ zon, first, .{ .path = "b.zon", .bytes = "4" } };
    try Scenario.check(&old, &new);
    const tuple: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn leaf() u8 { const t: struct { u8, []const u8 } = @import("t.zon"); return t[0] + t[1][0]; }
        \\export fn answer() u8 { return leaf(); }
    };
    const initial = [_]Session.Source{ tuple, .{ .path = "t.zon", .bytes = ".{ 1, \"a\" }" } };
    const changed = [_]Session.Source{ tuple, .{ .path = "t.zon", .bytes = ".{ 2, \"b\" }" } };
    try Scenario.check(&initial, &changed);
}

test "test selection changes the roots even with unchanged files" {
    const source =
        \\fn leaf() u8 { return 41; }
        \\test "pass" { if (leaf() != 41) return error.Bad; }
        \\test "fail" { return error.Bad; }
        \\test "unsupported" { @compileError("not selected"); }
    ;
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { []const u8, usize, usize }{
        .{ "pass", 2, 0 }, .{ "pass", 2, 2 }, .{ "fail", 1, 0 }, .{ "none", 0, 0 },
    }) |case| {
        _ = try s.requestTests("root.zig", &.{case[0]});
        try testing.expectEqual(null, try s.supply(source));
        try s.generate();
        const image = try s.finish();
        defer gpa.free(image);
        try testing.expectEqual(case[1], s.committed.?.units.count());
        try testing.expectEqual(case[2], s.committed.?.reused);
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        _ = try fresh.requestTests("root.zig", &.{case[0]});
        _ = try fresh.supply(source);
        try fresh.generate();
        const clean = try fresh.finish();
        defer gpa.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
    }
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.ComptimeError, s.supply(source));
    try testing.expectEqualStrings("not selected", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(4, s.diagnostic.?.location.line);
    try testing.expectEqual(0, s.committed.?.units.count());
}

test "a stream can stop on EOF or a failed write without a loop-carried local" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\extern fn read() u8;
        \\extern fn write(n: u8) u8;
        \\export fn pump() u8 {
        \\    while (true) {
        \\        const n = read();
        \\        if (n == 0) return 0;
        \\        if (n > 32) return 1;
        \\        if (write(n) != n) return 2;
        \\    }
        \\}
        \\export fn drain() u8 {
        \\    while (read() != 0) { if (write(7) == 0) break; }
        \\    return 3;
        \\}
    , "pump");
    const pump = try s.state.building.units.get("pump").?.state.ready.prepareReplay();
    const drain = try s.state.building.units.get("drain").?.state.ready.prepareReplay();
    var scratch: [32]u64 = undefined;
    const eof: ir.Call = .{ .arguments = &.{}, .result = 0 };
    const block = [_]ir.Call{ .{ .arguments = &.{}, .result = 7 }, .{ .arguments = &.{7}, .result = 7 } };
    const short = [_]ir.Call{ block[0], .{ .arguments = &.{7}, .result = 0 } };
    const stream = block ++ block ++ [_]ir.Call{ .{ .arguments = &.{}, .result = 32 }, .{ .arguments = &.{32}, .result = 32 }, eof };
    try testing.expectEqual(0, try pump.execute(&.{}, &.{eof}, &scratch, 32));
    try testing.expectEqual(0, try pump.execute(&.{}, &stream, &scratch, 64));
    try testing.expectEqual(1, try pump.execute(&.{}, &.{.{ .arguments = &.{}, .result = 33 }}, &scratch, 32));
    try testing.expectEqual(2, try pump.execute(&.{}, &(block ++ short), &scratch, 32));
    try testing.expectEqual(3, try drain.execute(&.{}, &(block ++ short), &scratch, 32));
    try testing.expectEqual(3, try drain.execute(&.{}, &.{eof}, &scratch, 32));
    try testing.expectError(error.BudgetExceeded, pump.execute(&.{}, &stream, &scratch, 8));
}

test "while tails return only on entry and skip the step" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try s.begin(
        \\export fn start() u8 { return pick(5); }
        \\extern fn step() u8;
        \\export fn pick(n: u8) u8 {
        \\    var i = n;
        \\    while (i != 0) : (i = step()) {
        \\        if (i == 1) return 29;
        \\        if (i == 2) continue;
        \\        return i + 7;
        \\    }
        \\    return 41;
        \\}
    , "start");
    const pick = try s.state.building.units.get("pick").?.state.ready.prepareReplay();
    var scratch: [32]u64 = undefined;
    try testing.expectEqual(41, try pick.execute(&.{0}, &.{}, &scratch, 32));
    try testing.expectEqual(29, try pick.execute(&.{1}, &.{}, &scratch, 32));
    try testing.expectEqual(13, try pick.execute(&.{2}, &.{.{ .arguments = &.{}, .result = 6 }}, &scratch, 64));
    try testing.expectEqual(12, try pick.execute(&.{5}, &.{}, &scratch, 32));
}

test "while tail compile errors report only the selected arm" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try testing.expectError(error.ComptimeError, s.begin(
        \\export fn start() u8 {
        \\    while (false) { @compileError("dead"); }
        \\    while (true) { if (true) break; @compileError("after break"); }
        \\    if (comptime probe(false) != 17) return 0;
        \\    while (true) { @compileError("live"); }
        \\}
        \\fn probe(fail: bool) u8 {
        \\    while (fail) { @compileError("not entered"); }
        \\    return 17;
        \\}
    , "start"));
    try testing.expectEqualStrings("live", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(5, s.diagnostic.?.location.line);
}

test "while without mutable locals selects a scalar exit and types earlier literals" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\fn pick(n: u8) i32 {
        \\    const x = while (n != 0) {
        \\        if (n == 1) break -300;
        \\        break 500;
        \\    } else @as(i32, 1000);
        \\    return x;
        \\}
        \\export fn main() u8 {
        \\    if (pick(0) != 1000) return 1;
        \\    if (pick(1) != -300) return 2;
        \\    if (pick(2) != 500) return 3;
        \\    return while (true) { break 69; };
        \\}
    , "main");
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 69 });
}

test "while result from orelse break and labeled else" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn dec(n: usize) ?usize { return if (n == 0) null else n - 1; }
        \\fn pick(n: usize) usize {
        \\    var limit = n;
        \\    var i: usize = 0;
        \\    const result = while (i != 2) {
        \\        limit = dec(limit) orelse break 1;
        \\        i += 1;
        \\    } else done: {
        \\        const left = limit + 3;
        \\        i += 1;
        \\        break :done left;
        \\    };
        \\    return result * 10 + i;
        \\}
        \\export fn start() usize { return pick(1) + pick(4); }
    , "start", 64);
}

test "while results keep the enum declaration and tag width across break and else" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const Outcome = enum(usize) { found = 257, exhausted = 5 };
        \\fn pick(n: usize) u8 {
        \\    const result: Outcome = while (n != 0) {
        \\        break .found;
        \\    } else .exhausted;
        \\    return if (result == .found) 7 else 2;
        \\}
        \\export fn main() u8 { return pick(1) + 2 * pick(0); }
    , "main", 11);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const A = enum(u8) { a, b };
        \\const B = enum(u8) { a, b };
        \\fn pick(n: u8) u8 {
        \\    const result = while (n != 0) { break A.a; } else B.b;
        \\    return @backingInt(result);
        \\}
        \\export fn main() u8 { return pick(1); }
    , "main"));
}

test "while results evaluate only the chosen exit and preserve the last writes" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\var calls: u8 = 0;
        \\fn check(i: u8, n: u8) bool { calls += 1; return i < n; }
        \\fn hit(sum: u8) u8 { calls += 10; return sum + 7; }
        \\fn miss(sum: u8, bonus: u8) u8 { calls += 30; return sum + bonus; }
        \\export fn pick(n: u8, stop: u8) u8 {
        \\    var i: u8 = 0;
        \\    var sum: u8 = 0;
        \\    const result = while (check(i, n)) : (i += 1) {
        \\        if (i == 1) continue;
        \\        sum += i + 1;
        \\        if (i == stop) break hit(sum);
        \\    } else miss(sum, 17);
        \\    return result + i * 10 + sum;
        \\}
        \\export fn main() u8 { return pick(4, 2) + pick(3, 1) + calls; }
    , "main");
    const replay = try s.state.building.units.get("pick").?.state.ready.prepareReplay();
    var scratch: [64]u64 = undefined;
    for (0..5) |n| for (0..5) |stop| {
        const hit = stop < n and stop != 1;
        const i = if (hit) stop else n;
        const visits = i + @intFromBool(hit);
        const sum = visits * (visits + 1) / 2 - @as(usize, if (visits >= 2) 2 else 0);
        // Exactly i + 1 guard calls, then one exit call. The exit arms
        // have different arities so a swapped call cannot pass replay.
        var guards: [5][2]u64 = undefined;
        var calls: [6]ir.Call = undefined;
        for (0..i + 1) |j| {
            guards[j] = .{ j, n };
            calls[j] = .{ .arguments = &guards[j], .result = @intFromBool(j < n) };
        }
        const exit = [_]u64{ sum, 17 };
        const result = sum + @as(usize, if (hit) 7 else 17);
        calls[i + 1] = .{ .arguments = exit[0..if (hit) @as(usize, 1) else 2], .result = result };
        errdefer print("n={d} stop={d}\n", .{ n, stop });
        try testing.expectEqual(result + i * 10 + sum, try replay.execute(&.{ n, stop }, calls[0 .. i + 2], &scratch, 64));
    };
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 137 });
}

test "an aggregate return exits a loop inside a value block" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const R = struct { n: usize };
        \\inline fn read(input: []const u8) R {
        \\    const end: usize = blk: {
        \\        var i: usize = 0;
        \\        while (i < input.len) : (i += 1) {
        \\            if (input[i] == 'b') return .{ .n = 0 };
        \\            if (input[i] == 'a') break :blk i + 1;
        \\        }
        \\        return .{ .n = 0 };
        \\    };
        \\    return .{ .n = end + 10 };
        \\}
        \\fn run(input: []const u8) u8 { return @intCast(read(input).n); }
        \\export fn start() u8 {
        \\    if (run("xb") != 0 or run("x") != 0) return 1;
        \\    return run("xa") + 30;
        \\}
    , "start", 42);
}

test "a returned block joins loop breaks but not a direct return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn choose(n: u8) u8 {
        \\    return found: {
        \\        var i = n;
        \\        scan: while (true) {
        \\            if (i == 4) break :found i + 7;
        \\            if (i == 0) return 9;
        \\            i -= 1;
        \\            continue :scan;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (choose(6) != 11) return 1;
        \\    return choose(2);
        \\}
    , "start", 9);
}

test "early literal break takes its width from the trailing labeled block value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn calc(b: bool, n: u16) u16 {
        \\    const x = blk: {
        \\        if (b) break :blk 1;
        \\        if (n == 0) unreachable;
        \\        break :blk n + 2;
        \\    };
        \\    return x;
        \\}
        \\export fn start() u16 { return calc(true, 0) + calc(false, 39); }
    , "start", 42);
}

test "a nested for can yield a pointer to an enclosing value label" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const R = struct { x: u8 };
        \\fn scan(names: []const u8, groups: []const []const R) u8 {
        \\    for (names) |name| {
        \\        const v = find: {
        \\            for (groups) |g| for (g) |*s| {
        \\                if (s.x == name) break :find s;
        \\            };
        \\            break :find null;
        \\        } orelse continue;
        \\        return v.x;
        \\    }
        \\    return 1;
        \\}
        \\export fn start() u8 { return scan("a+", &.{ &.{.{ .x = 2 }}, &.{.{ .x = 43 }} }); }
    , "start", 43);
}

test "terminal break supplies a labeled block value after a loop retry" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn scan(n: u8) u8 {
        \\    const x = found: {
        \\        var i = n;
        \\        while (true) {
        \\            if (i > 4) {
        \\                i -= 1;
        \\                continue;
        \\            }
        \\            break :found i + 7;
        \\        }
        \\    };
        \\    return x + 2;
        \\}
        \\export fn start() u8 {
        \\    if (scan(6) != 13) return 1;
        \\    return scan(2);
        \\}
    , "start", 11);
}

test "record defaults copy a sibling array computed by a labeled block" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const Kind = enum { a, b, c, d };
        \\const R = struct {
        \\    mask: @TypeOf(default) = default,
        \\    const default: [@typeInfo(Kind).@"enum".field_names.len]bool = b: {
        \\        var bits: [@typeInfo(Kind).@"enum".field_names.len]bool = @splat(false);
        \\        bits[@backingInt(Kind.b)] = true;
        \\        bits[@backingInt(Kind.d)] = true;
        \\        break :b bits;
        \\    };
        \\};
        \\fn make() R { return .{}; }
        \\export fn start() u8 {
        \\    const r = make();
        \\    if (r.mask[0] or !r.mask[1] or r.mask[2] or !r.mask[3]) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "record defaults initialize fixed rows and the following array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const Grid = struct {
        \\    cells: [2][3]u32 = [2][3]u32{ .{ 2, 3, 5 }, .{ 7, 11, 13 } },
        \\    labels: [2]u32 = [2]u32{ 17, 19 },
        \\};
        \\export fn start() u8 {
        \\    const grid = Grid{};
        \\    return @intCast(grid.cells[0][2] + grid.cells[1][0] + grid.cells[1][2] + grid.labels[1]);
        \\}
    , "start", 44);
}

test "an empty assignment restores the defaults of a local record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const Link = struct { uri: []const u8 = "abc", params: []const u8 = "z" };
        \\export fn start() u8 {
        \\    var link: Link = .{ .uri = "", .params = "old" };
        \\    link = .{};
        \\    return @intCast(link.uri.len * 10 + link.params.len);
        \\}
    , "start", 31);
}

test "a nested defer runs at each loop cleanup before the outer defer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn mark(p: *u32, n: u32) void { p.* = p.* * 10 + n; }
        \\export fn start() u32 {
        \\    var log: u32 = 0;
        \\    for (0..2) |i| {
        \\        defer mark(&log, 3);
        \\        defer {
        \\            defer mark(&log, 2);
        \\            mark(&log, 1);
        \\        }
        \\        if (i == 0) continue;
        \\        mark(&log, 4);
        \\    }
        \\    return log;
        \\}
    , "start", 1234123);
}

test "a deferred loop uses its own counter and advances the enclosing loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn count(n: u8) u8 {
        \\    var result: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < n) {
        \\        defer {
        \\            var j = i;
        \\            while (j < n) : (j += 1) {
        \\                if (j >= 2) break;
        \\                result += 1;
        \\            }
        \\            i += 1;
        \\        }
        \\        if (i == 1) continue;
        \\        result += 10;
        \\    }
        \\    return result;
        \\}
        \\export fn start() u8 { return count(3); }
    , "start", 23);
}

test "a deferred conditional block carries scalar assignments across iterations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn count(bytes: []const u8) u8 {
        \\    var result: u8 = 0;
        \\    var col: u8 = 0;
        \\    for (bytes) |b| {
        \\        defer { if (b == 'x') { result += col; col = 0; } }
        \\        col += 1;
        \\    }
        \\    return result * 10 + col;
        \\}
        \\export fn start() u8 { return count("axbxz"); }
    , "start", 41);
}

test "a guarded break from a nested loop supplies the outer loop value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn scan(bytes: []const u8, needle: u8) u8 {
        \\    const answer: u8 = outer: for (bytes) |b| {
        \\        var i = b;
        \\        while (i != 0) : (i -= 1) {
        \\            if (i == needle) break :outer b;
        \\        }
        \\    } else 3;
        \\    return answer;
        \\}
        \\export fn start() u8 { return scan("\x01\x05\x07", 4) + scan("\x01\x05\x07", 8); }
    , "start", 8);
}

test "nested guards carry a captured value past the fallback break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn scan(x: ?u8) u8 {
        \\    const result: u8 = blk: {
        \\        if (x) |n| {
        \\            const limit = n + 1;
        \\            if (limit < 20) {
        \\                const score = limit * 2;
        \\                if (score > 10) {
        \\                    break :blk score;
        \\                }
        \\            }
        \\        }
        \\        break :blk 2;
        \\    };
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    return scan(null) + scan(20) + scan(4) + scan(17);
        \\}
    , "start", 42);
}

test "a nested loop's else arm supplies the enclosing block value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn scan(xs: []const u8) u8 {
        \\    const found: u8 = blk: {
        \\        for (xs) |count| {
        \\            if (count == 1) break :blk 10;
        \\            var j: u8 = 0;
        \\            while (j < count) : (j += 1) {
        \\                if (j < 2) {
        \\                    if (count == 5) break :blk 20;
        \\                } else {
        \\                    break :blk count;
        \\                }
        \\            }
        \\        }
        \\        break :blk 9;
        \\    };
        \\    return found;
        \\}
        \\export fn start() u8 {
        \\    return scan(&.{ 2, 3, 1 }) + scan(&.{ 5, 1 }) + scan(&.{ 0, 1 }) + scan(&.{ 0, 2 });
        \\}
    , "start", 42);
}

test "either arm can break to the loop's value label" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn scan(n: u8) u8 {
        \\    return found: {
        \\        var i = n;
        \\        while (true) {
        \\            if (i == 4) {
        \\                break :found i + 7;
        \\            } else {
        \\                if (i == 0) return 9;
        \\                i -= 1;
        \\                continue;
        \\            }
        \\        }
        \\    };
        \\}
        \\fn finite(n: u8) u8 {
        \\    const x = found: {
        \\        var i = n;
        \\        while (i > 0) {
        \\            if (i != 4) {
        \\                i -= 1;
        \\            } else {
        \\                break :found i + 7;
        \\            }
        \\        }
        \\        break :found @as(u8, 20);
        \\    };
        \\    return x + 1;
        \\}
        \\export fn start() u8 {
        \\    if (scan(6) != 11) return 1;
        \\    if (scan(2) != 9) return 2;
        \\    if (finite(6) != 12) return 3;
        \\    return finite(2);
        \\}
    , "start", 21);
}

test "nested runtime guards break from a labeled conditional operand" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn choose(n: u8, flag: bool, out: *u8) u8 {
        \\    const x = if (n > 3) value: {
        \\        const a = n - 3;
        \\        out.* += a;
        \\        break :value a;
        \\    } else value: {
        \\        if (flag) {
        \\            if (n == 3) {
        \\                const b = out.* - 1;
        \\                out.* += b;
        \\                break :value b;
        \\            }
        \\            break :value n + 10;
        \\        }
        \\        break :value n + 20;
        \\    };
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    var total: u8 = 5;
        \\    if (choose(7, true, &total) != 4) return 1;
        \\    if (choose(3, true, &total) != 8) return 2;
        \\    if (choose(2, true, &total) != 12) return 3;
        \\    if (choose(3, false, &total) != 23) return 4;
        \\    return total;
        \\}
    , "start", 17);
}

test "a value block can exit an enclosing void label before or after retry" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn choose(n: u8, retry: bool, calls: *u8) u8 {
        \\    done: {
        \\        const value = pick: {
        \\            const first = n + 1;
        \\            if (first == 1) {
        \\                break :done;
        \\            } else if (!retry) {
        \\                break :pick first;
        \\            }
        \\            calls.* += 1;
        \\            if (n == 2) break :done;
        \\            break :pick n + 10;
        \\        };
        \\        return value;
        \\    }
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    var calls: u8 = 0;
        \\    if (choose(0, true, &calls) != 42 or calls != 0) return 1;
        \\    if (choose(3, false, &calls) != 4 or calls != 0) return 2;
        \\    if (choose(3, true, &calls) != 13 or calls != 1) return 3;
        \\    const last = choose(2, true, &calls);
        \\    if (calls != 2) return 4;
        \\    return last;
        \\}
    , "start", 42);
}

test "a value block joins fallible tagged union calls across a label exit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const Result = union(enum) { skip, number: u8 };
        \\fn fetch(n: u8) error{Failed}!Result {
        \\    if (n == 0) return .skip;
        \\    if (n == 9) return error.Failed;
        \\    return .{ .number = n };
        \\}
        \\fn again(n: u8, retry: bool) error{Failed}!bool {
        \\    if (n == 0) return error.Failed;
        \\    return retry;
        \\}
        \\fn choose(n: u8, retry: bool) error{Failed}!Result {
        \\    done: {
        \\        const value = pick: {
        \\            const first = try fetch(n);
        \\            if (first == .skip) break :done else if (!try again(n, retry)) break :pick first;
        \\            const next = try fetch(n - 1);
        \\            if (next == .skip) break :done;
        \\            break :pick next;
        \\        };
        \\        return value;
        \\    }
        \\    return .skip;
        \\}
        \\export fn start() u8 {
        \\    if ((choose(0, true) catch return 1) != .skip) return 2;
        \\    if ((choose(1, true) catch return 3) != .skip) return 4;
        \\    const a = choose(10, false) catch return 5;
        \\    const b = choose(33, true) catch return 6;
        \\    _ = choose(10, true) catch return a.number + b.number;
        \\    return 7;
        \\}
    , "start", 42);
}

test "nested value blocks keep the break value on either side of a return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn choose(n: u8) u8 {
        \\    const x = outer: {
        \\        const y = inner: {
        \\            if (n > 4) break :inner n else return 19;
        \\        };
        \\        if (y == 6) return 23 else break :outer y + 2;
        \\    };
        \\    return x + 1;
        \\}
        \\export fn start() u8 {
        \\    if (choose(3) != 19) return 1;
        \\    if (choose(5) != 8) return 2;
        \\    return choose(6);
        \\}
    , "start", 23);
}

test "a loop fallback in an inline function can return without crossing the break join" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\inline fn find(n: u8, stop: u8) usize {
        \\    const x: u8 = found: {
        \\        var i: u8 = 0;
        \\        while (i < n) : (i += 1) {
        \\            if (i == stop) break :found i;
        \\        }
        \\        break :found if (n == stop) return 0 else i;
        \\    };
        \\    return x + 10;
        \\}
        \\fn run(n: u8, stop: u8) usize { return find(n, stop); }
        \\export fn start() u8 {
        \\    if (run(3, 1) != 11) return 1;
        \\    if (run(3, 3) != 0) return 2;
        \\    if (run(3, 4) != 13) return 3;
        \\    return 0;
        \\}
    , "start", 0);
}

test "a while saves the enclosing block result before cleanup and skips the fallback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn mark(n: usize) usize { return n; }
        \\export fn find(n: usize, stop: usize) usize {
        \\    const index: usize = found: {
        \\        var i: usize = 0;
        \\        defer _ = mark(99);
        \\        while (i < n) : (i += 1) {
        \\            defer _ = mark(i + 10);
        \\            if (i == stop) break :found mark(i);
        \\        }
        \\        break :found if (n == stop) return 70 else mark(i + 20);
        \\    };
        \\    return index + 1;
        \\}
        \\export fn start() usize { return find(3, 1); }
    , "start");
    const replay = try s.state.building.units.get("find").?.state.ready.prepareReplay();
    var scratch: [64]u64 = undefined;
    const first: ir.Call = .{ .arguments = &.{10}, .result = 0 };
    const second: ir.Call = .{ .arguments = &.{11}, .result = 0 };
    const hit: ir.Call = .{ .arguments = &.{1}, .result = 400 };
    const miss: ir.Call = .{ .arguments = &.{22}, .result = 500 };
    const done: ir.Call = .{ .arguments = &.{99}, .result = 0 };
    try testing.expectEqual(401, try replay.execute(&.{ 3, 1 }, &.{ first, hit, second, done }, &scratch, 64));
    try testing.expectEqual(501, try replay.execute(&.{ 2, 3 }, &.{ first, second, miss, done }, &scratch, 64));
    try testing.expectEqual(70, try replay.execute(&.{ 2, 2 }, &.{ first, second, done }, &scratch, 64));
    try testing.expectEqual(70, try replay.execute(&.{ 0, 0 }, &.{done}, &scratch, 64));
}

test "a for initializes a tuple field in order before leaving the selected iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const R = struct { before: usize, pair: struct { usize, usize }, after: usize };
        \\fn mark(p: *usize, digit: usize) usize {
        \\    p.* = p.* * 10 + digit;
        \\    return p.*;
        \\}
        \\fn pick(n: usize, stop: usize) usize {
        \\    var x: usize = 0;
        \\    const r: R = .{
        \\        .before = mark(&x, 1),
        \\        .pair = for (0..n) |i| {
        \\            defer _ = mark(&x, 2);
        \\            if (i < stop) continue;
        \\            if (i == 1) break .{ mark(&x, 3), mark(&x, 4) };
        \\            break
    ;
    const tail =
        \\        } else .{ mark(&x, 7), mark(&x, 8) },
        \\        .after = mark(&x, 9),
        \\    };
        \\    return r.before + r.pair.@"0" + r.pair.@"1" + r.after;
        \\}
        \\export fn start() u8 {
        \\    if (pick(0, 0) != 1 + 17 + 178 + 1789) return 1;
        \\    if (pick(1, 1) != 1 + 127 + 1278 + 12789) return 2;
        \\    if (pick(3, 0) != 1 + 15 + 156 + 15629) return 3;
        \\    if (pick(3, 1) != 1 + 123 + 1234 + 123429) return 4;
        \\    return 42;
        \\}
    ;
    try checkSource(&s, head ++ " .{ mark(&x, 5), mark(&x, 6) };" ++ tail, "start", 42);
    try testing.expectError(error.ArrayLengthMismatch, s.begin(head ++ " .{ 5 };" ++ tail, "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin(head ++ " .{ true, 6 };" ++ tail, "start"));
}

test "breaking past a for field keeps assignments but skips exhaustion and the rest of the label" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const R = struct { pair: struct { usize, usize }, last: usize };
        \\fn step(i: usize, stop: usize) error{Wait, Full}!void {
        \\    if (i == stop) return error.Wait;
        \\    if (i == 7) return error.Full;
        \\}
        \\fn mark(p: *usize) usize { p.* += 10; return 9; }
        \\fn pick(n: usize, stop: usize) usize {
        \\    var x: usize = 4;
        \\    var calls: usize = 0;
        \\    done: {
        \\        const r: R = .{ .pair = for (0..n) |i| {
        \\            step(i, stop) catch |err| switch (err) {
        \\                error.Wait => {
        \\                    if (i != 0) break .{ 3, i };
        \\                    x += 17;
        \\                    break :done;
        \\                },
        \\                else => break .{ 5, i },
        \\            };
        \\            x += 1;
        \\        } else .{ mark(&calls), n }, .last = mark(&calls) };
        \\        x += r.pair.@"0" * 100 + r.pair.@"1";
        \\    }
        \\    return x + 21 + calls * 1000;
        \\}
        \\export fn start() usize {
        \\    if (pick(0, 0) != 20925) return 1;
        \\    if (pick(3, 1) != 10327) return 2;
        \\    return pick(3, 0);
        \\}
    , "start", 42);
}

test "for values save either break operand before cleanup and call else only on exhaustion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn mark(x: usize) usize { return x; }
        \\export fn pick(n: usize, skip: usize, hit: usize) usize {
        \\    defer _ = mark(99);
        \\    const value = for (0..n) |i| {
        \\        defer _ = mark(i + 10);
        \\        defer _ = mark(i + 20);
        \\        if (i < skip) continue;
        \\        if (i == hit) break mark(30 + i);
        \\        break mark(40 + i);
        \\    } else mark(80);
        \\    return value;
        \\}
        \\export fn start() usize { return pick(2, 1, 1); }
    , "start");
    const replay = try s.state.building.units.get("pick").?.state.ready.prepareReplay();
    var scratch: [128]u64 = undefined;
    for (0..5) |n| for (0..5) |skip| for (0..5) |hit| {
        const result = if (skip >= n) 80 else skip + @as(usize, if (skip == hit) 30 else 40);
        var trace: [10]u64 = undefined;
        var len: usize = 0;
        for (0..@min(n, skip + 1)) |i| {
            if (i == skip) {
                trace[len] = result;
                len += 1;
            }
            trace[len..][0..2].* = .{ 20 + i, 10 + i };
            len += 2;
        }
        if (skip >= n) {
            trace[len] = result;
            len += 1;
        }
        trace[len] = 99;
        var calls: [trace.len]ir.Call = undefined;
        for (trace[0 .. len + 1], 0..) |*arg, i| calls[i] = .{ .arguments = arg[0..1], .result = arg.* + 256 };
        try testing.expectEqual(result + 256, try replay.execute(&.{ n, skip, hit }, calls[0 .. len + 1], &scratch, 128));
    };
}

test "a labeled break skips the guarded tail of a buffer scan" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn scan(n: usize, mask: u8) u8 {
        \\    const words = [_]u8{0, mask, 0};
        \\    const found = done: {
        \\        for (words[0..n]) |word| {
        \\            if (word != 0) break :done true;
        \\        }
        \\        if (n == 0) break :done false;
        \\        const next = words[n];
        \\        break :done next == 3;
        \\    };
        \\    return @intFromBool(found);
        \\}
        \\export fn main() u8 {
        \\    return scan(0, 3) + 2 * scan(1, 3) + 4 * scan(1, 4) + 8 * scan(3, 4);
        \\}
    , "main", 10);
}

test "for exhaustion breaks the enclosing statement without using the loop value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn pick(xs: []const u8) u8 {
        \\    found: {
        \\        const value = for (xs) |x| {
        \\            if (x == 42) break x;
        \\        } else break :found;
        \\        return value;
        \\    }
        \\    return 1;
        \\}
        \\export fn main() u8 { return pick("a*b") + 2 * pick("ab") + 4 * pick(""); }
    , "main", 48);
}

test "terminal break supplies the value and only exhaustion returns from the function" {
    const body = " { if (i < skip) continue; break i; } else return n + 99;";
    inline for (.{
        "for (0..n) |i|" ++ body,
        "while (i < n) : (i += 1)" ++ body,
        "for (0..0) |i|" ++ body,
        "blk: { for (0..n) |i| { if (i < skip) continue else break :blk i; } return n + 99; };",
    }, 0..) |loop, index| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        const counter = if (index == 1) "var i: usize = 0;" else "";
        try s.begin("export fn pick(n: usize, skip: usize) usize {" ++ counter ++ "const value = " ++ loop ++
            \\    return value + 10;
            \\}
            \\export fn start() usize { return pick(2, 1); }
        , "start");
        const replay = try s.state.building.units.get("pick").?.state.ready.prepareReplay();
        var scratch: [64]u64 = undefined;
        for (0..5) |n| for (0..5) |skip| {
            const count = if (index == 2) 0 else n;
            try testing.expectEqual(if (skip < count) skip + 10 else n + 99, try replay.execute(&.{ n, skip }, &.{}, &scratch, 128));
        };
    }
}

test "loop exhaustion after a terminal switch keeps only the enclosing defer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn find(n: u8, count: *u8) u8 {
        \\    defer count.* += 10;
        \\    var i = n;
        \\    while (i != 0) {
        \\        defer i -= 1;
        \\        switch (i) { else => continue, 2 => return 7 }
        \\    } else return 0;
        \\}
        \\export fn start() u8 {
        \\    var count: u8 = 0;
        \\    const a = find(1, &count);
        \\    const b = find(3, &count);
        \\    return a + b + count;
        \\}
    , "start", 27);
}

test "while and for statements run else only on exhaustion and clean each scope once" {
    inline for (.{ false, true }) |each| try checkExhaustion(each);
}

fn checkExhaustion(comptime each: bool) !void {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const header = if (each) "for (0..n) |i| {" else "var i: usize = 0; while (i < n) : (i += 1) {";
    const finish = if (each) "return sum;" else "return sum + i;";
    try s.begin(
        \\fn mark(n: usize) usize { return n; }
        \\export fn score(n: usize, stop: usize, quit: usize) usize {
        \\    defer _ = mark(99);
        \\    var sum: usize = 0;
    ++ header ++
        \\        defer _ = mark(i + 10);
        \\        if (i == stop) break;
        \\        if (i == quit) return 70 + i;
        \\        if (i == 1) continue;
        \\        sum += 3;
        \\    } else {
        \\        @branchHint(.likely);
        \\        defer _ = mark(88);
        \\        sum += 20;
        \\    }
    ++ finish ++ "} export fn start() usize { return score(3, 4, 5); }", "start");
    const replay = try s.state.building.units.get("score").?.state.ready.prepareReplay();
    var scratch: [128]u64 = undefined;
    const marks = [_]u64{ 10, 11, 12, 13, 14 };
    for (0..6) |n| for (0..7) |stop| for (0..7) |quit| {
        const steps = @min(n, stop, quit);
        const exhausted = steps == n;
        const visits = steps + @intFromBool(!exhausted);
        var calls: [7]ir.Call = undefined;
        for (0..visits) |i| calls[i] = .{ .arguments = marks[i..][0..1], .result = 0 };
        if (exhausted) calls[visits] = .{ .arguments = &.{88}, .result = 0 };
        calls[steps + 1] = .{ .arguments = &.{99}, .result = 0 };
        const total = (if (each) 3 else 4) * steps - 3 * @as(usize, @intFromBool(steps > 1));
        const expected = if (exhausted) total + 20 else if (steps == stop) total else 70 + steps;
        errdefer print("n={d} stop={d} quit={d}\n", .{ n, stop, quit });
        try testing.expectEqual(expected, try replay.execute(&.{ n, stop, quit }, calls[0 .. steps + 2], &scratch, 128));
    };
}

test "for else distinguishes static exhaustion, terminal break and switch break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\export fn edges(n: usize) usize {
        \\    var x: usize = 0;
        \\    for (0..0) |_| { x += 10; } else { x += 1; }
        \\    for (0..n) |_| { x += 2; break; } else { x += 4; }
        \\    for (0..n) |i| {
        \\        switch (i) { 0 => x += 8, 1 => {}, else => break, }
        \\    } else { return x + 16; }
        \\    return x;
        \\}
        \\export fn start() usize { return edges(3); }
    , "start");
    const replay = try s.state.building.units.get("edges").?.state.ready.prepareReplay();
    var scratch: [64]u64 = undefined;
    for ([_]usize{ 21, 27, 27, 11 }, 0..) |expected, n| {
        try testing.expectEqual(expected, try replay.execute(&.{n}, &.{}, &scratch, 64));
    }
}

test "inner exhaustion continues once and only outer exhaustion calls the void fallback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn done(_: usize) void {}
        \\export fn select(n: usize) usize {
        \\    for (0..n) |i| {
        \\        for (0..i) |_| { return i; } else continue;
        \\    } else done(n);
        \\    return 99;
        \\}
        \\export fn start() usize { return select(3); }
    , "start");
    const replay = try s.state.building.units.get("select").?.state.ready.prepareReplay();
    var scratch: [64]u64 = undefined;
    const done: ir.Call = .{ .arguments = &.{1}, .result = 0 };
    try testing.expectEqual(99, try replay.execute(&.{1}, &.{done}, &scratch, 64));
    try testing.expectEqual(1, try replay.execute(&.{3}, &.{}, &scratch, 64));
}

test "terminal outer transfers distinguish both exhaustion arms and skip the tail" {
    inline for (.{ "break", "continue" }) |action| inline for (.{ true, false }) |each| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        const outer = if (each) "outer: for (0..n) |i| {" else "var i: usize = 0; outer: while (i < n) : (i += 1) {";
        const inner = if (each) "for (0..m) |j| {" else "var j: usize = 0; while (j < m) : (j += 1) {";
        try s.begin(
            \\fn mark(n: usize) usize { return n; }
            \\export fn nested(n: usize, m: usize) usize {
            \\    var score: usize = 0;
        ++ outer ++ "defer _ = mark(score);" ++ inner ++
            \\            score += 1;
            \\            if (j < i) continue;
            \\            score += 10;
        ++ action ++
            \\ :outer;
            \\        } else { score += 100; }
            \\        score += 1000;
            \\    } else { score += 10000; }
            \\    return score;
            \\}
            \\export fn start() usize { return nested(4, 2); }
        , "start");
        const replay = try s.state.building.units.get("nested").?.state.ready.prepareReplay();
        var scratch: [128]u64 = undefined;
        for (0..6) |n| for (0..6) |m| {
            // The first matching index is i. Short rows exhaust instead.
            var expected: usize = 0;
            var marks: [5]u64 = undefined;
            var calls: [5]ir.Call = undefined;
            var visits: usize = 0;
            for (0..n) |i| {
                defer {
                    marks[i] = expected;
                    calls[i] = .{ .arguments = marks[i..][0..1], .result = 0 };
                    visits += 1;
                }
                expected += @min(m, i + 1);
                if (i >= m) {
                    expected += 1100;
                } else {
                    expected += 10;
                    if (std.mem.eql(u8, action, "break")) break;
                }
            } else expected += 10000;
            try testing.expectEqual(expected, try replay.execute(&.{ n, m }, calls[0..visits], &scratch, 256));
        };
    };
}

test "compound assignment consumes a nested for result before the while step" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\export fn remaining(limit: usize) usize {
        \\    var left: usize = 10;
        \\    var n: usize = 1;
        \\    while (n <= limit) : (n += 1) {
        \\        left -= for (0..2) |i| {
        \\            if (i == n) break i;
        \\        } else @as(usize, 4);
        \\    }
        \\    return left;
        \\}
        \\export fn start() usize { return remaining(2); }
    , "start");
    var frames: [1]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try prepareGraph(&s, "remaining", &mem);
    for ([_]usize{ 10, 9, 5 }, 0..) |expected, limit| {
        try testing.expectEqual(expected, try graph.execute(&.{limit}, &frames, &scratch, .{ .blocks = 64 }, &mem));
    }
}

test "nested for else carries the unique prefix across input bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\export fn unique(len: usize) usize {
        \\    const input = "abacbda";
        \\    var out: [7]u8 = undefined;
        \\    var n: usize = 0;
        \\    for (input[0..len]) |c| {
        \\        for (out[0..n]) |seen| {
        \\            if (seen == c) break;
        \\        } else {
        \\            out[n] = c;
        \\            n += 1;
        \\        }
        \\    }
        \\    var word: usize = 0;
        \\    for (out[0..n]) |c| word = word * 256 + c;
        \\    return word;
        \\}
        \\export fn start() usize { return unique(7); }
    , "start");
    var frames: [1]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try prepareGraph(&s, "unique", &mem);
    for ([_]usize{ 0, 0x61, 0x6162, 0x6162, 0x616263, 0x616263, 0x61626364, 0x61626364 }, 0..) |expected, len| {
        try testing.expectEqual(expected, try graph.execute(&.{len}, &frames, &scratch, .{ .blocks = 256 }, &mem));
    }
}

test "loop constants read defaults through their result pointer with and without debug bindings" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const Item = struct { value: u8 = 7 };
        \\const Kind = enum { a, b };
        \\const total = blk: {
        \\    var sum: u8 = 0;
        \\    const info = @typeInfo(Kind).@"enum";
        \\    for (info.field_names) |_| {
        \\        const item: Item = .{};
        \\        sum += item.value;
        \\    }
        \\    break :blk sum;
        \\};
        \\export fn probe() u8 {
        \\    var n: u8 = total;
        \\    for (0..3) |_| {
        \\        const item: Item = .{};
        \\        n += item.value;
        \\    }
        \\    return n;
        \\}
    , "probe", 35);
}

test "a mutable aggregate initializer runs on every loop iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const Pair = struct { n: u8, b: [2]u8 };
        \\fn sum(count: u8) u8 {
        \\    var n: u8 = 0;
        \\    var result: u8 = 0;
        \\    while (n < count) : (n += 1) {
        \\        var p: Pair = .{ .n = n, .b = .{ 2, 7 } };
        \\        p.n += 1;
        \\        p.b[0] += n;
        \\        result += p.n + p.b[0] + p.b[1];
        \\    }
        \\    return result;
        \\}
        \\export fn start() u8 { return sum(3); }
    , "start", 36);
}

test "an inner while else can supply the outer loop's only write to a local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\export fn nested(n: usize) usize {
        \\    var sum: usize = 0;
        \\    var i: usize = 0;
        \\    while (i < n) : (i += 1) {
        \\        var j: usize = 0;
        \\        while (j < i) : (j += 1) {
        \\            if (j == 2) break;
        \\        } else {
        \\            sum += j + 1;
        \\        }
        \\    } else {
        \\        sum += 10;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() usize { return nested(5); }
    , "start");
    const replay = try s.state.building.units.get("nested").?.state.ready.prepareReplay();
    var scratch: [64]u64 = undefined;
    for ([_]usize{ 10, 11, 13, 16, 16, 16 }, 0..) |expected, n| {
        try testing.expectEqual(expected, try replay.execute(&.{n}, &.{}, &scratch, 128));
    }
}

test "while true carries the break value without charging a repeat for break" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn count(n: u16) u16 {
        \\    var i: u16 = 0;
        \\    const x = while (true) : (i += 1) {
        \\        if (i < n) continue;
        \\        break i;
        \\    };
        \\    return x;
        \\}
    ;
    // One call and 999 continues exactly consume the default quota.
    const image = try s.compile(source ++ "export fn main() u16 { const x = comptime count(999); return x - 900; }", "main");
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 99 });
    try testing.expectError(error.BranchQuotaExceeded, s.begin(source ++ "export fn main() u16 { const x = comptime count(1000); return x; }", "main"));
}

test "loop guards see the updated value and retain parameters across calls" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn inc(x: u8) u8 { return x + 1; }
        \\fn count(limit: u8) u8 { var n: u8 = 0; while (n < limit) { n = inc(n); } return n; }
        \\export fn down(x: u8) u8 { var n = x; while (n > 17) n -= 1; return n; }
        \\export fn answer() u8 {
        \\    var x: u16 = 0;
        \\    while (x != 256) : (x += 1) {
        \\        if (down(@intCast(x)) != (if (x < 17) x else 17)) return 1;
        \\    }
        \\    var i: u8 = 0;
        \\    while (i < 5) : (i += 1) {}
        \\    return count(20) + count(0) + down(255) + i;
        \\}
    , "answer");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    var checked = false;
    while (try s.next(worker.allocator())) |job| {
        if (std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "down")) {
            var scratch: [16]u64 = undefined;
            // The executable checks every byte. Only replay the boundaries
            // in Debug IR when we can run it natively.
            for (0..256) |i| {
                if (native) switch (i) {
                    0, 16...19, 255 => {},
                    else => continue,
                };
                const x: u32 = @intCast(i);
                try testing.expectEqual(@min(x, 17), try job.input.execute(&.{x}, &.{}, &scratch, 512));
            }
            try testing.expectError(error.BudgetExceeded, job.input.execute(&.{255}, &.{}, &scratch, 10));
            checked = true;
        }
        try testing.expect(try s.accept(try job.run()));
    }
    try testing.expect(checked);
    const image = try s.finish();
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
}

test "bounded for checks length and transfers current values on continue and break" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn score(first: usize, last: usize) usize {
        \\    var sum: usize = 0;
        \\    for (first..last) |i| {
        \\        sum += 1;
        \\        if (i == 4) continue;
        \\        sum += i;
        \\        if (i == 7) break;
        \\        sum += 2;
        \\    }
        \\    return sum;
        \\}
        \\export fn answer() u8 { return @intCast(score(3, 11)); }
    , "answer");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    const scratch = try worker.allocator().alloc(u64, job.input.values.len);
    for (0..12) |first| for (0..12) |last| {
        const actual = job.input.execute(&.{ first, last }, &.{}, scratch, 64);
        if (first > last) {
            try testing.expectError(error.Overflow, actual);
            continue;
        }
        var expected: usize = 0;
        for (first..last) |i| {
            expected += switch (i) {
                4 => 1,
                7 => 8,
                else => i + 3,
            };
            if (i == 7) break;
        }
        try testing.expectEqual(expected, try actual);
    };
    try testing.expect(try s.accept(try job.run()));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 32 });
    try testing.expectError(error.Overflow, s.compile("export fn answer() usize { var n: usize = 0; for (5..3) |i| n += i; return n; }", "answer"));
}

test "indexed slices advance past skipped elements and array breaks bypass the step" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\fn pair(xs: []const u8) usize {
        \\    var sum: usize = 0;
        \\    for (xs, 0..) |x, i| {
        \\        if (x == 8) continue;
        \\        sum += i + x;
        \\        if (i == 2) break;
        \\    }
        \\    return sum;
        \\}
        \\export fn answer() u8 {
        \\    const xs = [_]u8{3, 8, 5, 90};
        \\    var sum: usize = 0;
        \\    for (0..4) |i| { sum += i; continue; }
        \\    for (xs, 0..) |x, i| { sum += x + i; break; }
        \\    return @intCast(pair(&xs) + sum);
        \\}
    , "answer");
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 19 });
}

test "a labeled while condition advances only on matching switch arms" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn takeZ(bytes: []const u8, p: *usize) error{Bad}!bool {
        \\    if (p.* == bytes.len) return false;
        \\    if (bytes[p.*] == '?') return error.Bad;
        \\    if (bytes[p.*] != 'z') return false;
        \\    p.* += 1;
        \\    return true;
        \\}
        \\fn count(bytes: []const u8, p: *usize) error{Bad}!u8 {
        \\    var n: u8 = 0;
        \\    while (more: {
        \\        const saved = p.*;
        \\        if (saved < bytes.len and switch (bytes[saved]) {
        \\            'x', 'y' => take: {
        \\                p.* += 1;
        \\                break :take true;
        \\            },
        \\            else => false,
        \\        }) break :more true;
        \\        p.* = saved;
        \\        if (try takeZ(bytes, p)) break :more true;
        \\        p.* = saved;
        \\        break :more false;
        \\    }) n += 1;
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var pos: usize = 0;
        \\    const a = count("xy!", &pos) catch return 1;
        \\    const b = count("xyz", &pos) catch return 2;
        \\    _ = count("xyz?", &pos) catch return a * 20 + b + @as(u8, @intCast(pos));
        \\    return 3;
        \\}
    , "start", 44);
}

test "fallible boolean guards break from a returned block before rollback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn step(p: *u8) error{Full}!bool {
        \\    p.* += 1;
        \\    if (p.* == 5) return error.Full;
        \\    return p.* != 3;
        \\}
        \\fn run(p: *u8) error{Full}!bool {
        \\    return done: {
        \\        const saved = p.*;
        \\        if (try step(p) and try step(p)) break :done true;
        \\        p.* = saved;
        \\        break :done false;
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    if (!(run(&n) catch return 1)) return 2;
        \\    if (run(&n) catch return 3) return 4;
        \\    var k: u8 = 3;
        \\    _ = run(&k) catch return n * 10 + k;
        \\    return 6;
        \\}
    , "start", 25);
}

test "successive fallible guards share a value label without nesting the statements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn step(p: *u8, stop: u8) error{Full}!bool {
        \\    p.* += 1;
        \\    if (p.* == 73) return error.Full;
        \\    return p.* == stop;
        \\}
        \\fn run(p: *u8, stop: u8) error{Full}!bool {
        \\    return done: {
        \\        if (first: {
        \\            if (try step(p, stop)) { p.* += 2; break :first true; }
        \\            break :first false;
        \\        }) break :done true;
        \\        p.* += 1;
    ++ repeat("if (try step(p, stop)) break :done true; p.* += 1;", 71) ++
        \\        break :done false;
        \\    };
        \\}
        \\export fn pick(seed: u8, stop: u8) u8 {
        \\    var n = seed;
        \\    if (run(&n, stop) catch return 255) return n;
        \\    return n + 1;
        \\}
        \\export fn start() u8 { return pick(0, 51); }
    ;
    try s.begin(source, "start");
    var frames: [3]ir.Frame = undefined;
    var scratch: [4096]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try prepareGraph(&s, "pick", &mem);
    for ([_][3]u8{ .{ 0, 1, 3 }, .{ 0, 51, 51 }, .{ 1, 51, 146 }, .{ 0, 75, 255 }, .{ 1, 144, 144 } }) |case| {
        try testing.expectEqual(case[2], try graph.execute(&.{ case[0], case[1] }, &frames, &scratch, .{ .blocks = 1024 }, &mem));
    }
}

test "a nested deferred assignment carries its local across loop edges" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\export fn start() u8 {
        \\    var previous: u8 = 1;
        \\    var sum: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < 4) : (i += 1) {
        \\        if (i == 1) {
        \\            defer previous = 7;
        \\            continue;
        \\        }
        \\        if (i == 3) {
        \\            defer previous = 20;
        \\            break;
        \\        }
        \\        {
        \\            defer previous = i + 2;
        \\            sum += previous;
        \\        }
        \\        sum += previous;
        \\    }
        \\    return sum + previous;
        \\}
    , "start", 34);
}

test "switch redispatch keeps break and continue targeting the surrounding loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\export fn start() u8 {
        \\    var i: u8 = 0;
        \\    var sum: u8 = 0;
        \\    while (i < 5) : (i += 1) {
        \\        sw: switch (i) {
        \\            0 => continue :sw 1,
        \\            1 => { sum += 3; continue; },
        \\            3 => break,
        \\            else => {},
        \\        }
        \\        sum += 10;
        \\    }
        \\    return sum + i;
        \\}
    , "start", 19);
}

test "null and a runtime enum peer infer an optional enum in either order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const E = enum(u32) { zero, other = 9, _ };
        \\fn choose(flag: bool, tag: E) u8 {
        \\    const a = if (flag) null else tag;
        \\    const b = if (flag) tag else null;
        \\    return @intCast(@intFromEnum(a orelse .other) + @intFromEnum(b orelse .other));
        \\}
        \\export fn start() u8 {
        \\    return choose(true, .zero) * 10 + choose(false, .other);
        \\}
    , "start", 108);
}

test "a tagged union assignment selects a payloadless field after a payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\export fn start() u8 {
        \\    var state: union(enum) { empty, seen, number: u8 } = .{ .number = 9 };
        \\    state = .seen;
        \\    return switch (state) {
        \\        .empty => 1,
        \\        .seen => 42,
        \\        .number => |n| n,
        \\    };
        \\}
    , "start", 42);
}

test "a nested deferred assignment initializes a later loop iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\export fn start() u8 {
        \\    var previous: u8 = undefined;
        \\    var i: u8 = 0;
        \\    while (true) : (i += 1) {
        \\        if (i == 0) {
        \\            defer previous = 42;
        \\            continue;
        \\        }
        \\        return previous;
        \\    }
        \\}
    , "start", 42);
}

test "a nested defer restores the indexed slice before the loop advances" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn sum(data: [][]const u8) usize {
        \\    var i: usize = 0;
        \\    var result: usize = 0;
        \\    while (i < data.len) {
        \\        {
        \\            const saved = data[i];
        \\            data[i] = saved[1..];
        \\            defer data[i] = saved;
        \\            result += data[i].len;
        \\        }
        \\        result += data[i].len * 10;
        \\        i += 1;
        \\    }
        \\    return result;
        \\}
        \\export fn start() usize {
        \\    var data = [2][]const u8{ "a", "bcd" };
        \\    const result = sum(&data);
        \\    if (data[0].len != 1 or data[1].len != 3) return 0;
        \\    return result;
        \\}
    , "start", 42);
}

test "for returns through the shortened buffer before restoring the slice" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\fn write(data: [][]u8) usize {
        \\    data[0][0] = 42;
        \\    return data[0].len;
        \\}
        \\fn fill(data: [][]u8) usize {
        \\    var n: usize = 0;
        \\    for (data, 0..) |buf, i| {
        \\        buf[0] = @intCast(i + 7);
        \\        n += 1;
        \\        if (buf.len == 1) continue;
        \\        data[i] = buf[1..];
        \\        defer data[i] = buf;
        \\        return n + write(data[i..]);
        \\    }
        \\    return n;
        \\}
        \\export fn answer() u8 {
        \\    var bytes = [4]u8{0, 0, 0, 0};
        \\    var data: [3][]u8 = undefined;
        \\    data[0] = bytes[0..1];
        \\    data[1] = bytes[1..3];
        \\    data[2] = bytes[3..4];
        \\    if (fill(data[0..0]) != 0 or fill(data[0..1]) != 1) return 1;
        \\    if (fill(&data) != 3 or data[1].len != 2 or data[1][0] != 8) return 2;
        \\    if (bytes[0] != 7 or bytes[3] != 0) return 3;
        \\    return bytes[2];
        \\}
    , "answer");
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
}

test "an inner while breaks to a block in the current outer iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn run(stop: u8) u8 {
        \\    var total: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < 2) : (i += 1) {
        \\        done: {
        \\            var j: u8 = 0;
        \\            while (j < 3) : (j += 1) {
        \\                total += 1;
        \\                switch (j) {
        \\                    1 => if (stop == i) break :done,
        \\                    else => {},
        \\                }
        \\            }
        \\            total += 10;
        \\        }
        \\        total += 20;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return run(0); }
    , "start", 55);
}

test "a terminating inner while unwinds only the scopes each transfer leaves" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var log: u32 = 0;
        \\fn note(n: u32) void { log = log * 10 + n; }
        \\fn run(mode: u8) u8 {
        \\    var i: u8 = 0;
        \\    outer: while (i < 2) : (i += 1) {
        \\        defer note(2);
        \\        var j: u8 = 0;
        \\        while (true) {
        \\            defer note(1);
        \\            j += 1;
        \\            if (j == 1) continue;
        \\            if (i == 1 and mode == 1) break :outer;
        \\            if (i == 1 and mode == 2) return @intCast(log % 100);
        \\            if (j == 2) continue :outer;
        \\        }
        \\    }
        \\    return i;
        \\}
        \\export fn start() u8 { const result =
    ;
    // Each outer iteration leaves the inner scope twice. Return reads 1121
    // before the last two deferred calls append 12.
    const tail = "; if (log != 112112) return 0; return result; }";
    try checkSource(&s, source ++ "run(0)" ++ tail, "start", 2);
    try checkSource(&s, source ++ "run(1)" ++ tail, "start", 1);
    try checkSource(&s, source ++ "run(2)" ++ tail, "start", 21);
}

test "the last inner arm continues the outer loop without stepping its exhaustion path" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn run(n: u8) u8 {
        \\    var sum: u8 = 0;
        \\    var i: u8 = 0;
        \\    outer: while (i < n) : (i += 1) {
        \\        var j: u8 = 0;
        \\        while (j < 2) : (j += 1) {
        \\            if (i == 1) {
        \\                sum += 2;
        \\                continue;
        \\            } else {
        \\                sum += 3;
        \\                continue :outer;
        \\            }
        \\        }
        \\        sum += 10;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 { return run(3); }
    , "start", 20);
}

test "inline for exhaustion continues the labeled outer inline loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\export fn start() usize {
        \\    var score: usize = 0;
        \\    outer: inline for (0..3) |i| {
        \\        inner: inline for (0..2) |j| {
        \\            if (i == j + 1) break :inner;
        \\        } else {
        \\            continue :outer;
        \\        }
        \\        score = score * 10 + i + 1;
        \\    }
        \\    return score;
        \\}
    , "start", 23);
}

test "nested loops seed fresh counters from each row and expand inline updates in order" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn sum(rows: usize, cols: usize) usize {
        \\    var row: usize = 0;
        \\    var a: usize = 1;
        \\    var b: usize = 0;
        \\    while (row < rows) : (row += 1) {
        \\        var col: usize = row;
        \\        while (col < cols) : (col += 1) {
        \\            comptime var lane: usize = 1;
        \\            inline while (lane < 7) : (lane += 2) {
        \\                a += col + lane;
        \\                b += a;
        \\            }
        \\        }
        \\    }
        \\    return b;
        \\}
        \\export fn answer() usize { return sum(3, 4); }
    , "answer");
    const replay = try s.state.building.units.get("sum").?.state.ready.prepareReplay();
    var scratch: [128]u64 = undefined;
    for (0..6) |rows| for (0..6) |cols| {
        var prefix: usize = 1;
        var expected: usize = 0;
        // The three prefixes add 1, 1+3 and 1+3+5, plus 1+2+3 columns.
        for (0..@min(rows, cols)) |row| for (row..cols) |col| {
            expected += 3 * prefix + 6 * col + 14;
            prefix += 3 * col + 9;
        };
        try testing.expectEqual(expected, try replay.execute(&.{ rows, cols }, &.{}, &scratch, 256));
    };
}

test "inline for writes named fields of a local record across runtime iterations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const R = struct { a: usize, b: usize };
        \\fn fill(limit: usize) usize {
        \\    var r: R = .{ .a = 8, .b = 12 };
        \\    var i: usize = 0;
        \\    while (i < limit) : (i += 1) {
        \\        inline for (@typeInfo(R).@"struct".field_names, 0..) |name, j| {
        \\            if (i == j) @field(r, name) = 20 + i;
        \\        }
        \\    }
        \\    return r.a * 2 + r.b;
        \\}
        \\export fn start() usize {
        \\    if (fill(0) != 28 or fill(1) != 52) return 0;
        \\    return fill(2);
        \\}
    , "start", 61);
}

test "inline for skips an optional field write on a discarded branch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const R = struct { a: usize };
        \\fn fill(r: *R, limit: usize) void {
        \\    var i: usize = 0;
        \\    while (i < limit) : (i += 1) {
        \\        inline for (@typeInfo(R).@"struct".field_names, 0..) |name, j| {
        \\            if (j == 0) {
        \\                @field(r, name) = i + 7;
        \\            } else {
        \\                @field(@field(r, name).?, name) = i;
        \\            }
        \\        }
        \\    }
        \\}
        \\export fn start() usize {
        \\    var r: R = .{ .a = 3 };
        \\    fill(&r, 2);
        \\    return r.a;
        \\}
    , "start", 8);
}

test "inline for writes named fields through a pointer in a runtime loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const R = struct { a: usize, b: usize };
        \\fn fill(r: *R, limit: usize) void {
        \\    var i: usize = 0;
        \\    while (i < limit) : (i += 1) {
        \\        inline for (@typeInfo(R).@"struct".field_names, 0..) |name, j| {
        \\            if (i == j) @field(r, name) = 10 + i;
        \\        }
        \\    }
        \\}
        \\export fn start() usize {
        \\    var r: R = .{ .a = 3, .b = 7 };
        \\    fill(&r, 2);
        \\    return r.a * 2 + r.b;
        \\}
    , "start", 31);
}

test "inline ranges rebind captures and locals, carrying only outer effects" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try s.begin(
        \\export fn score(rows: usize) usize {
        \\    var row: usize = 0;
        \\    var x: usize = 0;
        \\    while (row < rows) : (row += 1) {
        \\        inline for (0..2) |_| {
        \\            const next = x * 10 + row + 1;
        \\            x = next;
        \\        }
        \\    }
        \\    inline for (2..5) |i| {
        \\        var digit: usize = i;
        \\        digit += 1;
        \\        x = x * 10 + digit;
        \\    }
        \\    inline for (0..5) |j| {
        \\        const width = 8 / (1 << j);
        \\        comptime if (width < 4) break;
        \\        x = x * 10 + width;
        \\    }
        \\    return x;
        \\}
        \\export fn answer() usize { return score(2); }
    , "answer");
    const replay = try s.state.building.units.get("score").?.state.ready.prepareReplay();
    var scratch: [128]u64 = undefined;
    for ([_]u64{ 34584, 1134584, 112234584 }, 0..) |expected, rows| {
        try testing.expectEqual(expected, try replay.execute(&.{rows}, &.{}, &scratch, 256));
    }
}

test "a guarded switch can break an inline loop or return an error" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const Mode = enum { first, fail };
        \\fn work(k: usize, seen: bool, mode: Mode) !u8 {
        \\    var n: u8 = 0;
        \\    inline for (0..2) |i| {
        \\        n += 1;
        \\        if (k == i) {
        \\            if (seen) {
        \\                switch (mode) {
        \\                    .first => { n += 10; break; },
        \\                    .fail => return error.Bad,
        \\                }
        \\            }
        \\            n += 20;
        \\            break;
        \\        }
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    if ((work(0, true, .first) catch return 1) != 11) return 2;
        \\    if ((work(1, false, .fail) catch return 3) != 22) return 4;
        \\    return work(0, true, .fail) catch 42;
        \\}
    , "start", 42);
}

test "nested breaks to the same inline for join before the next iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn search(n: usize, early: bool) usize {
        \\    var sum: usize = 0;
        \\    inline for (0..2) |i| {
        \\        sum += 1;
        \\        if (n == i) {
        \\            if (early) {
        \\                sum += 10;
        \\                break;
        \\            }
        \\            var extra: usize = 19;
        \\            extra += 1;
        \\            sum += extra;
        \\            break;
        \\        }
        \\    } else {
        \\        sum += 30;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() usize {
        \\    if (search(0, true) != 11 or search(1, false) != 22) return 0;
        \\    if (search(0, false) != 21 or search(1, true) != 12) return 1;
        \\    return search(2, true);
        \\}
    , "start", 32);
}

test "inline for returns an error from the else block only on exhaustion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn find(n: usize) error{UnknownField}!usize {
        \\    var seen: usize = 0;
        \\    inline for (0..3) |i| {
        \\        seen += 1;
        \\        if (i == n) break;
        \\    } else {
        \\        return error.UnknownField;
        \\    }
        \\    return seen;
        \\}
        \\export fn start() usize {
        \\    if ((find(0) catch return 1) != 1) return 2;
        \\    if ((find(2) catch return 3) != 3) return 4;
        \\    return find(3) catch |err| switch (err) { error.UnknownField => 42 };
        \\}
    , "start", 42);
}

test "inline for joins try before break in an expanded function" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn read(n: u8) error{Bad}!u8 {
        \\    if (n == 1) return error.Bad;
        \\    return n + 10;
        \\}
        \\inline fn find(n: u8) error{Bad,Missing}!u8 {
        \\    var value: u8 = 0;
        \\    inline for (0..3) |i| {
        \\        if (i == n) {
        \\            value = try read(n);
        \\            break;
        \\        }
        \\    } else {
        \\        return error.Missing;
        \\    }
        \\    return value + 1;
        \\}
        \\fn run(n: u8) u8 {
        \\    return find(n) catch |err| switch (err) { error.Bad => 21, error.Missing => 22 };
        \\}
        \\export fn start() u8 {
        \\    if (run(0) != 11) return 1;
        \\    if (run(1) != 21) return 2;
        \\    if (run(2) != 13) return 3;
        \\    if (run(3) != 22) return 4;
        \\    return 42;
        \\}
    , "start", 42);
}

test "inline for distinguishes a zero return before break from ordinary exhaustion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\inline fn find(n: u8) u8 {
        \\    var value: u8 = 7;
        \\    inline for (0..2) |i| {
        \\        if (i == n) {
        \\            if (n == 1) return 0;
        \\            value = 5;
        \\            break;
        \\        }
        \\    }
        \\    return value;
        \\}
        \\fn run(n: u8) u8 { return find(n); }
        \\export fn start() u8 {
        \\    if (run(0) != 5) return 1;
        \\    if (run(1) != 0) return 2;
        \\    return run(2);
        \\}
    , "start", 7);
}

test "inline for runs the else block only on exhaustion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn match(n: usize) usize {
        \\    var sum: usize = 0;
        \\    inline for (0..3) |i| {
        \\        sum += 1;
        \\        if (n == i) break;
        \\    } else {
        \\        var extra: usize = 9;
        \\        extra += 1;
        \\        sum += extra;
        \\        if (n == 4) return 20;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() usize {
        \\    return match(0) + match(1) * 4 + match(3) + match(4);
        \\}
    , "start", 42);
}

test "a comptime loop continues past a local function declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\inline fn sum() u8 {
        \\    comptime {
        \\        var n: u8 = 0;
        \\        for (0..4) |i| {
        \\            if (i == 1) continue;
        \\            const read = struct { fn read(x: u8) u8 { return x; } }.read;
        \\            n += read(@intCast(i));
        \\        }
        \\        return n;
        \\    }
        \\}
        \\export fn start() u8 { return sum(); }
    , "start", 5);
}

test "guarded comptime continue joins the next expansion before loop exhaustion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn find(n: usize) usize {
        \\    var out: usize = 0;
        \\    inline for (1..4) |i| {
        \\        if (i != n) comptime continue;
        \\        out += i;
        \\        comptime break;
        \\    } else out = 9;
        \\    return out;
        \\}
        \\export fn start() usize { return find(1) * 100 + find(2) * 10 + find(4); }
    , "start", 129);
}

test "explicit comptime exits select the inline loop's break or exhaustion path" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\export fn start() usize {
        \\    var n: usize = 0;
        \\    inline for (2..5) |i| {
        \\        n += i;
        \\        comptime break;
        \\    } else n = 9;
        \\    inline for (2..5) |i| {
        \\        n += i;
        \\        comptime continue;
        \\    } else n += 4;
        \\    return n;
        \\}
    , "start", 15);
}

test "inline ranges charge expanded back edges and require comptime continue" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix = "export fn answer() usize { inline for (0..1000) |_| {} ";
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ "inline for (0..1) |_| {} return 0; }", "answer"));
    try testing.expectEqual(1000, s.diagnostic.?.reason.branch_quota);
    try s.begin("export fn answer() usize { @setEvalBranchQuota(1001); inline for (0..1001) |_| {} return 0; }", "answer");
    s.cancel();
    try checkSource(&s,
        \\export fn answer() u8 {
        \\    var n: u8 = 0;
        \\    for (0..6) |_| {
        \\        @setEvalBranchQuota(2000);
        \\        n += 7;
        \\    }
        \\    return n;
        \\}
    , "answer", 42);
    const runtime = "export fn answer() usize { return run(1); } fn run(n: usize) usize { ";
    try testing.expectError(error.UnsupportedCondition, s.begin(runtime ++ "inline for (0..n) |_| {} return n; }", "answer"));
    try testing.expectError(error.UnsupportedCondition, s.begin(runtime ++ "inline for (0..2) |i| { comptime if (n == i) break; } return n; }", "answer"));
    try testing.expectError(error.ComptimeControlFlow, s.begin(runtime ++ "\ninline for (0..2) |i| { if (n == i) continue; } return n; }", "answer"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("comptime control flow inside runtime block", d.reason.lowering);
    try testing.expectEqual(2, d.location.line);
    try testing.expectEqual(37, d.location.column);
    try testing.expectEqual(1, d.notes.len);
    try testing.expectEqualStrings("runtime control flow here", d.notes[0].message);
    try testing.expectEqual(2, d.notes[0].location.line);
    try testing.expectEqual(31, d.notes[0].location.column);
    const guarded = "inline for (0..2) |i| { if (n == i) break; } return n; }";
    try testing.expectError(error.BranchQuotaExceeded, s.begin(runtime ++ "inline for (0..999) |_| {} " ++ guarded, "answer"));
    try s.begin(runtime ++ "inline for (0..998) |_| {} " ++ guarded, "answer");
    s.cancel();
    try s.begin(prefix ++
        \\    var x: usize = 1;
        \\    inline for (2..2) |_| @compileError("empty");
        \\    inline for (3..9000) |i| {
        \\        x += i;
        \\        if (i == 3) break;
        \\        x += 100;
        \\    }
        \\    inline for (5..9000) |i| { x *= i; break; }
        \\    return x;
        \\}
    , "answer");
    const replay = try s.state.building.units.get("answer").?.state.ready.prepareReplay();
    var scratch: [64]u64 = undefined;
    try testing.expectEqual(20, try replay.execute(&.{}, &.{}, &scratch, 64));
}

test "inline while needs a known condition and charges the backwards branch quota" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn answer() usize {
        \\    var total: usize = 0;
        \\    while (total < 3) {
        \\        comptime var j: usize = 0;
        \\        inline while (
    ;
    const suffix =
        \\) : (j += 1) { total += j; }
        \\    }
        \\    return total;
        \\}
    ;
    try testing.expectError(error.UnsupportedCondition, s.begin(prefix ++ "j < total" ++ suffix, "answer"));
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ "j < 1001" ++ suffix, "answer"));
}

test "a runtime decision outside the target inline loop does not restrict its continue" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn visit(stop: bool) void {
        \\    outer: inline for (0..2) |i| {
        \\        if (i == 1) break :outer;
        \\        if (stop) {
        \\            inline for (0..2) |j| {
        \\                if (j == 0) continue
    ;
    const suffix =
        \\;
        \\            }
        \\        }
        \\    }
        \\}
        \\export fn answer() u8 { visit(true); return 1; }
    ;
    try s.begin(prefix ++ suffix, "answer");
    s.cancel();
    try testing.expectError(error.ComptimeControlFlow, s.begin(prefix ++ " :outer" ++ suffix, "answer"));
    try testing.expectEqual(6, s.diagnostic.?.location.line);
    try testing.expectEqual(4, s.diagnostic.?.notes[0].location.line);
}

test "a runtime optional while cannot continue the outer inline loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.ComptimeControlFlow, s.begin(
        \\export fn answer() u8 {
        \\    var item: ?usize = undefined;
        \\    _ = &item;
        \\    outer: inline for (0..2) |_| {
        \\        while (item) |_| continue :outer;
        \\    }
        \\    return 1;
        \\}
    , "answer"));
    try testing.expectEqual(26, s.diagnostic.?.location.column);
    try testing.expectEqual(16, s.diagnostic.?.notes[0].location.column);
}

test "inline exits keep the effects before the selected break and skip later trips" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try checkSource(&s,
        \\fn scan(x: u8) u32 {
        \\    var n: u32 = 0;
        \\    outer: inline for ([_]u8{1, 2}) |a| {
        \\        inline for ([_]u8{3, 4}) |b| {
        \\            n = n * 10 + b;
        \\            if (a * 10 + b == x) { n += 1; break :outer; }
        \\        }
        \\        n += 2;
        \\    }
        \\    return n;
        \\}
        \\export fn answer() u32 { return scan(23); }
    , "answer", 364);
    try checkSource(&s,
        \\fn scan(x: u8) u32 {
        \\    var n: u32 = 0;
        \\    const y = inline for ([_]u8{1, 2, 3}) |a| {
        \\        n = n * 10 + a;
        \\        switch (x) { a => { n += 1; break x; }, else => {} }
        \\    } else 9;
        \\    return n * 10 + y;
        \\}
        \\export fn answer() u32 { return scan(2) * 10000 + scan(0); }
    , "answer", 1321239);
    try checkSource(&s,
        \\fn scan(x: u8) u32 {
        \\    var n: u32 = 0;
        \\    inline for ([_]u8{1, 2}) |v| {
        \\        defer n += 5;
        \\        switch (x) {
        \\            v => { n += 1; break; },
        \\            else => { n += 3; break; },
        \\        }
        \\    }
        \\    return n;
        \\}
        \\export fn answer() u32 { return scan(1) * 10 + scan(0); }
    , "answer", 68);
}

test "inline break decisions match a runtime traversal for every pair of destinations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\export fn visit(skip: usize, stop: usize) usize {
        \\    var trace: usize = 0;
        \\    outer: inline for (1..4) |row| {
        \\        inline for (1..4) |col| {
        \\            trace = trace * 10 + col;
        \\            if (col == skip) break;
        \\            if (row == stop) { if (col == 2) break :outer; }
        \\        }
        \\        trace += 5;
        \\    }
        \\    return trace;
        \\}
        \\export fn answer() usize { return visit(0, 0); }
    , "answer");
    const replay = try s.state.building.units.get("visit").?.state.ready.prepareReplay();
    var scratch: [512]u64 = undefined;
    for (0..4) |skip| for (0..4) |stop| {
        var expected: usize = 0;
        for (1..4) |row| {
            if (skip == 1) {
                expected = expected * 10 + 6;
            } else if (skip == 2) {
                expected = expected * 100 + 17;
            } else if (row == stop) {
                expected = expected * 100 + 12;
                break;
            } else expected = expected * 1000 + 128;
        }
        try testing.expectEqual(expected, try replay.execute(&.{ skip, stop }, &.{}, &scratch, 512));
    };
}

test "inline break bypasses a later return but exhaustion takes it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn scan(x: u8) u32 {
        \\    var n: u32 = 0;
        \\    inline for ([_]u8{1, 2}) |v| {
        \\        n += 1;
        \\        if (x == v) break;
        \\        if (v == 2) return 99;
        \\        n += 4;
        \\    }
        \\    return n;
        \\}
        \\export fn answer() u32 { return scan(1) * 10000 + scan(2) * 100 + scan(0); }
    , "answer", 10699);
    try checkSource(&s,
        \\fn scan(x: u8) u32 {
        \\    const hit = blk: {
        \\        inline for ([_]u8{0, 2, 4}) |v| {
        \\            if (x == v) break :blk v;
        \\        }
        \\        return 99;
        \\    };
        \\    return hit;
        \\}
        \\export fn answer() u32 { return scan(0) * 10000 + scan(2) * 100 + scan(1); }
    , "answer", 299);
}

test "nested inline loops step on continue and preserve the break index" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try checkSource(&s,
        \\export fn answer() u32 { return scan("ax{{b}}c"); }
        \\fn scan(comptime bytes: []const u8) u32 {
        \\    comptime var i = 0;
        \\    var trace: u32 = 0;
        \\    inline while (true) {
        \\        const start = i;
        \\        inline while (i < bytes.len) : (i += 1) {
        \\            switch (bytes[i]) {
        \\                '{', '}' => break,
        \\                'x' => continue,
        \\                else => {},
        \\            }
        \\            trace += 1;
        \\        }
        \\        comptime var end = i;
        \\        comptime var escaped = false;
        \\        if (i + 1 < bytes.len and bytes[i + 1] == bytes[i]) {
        \\            end += 1;
        \\            i += 2;
        \\            escaped = true;
        \\        }
        \\        trace = trace * 100 + (end - start) * 10 + i;
        \\        if (escaped) continue;
        \\        break;
        \\    }
        \\    return trace;
        \\}
    , "answer", 1352818);
}

test "runtime while carries updates from an inline while with a local counter" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try checkSource(&s,
        \\fn sum(items: []const u8) u8 {
        \\    var i: usize = 0;
        \\    var total: u8 = 0;
        \\    while (i + 2 <= items.len) : (i += 2) {
        \\        comptime var j = 0;
        \\        inline while (j < 2) : (j += 1) {
        \\            total += items[i + j];
        \\        }
        \\    }
        \\    return total;
        \\}
        \\export fn answer() u8 { return sum(&.{ 1, 3, 5, 9, 21 }); }
    , "answer", 18);
}

test "inline while preserves comptime integers and emits each runtime call" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try checkSource(&s,
        \\export fn answer() u8 {
        \\    comptime var i = -2;
        \\    comptime var sum = 7;
        \\    inline while (i < 5) : (i += 2) sum += i;
        \\    return sum;
        \\}
    , "answer", 11);
    try checkSource(&s,
        \\export fn answer() u8 {
        \\    comptime var n = 0;
        \\    inline for (0..3) |_| { n += 1; }
        \\    var digits: u8 = 0;
        \\    inline while (n < 9) : (n += 1) {
        \\        const digit: u8 = n;
        \\        if (n == 4) continue;
        \\        if (n == 6) break;
        \\        digits = digits * 10 + digit;
        \\    }
        \\    return digits + n;
        \\}
    , "answer", 41);
    try checkSource(&s,
        \\export fn answer() u8 {
        \\    const S = struct {
        \\        noinline fn append(n: *u8, digit: u8) void { n.* = n.* * 10 + digit; }
        \\    };
        \\    var n: u8 = 0;
        \\    comptime var i: u8 = 1;
        \\    inline while (i < 4) : (i += 1) {
        \\        @call(.auto, S.append, .{ &n, i });
        \\    }
        \\    return n;
        \\}
    , "answer", 123);
    try testing.expectError(error.ComptimeStore, s.begin(
        \\export fn answer() u8 { return choose(true); }
        \\fn choose(flag: bool) u8 {
        \\    comptime var n = 1;
        \\    if (flag) { n += 1; }
        \\    return n;
        \\}
    , "answer"));
    try testing.expectEqualStrings("store to comptime variable depends on runtime condition", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("runtime condition here", s.diagnostic.?.notes[0].message);
}

test "comptime writes after a runtime join stay in the declaring scope" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{ "", ": usize" }) |ty| {
        const prefix =
            \\export fn answer() usize { return run(true); }
            \\fn run(flag: bool) usize {
            \\    comptime var i
        ++ ty ++ " = 0;\n";
        try testing.expectError(error.ComptimeStore, s.begin(prefix ++ "if (flag) return 0 else { i += 1; } return i; }", "answer"));
        try testing.expectEqual(5, s.diagnostic.?.notes[0].location.column);
        try testing.expectError(error.ComptimeStore, s.begin(prefix ++ "while (flag) { i += 1; } return i; }", "answer"));
        try testing.expectEqual(8, s.diagnostic.?.notes[0].location.column);
        try testing.expectEqualStrings("runtime condition here", s.diagnostic.?.notes[0].message);
        try s.begin(prefix ++
            \\    var x: usize = 0;
            \\    inline while (i < 2) : (i += 1) {
            \\        if (flag) x += 1;
            \\    }
            \\    return x + i;
            \\}
        , "answer");
        s.cancel();
    }
}

test "comptime stores in a non-inline loop need a reached body or step" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "export fn answer() u8 { comptime var x: u8 = 2;\n";
    const tail = " return x; }";
    inline for (.{ "while (x < 4) : (x += 1) {}", "while (x < 4) { x += 1; break; }" }) |loop| {
        try testing.expectError(error.ComptimeStore, s.begin(head ++ loop ++ tail, "answer"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings("cannot store to comptime variable in non-inline loop", d.reason.lowering);
        try testing.expectEqual(2, d.location.line);
        try testing.expectEqual(std.mem.findScalar(u8, loop, '+').? + 1, d.location.column);
        try testing.expectEqualStrings("non-inline loop here", d.notes[0].message);
        try testing.expectEqual(1, d.notes[0].location.column);
    }
    try checkSource(&s, head ++ "while (x > 4) { x += 1; }" ++ tail, "answer", 2);
    try checkSource(&s, head ++ "while (x < 4) : (x += 1) { break; }" ++ tail, "answer", 2);
    try checkSource(&s, head ++ "inline while (x < 4) : (x += 1) {}" ++ tail, "answer", 4);
}

test "comptime stores in known switch arms retain the enclosing runtime condition" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.ComptimeStore, s.begin(
        \\export fn answer() u8 { return run(true); }
        \\fn run(flag: bool) u8 {
        \\    comptime var n = 2;
        \\    if (flag) {
        \\        switch (n) { 2 => n = 4, else => unreachable }
        \\    }
        \\    return n;
        \\}
    , "answer"));
    const d = s.diagnostic.?;
    try testing.expectEqual(5, d.location.line);
    try testing.expectEqual(29, d.location.column);
    try testing.expectEqual(4, d.notes[0].location.line);
    try testing.expectEqual(9, d.notes[0].location.column);
}

test "an error switch forbids comptime stores to variables outside the reached arm" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head =
        \\fn read(n: u32) !u32 { return if (n == 2) error.Bad else n; }
        \\fn run(n: u32) u32 {
        \\    var sum: u32 = 1;
        \\    var row: [2]u32 = .{ 0, 5 }; row[0] = 1;
        \\
    ;
    const tail =
        \\
        \\    sum += v;
        \\    return sum + row[1];
        \\}
        \\export fn answer() u32 { return
    ;
    const Case = struct { body: []const u8, arg: []const u8, column: u32, note: u32 };
    const rejected = [_]Case{
        .{ .body = "const v = read(n) catch |err| switch (err) { error.Bad => arm: { sum += 3; break :arm 8; } };", .arg = "2", .column = 70, .note = 19 },
        .{ .body = "const v = read(n) catch |err| switch (err) { error.Bad => arm: { row[1] = 3; break :arm 8; } };", .arg = "2", .column = 73, .note = 19 },
        .{ .body = "const v = if (read(n)) |x| arm: { sum += x; break :arm x; } else |err| switch (err) { error.Bad => 8 };", .arg = "1", .column = 39, .note = 19 },
        .{ .body = "var v: u32 = 0; if (read(n)) |x| { v = x; } else |err| switch (err) { error.Bad => { v = 8; } }", .arg = "2", .column = 88, .note = 25 },
    };
    inline for (rejected) |case| {
        try testing.expectError(error.ComptimeStore, s.begin(head ++ case.body ++ tail ++ " comptime run(" ++ case.arg ++ "); }", "answer"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings("store to comptime variable depends on runtime condition", d.reason.lowering);
        try testing.expectEqual(5, d.location.line);
        try testing.expectEqual(case.column, d.location.column);
        try testing.expectEqual(2, d.notes.len);
        try testing.expectEqualStrings("runtime condition here", d.notes[0].message);
        try testing.expectEqual(5, d.notes[0].location.line);
        try testing.expectEqual(case.note, d.notes[0].location.column);
        try testing.expectEqualStrings("called at comptime here", d.notes[1].message);
    }
    const store = rejected[0].body;
    // The same source is legal at runtime, and at comptime until the arm runs.
    try checkSource(&s, head ++ store ++ tail ++ " run(2); }", "answer", 17);
    try checkSource(&s, head ++ store ++ tail ++ " comptime run(1); }", "answer", 7);
    try checkSource(&s, head ++
        \\const v = read(n) catch |err| switch (err) { error.Bad => arm: {
        \\    var x: u32 = 3;
        \\    if (n == 7) sum += 9;
        \\    x += n;
        \\    break :arm x;
        \\} };
    ++ tail ++ " comptime run(2); }", "answer", 11);
}

test "comptime stores through calls inherit runtime conditions only for outer cells" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const helpers =
        \\fn bump(p: *comptime_int) void { if (p.* == 2) p.* += 3; }
        \\fn relay(p: *comptime_int) void { bump(p); }
        \\export fn answer() u8 { return run(true); }
        \\fn run(flag: bool) u8 {
        \\
    ;
    try testing.expectError(error.ComptimeStore, s.begin(helpers ++
        \\    comptime var n = 2;
        \\    if (flag) { comptime relay(&n); }
        \\    return n;
        \\}
    , "answer"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("store to comptime variable depends on runtime condition", d.reason.lowering);
    try testing.expectEqual(1, d.location.line);
    try testing.expectEqual(3, d.notes.len);
    try testing.expectEqual(6, d.notes[0].location.line);
    try testing.expectEqual(2, d.notes[1].location.line);
    try testing.expectEqual(6, d.notes[2].location.line);
    for (d.notes[1..]) |note| try testing.expectEqualStrings("called at comptime here", note.message);
    try testing.expectError(error.ComptimeStore, s.begin(helpers ++
        \\    comptime var n = 2;
        \\    while (true) { comptime bump(&n); break; }
        \\    return if (flag) n else 0;
        \\}
    , "answer"));
    try testing.expectEqualStrings("non-inline loop here", s.diagnostic.?.notes[0].message);
    try checkSource(&s, helpers ++
        \\    comptime var n = 1;
        \\    if (flag) { comptime bump(&n); }
        \\    return n;
        \\}
    , "answer", 1);
    try checkSource(&s, helpers ++
        \\    if (flag) {
        \\        comptime var n = 2;
        \\        comptime relay(&n);
        \\        return n;
        \\    }
        \\    return 0;
        \\}
    , "answer", 5);
}

test "while restarts a string for and carries its writes across local exits" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn score(rows: u8, stop: u8) u16 {
        \\    var i: u8 = 0;
        \\    var n: u16 = 5;
        \\    var bonus: u16 = 0;
        \\    while (i < rows) : (i += 1) {
        \\        for ("abdc") |c| {
        \\            if (c == stop) break;
        \\            if (c == 'b') continue;
        \\            n += c + i;
        \\        }
        \\        if (i == 1) continue;
        \\        if (i == 3) break;
        \\        for ("") |c| bonus += c + 1;
        \\        bonus += 7;
        \\    }
        \\    return n + bonus;
        \\}
        \\export fn main() u16 { return score(5, 99); }
    , "main");
    var frames: [2]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try prepareGraph(&s, "score", &mem);
    for (0..6) |rows| for ("abcd!") |stop| {
        const prefix = "abdc"[0 .. std.mem.findScalar(u8, "abdc", stop) orelse 4];
        var expected: usize = 5;
        for (0..@min(rows, 4)) |row| {
            for (prefix) |c| if (c != 'b') {
                expected += c + row;
            };
            if (row == 0 or row == 2) expected += 7;
        }
        try testing.expectEqual(expected, try graph.execute(&.{ rows, stop }, &frames, &scratch, .{ .blocks = 256 }, &mem));
    };
}

test "a while break inside for resets the local but carries the total" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try s.begin(
        \\export fn digits(x: usize, rows: usize) usize {
        \\    var n: usize = 0;
        \\    for (0..rows) |_| {
        \\        var v = x;
        \\        while (true) {
        \\            n += 1;
        \\            v /= 10;
        \\            if (v == 0) break;
        \\        }
        \\    }
        \\    return n;
        \\}
        \\export fn answer() usize { return digits(100, 2); }
    , "answer");
    const replay = try s.state.building.units.get("digits").?.state.ready.prepareReplay();
    var scratch: [64]u64 = undefined;
    for ([_]usize{ 0, 9, 10, 99, 100, std.math.maxInt(usize) }) |x| {
        var buf: [20]u8 = undefined;
        const decimal = try std.mem.print(&buf, "{d}", .{x});
        for (0..4) |rows| {
            try testing.expectEqual(rows * decimal.len, try replay.execute(&.{ x, rows }, &.{}, &scratch, 256));
        }
    }
}

test "nested while carries inner writes through outer steps and keeps exits local" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn score(rows: u8, cols: u8) u16 {
        \\    var i: u8 = 0;
        \\    var j: u8 = 0;
        \\    var total: u16 = 0;
        \\    var hits: u16 = 0;
        \\    while (i < rows) : (i += 1) {
        \\        j = 0;
        \\        total += 1;
        \\        while (j < cols) : (j += 1) {
        \\            hits += 1;
        \\            if (j == 1) continue;
        \\            total += i + j;
        \\            if (j == 3) break;
        \\            total += 7;
        \\        }
        \\        if (i == 1) continue;
        \\        total += j;
        \\        if (i == 3) break;
        \\    }
        \\    return total + 11 * hits + i;
        \\}
        \\export fn answer() u8 { return @intCast(score(5, 5) - 100); }
    , "answer");
    const replay = try s.state.building.units.get("score").?.state.ready.prepareReplay();
    var scratch: [96]u64 = undefined;
    // Count visited cells separately from completed steps. Column one
    // contributes only a hit; column three contributes no trailing seven.
    for (0..6) |rows| for (0..6) |cols| {
        const height: usize = @min(rows, 4);
        const width: usize = @min(cols, 4);
        var expected: usize = height * (1 + 11 * width) + @min(rows, 3);
        for (0..height) |row| {
            if (width >= 1) expected += row + 7;
            if (width >= 3) expected += row + 9;
            if (width == 4) expected += row + 3;
            if (row != 1) expected += @min(cols, 3);
        }
        errdefer print("rows={d} cols={d}\n", .{ rows, cols });
        try testing.expectEqual(expected, try replay.execute(&.{ rows, cols }, &.{}, &scratch, 256));
    };
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 186 });
}

test "inner terminal transfers can supply the outer loop's only update" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\export fn answer() u8 {
        \\    var i: u8 = 0;
        \\    while (i < 4) {
        \\        while (i < 4) : (i += 100) { i += 1; break; }
        \\    }
        \\    while (i < 42) {
        \\        while (i < 42) : (i += 1) { continue; }
        \\    }
        \\    return i;
        \\}
    , "answer");
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
    const local = try s.compile(
        \\export fn answer() u8 {
        \\    var i: u8 = 0;
        \\    while (i < 4) : (i += 1) {
        \\        inner: while (i < 3) { i += 1; break :inner; }
        \\    }
        \\    return i;
        \\}
    , "answer");
    defer gpa.free(local);
    if (native) try execute(local, .{ .exited = 4 });
    try testing.expectError(error.UnsupportedBody, s.compile(
        \\export fn answer() u8 {
        \\    var i: u8 = 0;
        \\    while (i < 4) : (while (i < 4) { i += 1; }) {
        \\        i += 1;
        \\    }
        \\    return i;
        \\}
    , "answer"));
}

test "exhaustive loop branches return or continue without reaching the tail" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn compare(xs: []const u8, ys: []const u8, calls: *u8) u8 {
        \\    for (xs, 0..) |x, i| {
        \\        calls.* += 1;
        \\        if (i >= ys.len) {
        \\            return 3;
        \\        } else if (x == ys[i]) {
        \\            continue;
        \\        } else if (x < ys[i]) {
        \\            return 5;
        \\        } else {
        \\            return 7;
        \\        }
        \\        return 99;
        \\    }
        \\    return 11;
        \\}
        \\export fn start() u8 {
        \\    var calls: u8 = 0;
        \\    if (compare("", "x", &calls) != 11 or compare("ab", "ab", &calls) != 11) return 1;
        \\    if (compare("abc", "a", &calls) != 3 or compare("abc", "abd", &calls) != 5) return 2;
        \\    if (compare("ab", "aa", &calls) != 7) return 3;
        \\    return calls;
        \\}
    , "start", 9);
}

test "named continue in a conditional carries writes through the loop step" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn run(stop: u8) u8 {
        \\    var i: u8 = 0;
        \\    var n: u8 = 0;
        \\    retry: while (i < 4) : (i += 1) {
        \\        if (i < stop) {
        \\            n += 3;
        \\            continue :retry;
        \\        }
        \\        n += 1;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return run(2) * 10 + run(0); }
    , "start", 84);
}

test "while steps run in order on fallthrough and continue but not break" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn score(n: u8) u8 {
        \\    var i: u8 = 0;
        \\    var sum: u8 = 0;
        \\    while (i < n) : ({
        \\        i += 1;
        \\        sum += i;
        \\    }) {
        \\        if (i == 1) continue;
        \\        if (i == 3) break;
        \\        sum += 10;
        \\    }
        \\    return sum + i;
        \\}
        \\export fn answer() u8 { return score(4); }
    , "answer");
    const replay = try s.state.building.units.get("score").?.state.ready.prepareReplay();
    var scratch: [64]u64 = undefined;
    for ([_]u64{ 0, 12, 15, 29, 29 }, 0..) |expected, n| {
        try testing.expectEqual(expected, try replay.execute(&.{n}, &.{}, &scratch, 64));
    }
}

test "while step calls run on continue and fallthrough but not break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\const Cursor = struct {
        \\    i: u8,
        \\    fn advance(self: *Cursor) void { self.i += 1; }
        \\};
        \\fn run(limit: u8) u8 {
        \\    var c = Cursor{ .i = 0 };
        \\    var n: u8 = 0;
        \\    while (c.i < limit) : (c.advance()) {
        \\        n += 1;
        \\        if (n == 2) continue;
        \\        if (n == 4) break;
        \\    }
        \\    return c.i * 10 + n;
        \\}
        \\export fn start() u8 {
        \\    if (run(0) != 0 or run(2) != 22) return 1;
        \\    return run(7);
        \\}
    , "start", 34);
}

test "while control transfers the current locals and runs only the selected calls" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn check(i: u8) u8 { return i; }
        \\fn step(i: u8, sum: u16) u8 { if (sum == 0) unreachable; return i + 1; }
        \\export fn score(n: u8) u16 {
        \\    var i: u8 = 0;
        \\    var sum: u16 = 2;
        \\    while (check(i) < n) : (i = step(i, sum)) {
        \\        sum += 1;
        \\        if (i == 1) continue;
        \\        sum += 3;
        \\        if (i == 3) { break; }
        \\        sum += 7;
        \\    }
        \\    return sum + i;
        \\}
        \\export fn answer() u8 {
        \\    var i: u8 = 0;
        \\    while (i < 4) : (i += 1) { i += 1; continue; }
        \\    while (i < 42) : (i += 100) { i += 1; break; }
        \\    return @intCast(score(0) + score(2) + score(3) + score(255) + i);
        \\}
    , "answer");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    var checked = false;
    while (try s.next(worker.allocator())) |job| {
        if (std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "score")) {
            var scratch: [64]u64 = undefined;
            const calls = [_]ir.Call{
                .{ .arguments = &.{0}, .result = 0 },
                .{ .arguments = &.{ 0, 13 }, .result = 1 },
                .{ .arguments = &.{1}, .result = 1 },
                .{ .arguments = &.{ 1, 14 }, .result = 2 },
                .{ .arguments = &.{2}, .result = 2 },
                .{ .arguments = &.{ 2, 25 }, .result = 3 },
                .{ .arguments = &.{3}, .result = 3 },
            };
            for ([_]usize{ 0, 1, 2, 3, 4, 255 }) |n| {
                // At most three completed steps. The fourth body adds four
                // before breaking, with neither a step nor another check.
                const steps: usize = @min(n, 3);
                const sum = 2 + 11 * steps - 10 * @as(usize, @intFromBool(n >= 2)) + 4 * @as(usize, @intFromBool(n > 3));
                try testing.expectEqual(sum + steps, try job.input.execute(&.{n}, calls[0 .. 2 * steps + 1], &scratch, 64));
            }
            checked = true;
        }
        try testing.expect(try s.accept(try job.run()));
    }
    try testing.expect(checked);
    const image = try s.finish();
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 83 });
    const local = try s.compile("export fn answer() u8 { var n: u8 = 0; outer: while (n < 42) { n += 1; break :outer; } return n; }", "answer");
    defer gpa.free(local);
    if (native) try execute(local, .{ .exited = 1 });
}

test "boolean locals cannot implicitly convert to or from integers" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.UnsupportedExpression, s.compile("export fn answer() u8 { const b = 1 < 2; return b; }", "answer"));
    try testing.expectError(error.UnsupportedCondition, s.compile("export fn answer() u8 { const n: u8 = 1; return if (n) 2 else 3; }", "answer"));
}

test "short-circuit conditions call the right operand only on its live path" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn check(x: u8) u8 { return 100 / x; }
        \\export fn pick(x: u8) u8 {
        \\    const small: bool = x == 0 or (x < 100 and check(x) > 2);
        \\    const alias = small;
        \\    if (!small) return 7;
        \\    return if (alias) 2 else 1;
        \\}
        \\export fn answer() u8 { return pick(0); }
    , "answer");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    var scratch: [32]u64 = undefined;
    for (0..256) |i| {
        const x: u32 = @intCast(i);
        const calls: []const ir.Call = switch (x) {
            1...99 => &.{.{ .arguments = &.{x}, .result = 100 / x }},
            else => &.{},
        };
        const expected: u32 = if (x <= 33) 2 else 7;
        try testing.expectEqual(expected, try job.input.execute(&.{x}, calls, &scratch, 16));
    }
}

test "a repeat rechecks the entire short-circuit guard" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn check(x: u8) u8 { return 100 / x; }
        \\export fn reduce(x: u8) u8 {
        \\    var i = x;
        \\    while (i != 0 and (i > 20 or check(i) > 6)) i -= 1;
        \\    return i;
        \\}
        \\export fn answer() u8 { return reduce(25); }
    , "answer");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    var scratch: [32]u64 = undefined;
    try testing.expectEqual(0, try job.input.execute(&.{0}, &.{}, &scratch, 16));
    try testing.expectEqual(0, try job.input.execute(&.{2}, &.{
        .{ .arguments = &.{2}, .result = 50 },
        .{ .arguments = &.{1}, .result = 100 },
    }, &scratch, 32));
    try testing.expectEqual(20, try job.input.execute(&.{25}, &.{.{ .arguments = &.{20}, .result = 5 }}, &scratch, 64));
}

test "a loop guard returns the updated local before the continue expression" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn step(x: u8) u8 { return x + 1; }
        \\export fn find(n: u8) u16 {
        \\    var sum: u16 = 0;
        \\    var i: u8 = 0;
        \\    while (i < n) : (i = step(i)) {
        \\        sum += i;
        \\        if (i == 3) return sum + 10;
        \\    }
        \\    return sum;
        \\}
        \\export fn answer() u8 { return @intCast(find(10)); }
    , "answer");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    const calls = [_]ir.Call{
        .{ .arguments = &.{0}, .result = 1 },
        .{ .arguments = &.{1}, .result = 2 },
        .{ .arguments = &.{2}, .result = 3 },
    };
    var scratch: [16]u64 = undefined;
    for ([_]u32{ 0, 1, 2, 3, 4, 255 }, [_]u32{ 0, 0, 1, 3, 16, 16 }) |limit, expected| {
        try testing.expectEqual(expected, try job.input.execute(&.{limit}, calls[0..@min(limit, 3)], &scratch, 16));
    }
}

test "loop header carries exactly the distinct entry variables written anywhere in the body or step" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    // Each initial value is a bit identifying the variable on the entry edge.
    const fragments = [_]struct { []const u8, u8 }{
        .{ "a += 1; a += 2;", 1 },
        .{ "if (i == 9) { { b += 1; } }", 2 },
        .{ "if (i == 10) { c += 1; } else { a += 1; }", 5 },
        .{ "while (i == 11) { b += 1; break; }", 2 },
        .{ "if (i == 8) { b += 1; } else if (i == 9) { c += 1; }", 6 },
        .{ "for (0..2) |_| { c += 1; }", 4 },
        .{ "if (i != 0) { switch (i) { 8 => { a += 1; }, 9, 10 => { b += 1; }, else => { c += 1; } } }", 7 },
    };
    for (fragments) |left| for (fragments) |right| {
        var arena = std.heap.ArenaAllocator.init(heap.allocator());
        defer arena.deinit();
        const source = try arena.allocator().printSentinel(
            \\export fn start() u8 {{
            \\    var i: u8 = 8; var a: u8 = 1; var b: u8 = 2; var c: u8 = 4;
            \\    while (i < 12) : (i += 1) {{
            \\        var local: u8 = 16; local += 1;
            \\        {s} {s}
            \\    }}
            \\    a += 1; b += 1; c += 1;
            \\    return a + b + c;
            \\}}
        , .{ left[0], right[0] }, 0);
        errdefer print("{s}\n", .{source});
        var s = Session.init(arena.allocator());
        defer s.deinit();
        try s.begin(source, "start");
        const f = (try s.next(arena.allocator())).?.input;
        const edge = f.blocks[0].exit.enter;
        var actual: u64 = 0;
        for (f.arguments[edge.start..][0..edge.len]) |ref| actual |= f.values[ref].kind.constant;
        const expected = left[1] | right[1] | 8;
        try testing.expectEqual(expected, actual);
        try testing.expectEqual(@popCount(expected), edge.len);
    };
}

test "guarded inline returns share a forward join with live assignments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]usize{ 17, 18 }) |n| {
        var buf: [2048]u8 = undefined;
        var w = Io.Writer.fixed(&buf);
        try w.writeAll("inline fn run(flag: bool, bad: bool) u8 {");
        for (0..n) |i| try w.print("var x{d}: u8 = 0;", .{i});
        try w.writeAll("if (flag) { if (bad) return 13;");
        for (0..n) |i| try w.print("x{d} = {d};", .{ i, i + 2 });
        try w.writeAll("} else { if (bad) return 17;");
        for (0..n) |i| try w.print("x{d} = 1;", .{i});
        try w.writeAll("} return 0");
        for (0..n) |i| try w.print(" + x{d}", .{i});
        try w.writeAll(
            \\; }
            \\fn check(a: bool, b: bool) u8 { return run(a, b); }
            \\export fn start() u8 {
            \\    if (check(true, true) != 13 or check(false, true) != 17) return 1;
            \\    if (check(false, false) != 17) return 2;
            \\    return check(true, false);
            \\}
        );
        try w.writeByte(0);
        const source = buf[0 .. w.end - 1 :0];
        if (n == 18) {
            try testing.expectError(error.UnsupportedBody, s.begin(source, "start"));
        } else try checkSource(&s, source, "start", 170);
    }
}

test "loop header carries a full transfer with duplicates but rejects one more distinct write" {
    for ([_]usize{ ir.max_loop_values, ir.max_loop_values + 1 }) |n| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        var buf: [2048]u8 = undefined;
        var w = Io.Writer.fixed(&buf);
        try w.writeAll("export fn start() u8 {");
        for (0..n) |i| try w.print("var x{d}: u8 = 0;", .{i});
        try w.writeAll("while (x0 < 2) {");
        for (0..n) |i| try w.print("x{d} += 1;", .{i});
        try w.writeAll("x0 += 1; } return x0; }\x00");
        const source = buf[0 .. w.end - 1 :0];
        var s = Session.init(arena.allocator());
        defer s.deinit();
        if (n > ir.max_loop_values) {
            try testing.expectError(error.TooManyLoopValues, s.begin(source, "start"));
        } else {
            try s.begin(source, "start");
            const f = (try s.next(arena.allocator())).?.input;
            try testing.expectEqual(n, f.blocks[0].exit.enter.len);
        }
    }
}

test "loop assignments see earlier writes and transfer the final values together" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn sum(n: u8) u16 {
        \\    var i: u8 = 0;
        \\    var total: u16 = 7;
        \\    total += 3;
        \\    while (i < n) {
        \\        i += 1;
        \\        total += i;
        \\        total += 2;
        \\    }
        \\    total -= 10;
        \\    return total;
        \\}
        \\fn swap(n: u8) u8 {
        \\    var a: u8 = 3;
        \\    var b: u8 = 7;
        \\    var x: u64 = 0x123456781234abcd;
        \\    var y: u64 = 0xfedcba981234abcd;
        \\    var lag: u8 = 0;
        \\    var tail: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < n) : (i += 1) {
        \\        const old = a;
        \\        a = b;
        \\        b = old;
        \\        const wide = x;
        \\        x = y;
        \\        y = wide;
        \\        tail = lag;
        \\        lag = old;
        \\    }
        \\    if (x != (if (a == 3) @as(u64, 0x123456781234abcd) else 0xfedcba981234abcd)) return 0;
        \\    if (y != (if (b == 3) @as(u64, 0x123456781234abcd) else 0xfedcba981234abcd)) return 0;
        \\    if (lag != b) return 0;
        \\    if (tail != a) return 0;
        \\    return a * 2 + b;
        \\}
        \\export fn answer() u8 {
        \\    var n: u16 = 0;
        \\    while (n != 256) : (n += 1) {
        \\        if (sum(@intCast(n)) != n * (n + 1) / 2 + 2 * n) return 1;
        \\    }
        \\    return @intCast(sum(3) + swap(2) + swap(3));
        \\}
    , "answer");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    var scratch: [32]u64 = undefined;
    // As for down, run the quadratic sweep once, natively when possible.
    for (0..256) |n| {
        if (native and n > 3 and n < 254) continue;
        const expected = n * (n + 1) / 2 + 2 * n;
        try testing.expectEqual(expected, try job.input.execute(&.{@intCast(n)}, &.{}, &scratch, 514));
    }
    try testing.expect(try s.accept(try job.run()));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
}

test "loop backedges keep the old call destination alive across nested joins" {
    if (!native) return error.SkipZigTest;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\extern fn step(x: u32) u32;
        \\export fn trace(limit: u32, split: u32) u32 {
        \\    var a: u32 = 3;
        \\    var b: u32 = 7;
        \\    var lag: u32 = 11;
        \\    var i: u32 = 0;
        \\    while (i < limit) : (i += 1) {
        \\        const x = if (i < split) (if (i == 0) lag else a) else b;
        \\        b = lag;
        \\        lag = a;
        \\        a = step(x);
        \\    }
        \\    return a * 65536 + b * 256 + lag;
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const replay = try job.input.prepareReplay();
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    const code = (try job.run()).code;
    try testing.expectEqual(1, code.rel32.len);
    // Return x + 1 and clobber both incoming bounds before the next guard.
    const step = "\x8d\x47\x01\x31\xff\x31\xf6\xc3";
    const page = try std.posix.mmap(null, code.bytes.len + step.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(page);
    @memcpy(page[0..code.bytes.len], code.bytes);
    @memcpy(page[code.bytes.len..], step);
    const at = code.rel32[0];
    std.mem.writeInt(i32, page[at..][0..4], @intCast(code.bytes.len - at - 4), .little);
    try std.process.protectMemory(page, .{ .read = true, .execute = true });
    const run: *const fn (u32, u32) callconv(.c) u32 = @ptrCast(page.ptr);

    // Check every prefix, packing the three bytes so no stale field can hide.
    for (0..9) |split| {
        var state = [3]u32{ 3, 7, 11 };
        var args: [8][1]u64 = undefined;
        var calls: [8]ir.Call = undefined;
        for (0..9) |n| {
            errdefer print("split={d}, limit={d}\n", .{ split, n });
            const expected = state[0] << 16 | state[1] << 8 | state[2];
            try testing.expectEqual(expected, try replay.execute(&.{ n, split }, calls[0..n], scratch, 64));
            try testing.expectEqual(expected, run(@intCast(n), @intCast(split)));
            if (n == calls.len) break;
            const old = state;
            const x = if (n >= split) old[1] else if (n == 0) old[2] else old[0];
            args[n] = .{x};
            calls[n] = .{ .arguments = &args[n], .result = x + 1 };
            state = .{ x + 1, old[2], old[0] };
        }
    }
}

test "joined locals keep the selected value across calls and skip untaken traps" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn inc(x: u8) u8 { return x + 1; }
        \\export fn choose(x: u8) u8 {
        \\    const a: u8 = if (x == 0) 7 else if (x < 10) 100 / x else x - 10;
        \\    const b = inc(if (x < 10) 2 else 4);
        \\    return a +% b;
        \\}
        \\export fn answer() u8 { return choose(0) + choose(5) + choose(14); }
    , "answer");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    var scratch: [32]u64 = undefined;
    for (0..256) |i| {
        const x: u8 = @intCast(i);
        const expected: u8 = switch (x) {
            0 => 10,
            1...9 => 100 / x + 3,
            else => x - 5,
        };
        const arg: u32 = if (x < 10) 2 else 4;
        try testing.expectEqual(expected, try job.input.execute(&.{x}, &.{.{ .arguments = &.{arg}, .result = arg + 1 }}, &scratch, 16));
    }
    try testing.expect(try s.accept(try job.run()));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
}

test "early returns and nested arms preserve shared values across the full byte range" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn classify(x: u8) u8 {
        \\    if (x == 0) return 42;
        \\    const y = x - 1;
        \\    if (y == 0) return 17;
        \\    return if (x < 10) (if (y == 1) 5 else 6) else if (x == 10) 88 else 99;
        \\}
        \\export fn answer() u8 { return classify(0) + classify(2) + classify(10) + classify(255); }
    , "answer");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    var scratch: [32]u64 = undefined;
    for (0..256) |x| {
        const expected: u32 = switch (x) {
            0 => 42,
            1 => 17,
            2 => 5,
            3...9 => 6,
            10 => 88,
            else => 99,
        };
        try testing.expectEqual(expected, try job.input.execute(&.{@intCast(x)}, &.{}, &scratch, 16));
    }
    try testing.expect(try s.accept(try job.run()));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 234 });
}

test "runtime branches demand both arms but skip untaken traps and recursive calls" {
    const source =
        \\fn count(x: u8) u8 { return if (x == 0) 0 else count(x - 1) + 1; }
        \\fn low(x: u8) u8 { return x + 1; }
        \\fn high(x: u8) u8 { return x - 128; }
        \\fn pick(x: u8) u8 { return if (x < 128) low(x) else high(x); }
        \\export fn answer() u8 { return count(pick(0) + pick(169)); }
    ;
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(source, "answer");
    defer gpa.free(image);
    try testing.expectEqual(5, s.committed.?.units.count());
    if (native) try execute(image, .{ .exited = 42 });
    const edited = try s.compile(source ++
        \\test { @compileError("test only"); }
        \\test "named" { @compileError("test only"); }
        \\test answer {}
    , "answer");
    defer gpa.free(edited);
    try testing.expectEqual(5, s.committed.?.reused);
    try testing.expectEqualSlices(u8, image, edited);
}

test "a field width edit changes the operand type without changing its value" {
    const body = " = 10; }; export fn add(x: u8) u16 { return x + C.n; } export fn answer() u16 { return add(250); }";
    const prefix = "const C = struct { pub const n: ";
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ u8, u16 }) |T| {
        try checkSource(&s, prefix ++ @typeName(T) ++ body, "answer", if (250 + 10 > std.math.maxInt(T)) error.Overflow else 260);
    }
    try testing.expectEqual(1, s.committed.?.reused);
}

test "nested arguments and repeated local uses evaluate each initializer once" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn inc(x: u8) u8 { return x + 1; }
        \\export fn pick(x: u8) u16 {
        \\    const a = inc(x);
        \\    const b = inc(a);
        \\    return inc(b) + inc(x) + a - b;
        \\}
        \\export fn answer() u16 { return pick(inc(inc(17))) + 1; }
    , "answer");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    var checked: usize = 0;
    while (try s.next(worker.allocator())) |job| {
        const name = s.state.building.units.keys()[job.ticket.index];
        var scratch: [16]u64 = undefined;
        if (std.mem.eql(u8, name, "pick")) {
            try testing.expectEqual(41, try job.input.execute(&.{19}, &.{
                .{ .arguments = &.{19}, .result = 20 },
                .{ .arguments = &.{20}, .result = 21 },
                .{ .arguments = &.{21}, .result = 22 },
                .{ .arguments = &.{19}, .result = 20 },
            }, &scratch, 1));
            checked += 1;
        } else if (std.mem.eql(u8, name, "answer")) {
            try testing.expectEqual(42, try job.input.execute(&.{}, &.{
                .{ .arguments = &.{17}, .result = 18 },
                .{ .arguments = &.{18}, .result = 19 },
                .{ .arguments = &.{19}, .result = 41 },
            }, &scratch, 1));
            checked += 1;
        }
        try testing.expect(try s.accept(try job.run()));
    }
    try testing.expectEqual(2, checked);
    const image = try s.finish();
    defer gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
}

test "ordered calls preserve locals and check both signatures across edits" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn left(x: u16) u16 { return x; }
        \\export fn answer() u32 {
        \\    const a = left(270);
        \\    const b = lib.right(228);
        \\    return a - b;
        \\}
    };
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const cases = [_]struct { [:0]const u8, usize, u32 }{
        .{ "pub fn right(x: u8) u8 { return x; }", 0, 228 },
        .{ "pub fn right(x: u8) u8 { return x - 3; }", 2, 228 - 3 },
        .{ "pub fn right(x: u32) u32 { return x + 43; }", 1, 228 + 43 },
    };
    for (cases) |case| {
        const body, const hits, const right = case;
        try checkFiles(&s, &.{ root, library(body) }, "answer", if (right > 270) error.Overflow else 270 - right);
        try testing.expectEqual(hits, s.committed.?.reused);
    }
    try checkSource(&s, "fn f(x: u8) u8 { return x; } export fn answer() u16 { return f(201) + f(55); }", "answer", error.Overflow);
}

test "two exports, shared callees and cycles under reordered completions" {
    const seed = 0xb52;
    var rng: std.Random.DefaultPrng = .init(seed);
    const random = rng.random();
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    // Never execute a generated cycle. Both roots initially reach f2.
    const Body = struct { first: u4, second: ?u3 = null };
    var bodies = [_]Body{
        .{ .first = 2, .second = 4 }, .{ .first = 2, .second = 2 }, .{ .first = 3 },  .{ .first = 2 },
        .{ .first = 9 },              .{ .first = 10 },             .{ .first = 11 }, .{ .first = 12 },
    };
    var previous: u8 = 0;
    for (0..128) |step| {
        const old = bodies;
        if (step != 0) {
            const first = random.int(u4);
            bodies[random.int(u3)] = .{ .first = first, .second = if (first < 8 and random.boolean()) random.int(u3) else null };
        }
        errdefer print("seed {x}, step {d}, bodies {any}\n", .{ seed, step, bodies });
        var live: u8 = 3;
        while (true) {
            const before = live;
            for (bodies, 0..) |body, i| {
                if (live & (@as(u8, 1) << @intCast(i)) == 0 or body.first >= 8) continue;
                live |= @as(u8, 1) << @intCast(body.first);
                if (body.second) |second| live |= @as(u8, 1) << second;
            }
            if (live == before) break;
        }
        var buf: [512]u8 = undefined;
        var w = Io.Writer.fixed(&buf);
        var expected: u8 = live & ~previous;
        for (bodies, 0..) |body, i| {
            if (!std.meta.eql(body, old[i])) expected |= live & (@as(u8, 1) << @intCast(i));
            if (i < 2) try w.writeAll("export ");
            try w.print("fn f{d}() u8 {{ return ", .{i});
            if (body.first < 8) {
                try w.print("f{d}()", .{body.first});
                if (body.second) |second| try w.print(" + f{d}()", .{second});
            } else try w.print("{d}", .{body.first});
            try w.writeAll("; }\n");
        }
        buf[w.end] = 0;
        const source = buf[0..w.end :0];
        try s.begin(source, "f0");
        var jobs: [8]Session.Job = undefined;
        var count: usize = 0;
        var issued: u8 = 0;
        var worker = std.heap.ArenaAllocator.init(heap.allocator());
        defer worker.deinit();
        while (try s.next(worker.allocator())) |job| {
            const name = s.state.building.units.keys()[job.ticket.index];
            issued |= @as(u8, 1) << @intCast(name[name.len - 1] - '0');
            jobs[count] = job;
            count += 1;
        }
        try testing.expectEqual(expected, issued);
        try testing.expectEqual(@popCount(expected), count);
        random.shuffle(Session.Job, jobs[0..count]);
        for (jobs[0..count]) |job| try testing.expect(try s.accept(try job.run()));
        _ = worker.reset(.free_all);
        const image = try s.finish();
        defer heap.allocator().free(image);
        var reached: u8 = 0;
        for (s.committed.?.units.keys()) |name| reached |= @as(u8, 1) << @intCast(name[name.len - 1] - '0');
        try testing.expectEqual(live, reached);
        var fresh = Session.init(heap.allocator());
        defer fresh.deinit();
        try beginFresh(&fresh, &s, &.{.{ .path = "root.zig", .bytes = source }}, "f0");
        try fresh.generate();
        const clean = try fresh.finish();
        defer heap.allocator().free(clean);
        try testing.expectEqualSlices(u8, clean, image);
        previous = live;
    }
}
