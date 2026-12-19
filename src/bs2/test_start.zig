//! SysV entry for the static x86_64 Linux test executable.

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const testing = std.testing;
const builtin = @import("builtin");

const Atom = @import("atom").Atom;
const TextReloc = @import("atom").TextReloc;
const elf = @import("elf");
const protocol = @import("test_protocol");
const Test = @import("test_runner").Test;

const startup = @embedFile("test_start.bin");
// These follow .Lexit in test_start.s, then metadata and one jmp per test.
const frames = protocol.exit ++ protocol.query_test_metadata ++ protocol.run_test ++
    protocol.greeting ++ protocol.started ++ protocol.result;

/// The arena owns the code and relocations. File and symbol names are borrowed.
pub fn make(arena: Allocator, file: []const u8, tests: []const Test, symbols: []const []const u8) !Atom {
    assert(tests.len == symbols.len);
    const metadata = try protocol.metadata(arena, tests);
    const table = startup.len + frames.len + metadata.len;
    if (table + symbols.len * 5 > std.math.maxInt(i32)) return error.ImageTooLarge;
    const code = try arena.alloc(u8, table + symbols.len * 5);
    const calls = try arena.alloc(TextReloc, symbols.len);
    @memcpy(code[0..startup.len], startup);
    @memcpy(code[startup.len..][0..frames.len], &frames);
    @memcpy(code[startup.len + frames.len .. table], metadata);
    for (symbols, calls, 0..) |symbol, *call, i| {
        const at = table + 5 * i;
        @memcpy(code[at..][0..5], "\xe9\x00\x00\x00\x00"); // jmp rel32
        call.* = .call(symbol, at + 1);
    }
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
            try make(a, "t.zig", tests, case[0]),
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
    };
    const image = try elf.linkExecutable(a, &.{
        try make(a, "t.zig", &tests, &.{ "a", "b" }),
        .{ .name = "a", .code = probe_trace, .calls = &.{}, .file = "t.zig", .line = 1 },
        .{ .name = "b", .code = "\xb0\x01\xc3", .calls = &.{}, .file = "t.zig", .line = 2 },
    }, &.{}, ":tests", .with_args);
    try tmp.dir.writeFile(io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
    const run = protocol.run_test;
    const one = "\x01\x00\x00\x00".*;
    const zero = "\x00\x00\x00\x00".*;
    const reply = protocol.started ++ protocol.result[0..8].*;
    const pass = reply ++ zero ++ zero ++ zero;
    for ([_]struct { []const u8, []const u8, u8 }{
        .{ &(run ++ one ++ run ++ zero ++ protocol.exit), &(reply ++ one ++ one ++ zero ++ pass), 0 },
        .{ &(run ++ zero ++ run ++ zero ++ protocol.exit), &(pass ++ pass), 0 },
        .{ run[0..7], "", 2 },
        .{ run ++ "\x01\x00\x00", "", 2 },
        .{ run ++ "\x02\x00\x00\x00", "", 1 },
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
