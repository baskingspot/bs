//! x86_64 packed struct fields occupy consecutive bits, least significant first.
//! Packed union fields overlap at bit zero and must agree on the width.
//! The backing integer constrains the total, never the individual offsets.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const Int = @import("types").Int;

/// A bit pointer still addresses the outer backing integer. Only its bit
/// offset advances, including when a projection crosses a byte boundary.
pub const Range = struct {
    offset: u16,
    host_size: u16,

    /// Layout already proved that this projection fits. The x86_64 host
    /// includes ABI padding, unlike the bit widths used to place fields.
    pub fn field(carrier: Int, offset: u16, target: *const std.Target) Range {
        return .{ .offset = offset, .host_size = carrier.abiSize(target) };
    }

    pub fn overrun(r: Range, width: u16) ?struct { edge: enum { starts, ends }, bits: u32 } {
        const limit = @as(u32, r.host_size) * 8;
        if (r.offset >= limit) return .{ .edge = .starts, .bits = r.offset - limit };
        const end = @as(u32, r.offset) + width;
        if (end > limit) return .{ .edge = .ends, .bits = end - limit };
        return null;
    }

    /// A field covering the entire host needs no bit extraction. Compare
    /// bit widths, not ABI sizes: a u3 still occupies only part of a byte.
    pub fn canonical(r: Range, width: u16) ?Range {
        if (r.offset == 0 and (r.host_size == 0 or @as(u32, r.host_size) * 8 == width)) return null;
        return r;
    }
};

test "a nested byte stays in the padded outer host" {
    const builtin = @import("builtin");
    if (builtin.zig_backend != .stage2_x86_64) return error.SkipZigTest;
    const Pair = packed struct { lo: u7, hi: u8 };
    const Host = packed struct { pad: u9, pair: Pair };
    const carrier = comptime try Int.init(.unsigned, @bitSizeOf(Host));
    const range = comptime Range.field(carrier, @bitOffsetOf(Host, "pair") + @bitOffsetOf(Pair, "hi"), &builtin.target);
    const host: Host = undefined;
    try testing.expect(@TypeOf(&host.pair.hi) == *align(@alignOf(Host):range.offset:range.host_size) const u8);
}

test "packed pointer range fits the host including its last bit" {
    for (1..9) |bytes| for (0..66) |offset| for (0..66) |width| {
        const range: Range = .{ .offset = @intCast(offset), .host_size = @intCast(bytes) };
        const excess = range.overrun(@intCast(width));
        try testing.expectEqual(offset + @max(1, width) <= bytes * 8, excess == null);
        if (excess) |e| {
            try testing.expectEqual(offset / 8 >= bytes, e.edge == .starts);
            try testing.expectEqual(if (e.edge == .starts) offset else offset + width, bytes * 8 + e.bits);
        }
    };
}

pub const Layout = struct {
    overlay: bool,
    // Keep the exact sum of all ZIR fields (u32 count, u16 widths) until
    // finish distinguishes a backing mismatch from an oversized inference.
    bits: ?u64 = null,

    pub fn place(l: *Layout, ty: Int) !u64 {
        const offset = if (l.overlay) 0 else l.bits orelse 0;
        if (l.overlay and l.bits != null and l.bits.? != ty.bits()) return error.TypeMismatch;
        l.bits = offset + ty.bits();
        return offset;
    }

    /// Check even the first variant against an explicit backing. Wait for
    /// a real field so an explicit backing cannot make an empty union valid.
    pub fn variant(l: *Layout, ty: Int, backing: ?Int) !void {
        std.debug.assert(l.overlay);
        if (l.bits == null) if (backing) |int| {
            _ = try l.place(int);
        };
        _ = try l.place(ty);
    }

    pub fn finish(l: Layout, backing: ?Int) !Int {
        if (l.overlay and l.bits == null) return error.EmptyUnion;
        const bits = l.bits orelse 0;
        if (backing) |ty| {
            if (ty.bits() != bits) return error.TypeMismatch;
            return ty;
        }
        return Int.init(.unsigned, std.math.cast(u16, bits) orelse return error.Overflow);
    }
};

test "packed struct widths count every bit before checking the backing" {
    const max = try Int.init(.unsigned, 65535);
    var layout: Layout = .{ .overlay = false };
    try testing.expectEqual(0, try layout.place(max));
    try testing.expectEqual(max, try layout.finish(null));
    const signed = try Int.init(.signed, 65535);
    try testing.expectEqual(signed, try layout.finish(signed));
    try testing.expectEqual(65535, try layout.place(max));
    try testing.expectEqual(131070, try layout.place(try Int.init(.unsigned, 1)));
    try testing.expectEqual(131071, layout.bits.?);
    try testing.expectError(error.Overflow, layout.finish(null));
    try testing.expectError(error.TypeMismatch, layout.finish(max));
}

/// Split a projection at word boundaries in both the backing and the field.
/// Reads and writes use the same pieces in opposite directions.
pub const Pieces = struct {
    offset: u16,
    bits: u16,
    done: u16,

    pub fn init(offset: u16, bits: u16) Pieces {
        return .{ .offset = offset, .bits = bits, .done = 0 };
    }

    pub const Piece = struct {
        host: u16,
        field: u16,
        mask: u64,

        pub fn hostMask(piece: Piece) u64 {
            return piece.mask << @as(u6, @truncate(piece.host));
        }
    };

    pub fn next(it: *Pieces) ?Piece {
        if (it.done == it.bits) return null;
        const host = it.offset + it.done;
        const n = @min(it.bits - it.done, 64 - host % 64, 64 - it.done % 64);
        const piece: Piece = .{ .host = host, .field = it.done, .mask = ~@as(u64, 0) >> @intCast(64 - n) };
        it.done += n;
        return piece;
    }
};

test "word pieces map every field bit once and leave neighbors alone" {
    for (0..64) |start| for (0..130) |width| {
        var pieces: Pieces = .init(@intCast(start), @intCast(width));
        var seen: u256 = 0;
        while (pieces.next()) |piece| {
            const n = @popCount(piece.mask);
            try testing.expect(n != 0 and piece.host % 64 + n <= 64 and piece.field % 64 + n <= 64);
            for (0..64) |bit| {
                if (piece.mask & (@as(u64, 1) << @intCast(bit)) == 0) continue;
                try testing.expectEqual(start + piece.field + bit, piece.host + bit);
                const flag = @as(u256, 1) << @intCast(piece.host + bit);
                try testing.expect(seen & flag == 0);
                seen |= flag;
            }
        }
        try testing.expectEqual(((@as(u256, 1) << @intCast(width)) - 1) << @intCast(start), seen);
    };
}

/// Aliases share one proof. Writes in the allocation block dominate later
/// reads. Writes in a branch prove initialization only within that block.
pub const Initialization = struct {
    block: usize,
    local_block: ?usize = null,
    written: []Word,
    missing_slot: ?u32 = null,
    has_full_store: bool = false,

    const Word = struct { known: u64 = 0, local: u64 = 0 };

    pub fn create(arena: Allocator, carrier: Int, block: usize) !*Initialization {
        const state = try arena.create(Initialization);
        state.* = .{ .block = block, .written = try arena.alloc(Word, @divCeil(@as(u32, carrier.bits()), 64)) };
        @memset(state.written, .{});
        return state;
    }

    pub fn write(state: *Initialization, offset: u16, bits: u16, block: usize, query: bool) void {
        if (query) return;
        if (block != state.block and state.local_block != block) {
            state.local_block = block;
            for (state.written) |*word| word.local = 0;
        }
        var pieces: Pieces = .init(offset, bits);
        while (pieces.next()) |piece| {
            const word = &state.written[piece.host / 64];
            if (block == state.block) word.known |= piece.hostMask() else word.local |= piece.hostMask();
        }
    }

    /// Even a conditional assignment can invalidate a previous proof.
    pub fn forget(state: *Initialization, offset: u16, bits: u16) void {
        state.missing_slot = null;
        var pieces: Pieces = .init(offset, bits);
        while (pieces.next()) |piece| {
            const word = &state.written[piece.host / 64];
            word.known &= ~piece.hostMask();
            word.local &= ~piece.hostMask();
        }
    }

    pub fn contains(state: Initialization, offset: u16, bits: u16, block: usize) bool {
        var pieces: Pieces = .init(offset, bits);
        while (pieces.next()) |piece| {
            const word = state.written[piece.host / 64];
            const mask = if (block == state.local_block) word.known | word.local else word.known;
            if (piece.hostMask() & ~mask != 0) return false;
        }
        return true;
    }

    pub fn empty(state: Initialization, block: usize) bool {
        for (state.written) |word| if (word.known != 0 or (block == state.local_block and word.local != 0)) return false;
        return true;
    }
};

test "overlapping writes prove only the bits written on every path" {
    const Event = struct { start: u16, end: u16, kind: enum { write, branch, query, forget } };
    const events = [_]Event{
        .{ .start = 0, .end = 64, .kind = .write },
        .{ .start = 61, .end = 129, .kind = .write },
        .{ .start = 129, .end = 131, .kind = .write },
        .{ .start = 0, .end = 131, .kind = .branch },
        .{ .start = 63, .end = 65, .kind = .query },
        .{ .start = 62, .end = 66, .kind = .forget },
        .{ .start = 131, .end = 131, .kind = .write },
    };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for (events) |a| for (events) |b| for (events) |c| {
        _ = arena.reset(.retain_capacity);
        const state = try Initialization.create(arena.allocator(), try Int.init(.unsigned, 131), 4);
        var known: [131]bool = @splat(false);
        var branch: [131]bool = @splat(false);
        for ([_]Event{ a, b, c }) |event| {
            if (event.kind == .forget) {
                state.forget(event.start, event.end - event.start);
                @memset(known[event.start..event.end], false);
                @memset(branch[event.start..event.end], false);
            } else {
                state.write(event.start, event.end - event.start, if (event.kind == .branch) 5 else 4, event.kind == .query);
                if (event.kind == .write) @memset(known[event.start..event.end], true);
                if (event.kind != .query) @memset(branch[event.start..event.end], true);
            }
            try testing.expectEqual(std.mem.allEqual(bool, &known, false), state.empty(6));
            try testing.expectEqual(std.mem.allEqual(bool, &branch, false), state.empty(5));
            for (events) |read| {
                const expected = std.mem.allEqual(bool, known[read.start..read.end], true);
                try testing.expectEqual(expected, state.contains(read.start, read.end - read.start, 6));
                try testing.expectEqual(std.mem.allEqual(bool, branch[read.start..read.end], true), state.contains(read.start, read.end - read.start, 5));
            }
        }
    };
}

pub const Value = struct {
    bits: u16,
    raw: u64,

    pub fn init(bits: u16) Value {
        return .{ .bits = bits, .raw = 0 };
    }

    /// Initialize each selected field once, at the offset returned by Layout.
    pub fn put(v: *Value, offset: u16, ty: Int, n: i128) !void {
        if (v.bits > 64 or offset > v.bits or ty.bits() > v.bits - offset) return error.UnsupportedDeclaration;
        if (!ty.fits(n)) return error.OutOfRange;
        if (ty.bits() == 0) return;
        const mask = (@as(i128, 1) << @intCast(ty.bits())) - 1;
        v.raw |= @as(u64, @intCast(n & mask)) << @intCast(offset);
    }

    pub fn cast(v: Value, to: Int) !i128 {
        if (v.bits != to.bits()) return error.InvalidBitCast;
        if (to.signedness() == .unsigned) return v.raw;
        const sign = @as(u64, 1) << @intCast(v.bits - 1);
        return @as(i128, v.raw ^ sign) - sign;
    }
};

test "all field patterns agree with Zig including signed boundaries" {
    const P = packed struct(i8) { x: i3, y: bool, z: u4 };
    var layout: Layout = .{ .overlay = false };
    const x = try Int.init(.signed, 3);
    const y = try Int.init(.unsigned, 1);
    const z = try Int.init(.unsigned, 4);
    const a: u16 = @intCast(try layout.place(x));
    const b: u16 = @intCast(try layout.place(y));
    const c: u16 = @intCast(try layout.place(z));
    const backing = try layout.finish(try Int.init(.signed, @bitSizeOf(P)));
    for (0..256) |n| {
        const p: P = @bitCast(@as(u8, @intCast(n)));
        var v: Value = .init(backing.bits());
        try v.put(c, z, p.z);
        try v.put(a, x, p.x);
        try v.put(b, y, @intFromBool(p.y));
        try testing.expectEqual(n, try v.cast(try Int.init(.unsigned, 8)));
        try testing.expectEqual(@as(i8, @bitCast(p)), try v.cast(try Int.init(.signed, 8)));
    }
}

test "full carrier and rejected fields" {
    var v: Value = .init(64);
    const wide = try Int.init(.unsigned, 64);
    try testing.expectError(error.OutOfRange, v.put(0, wide, -1));
    try v.put(0, wide, std.math.maxInt(u64));
    try v.put(64, try Int.init(.unsigned, 0), 0);
    try testing.expectEqual(-1, try v.cast(try Int.init(.signed, 64)));
    try testing.expectError(error.UnsupportedDeclaration, v.put(1, wide, 0));
}

test "union width comes from every variant, including zero-bit variants" {
    var u: Layout = .{ .overlay = true };
    try testing.expectError(error.EmptyUnion, u.finish(null));
    const signed = try Int.init(.signed, 13);
    try testing.expectError(error.EmptyUnion, u.finish(signed));
    try testing.expectError(error.TypeMismatch, u.variant(try Int.init(.unsigned, 12), signed));
    u = .{ .overlay = true };
    try testing.expectEqual(0, try u.place(signed));
    try testing.expectEqual(0, try u.place(signed.magnitude()));
    try testing.expectEqual(signed.magnitude(), try u.finish(null));
    try testing.expectEqual(signed, try u.finish(signed));
    const zero = try Int.init(.unsigned, 0);
    try testing.expectError(error.TypeMismatch, u.finish(zero));
    u = .{ .overlay = true };
    try testing.expectEqual(0, try u.place(zero));
    try testing.expectError(error.TypeMismatch, u.place(signed));
}
