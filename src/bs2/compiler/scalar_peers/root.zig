//! Fold one nonempty peer list in source order. Discard the fold on error.

const testing = @import("std").testing;

const ir = @import("ir");
const Int = @import("types").Int;
const Number = @import("wide_literal").Number;

pub const Peer = union(enum) {
    boolean,
    integer: Int,
    float: ir.Width,
    int_literal,
    float_literal,
    unsupported,
};

pub const Peers = struct {
    boolean: ?bool = null,
    float_width: ?ir.Width = null,
    float_literal: bool = false,
    widest: ?Int = null,
    signed_bits: u16 = 0,
    unsigned_bits: u16 = 0,
    known: bool = false,

    pub const empty: Peers = .{};

    pub fn add(peers: *Peers, peer: Peer, known: bool) !void {
        if (peer == .float_literal) {
            peers.float_literal = true;
            return;
        }
        if (peer == .float) {
            if (peers.boolean == true) return error.TypeMismatch;
            const width = peer.float;
            if (peers.float_width == null or @backingInt(width) > @backingInt(peers.float_width.?)) peers.float_width = width;
            return;
        }
        const boolean = peer == .boolean;
        if (boolean and peers.float_width != null) return error.TypeMismatch;
        if (peers.boolean) |prev| if (prev != boolean) return error.TypeMismatch;
        if (peer == .unsupported) return error.UnsupportedSignature;
        peers.boolean = boolean;
        peers.known = peers.known or known;
        if (peer != .integer) return;
        const ty = peer.integer;
        // Known integers participate in integer width selection, but only
        // runtime ranges constrain a float peer. Coercion checks the value.
        if (!known) {
            const bits = if (ty.signedness() == .signed) &peers.signed_bits else &peers.unsigned_bits;
            bits.* = @max(bits.*, ty.bits());
        }
        if (peers.widest == null or ty.bits() > peers.widest.?.bits()) peers.widest = ty;
    }

    pub fn checkFloat(peers: Peers, comptime F: type) !void {
        const precision = Number.floatPrecision(F);
        if (peers.boolean == true or peers.unsigned_bits > precision or peers.signed_bits > precision + 1) return error.TypeMismatch;
    }

    pub fn result(peers: Peers) !Peer {
        if (peers.float_width) |width| {
            switch (width) {
                inline .word, .dword, .qword => |w| try peers.checkFloat(ir.FloatType(w)),
                .byte => unreachable,
            }
            return .{ .float = width };
        }
        if (peers.float_literal) {
            if (peers.widest != null or peers.boolean == true) return error.TypeMismatch;
            return .float_literal;
        }
        if (peers.boolean.?) return .boolean;
        // Zig 0.17 keeps the first widest integer if any peer is known.
        if (!peers.known and peers.signed_bits != 0 and peers.signed_bits <= peers.unsigned_bits) return error.UnsupportedMixedSign;
        return .{ .integer = peers.widest orelse return .int_literal };
    }
};

/// Keep witnesses for a failed float range check without re-evaluating
/// operands. A later, wider float can still make the entire list valid.
pub const FloatSites = struct {
    float: ?usize = null,
    integer: ?struct { index: usize, ty: Int } = null,

    pub fn add(sites: *FloatSites, peers: *Peers, index: usize, peer: Peer, known: bool) !void {
        const width = peers.float_width;
        try peers.add(peer, known);
        if (peers.float_width != width) sites.float = index;
        if (peer == .integer and !known) {
            if (sites.integer) |prev| if (precision(prev.ty) >= precision(peer.integer)) return;
            sites.integer = .{ .index = index, .ty = peer.integer };
        }
    }

    fn precision(ty: Int) u16 {
        return ty.bits() -| @as(u16, @intFromBool(ty.signedness() == .signed));
    }
};

test "float conflict sites exclude known integers and follow widening" {
    var peers: Peers = .empty;
    var sites: FloatSites = .{};
    try sites.add(&peers, 0, .{ .integer = .c_int }, false);
    try sites.add(&peers, 1, .{ .float = .word }, false);
    try sites.add(&peers, 2, .{ .integer = .c_uint }, false);
    try sites.add(&peers, 3, .{ .float = .dword }, false);
    try sites.add(&peers, 4, .{ .integer = .usize }, true);
    try testing.expectError(error.TypeMismatch, peers.result());
    try testing.expectEqual(2, sites.integer.?.index);
    try testing.expectEqual(3, sites.float.?);
    try sites.add(&peers, 5, .{ .float = .qword }, false);
    try testing.expectEqual(ir.Width.qword, (try peers.result()).float);
}

/// Vector lanes peer by type, even when every lane is known.
pub const VectorPeers = struct {
    len: ?u32 = null,
    lanes: Peers = .empty,

    pub fn add(v: *VectorPeers, len: u32, lane: Peer) !void {
        if (v.len) |prev| if (prev != len) return error.TypeMismatch;
        v.len = len;
        try v.lanes.add(lane, false);
    }
};

test "vector peers keep the lane count and defer range checks until the last lane type" {
    var v: VectorPeers = .{};
    try v.add(3, .{ .integer = .c_uint });
    try v.add(3, .{ .float = .dword });
    try testing.expectError(error.TypeMismatch, v.lanes.result());
    try v.add(3, .{ .float = .qword });
    try testing.expectEqual(ir.Width.qword, (try v.lanes.result()).float);
    try testing.expectError(error.TypeMismatch, v.add(2, .{ .float = .qword }));
}

test "equal widths preserve the first nominal type and a late known peer permits mixed signs" {
    for ([_]Int{ .usize, .c_ulong, .isize, .c_long }) |first| {
        for ([_]Int{ .usize, .c_ulong, .isize, .c_long }) |second| {
            var peers: Peers = .empty;
            try peers.add(.{ .integer = .c_short }, true);
            try peers.add(.{ .integer = first }, false);
            try peers.add(.{ .integer = second }, false);
            try testing.expectEqual(first, (try peers.result()).integer);
        }
    }
    var mixed: Peers = .empty;
    try mixed.add(.{ .integer = .c_int }, false);
    try mixed.add(.{ .integer = .c_uint }, false);
    try testing.expectError(error.UnsupportedMixedSign, mixed.result());
    try mixed.add(.int_literal, true);
    try testing.expectEqual(Int.c_int, (try mixed.result()).integer);
    try mixed.add(.{ .integer = .c_ulong }, true);
    try testing.expectEqual(Int.c_ulong, (try mixed.result()).integer);
}

test "runtime signed and unsigned peers need a type covering both ranges" {
    for (1..65) |signed| {
        for (0..65) |unsigned| {
            const a = try Int.init(.signed, @intCast(signed));
            const b = try Int.init(.unsigned, @intCast(unsigned));
            const a_max = (@as(u128, 1) << @intCast(signed - 1)) - 1;
            const b_max = (@as(u128, 1) << @intCast(unsigned)) - 1;
            for ([_][2]Int{ .{ a, b }, .{ b, a } }) |order| {
                var peers: Peers = .empty;
                for (order) |ty| try peers.add(.{ .integer = ty }, false);
                if (a_max >= b_max) {
                    try testing.expectEqual(a, (try peers.result()).integer);
                } else try testing.expectError(error.UnsupportedMixedSign, peers.result());
            }
        }
    }
}

test "float peers must represent every runtime integer, including the negative endpoint" {
    inline for (.{ f16, f32, f64, f80, f128 }, .{ 11, 24, 53, 64, 113 }, .{ 12, 25, 54, 65, 114 }) |F, unsigned, signed| {
        inline for (.{ .signed, .unsigned }, .{ signed, unsigned }) |sign, limit| {
            for ([_]u16{ limit, limit + 1 }) |bits| {
                var peers: Peers = .empty;
                try peers.add(.{ .integer = try Int.init(sign, bits) }, false);
                try peers.add(.{ .integer = try Int.init(.unsigned, 128) }, true);
                try peers.add(.{ .integer = try Int.init(sign, 1) }, false);
                if (F == f80 or F == f128) {
                    if (bits == limit) try peers.checkFloat(F) else try testing.expectError(error.TypeMismatch, peers.checkFloat(F));
                } else {
                    const width: ir.Width = if (F == f16) .word else if (F == f32) .dword else .qword;
                    try peers.add(.{ .float = width }, false);
                    try peers.add(.{ .float = .word }, false);
                    if (bits == limit) {
                        try testing.expectEqual(width, (try peers.result()).float);
                    } else try testing.expectError(error.TypeMismatch, peers.result());
                }
            }
        }
    }
}

test "literal conflicts wait for the final float width, boolean conflicts fail on input" {
    var peers: Peers = .empty;
    try peers.add(.int_literal, true);
    try testing.expectEqual(Peer.int_literal, try peers.result());
    try peers.add(.float_literal, true);
    try testing.expectEqual(Peer.float_literal, try peers.result());
    try peers.add(.{ .integer = .c_int }, false);
    try testing.expectError(error.TypeMismatch, peers.result());
    try peers.add(.{ .float = .dword }, false);
    try testing.expectError(error.TypeMismatch, peers.result());
    try peers.add(.{ .float = .qword }, false);
    try testing.expectEqual(ir.Width.qword, (try peers.result()).float);
    try testing.expectError(error.TypeMismatch, peers.add(.boolean, false));

    var flags: Peers = .empty;
    try flags.add(.boolean, false);
    try flags.add(.boolean, true);
    try testing.expectEqual(Peer.boolean, try flags.result());
    for ([_]Peer{ .int_literal, .{ .float = .word }, .unsupported }) |other| {
        var copy = flags;
        try testing.expectError(error.TypeMismatch, copy.add(other, false));
    }
    try flags.add(.float_literal, true);
    try testing.expectError(error.TypeMismatch, flags.result());
    var empty: Peers = .empty;
    try testing.expectError(error.UnsupportedSignature, empty.add(.unsupported, false));
}
