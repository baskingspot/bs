//! SysV entry for the static x86_64 Linux test executable.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const Atom = @import("atom").Atom;
const Rel32 = @import("atom").Rel32;
const elf = @import("elf");

const run = "\x50" ++ // push %rax: align the call and reserve the status slot
    "\xe8\x00\x00\x00\x00" ++ // call test
    "\x88\x04\x24" ++ // mov %al, (%rsp)
    "\x48\x89\xe6" ++ // mov %rsp, %rsi
    "\x6a\x01\x58" ++ // push $1; pop %rax
    "\x89\xc7\x89\xc2" ++ // mov %eax, %edi; mov %eax, %edx
    "\x0f\x05" ++ // write(1, rsp, 1)
    "\x59" ++ // pop %rcx
    "\x48\x83\xf8\x01\x74\x04" ++ // cmp $1, %rax; je next
    "\x6a\x01\x58\xc3"; // return 1
const done = "\x31\xc0\xc3"; // return 0

/// The arena owns the code and relocations. File and symbol names are borrowed.
pub fn make(arena: Allocator, file: []const u8, symbols: []const []const u8) !Atom {
    if (symbols.len > (std.math.maxInt(i32) - done.len) / run.len) return error.ImageTooLarge;
    const code = try arena.alloc(u8, symbols.len * run.len + done.len);
    const calls = try arena.alloc(Rel32, symbols.len);
    for (symbols, calls, 0..) |symbol, *call, i| {
        const at = i * run.len;
        @memcpy(code[at..][0..run.len], run);
        call.* = .{ .target = symbol, .offset = at + 2 };
    }
    @memcpy(code[code.len - done.len ..], done);
    return .{ .name = ":tests", .file = file, .line = 1, .code = code, .calls = calls };
}

test "ELF runner reports every status in order and fails only on write errors" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]struct { []const []const u8, []const u8, u8 }{
        .{ &.{}, "", 0 },
        .{ &.{ "fail", "pass", "high" }, "\x01\x00\xff", 0 },
        .{ &.{ "pass", "close" }, "\x00", 1 },
    }) |case| {
        const image = try elf.link(a, &.{
            try make(a, "t.zig", case[0]),
            .{ .name = "pass", .code = "\x31\xc0\xc3", .calls = &.{}, .file = "t.zig", .line = 1 },
            .{ .name = "high", .code = "\xb0\xff\xc3", .calls = &.{}, .file = "t.zig", .line = 2 },
            .{ .name = "fail", .code = "\xb0\x01\xc3", .calls = &.{}, .file = "t.zig", .line = 3 },
            // close(1); ret
            .{ .name = "close", .code = "\x6a\x03\x58\x6a\x01\x5f\x0f\x05\xc3", .calls = &.{}, .file = "t.zig", .line = 4 },
        }, ":tests");
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
        const result = try std.process.run(a, testing.io, .{ .argv = &.{"./app"}, .cwd = .{ .dir = tmp.dir } });
        try testing.expectEqualStrings(case[1], result.stdout);
        try testing.expectEqual(std.process.Child.Term{ .exited = case[2] }, result.term);
    }
}
