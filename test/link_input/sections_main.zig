//! exit: 0
//! link: sections.c
//! stderr: "1234 4 2300 2300 6 5 true true\n.init_array INIT_ARRAY AW\n.tls_sec PROGBITS AWT\n.bss.zeros NOBITS AW\ncodes PROGBITS AX\nentries PROGBITS A\nzeroed PROGBITS AW\n"
//! `linksection` places variables, thread-locals and functions in output
//! sections of their names, together with C's of the same name, whose
//! bounds both languages read; the entries of .init_array run in the order
//! of their priorities, C's before Zig's of the same one. Nothing but a
//! reference in a comptime block puts the first in the program. Both also
//! read the symbols the linker defines for the image. Upstream's
//! LLVM build prints the same but for .bss.zeros, which lld merges into .bss.
const std = @import("std");
const elf = std.elf;

extern var order: c_int;
fn first() callconv(.c) void {
    order = order * 10 + 1;
}
fn fourth() callconv(.c) void {
    order = order * 10 + 4;
}
const at_first: *const fn () callconv(.c) void linksection(".init_array.150") = &first;
export const at_fourth: *const fn () callconv(.c) void linksection(".init_array") = &fourth;
comptime {
    _ = &at_first;
}

export const e1: c_int linksection("entries") = 100;
export const e2: c_int linksection("entries") = 200;
export var zero_word: u32 linksection("zeroed") = 0;
export var zeros: [64]u8 linksection(".bss.zeros") = undefined;
threadlocal var t: u32 linksection(".tls_sec") = 5;

extern const __start_entries: c_int;
extern const __stop_entries: c_int;
extern const __start_codes: u8;
extern const __stop_codes: u8;
extern fn c_sum() c_int;
extern fn image_bounds() c_int;
extern const __ehdr_start: elf.Elf64.Ehdr;

noinline fn inCodes(x: u32) linksection("codes") u32 {
    return x + zero_word;
}

pub fn main(init: std.process.Init) !void {
    const n = (@intFromPtr(&__stop_entries) - @intFromPtr(&__start_entries)) / @sizeOf(c_int);
    var sum: c_int = 0;
    for (@as([*]const c_int, @ptrCast(&__start_entries))[0..n]) |e| sum += e;
    t += 1;
    zero_word += 0;
    zeros[1] = 1;
    const code = @intFromPtr(&inCodes);
    std.debug.print("{d} {d} {d} {d} {d} {d} {} {}\n", .{ order, n, sum, c_sum(), t, inCodes(5), code >= @intFromPtr(&__start_codes) and code < @intFromPtr(&__stop_codes), image_bounds() != 0 and __ehdr_start.shnum != 0 });

    const file = try std.Io.Dir.openFileAbsolute(init.io, "/proc/self/exe", .{});
    defer file.close(init.io);
    var ehdr: elf.Elf64.Ehdr = undefined;
    _ = try file.readPositionalAll(init.io, std.mem.asBytes(&ehdr), 0);
    var shdrs: [64]elf.Elf64.Shdr = undefined;
    _ = try file.readPositionalAll(init.io, std.mem.sliceAsBytes(shdrs[0..ehdr.shnum]), ehdr.shoff);
    var names: [2048]u8 = undefined;
    const len = try file.readPositionalAll(init.io, &names, shdrs[ehdr.shstrndx].offset);
    for ([_][:0]const u8{ ".init_array", ".tls_sec", ".bss.zeros", "codes", "entries", "zeroed" }) |name| for (shdrs[0..ehdr.shnum]) |h| {
        if (h.name >= len or !std.mem.eql(u8, std.mem.sliceTo(names[h.name..len], 0), name)) continue;
        const f = h.flags.shf;
        std.debug.print("{s} {t} {s}{s}{s}{s}\n", .{ name, h.type, if (f.ALLOC) "A" else "", if (f.WRITE) "W" else "", if (f.EXECINSTR) "X" else "", if (f.TLS) "T" else "" });
    };
}
