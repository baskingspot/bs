const std = @import("std");
const testing = std.testing;

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const tests = @import("tests.zig");
const x86 = @import("x86.zig");

test "local function exports alias the C entry even after an unrelated edit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\export fn probe() u32 {
        \\    _ = struct {
        \\        fn add(n: u32) callconv(.c) u32 { return n + 11; }
        \\        export const original = add;
        \\        export const alternate = add;
        \\    };
        \\    const Import = struct { extern fn alternate(n: u32) u32; };
        \\    return Import.alternate(91);
        \\}
    ;
    inline for (.{ "", "const moved = 5;" }) |prefix| {
        const image = try s.compile(prefix ++ source, "probe");
        defer testing.allocator.free(image);
        try checkAlias(image);
        if (tests.native) try tests.execute(image, .{ .exited = 102 });
    }
    try testing.expectError(error.UnsupportedSignature, s.begin(
        \\export fn probe() u8 {
        \\    _ = struct { fn internal() void {} export const bad = internal; };
        \\    return 0;
        \\}
    , "probe"));
}

test "register outputs preserve packed fields, union views and snapshots" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u32 {
        \\    const S = packed struct(u32) { lo: u12, hi: i20 };
        \\    const U = packed union(i32) { bits: u32, signed: i32 };
        \\    const a: S = asm volatile ("mov $0xdeadbeef, %[dst]" : [dst] "=r" (-> S));
        \\    if (a.lo != 0xeef or a.hi != -136485) return 1;
        \\    var b: U = undefined;
        \\    asm volatile ("mov $0x81234567, %[dst]" : [dst] "=r" (b));
        \\    const c = asm ("movl %[x], %[y]" : [y] "=r" (-> U) : [x] "r" (a));
        \\    if (c.bits != 0xdeadbeef) return 2;
        \\    var d: S = undefined;
        \\    asm volatile ("mov %[x], %[y]" : [y] "=r" (d) : [x] "r" (b));
        \\    asm volatile ("mov $-1, %[dst]" : [dst] "=r" (b));
        \\    if (b.signed != -1) return 3;
        \\    if (@as(u32, @bitCast(d)) != 0x81234567) return 4;
        \\    asm ("addl %[x], %[y]" : [y] "+r" (d) : [x] "r" (c) : .{ .flags = true });
        \\    return @bitCast(d);
        \\}
    , "probe", 0x5fd10456);
}

test "register output discards padding and overwrites the previous packed value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u32 {
        \\    const S = packed struct(u24) { x: u24 };
        \\    var a = S{ .x = 1 };
        \\    asm volatile ("mov $0xff89abcd, %[out]" : [out] "=r" (a));
        \\    return @backingInt(a);
        \\}
    , "probe", 0x89abcd);
}

test "packed register moves require matching widths and output declarations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const S = packed struct { x: u16 };
        \\const U = packed union { x: u16 };
        \\export fn probe() u16 {
        \\    const a: S = asm volatile (
    ;
    const end = "); return a.x; }";
    try tests.checkSource(&s, prefix ++ "\"movw $-2, %[out]\" : [out] \"=r\" (-> S)" ++ end, "probe", 65534);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "\"mov $1, %[out]\" : [out] \"=r\" (-> U)" ++ end, "probe"));
    inline for (.{ "movl $1, %[out]", "mov $65536, %[out]", "mov $1, %[other]", "mov $1, %[out]; nop", "mov $1, %[out]\\x00nop" }) |bad| {
        try testing.expectError(error.UnsupportedAssembly, s.begin(prefix ++ "\"" ++ bad ++ "\" : [out] \"=r\" (-> S)" ++ end, "probe"));
    }
    try testing.expectError(error.UnsupportedAssembly, s.begin(prefix ++ "\"mov %[x], %[out]\" : [out] \"=r\" (-> S) : [x] \"r\" (@as(u32, 1))" ++ end, "probe"));
}

test "read-write addl updates the destination modulo 32 bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\export fn sum(x: i32, y: i32) i32 {
        \\    var result = x;
        \\    asm ("addl %[delta], %[total]"
        \\        : [total] "+r" (result),
        \\        : [delta] "r" (y),
        \\        : .{ .flags = true });
        \\    return result;
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const page = try mapLeaf((try s.next(arena.allocator())).?);
    defer std.posix.munmap(page);
    const sum: *const fn (i32, i32) callconv(.c) i32 = @ptrCast(page.ptr);
    try testing.expectEqual(18, sum(5, 13));
    try testing.expectEqual(std.math.minInt(i32), sum(std.math.maxInt(i32), 1));
    try testing.expectEqual(-24, sum(7, -31));
}

test "selected module assembly binds an extern to the current export across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\extern fn alternate() u8;
        \\export fn answer() u8 { return alternate(); }
        \\export fn left() u8 { return 37; }
        \\export fn right() u8 { return 81; }
        \\comptime {
        \\    if (@import("builtin").cpu.arch == .x86_64) {
        \\        asm (".globl alternate;");
        \\        asm (".type alternate, @function; .set alternate,
    ;
    const suffix = "\"); } else { asm (\"unsupported\"); } }";
    inline for (.{ "left", "right" }, .{ 37, 81 }) |target, status| {
        const image = try s.compile(prefix ++ target ++ suffix, "answer");
        defer testing.allocator.free(image);
        if (tests.native) try tests.execute(image, .{ .exited = status });
    }
    try testing.expectError(error.UnsupportedAssembly, s.begin(prefix ++ "left; nop" ++ suffix, "answer"));
    try testing.expectError(error.UnsupportedAssembly, s.begin(prefix ++ "left;\\x00nop" ++ suffix, "answer"));
    try testing.expectError(error.MissingSymbol, s.begin(prefix ++ "absent" ++ suffix, "answer"));
    try testing.expectError(error.DuplicateSymbol, s.begin(
        \\export fn answer() u8 { return 7; }
        \\export fn other() u8 { return 9; }
        \\comptime { asm (".globl answer; .type answer,@function; .set answer,other"); }
    , "answer"));
}

test "object and archive preserve both global names for one function with a relocation" {
    const gpa = testing.allocator;
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("part.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\comptime { asm (
        \\    \\.globl alternate
        \\    \\.type alternate, @function
        \\    \\.set alternate, original
        \\); }
        \\extern fn leaf() u8;
        \\export fn original() u8 { return leaf() + 1; }
    ));
    try s.generate();
    const obj = try s.finish();
    defer gpa.free(obj);
    try checkAlias(obj);
    const lib = try Session.writeArchive(gpa, obj, &.{});
    defer gpa.free(lib);
    try s.begin(
        \\extern fn alternate() u8;
        \\export fn leaf() u8 { return 52; }
        \\export fn answer() u8 { return alternate(); }
    , "answer");
    try s.generate();
    const image = try s.finishWithInputs(&.{}, &.{.{ .name = "part.a", .bytes = lib }});
    defer gpa.free(image);
    try checkAlias(image);
    if (tests.native) try tests.execute(image, .{ .exited = 53 });
}

fn checkAlias(image: []const u8) !void {
    const Elf = std.elf.Elf64;
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
    const sections = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
    var found: [2]?Elf.Sym = .{ null, null };
    for (sections) |table| {
        if (table.type != .SYMTAB) continue;
        const strings = image[sections[table.link].offset..];
        for (std.mem.bytesAsSlice(Elf.Sym, image[table.offset..][0..table.size])) |sym| {
            const name = std.mem.sliceTo(strings[sym.name..], 0);
            for ([_][]const u8{ "original", "alternate" }, &found) |want, *slot| {
                if (!std.mem.eql(u8, name, want)) continue;
                try testing.expect(slot.* == null and sym.info.bind == .GLOBAL and sym.info.type == .FUNC and sym.shndx != 0 and sym.size != 0);
                slot.* = sym;
            }
        }
    }
    try testing.expect(found[0] != null and found[1] != null);
    try testing.expectEqual(found[0].?.shndx, found[1].?.shndx);
    try testing.expectEqual(found[0].?.value, found[1].?.value);
    try testing.expectEqual(found[0].?.size, found[1].?.size);
}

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
