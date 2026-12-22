const std = @import("std");
const testing = std.testing;

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const tests = @import("tests.zig");
const x86 = @import("x86.zig");

test "asm checks operand types before constness and uses the constraint name" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const T = extern union { n: u32 }; export fn probe() void { const dst: ";
    const suffix = " = undefined; asm volatile (\"\" : [result] \"=r\" (dst)); }";
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(prefix ++ "T" ++ suffix));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("invalid inline assembly output type 'root.T'", d.reason.lowering);
    try testing.expectEqualStrings("union types cannot be passed to inline assembly", d.notes[0].message);
    try testing.expectEqualStrings("union declared here", d.notes[1].message);
    try testing.expectEqual(18, d.notes[1].location.column);
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(prefix ++ "u32" ++ suffix));
    try testing.expectEqualStrings("asm cannot output to const 'result'", s.diagnostic.?.reason.lowering);
}

test "asm checks each operand before clobbers and only on selected paths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn probe() void {
        \\    comptime var cell: u32 = 1;
        \\    asm volatile ("" :: [value] "r" (cell), [addr] "r" (&cell) : undefined);
        \\}
    ;
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(prefix));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("assembly input contains reference to comptime var", d.reason.lowering);
    try testing.expectEqualStrings("'addr' points to comptime var declared here", d.notes[0].message);
    try testing.expectEqual(2, d.notes[0].location.line);
    try testing.expectEqual(14, d.notes[0].location.column);
    _ = try s.request("root.zig", null);
    try testing.expectError(error.Uninitialized, s.supply("export fn probe() void { asm volatile (\"\" ::: undefined); }"));
    try testing.expectEqualStrings("use of undefined value here causes illegal behavior", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s,
        \\export fn probe() u8 {
        \\    if (false) asm volatile ("" ::: undefined);
        \\    comptime var cell: u32 = 1;
        \\    cell += 1;
        \\    asm volatile ("" :: [value] "r" (cell));
        \\    return cell;
        \\}
    , "probe", 2);
}

test "empty volatile asm accepts a pointer memory input with a memory clobber" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn keep(ptr: *const f16) void {
        \\    asm volatile ("" : : [_] "m" (ptr) : .{ .memory = true });
        \\}
        \\fn read(x: f16) u8 { keep(&x); return @intFromFloat(x); }
        \\export fn probe() u8 { return read(13); }
    , "probe", 13);
}

test "empty volatile asm evaluates float inputs once and retains safety checks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var count: u8 = 0;
        \\fn first() f32 { count += 1; return 1.25; }
        \\fn second() f64 { count *= 7; return 2.5; }
        \\export fn probe() u8 {
        \\    asm volatile ("" : : [_] "rm" (first()));
        \\    asm volatile ("" : : [x] "rm" (second()));
        \\    return count;
        \\}
    , "probe", 7);
    const trap = try s.compile(
        \\fn use(a: f32, b: f32) void {
        \\    asm volatile ("" : : [_] "rm" (@divExact(a, b)));
        \\}
        \\export fn probe() u8 { use(5, 2); return 0; }
    , "probe");
    defer testing.allocator.free(trap);
    if (tests.native) try tests.execute(trap, .{ .signal = .ILL });
    inline for (.{ "\"\" : : [_] \"r\"", "\"\" : : [_] \"rmx\"", "\"nop\" : : [_] \"rm\"" }) |bad| {
        try testing.expectError(error.UnsupportedAssembly, s.begin("export fn probe() u8 { asm volatile (" ++ bad ++ " (@as(f32, 1))); return 0; }", "probe"));
    }
}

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

test "naked assembly starts at byte zero and falls through to a trap" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\const Tag = enum(u32) { answer = 0x12345678 };
        \\export fn leaf() callconv(.naked) noreturn {
        \\    asm volatile ("movl %[n], %%eax" : : [n] "i" (@backingInt(Tag.answer)));
        \\    asm volatile ("retq");
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    try job.input.validate();
    try testing.expectError(error.UnsupportedExecution, job.input.execute(&.{}, &.{}, &.{}, 1));
    const result = try job.run();
    try testing.expectEqualSlices(u8, "\xb8\x78\x56\x34\x12\xc3\x0f\x0b", result.code.bytes);
    try testing.expect(try s.accept(result));
    testing.allocator.free(try s.finish());
}

test "an alias and its inferred pointer preserve the naked function address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn leaf() callconv(.naked) void { asm volatile ("retq"); }
        \\const alias = leaf;
        \\export fn start() u8 {
        \\    const ptr = &alias;
        \\    if (@intFromPtr(ptr) != @intFromPtr(&leaf)) return 1;
        \\    if (@intFromPtr(&alias) != @intFromPtr(&leaf)) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a cast callee uses the C prototype and the imported naked function address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const leaf: Session.Source = .{ .path = "leaf.zig", .bytes =
        \\pub fn leaf() callconv(.naked) u64 {
        \\    asm volatile ("movl %[n], %%eax" : : [n] "i" (42));
        \\    asm volatile ("retq");
        \\}
    };
    const head =
        \\const ns = @import("leaf.zig");
        \\const Id = i32;
        \\export fn start() u8 { return @intCast(@as(*const fn (?*Id) callconv(.c) usize,
    ;
    const image = try s.compileFiles(&.{ .{ .path = "root.zig", .bytes = head ++ "@ptrCast(&ns.leaf))(null)); }" }, leaf }, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    inline for (.{ "@ptrCast(&ns.leaf))(true)); }", "&ns.leaf)(null)); }" }) |tail| {
        try testing.expectError(error.TypeMismatch, s.beginFiles(&.{ .{ .path = "root.zig", .bytes = head ++ tail }, leaf }, "start"));
    }
}

test "naked branches select register and stack arguments without a prologue" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn leaf() callconv(.naked) u64 {
        \\    asm volatile (
        \\        \\ movq %%rdi, %%r11 // first argument
        \\        \\ movq 8(%%rsp), %%r10
        \\        \\ testq %%r11, %%r11
        \\        \\ jz 2f
        \\        \\ andq $-16, %%r10
        \\        \\ subq $6, %%r10
        \\        \\ movq %%r10, -8(%%rsp)
        \\        \\ movq -8(%%rsp), %%rax
        \\        \\ retq
        \\        \\2:
        \\        \\ movl $17, %%eax; retq
        \\    );
        \\}
        \\fn invoke(n: usize) usize {
        \\    return @as(*const fn (usize, usize, usize, usize, usize, usize, usize) callconv(.c) usize, @ptrCast(&leaf))(n, 2, 3, 4, 5, 6, 57);
        \\}
        \\export fn start() u8 {
        \\    if (invoke(0) != 17) return 1;
        \\    return @intCast(invoke(1));
        \\}
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "a naked indirect call preserves the caller's return address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn dispatch() callconv(.naked) u64 {
        \\    asm volatile ("movq %%rdi, %%r11; xorl %%edi, %%edi; subq $8, %%rsp; callq *%%r11; popq %%r10; retq");
        \\}
        \\fn add(n: usize) callconv(.c) usize { return n + 42; }
        \\export fn start() u8 {
        \\    return @intCast(@as(*const fn (*const fn (usize) callconv(.c) usize) callconv(.c) usize, @ptrCast(&dispatch))(add));
        \\}
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "a compile-time assembly guard ends unwinding at the selected instruction boundary" {
    const Elf = std.elf.Elf64;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const builtin = @import("builtin");
        \\export fn leaf() callconv(.naked) void {
        \\    if (builtin.unwind_tables == .none) asm volatile (".invalid");
        \\    asm volatile ("movl %%r9d, %%eax");
        \\    if (builtin.unwind_tables != .none or !builtin.strip_debug_info) asm volatile (".cfi_undefined %%rip");
        \\    asm volatile ("retq");
        \\}
        \\export fn start() u8 { return 0; }
    ;
    for ([_]?[]const u8{ null, "start" }) |entry| {
        _ = try s.request("root.zig", entry);
        try testing.expectEqual(null, try s.supply(source));
        try s.generate();
        const image = try s.finish();
        defer testing.allocator.free(image);
        const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
        const sections = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
        const frame = for (sections) |section| {
            if (section.type == std.elf.SHT.X86_64_UNWIND) break section;
        } else return error.MissingFrame;
        const bytes = image[frame.offset..][0..frame.size];
        // Three bytes of movl, then retq and the implicit trap. No code for CFI.
        try testing.expect(std.mem.find(u8, image, "\x44\x89\xc8\xc3\x0f\x0b") != null);
        const fde = bytes[4 + std.mem.readInt(u32, bytes[0..4], .little) ..];
        try testing.expectEqual(6, std.mem.readInt(u32, fde[12..16], .little));
        try testing.expectEqualSlices(u8, "\x04\x03\x00\x00\x00\x07\x10", fde[17..24]);
        if (entry == null) {
            for (sections) |section| {
                if (section.type != .RELA or sections[section.info].offset != frame.offset) continue;
                const rel = std.mem.bytesAsValue(Elf.Rela, image[section.offset..][0..@sizeOf(Elf.Rela)]);
                try testing.expectEqual(@backingInt(std.elf.R_X86_64.PC32), rel.info.type);
                try testing.expectEqual(32, rel.offset);
                break;
            } else return error.MissingRelocation;
        } else {
            const ph = std.mem.bytesAsSlice(Elf.Phdr, image[h.phoff..][0 .. @as(usize, h.phnum) * h.phentsize]);
            for (ph) |segment| {
                if (segment.type != std.elf.PT.GNU_EH_FRAME) continue;
                const hdr = image[segment.offset..][0..segment.filesz];
                try testing.expectEqual(1, std.mem.readInt(u32, hdr[8..12], .little));
                const pc = @as(i64, @intCast(segment.offset)) + std.mem.readInt(i32, hdr[12..16], .little);
                try testing.expectEqualSlices(u8, "\x44\x89\xc8", image[@intCast(pc)..][0..3]);
                try testing.expectEqual(@as(i64, @intCast(frame.offset + 24)), @as(i64, @intCast(segment.offset)) + std.mem.readInt(i32, hdr[16..20], .little));
                break;
            } else return error.MissingHeader;
        }
    }
}

test "naked functions reject Zig calls, returns and register constraints" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const leaf = "fn leaf() callconv(.naked) void { asm volatile (\"retq\"); }";
    _ = try s.request("root.zig", null);
    try testing.expectError(error.UnsupportedCallConv, s.supply(leaf ++ "export fn invoke() void { const ptr = &leaf; ptr(); }"));
    _ = try s.request("root.zig", null);
    try testing.expectError(error.UnsupportedCallConv, s.supply(leaf ++ "\nexport fn invoke() void { leaf(); }"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("unable to call function with calling convention 'naked'", d.reason.lowering);
    try testing.expectEqual(27, d.location.column);
    try testing.expectEqualStrings("function declared here", d.notes[0].message);
    try testing.expectEqual(1, d.notes[0].location.line);
    try testing.expectEqual(1, d.notes[0].location.column);
    const prefix = "export fn leaf() callconv(.naked) void { ";
    _ = try s.request("root.zig", null);
    try testing.expectError(error.UnsupportedBody, s.supply(prefix ++ "return; }"));
    try testing.expectEqualStrings("cannot return from naked function", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("can only return using assembly", s.diagnostic.?.notes[0].message);
    _ = try s.request("root.zig", null);
    try testing.expectError(error.UnsupportedAssembly, s.supply(prefix ++ "asm volatile (\"movl %[n], %%eax\" : : [n] \"r\" (42)); }"));
    inline for (.{ "movq %%eax, %%r11", "movq (%%rax), (%%rdx)", "movq 8(%%rsp,%%rcx), %%rax", "movq %%r16, %%rax", "andq $2147483648, %%r8", "subq $-, %%r9", "jz 2f; 3:", "jz 1b", "callq %%rax", "retq\\x00ud2", "movl %%rax, %%edi", ".cfi_undefined %%rsp", ".cfi_undefined %%rip, %%rax" }) |bad| {
        _ = try s.request("root.zig", null);
        try testing.expectError(error.UnsupportedAssembly, s.supply(prefix ++ "asm volatile (\"" ++ bad ++ "\"); }"));
    }
}

test "naked function restrictions follow the selected path and inline frame" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectError(error.UnsupportedCallConv, s.supply(
        \\export fn entry() callconv(.naked) void { helper(); }
        \\inline fn helper() void { var x: u8 = 7; _ = &x; }
    ));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("local variable in naked function", d.reason.lowering);
    try testing.expectEqual(2, d.location.line);
    try testing.expectEqual(27, d.location.column);
    try testing.expectEqualStrings("called inline here", d.notes[0].message);
    try testing.expectEqual(1, d.notes[0].location.line);
    try testing.expectEqual(49, d.notes[0].location.column);

    const prefix = "fn f() void {}\nexport fn entry() callconv(.naked) void { if (false) return; ";
    inline for (.{
        .{ "var n = @as(u16, 1); _ = &n;", "local variable in naked function" },
        .{ "@setRuntimeSafety(false); f();", "runtime call not allowed in naked function" },
        .{ "@call(.auto, f, .{});", "runtime @call not allowed in naked function" },
        .{ "@panic(\"bad\");", "runtime @panic not allowed in naked function" },
        .{ "if (true) unreachable;", "runtime safety check not allowed in naked function" },
    }) |case| {
        _ = try s.request("root.zig", null);
        try testing.expectError(error.UnsupportedCallConv, s.supply(prefix ++ case[0] ++ " }"));
        try testing.expectEqualStrings(case[1], s.diagnostic.?.reason.lowering);
    }
    try testing.expectEqualStrings("use @setRuntimeSafety to disable runtime safety", s.diagnostic.?.notes[0].message);
    try testing.expectEqualStrings("the end of a naked function is implicitly unreachable", s.diagnostic.?.notes[1].message);
}

test "naked comptime calls and unchecked unreachable leave only inline assembly and the implicit trap" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\fn check() void { return; }
        \\inline fn done() void { asm volatile ("retq"); return; }
        \\export fn entry() callconv(.naked) void {
        \\    comptime check();
        \\    @call(.compile_time, check, .{});
        \\    @call(.always_inline, check, .{});
        \\    var empty: [0]u8 = .{};
        \\    _ = &empty;
        \\    var zero = @as(u0, 0);
        \\    _ = &zero;
        \\    done();
        \\    @setRuntimeSafety(false);
        \\    unreachable;
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    try job.input.validate();
    const result = try job.run();
    try testing.expectEqualSlices(u8, "\xc3\x0f\x0b", result.code.bytes);
    try testing.expect(try s.accept(result));
    testing.allocator.free(try s.finish());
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

test "one qword FS self load returns the running thread pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "movq %%gs:0, %[ret]", "movq %%fs:8, %[ret]", "movl %%fs:0, %[ret]", "movq %%fs:0, %[ret]\n\\\\ nop" }) |bad| {
        try testing.expectError(error.UnsupportedAssembly, s.begin("export fn read() usize { return asm (\n\\\\ " ++ bad ++ "\n: [ret] \"=r\" (-> usize)); }", "read"));
    }
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\export fn read() usize {
        \\    return asm (
        \\        \\ movq %%fs:0, %[ret]
        \\        : [ret] "=r" (-> usize),
        \\    );
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const page = try mapLeaf((try s.next(arena.allocator())).?);
    defer std.posix.munmap(page);
    const read: *const fn () callconv(.c) usize = @ptrCast(page.ptr);
    try testing.expectEqual(std.os.linux.tls.getThreadPointer(), read());
}

test "statement switch selects the architecture before the assembly template" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const target = @import("builtin").target;
        \\export fn answer() u8 {
        \\    var x: u32 = 11;
        \\    switch (target.cpu.arch) {
        \\        .arm, .thumb => asm volatile ("unsupported"),
        \\        .x86_64 => asm volatile (switch (target.abi) {
        \\            .gnu, .gnux32 => "unsupported",
        \\            else => "addl %[delta], %[total]",
        \\        } : [total] "+r" (x) : [delta] "r" (@as(u32, 29)) : .{ .flags = true }),
        \\        else => @compileError("unexpected target"),
        \\    }
        \\    return @intCast(x + 2);
        \\}
    ;
    s.abi = .musl;
    try tests.checkSource(&s, source, "answer", 42);
    s.abi = .gnu;
    try testing.expectError(error.UnsupportedAssembly, s.begin(source, "answer"));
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

test "selected comptime exports demand one local body and rebind its ELF names" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\comptime {
        \\    const Fns = struct {
        \\        fn run() callconv(.c) u32 { return 42; }
        \\        fn bad() callconv(.c) u32 { @compileError("inactive"); }
        \\    };
        \\    if (@import("builtin").output_mode == .Obj) {
        \\        @export(&Fns.run, .{ .name = "original" });
        \\        @export(&Fns.run, .{ .name = "alternate", .linkage = .strong });
        \\    } else {
        \\        @export(&Fns.bad, .{ .name = "original" });
        \\    }
        \\}
    ;
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    const obj = try s.finish();
    defer testing.allocator.free(obj);
    try checkAlias(obj);
    try testing.expectEqual(1, s.committed.?.units.count());
    _ = try s.requestLibrary("root.zig");
    try testing.expectError(error.ComptimeError, s.supply(source));
    _ = try s.request("root.zig", null);
    try testing.expectError(error.DuplicateSymbol, s.supply(source ++ "export fn alternate() u32 { return 8; }"));
    _ = try s.request("root.zig", null);
    try testing.expectError(error.UnsupportedLinkage, s.supply(
        \\fn run() callconv(.c) u32 { return 42; }
        \\comptime { @export(&run, .{ .name = "alternate", .linkage = .weak }); }
    ));
}

test "local export parameters follow sibling aliases and the current switch arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\comptime {
        \\    const Fns = struct {
        \\        const Index = Selected;
        \\        const Selected = switch (@import("builtin").output_mode) {
        \\            .Obj => extern struct { module: u64, offset: u64 },
        \\            else => extern struct { module: u64 },
        \\        };
        \\        fn read(p: *const Index) callconv(.c) u64 { return p.offset; }
        \\    };
        \\    @export(&Fns.read, .{ .name = "read_offset" });
        \\}
    ;
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    testing.allocator.free(try s.finish());
    _ = try s.requestLibrary("root.zig");
    try testing.expectError(error.MissingMember, s.supply(source));
}

test "identical local method names in separate comptime blocks keep distinct bodies" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\extern fn left() u32;
        \\extern fn right() u32;
        \\export fn answer() u32 { return left() - right(); }
        \\comptime {
        \\    const Fns = struct { fn run() callconv(.c) u32 { return 67; } };
        \\    @export(&Fns.run, .{ .name = "left" });
        \\}
        \\comptime {
        \\    const Fns = struct { fn run() callconv(.c) u32 { return
    ;
    const suffix = "; } }; @export(&Fns.run, .{ .name = \"right\" }); }";
    inline for (.{ " 25", " 16" }, .{ 42, 51 }) |value, status| {
        const image = try s.compile(prefix ++ value ++ suffix, "answer");
        defer testing.allocator.free(image);
        if (tests.native) try tests.execute(image, .{ .exited = status });
    }
}

test "a selected extern alias reaches only its chosen namespace's weak export" {
    const gpa = testing.allocator;
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\export fn answer() usize {
        \\    const pick = if (@import("builtin").link_libc) unreachable else api.pick;
        \\    return pick(29);
        \\}
    ;
    const api =
        \\pub const pick = if (selected) struct {
        \\    comptime { @export(&impl, .{ .name = "hook", .linkage = .weak }); }
        \\    extern fn hook(x: usize) usize;
        \\}.hook else fallback;
        \\fn impl(x: usize) callconv(.c) usize { return x + 13; }
        \\fn fallback(x: usize) callconv(.c) usize { return x + 1; }
    ;
    const strong = "export fn hook(x: usize) usize { return x + 7; }";
    inline for (.{ root, root ++ strong, root }, .{ true, true, false }, .{ 42, 36, 30 }) |caller, selected, expected| {
        const image = try s.compileFiles(&.{
            .{ .path = "root.zig", .bytes = caller },
            .{ .path = "api.zig", .bytes = api ++ if (selected) "const selected = true;" else "const selected = false;" },
        }, "answer");
        defer gpa.free(image);
        if (tests.native) try tests.execute(image, .{ .exited = expected });
    }
}

test "weak function exports yield to live strong definitions without replacing the local body" {
    const gpa = testing.allocator;
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("provider.zig", null);
    try testing.expectEqual(null, try s.supply("export fn hook() u8 { return 29; }"));
    try s.generate();
    const obj = try s.finish();
    defer gpa.free(obj);
    const lib = try Session.writeArchive(gpa, obj, &.{});
    defer gpa.free(lib);
    const source =
        \\fn fallback() callconv(.c) u8 { return 13; }
        \\comptime { @export(&fallback, .{ .name = "hook", .linkage = .weak }); }
        \\extern fn hook() u8;
        \\export fn answer() u8 { return hook() + fallback(); }
    ;
    const strong =
        \\fn replace() callconv(.c) u8 { return 29; }
        \\comptime { @export(&replace, .{ .name = "hook" }); }
    ;
    const second =
        \\fn other() callconv(.c) u8 { return 7; }
        \\comptime { @export(&other, .{ .name = "hook", .linkage = .weak }); }
    ;
    inline for (.{ source ++ strong, strong ++ source, source ++ second, source }, .{ 42, 42, 26, 26 }) |src, status| {
        const image = try s.compile(src, "answer");
        defer gpa.free(image);
        if (tests.native) try tests.execute(image, .{ .exited = status });
    }
    try s.begin(source, "answer");
    const linked = try s.finishWithInputs(&.{.{ .name = "strong.o", .bytes = obj }}, &.{});
    defer gpa.free(linked);
    if (tests.native) try tests.execute(linked, .{ .exited = 42 });
    try s.begin(source, "answer");
    const dormant = try s.finishWithInputs(&.{}, &.{.{ .name = "strong.a", .bytes = lib }});
    defer gpa.free(dormant);
    if (tests.native) try tests.execute(dormant, .{ .exited = 26 });
    try testing.expectError(error.DuplicateSymbol, s.begin(source ++ strong ++ "comptime { @export(&fallback, .{ .name = \"hook\" }); }", "answer"));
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

test "@frameAddress shares an inline frame and changes across a noinline call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\inline fn frame() usize { return @frameAddress(); }
        \\noinline fn below(parent: usize) bool { return @frameAddress() < parent; }
        \\export fn start() u8 {
        \\    const here = @frameAddress();
        \\    if (frame() != here or here == 0) return 1;
        \\    return if (below(here)) 42 else 2;
        \\}
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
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

test "volatile register stores use the nested array address and preserve a live input" {
    const bank: Session.Source = .{ .path = "bank.zig", .bytes =
        \\pub fn Bank(comptime K: type, comptime V: type) type {
        \\    return struct {
        \\        const Info = Index(K);
        \\        data: [Info.count]V,
        \\    };
        \\}
        \\fn Index(comptime T: type) type {
        \\    return struct { pub const count = @typeInfo(T).@"enum".field_names.len; };
        \\}
    };
    const source =
        \\const lib = @import("bank.zig");
        \\const Key = enum { a, b, c };
        \\const Context = struct { prefix: u64, regs: lib.Bank(Key, u64) };
        \\export fn capture(live: u64) u64 {
        \\    var ctx: Context = undefined;
        \\    ctx.prefix = 17;
        \\    asm volatile (
        \\        \\ movq %%rdi, 0x08(%%rdi)
        \\        \\ leaq (%%rip), %%rax
        \\        \\ movq %%rax, (%%rdi)
        \\        \\ movq %%rsp, 16(%%rdi)
        \\        : : [p] "{rdi}" (&ctx.regs.data) : .{ .memory = true, .rax = true });
        \\    if (ctx.regs.data[1] != @intFromPtr(&ctx.regs.data) or ctx.regs.data[2] == 0) return 0;
        \\    return ctx.regs.data[0] +% ctx.prefix +% live;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqualStrings(bank.path, (try s.supply(source)).?);
    try testing.expectEqual(null, try s.supply(bank.bytes));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    try job.input.validate();
    const page = try mapLeaf(job);
    defer std.posix.munmap(page);
    const pc = std.mem.find(u8, page, "\x48\x8d\x05\x00\x00\x00\x00\x48\x89\x07") orelse return error.MissingPc;
    const run: *const fn (u64) callconv(.c) u64 = @ptrCast(page.ptr);
    try testing.expectEqual(@intFromPtr(&page[pc + 7]) + 42, run(25));
    s.cancel();
    for ([_][]const u8{ "{rdi}", "rax =", "memory", "16(", "%%rip" }, [_][]const u8{ "{rsi}", "rcx =", "flags ", "17(", "%%rbp" }) |token, replacement| {
        var edited = source.*;
        const start = std.mem.find(u8, source, token).?;
        @memcpy(edited[start..][0..token.len], replacement);
        _ = try s.request("root.zig", null);
        try testing.expectEqualStrings(bank.path, (try s.supply(&edited)).?);
        try testing.expectError(error.UnsupportedAssembly, s.supply(bank.bytes));
    }
}

test "paired syscalls bind reversed inputs and cannot spill between instructions" {
    const source =
        \\export fn invoke(a: usize, b: usize) void {
        \\    asm volatile (
        \\        \\ movl $39, %%eax # getpid
        \\        \\ syscall
        \\        \\ movl $0x6e, %%eax # getppid
        \\        \\ xor %%rdi, %%rdi
        \\        \\ syscall
        \\        : : [left] "{rsi}" (a), [right] "{rdi}" (b));
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(source));
    try testing.expect(s.mayPerformIo());
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const f = job.input;
    try f.validate();
    try testing.expectEqual(2, f.arguments.len);
    try testing.expectEqual(1, f.values[f.arguments[0]].kind.parameter);
    try testing.expectEqual(0, f.values[f.arguments[1]].kind.parameter);
    const code = (try job.run()).code;
    const sequence = "\xb8\x27\x00\x00\x00\x0f\x05\xb8\x6e\x00\x00\x00\x48\x31\xff\x0f\x05";
    try testing.expectEqual(1, std.mem.count(u8, code.bytes, sequence));
    s.cancel();
    for ([_][]const u8{ "{rdi}", "xor", "0x6e", "usize" }, [_][]const u8{ "{rsi}", "add", "0x6g", "u32  " }) |token, replacement| {
        var edited = source.*;
        const start = std.mem.find(u8, source, token).?;
        @memcpy(edited[start..][0..token.len], replacement);
        _ = try s.request("root.zig", null);
        try testing.expectError(error.UnsupportedAssembly, s.supply(&edited));
    }
}

test "only blocking wait success proves a private status read across revisions" {
    const source =
        \\fn invoke(n: usize, a: usize, b: usize, c: usize, d: usize) usize {
        \\    return asm volatile ("syscall"
        \\        : [out] "={rax}" (-> u64),
        \\        : [nr] "{rax}" (n), [first] "{rdi}" (a), [second] "{rsi}" (b),
        \\          [third] "{rdx}" (c), [fourth] "{r10}" (d),
        \\        : .{ .rcx = true, .r11 = true, .memory = true });
        \\}
        \\fn collect(pid: i32, out: *i32, flags: u32, usage: usize) usize {
        \\    return invoke(61, @as(u32, @bitCast(pid)), @intFromPtr(out), flags, usage);
        \\}
        \\fn decode(rc: usize) u16 {
        \\    const x: i64 = @bitCast(rc);
        \\    return @intCast(if (x > -4096 and x < 0) -x else 0);
        \\}
        \\fn reset(p: *i32) void { p.* = 17; }
        \\fn ignore(_: *i32) void {}
        \\fn fake(_: i32, _: *i32, _: u32, _: usize) usize { return 1; }
        \\export fn start() u8 {
        \\    var status: i32 = undefined;
        \\    switch (decode(collect(-1, &status, 0, 0))) {
        \\        0 => { return @truncate(@as(u32, @bitCast(status))); },
        \\        else => return 9,
        \\    }
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 9 });
    for ([_][2][]const u8{
        .{ "&status, 0", "&status, 1" },
        .{ "0 =>", "4 =>" },
        .{ "0 => { return @truncate(@as(u32, @bitCast(status))); },\n        else => return 9", "0 => return 9, else => return @truncate(@as(u32, @bitCast(status)))" },
        .{ "switch (decode(collect(-1, &status, 0, 0)))", "ignore(&status); switch (decode(0))" },
        .{ "return @truncate", "reset(&status); return @truncate" },
        .{ "return @truncate", "ignore(&status); return @truncate" },
        .{ "return @truncate", "const p = &status; p.* = 17; return @truncate" },
        .{ "return @truncate", "if (@intFromPtr(&status) == 1) return 3; return @truncate" },
        .{ "return @truncate", "const p = &status; p.* = undefined; return @truncate" },
        .{ "return @truncate", "status = undefined; return @truncate" },
        .{ "decode(collect(", "decode(fake(" },
        .{ "invoke(61", "invoke(39" },
        .{ "flags, usage", "flags | 1, usage" },
        .{ "x < 0", "x < -1" },
        .{ "x > -4096", "x > -4095" },
        .{ "x < 0", "x < 0 and x != -123" },
        .{ "{rdi}\" (a), [second] \"{rsi}\" (b)", "{rdi}\" (b), [second] \"{rsi}\" (a)" },
    }) |edit| {
        const changed = try std.mem.replaceOwned(u8, testing.allocator, source ++ "\x00", edit[0], edit[1]);
        defer testing.allocator.free(changed);
        const input = changed[0 .. changed.len - 1 :0];
        try testing.expectError(error.Uninitialized, s.begin(input, "start"));
        var clean = Session.init(testing.allocator);
        defer clean.deinit();
        try testing.expectError(error.Uninitialized, clean.begin(input, "start"));
    }
    // Each successful revision changes one body, even after failed edits.
    for ([_][2][]const u8{
        .{ "x > -4096", "x >= -4095" },
        .{ "@bitCast(status))", "@bitCast(status)) >> 8" },
        .{ "x < 0", "x <= -1" },
    }) |edit| {
        const changed = try std.mem.replaceOwned(u8, testing.allocator, source ++ "\x00", edit[0], edit[1]);
        defer testing.allocator.free(changed);
        try s.begin(changed[0 .. changed.len - 1 :0], "start");
        try testing.expectEqual(3, s.state.building.reused);
        s.cancel();
    }
    // Exercise the kernel write, not just ECHILD. Linux x86_64 fork is 57.
    const child = try std.mem.replaceOwned(u8, testing.allocator, source ++ "\x00", "var status:", "if (invoke(57, 0, 0, 0, 0) == 0) return 37; var status:");
    defer testing.allocator.free(child);
    const shifted = try std.mem.replaceOwned(u8, testing.allocator, child, "@bitCast(status))", "@bitCast(status)) >> 8");
    defer testing.allocator.free(shifted);
    const success = try s.compile(shifted[0 .. shifted.len - 1 :0], "start");
    defer testing.allocator.free(success);
    if (tests.native) try tests.execute(success, .{ .exited = 37 });
}

test "asm xgetbv reads XCR0 only with the declared index and clobbers" {
    const source =
        \\export fn read() u32 {
        \\    return asm volatile (
        \\        \\ xor %%ecx, %%ecx
        \\        \\ xgetbv
        \\        : [_] "={eax}" (-> u32),
        \\        :
        \\        : .{ .edx = true, .ecx = true });
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_][2][]const u8{ .{ "xor", "or" }, .{ "xgetbv", "xgetbv; nop" }, .{ "={eax}", "={edx}" }, .{ ".edx = true, ", "" }, .{ "u32", "u64" } }) |edit| {
        const bad = try std.mem.replaceOwned(u8, testing.allocator, source ++ "\x00", edit[0], edit[1]);
        defer testing.allocator.free(bad);
        _ = try s.request("root.zig", null);
        try testing.expectError(error.UnsupportedAssembly, s.supply(bad[0 .. bad.len - 1 :0]));
    }
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(source));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    try testing.expectError(error.UnsupportedExecution, f.execute(&.{}, &.{}, scratch, 10));
    // XGETBV faults on hosts without OSXSAVE. Check the encoding without running it.
    const code = try x86.emit(arena.allocator(), f);
    try testing.expectEqual(1, std.mem.count(u8, code.bytes, "\x31\xc9\x0f\x01\xd0"));
}

test "asm cpuid selects inputs and assigns all four outputs by constraint" {
    const source =
        \\export fn query(out: *[4]u32, leaf: u32, sub: u32, live: u32) void {
        \\    var a: u32 = undefined;
        \\    var b: u32 = undefined;
        \\    var c: u32 = undefined;
        \\    var d: u32 = undefined;
        \\    asm volatile ("cpuid"
        \\        : [_] "={edx}" (d), [_] "={ebx}" (b), [_] "={eax}" (a), [_] "={ecx}" (c),
        \\        : [_] "{ecx}" (sub), [_] "{eax}" (leaf),
        \\    );
        \\    out.* = .{ a, b, c, d +% live };
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_][2][]const u8{ .{ "={ebx}", "={eax}" }, .{ "{ecx}\" (sub)", "{eax}\" (sub)" }, .{ "cpuid", "nop" }, .{ "sub: u32", "sub: u16" } }) |edit| {
        const bad = try std.mem.replaceOwned(u8, testing.allocator, source ++ "\x00", edit[0], edit[1]);
        defer testing.allocator.free(bad);
        _ = try s.request("root.zig", null);
        try testing.expectError(error.UnsupportedAssembly, s.supply(bad[0 .. bad.len - 1 :0]));
    }
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(source));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    try testing.expectError(error.UnsupportedExecution, f.execute(&.{ 0, 1, 2, 3 }, &.{}, scratch, 10));
    if (!tests.native) return;
    const code = try x86.emit(arena.allocator(), f);
    try testing.expectEqual(0, code.rel32.len);
    const at = std.mem.find(u8, code.bytes, "\x0f\xa2") orelse return error.MissingCpuid;
    // Echo EAX and ECX and supply deterministic EBX and EDX instead of host features.
    const probe = "\xbb\x12\x34\x56\x78\xba\xab\xcd\xef\xff";
    const page = try std.posix.mmap(null, code.bytes.len - 2 + probe.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(page);
    @memcpy(page[0..at], code.bytes[0..at]);
    @memcpy(page[at..][0..probe.len], probe);
    @memcpy(page[at + probe.len ..], code.bytes[at + 2 ..]);
    try std.process.protectMemory(page, .{ .read = true, .execute = true });
    const run: *const fn (*[4]u32, u32, u32, u32) callconv(.c) void = @ptrCast(page.ptr);
    var out: [4]u32 = undefined;
    run(&out, 0xabcdef12, 0x98765432, 5);
    try testing.expectEqualSlices(u32, &.{ 0xabcdef12, 0x78563412, 0x98765432, 0xffefcdb0 }, &out);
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
