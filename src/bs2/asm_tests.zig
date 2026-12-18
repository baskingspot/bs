const std = @import("std");
const testing = std.testing;

const Session = @import("Session.zig");
const native = @import("tests.zig").native;
const x86 = @import("x86.zig");

test "volatile syscall places independent words by constraint and preserves live inputs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\export fn invoke(a: u64, b: u64, c: u64, d: u64, e: u64) u64 {
        \\    const result = asm volatile ("syscall"
        \\        : [out] "={rax}" (-> u64),
        \\        : [mode] "{r10}" (e),
        \\          [count] "{rdx}" (a), [nr] "{rax}" (d),
        \\          [fd] "{rdi}" (b), [buf] "{rsi}" (c),
        \\        : .{ .rcx = true, .r11 = true, .memory = true });
        \\    return result +% a +% d;
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    try testing.expectError(error.UnsupportedExecution, f.execute(&.{ 1, 2, 3, 4, 5 }, &.{}, scratch, 10));
    if (!native) return;
    const code = try x86.emit(arena.allocator(), f);
    try testing.expectEqual(0, code.rel32.len);
    // Substitute a register snapshot for the instruction. The sixth SysV
    // argument (r9) points to the observation buffer, outside the source ABI.
    const at = std.mem.find(u8, code.bytes, "\x0f\x05") orelse return error.MissingSyscall;
    const probe = "\x49\x89\x01" ++ // mov %rax, (%r9)
        "\x49\x89\x79\x08" ++ // mov %rdi, 8(%r9)
        "\x49\x89\x71\x10" ++ // mov %rsi, 16(%r9)
        "\x49\x89\x51\x18" ++ // mov %rdx, 24(%r9)
        "\x4d\x89\x51\x20" ++ // mov %r10, 32(%r9)
        "\x31\xc9\xb8\x17\x00\x00\x00"; // xor %ecx,%ecx; mov $23,%eax
    const page = try std.posix.mmap(null, code.bytes.len - 2 + probe.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(page);
    @memcpy(page[0..at], code.bytes[0..at]);
    @memcpy(page[at..][0..probe.len], probe);
    @memcpy(page[at + probe.len ..], code.bytes[at + 2 ..]);
    try std.process.protectMemory(page, .{ .read = true, .execute = true });
    const run: *const fn (u64, u64, u64, u64, u64, *[5]u64) callconv(.c) u64 = @ptrCast(page.ptr);
    var out: [5]u64 = @splat(0);
    try testing.expectEqual(0x500000017, run(0x100000000, 0x200000000, 0x300000000, 0x400000000, 0x500000000, &out));
    try testing.expectEqualSlices(u64, &.{ 0x400000000, 0x200000000, 0x300000000, 0x100000000, 0x500000000 }, &out);
}

test "reject unsupported syscall templates, constraints and clobbers" {
    const prefix = "export fn invoke() u64 { return asm ";
    const template = "volatile (\"syscall\" : ";
    const output = "[out] \"={rax}\" (-> u64) : ";
    const number = "[n] \"{rax}\" (1)";
    const end = " : .{ .rcx = true, .r11 = true, .memory = true }); }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_][:0]const u8{
        prefix ++ "(\"syscall\" : " ++ output ++ number ++ end,
        prefix ++ "volatile (\"nop\" : " ++ output ++ number ++ end,
        prefix ++ "volatile (\"syscall\\x00nop\" : " ++ output ++ number ++ end,
        prefix ++ template ++ "[out] \"=r\" (-> u64) : " ++ number ++ end,
        prefix ++ template ++ output ++ "[n] \"{rdi}\" (1)" ++ end,
        prefix ++ template ++ output ++ "[n] \"{rax}\" (@as(u32, 1))" ++ end,
        prefix ++ template ++ output ++ number ++ ", [a] \"{rax}\" (2)" ++ end,
        prefix ++ template ++ output ++ number ++ ", [a] \"r\" (2)" ++ end,
        prefix ++ template ++ output ++ number ++ "); }",
        prefix ++ template ++ output ++ number ++ " : .{ .rcx = true, .r11 = true, .memory = false }); }",
        prefix ++ template ++ output ++ number ++ " : .{ .rax = true, .r11 = true, .memory = true }); }",
    }) |source| {
        _ = try s.request("root.zig", null);
        try testing.expectError(error.UnsupportedAssembly, s.supply(source));
    }
}
