//! Resolve code symbols before handing the combined atoms to the linker.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const archive = @import("archive");
const atom = @import("atom");
const elf_object = @import("elf_object");

pub const Input = struct { name: []const u8, bytes: []const u8 };

pub const Result = struct {
    atoms: []const atom.Atom,
    /// Referenced object-local sections for elf.linkWithData, in first-use order.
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
};

/// Include initial atoms and direct objects unconditionally. Resolve entry,
/// then calls in output order, pulling the first defining member in archive
/// order, including all its functions. Data references stay for linkWithData.
/// Reader errors propagate for every inspected member, even a non-match;
/// unvisited archive tails are not validated. Duplicate selected definitions
/// and missing code symbols fail. Failure frees all storage and changes no input.
/// Until Result.deinit keep input bytes, names and initial atoms' referenced
/// slices intact. The three outer input arrays may be discarded on return.
pub fn resolve(gpa: Allocator, initial: []const atom.Atom, objects: []const Input, archives: []const Input, entry: []const u8) Error!Result {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    var r: Resolver = .{ .gpa = gpa, .out = arena.allocator(), .archives = archives };
    defer r.symbols.deinit(gpa);
    for (initial) |a| try r.define(a);
    for (objects) |obj| try r.include(obj);
    try r.require(entry);
    // Including a member can move the atom list, but never a calls slice.
    var i: usize = 0;
    while (i < r.atoms.items.len) : (i += 1) {
        for (r.atoms.items[i].calls) |call| {
            if (call.kind == .call) try r.require(call.target);
        }
    }
    return .{ .atoms = r.atoms.items, .data = r.data.items, .arena = arena };
}

const Resolver = struct {
    gpa: Allocator,
    out: Allocator,
    archives: []const Input,
    current: ?archive.Reader = null,
    // null means defined, otherwise remember the earliest skipped provider
    // so a later reference can pull it without rescanning the archives.
    symbols: std.StringHashMapUnmanaged(?Input) = .empty,
    atoms: std.ArrayList(atom.Atom) = .empty,
    data: std.ArrayList(atom.Data) = .empty,

    fn define(r: *Resolver, a: atom.Atom) Error!void {
        const slot = try r.symbols.getOrPut(r.gpa, a.name);
        if (slot.found_existing and slot.value_ptr.* == null) return error.DuplicateSymbol;
        slot.value_ptr.* = null;
        try r.atoms.append(r.out, a);
    }

    fn include(r: *Resolver, input: Input) Error!void {
        var reader = try elf_object.Reader.init(input.bytes);
        var sections: std.AutoHashMapUnmanaged(u16, []const u8) = .empty;
        defer sections.deinit(r.gpa);
        while (try reader.next()) |f| {
            var calls = f.calls;
            const refs = try r.out.alloc(atom.Rel32, calls.entries.len);
            for (refs) |*ref| {
                const call = calls.next().?;
                if (call.section == 0) {
                    ref.* = .{ .kind = .call, .target = call.target, .offset = call.offset };
                    continue;
                }
                // Preserve pointer identity and alignment even for interior labels.
                const slot = try sections.getOrPut(r.gpa, call.section);
                if (!slot.found_existing) {
                    const s = reader.sections[call.section];
                    const kind: atom.Data.Kind = if (s.type == .NOBITS) .bss else if (s.flags.shf.WRITE) .data else .rodata;
                    const name = try r.out.print(":{t}:{d}", .{ kind, r.data.items.len });
                    try r.data.append(r.out, .{
                        .name = name,
                        .kind = kind,
                        .bytes = if (kind == .bss) &.{} else input.bytes[s.offset..][0..s.size],
                        .bss_size = if (kind == .bss) s.size else 0,
                        .alignment = @max(1, s.addralign),
                    });
                    slot.value_ptr.* = name;
                }
                ref.* = .{ .kind = .data, .target = slot.value_ptr.*, .offset = call.offset, .target_offset = call.target_offset, .trailing = call.trailing };
            }
            try r.define(.{
                .name = f.name,
                .code = f.code,
                .calls = refs,
                .file = Io.Dir.path.basename(input.name),
                .line = 1,
            });
        }
    }

    fn require(r: *Resolver, name: []const u8) Error!void {
        while (!r.symbols.contains(name)) {
            if (r.current == null) {
                if (r.archives.len == 0) return error.MissingSymbol;
                r.current = try archive.Reader.init(r.archives[0].bytes);
                r.archives = r.archives[1..];
            }
            const member = try r.current.?.next() orelse {
                r.current = null;
                continue;
            };
            var reader = try elf_object.Reader.init(member.bytes);
            while (try reader.next()) |f| {
                const slot = try r.symbols.getOrPut(r.gpa, f.name);
                if (!slot.found_existing) slot.value_ptr.* = .{ .name = member.name, .bytes = member.bytes };
            }
        }
        if (r.symbols.get(name).?) |provider| try r.include(provider);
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
    try testing.expectEqualDeep(atom.Rel32{ .kind = .call, .offset = 2, .target = "c" }, result.atoms[1].calls[0]);
}

test "whole members, backward dependencies, first provider, cycles and allocation failures" {
    try testing.checkAllAllocationFailures(testing.allocator, checkResolution, .{});
}

test "entry can pull a member and call back into initial code; data stays symbolic" {
    const lib = std.elf.ARMAG ++ header("entry.o/") ++ fixture('a', 'b', 'z');
    const initial: atom.Atom = .{
        .name = "z",
        .file = "z.zig",
        .line = 7,
        .code = "\x8b\x05\x00\x00\x00\x00\xc3",
        .calls = &.{.{ .kind = .data, .offset = 2, .target = "x" }},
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
        try testing.expectEqualDeep(atom.Rel32{ .kind = .data, .target = d.name, .offset = 2, .target_offset = 4 }, ref);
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

test "reject absolute, PLT, call-to-data, out-of-range and rodata patches" {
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
        try testing.expectEqualDeep(atom.Rel32{ .target = d.name, .kind = .data, .offset = 2, .trailing = 1 }, result.atoms[1].calls[0]);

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
