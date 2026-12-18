//! Give each runtime function section one owner. The pinned compiler_rt
//! emits local labels and sometimes several weak names for the same code
//! (e.g. binary128 comparisons). Retarget internal calls to the owner.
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
        const owner = try arena.alloc(u32, sections.len);
        @memset(owner, 0);
        for (symbols[s.info..], s.info..) |sym, i| {
            if (sym.info.type != .FUNC or sym.info.bind != .WEAK or sym.shndx == std.elf.SHN_UNDEF) continue;
            if (owner[sym.shndx] == 0) owner[sym.shndx] = @intCast(i);
        }
        for (sections) |section| {
            if (section.type != .RELA) continue;
            for (std.mem.bytesAsSlice(Elf.Rela, bytes[section.offset..][0..section.size])) |*rel| {
                const sym = symbols[rel.info.sym];
                if (sym.info.type == .FUNC and sym.info.bind == .WEAK and owner[sym.shndx] != 0)
                    rel.info.sym = owner[sym.shndx];
            }
        }
        for (symbols, 0..) |*sym, i| {
            if (sym.info.type != .FUNC or owner[sym.shndx] == 0) continue;
            if (sym.value != 0 or sym.size != sections[sym.shndx].size) return error.UnexpectedAlias;
            if (i == owner[sym.shndx]) continue;
            if (sym.info.bind != .LOCAL and sym.info.bind != .WEAK) return error.UnexpectedAlias;
            sym.info.type = .NOTYPE;
        }
        return cwd.writeFile(init.io, .{ .sub_path = args[2], .data = bytes });
    }
    return error.MissingSymbolTable;
}
