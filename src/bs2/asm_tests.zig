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
        \\export fn invoke(a: u64, b: u64, c: u64, d: u64, e: u64, f: u64, g: u64) u64 {
        \\    const result = asm volatile ("syscall"
        \\        : [out] "={rax}" (-> u64),
        \\        : [six] "{r9}" (e), [four] "{r10}" (f), [five] "{r8}" (g),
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
    try testing.expectError(error.UnsupportedExecution, f.execute(&.{ 1, 2, 3, 4, 5, 6, 7 }, &.{}, scratch, 10));
    if (!native) return;
    const code = try x86.emit(arena.allocator(), f);
    try testing.expectEqual(0, code.rel32.len);
    // Substitute a register snapshot for the instruction. The first syscall
    // argument points to the observation buffer. Read each register directly.
    const at = std.mem.find(u8, code.bytes, "\x0f\x05") orelse return error.MissingSyscall;
    const probe = "\x48\x89\x07" ++ // mov %rax, (%rdi)
        "\x48\x89\x77\x08" ++ // mov %rsi, 8(%rdi)
        "\x48\x89\x57\x10" ++ // mov %rdx, 16(%rdi)
        "\x4c\x89\x57\x18" ++ // mov %r10, 24(%rdi)
        "\x4c\x89\x47\x20" ++ // mov %r8, 32(%rdi)
        "\x4c\x89\x4f\x28" ++ // mov %r9, 40(%rdi)
        "\x31\xc9\xb8\x17\x00\x00\x00"; // xor %ecx,%ecx; mov $23,%eax
    const page = try std.posix.mmap(null, code.bytes.len - 2 + probe.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(page);
    @memcpy(page[0..at], code.bytes[0..at]);
    @memcpy(page[at..][0..probe.len], probe);
    @memcpy(page[at + probe.len ..], code.bytes[at + 2 ..]);
    try std.process.protectMemory(page, .{ .read = true, .execute = true });
    const run: *const fn (u64, *[6]u64, u64, u64, u64, u64, u64) callconv(.c) u64 = @ptrCast(page.ptr);
    var out: [6]u64 = @splat(0);
    try testing.expectEqual(0x500000017, run(0x100000000, &out, 0x300000000, 0x400000000, 0x500000005, 0x600000006, 0x700000007));
    try testing.expectEqualSlices(u64, &.{ 0x400000000, 0x300000000, 0x100000000, 0x600000006, 0x700000007, 0x500000005 }, &out);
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
