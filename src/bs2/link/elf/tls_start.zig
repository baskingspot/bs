//! Linux x86_64 variant II TLS. Fall through to Startup with the kernel stack intact.

const std = @import("std");
const Io = std.Io;
const testing = std.testing;
const builtin = @import("builtin");

pub const fail = "\xbf\x01\x00\x00\x00" ++ // mov edi, 1
    "\xb8\x3c\x00\x00\x00\x0f\x05"; // exit(1)
const code = "\x48\xbe........" ++ // movabs rsi, template
    "\x48\xbf........" ++ // movabs rdi, block
    "\x48\xb9........" ++ // movabs rcx, filesz
    "\xf3\xa4" ++ // rep movsb (DF is clear at process entry)
    "\x48\xbe........" ++ install; // movabs rsi, tp
const install = "\x48\x89\x36" ++ // mov [rsi], rsi
    "\xbf\x02\x10\x00\x00" ++ // mov edi, ARCH_SET_FS
    "\xb8\x9e\x00\x00\x00\x0f\x05" ++ // arch_prctl
    "\x48\x85\xc0\x74" ++ .{fail.len} ++ fail; // test rax, rax; jz Startup

pub const len: usize = code.len;

pub const pie_len = 3 * 7 + 5 + 2 + install.len;

pub fn relative(w: *Io.Writer, opcode: *const [3]u8, dest: usize) !void {
    try w.writeAll(opcode);
    try w.writeInt(i32, @as(i32, @intCast(dest)) - @as(i32, @intCast(w.end + 4)), .little);
}

pub fn writePie(w: *Io.Writer, template: usize, filesz: usize, block: usize, tp: usize) !void {
    try relative(w, "\x48\x8d\x35", template); // lea rsi, [rip + template]
    try relative(w, "\x48\x8d\x3d", block); // lea rdi, [rip + block]
    try w.writeByte(0xb9); // mov ecx, filesz
    try w.writeInt(u32, @intCast(filesz), .little);
    try w.writeAll("\xf3\xa4"); // rep movsb
    try relative(w, "\x48\x8d\x35", tp);
    try w.writeAll(install);
}

/// The linker reserves a separate zero-filled block through tp + 8.
/// Only the initialized bytes come from the template, never its file padding.
pub fn write(out: []u8, template: u64, filesz: u64, block: u64, tp: u64) void {
    @memcpy(out[0..len], code);
    std.mem.writeInt(u64, out[2..10], template, .little);
    std.mem.writeInt(u64, out[12..20], block, .little);
    std.mem.writeInt(u64, out[22..30], filesz, .little);
    std.mem.writeInt(u64, out[34..42], tp, .little);
}

test "Linux child reports the block through FS:0 and reads argv from the initial stack" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const Elf = std.elf.Elf64;
    const base = 0x1_0040_0000;
    const block = base + 8192;
    const tp = block + 32;
    const text = @sizeOf(Elf.Ehdr) + 2 * @sizeOf(Elf.Phdr);
    const probe = "\x64\x48\x8b\x34\x25\x00\x00\x00\x00" ++ // mov rsi, fs:[0]
        "\x48\x83\xee\x20" ++ // sub rsi, 32
        "\xba\x28\x00\x00\x00" ++ // mov edx, 40
        "\xbf\x01\x00\x00\x00\x89\xf8\x0f\x05" ++ // write(1, block, 40)
        "\x48\x8b\x44\x24\x10\x0f\xb6\x38" ++ // edi = argv[1][0]
        "\x03\x3c\x24" ++ // add edi, argc
        "\xb8\x3c\x00\x00\x00\x0f\x05"; // exit
    const payload = "Zig!?";
    const source = text + len + probe.len;
    var image: [source + payload.len + 1]u8 = undefined;
    var w = Io.Writer.fixed(&image);
    try w.writeStruct(std.mem.zeroInit(Elf.Ehdr, .{
        .ident = std.elf.Ident{ .class = .@"64", .data = .@"2LSB", .version = 1, .osabi = .NONE, .abiversion = 0 },
        .type = std.elf.ET.EXEC,
        .machine = std.elf.EM.X86_64,
        .version = 1,
        .entry = base + text,
        .phoff = @sizeOf(Elf.Ehdr),
        .flags = std.elf.EhdrFlags{ .int = 0 },
        .ehsize = @sizeOf(Elf.Ehdr),
        .phentsize = @sizeOf(Elf.Phdr),
        .phnum = 2,
    }), .little);
    try w.writeStruct(std.mem.zeroInit(Elf.Phdr, .{
        .type = std.elf.PT.LOAD,
        .flags = std.elf.PF{ .R = true, .X = true },
        .vaddr = base,
        .filesz = image.len,
        .memsz = image.len,
        .@"align" = 4096,
    }), .little);
    try w.writeStruct(std.mem.zeroInit(Elf.Phdr, .{
        .type = std.elf.PT.LOAD,
        .flags = std.elf.PF{ .R = true, .W = true },
        .vaddr = block,
        .memsz = 40,
        .@"align" = 4096,
    }), .little);
    @memcpy(image[text + len .. source], probe);
    @memcpy(image[source..], payload ++ "\xff"); // expose even a one-byte overcopy
    for ([_]usize{ 0, payload.len }) |n| {
        write(image[text..][0..len], base + source, n, block, tp);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "app", .data = &image, .flags = .{ .permissions = .executable_file } });
        const result = try std.process.run(testing.allocator, testing.io, .{ .argv = &.{ "./app", "A" }, .cwd = .{ .dir = tmp.dir } });
        defer testing.allocator.free(result.stdout);
        defer testing.allocator.free(result.stderr);
        try testing.expectEqual(std.process.Child.Term{ .exited = 'A' + 2 }, result.term);
        var expected: [40]u8 = @splat(0);
        @memcpy(expected[0..n], payload[0..n]);
        std.mem.writeInt(u64, expected[32..], tp, .little);
        try testing.expectEqualSlices(u8, &expected, result.stdout);
    }
}
