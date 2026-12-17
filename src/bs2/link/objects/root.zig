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
    return .{ .atoms = r.atoms.items, .arena = arena };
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

    fn define(r: *Resolver, a: atom.Atom) Error!void {
        const slot = try r.symbols.getOrPut(r.gpa, a.name);
        if (slot.found_existing and slot.value_ptr.* == null) return error.DuplicateSymbol;
        slot.value_ptr.* = null;
        try r.atoms.append(r.out, a);
    }

    fn include(r: *Resolver, input: Input) Error!void {
        var reader = try elf_object.Reader.init(input.bytes);
        while (try reader.next()) |f| {
            var calls = f.calls;
            const refs = try r.out.alloc(atom.Rel32, calls.entries.len);
            for (refs) |*ref| {
                const call = calls.next().?;
                ref.* = .{ .kind = .call, .target = call.target, .offset = call.offset };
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
