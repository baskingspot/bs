//! Borrowed code, data and references. The producer keeps all slices alive
//! until linking completes. The linker patches the image, never these bytes.

const std = @import("std");
const testing = std.testing;

pub const TextReloc = struct {
    target: []const u8,
    /// First byte of the patch, relative to the start of the atom.
    offset: usize,
    /// Immediate bytes following a RIP-relative displacement.
    trailing: u3,
    /// Byte within the target data atom. Calls always target the entry.
    target_offset: u32,
    /// Calls and RIP-relative addresses count from the next instruction.
    /// A code address needs the function itself, never its PLT entry.
    /// Only imported text uses absolute addresses.
    /// Local-exec tpoff32 counts from the thread pointer, with no RIP bias.
    kind: enum { call, code_address, data, abs32s, abs64, tpoff32 },
    /// For an undefined weak symbol S = 0. Keep its signed addend for S + A.
    weak_addend: ?i64 = null,

    pub fn absolute(ref: TextReloc) bool {
        return ref.kind == .abs32s or ref.kind == .abs64;
    }

    pub fn targetsCode(ref: TextReloc) bool {
        return ref.kind == .call or ref.kind == .code_address;
    }

    pub fn call(target: []const u8, offset: usize) TextReloc {
        return .{ .kind = .call, .target = target, .offset = offset, .trailing = 0, .target_offset = 0 };
    }

    pub fn data(target: []const u8, offset: usize, target_offset: u32, trailing: u3) TextReloc {
        return .{ .kind = .data, .target = target, .offset = offset, .target_offset = target_offset, .trailing = trailing };
    }
};

/// An absolute address, or a signed 32-bit displacement from the field.
/// An absolute pointer may denote one past the end of a data atom.
/// For PC32 the target is the first span of an intact text section and
/// target_offset is the RELA addend, including any jump-table slot bias.
pub const Pointer = struct {
    offset: usize,
    target: []const u8,
    target_offset: u32,
    /// Imported absolute references can also name interior code labels.
    /// A typed callback must resolve to a function entry.
    encoding: enum { abs64, callback64, pc32 },
    weak_addend: ?i64 = null,
};

pub const Data = struct {
    pub const Kind = enum { rodata, data, bss };
    pub const Export = struct { name: []const u8, weak: bool, order: usize };

    name: []const u8,
    /// A public definition in addition to the literal's private identity.
    public: ?Export,
    aliases: []const []const u8,
    bytes: []const u8,
    kind: Kind,
    is_tls: bool,
    bss_size: usize,
    alignment: usize,
    pointers: []const Pointer,

    pub fn initialized(name: []const u8, kind: Kind, bytes: []const u8, alignment: usize, pointers: []const Pointer) Data {
        return .{ .name = name, .public = null, .aliases = &.{}, .kind = kind, .is_tls = false, .bytes = bytes, .alignment = alignment, .pointers = pointers, .bss_size = 0 };
    }

    pub fn rodata(name: []const u8, bytes: []const u8, alignment: usize) Data {
        return initialized(name, .rodata, bytes, alignment, &.{});
    }

    pub fn bss(name: []const u8, bss_size: usize, alignment: usize) Data {
        return .{ .name = name, .public = null, .aliases = &.{}, .kind = .bss, .is_tls = false, .bytes = &.{}, .alignment = alignment, .pointers = &.{}, .bss_size = bss_size };
    }

    pub fn size(d: Data) usize {
        return if (d.kind == .bss) d.bss_size else d.bytes.len;
    }

    pub fn symbol(d: Data) []const u8 {
        return if (d.public) |def| def.name else d.name;
    }

    pub fn validate(d: Data) !void {
        if (d.is_tls and d.kind == .rodata) return error.InvalidAtom;
        for (d.aliases) |alias| {
            if (!validName(alias) or std.mem.findScalar(u8, alias, ':') != null) return error.InvalidAtom;
        }
        if (d.public) |def| {
            if (!validName(def.name) or std.mem.findScalar(u8, def.name, ':') != null or
                std.mem.findScalar(u8, d.name, ':') == null) return error.InvalidAtom;
        }
        if ((d.kind == .bss) != (d.bytes.len == 0) or (d.kind == .bss) != (d.bss_size != 0) or
            !validName(d.name) or d.alignment == 0 or
            !std.math.isPowerOfTwo(d.alignment)) return error.InvalidAtom;
        var end: usize = 0;
        for (d.pointers) |p| {
            if (p.encoding == .callback64 and (p.target_offset != 0 or p.weak_addend != null)) return error.InvalidAtom;
            const width: usize = if (p.encoding == .pc32) 4 else 8;
            if (p.offset < end or p.offset > d.bytes.len or d.bytes.len - p.offset < width or
                !validName(p.target)) return error.InvalidAtom;
            end = p.offset + width;
        }
    }
};

fn validName(name: []const u8) bool {
    return name.len != 0 and std.mem.findScalar(u8, name, 0) == null;
}

pub const Atom = struct {
    pub const Row = struct { offset: usize, line_delta: u32 };
    pub const Location = struct { offset: usize, file: []const u8, line: u32 };
    pub const Alias = struct { name: []const u8, weak: bool };

    name: []const u8,
    /// Additional global names for exactly this function's span.
    aliases: ?[]const Alias = null,
    /// Optional byte alignment requested by the declaration or input section.
    alignment: ?u32 = null,
    code: []const u8,
    /// Calls and data references in patch order.
    calls: []const TextReloc,
    file: []const u8,
    line: u32,
    /// A losing weak span keeps its bytes under a private name, but
    /// contributes no symbol to the executable.
    weak: ?enum { selected, shadowed } = null,
    /// Changes after the entry row, relative to the atom's start and line.
    rows: ?[]const Row = null,
    /// First code offset at which the caller's return address is undefined.
    undefined_rip: ?usize = null,
    /// Object spans may include local functions from other files. Their
    /// changes use absolute source locations instead of declaration deltas.
    locations: ?[]const Location = null,

    /// First aligned address where this validated span fits in [cursor, limit).
    /// Use virtual addresses for executables and section offsets for objects.
    pub fn place(a: Atom, cursor: usize, limit: usize) !usize {
        const padding = (0 -% cursor) & ((a.alignment orelse 1) - 1);
        if (cursor > limit or padding > limit - cursor or a.code.len > limit - cursor - padding) return error.ImageTooLarge;
        return cursor + padding;
    }

    pub fn validate(a: Atom) !void {
        if (a.alignment) |alignment| if (alignment == 0 or !std.math.isPowerOfTwo(alignment)) return error.InvalidAtom;
        if (a.line == 0 or a.code.len == 0 or !validName(a.name)) return error.InvalidAtom;
        if (a.undefined_rip) |offset| if (offset >= a.code.len) return error.InvalidAtom;
        for (a.aliases orelse &.{}) |alias| {
            if (a.weak != null or !validName(alias.name) or std.mem.findScalar(u8, alias.name, ':') != null) return error.InvalidAtom;
        }
        var prev: usize = 0;
        for (a.rows orelse &.{}) |row| {
            if (row.offset <= prev or row.offset >= a.code.len or row.line_delta > std.math.maxInt(u32) - a.line) return error.InvalidAtom;
            prev = row.offset;
        }
        for (a.locations orelse &.{}) |loc| {
            if (loc.offset <= prev or loc.offset >= a.code.len or loc.line == 0) return error.InvalidAtom;
            prev = loc.offset;
        }
        var end: usize = 0;
        for (a.calls) |call| {
            if (call.kind == .tpoff32 and call.weak_addend != null) return error.InvalidCall;
            if (call.targetsCode() and call.target_offset != 0) return error.InvalidCall;
            if (call.kind != .data and call.trailing != 0) return error.InvalidCall;
            const width: usize = if (call.kind == .abs64) 8 else 4 + @as(usize, call.trailing);
            if (call.offset < end or call.offset > a.code.len or a.code.len - call.offset < width) return error.InvalidCall;
            end = call.offset + width;
        }
    }
};

test "code placement charges padding and bytes against the same bound" {
    var a: Atom = .{ .name = "f", .code = "abc", .calls = &.{}, .file = "a.zig", .line = 1 };
    for ([_]u32{ 0, 3, 12 }) |bad| {
        a.alignment = bad;
        try testing.expectError(error.InvalidAtom, a.validate());
    }
    for ([_]u32{ 1, 2, 16, 128 }) |alignment| {
        a.alignment = alignment;
        for (0..257) |cursor| {
            var expected = cursor;
            while (expected % alignment != 0) expected += 1;
            try testing.expectEqual(expected, try a.place(cursor, expected + 3));
            try testing.expectError(error.ImageTooLarge, a.place(cursor, expected + 2));
        }
        try testing.expectError(error.ImageTooLarge, a.place(std.math.maxInt(usize) - 1, std.math.maxInt(usize)));
    }
}

test "line rows stay inside the code and representable source lines" {
    var rows = [_]Atom.Row{ .{ .offset = 1, .line_delta = 1 }, .{ .offset = 2, .line_delta = 0 } };
    const a: Atom = .{ .name = "f", .code = "abc", .calls = &.{}, .file = "a.zig", .line = std.math.maxInt(u32) - 1, .rows = &rows };
    try a.validate();
    rows[1].line_delta = 2;
    try testing.expectError(error.InvalidAtom, a.validate());
    rows[1].line_delta = 0;
    for ([_]usize{ 0, 1, 3 }) |bad| {
        rows[1].offset = bad;
        try testing.expectError(error.InvalidAtom, a.validate());
    }
}

test "ordered displacement fields fit without overlap" {
    const offsets = [_]usize{ 0, 1, 3, 4, 5, 6, 7, 8, std.math.maxInt(usize) };
    for (offsets) |i| for (offsets) |j| {
        const a: Atom = .{ .name = "f", .code = &@as([10]u8, @splat(0)), .file = "a.zig", .line = 1, .calls = &.{
            .call("g", i), .call("f", j),
        } };
        if (i <= 2 and j >= i + 4 and j <= 6) try a.validate() else try testing.expectError(error.InvalidCall, a.validate());
    };
}

test "absolute addresses occupy eight disjoint file bytes each" {
    const offsets = [_]usize{ 0, 1, 7, 8, 9, 10, std.math.maxInt(usize) };
    for (offsets) |i| for (offsets) |j| {
        const d: Data = .initialized("p", .rodata, &@as([17]u8, @splat(0)), 1, &.{
            .{ .offset = i, .target = "g", .encoding = .abs64, .target_offset = 0 }, .{ .offset = j, .target = "p", .encoding = .abs64, .target_offset = 0 },
        });
        if (i <= 1 and j >= i + 8 and j <= 9) try d.validate() else try testing.expectError(error.InvalidAtom, d.validate());
    };
}
