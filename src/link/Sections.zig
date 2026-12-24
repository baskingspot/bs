//! The output sections that programs name, with Zig's `linksection` or C's
//! section attribute.
//!
//! Such a section is a run of atoms of one `Atom.Section`, at the end of
//! that section, which the linker gives a header of its own and whose ends
//! `__start_<name>` and `__stop_<name>` are (`boundKey`). `order` moves the
//! atoms there, Zig's and the objects' alike, so the linkers' layout does
//! not know them; a link without named sections pays nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const Atom = @import("Atom.zig");
const SymbolKey = Atom.SymbolKey;
const Elf = @import("Elf.zig");

/// The section an atom is in, and the file and ZIR instruction that declare
/// it, which order a section's functions ("" and 0 for an object's). `zig`:
/// whether Zig code declares it, not an object.
pub const Place = struct { name: []const u8, path: []const u8, inst: u32, zig: bool };

pub const Places = std.AutoHashMapUnmanaged(SymbolKey, Place);

/// A named section in the output: its first and last atoms.
pub const Output = struct { name: []const u8, first: SymbolKey, last: SymbolKey };

pub fn boundKey(name: []const u8, bound: enum { start, stop }) SymbolKey {
    var h: std.crypto.auth.siphash.SipHash128(1, 3) = .init("bs section bound");
    h.update(@tagName(bound));
    h.update(name);
    return @fromBackingInt(@intCast(h.finalInt()));
}

/// The section whose start or end linkers define as `symbol`
/// (`__start_<name>`, `__stop_<name>`, `name` a C identifier), and its key.
pub fn boundOf(symbol: []const u8) ?struct { name: []const u8, key: SymbolKey } {
    const start = std.mem.cutPrefix(u8, symbol, "__start_");
    const name = start orelse std.mem.cutPrefix(u8, symbol, "__stop_") orelse return null;
    if (!isCIdentifier(name)) return null;
    return .{ .name = name, .key = if (start != null) boundKey(name, .start) else boundKey(name, .stop) };
}

fn isCIdentifier(name: []const u8) bool {
    if (name.len == 0 or std.ascii.isDigit(name[0])) return false;
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    return true;
}

const standard = [_][]const u8{ ".text", ".rodata", ".data", ".bss", ".tdata", ".tbss", ".data.rel.ro" };

/// Whether `name` is one the linker has anyway.
pub fn isStandard(name: []const u8) bool {
    for (standard) |s| if (std.mem.eql(u8, name, s)) return true;
    return false;
}

/// Whether the linker keeps an object's section `name`, as lld does, rather
/// than merge it into a standard one.
pub fn isKept(name: []const u8) bool {
    if (isStandard(name)) return false;
    for (standard ++ [_][]const u8{ ".gcc_except_table", ".lbss", ".ldata", ".lrodata", ".ltext", ".gnu.linkonce" }) |s| {
        if (std.mem.startsWith(u8, name, s) and (name.len == s.len or name[s.len] == '.')) return false;
    }
    return !std.mem.eql(u8, name, ".init") and !std.mem.eql(u8, name, ".fini");
}

/// The array `name` is a part of (`.init_array`, `.init_array.<n>`), or
/// null.
pub fn arrayOf(name: []const u8) ?Atom.Section {
    inline for (.{ .preinit_array, .init_array, .fini_array }) |kind| {
        const whole = "." ++ @tagName(kind);
        if (std.mem.startsWith(u8, name, whole) and (name.len == whole.len or name[whole.len] == '.')) return kind;
    }
    return null;
}

/// The kind of atom that puts a variable in Mach-O section `name`
/// (`segment,section`, and a type maybe): `.data` for those the linker
/// chooses between anyway, or null for one bs has not.
pub fn machoSection(name: []const u8) ?Atom.Section {
    var it = std.mem.splitScalar(u8, name, ',');
    const segment = it.first();
    const section = it.next() orelse return null;
    if (std.mem.eql(u8, segment, "__DATA") and std.mem.eql(u8, section, "__mod_init_func")) return .init_array;
    for ([_][2][]const u8{ .{ "__DATA", "__data" }, .{ "__DATA", "__const" }, .{ "__DATA", "__bss" }, .{ "__DATA_CONST", "__const" }, .{ "__TEXT", "__const" } }) |s| {
        if (std.mem.eql(u8, segment, s[0]) and std.mem.eql(u8, section, s[1])) return .data;
    }
    return null;
}

/// An init or fini array section's priority: `.init_array.<n>` is `n`,
/// and the plain `.init_array` comes after every numbered one, as in ld's
/// SORT_BY_INIT_PRIORITY. Null if `<n>` is no such number.
pub fn priority(name: []const u8) ?u32 {
    const dot = std.mem.findScalarPos(u8, name, 1, '.') orelse return 1 << 16;
    const n = std.fmt.parseInt(u16, name[dot + 1 ..], 10) catch return null;
    return n;
}

pub const Order = struct {
    /// The atoms' indices in the order the link takes them.
    atoms: []const u32,
    /// Those that a section of other kinds of data changes: all of a
    /// section's atoms are writable if one is, and in the file if one is.
    changed: std.AutoHashMapUnmanaged(usize, Atom),
    outputs: []const Output,
};

/// Orders the atoms of `input`, whose keys are distinct: those in no named
/// section, then the init and fini arrays by priority, an object's before
/// Zig's as lld's command line has them, then each named section's, by its
/// name. Atoms otherwise keep their order. `relocated`
/// says that the loader may write absolute addresses, which read-only
/// sections then cannot hold. A section starts aligned for all of its
/// atoms: its first one is. Fails if a section holds both code and data,
/// or thread-local and other data, after setting `mixed` to its name.
pub fn order(arena: Allocator, input: anytype, places: *const Places, relocated: bool, mixed: *[]const u8) error{ OutOfMemory, MixedSection }!Order {
    const Entry = struct { atom: u32, priority: u32, zig: bool };
    var rest: std.ArrayList(u32) = try .initCapacity(arena, input.len());
    var arrays: std.ArrayList(Entry) = .empty;
    var named: std.array_hash_map.String(std.ArrayList(u32)) = .empty;
    for (0..input.len()) |i_usize| {
        const i: u32 = @intCast(i_usize);
        const a = input.atom(i);
        const place = places.get(a.key);
        switch (a.section) {
            .preinit_array, .init_array, .fini_array => {
                try arrays.append(arena, .{ .atom = i, .priority = if (place) |p| priority(p.name) orelse 1 << 16 else 1 << 16, .zig = place != null and place.?.zig });
                continue;
            },
            else => {},
        }
        if (place == null or isStandard(place.?.name)) {
            rest.appendAssumeCapacity(i);
            continue;
        }
        const gop = try named.getOrPut(arena, place.?.name);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        try gop.value_ptr.append(arena, i);
    }
    std.sort.pdq(Entry, arrays.items, {}, struct {
        fn lt(_: void, a: Entry, b: Entry) bool {
            if (a.priority != b.priority) return a.priority < b.priority;
            return if (a.zig != b.zig) b.zig else a.atom < b.atom;
        }
    }.lt);
    for (arrays.items) |e| rest.appendAssumeCapacity(e.atom);
    named.sort(struct {
        names: []const []const u8,
        const Self = @This();
        pub fn lessThan(c: Self, a: usize, b: usize) bool {
            return std.mem.lessThan(u8, c.names[a], c.names[b]);
        }
    }{ .names = named.keys() });
    var changed: std.AutoHashMapUnmanaged(usize, Atom) = .empty;
    const outputs = try arena.alloc(Output, named.count());
    for (named.keys(), named.values(), outputs) |name, atoms, *out| {
        var kinds: std.EnumSet(Atom.Section) = .empty;
        var addresses = false;
        var alignment: std.mem.Alignment = .@"1";
        for (atoms.items) |i| {
            const a = input.atom(i);
            kinds.insert(a.section);
            alignment = alignment.max(a.alignment);
            addresses = addresses or a.relocs.len != 0;
        }
        const tls = kinds.contains(.tdata) or kinds.contains(.tbss);
        const kind: Atom.Section = if (kinds.count() == 1)
            if (kinds.contains(.rodata) and relocated and addresses) .data else input.atom(atoms.items[0]).section
        else if (tls) .tdata else .data;
        if (kinds.count() > 1 and (kinds.contains(.text) or (tls and kinds.count() != @as(usize, @intFromBool(kinds.contains(.tdata))) + @intFromBool(kinds.contains(.tbss))))) {
            mixed.* = name;
            return error.MixedSection;
        }
        for (atoms.items) |i| {
            const old = input.atom(i);
            var a: Atom = Elf.ref(&old).*;
            const start = i == atoms.items[0];
            if (a.section == kind and (!start or a.alignment == alignment)) continue;
            if (start) a.alignment = alignment;
            if (a.section.isZeroFill() and !kind.isZeroFill()) {
                const zeros = try arena.alloc(u8, @intCast(a.zero_fill));
                @memset(zeros, 0);
                a.bytes = zeros;
                a.zero_fill = 0;
            }
            a.section = kind;
            try changed.put(arena, i, a);
        }
        rest.appendSliceAssumeCapacity(atoms.items);
        out.* = .{ .name = name, .first = input.atom(atoms.items[0]).key, .last = input.atom(atoms.getLast()).key };
    }
    return .{ .atoms = rest.items, .changed = changed, .outputs = outputs };
}

/// The debug entries of atoms that `atoms` orders, in that order: entry `j`
/// is `of(j)`'s, ascending.
pub fn orderDebug(arena: Allocator, atoms: []const u32, debug_of: []const u32) Allocator.Error!struct { positions: []const u32, debug: []const u32 } {
    const positions = try arena.alloc(u32, atoms.len);
    for (atoms, 0..) |i, k| positions[i] = @intCast(k);
    const debug = try arena.alloc(u32, debug_of.len);
    for (debug, 0..) |*d, j| d.* = @intCast(j);
    const Context = struct { positions: []const u32, of: []const u32 };
    std.mem.sortUnstable(u32, debug, Context{ .positions = positions, .of = debug_of }, struct {
        fn lt(c: Context, a: u32, b: u32) bool {
            return c.positions[c.of[a]] < c.positions[c.of[b]];
        }
    }.lt);
    return .{ .positions = positions, .debug = debug };
}

test "the order of named sections" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Case = struct { name: []const u8, section: Atom.Section, at: ?[]const u8 };
    var atoms: std.ArrayList(Atom) = .empty;
    var places: Places = .empty;
    for ([_]Case{
        .{ .name = "late", .section = .init_array, .at = ".init_array" },
        .{ .name = "zero", .section = .bss, .at = "mixed" },
        .{ .name = "own", .section = .data, .at = ".data" },
        .{ .name = "early", .section = .init_array, .at = ".init_array.7" },
        .{ .name = "z", .section = .bss, .at = ".bss.z" },
        .{ .name = "constant", .section = .rodata, .at = "mixed" },
        .{ .name = "plain", .section = .text, .at = null },
    }) |c| {
        const zero_fill: u64 = if (c.section.isZeroFill()) 3 else 0;
        try atoms.append(arena, .{ .key = .fromName(c.name), .name = c.name, .section = c.section, .alignment = .@"1", .bytes = if (zero_fill != 0) "" else c.name, .zero_fill = zero_fill, .targets = &.{}, .relocs = &.{}, .unwind = .none });
        if (c.at) |at| try places.put(arena, .fromName(c.name), .{ .name = at, .path = "", .inst = 0, .zig = false });
    }
    var mixed: []const u8 = "";
    const o = try order(arena, Elf.AtomSlice{ .atoms = atoms.items, .debug_entries = &.{} }, &places, false, &mixed);
    var got: std.ArrayList(u8) = .empty;
    for (o.atoms) |i| {
        const a = o.changed.get(i) orelse atoms.items[i];
        try got.print(arena, "{s}:{t}:{d} ", .{ a.name, a.section, a.bytes.len });
    }
    try testing.expectEqualStrings("own:data:3 plain:text:5 early:init_array:5 late:init_array:4 z:bss:0 zero:data:3 constant:data:8 ", got.items);
    try testing.expectEqual(2, o.outputs.len);
    try testing.expectEqualStrings("mixed", o.outputs[1].name);
    try testing.expectEqual(SymbolKey.fromName("zero"), o.outputs[1].first);
    try testing.expectEqual(SymbolKey.fromName("constant"), o.outputs[1].last);

    try places.put(arena, .fromName("plain"), .{ .name = "mixed", .path = "", .inst = 0, .zig = false });
    try testing.expectError(error.MixedSection, order(arena, Elf.AtomSlice{ .atoms = atoms.items, .debug_entries = &.{} }, &places, false, &mixed));
    try testing.expectEqualStrings("mixed", mixed);
}
