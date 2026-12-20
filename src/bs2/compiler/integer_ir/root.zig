//! Convert a logical integer carried by one IR word. Signed inputs and
//! outputs fill unused bits of the carrier with copies of the sign bit.

const std = @import("std");
const testing = std.testing;

const ir = @import("ir");
const Int = @import("types").Int;
const Literal = Int.Literal;

pub const Typed = struct { ref: ir.Ref, ty: Int, address: ?ir.Ref = null };

pub const Operand = union(enum) {
    literal: Literal,
    value: Typed,

    pub fn typed(ty: Int, ref: ir.Ref) Operand {
        return .{ .value = .{ .ty = ty, .ref = ref } };
    }

    pub fn known(input: Operand, values: []const ir.Value) ?Literal {
        return switch (input) {
            .literal => |n| n,
            // The call or checked cast producing a u0 still has effects.
            .value => |v| if (v.ty.bits() == 0) 0 else switch (values[v.ref].kind) {
                .constant => |n| decode(v.ty, n),
                else => null,
            },
        };
    }
};

pub fn decode(ty: Int, n: u64) i128 {
    return if (ty.signedness() == .signed) ir.Width.forBits(ty.bits()).?.signedValue(n) else n;
}

pub fn constant(n: Literal, to: Int) !ir.Value {
    if (!to.fits(n)) return error.OutOfRange;
    const width = ir.Width.forBits(to.bits()).?;
    return .{ .width = width, .kind = .{ .constant = @intCast(n & width.mask()) } };
}

pub const Position = enum { high, low };

// Reversal puts the logical sign bit at the top. A change of signedness
// must first move it there so the right shift restores all padding bits.
pub fn restorePadding(e: ir.Emitter, ty: Int, ref: ir.Ref, position: Position) !ir.Ref {
    if (ty.bits() == @backingInt(ir.Width.forBits(ty.bits()).?)) return ref;
    const right: ir.Shift = if (ty.signedness() == .signed) .right_signed else .right;
    const high = if (position == .high) ref else try shiftPadding(e, ty, ref, .left);
    return shiftPadding(e, ty, high, right);
}

pub fn shiftPadding(e: ir.Emitter, ty: Int, ref: ir.Ref, op: ir.Shift) !ir.Ref {
    const width = ir.Width.forBits(ty.bits()).?;
    const padding = @backingInt(width) - ty.bits();
    const input = e.values.items[ref].kind;
    if (input == .constant) {
        return e.add(.{ .width = width, .kind = .{ .constant = try op.eval(width, input.constant, padding) } });
    }
    const count = try e.add(.{ .width = .byte, .kind = .{ .constant = padding } });
    return e.add(.{ .width = width, .kind = .{ .shift = .{ .op = op, .operand = ref, .count = count } } });
}

pub const Conversion = enum {
    coerce,
    checked,
    /// A memory-dependent guard may exit first. Check typed constants at
    /// execution if folding them here would reject an untaken path.
    guarded,
    truncate,
};

pub fn convert(e: ir.Emitter, input: Operand, to: Int, mode: Conversion) !ir.Ref {
    if (mode == .coerce and input == .value and input.value.ty == to) return input.value.ref;
    const bits: u8 = @intCast(to.bits());
    const width = ir.Width.forBits(bits).?;
    if (mode == .truncate) {
        if (bits == 0) return e.add(try constant(0, to));
        if (input == .value and input.value.ty.signedness() != to.signedness()) return error.UnsupportedTruncate;
    }
    if (input.known(e.values.items)) |n| {
        if (mode == .truncate) {
            const low = try e.add(.{ .width = width, .kind = .{ .constant = @intCast(n & ir.lowMask(bits)) } });
            return if (to.signedness() == .signed) restorePadding(e, to, low, .low) else low;
        }
        if (mode != .guarded or input == .literal or to.fits(n)) return e.add(try constant(n, to));
    }
    const from = input.value.ty;
    const ref = input.value.ref;
    if (from.canCoerceTo(to)) {
        if (ir.Width.forBits(from.bits()).? == width) return ref;
        return e.add(.{ .width = width, .kind = if (from.signedness() == .signed) .{ .widen_signed = ref } else .{ .widen = ref } });
    }
    if (mode == .coerce) return error.NarrowingReturn;
    if (mode != .truncate and to.signedness() == .signed) {
        if (from.signedness() == .signed) return e.add(.{ .width = width, .kind = .{ .narrow_signed = .{ .operand = ref, .bits = bits } } });
        // Only magnitude bits may be set, even if both carriers match.
        const magnitude = ir.Width.forBits(bits - 1).?;
        const low = try e.add(.{ .width = magnitude, .kind = .{ .narrow = .{ .operand = ref, .bits = bits - 1, .checked = true } } });
        if (magnitude == width) return low;
        return e.add(.{ .width = width, .kind = .{ .widen = low } });
    }
    if (from.bits() <= bits) {
        const source = ir.Width.forBits(from.bits()).?;
        const positive = try e.add(.{ .width = source, .kind = .{ .nonnegative = ref } });
        if (source == width) return positive;
        return e.add(.{ .width = width, .kind = .{ .widen = positive } });
    }
    const low = try e.add(.{ .width = width, .kind = .{ .narrow = .{ .operand = ref, .bits = bits, .checked = mode != .truncate } } });
    return if (to.signedness() == .signed) restorePadding(e, to, low, .low) else low;
}

const Range = struct {
    first: i128,
    last: i128,
    mask: i128,

    fn init(ty: Int) Range {
        const size = @as(i128, 1) << @intCast(ty.bits());
        const first = if (ty.signedness() == .signed) -@divExact(size, 2) else 0;
        const carrier: u7 = if (ty.bits() <= 8) 8 else if (ty.bits() <= 16) 16 else if (ty.bits() <= 32) 32 else 64;
        return .{ .first = first, .last = first + size - 1, .mask = (@as(i128, 1) << carrier) - 1 };
    }
};

test "folded and runtime conversions agree with mathematical intervals and modular reduction" {
    var buf: [8]ir.Value = undefined;
    var values: std.ArrayList(ir.Value) = .initBuffer(&buf);
    const e: ir.Emitter = .{ .arena = testing.failing_allocator, .values = &values, .line = 17 };
    var slots: [buf.len]u64 = undefined;
    for (0..129) |i| {
        const from = try Int.init(if (i <= 64) .unsigned else .signed, @intCast(if (i <= 64) i else i - 64));
        const src: Range = .init(from);
        for (0..129) |j| {
            const to = try Int.init(if (j <= 64) .unsigned else .signed, @intCast(if (j <= 64) j else j - 64));
            const dst: Range = .init(to);
            for ([_]Conversion{ .coerce, .checked, .truncate }) |mode| {
                errdefer std.debug.print("{s} {d} -> {d}\n", .{ @tagName(mode), @backingInt(from), @backingInt(to) });
                values.clearRetainingCapacity();
                const param = try e.add(.{ .width = ir.Width.forBits(from.bits()).?, .kind = .{ .parameter = 0 } });
                const result = convert(e, .typed(from, param), to, mode);
                if (mode == .truncate and from.signedness() != to.signedness() and to.bits() != 0) {
                    try testing.expectError(error.UnsupportedTruncate, result);
                    continue;
                }
                if (mode == .coerce and (src.first < dst.first or src.last > dst.last)) {
                    try testing.expectError(error.NarrowingReturn, result);
                    continue;
                }
                const f: ir.Function = .{
                    .values = values.items,
                    .arguments = &.{},
                    .blocks = &.{.{ .end = @intCast(values.items.len), .exit = .{ .ret = try result } }},
                    .result = ir.Width.forBits(to.bits()).?,
                };
                const replay = try f.prepareReplay();
                for (values.items) |v| try testing.expectEqual(17, v.line.?);
                for ([_]i128{ src.first, src.last, dst.first - 1, dst.first, dst.last, dst.last + 1, -1, 0, 1 }) |n| {
                    if (n < src.first or n > src.last) continue;
                    const actual = replay.execute(&.{@intCast(n & src.mask)}, &.{}, &slots, 1);
                    var folded: [4]ir.Value = undefined;
                    var list: std.ArrayList(ir.Value) = .initBuffer(&folded);
                    const fold: ir.Emitter = .{ .arena = testing.failing_allocator, .values = &list, .line = null };
                    const ref = try fold.add(try constant(n, from));
                    const stored = convert(fold, .typed(from, ref), to, mode);
                    if (mode == .checked and (n < dst.first or n > dst.last)) {
                        try testing.expectError(error.OutOfRange, actual);
                        try testing.expectError(error.OutOfRange, stored);
                    } else {
                        const expected = dst.first + @mod(n - dst.first, dst.last - dst.first + 1);
                        try testing.expectEqual(@as(u64, @intCast(expected & dst.mask)), try actual);
                        try testing.expectEqual(expected, decode(to, list.items[try stored].kind.constant));
                    }
                }
            }
        }
    }
}

test "a guarded failing conversion stays on its path even when the result has zero bits" {
    var buf: [4]ir.Value = undefined;
    var values: std.ArrayList(ir.Value) = .initBuffer(&buf);
    const e: ir.Emitter = .{ .arena = testing.failing_allocator, .values = &values, .line = null };
    const zero = try Int.init(.unsigned, 0);
    const byte = ir.Width.byte.integer();
    const ref = try e.add(try constant(1, byte));
    try testing.expectError(error.OutOfRange, convert(e, .{ .literal = 1 }, zero, .guarded));
    const narrowed = try convert(e, .typed(byte, ref), zero, .guarded);
    const result = try convert(e, .typed(zero, narrowed), byte, .coerce);
    try testing.expectEqual(0, values.items[result].kind.constant);
    const f: ir.Function = .{ .values = values.items, .arguments = &.{}, .blocks = &.{.{ .end = @intCast(values.items.len), .exit = .{ .ret = result } }}, .result = .byte };
    var slots: [buf.len]u64 = undefined;
    try testing.expectError(error.OutOfRange, f.execute(&.{}, &.{}, &slots, 1));
}
