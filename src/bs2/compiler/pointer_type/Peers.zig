//! Resolve pointers with the same element type. Keep the source kinds until
//! the last operand: unequal arrays can still decay to many, a slice cannot.

const std = @import("std");

const pointer = @import("root.zig");

const Peers = @This();
const Alignment = std.mem.Alignment;

pub const Kind = enum { single, array, slice, many, c };
pub const Peer = struct {
    kind: Kind,
    len: ?u32 = null,
    sentinel: ?u64 = null,
    alignment: ?Alignment = null,
    writable: bool,
    is_volatile: bool = false,
    allow_zero: bool = false,
    optional: bool = false,
    local_storage: bool = false,

    pub fn size(peer: Peer) pointer.Size {
        return switch (peer.kind) {
            .single, .array => .one,
            .slice => .slice,
            .many => .many,
            .c => .c,
        };
    }

    pub fn addressOnly(peer: Peer) bool {
        return peer.kind == .single or peer.kind == .many or peer.kind == .c;
    }
};

has_null: bool = false,
tuple: enum { none, runtime, comptime_only, empty } = .none,
kinds: std.EnumSet(Kind) = .{},
mixed_alignment: bool = false,
// The kind is chosen only in result. The other fields are the guarantees
// common to the typed operands, initialized by the first one.
common: Peer = undefined,

pub fn addTuple(peers: *Peers, local_storage: bool) void {
    if (peers.tuple == .empty) return;
    if (!local_storage) peers.tuple = .comptime_only else if (peers.tuple == .none) peers.tuple = .runtime;
}

pub fn add(peers: *Peers, next: Peer, natural: Alignment) void {
    if (peers.kinds.count() == 0) {
        peers.common = next;
    } else {
        const p = &peers.common;
        if (p.alignment != next.alignment) {
            peers.mixed_alignment = true;
            p.alignment = .min(p.alignment orelse natural, next.alignment orelse natural);
        }
        if (p.len != next.len) p.len = null;
        if (p.sentinel != next.sentinel) p.sentinel = null;
        p.optional = p.optional or next.optional;
        p.writable = p.writable and next.writable;
        p.is_volatile = p.is_volatile or next.is_volatile;
        p.allow_zero = p.allow_zero or next.allow_zero;
        p.local_storage = p.local_storage or next.local_storage;
    }
    peers.kinds.insert(next.kind);
}

pub fn result(peers: Peers) !Peer {
    const kinds = peers.kinds;
    if (kinds.count() == 0) return error.TypeMismatch;
    var p = peers.common;
    if (kinds.contains(.c)) {
        if (kinds.contains(.array) or kinds.contains(.slice)) return error.TypeMismatch;
        p.kind = .c;
    } else if (kinds.contains(.single)) {
        if (kinds.count() != 1) return error.TypeMismatch;
        p.kind = .single;
    } else if (kinds.contains(.many)) {
        if (kinds.contains(.slice)) return error.TypeMismatch;
        p.kind = .many;
    } else p.kind = if (p.len != null) .array else .slice;

    if (peers.has_null and pointer.nullPeer(p.size()) != .zero_address) {
        if (p.allow_zero and !p.optional) return error.TypeMismatch;
        p.optional = true;
    }
    if (p.optional and (p.kind == .many or p.kind == .c)) return error.TypeMismatch;
    if (peers.tuple != .none) {
        // Only &.{} supplies its own length without an actual slice peer.
        if (p.addressOnly() or (peers.tuple != .empty and !kinds.contains(.slice))) return error.TypeMismatch;
        p.kind = .slice;
        p.len = null;
        p.sentinel = null;
        p.writable = false;
        if (peers.tuple != .runtime and p.alignment != null) p.alignment = .@"1";
    }
    if (p.kind == .single) {
        // Only a final single needs one exact field alignment and a
        // representable single-pointer passing mode. A C peer changes both.
        if (peers.mixed_alignment) return error.UnsupportedSignature;
        _ = try pointer.Passing.forSingle(p.writable, p.is_volatile).qualified(p.allow_zero);
    }
    return p;
}

const Operand = enum {
    single,
    optional_single,
    zero_single,
    field,
    many,
    c,
    short,
    long,
    slice,
    optional,
    zero,
    runtime_tuple,
    comptime_tuple,
    empty,
    nil,

    fn apply(op: Operand, peers: *Peers) void {
        const input: Peer = switch (op) {
            .nil => {
                peers.has_null = true;
                return;
            },
            .empty => {
                peers.tuple = .empty;
                return;
            },
            .single => .{ .kind = .single, .writable = true, .is_volatile = true },
            .optional_single => .{ .kind = .single, .writable = true, .optional = true },
            .zero_single => .{ .kind = .single, .writable = true, .allow_zero = true },
            .field => .{ .kind = .single, .writable = false, .alignment = .@"2" },
            .many => .{ .kind = .many, .writable = true, .sentinel = 7 },
            .c => .{ .kind = .c, .writable = true },
            .short => .{ .kind = .array, .len = 0, .writable = true, .sentinel = 7, .alignment = .@"8" },
            .long => .{ .kind = .array, .len = 3, .writable = false, .sentinel = 0, .local_storage = true },
            .slice, .optional, .zero => .{ .kind = .slice, .writable = true, .sentinel = 7, .optional = op == .optional, .allow_zero = op == .zero },
            .runtime_tuple, .comptime_tuple => blk: {
                peers.addTuple(op == .runtime_tuple);
                break :blk .{ .kind = .array, .len = 3, .writable = true, .alignment = .@"8", .local_storage = op == .runtime_tuple };
            },
        };
        peers.add(input, .@"4");
    }
};

// Classify the whole input by membership, without folding types or calling
// the production conversions. Each destination accepts a different alphabet.
fn model(ops: []const Operand) !Peer {
    var has = std.enums.EnumArray(Operand, bool).initFill(false);
    for (ops) |op| has.set(op, true);
    const plain = has.get(.single) or has.get(.optional_single) or has.get(.zero_single);
    const single = plain or has.get(.field);
    const tuple = has.get(.runtime_tuple) or has.get(.comptime_tuple);
    const array = has.get(.short) or has.get(.long) or tuple;
    const slice = has.get(.slice) or has.get(.optional) or has.get(.zero);
    const bounded = array or slice or has.get(.empty);
    const unbounded = single or has.get(.many) or has.get(.c);
    const decay = array and (has.get(.empty) or (!tuple and has.get(.short) and has.get(.long)));
    const kind: Kind = if (has.get(.c) and !bounded)
        .c
    else if (has.get(.many) and !has.get(.c) and !single and !slice and !tuple and !has.get(.empty))
        .many
    else if (single and !bounded and !has.get(.many) and !has.get(.c))
        .single
    else if (!unbounded and (slice or decay))
        .slice
    else if (!unbounded and !tuple and array)
        .array
    else
        return error.TypeMismatch;

    const optional = has.get(.optional) or has.get(.optional_single);
    const zero = has.get(.zero) or has.get(.zero_single);
    if (kind == .c and optional) return error.TypeMismatch;
    if (has.get(.nil) and kind != .c and (kind == .many or (zero and !optional))) return error.TypeMismatch;
    if (kind == .single and ((plain and has.get(.field)) or (has.get(.single) and zero))) return error.UnsupportedSignature;
    const aligned = has.get(.short) or tuple;
    const natural = has.get(.long) or slice or has.get(.many);
    const sentinel = !single and !has.get(.c) and !tuple and !has.get(.empty);
    return .{
        .kind = kind,
        .len = if (kind != .array) null else if (has.get(.short)) 0 else 3,
        .sentinel = if (!sentinel) null else if (!has.get(.long)) 7 else if (kind == .array) 0 else null,
        .alignment = if (has.get(.field)) .@"2" else if (!aligned) null else if (has.get(.comptime_tuple) or has.get(.empty)) .@"1" else if (natural) .@"4" else .@"8",
        .writable = !has.get(.field) and !has.get(.long) and !tuple and !has.get(.empty),
        .local_storage = has.get(.runtime_tuple) or has.get(.long),
        .is_volatile = has.get(.single),
        .allow_zero = zero,
        .optional = optional or (has.get(.nil) and kind != .c),
    };
}

fn checkOrders(peers: Peers, ops: *[4]Operand, n: usize) !void {
    // Even a rejected prefix can become valid when the next operand is C.
    {
        errdefer std.debug.print("operands: {any}\n", .{ops[0..n]});
        if (model(ops[0..n])) |expected| {
            const actual = try peers.result();
            try std.testing.expectEqualDeep(expected, actual);
            try std.testing.expectEqual(switch (expected.kind) {
                .array, .slice => false,
                else => true,
            }, actual.addressOnly());
        } else |err| try std.testing.expectError(err, peers.result());
    }
    if (n == ops.len) return;
    for (std.enums.values(Operand)) |op| {
        var next = peers;
        op.apply(&next);
        ops[n] = op;
        try checkOrders(next, ops, n + 1);
    }
}

test "pointer peers match the whole-set model in every operand order" {
    var ops: [4]Operand = undefined;
    try checkOrders(.{}, &ops, 0);
}
