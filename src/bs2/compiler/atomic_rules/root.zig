//! Rules for resolved atomic operands. Resolving the arguments, choosing a
//! source span and checking the target's storage width belong to lowering.

const std = @import("std");
const Order = std.lang.AtomicOrder;
const Op = std.lang.AtomicRmwOp;
const testing = std.testing;

const ir = @import("ir");

pub const Access = enum {
    load,
    store,
    rmw,

    pub fn permits(access: Access, order: Order) bool {
        return switch (access) {
            .load => order != .release and order != .acq_rel,
            .store => order != .acquire and order != .acq_rel,
            .rmw => order != .unordered,
        };
    }
};

pub const ExchangeIssue = enum { unordered_success, unordered_failure, stricter_failure, release_failure };

/// Zig compares the enum ordinals before rejecting release on failure.
/// Thus (.monotonic, .release) and (.release, .release) differ.
pub fn cmpxchg(success: Order, failure: Order) ?ExchangeIssue {
    if (success == .unordered) return .unordered_success;
    if (failure == .unordered) return .unordered_failure;
    if (@backingInt(failure) > @backingInt(success)) return .stricter_failure;
    if (failure == .release or failure == .acq_rel) return .release_failure;
    return null;
}

pub const Cell = enum { integer, boolean, enumeration, float };

pub const Element = enum {
    float,
    packed_struct,
    other_struct,
    error_set,

    /// Return the expected types only when the element is invalid.
    pub fn expected(elem: Element, exchange: bool) ?[]const u8 {
        return switch (elem) {
            .float => if (exchange) "bool, integer, enum, packed struct, or pointer" else null,
            .packed_struct => null,
            .other_struct, .error_set => "bool, integer, float, enum, packed struct, or pointer",
        };
    }
};

pub fn rmw(cell: Cell, operation: Op) ?ir.AtomicRmw {
    if (operation == .Xchg) return .Xchg;
    return switch (cell) {
        .boolean, .enumeration => null,
        .float => switch (operation) {
            .Add => .FAdd,
            .Sub => .FSub,
            .Min => .FMin,
            .Max => .FMax,
            else => null,
        },
        .integer => switch (operation) {
            inline else => |tag| @field(ir.AtomicRmw, @tagName(tag)),
        },
    };
}

test "each order admits a different set of atomic accesses" {
    const orders = [_]Order{ .unordered, .monotonic, .acquire, .release, .acq_rel, .seq_cst };
    for (orders, "111001", "110101", "011111") |order, load, store, update| {
        try testing.expectEqual(load == '1', Access.load.permits(order));
        try testing.expectEqual(store == '1', Access.store.permits(order));
        try testing.expectEqual(update == '1', Access.rmw.permits(order));
    }
}

test "compare exchange chooses the first issue for every success and failure pair" {
    const orders = [_]Order{ .unordered, .monotonic, .acquire, .release, .acq_rel, .seq_cst };
    const s = ExchangeIssue.unordered_success;
    const f = ExchangeIssue.unordered_failure;
    const t = ExchangeIssue.stricter_failure;
    const r = ExchangeIssue.release_failure;
    const expected = [orders.len][orders.len]?ExchangeIssue{
        .{ s, s, s, s, s, s },
        .{ f, null, t, t, t, t },
        .{ f, null, null, t, t, t },
        .{ f, null, null, r, t, t },
        .{ f, null, null, r, r, t },
        .{ f, null, null, r, r, null },
    };
    for (orders, expected) |success, row| {
        for (orders, row) |failure, issue| try testing.expectEqual(issue, cmpxchg(success, failure));
    }
}

test "integer and float updates select distinct IR operations" {
    const ops = [_]Op{ .Xchg, .Add, .Sub, .And, .Nand, .Or, .Xor, .Min, .Max };
    const ints = [_]ir.AtomicRmw{ .Xchg, .Add, .Sub, .And, .Nand, .Or, .Xor, .Min, .Max };
    const floats = [_]?ir.AtomicRmw{ .Xchg, .FAdd, .FSub, null, null, null, null, .FMin, .FMax };
    for (ops, ints, floats, 0..) |op, int, float, i| {
        try testing.expectEqual(int, rmw(.integer, op));
        try testing.expectEqual(float, rmw(.float, op));
        const exchange: ?ir.AtomicRmw = if (i == 0) .Xchg else null;
        try testing.expectEqual(exchange, rmw(.boolean, op));
        try testing.expectEqual(exchange, rmw(.enumeration, op));
    }
}
