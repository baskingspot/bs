//! The pinned compiler_rt gives each weak export a second, local FUNC
//! symbol. Keep the local name as a label, so each function section has
//! one owner. Discarding all locals would lose private helper functions.
const std = @import("std");
const Elf = std.elf.Elf64;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const cwd = std.Io.Dir.cwd();
    const bytes = try cwd.readFileAlloc(init.io, args[1], arena, .limited(1 << 20));
    const h = std.mem.bytesAsValue(Elf.Ehdr, bytes[0..@sizeOf(Elf.Ehdr)]);
    const sections = std.mem.bytesAsSlice(Elf.Shdr, bytes[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
    for (sections) |s| {
        if (s.type != .SYMTAB) continue;
        const symbols = std.mem.bytesAsSlice(Elf.Sym, bytes[s.offset..][0..s.size]);
        var exported: std.bit_set.Static(65536) = .empty;
        for (symbols[s.info..]) |sym| {
            if (sym.info.type == .FUNC and sym.info.bind == .WEAK and sym.shndx != std.elf.SHN_UNDEF) exported.set(sym.shndx);
        }
        for (symbols[0..s.info]) |*sym| {
            if (sym.info.type != .FUNC or !exported.isSet(sym.shndx)) continue;
            if (sym.value != 0 or sym.size != sections[sym.shndx].size) return error.UnexpectedAlias;
            sym.info.type = .NOTYPE;
        }
        return cwd.writeFile(init.io, .{ .sub_path = args[2], .data = bytes });
    }
    return error.MissingSymbolTable;
}
