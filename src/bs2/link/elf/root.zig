//! Static x86_64 Linux image. Separate RX, R and RW pages, BSS last.

const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const Elf = std.elf.Elf64;
const Io = std.Io;
const Writer = Io.Writer;
const Allocator = std.mem.Allocator;
const testing = std.testing;
const builtin = @import("builtin");

const Atom = @import("atom").Atom;
const Data = @import("atom").Data;
const TextReloc = @import("atom").TextReloc;
const Dwarf = @import("dwarf").Dwarf;
const Frames = @import("dwarf").Frames;

const tls_start = @import("tls_start.zig");

pub const Startup = struct {
    result: enum { status, error_void, error_status },
    pie: bool = false,
    /// Pass Args.Vector (RDI, RSI) and Environ.PosixBlock.slice (RDX, RCX).
    /// Both slices borrow Linux's initial stack until process exit.
    args: bool,
    /// Writable pointer cell, only when reached by this executable.
    auxv: ?[]const u8 = null,

    pub const plain: Startup = .{ .result = .status, .args = false };
    pub const with_args: Startup = .{ .result = .status, .args = true };

    const vectors = "\x48\x8d\x7c\x24\x08\x48\x8b\x34\x24" ++ // lea 8(%rsp),%rdi; mov (%rsp),%rsi
        "\x48\x8d\x54\xf7\x08" ++ count_env; // lea 8(%rdi,%rsi,8),%rdx (skip argv's null)
    const count_env = "\x31\xc9" ++ // xor %ecx,%ecx
        "\x48\x83\x3c\xca\x00\x74\x05" ++ // cmpq $0,(%rdx,%rcx,8); je done
        "\x48\xff\xc1\xeb\xf4"; // inc %rcx; jmp cmpq

    const save_auxv = "\x48\x8d\x44\xca\x08" ++ // lea 8(%rdx,%rcx,8),%rax (past envp's null)
        "\x48\x89\x05\x00\x00\x00\x00"; // mov %rax,disp32(%rip)

    // After borrowing the kernel vectors, build std.lang.StackTrace below
    // them. 32 undefined addresses, one padding word and the three header
    // words keep RSP aligned for the call. test_start.s reuses this frame.
    const trace = "\x48\x81\xec\x08\x01\x00\x00" ++ // sub $264,%rsp
        "\x48\x89\xe0" ++ // mov %rsp,%rax
        "\x6a\x20\x50\x6a\x00" ++ // push $32; push %rax; push $0
        "\x49\x89\xe7"; // mov %rsp,%r15

    pub fn callOffset(mode: Startup) u32 {
        if (mode.auxv != null) return vectors.len + save_auxv.len + trace.len + 1;
        return if (mode.args) vectors.len + trace.len + 1 else trace.len + 1;
    }

    pub fn bytes(mode: Startup) []const u8 {
        const exit = "\xb8\x3c\x00\x00\x00\x0f\x05";
        if (mode.auxv != null) return mode.encode(vectors ++ save_auxv, exit);
        return if (mode.args) mode.encode(vectors, exit) else mode.encode("", exit);
    }

    /// The CRT owns TLS, constructors and exit. Return to it with a C int
    /// after restoring the registers borrowed by the trace and test runner.
    pub fn cMain(mode: Startup, file: []const u8, entry: []const u8, call: *[1]TextReloc) Atom {
        const save = "\x53\x41\x54\x41\x55\x41\x56\x41\x57"; // push rbx, r12..r15; align stack
        const args = "\x89\xf8\x48\x89\xf7\x89\xc6" ++ count_env; // argc, argv, envp -> argv, argc, envp, len
        const restore = "\x89\xf8" ++ // mov edi, eax (return status)
            "\x48\x81\xc4\x20\x01\x00\x00" ++ // discard 288-byte trace
            "\x41\x5f\x41\x5e\x41\x5d\x41\x5c\x5b\xc3";
        call[0] = .call(entry, save.len + @as(u32, if (mode.args) args.len else 0) + trace.len + 1);
        const code = if (mode.args) mode.encode(save ++ args, restore) else mode.encode(save, restore);
        return .{ .name = "main", .file = file, .line = 1, .code = code, .calls = call };
    }

    fn encode(mode: Startup, comptime prefix: []const u8, comptime exit: []const u8) []const u8 {
        const call = prefix ++ trace ++ "\xe8\x00\x00\x00\x00";
        return switch (mode.result) {
            .status => call ++ "\x0f\xb6\xf8" ++ exit, // movzbl %al, %edi
            // Every error, including the test runner's skip code, exits 1.
            .error_void => call ++ "\x31\xff\x84\xc0\x40\x0f\x95\xc7" ++ exit, // xor edi,edi; test al,al; setne dil
            // !u8 returns the status in AL and the successful payload in AH.
            .error_status => call ++ "\xbf\x01\x00\x00\x00\x84\xc0\x75\x03\x0f\xb6\xfc" ++ exit, // mov edi,1; test al,al; jnz +3; movzx edi,ah
        };
    }
};
const names = "\x00_start\x00.text\x00.symtab\x00.strtab\x00.debug_abbrev\x00.debug_info\x00.debug_line\x00";
const data_names = names ++ ".rodata\x00.data\x00.bss\x00";
const all_names = data_names ++ ".tdata\x00.tbss\x00";
const frame_names = all_names ++ ".eh_frame\x00.eh_frame_hdr\x00";
const pie_names = frame_names ++ ".dynamic\x00.dynstr\x00.dynsym\x00.hash\x00";
const Kind = enum {
    rodata,
    data,
    tdata,
    tbss,
    bss,

    fn of(d: Data) Kind {
        return switch (d.kind) {
            .rodata => .rodata,
            .data => if (d.is_tls) .tdata else .data,
            .bss => if (d.is_tls) .tbss else .bss,
        };
    }
};
const kinds = std.enums.values(Kind);
const Part = struct { alignment: usize = 0, index: u16 = 0, start: usize = 0, end: usize = 0 };

// All offsets are relative to the load base. Keep padding and bytes inside
// the same rel32 window, including NOBITS and the main thread's self word.
fn reserve(cursor: *usize, base: usize, alignment: usize, size: usize) !usize {
    const padding = (0 -% (base +% cursor.*)) & (alignment - 1);
    const limit = std.math.maxInt(i32);
    if (cursor.* > limit or padding > limit - cursor.* or size > limit - cursor.* - padding) return error.ImageTooLarge;
    const at = cursor.* + padding;
    cursor.* = at + size;
    return at;
}

fn tpoff(symbol: usize, addend: u32, span: usize) !i32 {
    return std.math.cast(i32, @as(i128, symbol) + addend - span) orelse error.ImageTooLarge;
}

pub fn link(gpa: Allocator, atoms: []const Atom, entry: []const u8) ![]u8 {
    return linkWithData(gpa, atoms, &.{}, entry);
}

/// The caller owns the returned image. All inputs remain borrowed and symbolic.
pub fn linkWithData(gpa: Allocator, atoms: []const Atom, data: []const Data, entry: []const u8) ![]u8 {
    return linkExecutable(gpa, atoms, data, entry, .plain);
}

const descriptor = "std:os/linux/tls.zig:area_desc";
const protect = "\xba\x01\x00\x00\x00" ++ // mov edx, PROT_READ
    "\xb8\x0a\x00\x00\x00\x0f\x05" ++ // mprotect
    "\x85\xc0\x74" ++ .{tls_start.fail.len} ++ tls_start.fail;

// An absent weak address is absolute even in PIE. Replace lea reg,[rip+disp32]
// with the equally long mov reg,imm32, moving REX.R to REX.B.
fn weakAddress(code: []u8, ref: TextReloc, value: i64) !void {
    if (ref.offset < 3 or ref.trailing != 0 or ref.kind == .call) return error.UnsupportedRelocation;
    const op = code[ref.offset - 3 ..][0..7];
    if (op[0] & 0xfb != 0x48 or op[1] != 0x8d or op[2] & 0xc7 != 5) return error.UnsupportedRelocation;
    op[0] = 0x48 | ((op[0] & 4) >> 2);
    op[1] = 0xc7;
    op[2] = 0xc0 | ((op[2] >> 3) & 7);
    std.mem.writeInt(i32, op[3..7], std.math.cast(i32, value) orelse return error.UnsupportedRelocation, .little);
}

pub fn linkExecutable(gpa: Allocator, atoms: []const Atom, data: []const Data, entry: []const u8, startup: Startup) ![]u8 {
    const start = startup.bytes();
    var slots: usize = 0;
    var seal = false;
    var parts: std.enums.EnumArray(Kind, Part) = .initFill(.{});
    for (data) |d| {
        try d.validate();
        if (startup.pie) {
            // Linux can place a static ET_DYN at any page boundary.
            if (d.alignment > 4096) return error.UnsupportedAlignment;
            if (std.mem.eql(u8, d.name, descriptor)) slots += 1;
            for (d.pointers) |p| {
                if (p.encoding == .pc32) continue;
                slots += 1;
                if (d.kind == .rodata) seal = true;
            }
        }
        if (d.alignment > std.math.maxInt(i32)) return error.ImageTooLarge;
        const part = parts.getPtr(Kind.of(d));
        part.alignment = @max(part.alignment, d.alignment);
    }
    const ro = parts.getPtr(.rodata);
    const rw = parts.getPtr(.data);
    const bss = parts.getPtr(.bss);
    const tdata = parts.getPtr(.tdata);
    const tbss = parts.getPtr(.tbss);
    const tls = tdata.alignment != 0 or tbss.alignment != 0;
    const tls_align = @max(8, tdata.alignment, tbss.alignment);
    // PT_TLS needs congruent file and virtual addresses even above 4 MiB.
    const base: u32 = if (startup.pie) 0 else @intCast(@max(0x400000, tls_align));
    const writable = rw.alignment != 0 or bss.alignment != 0 or tls;
    const frames = Frames.count(atoms);
    var phnum: u16 = 3; // PHDR, RX LOAD and GNU_STACK
    if (frames != 0) phnum += 1;
    if (ro.alignment != 0) phnum += 1;
    if (writable) phnum += 1;
    if (tls) phnum += 1;
    if (startup.pie) phnum += 1;
    const phsize = @as(usize, phnum) * @sizeOf(Elf.Phdr);
    // ET_DYN alone also describes shared libraries. Mark the executable for
    // ELF tools without an interpreter or dependencies. ldd and ldd -r
    // read the string and symbol tables even with no dynamic references.
    const dynstr = @sizeOf(Elf.Ehdr) + phsize;
    const dynsym = dynstr + 8;
    const hash = dynsym + @sizeOf(Elf.Sym);
    const dynamic = hash + 4 * @sizeOf(u32);
    const pie_tags = [_]std.elf.Elf64_Dyn{
        .{ .d_tag = std.elf.DT_STRTAB, .d_val = dynstr },
        .{ .d_tag = std.elf.DT_STRSZ, .d_val = 1 },
        .{ .d_tag = std.elf.DT_SYMTAB, .d_val = dynsym },
        .{ .d_tag = std.elf.DT_SYMENT, .d_val = @sizeOf(Elf.Sym) },
        .{ .d_tag = std.elf.DT_HASH, .d_val = hash },
        .{ .d_tag = std.elf.DT_FLAGS_1, .d_val = std.elf.DF_1_PIE },
        .{ .d_tag = std.elf.DT_NULL, .d_val = 0 },
    };
    const text = if (startup.pie) dynamic + @sizeOf(@TypeOf(pie_tags)) else dynstr;
    const tls_size: usize = if (!tls) 0 else if (startup.pie) tls_start.pie_len else tls_start.len;
    const fixups = if (slots == 0) 0 else 7 + slots * 7;
    const prefix = fixups + tls_size + @as(usize, if (seal) 7 + 5 + protect.len else 0);
    const first = text + prefix + start.len;
    const table_names: []const u8 = if (startup.pie) pie_names else if (frames != 0) frame_names else if (tls) all_names else if (data.len == 0) names else data_names;
    // Only the image escapes this call. Keep small symbol and file indexes
    // on the stack and return larger tables to the caller's allocator.
    var buffer: [2048]u8 = undefined;
    var backing = std.heap.BufferFirstAllocator.init(&buffer, gpa);
    const scratch = backing.allocator();
    // Bound the whole loaded range so every difference fits a signed rel32.
    const Location = struct { start: i32, size: u32, is_tls: bool = false };
    var offsets: std.StringHashMapUnmanaged(Location) = .empty;
    defer offsets.deinit(scratch);
    try offsets.ensureTotalCapacity(scratch, @intCast(atoms.len + data.len));
    var dwarf: Dwarf = .empty;
    defer dwarf.deinit(scratch);
    var entry_file: ?[]const u8 = null;
    var end: usize = first;
    var strings: usize = table_names.len;
    var shadowed: usize = 0;
    for (atoms) |atom| {
        try atom.validate();
        if (startup.pie and (atom.alignment orelse 1) > 4096) return error.UnsupportedAlignment;
        end = try atom.place(base + end, base + std.math.maxInt(i32)) - base;
        const aliases = atom.aliases orelse &.{};
        for (0..aliases.len + 1) |i| {
            const name = if (i == 0) atom.name else aliases[i - 1].name;
            if (name.len >= std.math.maxInt(u32) - strings) return error.ImageTooLarge;
            const slot = try offsets.getOrPut(scratch, name);
            if (slot.found_existing or std.mem.eql(u8, name, "_start")) return error.DuplicateSymbol;
            slot.value_ptr.* = .{ .start = @intCast(end), .size = @intCast(atom.code.len) };
            if (std.mem.eql(u8, name, entry)) entry_file = atom.file;
            if (atom.weak != .shadowed) strings += name.len + 1;
        }
        try dwarf.addFiles(scratch, atom);
        end += atom.code.len;
        if (atom.weak == .shadowed) shadowed += 1;
    }
    var sections: u16 = 7;
    const dynstr_index = sections;
    if (startup.pie) sections += 4;
    var loaded = end;
    const frame = if (frames == 0) end else try reserve(&loaded, base, 8, Frames.cie.len + frames * Frames.stride + 4);
    const header = loaded;
    if (frames != 0) {
        sections += 2;
        _ = try reserve(&loaded, base, 4, 12 + frames * 8);
    }
    const rx_end = loaded;
    var file_end = rx_end;
    var writable_at: usize = 0;
    var template: usize = 0;
    // strip reconstructs PT_LOAD from sections. The initial thread's copy
    // and self pointer need ordinary zero-fill storage beyond the template.
    if (tls and bss.alignment == 0) bss.alignment = tls_align;
    for (kinds) |kind| {
        const part = parts.getPtr(kind);
        if (part.alignment == 0) continue;
        part.index = sections;
        sections += 1;
        const first_tls = kind == .tdata or (kind == .tbss and tdata.index == 0);
        const alignment = if (first_tls) tls_align else part.alignment;
        part.start = try reserve(&loaded, base, if (writable_at == 0) @max(4096, alignment) else alignment, 0);
        if (kind != .rodata and writable_at == 0) writable_at = part.start;
        if (first_tls) template = part.start;
        for (data) |d| {
            if (Kind.of(d) != kind) continue;
            const at = try reserve(&loaded, base, d.alignment, d.size());
            for (0..d.aliases.len + 1) |i| {
                const key = if (i == 0) d.name else d.aliases[i - 1];
                const symbol = if (i == 0) d.symbol() else key;
                if (symbol.len >= std.math.maxInt(u32) - strings) return error.ImageTooLarge;
                const slot = try offsets.getOrPut(scratch, key);
                if (slot.found_existing or std.mem.eql(u8, key, "_start")) return error.DuplicateSymbol;
                slot.value_ptr.* = .{ .start = @intCast(at), .size = @intCast(d.size()), .is_tls = d.is_tls };
                strings += symbol.len + 1;
            }
        }
        part.end = loaded;
        if (kind != .bss and kind != .tbss) file_end = loaded;
    }
    const filesz = tdata.end - tdata.start;
    const memsz = @max(tdata.end, tbss.end) - template;
    const span = std.mem.alignForward(usize, memsz, tls_align);
    const block = if (tls) try reserve(&loaded, base, tls_align, span + 8) else 0;
    if (tls) bss.end = loaded;
    const entry_offset = (offsets.get(entry) orelse return error.MissingSymbol).start;
    const cu_name = entry_file orelse return error.WrongSymbolKind;
    const low = base + @as(usize, @intCast(offsets.get(atoms[0].name).?.start));
    try dwarf.measure(atoms, cu_name, low);
    const shoff = std.mem.alignForward(usize, file_end, 8);
    const sym = shoff + sections * @sizeOf(Elf.Shdr);
    const str = sym + (offsets.count() - shadowed + 2) * @sizeOf(Elf.Sym);
    const abbrev = str + strings;
    const info = abbrev + Dwarf.cu_abbrev.len;
    const line = info + dwarf.info_size;

    const image = try gpa.alloc(u8, line + dwarf.line_size);
    errdefer gpa.free(image);
    var w = Writer.fixed(image);
    try w.writeStruct(Elf.Ehdr{
        .ident = .{ .class = .@"64", .data = .@"2LSB", .version = 1, .osabi = .NONE, .abiversion = 0 },
        .type = if (startup.pie) .DYN else .EXEC,
        .machine = .X86_64,
        .version = 1,
        .entry = base + text,
        .phoff = @sizeOf(Elf.Ehdr),
        .shoff = shoff,
        .flags = .{ .int = 0 },
        .ehsize = @sizeOf(Elf.Ehdr),
        .phentsize = @sizeOf(Elf.Phdr),
        .phnum = phnum,
        .shentsize = @sizeOf(Elf.Shdr),
        .shnum = sections,
        .shstrndx = 3, // Share .strtab between section and symbol names.
    }, .little);
    // Static dl_iterate_phdr computes the load bias as AT_PHDR - p_vaddr.
    // The table precedes every LOAD and lives in the first one's mapping.
    try w.writeStruct(Elf.Phdr{
        .type = .PHDR,
        .flags = .{ .R = true },
        .offset = @sizeOf(Elf.Ehdr),
        .vaddr = base + @sizeOf(Elf.Ehdr),
        .paddr = base + @sizeOf(Elf.Ehdr),
        .filesz = phsize,
        .memsz = phsize,
        .@"align" = @alignOf(Elf.Phdr),
    }, .little);
    try w.writeStruct(Elf.Phdr{
        .type = .LOAD,
        .flags = .{ .R = true, .X = true },
        .offset = 0,
        .vaddr = base,
        .paddr = base,
        .filesz = rx_end,
        .memsz = rx_end,
        .@"align" = 4096,
    }, .little);
    if (ro.index != 0) try w.writeStruct(Elf.Phdr{
        .type = .LOAD,
        .flags = .{ .R = true, .W = seal },
        .offset = ro.start,
        .vaddr = base + ro.start,
        .paddr = base + ro.start,
        .filesz = ro.end - ro.start,
        .memsz = ro.end - ro.start,
        .@"align" = 4096,
    }, .little);
    if (writable) {
        const at = writable_at;
        try w.writeStruct(Elf.Phdr{
            .type = .LOAD,
            .flags = .{ .R = true, .W = true },
            .offset = at,
            .vaddr = base + at,
            .paddr = base + at,
            .filesz = file_end -| at,
            .memsz = loaded - at,
            .@"align" = 4096,
        }, .little);
    }
    if (startup.pie) try w.writeStruct(Elf.Phdr{
        .type = .DYNAMIC,
        .flags = .{ .R = true },
        .offset = dynamic,
        .vaddr = dynamic,
        .paddr = dynamic,
        .filesz = text - dynamic,
        .memsz = text - dynamic,
        .@"align" = 8,
    }, .little);
    if (tls) try w.writeStruct(Elf.Phdr{
        .type = .TLS,
        .flags = .{ .R = true },
        .offset = template,
        .vaddr = base + template,
        .paddr = base + template,
        .filesz = filesz,
        .memsz = memsz,
        .@"align" = tls_align,
    }, .little);
    if (frames != 0) try w.writeStruct(Elf.Phdr{
        .type = std.elf.PT.GNU_EH_FRAME,
        .flags = .{ .R = true },
        .offset = header,
        .vaddr = base + header,
        .paddr = base + header,
        .filesz = rx_end - header,
        .memsz = rx_end - header,
        .@"align" = 4,
    }, .little);
    try w.writeStruct(std.mem.zeroInit(Elf.Phdr, .{
        .type = std.elf.PT.GNU_STACK,
        .flags = std.elf.PF{ .R = true, .W = true },
        .@"align" = 16,
    }), .little);

    if (startup.pie) {
        try w.splatByteAll(0, hash - dynstr); // Empty string and null symbol.
        // SysV hash: one empty bucket and one chain for STN_UNDEF.
        for ([_]u32{ 1, 1, 0, 0 }) |word| try w.writeInt(u32, word, .little);
        for (pie_tags) |tag| try w.writeStruct(tag, .little);
    }

    // One RIP-relative add per absolute pointer. Fill the reserved instructions
    // alongside their data below, before TLS copies the relocated template.
    var relocate = Writer.fixed(image[0 .. text + fixups]);
    relocate.end = text;
    if (slots != 0) try tls_start.relative(&relocate, "\x48\x8d\x05", 0); // lea rax, [image]
    w.end += fixups;
    if (seal) {
        try tls_start.relative(&w, "\x48\x8d\x3d", ro.start);
        try w.writeByte(0xbe); // mov esi, length
        try w.writeInt(u32, @intCast(ro.end - ro.start), .little);
        try w.writeAll(protect);
    }
    if (tls) {
        if (startup.pie) {
            try tls_start.writePie(&w, template, filesz, block, block + span);
        } else tls_start.write(try w.writableSlice(tls_size), base + template, filesz, base + block, base + block + span);
    }
    assert(w.end == text + prefix);
    try w.writeAll(start);
    if (startup.auxv) |symbol| {
        const dest = offsets.get(symbol) orelse return error.MissingSymbol;
        if (writable_at == 0 or dest.start < writable_at or dest.is_tls or dest.size != 8) return error.WrongSymbolKind;
        const next = text + prefix + Startup.vectors.len + Startup.save_auxv.len;
        std.mem.writeInt(i32, image[next - 4 ..][0..4], dest.start - @as(i32, @intCast(next)), .little);
    }
    const displacement = text + prefix + startup.callOffset();
    std.mem.writeInt(i32, image[displacement..][0..4], entry_offset - @as(i32, @intCast(displacement + 4)), .little);
    for (atoms) |atom| {
        const at: usize = @intCast(offsets.get(atom.name).?.start);
        try w.splatByteAll(0xcc, at - w.end);
        try w.writeAll(atom.code);
        for (atom.calls) |ref| {
            const field = image[at + ref.offset ..];
            if (startup.pie and ref.absolute()) return error.UnsupportedRelocation;
            const address: i64 = if (offsets.get(ref.target)) |dest| addr: {
                if (dest.is_tls != (ref.kind == .tpoff32)) return error.WrongSymbolKind;
                if (!ref.absolute() and (dest.start < end) != ref.targetsCode()) return error.WrongSymbolKind;
                if (ref.target_offset >= dest.size) return error.InvalidCall;
                if (dest.is_tls) break :addr try tpoff(@as(usize, @intCast(dest.start)) - template, ref.target_offset, span);
                break :addr base + @as(i64, dest.start) + ref.target_offset;
            } else weak: {
                const value = ref.weak_addend orelse return error.MissingSymbol;
                if (!startup.pie) break :weak value;
                try weakAddress(image[at..][0..atom.code.len], ref, value);
                continue;
            };
            switch (ref.kind) {
                .call, .code_address, .data => {
                    const next: i64 = @intCast(base + at + ref.offset + 4 + ref.trailing);
                    std.mem.writeInt(i32, field[0..4], std.math.cast(i32, @as(i128, address) - next) orelse return error.ImageTooLarge, .little);
                },
                .abs32s, .tpoff32 => std.mem.writeInt(i32, field[0..4], std.math.cast(i32, address) orelse return error.ImageTooLarge, .little),
                .abs64 => std.mem.writeInt(i64, field[0..8], address, .little),
            }
        }
    }
    if (frames != 0) {
        try w.splatByteAll(0, frame - w.end);
        try w.writeAll(Frames.cie);
        var index = Writer.fixed(image[header..rx_end]);
        // Version 1, PC-relative frame pointer, u32 count, data-relative pairs.
        try index.writeAll("\x01\x1b\x03\x3b");
        try index.writeInt(i32, -@as(i32, @intCast(header + 4 - frame)), .little);
        try index.writeInt(u32, @intCast(frames), .little);
        for (atoms) |atom| {
            if (atom.undefined_rip == null) continue;
            const pc = offsets.get(atom.name).?.start;
            try index.writeInt(i32, pc - @as(i32, @intCast(header)), .little);
            try index.writeInt(i32, -@as(i32, @intCast(header - w.end)), .little);
            try Frames.write(&w, w.end - frame, pc - @as(i32, @intCast(w.end + Frames.pc_offset)), atom);
        }
        try w.writeInt(u32, 0, .little);
        assert(w.end == header);
        assert(index.end == rx_end - header);
        w.end = rx_end;
    }
    for ([_]Kind{ .rodata, .data, .tdata }) |kind| for (data) |d| {
        if (Kind.of(d) != kind) continue;
        const at: usize = @intCast(offsets.get(d.name).?.start);
        try w.splatByteAll(0, at - w.end);
        // Our entry stub installs FS instead of running std.start. Supply
        // initStatic's process-wide descriptor for subsequent prepareArea
        // calls from Thread.spawn, using the same PT_TLS as the initial TP.
        if (std.mem.eql(u8, d.name, descriptor)) {
            if (kind != .data or d.bytes.len != 9 * 8 or d.pointers.len != 0) return error.InvalidAtom;
            // Variant II: block, self pointer, ZigTcb, then two DTV words.
            try w.writeInt(u64, span + 32, .little);
            try w.writeInt(u64, tls_align, .little);
            try w.writeInt(u64, span + 16, .little);
            try w.writeInt(u64, span, .little);
            if (startup.pie) try tls_start.relative(&relocate, "\x48\x01\x05", w.end);
            try w.writeInt(u64, base + template, .little);
            try w.writeInt(u64, filesz, .little);
            try w.writeInt(u64, 0, .little);
            try w.writeInt(u64, memsz, .little);
            try w.writeInt(u64, 0, .little); // GDT entry, unused on x86_64
            continue;
        }
        try w.writeAll(d.bytes);
        for (d.pointers) |p| {
            const dest = offsets.get(p.target) orelse {
                if (p.encoding != .abs64) return error.MissingSymbol;
                if (startup.pie) try relocate.splatByteAll(0x90, 7); // unresolved weak: no bias
                std.mem.writeInt(i64, image[at + p.offset ..][0..8], p.weak_addend orelse return error.MissingSymbol, .little);
                continue;
            };
            if (dest.is_tls) return error.WrongSymbolKind;
            if (p.encoding == .pc32) {
                if (dest.start >= end) return error.WrongSymbolKind;
                const place: i64 = @intCast(at + p.offset);
                const delta = @as(i64, dest.start) + p.target_offset - place;
                std.mem.writeInt(i32, image[at + p.offset ..][0..4], std.math.cast(i32, delta) orelse return error.InvalidAtom, .little);
                continue;
            }
            if (p.encoding == .callback64 and dest.start >= end) return error.WrongSymbolKind;
            if (p.target_offset > dest.size or (p.target_offset == dest.size and dest.start < end)) return error.InvalidAtom;
            const address = base + @as(u64, @intCast(dest.start)) + p.target_offset;
            if (startup.pie) try tls_start.relative(&relocate, "\x48\x01\x05", at + p.offset);
            std.mem.writeInt(u64, image[at + p.offset ..][0..8], address, .little);
        }
    };
    assert(relocate.end == text + fixups);
    try w.splatByteAll(0, shoff - file_end);
    try w.splatByteAll(0, @sizeOf(Elf.Shdr));
    var code = section(".text", text, end);
    code.flags.shf = .{ .ALLOC = true, .EXECINSTR = true };
    code.addr = base + text;
    try w.writeStruct(code, .little);
    var symbols = section(".symtab", sym, str);
    symbols.type = .SYMTAB;
    symbols.link = 3;
    symbols.info = 1; // Only the null symbol is local.
    symbols.addralign = 8;
    symbols.entsize = @sizeOf(Elf.Sym);
    try w.writeStruct(symbols, .little);
    var table = section(".strtab", str, abbrev);
    table.type = .STRTAB;
    try w.writeStruct(table, .little);
    try w.writeStruct(section(".debug_abbrev", abbrev, info), .little);
    try w.writeStruct(section(".debug_info", info, line), .little);
    try w.writeStruct(section(".debug_line", line, image.len), .little);
    if (startup.pie) {
        var strings_section = section(".dynstr", dynstr, dynstr + 1);
        strings_section.type = .STRTAB;
        strings_section.flags.shf = .{ .ALLOC = true };
        strings_section.addr = dynstr;
        try w.writeStruct(strings_section, .little);
        var syms = section(".dynsym", dynsym, hash);
        syms.type = .DYNSYM;
        syms.link = dynstr_index;
        syms.info = 1;
        syms.flags.shf = .{ .ALLOC = true };
        syms.addr = dynsym;
        syms.addralign = 8;
        syms.entsize = @sizeOf(Elf.Sym);
        try w.writeStruct(syms, .little);
        var buckets = section(".hash", hash, dynamic);
        buckets.type = .HASH;
        buckets.link = dynstr_index + 1;
        buckets.flags.shf = .{ .ALLOC = true };
        buckets.addr = hash;
        buckets.addralign = 4;
        buckets.entsize = 4;
        try w.writeStruct(buckets, .little);
        var tags = section(".dynamic", dynamic, text);
        tags.type = .DYNAMIC;
        tags.link = dynstr_index;
        tags.flags.shf = .{ .ALLOC = true };
        tags.addr = dynamic;
        tags.addralign = 8;
        tags.entsize = @sizeOf(std.elf.Elf64_Dyn);
        try w.writeStruct(tags, .little);
    }
    if (frames != 0) {
        var eh = section(".eh_frame", frame, header);
        eh.type = std.elf.SHT.X86_64_UNWIND;
        eh.flags.shf = .{ .ALLOC = true };
        eh.addr = base + frame;
        eh.addralign = 8;
        try w.writeStruct(eh, .little);
        var hdr = section(".eh_frame_hdr", header, rx_end);
        hdr.flags.shf = .{ .ALLOC = true };
        hdr.addr = base + header;
        hdr.addralign = 4;
        try w.writeStruct(hdr, .little);
    }
    inline for (kinds) |kind| {
        const part = parts.get(kind);
        if (part.index != 0) {
            var sh = section("." ++ @tagName(kind), part.start, part.end);
            sh.flags.shf = .{ .ALLOC = true, .WRITE = kind != .rodata, .TLS = kind == .tdata or kind == .tbss };
            if (kind == .bss or kind == .tbss) sh.type = .NOBITS;
            sh.addr = base + part.start;
            sh.addralign = part.alignment;
            try w.writeStruct(sh, .little);
        }
    }

    try w.splatByteAll(0, @sizeOf(Elf.Sym));
    try w.writeStruct(function(1, base + text, prefix + start.len), .little);
    var name: usize = table_names.len;
    for (atoms) |atom| {
        if (atom.weak == .shadowed) continue;
        const pc: usize = @intCast(offsets.get(atom.name).?.start);
        var symbol = function(name, base + pc, atom.code.len);
        if (atom.weak == .selected) symbol.info.bind = .WEAK;
        try w.writeStruct(symbol, .little);
        name += atom.name.len + 1;
        for (atom.aliases orelse &.{}) |alias| {
            var exported = function(name, base + pc, atom.code.len);
            if (alias.weak) exported.info.bind = .WEAK;
            try w.writeStruct(exported, .little);
            name += alias.name.len + 1;
        }
    }
    for (data) |d| {
        const at: usize = @intCast(offsets.get(d.name).?.start);
        for (0..d.aliases.len + 1) |i| {
            try w.writeStruct(Elf.Sym{
                .name = @intCast(name),
                .info = .{ .bind = if (i == 0 and d.public != null and d.public.?.weak) .WEAK else .GLOBAL, .type = if (d.is_tls) .TLS else .OBJECT },
                .other = .{ .visibility = .DEFAULT },
                .shndx = parts.get(Kind.of(d)).index,
                .value = if (d.is_tls) at - template else base + at,
                .size = d.size(),
            }, .little);
            name += (if (i == 0) d.symbol() else d.aliases[i - 1]).len + 1;
        }
    }
    try w.writeAll(table_names);
    for (atoms) |atom| {
        if (atom.weak == .shadowed) continue;
        try w.writeAll(atom.name);
        try w.writeByte(0);
        for (atom.aliases orelse &.{}) |alias| {
            try w.writeAll(alias.name);
            try w.writeByte(0);
        }
    }
    for (data) |d| {
        try w.writeAll(d.symbol());
        try w.writeByte(0);
        for (d.aliases) |alias| {
            try w.writeAll(alias);
            try w.writeByte(0);
        }
    }
    try dwarf.write(&w, atoms, cu_name, low, base + end);
    assert(w.end == image.len);
    return image;
}

fn section(comptime name: []const u8, offset: usize, end: usize) Elf.Shdr {
    return std.mem.zeroInit(Elf.Shdr, .{
        .name = comptime std.mem.find(u8, pie_names, name).?,
        .type = .PROGBITS,
        .offset = offset,
        .size = end - offset,
        .addralign = 1,
    });
}

fn function(name: usize, address: usize, size: usize) Elf.Sym {
    return .{
        .name = @intCast(name),
        .info = .{ .bind = .GLOBAL, .type = .FUNC },
        .other = .{ .visibility = .DEFAULT },
        .shndx = 1,
        .value = address,
        .size = size,
    };
}

test "DWARF file names preserve canonical package paths" {
    const a = testing.allocator;
    var main: Atom = .{ .name = "main", .file = "a/.../b\\c.zig", .line = 1, .code = "\xc3", .calls = &.{} };
    const image = try link(a, &.{main}, "main");
    defer a.free(image);
    try testing.expect(std.mem.find(u8, image, "a/.../b\\c.zig\x00\x00\x00\x00") != null);
    for ([_][]const u8{ "", ".", "..", "/a", "a/", "a//b", "a/./b", "a/../b", "a/..", "a\x00b", "a:b", "std:", "std:../x", "std:std:x" }) |bad| {
        main.file = bad;
        try testing.expectError(error.InvalidAtom, link(a, &.{main}, "main"));
    }
}

// Check the ELF64 table against its containing mapping, then return the
// headers starting at the first LOAD for the individual layout checks.
fn checkTable(image: []const u8, count: usize) ![]align(1) const Elf.Phdr {
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..64]);
    try testing.expectEqual(64, h.phoff);
    try testing.expectEqual(56, h.phentsize);
    try testing.expectEqual(count, h.phnum);
    const ph = std.mem.bytesAsSlice(Elf.Phdr, image[64..][0 .. count * 56]);
    const table = ph[0];
    const rx = ph[1];
    try testing.expectEqual(std.elf.PT.PHDR, table.type);
    try testing.expectEqual(4, @as(u32, @bitCast(table.flags)));
    try testing.expectEqual(8, table.@"align");
    try testing.expectEqual(h.phoff, table.offset);
    try testing.expectEqual(count * 56, table.filesz);
    try testing.expectEqual(table.filesz, table.memsz);
    try testing.expect(rx.type == .LOAD and rx.flags.R and rx.flags.X);
    try testing.expectEqual(0, rx.offset);
    try testing.expectEqual(rx.vaddr + h.phoff, table.vaddr);
    try testing.expect(table.offset + table.filesz <= rx.filesz);
    try testing.expect(table.vaddr + table.memsz <= rx.vaddr + rx.memsz);
    for (ph[1..]) |p| try testing.expect(p.type != .PHDR);
    try testing.expectEqual(std.elf.PT.GNU_STACK, ph[count - 1].type);
    return ph[1..];
}

test "forward and backward calls use the end of each displacement" {
    const gpa = testing.allocator;
    const caller = "\xe8\x00\x00\x00\x00\xe8\x00\x00\x00\x00\xc3";
    const atoms = [_]Atom{
        .{ .name = "before", .file = "a.zig", .line = 1, .code = "\x90\xc3", .calls = &.{} },
        .{ .name = "main", .file = "a.zig", .line = 2, .code = caller, .calls = &.{
            .call("after", 1),
            .call("before", 6),
        } },
        .{ .name = "after", .file = "b.zig", .line = 3, .code = "\xc3", .calls = &.{} },
    };
    const image = try link(gpa, &atoms, "main");
    defer gpa.free(image);
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
    _ = try checkTable(image, 3);
    try testing.expectEqual(7, h.shnum);
    try testing.expect(std.mem.find(u8, image, "\x90\xc3\xe8\x06\x00\x00\x00\xe8\xf4\xff\xff\xff\xc3\xc3") != null);
    try testing.expectError(error.MissingSymbol, link(gpa, atoms[0..2], "main"));
    try testing.expectError(error.DuplicateSymbol, link(gpa, &.{ atoms[0], atoms[0] }, "before"));
}

test "generated calls reach the named function in shuffled ELF layouts" {
    const seed = 0xe1f;
    var rng: std.Random.DefaultPrng = .init(seed);
    const random = rng.random();
    const labels = [_][]const u8{ "a", "ab", "abc", "b", "c", "d", "e", "f" };
    for (0..64) |layout| {
        errdefer print("seed {x}, layout {d}\n", .{ seed, layout });
        var atoms: [labels.len]Atom = undefined;
        var code: [labels.len][128]u8 = undefined;
        var calls: [labels.len][8]TextReloc = undefined;
        for (&atoms, 0..) |*atom, i| {
            var w = Writer.fixed(&code[i]);
            // Mark each function start with mov al, id, independently of its name.
            try w.writeAll(&.{ 0xb0, @intCast(i) });
            const edges = calls[i][0..random.intRangeAtMost(usize, 3, calls[i].len)];
            for (edges, 0..) |*edge, j| {
                // A ring guarantees both directions in every order. Repeat its
                // edge after a self-call, then vary the remaining targets.
                const target = switch (j) {
                    0, 2 => (i + 1) % labels.len,
                    1 => i,
                    else => random.uintLessThan(usize, labels.len),
                };
                try w.splatByteAll(0x90, random.int(u3));
                try w.writeByte(0xe8);
                edge.* = .call(labels[target], w.end);
                try w.splatByteAll(0xcc, 4);
            }
            try w.writeByte(0xc3);
            atom.* = .{ .name = labels[i], .file = "a.zig", .line = 1, .code = w.buffered(), .calls = edges };
            atom.alignment = @as(u32, 1) << random.intRangeAtMost(u5, 0, 12);
        }
        var shuffled = atoms;
        random.shuffle(Atom, &shuffled);
        const startup: Startup = if (layout % 2 != 0) .with_args else .plain;
        const image = try linkExecutable(testing.allocator, &shuffled, &.{}, labels[0], startup);
        defer testing.allocator.free(image);

        // Walk the loaded instructions, without using linker offsets or call.offset.
        const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
        const load = (try checkTable(image, 3))[0];
        const bytes = image[load.offset..][0..load.filesz];
        const entry = h.entry - load.vaddr;
        var call_pc = entry;
        if (startup.args) {
            try testing.expectEqualSlices(u8, &.{ 0x48, 0x8d, 0x7c, 0x24, 8, 0x48, 0x8b, 0x34, 0x24 }, bytes[entry..][0..9]);
            call_pc += 28;
        }
        call_pc += 18; // StackTrace setup
        var pc = call_pc + 15;
        var addresses: [labels.len]i64 = undefined;
        for (shuffled) |atom| {
            while ((load.vaddr + pc) % atom.alignment.? != 0) : (pc += 1) try testing.expectEqual(0xcc, bytes[pc]);
            try testing.expectEqual(0xb0, bytes[pc]);
            const id = bytes[pc + 1];
            try testing.expectEqualStrings(atom.name, labels[id]);
            addresses[id] = @intCast(pc);
            pc += atom.code.len;
        }
        try testing.expectEqual(bytes.len, pc);
        try testing.expectEqual(addresses[0], try callDestination(bytes, call_pc));
        for (addresses, atoms) |address, atom| {
            pc = @intCast(address + 2);
            for (atom.calls, 0..) |edge, j| {
                errdefer print("caller {s}, call {d}\n", .{ atom.name, j });
                while (bytes[pc] == 0x90) pc += 1;
                const dest = try callDestination(bytes, pc);
                const target = std.mem.findScalar(i64, &addresses, dest) orelse return error.NotFunctionStart;
                try testing.expectEqualStrings(edge.target, labels[target]);
                pc += 5;
            }
            try testing.expectEqual(0xc3, bytes[pc]);
        }
    }
}

fn callDestination(bytes: []const u8, pc: usize) !i64 {
    try testing.expectEqual(0xe8, bytes[pc]);
    const displacement = std.mem.readInt(i32, bytes[pc + 1 ..][0..4], .little);
    return @as(i64, @intCast(pc + 5)) + displacement;
}

const load_atom: Atom = .{
    .name = "main",
    .file = "a.zig",
    .line = 1,
    .code = "\x8a\x05\xcc\xcc\xcc\xcc\xc3", // mov data(%rip), %al; ret
    .calls = &.{.data("answer", 2, 0, 0)},
};

test "code and data share one namespace but have distinct uses" {
    const a = testing.allocator;
    const d: Data = .rodata("answer", "x", 1);
    try testing.expectError(error.MissingSymbol, link(a, &.{load_atom}, "main"));
    try testing.expectError(error.WrongSymbolKind, linkWithData(a, &.{load_atom}, &.{d}, "answer"));
    try testing.expectError(error.DuplicateSymbol, linkWithData(a, &.{load_atom}, &.{ d, d }, "main"));
    for ([_][]const u8{ "_start", "main" }) |name| {
        try testing.expectError(error.DuplicateSymbol, linkWithData(a, &.{load_atom}, &.{.rodata(name, "x", 1)}, "main"));
    }
    for ([_]usize{ 0, 3, 12 }) |alignment| {
        try testing.expectError(error.InvalidAtom, linkWithData(a, &.{load_atom}, &.{.rodata("answer", "x", alignment)}, "main"));
    }
    var bad = load_atom;
    bad.calls = &.{.call("answer", 2)};
    try testing.expectError(error.WrongSymbolKind, linkWithData(a, &.{bad}, &.{d}, "main"));
    bad.calls = &.{.data("main", 2, 0, 0)};
    try testing.expectError(error.WrongSymbolKind, link(a, &.{bad}, "main"));
    bad.calls = &.{.data("answer", 2, 1, 0)};
    try testing.expectError(error.InvalidCall, linkWithData(a, &.{bad}, &.{ d, .rodata("next", "y", 1) }, "main"));
}

test "decoded RIP target matches the aligned object and read-only mapping" {
    for ([_]usize{ 1, 2, 16, 4096, 8192 }) |alignment| {
        var load = load_atom;
        load.calls = &.{.data("answer", 2, 1, 0)};
        const image = try linkWithData(testing.allocator, &.{load}, &.{
            .rodata("pad", "abc", 1),
            .rodata("answer", "\xad\x01", alignment),
        }, "main");
        defer testing.allocator.free(image);
        const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
        const ph = try checkTable(image, 4);
        const rx = ph[0];
        const ro = ph[1];
        try testing.expect(rx.type == .LOAD and rx.flags.R and rx.flags.X and !rx.flags.W);
        try testing.expect(ro.type == .LOAD and ro.flags.R and !ro.flags.X and !ro.flags.W);
        try testing.expectEqual(0, ro.vaddr % 4096);
        try testing.expectEqual(0, ro.offset % 4096);
        try testing.expect(rx.vaddr + rx.memsz <= ro.vaddr);
        const payload = image[ro.offset..][0..ro.filesz];
        try testing.expectEqualStrings("abc", payload[0..3]);
        var pos: usize = 3;
        while ((ro.vaddr + pos) % alignment != 0) : (pos += 1) try testing.expectEqual(0, payload[pos]);
        try testing.expectEqualStrings("\xad\x01", payload[pos..]);

        const bytes = image[rx.offset..][0..rx.filesz];
        const pc: usize = @intCast(try callDestination(bytes, h.entry - rx.vaddr + Startup.trace.len));
        try testing.expectEqualStrings("\x8a\x05", bytes[pc..][0..2]);
        const disp = std.mem.readInt(i32, bytes[pc + 2 ..][0..4], .little);
        const next: i64 = @intCast(rx.vaddr + pc + 6);
        try testing.expect(next + disp == ro.vaddr + pos + 1);

        const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. h.shnum * h.shentsize]);
        const strings = image[sh[h.shstrndx].offset..][0..sh[h.shstrndx].size];
        const symtab = sh[2];
        const syms = std.mem.bytesAsSlice(Elf.Sym, image[symtab.offset..][0..symtab.size]);
        const object = syms[syms.len - 1];
        try testing.expectEqualStrings("answer", std.mem.sliceTo(strings[object.name..], 0));
        try testing.expect(object.info.type == .OBJECT and object.info.bind == .GLOBAL);
        try testing.expectEqual(ro.vaddr + pos, object.value);
        try testing.expectEqual(2, object.size);
        const section_header = sh[object.shndx];
        try testing.expectEqualStrings(".rodata", std.mem.sliceTo(strings[section_header.name..], 0));
        const flags = section_header.flags.shf;
        try testing.expect(flags.ALLOC and !flags.WRITE and !flags.EXECINSTR);
        try testing.expectEqual(ro.vaddr, section_header.addr);
        try testing.expectEqual(ro.offset, section_header.offset);
        try testing.expectEqual(ro.filesz, section_header.size);
        try testing.expectEqual(alignment, section_header.addralign);
    }
}

test "interleaved input groups by permission; only memory pays for BSS alignment and size" {
    const a = testing.allocator;
    const image = try linkWithData(a, &.{load_atom}, &.{
        .bss("answer", 5, 8192),
        .initialized("x", .data, "abc", 1, &.{}),
        .rodata("constant", "z", 1),
        .bss("large", 1 << 24, 16),
        .initialized("y", .data, "de", 8, &.{}),
    }, "main");
    defer a.free(image);
    try testing.expect(image.len < 12288);
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..64]);
    const ph = try checkTable(image, 5);
    for (ph[0..3], [_]u32{ 5, 4, 6 }, [_]usize{ 0, 4096, 8192 }) |p, flags, offset| {
        try testing.expectEqual(std.elf.PT.LOAD, p.type);
        try testing.expectEqual(flags, @as(u32, @bitCast(p.flags)));
        try testing.expectEqual(offset, p.offset);
        try testing.expectEqual(0x400000 + offset, p.vaddr);
    }
    try testing.expectEqual(10, ph[2].filesz);
    try testing.expectEqual(8192 + 16 + (1 << 24), ph[2].memsz);
    try testing.expectEqualStrings("abc\x00\x00\x00\x00\x00de", image[8192..8202]);
    try testing.expectEqual(8208, h.shoff);
    const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. h.shnum * h.shentsize]);
    const strings = image[sh[3].offset..][0..sh[3].size];
    try testing.expectEqualStrings(".data", std.mem.sliceTo(strings[sh[8].name..], 0));
    try testing.expectEqualStrings(".bss", std.mem.sliceTo(strings[sh[9].name..], 0));
    try testing.expect(sh[8].type == .PROGBITS and sh[9].type == .NOBITS);
    for (sh[8..10], [_]usize{ 8, 8192 }) |s, alignment| {
        try testing.expectEqual(3, @as(u64, @bitCast(s.flags)));
        try testing.expectEqual(alignment, s.addralign);
    }
    const syms = std.mem.bytesAsSlice(Elf.Sym, image[sh[2].offset..][0..sh[2].size]);
    for (syms[3..], [_]u16{ 9, 8, 7, 9, 8 }, [_]usize{ 0x404000, 0x402000, 0x401000, 0x404010, 0x402008 }) |s, index, addr| {
        try testing.expectEqual(index, s.shndx);
        try testing.expectEqual(addr, s.value);
    }
    try testing.expectEqual(1 << 24, syms[6].size);
    const pc: usize = @intCast(try callDestination(image, 64 + 5 * 56 + Startup.trace.len));
    const disp = std.mem.readInt(i32, image[pc + 2 ..][0..4], .little);
    try testing.expectEqual(0x404000, @as(i64, @intCast(0x400000 + pc + 6)) + disp);
    try testing.expectError(error.ImageTooLarge, linkWithData(a, &.{load_atom}, &.{
        .bss("answer", std.math.maxInt(usize), 1),
    }, "main"));
}

test "undefined weak references encode virtual address zero, not the load base" {
    var load = load_atom;
    load.code = "\xe8....\x48\xc7\xc0....\x48\xb8........\xc3";
    load.calls = &.{
        .{ .target = "hook", .kind = .call, .offset = 1, .trailing = 0, .target_offset = 0, .weak_addend = 0 },
        .{ .target = "hook", .kind = .abs32s, .offset = 8, .trailing = 0, .target_offset = 0, .weak_addend = 0 },
        .{ .target = "hook", .kind = .abs64, .offset = 14, .trailing = 0, .target_offset = 0, .weak_addend = -3 },
    };
    const slot = Data.initialized("slot", .data, "........", 8, &.{
        .{ .target = "hook", .encoding = .abs64, .offset = 0, .target_offset = 0, .weak_addend = 0 },
    });
    const image = try linkWithData(testing.allocator, &.{load}, &.{slot}, "main");
    defer testing.allocator.free(image);
    const pc: usize = @intCast(try callDestination(image, 64 + 4 * 56 + Startup.trace.len));
    try testing.expectEqual(-0x400000, try callDestination(image, pc));
    try testing.expectEqual(0, std.mem.readInt(i32, image[pc + 8 ..][0..4], .little));
    try testing.expectEqual(-3, std.mem.readInt(i64, image[pc + 14 ..][0..8], .little));
    try testing.expectEqual(0, std.mem.readInt(u64, image[4096..4104], .little));
}

test "signed absolute data addresses include the load base before checking range" {
    // BSS starts on the first page after text and costs no file bytes.
    const last = 0x7fff_ffff - 0x401000;
    const data = [_]Data{.bss("answer", last + 2, 1)};
    var load = load_atom;
    load.code = "\x48\xc7\xc0....\xc3";
    var ref = TextReloc.data("answer", 3, last, 0);
    ref.kind = .abs32s;
    load.calls = (&ref)[0..1];
    const pie: Startup = .{ .result = .status, .args = false, .pie = true };
    try testing.expectError(error.UnsupportedRelocation, linkExecutable(testing.allocator, &.{load}, &data, "main", pie));
    const code = 64 + 4 * 56 + Startup.plain.bytes().len;
    const image = try linkWithData(testing.allocator, &.{load}, &data, "main");
    defer testing.allocator.free(image);
    try testing.expectEqualSlices(u8, "\xff\xff\xff\x7f\xc3", image[code + 3 .. code + 8]);
    ref.target_offset += 1;
    try testing.expectError(error.ImageTooLarge, linkWithData(testing.allocator, &.{load}, &data, "main"));
    ref.kind = .abs64;
    try testing.expectError(error.InvalidCall, load.validate());
    ref.offset = 2;
    load.code = "\x48\xb8........\xc3";
    try testing.expectError(error.UnsupportedRelocation, linkExecutable(testing.allocator, &.{load}, &data, "main", pie));
    const wide = try linkWithData(testing.allocator, &.{load}, &data, "main");
    defer testing.allocator.free(wide);
    try testing.expectEqualSlices(u8, "\x00\x00\x00\x80\x00\x00\x00\x00\xc3", wide[code + 2 .. code + 11]);
}

test "jump table offsets from a nonzero table base reach the case labels" {
    const image = try linkWithData(testing.allocator, &.{load_atom}, &.{
        .initialized("answer", .rodata, "keep........", 4, &.{
            .{ .offset = 4, .target = "main", .target_offset = 6, .encoding = .pc32 },
            .{ .offset = 8, .target = "main", .target_offset = 4, .encoding = .pc32 },
        }),
    }, "main");
    defer testing.allocator.free(image);
    const main: i32 = comptime 64 + 4 * 56 + Startup.plain.bytes().len;
    try testing.expectEqualStrings("keep", image[0x1000..0x1004]);
    try testing.expectEqual(main + 6, 0x1004 + std.mem.readInt(i32, image[0x1004..0x1008], .little));
    try testing.expectEqual(main, 0x1004 + std.mem.readInt(i32, image[0x1008..0x100c], .little));
}

test "Linux PIE rebases pointers before copying TLS and leaves weak addresses absolute" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const a = pool.allocator();
    var probe = load_atom;
    probe.code = "\x4c\x8d\x15....\x41\x52" ++ // lea r10, [rip + weak]; push r10
        "\x64\xff\x34\x25\xf8\xff\xff\xff" ++ // push fs:[-8]
        "\x48\x8d\x35....\x56" ++ // lea rsi, [rip + table]; push rsi
        "\xff\x76\x01\xff\x76\x09\xff\x76\x11" ++ // push three unaligned slots
        "\xff\x35...." ++ // push [rip + ptr]
        "\x48\x89\xe6\xba\x38\x00\x00\x00\xbf\x01\x00\x00\x00\x89\xf8\x0f\x05" ++ // write(1,rsp,56)
        "\x48\x83\xc4\x38\x31\xc0\xc3";
    probe.calls = &.{
        .{ .kind = .data, .target = "weak", .weak_addend = -5, .offset = 3, .trailing = 0, .target_offset = 0 },
        .data("table", 20, 0, 0),
        .data("ptr", 36, 0, 0),
    };
    var tls = Data.initialized("tls", .data, "........", 8, &.{.{ .offset = 0, .target = "table", .encoding = .abs64, .target_offset = 3 }});
    tls.is_tls = true;
    const image = try linkExecutable(a, &.{probe}, &.{
        tls,                                                                                                                         .bss("zero", 8, 32),
        .initialized("table", .rodata, "!........................", 1, &.{
            .{ .offset = 1, .target = "main", .encoding = .callback64, .target_offset = 0 },
            .{ .offset = 9, .target = "zero", .encoding = .abs64, .target_offset = 8 },
            .{ .offset = 17, .target = "weak", .encoding = .abs64, .target_offset = 0, .weak_addend = 0 },
        }),
        .initialized("ptr", .data, "........", 8, &.{.{ .offset = 0, .target = "table", .encoding = .abs64, .target_offset = 12 }}),
    }, "main", .{ .args = false, .result = .status, .pie = true });
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..64]);
    try testing.expectEqual(std.elf.ET.DYN, h.type);
    var marked = false;
    var strtab: ?u64 = null;
    var symtab: ?u64 = null;
    for (std.mem.bytesAsSlice(Elf.Phdr, image[h.phoff..][0 .. h.phnum * h.phentsize])) |ph| {
        try testing.expect(ph.type != .INTERP);
        if (ph.type != .DYNAMIC) continue;
        const tags = std.mem.bytesAsSlice(std.elf.Elf64_Dyn, image[ph.offset..][0..ph.filesz]);
        try testing.expectEqual(std.elf.DT_NULL, tags[tags.len - 1].d_tag);
        for (tags) |tag| switch (tag.d_tag) {
            std.elf.DT_NULL => break,
            std.elf.DT_NEEDED => return error.UnexpectedDependency,
            std.elf.DT_STRTAB => strtab = tag.d_val,
            std.elf.DT_SYMTAB => symtab = tag.d_val,
            std.elf.DT_FLAGS_1 => marked = tag.d_val & std.elf.DF_1_PIE != 0,
            else => {},
        };
    }
    try testing.expect(marked);
    const main = std.mem.find(u8, image, probe.code[40..]).? - 40;
    const sections = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. h.shnum * h.shentsize]);
    for (sections) |sh| {
        if (sh.type != .DYNSYM) continue;
        try testing.expectEqual(symtab, sh.addr);
        try testing.expectEqual(strtab, sections[sh.link].addr);
        break;
    } else return error.MissingDynamicSymbols;
    const lines = image[sections[6].offset..][0..sections[6].size];
    const address = std.mem.find(u8, lines, "\x00\x09\x02").? + 3; // DW_LNE_set_address
    try testing.expectEqual(main, std.mem.readInt(u64, lines[address..][0..8], .little));
    try testing.expectEqual(main, std.mem.readInt(u64, image[sections[5].offset + sections[5].size - 16 ..][0..8], .little));
    // First let Linux choose. Then change only loader metadata to force
    // two unrelated placements, leaving all program bytes untouched.
    for ([_]u64{ 0, 0x13000000, 0x432100000000 }) |placement| {
        const bytes = try a.dupe(u8, image);
        if (placement != 0) {
            const header = std.mem.bytesAsValue(Elf.Ehdr, bytes[0..64]);
            header.type = .EXEC;
            header.entry += placement;
            for (std.mem.bytesAsSlice(Elf.Phdr, bytes[64..][0 .. h.phnum * 56])) |*ph| {
                if (ph.type == .LOAD or ph.type == .PHDR or ph.type == .TLS) ph.vaddr += placement;
            }
        }
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "app", .data = bytes, .flags = .{ .permissions = .executable_file } });
        const result = try std.process.run(a, testing.io, .{ .argv = &.{"./app"}, .cwd = .{ .dir = tmp.dir } });
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
        try testing.expectEqual(56, result.stdout.len);
        const words = std.mem.bytesAsSlice(u64, result.stdout);
        const bias = words[4] - 4096;
        if (placement != 0) try testing.expectEqual(placement, bias);
        try testing.expectEqual(bias + 4108, words[0]);
        try testing.expectEqual(0, words[1]);
        try testing.expectEqual(bias + 8192 + 32 + 8, words[2]);
        try testing.expectEqual(bias + main, words[3]);
        try testing.expectEqual(bias + 4099, words[5]);
        try testing.expectEqual(-5, @as(i64, @bitCast(words[6])));
    }
}

test "absolute slots use final virtual addresses across RX, R, RW and zero fill" {
    const gpa = testing.allocator;
    const slots = "!................";
    const image = try linkWithData(gpa, &.{load_atom}, &.{
        .bss("zero", 8, 32),
        .initialized("table", .data, slots, 8, &.{
            .{ .offset = 1, .target = "main", .encoding = .abs64, .target_offset = 0 },
            .{ .offset = 9, .target = "answer", .encoding = .abs64, .target_offset = 12 },
        }),
        .initialized("answer", .rodata, slots, 1, &.{
            .{ .offset = 0, .target = "table", .encoding = .abs64, .target_offset = 0 },
            .{ .offset = 8, .target = "zero", .encoding = .abs64, .target_offset = 8 },
        }),
    }, "main");
    defer gpa.free(image);
    try testing.expectEqual(0x400000 + 64 + 5 * 56 + Startup.plain.bytes().len, std.mem.readInt(u64, image[0x2001..0x2009], .little));
    try testing.expectEqual(0x40100c, std.mem.readInt(u64, image[0x2009..0x2011], .little));
    try testing.expectEqual(0x402000, std.mem.readInt(u64, image[0x1000..0x1008], .little));
    try testing.expectEqual(0x402028, std.mem.readInt(u64, image[0x1008..0x1010], .little));
    try testing.expectEqual('!', image[0x2000]);
    try testing.expectEqual('.', image[0x1010]);
}

test "TLS placement charges final padding and self word; TPOFF32 checks the signed result" {
    const limit = std.math.maxInt(i32);
    for ([_]usize{ 1, 8, 64, 4096 }) |alignment| {
        for (0..129) |n| {
            var cursor: usize = limit - 8192 + n;
            var expected = cursor;
            while ((expected + 17) % alignment != 0) expected += 1;
            const before = cursor;
            try testing.expectError(error.ImageTooLarge, reserve(&cursor, 17, alignment, limit - expected + 1));
            try testing.expectEqual(before, cursor);
            try testing.expectEqual(expected, try reserve(&cursor, 17, alignment, limit - expected));
            try testing.expectEqual(limit, cursor);
        }
    }
    try testing.expectEqual(-2147483648, try tpoff(1, 2, 2147483651));
    try testing.expectError(error.ImageTooLarge, tpoff(1, 2, 2147483652));
    try testing.expectEqual(2147483647, try tpoff(2147483647, 3, 3));
    try testing.expectError(error.ImageTooLarge, tpoff(2147483647, 4, 3));

    // 4096 + two rounded spans + ordinary BSS + self word must fit below 2 GiB.
    var large = Data.bss("tls", (1 << 30) - 2048 - 16, 8);
    large.is_tls = true;
    const ordinary = Data.bss("answer", 8, 8);
    const image = try linkWithData(testing.allocator, &.{load_atom}, &.{ large, ordinary }, "main");
    defer testing.allocator.free(image);
    try testing.expect(image.len < 4096);
    large.bss_size += 1;
    try testing.expectError(error.ImageTooLarge, linkWithData(testing.allocator, &.{load_atom}, &.{ large, ordinary }, "main"));
}

test "TLS rejects ordinary references, weak fallbacks and addends outside the symbol" {
    const a = testing.allocator;
    var d = Data.rodata("answer", "x", 1);
    d.is_tls = true;
    try testing.expectError(error.InvalidAtom, d.validate());
    d.kind = .data;
    var f = load_atom;
    f.code = "........";
    var ref = TextReloc.data("answer", 0, 0, 0);
    f.calls = (&ref)[0..1];
    inline for (.{ .call, .code_address, .data, .abs32s, .abs64 }) |kind| {
        ref.kind = kind;
        try testing.expectError(error.WrongSymbolKind, linkWithData(a, &.{f}, &.{d}, "main"));
    }
    const slot = Data.initialized("p", .data, "........", 8, &.{.{ .offset = 0, .target = "answer", .target_offset = 0, .encoding = .abs64 }});
    ref.kind = .tpoff32;
    try testing.expectError(error.WrongSymbolKind, linkWithData(a, &.{f}, &.{ d, slot }, "main"));
    try testing.expectError(error.WrongSymbolKind, linkWithData(a, &.{f}, &.{.bss("answer", 1, 1)}, "main"));
    try testing.expectError(error.MissingSymbol, link(a, &.{f}, "main"));
    ref.target_offset = 1;
    try testing.expectError(error.InvalidCall, linkWithData(a, &.{f}, &.{d}, "main"));
    ref.target_offset = 0;
    ref.weak_addend = 0;
    try testing.expectError(error.InvalidCall, f.validate());
    ref.weak_addend = null;
    ref.trailing = 1;
    try testing.expectError(error.InvalidCall, f.validate());
}

test "Thread.spawn sees the static TLS template and rounded variant II offsets" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const Desc = @TypeOf(std.os.linux.tls.area_desc);
    const name = "std:os/linux/tls.zig:area_desc";
    var f = load_atom;
    f.calls = &.{.data(name, 2, 0, 0)};
    var data = [_]Data{
        .initialized(name, .data, &@as([@sizeOf(Desc)]u8, @splat(0xaa)), 8, &.{}),
        .initialized("seed", .data, "abc", 64, &.{}),
        .bss("tail", 9, 8),
    };
    data[1].is_tls = true;
    data[2].is_tls = true;
    inline for ([_]usize{ 1, 3 }) |n| {
        const image = try linkWithData(testing.allocator, &.{f}, data[0..n], "main");
        defer testing.allocator.free(image);
        const tls = n == 3;
        const ph = try checkTable(image, if (tls) 5 else 4);
        const desc = std.mem.bytesAsValue(Desc, image[ph[1].offset..][0..@sizeOf(Desc)]);
        try testing.expectEqual(if (tls) 96 else 32, desc.size);
        try testing.expectEqual(if (tls) 64 else 8, desc.alignment);
        try testing.expectEqual(if (tls) 80 else 16, desc.dtv.offset);
        try testing.expectEqual(if (tls) 64 else 0, desc.abi_tcb.offset);
        try testing.expectEqual(0, desc.block.offset);
        try testing.expectEqual(if (tls) 17 else 0, desc.block.size);
        try testing.expectEqual(if (tls) 3 else 0, desc.block.init.len);
        if (tls) try testing.expectEqual(ph[2].vaddr, @intFromPtr(desc.block.init.ptr));
    }
}

test "mixed TLS has block-relative symbols, file padding and a separate zero-filled allocation" {
    var data = [_]Data{
        .bss("zero", 3, 64),
        .initialized("x", .data, "abc", 1, &.{}),
        .bss("ordinary", 9, 16),
        .rodata("constant", "z", 1),
        .initialized("global", .data, "!", 1, &.{}),
        .initialized("ptr", .data, "........", 8, &.{.{ .offset = 0, .target = "global", .target_offset = 0, .encoding = .abs64 }}),
        .bss("tail", 5, 8),
    };
    for ([_]usize{ 0, 1, 5, 6 }) |i| data[i].is_tls = true;
    var f = load_atom;
    f.code = "............";
    f.calls = &.{
        .{ .kind = .tpoff32, .target = "ptr", .target_offset = 2, .offset = 0, .trailing = 0 },
        .{ .kind = .tpoff32, .target = "tail", .target_offset = 4, .offset = 4, .trailing = 0 },
        .data("ordinary", 8, 0, 0),
    };
    const image = try linkWithData(testing.allocator, &.{f}, &data, "main");
    defer testing.allocator.free(image);
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..64]);
    const ph = try checkTable(image, 6);
    const rw = ph[2];
    const tls = ph[3];
    try testing.expect(tls.type == .TLS and rw.type == .LOAD and rw.flags.W and !rw.flags.X);
    try testing.expectEqual(64, tls.@"align");
    try testing.expectEqual(0x402040, tls.vaddr);
    try testing.expectEqual(0x2040, tls.offset);
    try testing.expectEqual(16, tls.filesz);
    try testing.expectEqual(77, tls.memsz);
    try testing.expectEqualStrings("abc\x00\x00\x00\x00\x00", image[0x2040..0x2048]);
    try testing.expectEqual(0x402000, std.mem.readInt(u64, image[0x2048..0x2050], .little));
    try testing.expectEqual(0x402050, rw.vaddr + rw.filesz);
    // Ordinary BSS at 0x402090, block at 0x4020c0, TP at 0x402140.
    try testing.expectEqual(0x402148, rw.vaddr + rw.memsz);
    const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. h.shnum * h.shentsize]);
    const strings = image[sh[3].offset..][0..sh[3].size];
    try testing.expect(sh[9].type == .PROGBITS and sh[10].type == .NOBITS);
    for (sh[9..11], [_][]const u8{ ".tdata", ".tbss" }, [_]usize{ 16, 13 }, [_]usize{ 8, 64 }) |s, name, size, alignment| {
        try testing.expectEqualStrings(name, std.mem.sliceTo(strings[s.name..], 0));
        try testing.expectEqual(0x403, @as(u64, @bitCast(s.flags)));
        try testing.expectEqual(size, s.size);
        try testing.expectEqual(alignment, s.addralign);
    }
    const syms = std.mem.bytesAsSlice(Elf.Sym, image[sh[2].offset..][0..sh[2].size]);
    for (syms[3..], [_]u16{ 10, 9, 11, 7, 8, 9, 10 }, [_]usize{ 64, 0, 0x402090, 0x401000, 0x402000, 8, 72 }) |s, index, value| {
        try testing.expectEqual(index, s.shndx);
        try testing.expectEqual(value, s.value);
        try testing.expectEqual(index == 9 or index == 10, s.info.type == .TLS);
    }
    const entry = 64 + 6 * 56;
    const pc: usize = @intCast(try callDestination(image, entry + tls_start.len + Startup.trace.len));
    try testing.expectEqual(syms[1].size, pc - entry);
    try testing.expectEqual(-118, std.mem.readInt(i32, image[pc..][0..4], .little));
    try testing.expectEqual(-52, std.mem.readInt(i32, image[pc + 4 ..][0..4], .little));
    try testing.expectEqual(0x2090, @as(i64, @intCast(pc + 12)) + std.mem.readInt(i32, image[pc + 8 ..][0..4], .little));
}

test "Linux AT_PHDR maps the full table with zero static load bias, with and without TLS" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var probe = load_atom;
    probe.calls = &.{};
    probe.code = "\x48\x8d\x74\xca\x08" ++ // lea rsi, [envp + envc*8 + 8]
        "\x48\xad\x48\x89\xc7\x48\xad" ++ // lodsq; mov rdi, rax (tag); lodsq (value)
        "\x83\xff\x03\x4c\x0f\x44\xc0" ++ // AT_PHDR: cmove r8, rax
        "\x83\xff\x04\x4c\x0f\x44\xc8" ++ // AT_PHENT: cmove r9, rax
        "\x83\xff\x05\x4c\x0f\x44\xd0" ++ // AT_PHNUM: cmove r10, rax
        "\x85\xff\x75\xe0" ++ // repeat until AT_NULL
        "\x41\x52\x41\x51\x41\x50" ++ // push r10; push r9; push r8
        "\x48\x89\xe6\xba\x18\x00\x00\x00" ++ // mov rsi, rsp; mov edx, 24
        "\xbf\x01\x00\x00\x00\x89\xf8\x0f\x05" ++ // write(1, rsp, 24)
        "\x5e\x5a\x58\x48\x0f\xaf\xd0" ++ // pop rsi; pop rdx; pop rax; imul rdx, rax
        "\x89\xf8\x0f\x05\x31\xc0\xc3"; // write(1, PHDR, PHENT*PHNUM); return 0
    var tls = Data.bss("x", 1, 1 << 23); // Force a different image base.
    tls.is_tls = true;
    for ([_][]const Data{ &.{}, &.{tls} }, [_]usize{ 3, 5 }) |data, count| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const image = try linkExecutable(a, &.{probe}, data, "main", .with_args);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
        const result = try std.process.run(a, testing.io, .{ .argv = &.{"./app"}, .cwd = .{ .dir = tmp.dir } });
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
        const out = result.stdout;
        try testing.expect(out.len >= 24);
        const address = std.mem.readInt(u64, out[0..8], .little);
        try testing.expectEqual(56, std.mem.readInt(u64, out[8..16], .little));
        try testing.expectEqual(count, std.mem.readInt(u64, out[16..24], .little));
        try testing.expectEqualSlices(u8, image[64..][0 .. count * 56], out[24..]);
        const ph = std.mem.bytesAsSlice(Elf.Phdr, out[24..]);
        try testing.expectEqual(std.elf.PT.PHDR, ph[0].type);
        try testing.expectEqual(address, ph[0].vaddr);
        if (data.len != 0) try testing.expectEqual(std.elf.PT.TLS, ph[3].type);
    }
}

test "Linux reads and writes TLS after argument setup with and without a template payload" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]Data{ .bss("x", 3, 1 << 23), .initialized("x", .data, "abc", 1, &.{}) }) |input| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var d = input;
        d.is_tls = true;
        var f = load_atom;
        f.code = "\x64\x48\x8b\x04\x25\x00\x00\x00\x00" ++ // mov rax, fs:[0]
            "\x48\x8d\x90...." ++ // lea rdx, [rax + x + 1 - TP]
            "\x40\x00\x32\x52" ++ // add [rdx], sil (argc); push rdx
            "\x48\x89\xc6\xba\x08\x00\x00\x00" ++ // mov rsi, rax; mov edx, 8
            "\xbf\x01\x00\x00\x00\x89\xf8\x0f\x05" ++ // write(1, TP, 8)
            "\x5a\x8a\x02\xc3"; // pop rdx; mov al, [rdx]; ret
        f.calls = &.{.{ .kind = .tpoff32, .target = "x", .target_offset = 1, .offset = 12, .trailing = 0 }};
        const image = try linkExecutable(a, &.{f}, &.{d}, "main", .with_args);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
        const result = try std.process.run(a, testing.io, .{ .argv = &.{ "./app", "arg" }, .cwd = .{ .dir = tmp.dir } });
        try testing.expectEqual(std.process.Child.Term{ .exited = if (d.kind == .bss) 2 else 'b' + 2 }, result.term);
        const ph = try checkTable(image, 5);
        const alignment: usize = if (d.kind == .bss) 1 << 23 else 8;
        try testing.expectEqual(alignment, ph[2].@"align");
        try testing.expectEqual(0, ph[2].offset % alignment);
        try testing.expectEqual(0, ph[2].vaddr % alignment);
        try testing.expectEqual(d.bytes.len, ph[2].filesz);
        try testing.expectEqual(8, result.stdout.len);
        const tp = std.mem.readInt(u64, result.stdout[0..8], .little);
        try testing.expectEqual(ph[2].vaddr + 2 * alignment, tp);
        try testing.expectEqual(ph[1].vaddr + ph[1].memsz, tp + 8);
        const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..64]);
        const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. h.shnum * h.shentsize]);
        const bss = sh[sh.len - 1];
        try testing.expect(bss.type == .NOBITS and bss.flags.shf.WRITE and !bss.flags.shf.TLS);
        try testing.expectEqual(tp + 8, bss.addr + bss.size);
    }
}

test "Linux zeroes and permits stores in BSS with and without initialized data" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const data = [_]Data{
        .bss("answer", 8193, 1),
        .initialized("prefix", .data, "abc", 1, &.{}),
    };
    for (1..3) |count| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var f = load_atom;
        // Read the first byte, store 42 at the far end, add it back.
        f.code = "\x8a\x05....\xc6\x05....\x2a\x02\x05....\xc3";
        f.calls = &.{
            .data("answer", 2, 0, 0),
            .data("answer", 8, 8192, 1),
            .data("answer", 15, 8192, 0),
        };
        const image = try linkWithData(a, &.{f}, data[0..count], "main");
        try testing.expect(image.len < 8192);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
        const result = try std.process.run(a, testing.io, .{ .argv = &.{"./app"}, .cwd = .{ .dir = tmp.dir } });
        try testing.expectEqual(std.process.Child.Term{ .exited = 42 }, result.term);
    }
}

test "Linux loads through a function call and a RIP-relative byte read" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const image = try linkWithData(a, &.{
        load_atom,
        .{
            .name = "caller",
            .file = "a.zig",
            .line = 2,
            .code = "\xe8\x00\x00\x00\x00\x02\x05\x00\x00\x00\x00\xc3", // call main; add delta(%rip), %al; ret
            .calls = &.{ .call("main", 1), .data("delta", 7, 0, 0) },
        },
    }, &.{ .rodata("delta", "\x07", 1), .rodata("answer", "\xad", 64) }, "caller");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
    const result = try std.process.run(a, testing.io, .{ .argv = &.{"./app"}, .cwd = .{ .dir = tmp.dir } });
    try testing.expectEqual(std.process.Child.Term{ .exited = 180 }, result.term);
}
