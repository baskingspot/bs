//! Borrowed code, data and references. The producer keeps all slices alive
//! until linking completes. The linker patches the image, never these bytes.

const std = @import("std");
const testing = std.testing;

pub const Rel32 = struct {
    target: []const u8,
    /// First byte of the displacement, relative to the start of the atom.
    /// Both kinds are relative to the end of the instruction.
    offset: usize,
    /// Immediate bytes following a RIP-relative displacement.
    trailing: u3 = 0,
    /// Byte within the target data atom. Calls always target the entry.
    target_offset: u32 = 0,
    kind: enum { call, data },
};

/// An absolute 64-bit address in initialized data. Offsets are byte offsets
/// within the source and target atoms, respectively.
pub const Pointer = struct {
    offset: usize,
    target: []const u8,
    target_offset: u32 = 0,
};

pub const Data = struct {
    pub const Kind = enum { rodata, data, bss };

    name: []const u8,
    bytes: []const u8 = &.{},
    kind: Kind = .rodata,
    bss_size: usize = 0,
    alignment: usize,
    pointers: []const Pointer = &.{},

    pub fn size(d: Data) usize {
        return if (d.kind == .bss) d.bss_size else d.bytes.len;
    }

    pub fn validate(d: Data) !void {
        if ((d.kind == .bss) != (d.bytes.len == 0) or (d.kind == .bss) != (d.bss_size != 0) or
            !validName(d.name) or d.alignment == 0 or
            !std.math.isPowerOfTwo(d.alignment)) return error.InvalidAtom;
        var end: usize = 0;
        for (d.pointers) |p| {
            if (p.offset < end or p.offset > d.bytes.len or d.bytes.len - p.offset < 8 or
                !validName(p.target)) return error.InvalidAtom;
            end = p.offset + 8;
        }
    }
};

fn validName(name: []const u8) bool {
    return name.len != 0 and std.mem.findScalar(u8, name, 0) == null;
}

pub const Atom = struct {
    name: []const u8,
    code: []const u8,
    /// Calls and RIP-relative data references in displacement order.
    calls: []const Rel32,
    file: []const u8,
    line: u32,

    pub fn validate(a: Atom) !void {
        if (a.line == 0 or a.code.len == 0 or !validName(a.name)) return error.InvalidAtom;
        var end: usize = 0;
        for (a.calls) |call| {
            if (call.kind == .call and (call.target_offset != 0 or call.trailing != 0)) return error.InvalidCall;
            const width = 4 + @as(usize, call.trailing);
            if (call.offset < end or call.offset > a.code.len or a.code.len - call.offset < width) return error.InvalidCall;
            end = call.offset + width;
        }
    }
};

test "ordered displacement fields fit without overlap" {
    const offsets = [_]usize{ 0, 1, 3, 4, 5, 6, 7, 8, std.math.maxInt(usize) };
    for (offsets) |i| for (offsets) |j| {
        const a: Atom = .{ .name = "f", .code = &@as([10]u8, @splat(0)), .file = "a.zig", .line = 1, .calls = &.{
            .{ .offset = i, .target = "g", .kind = .call }, .{ .offset = j, .target = "f", .kind = .call },
        } };
        if (i <= 2 and j >= i + 4 and j <= 6) try a.validate() else try testing.expectError(error.InvalidCall, a.validate());
    };
}

test "absolute addresses occupy eight disjoint file bytes each" {
    const offsets = [_]usize{ 0, 1, 7, 8, 9, 10, std.math.maxInt(usize) };
    for (offsets) |i| for (offsets) |j| {
        const d: Data = .{ .name = "p", .alignment = 1, .bytes = &@as([17]u8, @splat(0)), .pointers = &.{
            .{ .offset = i, .target = "g" }, .{ .offset = j, .target = "p" },
        } };
        if (i <= 1 and j >= i + 8 and j <= 9) try d.validate() else try testing.expectError(error.InvalidAtom, d.validate());
    };
}
