const std = @import("std");
const testing = std.testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");
const x86 = @import("x86.zig");

test "@returnAddress in an inline function sees the enclosing caller's next instruction" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\inline fn pc() usize { return @returnAddress(); }
        \\export fn capture() usize {
        \\    const folded = comptime @returnAddress();
        \\    return pc() +% folded;
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    try testing.expectError(error.UnsupportedExecution, f.execute(&.{}, &.{}, scratch, 10));
    if (!tests.native) return;
    const code = try x86.emit(arena.allocator(), f);
    try testing.expectEqual(0, code.rel32.len);
    const call = "\x50\xe8\x02\x00\x00\x00"; // push rax for alignment; call capture
    const stub = call ++ "\x59\xc3"; // pop rcx; ret
    const page = try std.posix.mmap(null, stub.len + code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(page);
    @memcpy(page[0..stub.len], stub);
    @memcpy(page[stub.len..], code.bytes);
    try std.process.protectMemory(page, .{ .read = true, .execute = true });
    const run: *const fn () callconv(.c) usize = @ptrCast(page.ptr);
    try testing.expectEqual(@intFromPtr(&page[call.len]), run());
}

test "Valgrind request follows the builtin binding and rejects an edited template" {
    const body =
        \\fn request(default: usize) usize {
        \\    if (!platform.valgrind_support) return 17;
        \\    const args = &[_]usize{ 4097, 1, 2, 3, 4, 5 };
        \\    return switch (@import("builtin").cpu.arch) {
        \\        .x86_64 => asm volatile (
        \\            \\ rolq  $3,    %%rdi ; rolq $13, %%rdi
        \\            \\ rolq  $61,   %%rdi ; rolq $51, %%rdi
        \\            \\ xchgq %%rbx, %%rbx
        \\            : [_] "={rdx}" (-> usize),
        \\            : [_] "{rax}" (args), [_] "{rdx}" (default),
        \\            : .{ .memory = true }),
        \\        else => @compileError("wrong arch"),
        \\    };
        \\}
        \\export fn answer() u8 { return @intCast(request(77)); }
    ;
    const source = "const platform = @import(\"builtin\");\n" ++ body;
    const alias = "const platform = b; const b = @import(\"builtin\");\n" ++ body;
    const shadow = "const platform = struct { pub const valgrind_support = false; };\n" ++ body;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_][:0]const u8{ source, alias, shadow, source }, [_]usize{ 0, 2, 1, 1 }, 0..) |text, reused, revision| {
        const image = try s.compile(text, "answer");
        defer testing.allocator.free(image);
        try testing.expectEqual(reused, s.committed.?.reused);
        const marker = "\x48\xc1\xc7\x03\x48\xc1\xc7\x0d\x48\xc1\xc7\x3d\x48\xc1\xc7\x33\x48\x87\xdb";
        try testing.expectEqual(revision != 2, std.mem.find(u8, image, marker) != null);
        if (revision == 2) {
            try tests.checkImage(&.{.{ .path = "root.zig", .bytes = text }}, "answer", 17, image);
        } else if (revision != 0) {
            try tests.compareFresh(s.gpa, text, "answer", image);
        } else if (tests.native) try tests.execute(image, .{ .exited = 77 });
    }
    for ([_][]const u8{ "$61", "{rax}", "={rdx}", "memory" }, [_][]const u8{ "$62", "{rcx}", "={rsi}", "memorz" }) |token, replacement| {
        var edited = source.*;
        const start = std.mem.find(u8, source, token).?;
        @memcpy(edited[start..][0..token.len], replacement);
        try testing.expectError(error.UnsupportedAssembly, s.begin(&edited, "answer"));
    }
}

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
    if (!tests.native) return;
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
