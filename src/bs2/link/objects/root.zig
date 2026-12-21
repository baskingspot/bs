//! Resolve code and data symbols before handing the combined atoms to the linker.

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const archive = @import("archive");
const atom = @import("atom");
const dwarf = @import("dwarf");
const elf_object = @import("elf_object");

pub const Input = struct {
    name: []const u8,
    bytes: []const u8,
    /// An archive's position among direct inputs. Omit for archives after all objects.
    objects_before: ?usize = null,
};

/// Borrow inputs until return. The caller owns the archive. Never resolve
/// references here: each member must remain independently extractable.
pub fn writeArchive(gpa: Allocator, root: ?[]const u8, inputs: []const Input) ![]u8 {
    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();
    const first = @as(usize, @intFromBool(root != null));
    const members = try arena.alloc(archive.Indexed, first + inputs.len);
    if (root) |bytes| members[0] = .{ .name = "bs2.o", .bytes = bytes, .exports = try elf_object.exports(arena, bytes) };
    for (members[first..], inputs) |*member, input| {
        member.* = .{
            .name = Io.Dir.path.basename(input.name),
            .bytes = input.bytes,
            .exports = try elf_object.exports(arena, input.bytes),
        };
    }
    return archive.write(gpa, members);
}

pub const Result = struct {
    atoms: []const atom.Atom,
    /// Sections with definitions, local references or pointer initializers.
    data: []const atom.Data,
    arena: std.heap.ArenaAllocator,

    pub fn deinit(result: *Result) void {
        result.arena.deinit();
        result.* = undefined;
    }
};

pub const Error = elf_object.Error || Allocator.Error || error{
    InvalidArchive,
    ThinArchive,
    DuplicateSymbol,
    MissingSymbol,
    WrongSymbolKind,
};

pub fn resolve(gpa: Allocator, initial: []const atom.Atom, objects: []const Input, archives: []const Input, entry: []const u8) Error!Result {
    return resolveWithData(gpa, initial, &.{}, objects, archives, entry);
}

/// A relocatable object publishes one definition per name. Leave private
/// references to every literal intact, including the losing definitions.
pub fn objectData(arena: Allocator, data: []const atom.Data) Error![]const atom.Data {
    var r: Resolver = .{ .gpa = arena, .out = arena, .archives = &.{} };
    try r.initialData(data);
    r.keepWinners();
    return r.data.items;
}

/// Include initial atoms and direct objects unconditionally. Extract members
/// in archive order for outstanding references, following backward references
/// immediately. Resolve the entry last, as LLD does.
/// Private data references stay symbolic. Public ones may name a label
/// inside an object section, so resolve them after all definitions compete.
/// Reader errors propagate for every inspected member, even a non-match;
/// unvisited archive tails are not validated. Weak references never extract.
/// A direct weak definition outranks a lazy strong one. Among lazy providers
/// prefer strong, then weak, then common. Only live definitions compete
/// by strength and order after extraction. Only duplicate COMDAT groups
/// discard their bytes and references. Failure frees all storage.
/// Until Result.deinit keep input bytes, names and initial atoms' referenced
/// slices intact. The outer input arrays may be discarded on return.
pub fn resolveWithData(gpa: Allocator, initial: []const atom.Atom, data: []const atom.Data, objects: []const Input, archives: []const Input, entry: []const u8) Error!Result {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    var r: Resolver = .{ .gpa = gpa, .out = arena.allocator(), .archives = archives };
    defer r.symbols.deinit(gpa);
    defer r.fallbacks.deinit(gpa);
    defer r.groups.deinit(gpa);
    defer r.local_labels.deinit(gpa);
    defer r.pending.deinit(gpa);
    try r.symbols.ensureTotalCapacity(gpa, @intCast(initial.len));
    for (initial) |a| {
        if (a.weak != null) return error.UnsupportedObject;
        try r.define(a.name, .code);
        for (a.aliases orelse &.{}) |alias| try r.define(alias.name, if (alias.weak) .weak else .code);
    }
    try r.atoms.appendSlice(r.out, initial);
    try r.initialData(data);
    var work: std.ArrayList([]const u8) = .empty;
    defer work.deinit(gpa);
    for (objects, 1..) |obj, i| try r.include(.{ .input = obj, .order = .{ .objects = i, .member = 0 } }, &work);
    for (initial, 0..) |a, index| {
        var copy: ?[]atom.TextReloc = null;
        for (a.calls, 0..) |call, i| {
            if (call.absolute()) return error.UnsupportedRelocation;
            if (call.kind == .data) {
                if (std.mem.findScalar(u8, call.target, ':') != null) continue;
                // Relinking the same code must start with the original names.
                if (copy == null) copy = try r.out.dupe(atom.TextReloc, a.calls);
                const ref = &copy.?[i];
                try r.pending.append(gpa, .{
                    .target = &ref.target,
                    .offset = &ref.target_offset,
                    .delta = call.target_offset,
                    .weak = call.weak_addend != null,
                    .kind = .data,
                });
            }
            // Demand only drives archive extraction. The final lookups below
            // still check the selected definitions after weak resolution.
            if (archives.len != 0 and call.weak_addend == null) try r.demand(call.target);
        }
        if (copy) |calls| r.atoms.items[index].calls = calls;
    }
    try r.extract(entry, &work);
    // A Zig weak alias satisfies demand without pulling an archive member.
    // A live strong definition replaces only that name, never the Zig body.
    for (r.atoms.items[0..initial.len]) |*a| {
        const aliases = a.aliases orelse continue;
        var copy: ?[]atom.Atom.Alias = null;
        var kept: usize = 0;
        for (aliases) |alias| {
            if (alias.weak) {
                if (r.symbols.get(alias.name).? == .code) {
                    if (copy == null) copy = try r.out.dupe(atom.Atom.Alias, aliases);
                    continue;
                }
                try r.define(alias.name, .code);
            }
            if (copy) |list| list[kept] = alias;
            kept += 1;
        }
        if (copy) |list| a.aliases = list[0..kept];
    }
    // Zig's second resolution pass ranks only live members. A dormant
    // strong provider must not hide an incidentally included weak definition.
    for (r.fallbacks.keys(), r.fallbacks.values()) |name, fallback| {
        if (fallback.data) |d| try r.define(name, .{ .data = d });
        if (fallback.size != 0 and r.symbols.get(name).? == .needed) {
            const index = r.data.items.len;
            try r.data.append(r.out, .bss(try r.out.print(":bss:{d}", .{index}), fallback.size, fallback.alignment));
            try r.define(name, .{ .data = .{ .index = index, .offset = 0, .weak_order = null } });
        }
        const live = fallback.live orelse continue;
        if (r.symbols.get(name)) |sym| if (sym == .code) continue;
        try r.define(name, .code);
        r.atoms.items[live.index].name = name;
        r.atoms.items[live.index].weak = .selected;
    }
    r.keepWinners();
    for (r.local_labels.items) |label| label.target.* = r.atoms.items[label.index].name;
    if (try r.lookup(entry) != .code) return error.WrongSymbolKind;
    for (initial) |a| for (a.calls) |call| {
        if (call.targetsCode() and call.weak_addend == null and try r.lookup(call.target) != .code) return error.WrongSymbolKind;
    };
    for (r.pending.items) |pending| {
        if (pending.discarded) continue;
        const sym = r.lookup(pending.target.*) catch |err| {
            if (!pending.weak) return err;
            continue;
        };
        if (sym == .code) {
            if (pending.kind == .data) return error.WrongSymbolKind;
            if (pending.delta != 0) return error.UnsupportedRelocation;
            if (pending.text) |ref| if (!ref.absolute()) {
                ref.kind = .call;
            };
        } else {
            if (pending.kind == .code) return error.WrongSymbolKind;
            const d = r.data.items[sym.data.index];
            const at = @as(i128, sym.data.offset) + pending.delta;
            // A stored C pointer can mark the end of an array without accessing it.
            if (at < 0 or at > d.size() or (at == d.size() and !pending.pointer) or at > std.math.maxInt(u32)) return error.UnsupportedRelocation;
            pending.target.* = d.name;
            pending.offset.* = @intCast(at);
        }
    }
    return .{ .atoms = r.atoms.items, .data = r.data.items, .arena = arena };
}

const Resolver = struct {
    // Member zero is the direct object itself. Number archive members in
    // scan order, including across consecutive archives in the same gap.
    const Order = struct {
        objects: usize,
        member: usize,

        fn before(a: Order, b: Order) bool {
            return if (a.objects == b.objects) a.member < b.member else a.objects < b.objects;
        }
    };
    const Member = struct { input: Input, order: Order };
    const Data = struct { index: usize, offset: u64, weak_order: ?Order };
    const Fallback = struct {
        // Cleared on inclusion even if another copy won the COMDAT group.
        first: ?Member,
        live: ?struct { order: Order, index: usize } = null,
        data: ?Data = null,
        common: bool = false,
        size: usize = 0,
        alignment: usize = 0,

        fn included(f: *Fallback, member: Member) void {
            if (f.first != null and f.first.?.order.member == member.order.member) f.first = null;
        }
    };
    const Symbol = union(enum) {
        provider: Member,
        // A live common pulls a section definition, never another common.
        needed: enum { section, any },
        code,
        weak,
        data: Data,
    };
    const Sections = std.AutoHashMapUnmanaged(u16, usize);

    gpa: Allocator,
    out: Allocator,
    archives: []const Input,
    current: ?archive.Reader = null,
    order: Order = .{ .objects = 0, .member = 0 },
    fallbacks: std.array_hash_map.String(Fallback) = .empty,
    symbols: std.StringHashMapUnmanaged(Symbol) = .empty,
    groups: std.StringHashMapUnmanaged(struct { order: Order, index: usize, begin: usize, end: usize }) = .empty,
    // SECTION relocations stay with their original span, even when a later
    // strong definition takes its name. Atom indices survive list growth.
    local_labels: std.ArrayList(struct { index: usize, target: *[]const u8 }) = .empty,
    needed: usize = 0,
    pending: std.ArrayList(struct {
        target: *[]const u8,
        offset: *u32,
        delta: i64,
        weak: bool,
        discarded: bool = false,
        text: ?*atom.TextReloc = null,
        kind: enum { code, data, either },
        pointer: bool = false,
    }) = .empty,
    atoms: std.ArrayList(atom.Atom) = .empty,
    data: std.ArrayList(atom.Data) = .empty,

    fn initialData(r: *Resolver, data: []const atom.Data) Error!void {
        try r.data.appendSlice(r.out, data);
        for (data, 0..) |d, index| {
            for (d.aliases) |alias| try r.define(alias, .{ .data = .{ .index = index, .offset = 0, .weak_order = null } });
            const def = d.public orelse if (std.mem.findScalar(u8, d.name, ':') == null)
                atom.Data.Export{ .name = d.name, .weak = false, .order = index }
            else
                continue;
            try r.define(def.name, .{ .data = .{
                .index = index,
                .offset = 0,
                .weak_order = if (def.weak) .{ .objects = 0, .member = def.order } else null,
            } });
        }
    }

    fn keepWinners(r: *Resolver) void {
        for (r.data.items, 0..) |*d, index| {
            const def = d.public orelse continue;
            if (r.symbols.get(def.name).?.data.index != index) d.public = null;
        }
    }

    fn define(r: *Resolver, name: []const u8, symbol: Symbol) Error!void {
        const slot = try r.symbols.getOrPut(r.gpa, name);
        if (slot.found_existing) switch (slot.value_ptr.*) {
            .needed => |need| {
                if (need == .section and symbol == .code) return error.DuplicateSymbol;
                r.needed -= 1;
            },
            .provider => {},
            .weak => if (symbol != .code) return error.DuplicateSymbol,
            .code => return error.DuplicateSymbol,
            .data => |old| switch (symbol) {
                .data => |d| if (d.weak_order) |order| {
                    const previous = old.weak_order orelse return;
                    if (!order.before(previous)) return;
                } else if (old.weak_order == null) return error.DuplicateSymbol,
                else => return error.DuplicateSymbol,
            },
        };
        slot.value_ptr.* = symbol;
    }

    // All labels in a section must address the same storage.
    fn sectionIndex(r: *Resolver, reader: *const elf_object.Reader, sections: *Sections, index: u16) Error!usize {
        const slot = try sections.getOrPut(r.gpa, index);
        if (slot.found_existing) return slot.value_ptr.*;
        const s = reader.sections[index];
        const kind: atom.Data.Kind = if (s.type == .NOBITS) .bss else if (s.flags.shf.WRITE) .data else .rodata;
        slot.value_ptr.* = r.data.items.len;
        try r.data.append(r.out, .{
            .name = try r.out.print(":{t}:{d}", .{ kind, r.data.items.len }),
            .public = null,
            .aliases = &.{},
            .kind = kind,
            .is_tls = false,
            .bytes = if (kind == .bss) &.{} else reader.bytes[s.offset..][0..s.size],
            .bss_size = if (kind == .bss) s.size else 0,
            .alignment = @max(1, s.addralign),
            .pointers = &.{},
        });
        return slot.value_ptr.*;
    }

    fn privateName(r: *Resolver, first: usize, section: u16) Error![]const u8 {
        return r.out.print(":text:{d}:{d}", .{ first, section });
    }

    fn include(r: *Resolver, member: Member, work: *std.ArrayList([]const u8)) Error!void {
        const input = member.input;
        var reader = try elf_object.Reader.init(input.bytes);
        var sections: Sections = .empty;
        defer sections.deinit(r.gpa);
        for (reader.symbols) |sym| {
            const name = try reader.dataName(sym) orelse continue;
            if (sym.shndx == std.elf.SHN_COMMON) {
                const candidate = try r.rememberFallback(name, member, true);
                candidate.included(member);
                candidate.size = @max(candidate.size, sym.size);
                candidate.alignment = @max(candidate.alignment, sym.value);
                // Zig marks a non-common provider live even without a load.
                const slot = try r.symbols.getOrPut(r.gpa, name);
                if (!slot.found_existing) {
                    slot.value_ptr.* = .{ .needed = .section };
                    r.needed += 1;
                }
                if (slot.value_ptr.* == .code or slot.value_ptr.* == .weak) return error.DuplicateSymbol;
                if (member.order.member != 0) {
                    if (slot.value_ptr.* == .provider or !candidate.common) try work.append(r.gpa, name);
                }
                continue;
            }
            const index = try r.sectionIndex(&reader, &sections, sym.shndx);
            const d: Data = .{
                .index = index,
                .offset = sym.value,
                .weak_order = if (sym.info.bind == .WEAK) member.order else null,
            };
            if (sym.info.bind == .WEAK and member.order.member != 0) {
                const candidate = try r.rememberFallback(name, member, false);
                candidate.included(member);
                if (candidate.data == null or member.order.before(candidate.data.?.weak_order.?)) candidate.data = d;
            } else try r.define(name, .{ .data = d });
        }
        // Append in reader order without inserting atoms between text spans:
        // assembler-resolved calls can cross their boundaries in either direction.
        const first = r.atoms.items.len;
        var weak_spans: std.StringHashMapUnmanaged(usize) = .empty;
        defer weak_spans.deinit(r.gpa);
        while (try reader.next()) |f| {
            var name = f.name;
            var atom_index = r.atoms.items.len;
            if (f.private) {
                name = try r.privateName(first, f.section);
            } else if (f.weak) {
                const candidate = try r.rememberFallback(f.name, member, false);
                candidate.included(member);
                if (f.comdat) {
                    // A backward pull can reveal an earlier live group. Each
                    // group owns a whole text section, so reuse its atom slot.
                    const slot = try r.groups.getOrPut(r.gpa, f.name);
                    if (slot.found_existing) {
                        const old = slot.value_ptr.*;
                        if (!member.order.before(old.order)) continue;
                        for (r.pending.items[old.begin..old.end]) |*p| p.discarded = true;
                        atom_index = old.index;
                    }
                    slot.value_ptr.* = .{ .order = member.order, .index = atom_index, .begin = r.pending.items.len, .end = undefined };
                }
                const span = try weak_spans.getOrPut(r.gpa, f.name);
                if (span.found_existing) return error.UnsupportedObject;
                span.value_ptr.* = atom_index;
                if (candidate.live == null or member.order.before(candidate.live.?.order)) {
                    candidate.live = .{ .order = member.order, .index = atom_index };
                }
                // A direct definition satisfies demand now, but only input
                // order among live copies decides which span gets the name.
                if (member.order.member == 0 and !r.symbols.contains(f.name)) try r.define(f.name, .weak);
                name = try r.out.print(":weak:{d}", .{atom_index});
            } else try r.define(f.name, .code);
            const aliases = try r.out.alloc(atom.Atom.Alias, f.aliases.len);
            for (f.aliases, aliases) |sym, *alias| {
                alias.* = .{ .name = std.mem.sliceTo(reader.strings[sym.name..], 0), .weak = false };
                try r.define(alias.name, .code);
            }
            if (reader.text_offsets) {
                // For text, the section index names the first contiguous span.
                const slot = try sections.getOrPut(r.gpa, f.section);
                if (!slot.found_existing) slot.value_ptr.* = atom_index;
            }
            var relaxed: ?[]u8 = null;
            var calls = f.calls;
            const refs = try r.out.alloc(atom.TextReloc, calls.entries.len);
            var count: usize = 0;
            for (f.calls.entries) |rel| {
                const call = calls.next().?;
                const sym = reader.symbols[rel.info.sym];
                const local = call.section == null and sym.info.bind == .LOCAL;
                if (local and sym.shndx != f.section) {
                    refs[count] = .call(try r.privateName(first, sym.shndx), call.offset);
                    count += 1;
                    continue;
                }
                if ((local or call.relax_mov) and relaxed == null) relaxed = try r.out.dupe(u8, f.code);
                if (local) {
                    // Same-section distances survive linking. Never look up a helper by name.
                    const delta = @as(i128, sym.value) - rel.offset - 4;
                    std.mem.writeInt(i32, relaxed.?[call.offset..][0..4], @intCast(delta), .little);
                    continue;
                }
                if (call.relax_mov) relaxed.?[call.offset - 2] = 0x8d; // lea instead of loading a GOT slot
                const ref = &refs[count];
                count += 1;
                ref.* = .{
                    .kind = switch (rel.info.type) {
                        @backingInt(std.elf.R_X86_64.@"32S") => .abs32s,
                        @backingInt(std.elf.R_X86_64.@"64") => .abs64,
                        else => if (call.section == null or sym.info.type == .FUNC) .call else .data,
                    },
                    .weak_addend = if (sym.info.bind == .WEAK and sym.shndx == std.elf.SHN_UNDEF) call.target_offset else null,
                    .target = call.target,
                    .offset = call.offset,
                    .trailing = call.trailing,
                    .target_offset = 0,
                };
                const section = call.section orelse 0;
                if (section != 0) {
                    const index = try r.sectionIndex(&reader, &sections, section);
                    ref.target = r.data.items[index].name;
                    ref.target_offset = @intCast(call.target_offset);
                } else if (sym.shndx == std.elf.SHN_UNDEF or elf_object.replaceableData(sym)) {
                    try r.pending.append(r.gpa, .{
                        .target = &ref.target,
                        .offset = &ref.target_offset,
                        .delta = call.target_offset,
                        .weak = ref.weak_addend != null,
                        .text = ref,
                        .kind = if (ref.kind == .call or sym.info.type == .FUNC) .code else if (sym.info.type == .NOTYPE and call.address) .either else .data,
                    });
                }
            }
            if (f.comdat) r.groups.getPtr(f.name).?.end = r.pending.items.len;
            if (atom_index == r.atoms.items.len) _ = try r.atoms.addOne(r.out);
            // Align the section once. Later spans carry their own padding.
            const alignment = if (reader.split or atom_index == first) @max(1, reader.sections[f.section].addralign) else 1;
            r.atoms.items[atom_index] = .{
                .name = name,
                .alignment = std.math.cast(u32, alignment) orelse return error.UnsupportedObject,
                .aliases = aliases,
                .weak = if (f.weak) .shadowed else null,
                .code = relaxed orelse f.code,
                .calls = refs[0..count],
                .file = Io.Dir.path.basename(input.name),
                .line = 1,
            };
        }
        if (try reader.bs2Lines()) |lines| {
            const address = dwarf.readLines(r.out, lines.bytes, r.atoms.items[first..]) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.InvalidObject,
            };
            if (address != lines.address) return error.InvalidObject;
        }
        for (reader.sections) |s| {
            const entries = try reader.dataRelas(s) orelse continue;
            const index = try r.sectionIndex(&reader, &sections, @intCast(s.info));
            if (r.data.items[index].pointers.len != 0) return error.UnsupportedRelocation;
            const refs = try r.out.alloc(atom.Pointer, entries.len);
            r.data.items[index].pointers = refs;
            for (entries, refs) |rel, *ref| {
                const sym = reader.symbols[rel.info.sym];
                if (rel.info.type == @backingInt(std.elf.R_X86_64.PC32)) {
                    const base = sections.get(sym.shndx) orelse return error.UnsupportedRelocation;
                    ref.* = .{
                        .offset = rel.offset,
                        .target = r.atoms.items[base].name,
                        .target_offset = @intCast(rel.addend),
                        .encoding = .pc32,
                    };
                    try r.local_labels.append(r.gpa, .{ .index = base, .target = &ref.target });
                } else if (try reader.textPointer(rel, !reader.sections[s.info].flags.shf.WRITE)) |helper| {
                    ref.* = .{
                        .encoding = .abs64,
                        .offset = rel.offset,
                        .target = if (helper.owner.info.bind == .LOCAL) try r.privateName(first, helper.owner.shndx) else std.mem.sliceTo(reader.strings[helper.owner.name..], 0),
                        .target_offset = helper.offset,
                    };
                    if (helper.owner.info.bind == .WEAK) {
                        const span = weak_spans.get(ref.target) orelse return error.UnsupportedRelocation;
                        try r.local_labels.append(r.gpa, .{ .index = span, .target = &ref.target });
                    }
                } else if (sym.shndx != std.elf.SHN_UNDEF and sym.info.type != .FUNC and !elf_object.replaceableData(sym)) {
                    const dest = try r.sectionIndex(&reader, &sections, sym.shndx);
                    ref.* = .{
                        .encoding = .abs64,
                        .offset = rel.offset,
                        .target = r.data.items[dest].name,
                        .target_offset = @intCast(@as(i128, sym.value) + rel.addend),
                    };
                } else {
                    ref.* = .{ .offset = rel.offset, .target = std.mem.sliceTo(reader.strings[sym.name..], 0), .encoding = .abs64, .target_offset = 0 };
                    if (sym.shndx != std.elf.SHN_UNDEF and sym.info.type == .FUNC) continue;
                    if (sym.shndx == std.elf.SHN_UNDEF and sym.info.bind == .WEAK) ref.weak_addend = rel.addend;
                    try r.pending.append(r.gpa, .{
                        .weak = ref.weak_addend != null,
                        .target = &ref.target,
                        .offset = &ref.target_offset,
                        .delta = rel.addend,
                        .pointer = true,
                        .kind = switch (sym.info.type) {
                            .FUNC => .code,
                            .OBJECT => .data,
                            .NOTYPE => .either,
                            else => unreachable,
                        },
                    });
                }
            }
        }
        // Zig extracts by symbol, even for `.globl f` or a discarded COMDAT.
        // Only surviving relocations require a definition after extraction.
        var i = reader.symbols.len;
        while (i != 0) {
            i -= 1;
            const sym = reader.symbols[i];
            if (sym.info.bind != .GLOBAL or sym.shndx != std.elf.SHN_UNDEF) continue;
            if (sym.name >= reader.strings.len or reader.strings[sym.name] == 0) return error.InvalidObject;
            try work.append(r.gpa, std.mem.sliceTo(reader.strings[sym.name..], 0));
        }
    }

    fn demand(r: *Resolver, name: []const u8) Error!void {
        const slot = try r.symbols.getOrPut(r.gpa, name);
        if (slot.found_existing and slot.value_ptr.* != .needed) return;
        if (!slot.found_existing) r.needed += 1;
        slot.value_ptr.* = .{ .needed = .any };
    }

    fn lookup(r: *Resolver, name: []const u8) Error!Symbol {
        const sym = r.symbols.get(name) orelse return error.MissingSymbol;
        if (sym == .needed or sym == .provider) return error.MissingSymbol;
        return sym;
    }

    fn extract(r: *Resolver, entry: []const u8, work: *std.ArrayList([]const u8)) Error!void {
        var entry_phase = false;
        var exhausted = false;
        while (true) {
            var provider: ?Member = null;
            if (work.pop()) |name| {
                const sym: Symbol = r.symbols.get(name) orelse .{ .needed = .any };
                if (sym == .provider) {
                    provider = sym.provider;
                } else if (sym != .needed) {
                    continue;
                } else if (exhausted) {
                    const candidate = r.fallbacks.get(name) orelse continue;
                    provider = candidate.first orelse continue;
                } else {
                    try r.demand(name);
                    // Entry extraction logically runs after all archives. Look
                    // up one name at a time so unused tails stay uninspected.
                    if (!entry_phase) continue;
                }
            } else if (r.needed == 0 or exhausted) {
                if (entry_phase) return;
                entry_phase = true;
                try work.append(r.gpa, entry);
                continue;
            }
            const input = provider orelse try r.scan() orelse {
                // Elf/file.zig:symbolRank gives every lazy strong provider
                // priority over every lazy weak one. Only settle outstanding
                // weak candidates after the last archive, in encounter order.
                // Even without weak candidates, the entry can still pull an
                // indexed member. Diagnose missing references after inclusion.
                exhausted = true;
                var i = r.fallbacks.count();
                while (i != 0) {
                    i -= 1;
                    const name = r.fallbacks.keys()[i];
                    const sym = r.symbols.get(name) orelse continue;
                    if (sym != .needed) continue;
                    if (sym.needed == .section and r.fallbacks.values()[i].common) continue;
                    try work.append(r.gpa, name);
                }
                continue;
            };
            try r.include(input, work);
        }
    }

    fn rememberFallback(r: *Resolver, name: []const u8, member: Member, common: bool) Error!*Fallback {
        const slot = try r.fallbacks.getOrPut(r.gpa, name);
        if (!slot.found_existing) slot.value_ptr.* = .{ .first = member, .common = common } else if (slot.value_ptr.common and !common) {
            slot.value_ptr.common = false;
            slot.value_ptr.first = member;
        }
        return slot.value_ptr;
    }

    fn remember(r: *Resolver, name: []const u8, member: Member) Error!bool {
        const slot = try r.symbols.getOrPut(r.gpa, name);
        if (!slot.found_existing) slot.value_ptr.* = .{ .provider = member };
        return slot.value_ptr.* == .needed;
    }

    fn scan(r: *Resolver) Error!?Member {
        while (true) {
            if (r.current == null) {
                if (r.archives.len == 0) return null;
                r.order.objects = r.archives[0].objects_before orelse std.math.maxInt(usize);
                r.current = try archive.Reader.init(r.archives[0].bytes);
                r.archives = r.archives[1..];
            }
            const member = try r.current.?.next() orelse {
                r.current = null;
                continue;
            };
            var reader = try elf_object.Reader.init(member.bytes);
            r.order.member += 1;
            const input: Member = .{ .input = .{ .name = member.name, .bytes = member.bytes }, .order = r.order };
            while (try reader.next()) |f| {
                if (f.weak) {
                    _ = try r.rememberFallback(f.name, input, false);
                } else if (!f.private and try r.remember(f.name, input)) return input;
                for (f.aliases) |sym| {
                    if (try r.remember(std.mem.sliceTo(reader.strings[sym.name..], 0), input)) return input;
                }
            }
            for (reader.symbols) |sym| {
                const name = try reader.dataName(sym) orelse continue;
                if (elf_object.replaceableData(sym)) {
                    _ = try r.rememberFallback(name, input, sym.shndx == std.elf.SHN_COMMON);
                } else if (try r.remember(name, input)) return input;
            }
        }
    }
};

// Two global functions: a ret, then a call at function offset 1 and a ret.
// The displacement starts at section offset 3, function offset 2.
fn fixture(first: u8, second: u8, target: u8) [520]u8 {
    var b: [520]u8 = @splat(0);
    @memcpy(b[0..7], "\x7fELF\x02\x01\x01");
    b[16] = 1;
    b[18] = 62;
    b[20] = 1;
    b[40] = 200;
    b[52] = 64;
    b[58] = 64;
    b[60] = 5;
    @memcpy(b[64..72], "\xc3\x90\xe8\x00\x00\x00\x00\xc3");
    b[73] = first;
    b[75] = second;
    b[77] = target;
    for ([_]usize{ 104, 128, 152 }, [_]u8{ 1, 3, 5 }) |at, name| {
        b[at] = name;
        b[at + 4] = 0x12;
    }
    b[110] = 1;
    b[120] = 1;
    b[134] = 1;
    b[136] = 1;
    b[144] = 7;
    b[176] = 3;
    b[184] = 4;
    b[188] = 3;
    std.mem.writeInt(i64, b[192..200], -4, .little);
    // Section type, flags, offset, size, link, info and entry size.
    const sections = [_][7]u8{
        .{ 1, 6, 64, 8, 0, 0, 0 },
        .{ 3, 0, 72, 8, 0, 0, 0 },
        .{ 2, 0, 80, 96, 2, 1, 24 },
        .{ 4, 0, 176, 24, 3, 1, 24 },
    };
    for (sections, 0..) |section, i| {
        for (section, [_]usize{ 4, 8, 24, 32, 40, 44, 56 }) |byte, field| {
            b[264 + i * 64 + field] = byte;
        }
    }
    return b;
}

fn header(comptime name: []const u8) *const [60]u8 {
    return std.fmt.comptimePrint("{s: <48}{s: <10}`\n", .{ name, "520" });
}

test "object-only libraries index weak definitions without interpreting relocations" {
    var a = fixture('w', 'a', 'z');
    a[108] = 0x22; // Weak function.
    a[184] = 1; // R_X86_64_64 in text, unsupported by the executable linker.
    const b = fixture('b', 'z', 'a');
    var inputs = [_]Input{ .{ .name = "one/part.o", .bytes = &a }, .{ .name = "two/part.o", .bytes = &b } };
    try testing.checkAllAllocationFailures(testing.allocator, checkArchive, .{&inputs});
    inputs[1].bytes = b[0..519];
    try testing.expectError(error.InvalidObject, writeArchive(testing.allocator, null, &inputs));
}

fn checkArchive(gpa: Allocator, inputs: []const Input) !void {
    const bytes = try writeArchive(gpa, null, inputs);
    defer gpa.free(bytes);
    try testing.expectEqualStrings("w\x00a\x00b\x00z\x00", bytes[88..96]);
    var reader = try archive.Reader.init(bytes);
    for (inputs) |input| try testing.expectEqualDeep(archive.Member{ .name = "part.o", .bytes = input.bytes }, (try reader.next()).?);
    try testing.expectEqual(null, try reader.next());
}

test "model two providers, direct, lazy or pulled independently, with a required or optional call" {
    // 3 placements x 2 bindings per provider x 2 caller bindings.
    for (0..72) |mask| {
        const optional = mask & 1 != 0;
        const weak_a = mask & 2 != 0;
        const weak_b = mask & 4 != 0;
        const placement_a = mask / 8 % 3;
        const placement_b = mask / 24;
        const lazy_a = placement_a != 0;
        const lazy_b = placement_b != 0;
        var caller = fixture('m', 'n', 't');
        var a = fixture('t', 'a', 'm');
        var b = fixture('t', 'b', 'm');
        if (optional) caller[156] = 0x20;
        if (weak_a) a[108] = 0x22;
        if (weak_b) b[108] = 0x22;
        const lib_a = std.elf.ARMAG ++ header("a.o/") ++ a;
        const lib_b = std.elf.ARMAG ++ header("b.o/") ++ b;
        var direct: [3]Input = undefined;
        var libs: [2]Input = undefined;
        direct[0] = .{ .name = "main.o", .bytes = &caller };
        var n: usize = 1;
        var l: usize = 0;
        for ([_]bool{ lazy_a, lazy_b }, [_][]const u8{ &a, &b }, [_][]const u8{ lib_a, lib_b }, [_][]const u8{ "a.o", "b.o" }) |lazy, obj, lib, name| {
            if (lazy) {
                libs[l] = .{ .name = "lib.a", .bytes = lib };
                l += 1;
            } else {
                direct[n] = .{ .name = name, .bytes = obj };
                n += 1;
            }
        }
        const pulls = [_]atom.TextReloc{ .call("a", 1), .call("b", 6) };
        const initial: atom.Atom = .{
            .name = "root",
            .file = "root.zig",
            .line = 1,
            .code = "\xe8....\xe8....",
            .calls = pulls[@intFromBool(placement_a != 2)..if (placement_b == 2) @as(usize, 2) else 1],
        };
        const result = resolve(testing.allocator, &.{initial}, direct[0..n], libs[0..l], "n");
        // Rank all providers to mark live members, then only the live ones.
        const demands_archive = !optional and lazy_a and lazy_b;
        const prefer_b = weak_a and !weak_b;
        const live_a = placement_a != 1 or (demands_archive and !prefer_b);
        const live_b = placement_b != 1 or (demands_archive and prefer_b);
        if (live_a and live_b and !weak_a and !weak_b) {
            try testing.expectError(error.DuplicateSymbol, result);
            continue;
        }
        var linked = try result;
        defer linked.deinit();
        const b_wins = live_b and (!live_a or prefer_b or (weak_a == weak_b and lazy_a and !lazy_b));
        const winner: ?[]const u8 = if (b_wins) "b.o" else if (live_a) "a.o" else null;
        const count: usize = @as(usize, @intFromBool(live_a)) + @intFromBool(live_b);
        try testing.expectEqual(3 + 2 * count, linked.atoms.len);
        var found: ?[]const u8 = null;
        for (linked.atoms) |item| if (std.mem.eql(u8, item.name, "t")) {
            try testing.expect(found == null);
            try testing.expectEqual(if (b_wins) weak_b else weak_a, item.weak == .selected);
            found = item.file;
        };
        try testing.expectEqualDeep(winner, found);
    }
}

// In input order, a, b and c each define t and call the next member's
// unique function. The last edge either closes the cycle or goes missing.
// Only the direct caller asks for t, so its first choice is independent of
// extraction order. The final choice depends on the whole reachable set.
const Ring = struct {
    direct: [3]bool,
    weak: [3]bool,
    optional: [3]bool,
    require_t: bool,
    broken: bool,
    entry: u8,

    const tags = "abc";
    const names = [_][]const u8{ "a.o", "b.o", "c.o" };
    const Outcome = struct { live: [3]bool, winner: ?usize };

    fn model(r: Ring) error{ DuplicateSymbol, MissingSymbol }!Outcome {
        var live = r.direct;
        if (r.require_t and std.mem.findScalar(bool, &live, true) == null) {
            // Zig's lazy strong definitions outrank even earlier weak ones.
            live[std.mem.findScalar(bool, &r.weak, false) orelse 0] = true;
        }
        for (tags, 0..) |tag, i| if (r.entry == tag) {
            live[i] = true;
        };
        // Three rounds suffice even when demand travels backwards.
        for (0..3) |_| {
            for (0..3) |i| {
                if (!live[i] or r.optional[i] or (i == 2 and r.broken)) continue;
                live[(i + 1) % 3] = true;
            }
        }
        var winner: ?usize = null;
        for (live, 0..) |included, i| {
            if (!included) continue;
            if (winner) |prev| {
                if (r.weak[i]) continue;
                if (!r.weak[prev]) return error.DuplicateSymbol;
            }
            winner = i;
        }
        if (live[2] and !r.optional[2] and r.broken) return error.MissingSymbol;
        return .{ .live = live, .winner = winner };
    }

    fn check(r: Ring, gpa: Allocator) !void {
        var caller = comptime fixture('m', 'n', 't');
        if (!r.require_t) caller[156] = 0x20;
        var direct: [4]Input = undefined;
        direct[0] = .{ .name = "main.o", .bytes = &caller };
        var n: usize = 1;
        var libs: [3]Input = undefined;
        var l: usize = 0;
        var storage: [3][std.elf.ARMAG.len + 60 + 520]u8 = undefined;
        inline for (tags, 0..) |tag, i| {
            const member = comptime fixture('t', tag, tags[(i + 1) % 3]);
            storage[i] = (std.elf.ARMAG ++ header(names[i] ++ "/") ++ member).*;
            const obj = storage[i][std.elf.ARMAG.len + 60 ..];
            if (i == 2 and r.broken) obj[77] = 'z';
            if (r.weak[i]) obj[108] = 0x22;
            if (r.optional[i]) obj[156] = 0x20;
            if (r.direct[i]) {
                direct[n] = .{ .name = names[i], .bytes = obj };
                n += 1;
            } else {
                libs[l] = .{ .name = "lib.a", .bytes = &storage[i], .objects_before = n };
                l += 1;
            }
        }
        const result = resolve(gpa, &.{}, direct[0..n], libs[0..l], &.{r.entry});
        const expected = r.model() catch |err| return testing.expectError(err, result);
        var linked = try result;
        defer linked.deinit();
        var actual: Outcome = .{ .live = @splat(false), .winner = null };
        var count: usize = 2;
        for (expected.live) |live| if (live) {
            count += 2;
        };
        try testing.expectEqual(count, linked.atoms.len);
        for (linked.atoms) |a| {
            for (names, 0..) |name, i| {
                if (!std.mem.eql(u8, a.file, name)) continue;
                if (std.mem.eql(u8, a.name, tags[i..][0..1])) {
                    actual.live[i] = true;
                    try testing.expectEqual(r.optional[i], a.calls[0].weak_addend != null);
                } else if (std.mem.eql(u8, a.name, "t")) {
                    try testing.expect(actual.winner == null);
                    actual.winner = i;
                    try testing.expectEqual(r.weak[i], a.weak == .selected);
                } else try testing.expect(a.weak == .shadowed);
            }
        }
        try testing.expectEqualDeep(expected, actual);
    }
};

test "model archive demand and live bindings around a three-object ring" {
    var bytes: [32768]u8 = undefined;
    var buffer = std.heap.FixedBufferAllocator.init(&bytes);
    for (0..8192) |mask| {
        buffer.reset();
        const r: Ring = .{
            .direct = .{ mask & 1 != 0, mask & 2 != 0, mask & 4 != 0 },
            .weak = .{ mask & 8 != 0, mask & 16 != 0, mask & 32 != 0 },
            .optional = .{ mask & 64 != 0, mask & 128 != 0, mask & 256 != 0 },
            .require_t = mask & 512 != 0,
            .broken = mask & 1024 != 0,
            .entry = "mabc"[mask >> 11],
        };
        errdefer print("ring {d}: {any}\n", .{ mask, r });
        try r.check(buffer.allocator());
    }
}

fn checkLiveWeak(gpa: Allocator) !void {
    // b pulls a backwards. Both supply a weak t; the earlier a wins even
    // though b was extracted first. A dormant strong t cannot displace it.
    var a = fixture('t', 'a', 'm');
    var b = fixture('t', 'b', 'a');
    a[108] = 0x22;
    b[108] = 0x22;
    const lib = std.elf.ARMAG ++ header("s.o/") ++ fixture('t', 's', '?') ++
        header("a.o/") ++ a ++ header("b.o/") ++ b;
    const direct = fixture('m', 'n', 'b');
    var result = try resolve(gpa, &.{}, &.{.{ .name = "main.o", .bytes = &direct }}, &.{.{ .name = "lib.a", .bytes = lib }}, "m");
    defer result.deinit();
    try testing.expectEqual(6, result.atoms.len);
    try testing.expectEqualStrings("b.o", result.atoms[2].file);
    try testing.expectEqualStrings("a.o", result.atoms[4].file);
    try testing.expectEqualStrings("t", result.atoms[4].name);
}

test "live weak ties follow archive order after backward extraction" {
    try testing.checkAllAllocationFailures(testing.allocator, checkLiveWeak, .{});
}

test "an earlier archive wins a weak tie only when another symbol pulls its member" {
    var a = fixture('t', 'a', 'm');
    var b = fixture('t', 'b', 'm');
    a[108] = 0x22;
    b[108] = 0x22;
    const lib = std.elf.ARMAG ++ header("a.o/") ++ a;
    for ([_]u8{ 'a', 't' }) |target| {
        const caller = fixture('m', 'n', target);
        const direct = [_]Input{ .{ .name = "main.o", .bytes = &caller }, .{ .name = "b.o", .bytes = &b } };
        for (0..3) |position| {
            var result = try resolve(testing.allocator, &.{}, &direct, &.{
                .{ .name = "lib.a", .bytes = lib, .objects_before = position },
            }, "m");
            defer result.deinit();
            try testing.expectEqual(if (target == 'a') @as(usize, 6) else 4, result.atoms.len);
            const winner: usize = if (target == 'a' and position < 2) 4 else 2;
            try testing.expectEqualStrings("t", result.atoms[winner].name);
            try testing.expect(result.atoms[winner].weak == .selected);
        }
    }
}

test "both callers bind to the earliest live weak COMDAT even when pulled backwards" {
    var a = fixture('t', 'a', 't') ++ @as([136]u8, @splat(0));
    a[60] = 7;
    a[108] = 0x22; // Weak signature in section 6.
    a[110] = 6;
    a[136] = 0;
    a[176] = 2;
    a[188] = 1;
    a[288] = 65;
    a[296] = 7;
    a[524] = 17; // SHT_GROUP linked to the symbol table.
    std.mem.writeInt(u64, a[544..552], 648, .little);
    a[552] = 8;
    a[560] = 3;
    a[564] = 1;
    a[576] = 4;
    @memcpy(a[584..648], a[264..328]);
    a[593] = 2; // SHF_GROUP
    a[608] = 64;
    a[616] = 1;
    a[648] = 1;
    a[652] = 6;
    var b = a;
    b[75] = 'b';
    b[64] = 0xcc;
    // A direct call pulls b before the entry pulls a, earlier in the archive.
    const hdr = std.fmt.comptimePrint("{s: <48}{s: <10}`\n", .{ "t.o/", "656" });
    const lib = std.elf.ARMAG ++ hdr ++ a ++ hdr ++ b;
    const direct = fixture('x', 'y', 'b');
    var result = try resolve(testing.allocator, &.{}, &.{.{ .name = "xy.o", .bytes = &direct }}, &.{.{ .name = "lib.a", .bytes = lib }}, "a");
    defer result.deinit();
    try testing.expectEqual(5, result.atoms.len);
    try testing.expectEqualSlices(u8, "\xc3", result.atoms[2].code);
    for (result.atoms[3..]) |caller| try testing.expectEqualDeep(atom.TextReloc.call("t", 2), caller.calls[0]);

    const strong = fixture('t', 's', 'a');
    const s: Input = .{ .name = "strong.o", .bytes = &strong };
    const weak: Input = .{ .name = "a.o", .bytes = &a };
    for ([_][2]Input{ .{ s, weak }, .{ weak, s } }) |inputs| {
        var linked = try resolve(testing.allocator, &.{}, &inputs, &.{}, "a");
        defer linked.deinit();
        var matches: usize = 0;
        for (linked.atoms) |item| {
            if (!std.mem.eql(u8, item.name, "t")) continue;
            try testing.expectEqualStrings("strong.o", item.file);
            matches += 1;
        }
        try testing.expectEqual(1, matches);
    }
    // COMDAT controls coalescing, not the rank of a lazy weak signature.
    const later = std.elf.ARMAG ++ header("strong.o/") ++ fixture('t', 's', 'x');
    const caller = fixture('x', 'y', 't');
    var ranked = try resolve(testing.allocator, &.{}, &.{.{ .name = "caller.o", .bytes = &caller }}, &.{
        .{ .name = "lib.a", .bytes = lib }, .{ .name = "later.a", .bytes = later },
    }, "y");
    defer ranked.deinit();
    try testing.expectEqual(4, ranked.atoms.len);
    try testing.expectEqualStrings("strong.o", ranked.atoms[2].file);
    for ([_]u8{ 5, 6 }) |section| {
        var bad = a;
        bad[500] = section;
        try testing.expectError(error.UnsupportedRelocation, elf_object.Reader.init(&bad));
    }
    for ([_]usize{ 108, 564, 593, 648, 652 }) |at| {
        var bad = a;
        bad[at] = 0;
        try testing.expectError(error.UnsupportedObject, elf_object.Reader.init(&bad));
    }
}

test "a discarded COMDAT can pull a provider without requiring one" {
    var a = fixture('a', 't', 'x') ++ @as([140]u8, @splat(0));
    a[60] = 7;
    a[132] = 0x22; // Weak t owns section 5, leaving a in section 1.
    a[134] = 5;
    a[136] = 0;
    a[176] = 2;
    @memcpy(a[520..584], a[264..328]);
    a[296] = 1;
    a[529] = 2; // AXG
    a[544] = 65;
    a[552] = 7;
    @memcpy(a[584..648], a[456..520]);
    a[592] = 0x40; // IG
    a[593] = 2;
    a[628] = 5;
    a[460] = 17; // SHT_GROUP, linked to symtab 3, signature 2.
    std.mem.writeInt(u64, a[480..488], 648, .little);
    a[488] = 12;
    a[500] = 2;
    a[512] = 4;
    a[648] = 1;
    a[652] = 5;
    a[656] = 6;
    var b = a;
    b[73] = 'b';
    b[77] = 'z'; // No provider for the discarded call.
    const lib = std.elf.ARMAG ++ header("x.o/") ++ fixture('x', 'y', 'a');
    const inputs = [_]Input{ .{ .name = "a.o", .bytes = &a }, .{ .name = "b.o", .bytes = &b } };
    var result = try resolve(testing.allocator, &.{}, &inputs, &.{.{ .name = "lib.a", .bytes = lib }}, "t");
    defer result.deinit();
    try testing.expectEqual(5, result.atoms.len);
    try testing.expectEqualStrings("t", result.atoms[1].name);
    try testing.expectEqualDeep(atom.TextReloc.call("x", 2), result.atoms[1].calls[0]);
    try testing.expectEqualStrings("x", result.atoms[3].name);

    // The losing group's undefined z still pulls the whole member, including
    // its conflicting definition of a. A weak undefined z leaves it dormant.
    const conflict = std.elf.ARMAG ++ header("z.o/") ++ fixture('z', 'a', 'b');
    const libs = [_]Input{ .{ .name = "lib.a", .bytes = lib }, .{ .name = "conflict.a", .bytes = conflict } };
    try testing.expectError(error.DuplicateSymbol, resolve(testing.allocator, &.{}, &inputs, &libs, "t"));
    b[156] = 0x22;
    var optional = try resolve(testing.allocator, &.{}, &inputs, &libs, "t");
    defer optional.deinit();
    try testing.expectEqual(5, optional.atoms.len);

    // Wrong target, missing SHF_GROUP, empty table or unsupported patch.
    for ([_]usize{ 628, 593, 616, 184 }, [_]u8{ 2, 0, 0, 1 }) |at, value| {
        var bad = a;
        bad[at] = value;
        try testing.expectError(error.UnsupportedRelocation, elf_object.Reader.init(&bad));
    }
    for ([_]u8{ 4, 5, 7 }) |index| {
        var bad = a;
        bad[656] = index;
        try testing.expectError(error.UnsupportedObject, elf_object.Reader.init(&bad));
    }
}

test "split text relocations call a private section which calls a global" {
    var b = fixture('h', 'a', 'a') ++ @as([160]u8, @splat(0));
    b[60] = 7;
    b[108] = 2; // local helper in section 5
    b[110] = 5;
    b[120] = 7;
    b[136] = 0;
    b[156] = 3; // unnamed section symbol
    b[152] = 0;
    b[158] = 5;
    b[176] = 2;
    b[288] = 65;
    b[296] = 7;
    @memcpy(b[520..584], b[264..328]);
    @memcpy(b[584..648], b[456..520]);
    std.mem.writeInt(u64, b[544..552], 648, .little);
    std.mem.writeInt(u64, b[608..616], 656, .little);
    b[628] = 5;
    @memcpy(b[648..655], b[65..72]);
    @memcpy(b[656..680], b[176..200]);
    b[668] = 2;
    const inputs = [_]Input{.{ .name = "split.o", .bytes = &b }};
    var result = try resolve(testing.allocator, &.{}, &inputs, &.{}, "a");
    defer result.deinit();
    try testing.expectEqual(2, result.atoms.len);
    const helper = result.atoms[0];
    try testing.expectEqualDeep(atom.TextReloc.call("a", 2), helper.calls[0]);
    try testing.expectEqualDeep(atom.TextReloc.call(helper.name, 2), result.atoms[1].calls[0]);
    for ([_][2]usize{
        .{ 628, 1 }, // duplicate relocation table
        .{ 656, 7 }, // orphan patch in the helper
        .{ 158, 1 }, // section without a local function
        .{ 192, 0xfd }, // call into the middle of the helper
    }) |change| {
        var bad = b;
        bad[change[0]] = @intCast(change[1]);
        try testing.expectError(error.UnsupportedRelocation, elf_object.Reader.init(&bad));
    }
}

test "PC32 calls stay within their object on either side of a private helper" {
    var a = fixture('h', 'a', 'h');
    a[108] = 2; // local h at 0, called from a at 1
    a[184] = 2; // PC32
    a[188] = 1;
    var b = a;
    b[75] = 'b';
    b[112] = 7; // local h after b
    b[136] = 0;
    b[176] = 2;
    @memcpy(b[64..72], "\x90\xe8....\xc3\xc3");
    const lib = std.elf.ARMAG ++ header("same.o/") ++ b ++ header("same.o/") ++ a;
    const archives = [_]Input{.{ .name = "lib.a", .bytes = lib }};
    try testing.expectError(error.MissingSymbol, resolve(testing.allocator, &.{}, &.{}, &archives, "h"));
    const main: atom.Atom = .{ .name = "m", .file = "m.zig", .line = 1, .code = "\xe8....\xe8....", .calls = &.{ .call("a", 1), .call("b", 6) } };
    var result = try resolve(testing.allocator, &.{main}, &.{}, &archives, "m");
    defer result.deinit();
    try testing.expectEqual(4, result.atoms.len);
    try testing.expectEqualStrings("\x90\xe8\x01\x00\x00\x00\xc3\xc3", result.atoms[1].code);
    try testing.expectEqualStrings("\xc3", result.atoms[2].code);
    try testing.expectEqualStrings("\x90\xe8\xf9\xff\xff\xff\xc3", result.atoms[3].code);
    for (result.atoms[1..]) |f| try testing.expectEqual(0, f.calls.len);

    // Taking h's address counts from the end of the LEA, just like a call.
    @memcpy(a[65..72], "\x48\x8d\x05....");
    a[176] = 4;
    var address = try resolve(testing.allocator, &.{}, &.{.{ .name = "a.o", .bytes = &a }}, &.{}, "a");
    defer address.deinit();
    try testing.expectEqualStrings("\x48\x8d\x05\xf8\xff\xff\xff", address.atoms[1].code);
    a[66] = 0x8b; // A load through that address is not a callback.
    try testing.expectError(error.UnsupportedRelocation, elf_object.Reader.init(&a));
}

test "private helpers do not provide archive symbols but their calls pull members" {
    var a = fixture('a', 'h', 'b');
    var b = fixture('b', 'h', 'a');
    a[132] = 2;
    b[132] = 2;
    const lib = std.elf.ARMAG ++ header("b.o/") ++ b ++ header("a.o/") ++ a;
    const archives = [_]Input{.{ .name = "lib.a", .bytes = lib }};
    try testing.expectError(error.MissingSymbol, resolve(testing.allocator, &.{}, &.{}, &archives, "h"));
    var result = try resolve(testing.allocator, &.{}, &.{}, &archives, "a");
    defer result.deinit();
    try testing.expectEqual(2, result.atoms.len);
    for (result.atoms, "ab", "ba") |f, name, target| {
        try testing.expectEqualStrings(&.{name}, f.name);
        try testing.expectEqualStrings("\xc3\x90\xe8\x00\x00\x00\x00\xc3", f.code);
        try testing.expectEqualDeep(atom.TextReloc.call(&.{target}, 3), f.calls[0]);
    }
}

fn checkResolution(gpa: Allocator) !void {
    const main = fixture('a', 'b', 'c');
    const lib = std.elf.ARMAG ++ header("unused.o/") ++ fixture('a', 'u', '?') ++
        header("early.o/") ++ fixture('e', 'f', 'b') ++
        header("other.o/") ++ fixture('e', 'g', '?');
    const last = std.elf.ARMAG ++ header("late.o/") ++ fixture('c', 'd', 'e') ++ "bad tail";
    var result = try resolve(gpa, &.{}, &.{.{ .name = "dir/main.o", .bytes = &main }}, &.{
        .{ .name = "lib.a", .bytes = lib },
        .{ .name = "last.a", .bytes = last },
    }, "b");
    defer result.deinit();
    try testing.expectEqual(6, result.atoms.len);
    try testing.expectEqual(0, result.data.len);
    for (result.atoms, "abcdef") |a, name| try testing.expectEqualStrings(&.{name}, a.name);
    try testing.expectEqualStrings("main.o", result.atoms[1].file);
    try testing.expectEqualStrings("late.o", result.atoms[2].file);
    try testing.expectEqualStrings("early.o", result.atoms[4].file);
    try testing.expect(result.atoms[1].code.ptr == main[65..].ptr);
    try testing.expect(result.atoms[1].calls[0].target.ptr == main[77..].ptr);
    try testing.expectEqualDeep(atom.TextReloc.call("c", 2), result.atoms[1].calls[0]);
}

test "whole members, backward dependencies, first provider, cycles and allocation failures" {
    try testing.checkAllAllocationFailures(testing.allocator, checkResolution, .{});
}

test "a symbol-only edge out of an archive cycle pulls the whole provider" {
    const root = fixture('m', 'n', 'b');
    const pair = fixture('a', 'b', 'c');
    var cycle = fixture('f', 'c', 'b');
    // Replace the first definition with `.globl f` or `.weak f`. Only b
    // has a relocation. The single remaining function spans all of .text.
    cycle[110] = 0;
    cycle[120] = 0;
    cycle[136] = 0;
    cycle[144] = 8;
    for ([_]bool{ false, true }) |weak| for ([_]u8{ 'a', 'x' }) |extra| {
        cycle[108] = if (weak) 0x20 else 0x10;
        const provider = fixture(extra, 'f', 'b');
        const inputs = [_]Input{
            .{ .name = "pair.o", .bytes = &pair },
            .{ .name = "cycle.o", .bytes = &cycle },
            .{ .name = "provider.o", .bytes = &provider },
        };
        // The root reaches the b <-> c component. Its only outgoing edge
        // reaches f exactly when strong, independently of member order.
        for (0..3) |i| for (1..3) |step| {
            const lib = try writeArchive(testing.allocator, null, &.{ inputs[i], inputs[(i + step) % 3], inputs[(i + 2 * step) % 3] });
            defer testing.allocator.free(lib);
            for (0..2) |position| {
                const result = resolve(testing.allocator, &.{}, &.{.{ .name = "root.o", .bytes = &root }}, &.{.{ .name = "lib.a", .bytes = lib, .objects_before = position }}, "m");
                if (!weak and extra == 'a') {
                    try testing.expectError(error.DuplicateSymbol, result);
                    continue;
                }
                var linked = try result;
                defer linked.deinit();
                try testing.expectEqual(if (weak) @as(usize, 5) else 7, linked.atoms.len);
            }
        };
    };
}

test "a direct reference selects the earlier provider before entry extraction" {
    const early = std.elf.ARMAG ++ header("early.o/") ++ fixture('x', 'u', 'y');
    var late = fixture('x', 'y', 'z');
    late[188] = 1; // y calls its own x, not an undefined symbol.
    const lib = std.elf.ARMAG ++ header("late.o/") ++ late;
    const archives = [_]Input{ .{ .name = "early.a", .bytes = early }, .{ .name = "late.a", .bytes = lib } };
    var result = try resolve(testing.allocator, &.{}, &.{}, &archives, "y");
    defer result.deinit();
    try testing.expectEqual(2, result.atoms.len);

    const direct = fixture('a', 'b', 'x');
    try testing.expectError(error.DuplicateSymbol, resolve(testing.allocator, &.{}, &.{.{ .name = "direct.o", .bytes = &direct }}, &archives, "y"));
}

test "an extracted definition satisfies later demands but cannot undo an earlier extraction" {
    const main: atom.Atom = .{ .name = "m", .file = "m.zig", .line = 1, .code = "\xe8....\xe8....", .calls = &.{ .call("b", 1), .call("c", 6) } };
    const a: Input = .{ .name = "a.a", .bytes = std.elf.ARMAG ++ header("a.o/") ++ fixture('a', 'u', 'm') };
    const ab: Input = .{ .name = "ab.a", .bytes = std.elf.ARMAG ++ header("ab.o/") ++ fixture('a', 'b', 'm') };
    const c: Input = .{ .name = "c.a", .bytes = std.elf.ARMAG ++ header("c.o/") ++ fixture('v', 'c', 'a') };
    var result = try resolve(testing.allocator, &.{main}, &.{}, &.{ a, ab, c }, "m");
    defer result.deinit();
    try testing.expectEqual(5, result.atoms.len);
    try testing.expectEqualStrings("ab.o", result.atoms[1].file);
    try testing.expectError(error.DuplicateSymbol, resolve(testing.allocator, &.{main}, &.{}, &.{ c, a, ab }, "m"));
    try testing.expectError(error.DuplicateSymbol, resolve(testing.allocator, &.{main}, &.{}, &.{ a, c, ab }, "m"));
}

test "backward references select lazy members in symbol order, not relocation order" {
    var load = externalLoad();
    load[77] = 'p';
    const direct = [_]Input{.{ .name = "load.o", .bytes = &load }};
    var p = pointers();
    p[628] = 2; // first slot points to d, second to c
    p[652] = 1;
    @memset(p[632..640], 0);
    @memset(p[656..664], 0);
    const prefix = std.elf.ARMAG ++ header("c.o/") ++ fixture('c', 'u', 'b') ++ header("cd.o/") ++ fixture('c', 'd', 'b') ++
        std.fmt.comptimePrint("{s: <48}{s: <10}`\n", .{ "p.o/", "664" });
    const conflict = prefix ++ p;
    try testing.expectError(error.DuplicateSymbol, resolve(testing.allocator, &.{}, &direct, &.{.{ .name = "lib.a", .bytes = conflict }}, "b"));
    p[104] = 3; // d now precedes c in the symbol table
    p[128] = 1;
    const lib = prefix ++ p;
    var result = try resolve(testing.allocator, &.{}, &direct, &.{.{ .name = "lib.a", .bytes = lib }}, "b");
    defer result.deinit();
    try testing.expectEqualStrings("cd.o", result.atoms[2].file);
}

test "entry can pull a member and call back into initial code; private data stays symbolic" {
    const lib = std.elf.ARMAG ++ header("entry.o/") ++ fixture('a', 'b', 'z');
    const initial: atom.Atom = .{
        .name = "z",
        .file = "z.zig",
        .line = 7,
        .code = "\x8b\x05\x00\x00\x00\x00\xc3",
        .calls = &.{.data("z.zig:x", 2, 0, 0)},
    };
    var result = try resolve(testing.allocator, &.{initial}, &.{}, &.{.{ .name = "lib.a", .bytes = lib }}, "b");
    defer result.deinit();
    try testing.expectEqual(3, result.atoms.len);
    try testing.expectEqualDeep(initial, result.atoms[0]);
}

test "only selected definitions conflict; report missing symbols and inspected input errors" {
    const gpa = testing.allocator;
    var bytes = fixture('a', 'b', 'c');
    const obj: Input = .{ .name = "main.o", .bytes = &bytes };
    const conflict = std.elf.ARMAG ++ header("conflict.o/") ++ fixture('c', 'a', 'b');
    try testing.expectError(error.DuplicateSymbol, resolve(gpa, &.{}, &.{obj}, &.{.{ .name = "lib.a", .bytes = conflict }}, "b"));
    try testing.expectError(error.MissingSymbol, resolve(gpa, &.{}, &.{obj}, &.{}, "b"));
    try testing.expectError(error.InvalidArchive, resolve(gpa, &.{}, &.{obj}, &.{obj}, "b"));
    try testing.expectError(error.ThinArchive, resolve(gpa, &.{}, &.{}, &.{.{ .name = "thin.a", .bytes = std.elf.ARMAG_THIN }}, "b"));
    bytes[184] = 1;
    try testing.expectError(error.UnsupportedRelocation, resolve(gpa, &.{}, &.{obj}, &.{}, "b"));
    bytes[18] = 3;
    try testing.expectError(error.UnsupportedObject, resolve(gpa, &.{}, &.{obj}, &.{}, "b"));
    bytes[0] = 0;
    try testing.expectError(error.InvalidObject, resolve(gpa, &.{}, &.{obj}, &.{}, "b"));
}

fn constantFixture(first: u8, second: u8, value: u8) [608]u8 {
    var b = fixture(first, second, 'x') ++ @as([88]u8, @splat(0));
    b[60] = 6;
    b[62] = 2;
    @memcpy(b[65..67], "\x8b\x05"); // mov disp32(%rip), %eax
    b[156] = 3; // STT_SECTION
    b[158] = 5;
    b[184] = 2; // PC32, section + 4
    std.mem.writeInt(i64, b[192..200], 0, .little);
    @memcpy(b[584..592], b[72..80]);
    @memcpy(b[592..600], ".rodata\x00");
    std.mem.writeInt(u64, b[352..360], 584, .little);
    b[360] = 16;
    b[520] = 8;
    b[524] = 1;
    b[528] = 2;
    std.mem.writeInt(u64, b[544..552], 600, .little);
    b[552] = 8;
    b[568] = 8;
    b[604] = value;
    return b;
}

fn externalLoad() [520]u8 {
    var b = fixture('a', 'b', 'x');
    @memcpy(b[65..72], "\x4c\x8b\x0d...."); // movq x@GOTPCREL(%rip), %r9
    b[156] = 0x10; // GLOBAL NOTYPE, undefined
    b[176] = 4;
    b[184] = 42; // R_X86_64_REX_GOTPCRELX
    return b;
}

fn dataOnly() [608]u8 {
    var b = constantFixture('c', 'd', 41);
    @memset(b[104..152], 0); // No functions or text relocations.
    b[488] = 0;
    b[156] = 0x11; // GLOBAL OBJECT x at section offset 4
    b[160] = 4;
    b[168] = 4;
    return b;
}

fn pointers() [664]u8 {
    var b = dataOnly() ++ @as([56]u8, @splat(0));
    b[589] = 'p'; // global p, two pointer slots
    b[160] = 0;
    b[168] = 16;
    b[552] = 16;
    b[104] = 1; // undefined c (function), d (untyped data)
    b[108] = 0x12;
    b[128] = 3;
    b[132] = 0x10;
    b[488] = 48;
    b[500] = 5;
    b[176] = 0;
    b[184] = 1;
    b[188] = 1;
    std.mem.writeInt(u64, b[480..488], 616, .little);
    @memcpy(b[616..640], b[176..200]);
    b[640] = 8;
    b[648] = 1;
    b[652] = 2;
    std.mem.writeInt(i64, b[656..664], -3, .little);
    return b;
}

fn checkPointers(gpa: Allocator) !void {
    const p = pointers();
    var d = dataOnly();
    d[589] = 'd';
    const lib = std.elf.ARMAG ++ std.fmt.comptimePrint("{s: <48}{s: <10}`\n", .{ "d.o/", "608" }) ++ d ++
        header("c.o/") ++ fixture('c', 'e', 'b') ++ "bad tail";
    var load = externalLoad();
    load[77] = 'p';
    var result = try resolve(gpa, &.{}, &.{
        .{ .name = "load.o", .bytes = &load }, .{ .name = "p.o", .bytes = &p },
    }, &.{.{ .name = "lib.a", .bytes = lib }}, "b");
    defer result.deinit();
    try testing.expectEqual(4, result.atoms.len);
    try testing.expectEqual(2, result.data.len);
    try testing.expectEqualDeep(@as([]const atom.Pointer, &.{
        .{ .target = "c", .offset = 0, .encoding = .abs64, .target_offset = 0 },
        .{ .target = result.data[1].name, .offset = 8, .encoding = .abs64, .target_offset = 1 },
    }), result.data[0].pointers);
}

test "pointer slots pull function and data providers from an archive" {
    try testing.checkAllAllocationFailures(testing.allocator, checkPointers, .{});
}

test "section and function pointers keep same-named helpers private to each object" {
    var a = pointers();
    a[108] = 2; // local c at .text + 6
    a[110] = 1;
    a[112] = 6;
    a[120] = 2;
    a[132] = 0x12; // global d owns the span
    a[134] = 1;
    a[144] = 4;
    a[156] = 3; // .text section symbol
    a[158] = 1;
    a[168] = 0;
    a[652] = 3;
    std.mem.writeInt(i64, a[656..664], 6, .little);
    var b = a;
    b[587] = 'e';
    const inputs = [_]Input{ .{ .name = "same.o", .bytes = &a }, .{ .name = "same.o", .bytes = &b } };
    {
        var result = try resolve(testing.allocator, &.{}, &inputs, &.{}, "d");
        defer result.deinit();
        try testing.expectEqual(2, result.atoms.len);
        try testing.expectEqual(2, result.data.len);
        for (result.data, "de") |d, name| {
            try testing.expectEqualDeep(@as([]const atom.Pointer, &.{
                .{ .target = &.{name}, .offset = 0, .encoding = .abs64, .target_offset = 6 },
                .{ .target = &.{name}, .offset = 8, .encoding = .abs64, .target_offset = 6 },
            }), d.pointers);
        }
    }
    // A read-only absolute table may target byte 7 inside the helper,
    // but not the padding before it or the byte past its end.
    a[656] = 7;
    {
        var labels = try resolve(testing.allocator, &.{}, inputs[0..1], &.{}, "d");
        defer labels.deinit();
        try testing.expectEqual(7, labels.data[0].pointers[1].target_offset);
        var writable = a;
        writable[528] = 3;
        @memcpy(writable[592..600], ".data\x00\x00\x00");
        try testing.expectError(error.UnsupportedRelocation, elf_object.Reader.init(&writable));
    }
    for ([_]u8{ 5, 8 }) |at| {
        a[656] = at;
        try testing.expectError(error.UnsupportedRelocation, elf_object.Reader.init(&a));
    }

    // Move the helper before both globals. Its span must still be private
    // and the two instances must refer to their own copy of the helper.
    for ([_]*[664]u8{ &a, &b }) |obj| {
        obj[112] = 0;
        obj[136] = 4;
        obj[656] = 0;
    }
    var leading = try resolve(testing.allocator, &.{}, &inputs, &.{}, "d");
    defer leading.deinit();
    try testing.expectEqual(4, leading.atoms.len);
    try testing.expect(!std.mem.eql(u8, leading.atoms[0].name, leading.atoms[2].name));
    for (leading.data, 0..) |d, i| {
        for (d.pointers) |pointer| {
            try testing.expectEqualStrings(leading.atoms[2 * i].name, pointer.target);
            try testing.expectEqual(0, pointer.target_offset);
        }
    }
}

test "both table encodings select the second private function section" {
    var b = pointers() ++ @as([7 * 64]u8, @splat(0));
    // Move the headers to make room for section 6, the second half of text.
    b[296] = 4;
    @memcpy(b[664..1048], b[200..584]);
    @memcpy(b[1048..1112], b[264..328]);
    std.mem.writeInt(u64, b[40..48], 664, .little);
    b[60] = 7;
    b[1072] = 68;
    b[108] = 3; // section symbol
    b[110] = 6;
    b[132] = 2; // local d
    b[134] = 1;
    b[144] = 4;
    b[156] = 2; // local p
    b[158] = 6;
    b[168] = 4;
    b[624] = 2; // PC32
    b[632] = 1;
    b[652] = 1; // absolute
    std.mem.writeInt(i64, b[656..664], 3, .little);
    const main: atom.Atom = .{ .name = "m", .file = "m.zig", .line = 1, .code = "\xc3", .calls = &.{} };
    var result = try resolve(testing.allocator, &.{main}, &.{.{ .name = "split.o", .bytes = &b }}, &.{}, "m");
    defer result.deinit();
    const target = result.atoms[2];
    try testing.expectEqualSlices(u8, b[68..72], target.code);
    try testing.expectEqualDeep(@as([]const atom.Pointer, &.{
        .{ .offset = 0, .target = target.name, .encoding = .pc32, .target_offset = 1 },
        .{ .offset = 8, .target = target.name, .encoding = .abs64, .target_offset = 3 },
    }), result.data[0].pointers);
}

test "adjacent PC32 slots keep the text base and the full RELA addend" {
    var b = pointers();
    b[108] = 3; // local .text section
    b[110] = 1;
    b[132] = 0x12; // global d
    b[134] = 1;
    b[144] = 1;
    b[156] = 0x12; // global p follows three bytes of padding
    b[158] = 1;
    b[160] = 4;
    b[168] = 4;
    b[624] = 2;
    b[632] = 5;
    b[640] = 4;
    b[648] = 2;
    b[652] = 1;
    std.mem.writeInt(i64, b[656..664], 11, .little); // case at byte 7, slot at +4
    const inputs = [_]Input{.{ .name = "switch.o", .bytes = &b }};
    var result = try resolve(testing.allocator, &.{}, &inputs, &.{}, "d");
    defer result.deinit();
    try testing.expectEqualSlices(u8, b[64..68], result.atoms[0].code);
    try testing.expectEqualSlices(u8, b[68..72], result.atoms[1].code);
    const slots = result.data[0].pointers;
    try testing.expectEqual(2, slots.len);
    for (slots, [_]u32{ 5, 11 }) |slot, addend| {
        try testing.expectEqual(.pc32, slot.encoding);
        try testing.expectEqualStrings("d", slot.target);
        try testing.expectEqual(addend, slot.target_offset);
    }
    b[132] = 0x22;
    const strong = fixture('d', 'x', 'p');
    var overridden = try resolve(testing.allocator, &.{}, &.{ inputs[0], .{ .name = "strong.o", .bytes = &strong } }, &.{}, "d");
    defer overridden.deinit();
    try testing.expect(!std.mem.eql(u8, "d", overridden.atoms[0].name));
    for (overridden.data[0].pointers) |slot| try testing.expectEqualStrings(overridden.atoms[0].name, slot.target);
    for ([_][2]usize{ .{ 640, 3 }, .{ 640, 13 }, .{ 656, 12 }, .{ 110, 5 }, .{ 652, 2 } }) |change| {
        var bad = b;
        bad[change[0]] = @intCast(change[1]);
        try testing.expectError(error.UnsupportedRelocation, elf_object.Reader.init(&bad));
    }
}

test "section and local object pointers can refer back to their own storage" {
    var b = pointers();
    b[108] = 3; // SECTION + 16, one past the table
    b[110] = 5;
    b[632] = 16;
    b[132] = 1; // LOCAL OBJECT at 3, addend -3
    b[134] = 5;
    b[136] = 3;
    const f = fixture('a', 'b', 'a');
    var result = try resolve(testing.allocator, &.{}, &.{
        .{ .name = "f.o", .bytes = &f }, .{ .name = "p.o", .bytes = &b },
    }, &.{}, "b");
    defer result.deinit();
    try testing.expectEqual(1, result.data.len);
    const d = result.data[0];
    try testing.expectEqualDeep(@as([]const atom.Pointer, &.{
        .{ .target = d.name, .offset = 0, .encoding = .abs64, .target_offset = 16 },
        .{ .target = d.name, .offset = 8, .encoding = .abs64, .target_offset = 0 },
    }), d.pointers);
    b[632] = 17;
    try testing.expectError(error.UnsupportedRelocation, elf_object.Reader.init(&b));
}

test "data demand ranks providers before ranking live definitions" {
    const Binding = enum(u8) { common, weak, strong };
    for (0..162) |mask| {
        const optional = mask & 1 != 0;
        const rank_a: Binding = @fromBackingInt(@intCast(mask / 2 % 3));
        const rank_b: Binding = @fromBackingInt(@intCast(mask / 6 % 3));
        const placement_a = mask / 18 % 3;
        const placement_b = mask / 54;
        const lazy_a = placement_a != 0;
        const lazy_b = placement_b != 0;
        var load = externalLoad();
        if (optional) load[156] = 0x20;
        var a = constantFixture('c', 'd', 41);
        var b = constantFixture('e', 'f', 0);
        for ([_]*[608]u8{ &a, &b }, [_]Binding{ rank_a, rank_b }, 0..) |obj, rank, i| {
            obj[156] = if (rank == .weak) 0x21 else 0x11;
            obj[160] = if (i == 0) 4 else 1;
            obj[168] = 4;
            if (rank == .common) {
                // zig cc emits both a NOBITS section and a reserved symbol index.
                @memcpy(obj[592..600], "COMMON\x00\x00");
                obj[524] = 8;
                obj[528] = 3;
                std.mem.writeInt(u16, obj[158..160], std.elf.SHN_COMMON, .little);
                obj[160] = if (i == 0) 128 else 8;
                obj[168] = if (i == 0) 8 else 40;
            }
            std.mem.writeInt(i64, obj[192..200], -3, .little); // load x + 1
        }
        b[601] = 73;
        var direct: [3]Input = undefined;
        direct[0] = .{ .name = "load.o", .bytes = &load };
        var lazy: [2]Input = undefined;
        var n: usize = 1;
        var m: usize = 0;
        for ([_]Input{ .{ .name = "a.o", .bytes = &a }, .{ .name = "b.o", .bytes = &b } }, [_]bool{ lazy_a, lazy_b }) |input, archived| {
            if (archived) {
                lazy[m] = input;
                m += 1;
            } else {
                direct[n] = input;
                n += 1;
            }
        }
        const lib = try writeArchive(testing.allocator, null, lazy[0..m]);
        defer testing.allocator.free(lib);
        const pulls = [_]atom.TextReloc{ .call("c", 1), .call("e", 6) };
        const root: atom.Atom = .{
            .name = "root",
            .file = "root.zig",
            .line = 1,
            .code = "\xe8....\xe8....",
            .calls = pulls[@intFromBool(placement_a != 2)..if (placement_b == 2) @as(usize, 2) else 1],
        };
        const result = resolve(testing.allocator, &.{root}, direct[0..n], &.{.{ .name = "lib.a", .bytes = lib }}, "a");
        // Zig marks through undefined symbols and from commons to section
        // definitions. A direct weak beats a lazy strong at this stage only.
        const provider_b = if ((rank_a == .common) != (rank_b == .common))
            rank_a == .common
        else if (lazy_a != lazy_b)
            lazy_a
        else
            @backingInt(rank_b) > @backingInt(rank_a);
        const pull = !optional or (placement_a != 1 and rank_a == .common and rank_b != .common) or
            (placement_b != 1 and rank_b == .common and rank_a != .common);
        const live_a = placement_a != 1 or (pull and !provider_b);
        const live_b = placement_b != 1 or (pull and provider_b);
        if (live_a and live_b and rank_a == .strong and rank_b == .strong) {
            try testing.expectError(error.DuplicateSymbol, result);
            continue;
        }
        var linked = try result;
        defer linked.deinit();
        const members = @as(usize, @intFromBool(live_a)) + @intFromBool(live_b);
        try testing.expectEqual(3 + 2 * members, linked.atoms.len);
        const ref = linked.atoms[2].calls[0];
        const common_a = live_a and rank_a == .common;
        const common_b = live_b and rank_b == .common;
        const common = (common_a or common_b) and !(live_a and !common_a or live_b and !common_b);
        const count = @as(usize, @intFromBool(live_a and !common_a)) + @intFromBool(live_b and !common_b) + @intFromBool(common);
        try testing.expectEqual(count, linked.data.len);
        try testing.expectEqual(optional, ref.weak_addend != null);
        if (count == 0) {
            try testing.expectEqualStrings("x", ref.target);
            continue;
        }
        const winner = for (linked.data) |d| {
            if (std.mem.eql(u8, d.name, ref.target)) break d;
        } else return error.MissingSymbol;
        if (common) {
            try testing.expectEqual(.bss, winner.kind);
            try testing.expectEqual(0, ref.target_offset);
            try testing.expectEqual(if (common_a) @as(usize, 128) else 8, winner.alignment);
            try testing.expectEqual(if (common_b) @as(usize, 40) else 8, winner.size());
        } else {
            const b_wins = live_b and (!live_a or @backingInt(rank_b) > @backingInt(rank_a) or (rank_a == rank_b and lazy_a and !lazy_b));
            try testing.expectEqual(if (b_wins) @as(u8, 73) else 41, winner.bytes[ref.target_offset]);
        }
        for (linked.atoms[3..]) |item| for (item.calls) |self| {
            try testing.expectEqualStrings(ref.target, self.target);
            try testing.expectEqual(ref.target_offset + 1, self.target_offset);
        };
    }
}

test "common pointer addends count from the selected storage, independent of alignment" {
    var p = pointers();
    p[108] = 0x11; // global common c
    std.mem.writeInt(u16, p[110..112], std.elf.SHN_COMMON, .little);
    p[112] = 64;
    p[120] = 4;
    p[632] = 4; // one past c
    p[652] = 1;
    std.mem.writeInt(i64, p[656..664], 0, .little);
    const f = fixture('a', 'b', 'a');
    var strong = dataOnly();
    strong[589] = 'c';
    const inputs = [_]Input{ .{ .name = "f.o", .bytes = &f }, .{ .name = "p.o", .bytes = &p }, .{ .name = "c.o", .bytes = &strong } };
    for (0..2) |override| {
        var linked = try resolve(testing.allocator, &.{}, inputs[0 .. 2 + override], &.{}, "a");
        defer linked.deinit();
        try testing.expectEqual(2, linked.data.len);
        for (linked.data[0].pointers, [_]u32{ 4, 0 }) |slot, addend| {
            try testing.expectEqualStrings(linked.data[1].name, slot.target);
            try testing.expectEqual(override * 4 + addend, slot.target_offset);
        }
    }
}

test "a named weak pointer follows the winner but a section pointer stays local" {
    var p = pointers();
    p[108] = 3; // local section
    p[110] = 5;
    p[132] = 0x21; // weak d at +7
    p[134] = 5;
    p[136] = 7;
    var d = dataOnly();
    d[589] = 'd';
    var load = externalLoad();
    load[77] = 'p';
    var linked = try resolve(testing.allocator, &.{}, &.{
        .{ .name = "load.o", .bytes = &load }, .{ .name = "p.o", .bytes = &p }, .{ .name = "d.o", .bytes = &d },
    }, &.{}, "a");
    defer linked.deinit();
    const slots = linked.data[0].pointers;
    try testing.expectEqualStrings(linked.data[0].name, slots[0].target);
    try testing.expectEqualStrings(linked.data[1].name, slots[1].target);
    try testing.expectEqual(1, slots[1].target_offset); // selected d at +4, addend -3
}

test "an unsupported weak data definition cannot silently resolve to zero" {
    var load = externalLoad();
    load[156] = 0x20;
    var data = dataOnly();
    data[156] = 0x21;
    data[157] = 2; // hidden visibility
    try testing.expectError(error.UnsupportedObject, resolve(testing.allocator, &.{}, &.{
        .{ .name = "load.o", .bytes = &load }, .{ .name = "data.o", .bytes = &data },
    }, &.{}, "a"));
}

test "pointer fields reject overlap, overrun, wrong kinds and overflowing addends" {
    for ([_][2]usize{ .{ 640, 7 }, .{ 640, 9 }, .{ 624, 10 }, .{ 632, 1 }, .{ 132, 0x21 } }) |change| {
        var b = pointers();
        b[change[0]] = @intCast(change[1]);
        try testing.expectError(error.UnsupportedRelocation, elf_object.Reader.init(&b));
    }
    var b = pointers();
    const f = fixture('c', 'e', 'c');
    var d = dataOnly();
    d[589] = 'd';
    const inputs = [_]Input{
        .{ .name = "p.o", .bytes = &b }, .{ .name = "f.o", .bytes = &f }, .{ .name = "d.o", .bytes = &d },
    };
    try testing.expectError(error.MissingSymbol, resolve(testing.allocator, &.{}, inputs[0..2], &.{}, "c"));
    b[108] = 0x11;
    try testing.expectError(error.WrongSymbolKind, resolve(testing.allocator, &.{}, &inputs, &.{}, "c"));
    b[108] = 0x10;
    for ([_]i64{ std.math.minInt(i64), -5, 5, std.math.maxInt(i64) }) |addend| {
        std.mem.writeInt(i64, b[656..664], addend, .little);
        try testing.expectError(error.UnsupportedRelocation, resolve(testing.allocator, &.{}, &inputs, &.{}, "c"));
    }
    // d occupies bytes 4..8. Both untyped and typed references can hold d + sizeof(d).
    std.mem.writeInt(i64, b[656..664], 4, .little);
    for ([_]u8{ 0x10, 0x11 }) |info| {
        b[132] = info;
        var result = try resolve(testing.allocator, &.{}, &inputs, &.{}, "c");
        defer result.deinit();
        try testing.expectEqual(8, result.data[0].pointers[1].target_offset);
    }
}

fn checkExternal(gpa: Allocator) !void {
    var b = dataOnly();
    b[524] = 8;
    b[528] = 3;
    @memcpy(b[592..600], ".bss.x\x00\x00");
    @memset(b[544..552], 0xff);
    const lib = std.elf.ARMAG ++ std.fmt.comptimePrint("{s: <48}{s: <10}`\n", .{ "x.o/", "608" }) ++ b ++
        header("load.o/") ++ externalLoad() ++ "bad tail";
    var result = try resolve(gpa, &.{}, &.{}, &.{.{ .name = "lib.a", .bytes = lib }}, "b");
    defer result.deinit();
    try testing.expectEqual(1, result.data.len);
    const d = result.data[0];
    try testing.expectEqual(.bss, d.kind);
    try testing.expectEqual(8, d.bss_size);
    try testing.expectEqual(0, d.bytes.len);
    const load = result.atoms[1];
    try testing.expectEqualStrings("\x4c\x8d\x0d....", load.code);
    try testing.expectEqual(0x8b, lib[8 + 60 + 608 + 60 + 66]);
    try testing.expectEqualDeep(atom.TextReloc.data(d.name, 3, 4, 0), load.calls[0]);
}

test "PIC load pulls an earlier data-only BSS member without touching the archive" {
    try testing.checkAllAllocationFailures(testing.allocator, checkExternal, .{});
}

test "selecting data pulls its member's calls and checks their kind" {
    var def = constantFixture('c', 'd', 41);
    def[110] = 0; // undefined c
    def[156] = 0x11; // global object x
    @memcpy(def[65..72], "\x90\xe8....\xc3");
    def[188] = 1; // d calls c
    std.mem.writeInt(i64, def[192..200], -4, .little);
    const load = externalLoad();
    const obj: Input = .{ .name = "load.o", .bytes = &load };
    const lib = std.elf.ARMAG ++ header("c.o/") ++ fixture('c', 'e', 'b') ++
        std.fmt.comptimePrint("{s: <48}{s: <10}`\n", .{ "x.o/", "608" }) ++ def;
    var result = try resolve(testing.allocator, &.{}, &.{obj}, &.{.{ .name = "lib.a", .bytes = lib }}, "b");
    defer result.deinit();
    try testing.expectEqual(5, result.atoms.len);
    for (result.atoms, "abdce") |a, name| try testing.expectEqualStrings(&.{name}, a.name);

    const call = fixture('a', 'b', 'x');
    try testing.expectError(error.WrongSymbolKind, resolve(testing.allocator, &.{}, &.{
        .{ .name = "call.o", .bytes = &call }, .{ .name = "x.o", .bytes = &def },
    }, &.{}, "b"));
}

test "external PC32 combines symbol and field offsets and rejects unresolved or conflicting labels" {
    const gpa = testing.allocator;
    var b = externalLoad();
    b[184] = 2;
    std.mem.writeInt(i64, b[192..200], -2, .little);
    @memcpy(b[65..68], "\x0f\xb6\x05"); // movzbl x+2(%rip), %eax
    const def = dataOnly();
    const obj: Input = .{ .name = "use.o", .bytes = &b };
    const data: Input = .{ .name = "def.o", .bytes = &def };
    {
        var result = try resolve(gpa, &.{}, &.{ obj, data }, &.{}, "b");
        defer result.deinit();
        try testing.expectEqual(6, result.atoms[1].calls[0].target_offset);
        try testing.expectEqual(41, result.data[0].bytes[4]);
    }
    try testing.expectError(error.MissingSymbol, resolve(gpa, &.{}, &.{obj}, &.{}, "b"));
    try testing.expectError(error.DuplicateSymbol, resolve(gpa, &.{}, &.{ obj, data, data }, &.{}, "b"));
    try testing.expectError(error.WrongSymbolKind, resolve(gpa, &.{}, &.{ obj, data }, &.{}, "x"));
    b[77] = 'a';
    try testing.expectError(error.WrongSymbolKind, resolve(gpa, &.{}, &.{obj}, &.{}, "b"));
    b[77] = 'x';
    {
        // Symbol at byte 4, addend -8 and RIP bias 4 address byte zero.
        std.mem.writeInt(i64, b[192..200], -8, .little);
        var first = try resolve(gpa, &.{}, &.{ data, obj }, &.{}, "b");
        defer first.deinit();
        try testing.expectEqual(0, first.atoms[1].calls[0].target_offset);
    }
    for ([_]i64{ std.math.minInt(i64), -9, 0, std.math.maxInt(i64) }) |addend| {
        std.mem.writeInt(i64, b[192..200], addend, .little);
        try testing.expectError(error.UnsupportedRelocation, resolve(gpa, &.{}, &.{ data, obj }, &.{}, "b"));
    }
}

test "GOT relaxation requires a 64-bit RIP-relative load with addend -4" {
    for ([_][2]usize{ .{ 65, 0x40 }, .{ 66, 0x89 }, .{ 67, 0x04 }, .{ 192, 0 } }) |change| {
        var b = externalLoad();
        b[change[0]] = @intCast(change[1]);
        try testing.expectError(error.UnsupportedRelocation, elf_object.Reader.init(&b));
    }
}

fn checkConstants(gpa: Allocator) !void {
    const a = constantFixture('a', 'b', 17);
    var b = constantFixture('c', 'd', 35);
    b[156] = 1; // Local OBJECT at offset 4 instead of a section addend.
    b[160] = 4;
    b[168] = 4;
    std.mem.writeInt(i64, b[192..200], -4, .little);
    var result = try resolve(gpa, &.{}, &.{
        .{ .name = "one/same.o", .bytes = &a }, .{ .name = "two/same.o", .bytes = &b },
    }, &.{}, "b");
    defer result.deinit();
    try testing.expectEqual(2, result.data.len);
    try testing.expect(!std.mem.eql(u8, result.data[0].name, result.data[1].name));
    for (result.data, [_]usize{ 1, 3 }, [_]u8{ 17, 35 }) |d, i, expected| {
        try testing.expectEqual(8, d.alignment);
        try testing.expectEqual(expected, d.bytes[4]);
        const ref = result.atoms[i].calls[0];
        try testing.expectEqualDeep(atom.TextReloc.data(d.name, 2, 4, 0), ref);
    }
}

test "same section index and basename in two objects stay distinct" {
    try testing.checkAllAllocationFailures(testing.allocator, checkConstants, .{});
}

test "unreferenced sanitizer constants leave the code-only path intact" {
    // zig cc -O0 -g -fsanitize-trap=undefined emits unused .rodata and
    // .rodata.str1.1 for int f(int a, int b) { return a*b+b; }.
    var b = constantFixture('a', 'b', 42) ++ @as([31]u8, @splat(0));
    // Replace the RELA table with a mergeable string section.
    b[456] = 16;
    b[460] = 1;
    b[464] = 0x32; // ALLOC | MERGE | STRINGS
    b[176] = 'x';
    b[488] = 2;
    b[496] = 0;
    b[500] = 0;
    b[504] = 1;
    b[512] = 1;
    @memcpy(b[608..624], b[584..600]);
    @memcpy(b[624..639], ".rodata.str1.1\x00");
    std.mem.writeInt(u64, b[352..360], 608, .little);
    b[360] = 31;
    var result = try resolve(testing.allocator, &.{}, &.{.{ .name = "trap.o", .bytes = &b }}, &.{}, "a");
    defer result.deinit();
    try testing.expectEqual(2, result.atoms.len);
    try testing.expectEqual(0, result.data.len);
}

test "two RIP loads share a constant pool with local NOTYPE labels" {
    var b = constantFixture('a', 'b', 42) ++ @as([64]u8, @splat(0));
    b[156] = 0;
    b[144] = 13;
    std.mem.writeInt(u64, b[288..296], 608, .little);
    b[296] = 14;
    @memcpy(b[608..622], "\xc3\x8b\x05....\x03\x0d....\xc3");
    std.mem.writeInt(u64, b[480..488], 624, .little);
    b[488] = 48;
    @memcpy(b[624..648], b[176..200]);
    @memcpy(b[648..672], b[176..200]);
    b[648] = 9;
    std.mem.writeInt(i64, b[664..672], -4, .little);
    var result = try resolve(testing.allocator, &.{}, &.{.{ .name = "pool.o", .bytes = &b }}, &.{}, "b");
    defer result.deinit();
    try testing.expectEqual(1, result.data.len);
    for (result.atoms[1].calls, [_]u32{ 4, 0 }) |ref, offset| {
        try testing.expectEqualStrings(result.data[0].name, ref.target);
        try testing.expectEqual(offset, ref.target_offset);
    }
}

test "absolute indexed data addresses use the symbol plus addend, not the next PC" {
    var b = constantFixture('a', 'b', 42);
    @memcpy(b[65..72], "\x8b\x04\x85...."); // mov table(,%rax,4), %eax
    b[176] = 4;
    b[184] = 11; // R_X86_64_32S
    b[192] = 3;
    const inputs = [_]Input{.{ .name = "index.o", .bytes = &b }};
    var result = try resolve(testing.allocator, &.{}, &inputs, &.{}, "b");
    defer result.deinit();
    const ref = result.atoms[1].calls[0];
    try testing.expectEqual(.abs32s, ref.kind);
    try testing.expectEqual(3, ref.offset);
    try testing.expectEqual(3, ref.target_offset);
    try testing.expectEqualStrings(result.data[0].name, ref.target);
    try testing.expectError(error.UnsupportedRelocation, resolve(testing.allocator, result.atoms, &.{}, &.{}, "b"));
    b[192] = 8;
    try testing.expectError(error.UnsupportedRelocation, elf_object.Reader.init(&b));
}

test "reject overwide absolute, PLT, call-to-data, out-of-range and rodata patches" {
    for ([_][2]usize{ .{ 184, 1 }, .{ 184, 4 }, .{ 66, 0xe8 }, .{ 192, 4 }, .{ 500, 5 } }) |change| {
        var b = constantFixture('a', 'b', 42);
        b[change[0]] = @intCast(change[1]);
        try testing.expectError(error.UnsupportedRelocation, resolve(testing.allocator, &.{}, &.{.{ .name = "a.o", .bytes = &b }}, &.{}, "b"));
    }
}

test "archive member stores an immediate in object-local data or NOBITS" {
    for ([_]atom.Data.Kind{ .data, .bss }) |kind| {
        var b = constantFixture('a', 'b', 42);
        b[528] = 3; // WRITE | ALLOC
        b[65] = 0xc6; // movb $7, disp32(%rip)
        b[71] = 7;
        std.mem.writeInt(i64, b[192..200], -5, .little);
        if (kind == .bss) {
            @memcpy(b[592..600], ".bss.x\x00\x00");
            b[524] = 8;
            @memset(b[544..552], 0xff); // No file range, even for the first byte.
            std.mem.writeInt(u64, b[552..560], 1 << 24, .little);
        } else {
            @memcpy(b[592..600], ".data.x\x00");
        }
        const lib = std.elf.ARMAG ++ std.fmt.comptimePrint("{s: <48}{s: <10}`\n", .{ "state.o/", "608" }) ++ b;
        var result = try resolve(testing.allocator, &.{}, &.{}, &.{.{ .name = "lib.a", .bytes = lib }}, "b");
        defer result.deinit();
        try testing.expectEqual(1, result.data.len);
        const d = result.data[0];
        try testing.expectEqual(kind, d.kind);
        try testing.expectEqual(8, d.alignment);
        if (kind == .bss) {
            try testing.expectEqual(0, d.bytes.len);
            try testing.expectEqual(1 << 24, d.bss_size);
        } else try testing.expectEqual(42, d.bytes[4]);
        try testing.expectEqualDeep(atom.TextReloc.data(d.name, 2, 0, 1), result.atoms[1].calls[0]);

        b[500] = 5;
        try testing.expectError(error.UnsupportedRelocation, elf_object.Reader.init(&b));
        b[500] = 1;
        b[568] = 3;
        try testing.expectError(error.InvalidObject, elf_object.Reader.init(&b));
        b[568] = 8;
        b[528] = 7; // W+X
        try testing.expectError(error.UnsupportedObject, elf_object.Reader.init(&b));
    }
}
