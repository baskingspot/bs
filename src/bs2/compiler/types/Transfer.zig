//! Static checks for memory builtins. A many pointer's backing allocation
//! is a bound, not a transfer length.
const std = @import("std");
const testing = std.testing;
const Int = @import("root.zig").Int;

const Operand = @This();
kind: Kind,
writable: bool,
len: ?u64 = null,
/// Only allocations with a known comptime address have an identity.
base: ?u32 = null,
start: u64 = 0,

pub const Kind = enum { single, array_value, array, slice, many, c };
pub const Op = enum { memset, memcpy, memmove };
pub const Issue = enum { invalid_dest, invalid_src, immutable, no_length, element, length, alias };

/// Only integers can have distinct names but compatible representations.
pub const Elements = union(enum) {
    same,
    zero_bit,
    distinct,
    integers: struct { to: Int, from: Int },
};

fn indexable(op: Operand) bool {
    return op.kind != .single and op.kind != .array_value;
}

fn unbounded(op: Operand) bool {
    return op.kind == .many or op.kind == .c;
}

pub fn check(dest: Operand, op: Op, source: ?Operand, elements: Elements) ?Issue {
    if (!dest.indexable()) return .invalid_dest;
    if (op != .memset) if (source) |src| {
        if (!src.indexable()) return .invalid_src;
    };
    if (!dest.writable) return .immutable;
    if (op == .memset) return if (dest.unbounded()) .no_length else null;
    const src = source orelse return null;
    if (dest.unbounded() and src.unbounded()) return .no_length;
    switch (elements) {
        .distinct => return .element,
        .integers => |i| if (i.to.bits() != i.from.bits() or i.to.signedness() != i.from.signedness()) return .element,
        .same, .zero_bit => {},
    }
    if (dest.len != null and src.len != null and dest.len != src.len) return .length;
    if (op != .memcpy or dest.base == null or dest.base != src.base or elements == .zero_bit) return null;
    const len = dest.len orelse src.len orelse return null;
    const distance = @max(dest.start, src.start) - @min(dest.start, src.start);
    return if (distance < len) .alias else null;
}

test "memcpy static overlap agrees with the intersection of occupied elements" {
    for (0..7) |n| for (0..7) |a| for (0..7) |b| {
        const dst: Operand = .{ .kind = .array, .writable = true, .len = n, .base = 1, .start = a };
        var src = dst;
        src.start = b;
        src.writable = false;
        var occupied: [12]bool = @splat(false);
        @memset(occupied[a..][0..n], true);
        const overlap = std.mem.findScalar(bool, occupied[b..][0..n], true) != null;
        try testing.expectEqual(if (overlap) Issue.alias else null, dst.check(.memcpy, src, .same));
        try testing.expectEqual(null, dst.check(.memmove, src, .same));
        src.base = 2;
        try testing.expectEqual(null, dst.check(.memcpy, src, .same));
        src.base = null;
        try testing.expectEqual(null, dst.check(.memcpy, src, .same));
    };
}

test "zero-bit copies still check lengths and compatible integer names still alias" {
    const dst: Operand = .{ .kind = .array, .writable = true, .len = 2, .base = 0 };
    var src = dst;
    try testing.expectEqual(null, dst.check(.memcpy, src, .zero_bit));
    try testing.expectEqual(Issue.element, dst.check(.memcpy, src, .distinct));
    const aliases: Elements = .{ .integers = .{ .to = .usize, .from = try .init(.unsigned, 64) } };
    try testing.expectEqual(Issue.alias, dst.check(.memcpy, src, aliases));
    src.len = 1;
    try testing.expectEqual(Issue.length, dst.check(.memcpy, src, .zero_bit));
}

test "memory checks distinguish absent and dynamic lengths and reject widening copies" {
    const byte = try Int.init(.unsigned, 8);
    const word = try Int.init(.unsigned, 16);
    const widen: Elements = .{ .integers = .{ .to = word, .from = byte } };
    const narrow: Elements = .{ .integers = .{ .to = byte, .from = word } };
    const bytes: Operand = .{ .kind = .many, .writable = true };
    var view = bytes;
    view.kind = .slice;
    try testing.expectEqual(Issue.no_length, bytes.check(.memset, null, .same));
    try testing.expectEqual(null, view.check(.memset, null, .same));
    try testing.expectEqual(Issue.no_length, bytes.check(.memcpy, bytes, .same));
    try testing.expectEqual(null, view.check(.memmove, bytes, .same));
    try testing.expectEqual(null, bytes.check(.memcpy, view, .same));
    view.len = 2;
    var other = view;
    other.len = 3;
    try testing.expectEqual(Issue.length, view.check(.memmove, other, .same));
    try testing.expectEqual(Issue.element, other.check(.memcpy, view, widen));
    try testing.expectEqual(Issue.element, view.check(.memmove, other, narrow));
    other.len = view.len;
    try testing.expectEqual(Issue.element, other.check(.memmove, view, widen));
    const signed: Elements = .{ .integers = .{ .to = byte, .from = try .init(.signed, 8) } };
    try testing.expectEqual(Issue.element, view.check(.memcpy, other, signed));
    other.kind = .single;
    try testing.expectEqual(Issue.invalid_src, view.check(.memcpy, other, signed));
    view.writable = false;
    try testing.expectEqual(Issue.immutable, view.check(.memset, null, .same));
}
