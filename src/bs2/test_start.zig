//! SysV entry for the static x86_64 Linux test executable.

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const testing = std.testing;
const builtin = @import("builtin");

const Atom = @import("atom").Atom;
const Data = @import("atom").Data;
const TextReloc = @import("atom").TextReloc;
const elf = @import("elf");
const protocol = @import("test_protocol");
const Test = @import("test_runner").Test;

const startup = @embedFile("test_start.bin");
// These follow .Lexit in test_start.s, then metadata and one jmp per test.
const frames = protocol.exit ++ protocol.query_test_metadata ++ protocol.run_test ++
    protocol.greeting ++ protocol.started ++ protocol.result;

pub const Hooks = struct { setup: []const u8, teardown: ?[]const u8 };

fn jump(code: []u8, at: usize, symbol: []const u8) TextReloc {
    @memcpy(code[at..][0..5], "\xe9\x00\x00\x00\x00"); // jmp rel32
    return .call(symbol, at + 1);
}

/// The arena owns the code and relocations. File and symbol names are borrowed.
pub fn make(arena: Allocator, file: []const u8, tests: []const Test, symbols: []const []const u8, hooks: ?Hooks, logs: ?Data) !Atom {
    assert(tests.len == symbols.len);
    const metadata = try protocol.metadata(arena, tests);
    const table = startup.len + frames.len + metadata.len;
    if (table + symbols.len * 5 > std.math.maxInt(i32)) return error.ImageTooLarge;
    const code = try arena.alloc(u8, table + symbols.len * 5);
    const hook_count: usize = if (hooks) |h| (if (h.teardown != null) 2 else 1) else 0;
    const calls = try arena.alloc(TextReloc, symbols.len + hook_count + @intFromBool(logs != null));
    @memcpy(code[0..startup.len], startup);
    @memcpy(code[startup.len..][0..frames.len], &frames);
    @memcpy(code[startup.len + frames.len .. table], metadata);
    const next: usize = @intFromBool(logs != null);
    if (logs) |cell| {
        // Take the standard runner's counter after teardown and leave zero for the next request.
        if (cell.is_tls or cell.kind == .rodata or cell.size() != 8) return error.UnsupportedSignature;
        const at = startup.len - 10 - 1 - 7;
        code[at..][0..3].* = .{ 0x48, 0x87, 0x0d }; // xchg %rcx, disp32(%rip)
        calls[0] = .data(cell.name, at + 3, 0, 0);
    }
    if (hooks) |h| {
        calls[next] = jump(code, startup.len - 10, h.setup);
        if (h.teardown) |symbol| calls[next + 1] = jump(code, startup.len - 5, symbol);
    }
    for (symbols, calls[calls.len - symbols.len ..], 0..) |symbol, *call, i| call.* = jump(code, table + 5 * i, symbol);
    return .{ .name = ":tests", .file = file, .line = 1, .code = code, .calls = calls };
}

// Return nonzero for a stale index or wrong capacity. Write the last address
// and corrupt all three words so the next call needs a fresh header.
const probe_trace = "\x49\x8b\x47\x10\x48\x83\xf0\x20" ++ // mov 16(%r15),%rax; xor $32,%rax
    "\x49\x0b\x07\x0f\x95\xc0" ++ // or (%r15),%rax; setne %al
    "\x49\x8b\x57\x08\x48\x89\x82\xf8\x00\x00\x00" ++ // mov 8(%r15),%rdx; mov %rax,248(%rdx)
    "\x49\xff\x07\x49\x89\x47\x08\x49\x89\x47\x10\xc3"; // incq (%r15); clear slice; ret

test "main inherits an empty writable trace with and without process arguments" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const main: Atom = .{ .name = "main", .code = probe_trace, .calls = &.{}, .file = "t.zig", .line = 1 };
    for ([_]elf.Startup{ .plain, .with_args }) |mode| {
        const image = try elf.linkExecutable(a, &.{main}, &.{}, "main", mode);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
        const result = try std.process.run(a, testing.io, .{ .argv = &.{ "./app", "arg" }, .cwd = .{ .dir = tmp.dir } });
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
    }
}

test "ELF runner reports every status in order and distinguishes test and write failures" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]struct { []const []const u8, []const u8, u8 }{
        .{ &.{}, "", 0 },
        .{ &.{ "trace", "trace" }, "\x00\x00", 0 },
        .{ &.{ "pass", "skip", "pass" }, "\x00\x02\x00", 0 },
        .{ &.{ "fail", "pass", "skip" }, "\x01\x00\x02", 1 },
        .{ &.{ "pass", "fail", "fail" }, "\x00\x01\x01", 1 },
        .{ &.{ "fail", "high" }, "\x01\xff", 1 },
        .{ &.{ "fail", "close" }, "\x01", 2 },
    }) |case| {
        const tests = try a.alloc(Test, case[0].len);
        for (tests, case[0]) |*t, name| t.* = .{ .name = name, .function_start = 0, .decl = .main_struct_inst, .file_index = 0, .container = .main_struct_inst };
        const image = try elf.linkExecutable(a, &.{
            try make(a, "t.zig", tests, case[0], null, null),
            .{ .name = "trace", .code = probe_trace, .calls = &.{}, .file = "t.zig", .line = 6 },
            // Return (rsp & 15) ^ 8: zero only on a SysV-aligned call.
            .{ .name = "pass", .code = "\x89\xe0\x24\x0f\x34\x08\xc3", .calls = &.{}, .file = "t.zig", .line = 1 },
            .{ .name = "high", .code = "\xb0\xff\xc3", .calls = &.{}, .file = "t.zig", .line = 2 },
            .{ .name = "fail", .code = "\xb0\x01\xc3", .calls = &.{}, .file = "t.zig", .line = 3 },
            // close(1); ret
            .{ .name = "close", .code = "\x6a\x03\x58\x6a\x01\x5f\x0f\x05\xc3", .calls = &.{}, .file = "t.zig", .line = 4 },
            .{ .name = "skip", .code = "\xb0\x02\xc3", .calls = &.{}, .file = "t.zig", .line = 5 },
        }, &.{}, ":tests", .with_args);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
        const result = try std.process.run(a, testing.io, .{ .argv = &.{"./app"}, .cwd = .{ .dir = tmp.dir } });
        try testing.expectEqualStrings(case[1], result.stdout);
        try testing.expectEqual(std.process.Child.Term{ .exited = case[2] }, result.term);
    }
}

test "listen accepts run before metadata and after failure, rejects incomplete or invalid runs before starting" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const tests = [_]Test{
        .{ .name = "ok", .function_start = 0, .decl = .main_struct_inst, .file_index = 0, .container = .main_struct_inst },
        .{ .name = "bad", .function_start = 0, .decl = .main_struct_inst, .file_index = 0, .container = .main_struct_inst },
        .{ .name = "skip", .function_start = 0, .decl = .main_struct_inst, .file_index = 0, .container = .main_struct_inst },
    };
    const logs = Data.bss("logs", 8, 8);
    // Use the first trace address as a counter. Setup stores three, each
    // body changes it, teardown returns it and clears it for the next run.
    const image = try elf.linkExecutable(a, &.{
        try make(a, "t.zig", &tests, &.{ "a", "b", "c" }, .{ .setup = "init", .teardown = "deinit" }, logs),
        .{ .name = "init", .code = "\x41\xc6\x47\x18\x03\xc3", .calls = &.{}, .file = "t.zig", .line = 4 },
        .{ .name = "deinit", .code = "\x31\xc0\x41\x86\x47\x18\xc3", .calls = &.{}, .file = "t.zig", .line = 5 },
        .{ .name = "a", .code = "\x41\xc6\x47\x18\x00" ++ probe_trace, .calls = &.{}, .file = "t.zig", .line = 1 },
        // subq $2, logs(%rip) distinguishes saturation from truncation; incq checks reset.
        .{ .name = "b", .code = "\x48\x83\x2d\x00\x00\x00\x00\x02\x41\xfe\x4f\x18\xb0\x01\xc3", .calls = &.{.data("logs", 3, 0, 1)}, .file = "t.zig", .line = 2 },
        .{ .name = "c", .code = "\x48\xff\x05\x00\x00\x00\x00\x41\xfe\x4f\x18\xb0\x02\xc3", .calls = &.{.data("logs", 3, 0, 0)}, .file = "t.zig", .line = 3 },
    }, &.{logs}, ":tests", .with_args);
    try tmp.dir.writeFile(io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
    const standalone = try std.process.run(a, io, .{ .argv = &.{"./app"}, .cwd = .{ .dir = tmp.dir } });
    try testing.expectEqualStrings("\x00\x01\x01", standalone.stdout);
    try testing.expectEqual(std.process.Child.Term{ .exited = 1 }, standalone.term);
    const run = protocol.run_test;
    const two = "\x02\x00\x00\x00".*;
    const leaks = "\x04\x00\x00\x00".*; // two leaks at bit 33
    const one = "\x01\x00\x00\x00".*;
    const zero = "\x00\x00\x00\x00".*;
    const reply = protocol.started ++ protocol.result[0..8].*;
    const pass = reply ++ zero ++ zero ++ zero;
    const skip = reply ++ two ++ "\x0a\x00\x00\x00".* ++ leaks;
    const failed = reply ++ one ++ "\xf9\xff\xff\xff\x05\x00\x00\x00".*; // u30 max, two leaks
    for ([_]struct { []const u8, []const u8, u8 }{
        .{ &(run ++ one ++ run ++ zero ++ protocol.exit), &(failed ++ pass), 0 },
        .{ &(run ++ two ++ run ++ two ++ protocol.exit), &(skip ++ skip), 0 },
        .{ &(run ++ zero ++ run ++ zero ++ protocol.exit), &(pass ++ pass), 0 },
        .{ run[0..7], "", 2 },
        .{ run ++ "\x01\x00\x00", "", 2 },
        .{ run ++ "\x03\x00\x00\x00", "", 1 },
        .{ &protocol.started, "", 1 }, // run tag with zero body length
    }) |case| {
        try tmp.dir.writeFile(io, .{ .sub_path = "in", .data = case[0] });
        const in = try tmp.dir.openFile(io, "in", .{});
        defer in.close(io);
        const out = try tmp.dir.createFile(io, "out", .{});
        defer out.close(io);
        var child = try std.process.spawn(io, .{
            .argv = &.{ "./app", "", "--listen=-x", "--listen=-" },
            .cwd = .{ .dir = tmp.dir },
            .stdin = .{ .file = in },
            .stdout = .{ .file = out },
        });
        defer child.kill(io);
        try testing.expectEqual(std.process.Child.Term{ .exited = case[2] }, try child.wait(io));
        const bytes = try tmp.dir.readFileAlloc(io, "out", a, .limited(128));
        try testing.expectEqualSlices(u8, &protocol.greeting, bytes[0..protocol.greeting.len]);
        try testing.expectEqualSlices(u8, case[1], bytes[protocol.greeting.len..]);
    }
}
