//! SysV entry for the static x86_64 Linux test executable.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const Atom = @import("atom").Atom;
const Rel32 = @import("atom").Rel32;
const elf = @import("elf");

// Only failure (1) sets bit zero. OR the statuses across calls and mask
// off the skip bit (2) once, after reporting every byte unchanged.
const init = "\x6a\x00"; // push $0: accumulator and SysV call alignment
const run = "\xe8\x00\x00\x00\x00" ++ // call test
    "\x50" ++ // push %rax
    "\x48\x89\xe6" ++ // mov %rsp, %rsi
    "\x6a\x01\x58" ++ // push $1; pop %rax
    "\x89\xc7\x89\xc2" ++ // mov %eax, %edi; mov %eax, %edx
    "\x0f\x05" ++ // write(1, rsp, 1)
    "\x59" ++ // pop %rcx
    "\xff\xc8\x74\x04" ++ // dec %eax; je accumulate
    "\x58\xb0\x02\xc3" ++ // pop %rax; return 2 on write error
    "\x08\x0c\x24"; // or %cl, (%rsp)
const done = "\x58\x24\x01\xc3"; // pop %rax; and $1, %al; ret

/// The arena owns the code and relocations. File and symbol names are borrowed.
pub fn make(arena: Allocator, file: []const u8, symbols: []const []const u8) !Atom {
    if (symbols.len > (std.math.maxInt(i32) - init.len - done.len) / run.len) return error.ImageTooLarge;
    const code = try arena.alloc(u8, init.len + symbols.len * run.len + done.len);
    const calls = try arena.alloc(Rel32, symbols.len);
    @memcpy(code[0..init.len], init);
    for (symbols, calls, 0..) |symbol, *call, i| {
        const at = init.len + i * run.len;
        @memcpy(code[at..][0..run.len], run);
        call.* = .{ .target = symbol, .offset = at + 1, .kind = .call };
    }
    @memcpy(code[code.len - done.len ..], done);
    return .{ .name = ":tests", .file = file, .line = 1, .code = code, .calls = calls };
}

test "ELF runner reports every status in order and distinguishes test and write failures" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]struct { []const []const u8, []const u8, u8 }{
        .{ &.{}, "", 0 },
        .{ &.{ "pass", "skip", "pass" }, "\x00\x02\x00", 0 },
        .{ &.{ "fail", "pass", "skip" }, "\x01\x00\x02", 1 },
        .{ &.{ "pass", "fail", "fail" }, "\x00\x01\x01", 1 },
        .{ &.{ "fail", "high" }, "\x01\xff", 1 },
        .{ &.{ "fail", "close" }, "\x01", 2 },
    }) |case| {
        const image = try elf.link(a, &.{
            try make(a, "t.zig", case[0]),
            // Return (rsp & 15) ^ 8: zero only on a SysV-aligned call.
            .{ .name = "pass", .code = "\x89\xe0\x24\x0f\x34\x08\xc3", .calls = &.{}, .file = "t.zig", .line = 1 },
            .{ .name = "high", .code = "\xb0\xff\xc3", .calls = &.{}, .file = "t.zig", .line = 2 },
            .{ .name = "fail", .code = "\xb0\x01\xc3", .calls = &.{}, .file = "t.zig", .line = 3 },
            // close(1); ret
            .{ .name = "close", .code = "\x6a\x03\x58\x6a\x01\x5f\x0f\x05\xc3", .calls = &.{}, .file = "t.zig", .line = 4 },
            .{ .name = "skip", .code = "\xb0\x02\xc3", .calls = &.{}, .file = "t.zig", .line = 5 },
        }, ":tests");
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
        const result = try std.process.run(a, testing.io, .{ .argv = &.{"./app"}, .cwd = .{ .dir = tmp.dir } });
        try testing.expectEqualStrings(case[1], result.stdout);
        try testing.expectEqual(std.process.Child.Term{ .exited = case[2] }, result.term);
    }
}
