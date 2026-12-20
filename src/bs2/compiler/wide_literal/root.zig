//! Temporary integers use the evaluator's inline range whenever possible.
//! Only a spill escapes into a separate argument tag, never into runtime IR.

const std = @import("std");
const Io = std.Io;
const big = std.math.big.int;
const Limb = std.math.big.Limb;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const Int = @import("types").Int;
const Small = Int.Literal;
const word_math = @import("word_math");

// One guard bit beyond the widest Zig integer. At most 8 KiB per spill.
const max_bits = 1 << 16;
const limb_bits = @bitSizeOf(Limb);
const Buffer = [@divCeil(@bitSizeOf(Small), limb_bits)]Limb;

pub const Spill = struct {
    value: big.Const,

    pub fn clone(s: Spill, arena: Allocator) !Spill {
        return .{ .value = .{ .positive = s.value.positive, .limbs = try arena.dupe(Limb, s.value.limbs) } };
    }

    pub fn eql(a: Spill, b: Spill) bool {
        return a.value.order(b.value) == .eq;
    }

    pub fn fits(s: Spill, ty: Int) bool {
        return s.value.fitsInTwosComp(ty.signedness(), ty.bits());
    }

    pub fn writeKey(s: Spill, w: *Io.Writer) !void {
        try w.writeByte(if (s.value.positive) '+' else '-');
        var it = std.mem.reverseIterator(s.value.limbs);
        while (it.next()) |limb| try w.print("{x:0>16}", .{limb});
        try w.writeByte(';');
    }
};

pub const Number = union(enum) {
    small: Small,
    spill: Spill,

    pub fn clone(n: Number, arena: Allocator) !Number {
        return if (n == .spill) .{ .spill = try n.spill.clone(arena) } else n;
    }

    // ZIR holds unaligned native limbs. Never borrow its storage.
    pub fn fromBytes(arena: Allocator, bytes: []const u8) !Number {
        if (bytes.len > max_bits / 8) return error.BudgetExceeded;
        const len = @divExact(bytes.len, @sizeOf(Limb));
        var buf: Buffer = undefined;
        const limbs = if (len <= buf.len) buf[0..len] else try arena.alloc(Limb, len);
        @memcpy(std.mem.sliceAsBytes(limbs), bytes);
        const n: big.Const = .{ .positive = true, .limbs = limbs };
        if (len <= buf.len) {
            if (n.fits(Small)) return .{ .small = try n.toInt(Small) };
            return .{ .spill = try (Spill{ .value = n }).clone(arena) };
        }
        return .{ .spill = .{ .value = n } };
    }

    fn view(n: Number, buf: *Buffer) big.Const {
        return switch (n) {
            .small => |x| big.Mutable.init(buf, x).toConst(),
            .spill => |x| x.value,
        };
    }

    pub fn fits(n: Number, ty: Int) bool {
        return switch (n) {
            .small => |x| ty.fits(x),
            .spill => |x| x.fits(ty),
        };
    }

    pub fn floatPrecision(comptime F: type) u16 {
        // f80 stores the leading bit explicitly.
        return std.math.floatFractionalBits(F) + 1;
    }

    pub fn canCoerceFloat(ty: Int, comptime F: type) bool {
        // The extra negative value in a signed range is a power of two.
        return ty.bits() <= floatPrecision(F) + @as(u16, @intFromBool(ty.signedness() == .signed));
    }

    pub fn toFloat(n: Number, comptime F: type, explicit: bool) !F {
        // Round the entire magnitude to the destination precision, once.
        var buf: Buffer = undefined;
        const result, const exactness = n.view(&buf).toFloat(F, .nearest_even);
        if (!explicit and (exactness != .exact or !std.math.isFinite(result))) return error.TypeMismatch;
        return result;
    }

    pub fn fromFloat(arena: Allocator, x: f128, explicit: bool) !Number {
        if (!std.math.isFinite(x)) return error.OutOfRange;
        var buf: Buffer = undefined;
        const len = big.calcLimbLen(x);
        var result = big.Mutable.init(if (len <= buf.len) &buf else try arena.alloc(Limb, len), 0);
        if (result.setFloat(x, .trunc) == .inexact and !explicit) return error.TypeMismatch;
        const v = result.toConst();
        if (v.fits(Small)) return .{ .small = try v.toInt(Small) };
        const spill: Spill = .{ .value = v };
        return .{ .spill = if (len <= buf.len) try spill.clone(arena) else spill };
    }

    pub fn writeTwosComplement(n: Number, bytes: []u8) void {
        var buf: Buffer = undefined;
        n.view(&buf).writeTwosComplement(bytes, .little);
    }

    pub fn reverse(n: Number, arena: Allocator, ty: Int, op: enum { bit_reverse, byte_swap }) !Number {
        if (op == .byte_swap and ty.bits() % 8 != 0) return error.UnsupportedExpression;
        var buf: Buffer = undefined;
        const input = n.view(&buf);
        var result = big.Mutable.init(try arena.alloc(Limb, big.calcNonZeroTwosCompLimbCount(ty.bits())), 0);
        switch (op) {
            .bit_reverse => result.bitReverse(input, ty.signedness(), ty.bits()),
            .byte_swap => result.byteSwap(input, ty.signedness(), ty.bits() / 8),
        }
        const v = result.toConst();
        if (v.fits(Small)) return .{ .small = try v.toInt(Small) };
        return .{ .spill = .{ .value = v } };
    }

    pub fn order(a: Number, b: Number) std.math.Order {
        if (a == .small and b == .small) return std.math.order(a.small, b.small);
        var left: Buffer = undefined;
        var right: Buffer = undefined;
        return a.view(&left).order(b.view(&right));
    }

    /// Outside the type's range every possible operand orders like zero.
    pub fn orderOutside(n: Number, ty: Int) ?std.math.Order {
        if (n.fits(ty)) return null;
        return n.order(.{ .small = 0 });
    }

    /// Evaluate `n op x` only when every value of x's type agrees.
    pub fn compareDomain(n: Number, op: std.math.CompareOperator, ty: Int) ?bool {
        if (n.orderOutside(ty)) |outside| return outside.compare(op);
        if (ty.bits() == 0) return std.math.Order.eq.compare(op);
        if (op == .eq or op == .neq) return null;

        // Once n fits, only the minimum can need the sign bit in its
        // magnitude, and only the maximum has every payload bit set.
        var buf: Buffer = undefined;
        const v = n.view(&buf);
        const signed = ty.signedness() == .signed;
        if (op == .gt or op == .lte) {
            const minimum = if (signed) !v.positive and v.bitCountAbs() == ty.bits() else v.eqlZero();
            if (minimum) return op == .lte;
        } else if (v.positive and v.popCount(ty.bits()) == ty.bits() - @intFromBool(signed)) return op == .gte;
        return null;
    }

    pub fn fromSlot(arena: Allocator, bytes: []const u8, ty: Int) !Number {
        if (ty.bits() < @bitSizeOf(Small)) return .{
            .small = std.mem.readVarPackedInt(Small, bytes, 0, ty.bits(), .little, ty.signedness()),
        };
        var result = big.Mutable.init(try arena.alloc(Limb, big.calcNonZeroTwosCompLimbCount(ty.bits())), 0);
        result.readTwosComplement(bytes, ty.bits(), .little, ty.signedness());
        const n = result.toConst();
        if (n.fits(Small)) return .{ .small = try n.toInt(Small) };
        return .{ .spill = .{ .value = n } };
    }

    pub fn writeField(n: Number, bytes: []u8, offset: u16, ty: Int) !void {
        var buf: Buffer = undefined;
        const value = n.view(&buf);
        if (!value.fitsInTwosComp(ty.signedness(), ty.bits())) return error.OutOfRange;
        if (ty.bits() != 0) value.writePackedTwosComplement(bytes, offset, ty.bits(), .little);
    }

    pub fn negate(n: Number, arena: Allocator) !Number {
        if (n == .small and n.small != std.math.minInt(Small)) return .{ .small = -n.small };
        var buf: Buffer = undefined;
        const v = n.view(&buf).negate();
        if (v.fits(Small)) return .{ .small = try v.toInt(Small) };
        const spill: Spill = .{ .value = v };
        return .{ .spill = if (n == .small) try spill.clone(arena) else spill };
    }

    /// comptime_int has no boundary at which to wrap or saturate. Only the
    /// evaluator's magnitude budget limits the result, never its inline size.
    pub fn arithmetic(a: Number, arena: Allocator, op: enum { add, sub, mul, bit_and, bit_or, xor }, b: Number) !Number {
        if (a == .small and b == .small) {
            const n, const overflow = switch (op) {
                .add => @addWithOverflow(a.small, b.small),
                .sub => @subWithOverflow(a.small, b.small),
                .mul => @mulWithOverflow(a.small, b.small),
                .bit_and => return .{ .small = a.small & b.small },
                .bit_or => return .{ .small = a.small | b.small },
                .xor => return .{ .small = a.small ^ b.small },
            };
            if (overflow == 0) return .{ .small = n };
        }
        var left: Buffer = undefined;
        var right: Buffer = undefined;
        const x = a.view(&left);
        const y = b.view(&right);
        const len = if (op == .mul) x.limbs.len + y.limbs.len else @max(x.limbs.len, y.limbs.len) + 1;
        if (len > max_bits / limb_bits + 1) return error.BudgetExceeded;
        var result = big.Mutable.init(try arena.alloc(Limb, len), 0);
        switch (op) {
            .add => result.add(x, y),
            .sub => result.sub(x, y),
            .mul => result.mulNoAlias(x, y, null),
            .bit_and => result.bitAnd(x, y),
            .bit_or => result.bitOr(x, y),
            .xor => result.bitXor(x, y),
        }
        const n = result.toConst();
        if (n.bitCountAbs() > max_bits) return error.BudgetExceeded;
        if (n.fits(Small)) return .{ .small = try n.toInt(Small) };
        return .{ .spill = .{ .value = n } };
    }

    pub fn divide(a: Number, arena: Allocator, op: word_math.Op, b: Number) !Number {
        var left: Buffer = undefined;
        var right: Buffer = undefined;
        const x = a.view(&left);
        const y = b.view(&right);
        var q = big.Mutable.init(try arena.alloc(Limb, x.limbs.len + 1), 0);
        var r = big.Mutable.init(try arena.alloc(Limb, y.limbs.len + 1), 0);
        const scratch = try arena.alloc(Limb, big.calcDivLimbsBufferLen(x.limbs.len, y.limbs.len));
        const n = try word_math.divide(op, x, y, &q, &r, scratch);
        if (n.fits(Small)) return .{ .small = try n.toInt(Small) };
        return .{ .spill = .{ .value = n } };
    }

    /// Only a saturating shift of a fixed-width value can clamp the count
    /// before it fits in usize. A comptime_int has no saturation point.
    pub fn shiftAmount(n: Number, saturate_at: ?u64) error{ NegativeShift, UnsupportedShift }!u64 {
        if (n.order(.{ .small = 0 }) == .lt) return error.NegativeShift;
        if (saturate_at) |bits| if (n.order(.{ .small = bits }) != .lt) return bits;
        if (n == .spill or n.small > std.math.maxInt(u64)) return error.UnsupportedShift;
        return @intCast(n.small);
    }

    /// Checking the low bits directly avoids reconstructing -1 << count
    /// when a very large right shift sign-extends a negative integer.
    pub fn losesBits(n: Number, count: u64) bool {
        return switch (n) {
            .small => |v| v != 0 and @ctz(v) < count,
            .spill => |v| v.value.ctz(count) < count,
        };
    }

    pub fn shiftRight(n: Number, arena: Allocator, count: Small) !Number {
        if (count < 0) return error.OutOfRange;
        if (count == 0) return n;
        if (n == .small) {
            if (count >= @bitSizeOf(Small)) return .{ .small = if (n.small < 0) -1 else 0 };
            return .{ .small = n.small >> @intCast(count) };
        }
        const x = n.spill.value;
        if (count >= x.bitCountAbs()) return .{ .small = if (x.positive) 0 else -1 };
        var result = big.Mutable.init(try arena.alloc(Limb, x.limbs.len + 1), 0);
        result.shiftRight(x, @intCast(count));
        const v = result.toConst();
        if (v.fits(Small)) return .{ .small = try v.toInt(Small) };
        return .{ .spill = .{ .value = v } };
    }

    // Only the wrapped value escapes. The exact product may need twice
    // the ordinary literal budget even though both operands fit.
    pub fn mulWithOverflow(a: Number, arena: Allocator, ty: Int, b: Number) !struct { Number, bool } {
        if (!a.fits(ty) or !b.fits(ty)) return error.OutOfRange;
        var left: Buffer = undefined;
        var right: Buffer = undefined;
        const x = a.view(&left);
        const y = b.view(&right);
        var result = big.Mutable.init(try arena.alloc(Limb, x.limbs.len + y.limbs.len), 0);
        result.mulNoAlias(x, y, null);
        const n = result.toConst();
        const exact: Number = if (n.fits(Small)) .{ .small = try n.toInt(Small) } else .{ .spill = .{ .value = n } };
        return .{ try exact.truncated(arena, ty), !exact.fits(ty) };
    }

    pub fn truncated(n: Number, arena: Allocator, ty: Int) !Number {
        if (ty.bits() == 0) return .{ .small = 0 };
        if (n.fits(ty)) return n;
        var buf: Buffer = undefined;
        var result = big.Mutable.init(try arena.alloc(Limb, big.calcNonZeroTwosCompLimbCount(ty.bits())), 0);
        result.truncate(n.view(&buf), ty.signedness(), ty.bits());
        const v = result.toConst();
        if (v.fits(Small)) return .{ .small = try v.toInt(Small) };
        return .{ .spill = .{ .value = v } };
    }

    pub fn shiftLeftFixed(n: Number, arena: Allocator, ty: Int, count: u16, saturate: bool) !Number {
        if (!saturate and count >= ty.bits()) return error.OutOfRange;
        if (count == 0) return n;
        var buf: Buffer = undefined;
        const x = n.view(&buf);
        const len = @divCeil(@as(usize, ty.bits()) + count, limb_bits);
        var result = big.Mutable.init(try arena.alloc(Limb, len), 0);
        if (saturate) {
            result.shiftLeftSat(x, count, ty.signedness(), ty.bits());
        } else {
            result.shiftLeft(x, count);
            result.truncate(result.toConst(), ty.signedness(), ty.bits());
        }
        const v = result.toConst();
        if (v.fits(Small)) return .{ .small = try v.toInt(Small) };
        return .{ .spill = .{ .value = v } };
    }

    pub fn shiftLeft(n: Number, arena: Allocator, count: Small) !Number {
        if (count < 0) return error.OutOfRange;
        if (count == 0 or (n == .small and n.small == 0)) return n;
        if (n == .small and count < @bitSizeOf(Small)) {
            const shift: std.math.Log2Int(Small) = @intCast(count);
            const result, const overflow = @shlWithOverflow(n.small, shift);
            if (overflow == 0) return .{ .small = result };
        }
        var buf: Buffer = undefined;
        const v = n.view(&buf);
        const bits = v.bitCountAbs();
        if (count > max_bits - bits) return error.BudgetExceeded;
        const shift: usize = @intCast(count);
        var result = big.Mutable.init(try arena.alloc(Limb, @divCeil(bits + shift, limb_bits)), 0);
        result.shiftLeft(v, shift);
        return .{ .spill = .{ .value = result.toConst() } };
    }
};

/// Closed switch interval. Spilled endpoints borrow the caller's limbs.
pub const SwitchRange = struct {
    first: Number,
    last: Number,

    pub fn init(ty: ?Int, first: Number, last: Number, previous: []const SwitchRange) !SwitchRange {
        if (ty) |fixed| if (!first.fits(fixed) or !last.fits(fixed)) return error.OutOfRange;
        if (first.order(last) == .gt) return error.UnsupportedExpression;
        for (previous) |prev| {
            if (first.order(prev.last) != .gt and last.order(prev.first) != .lt) return error.DuplicateSwitchValue;
        }
        return .{ .first = first, .last = last };
    }

    pub fn contains(ranges: []const SwitchRange, key: Number) bool {
        for (ranges) |range| {
            if (key.order(range.first) != .lt and key.order(range.last) != .gt) return true;
        }
        return false;
    }
};

test "wide switch ranges agree with native interval arithmetic" {
    inline for (.{ i65, u128, i130, u130, i193, u256, i500 }) |T| {
        const ty = try Int.init(@typeInfo(T).int.signedness, @bitSizeOf(T));
        const lo: i502 = std.math.minInt(T);
        const hi: i502 = std.math.maxInt(T);
        const points = [_]i502{ lo - 1, lo, lo + 1, lo + 2, -1, 0, 1, (1 << 129) - 1, 1 << 129, hi - 2, hi - 1, hi, hi + 1 };
        var storage: [points.len][big.calcTwosCompLimbCount(502)]Limb = undefined;
        var numbers: [points.len]Number = undefined;
        for (points, &storage, &numbers) |x, *limbs, *n| {
            n.* = if (std.math.cast(Small, x)) |v|
                .{ .small = v }
            else
                .{ .spill = .{ .value = big.Mutable.init(limbs, x).toConst() } };
        }
        const previous = [_]SwitchRange{
            try SwitchRange.init(ty, numbers[2], numbers[3], &.{}),
            try SwitchRange.init(ty, numbers[9], numbers[10], &.{}),
        };
        for (points, numbers) |a, first| {
            const in_group = (lo + 1 <= a and a <= lo + 2) or (hi - 2 <= a and a <= hi - 1);
            try testing.expectEqual(in_group, SwitchRange.contains(&previous, first));
            for (points, numbers) |b, last| {
                const result = SwitchRange.init(ty, first, last, &.{});
                if (a < lo or a > hi or b < lo or b > hi) {
                    try testing.expectError(error.OutOfRange, result);
                    continue;
                }
                if (a > b) {
                    try testing.expectError(error.UnsupportedExpression, result);
                    continue;
                }
                const range = try result;
                for (points, numbers) |x, key| {
                    try testing.expectEqual(x >= a and x <= b, SwitchRange.contains(&.{range}, key));
                }
                const next = SwitchRange.init(ty, first, last, &previous);
                if (@max(a, lo + 1) <= @min(b, lo + 2) or @max(a, hi - 2) <= @min(b, hi - 1)) {
                    try testing.expectError(error.DuplicateSwitchValue, next);
                } else {
                    _ = try next;
                }
            }
        }
    }
}

test "integer domain comparisons agree with Zig at and around both endpoints" {
    inline for (.{ u0, u1, i1, u4, i4, u65, i65, u128, i128, u129, i130, u130, i131, u256, i257 }) |T| {
        const ty = try Int.init(@typeInfo(T).int.signedness, @bitSizeOf(T));
        const lo: i259 = std.math.minInt(T);
        const hi: i259 = std.math.maxInt(T);
        for ([_]i259{ lo - 1, lo, lo + 1, -1, 0, hi - 1, hi, hi + 1 }) |x| {
            var limbs: [big.calcTwosCompLimbCount(259)]Limb = undefined;
            const n: Number = if (std.math.cast(Small, x)) |v|
                .{ .small = v }
            else
                .{ .spill = .{ .value = big.Mutable.init(&limbs, x).toConst() } };
            const want: ?std.math.Order = if (x < lo) .lt else if (x > hi) .gt else null;
            try testing.expectEqual(want, n.orderOutside(ty));
            // The endpoints witness both orderings. Include x itself to
            // witness equality whenever it lies inside the interval.
            for (std.enums.values(std.math.CompareOperator)) |op| {
                const first = std.math.compare(x, op, lo);
                const fixed = first == std.math.compare(x, op, hi) and first == std.math.compare(x, op, std.math.clamp(x, lo, hi));
                try testing.expectEqual(if (fixed) @as(?bool, first) else null, n.compareDomain(op, ty));
            }
        }
    }
}

test "freezing a vector slot ignores padding and owns its signed value" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var rng: std.Random.DefaultPrng = .init(0x5a07);
    inline for (.{ i65, u80, i128, u129, i130, u130, i131, u192, i257, u258 }) |T| {
        const U = @Int(.unsigned, @bitSizeOf(T));
        const ty = try Int.init(@typeInfo(T).int.signedness, @bitSizeOf(T));
        for (0..64) |_| {
            var slot: [48]u8 = undefined;
            rng.random().bytes(&slot);
            const want: T = @bitCast(@as(U, @truncate(std.mem.readInt(u384, &slot, .little))));
            const n = try Number.fromSlot(arena.allocator(), &slot, ty);
            @memset(&slot, 0);
            var buf: Buffer = undefined;
            try testing.expectEqual(want, try n.view(&buf).toInt(T));
            try testing.expectEqual(std.math.cast(Small, want) != null, n == .small);
        }
    }
}

test "wide reversals agree with Zig on signed and unsigned partial and whole limbs" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var rng: std.Random.DefaultPrng = .init(0x3e12);
    inline for (.{ u129, i140, u144, i144, i191, u192, i256, u256 }) |T| {
        const ty = try Int.init(@typeInfo(T).int.signedness, @bitSizeOf(T));
        for (0..64) |_| {
            const x = rng.random().int(T);
            var limbs: [big.calcTwosCompLimbCount(@bitSizeOf(T))]Limb = undefined;
            const input: Number = .{ .spill = .{ .value = big.Mutable.init(&limbs, x).toConst() } };
            var buf: Buffer = undefined;
            const bits = try input.reverse(arena.allocator(), ty, .bit_reverse);
            try testing.expectEqual(@bitReverse(x), try bits.view(&buf).toInt(T));
            if (@bitSizeOf(T) % 8 == 0) {
                const bytes = try input.reverse(arena.allocator(), ty, .byte_swap);
                try testing.expectEqual(@byteSwap(x), try bytes.view(&buf).toInt(T));
            }
        }
    }
}

test "integer ranges fit through the last consecutive floating point integer" {
    inline for (.{ f16, f32, f64, f80, f128 }, .{ 11, 24, 53, 64, 113 }) |F, bits| {
        for (1..130) |width| {
            try testing.expectEqual(width <= bits, Number.canCoerceFloat(try Int.init(.unsigned, @intCast(width)), F));
            try testing.expectEqual(width <= bits + 1, Number.canCoerceFloat(try Int.init(.signed, @intCast(width)), F));
        }
    }
}

test "float conversion keeps guard and sticky bits across limbs and checks the rounded range" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one: Number = .{ .small = 1 };
    const base = try one.shiftLeft(a, 190);
    const midpoint = try base.arithmetic(a, .add, try one.shiftLeft(a, 137));
    try testing.expectEqual(0x1p190, try midpoint.toFloat(f64, true));
    try testing.expectEqual(0x1.0000000000001p190, try (try midpoint.arithmetic(a, .add, one)).toFloat(f64, true));
    try testing.expectError(error.TypeMismatch, midpoint.toFloat(f64, false));
    try testing.expectError(error.TypeMismatch, base.toFloat(f32, false));
    try testing.expectEqual(-0x1p190, try (try base.negate(a)).toFloat(f128, false));
    const signed = try Int.init(.signed, 191);
    try testing.expect(!(try Number.fromFloat(a, 0x1p190, true)).fits(signed));
    try testing.expect((try Number.fromFloat(a, -0x1p190, true)).fits(signed));
    try testing.expectEqual(-128, (try Number.fromFloat(a, -128.75, true)).small);
    try testing.expectError(error.TypeMismatch, Number.fromFloat(a, -128.75, false));
    try testing.expectError(error.OutOfRange, Number.fromFloat(a, std.math.inf(f128), true));
}

test "arithmetic crosses the inline limit in both directions and enforces the magnitude budget" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const one: Number = .{ .small = 1 };
    const max: Number = .{ .small = std.math.maxInt(Small) };
    const edge = try max.arithmetic(alloc, .add, one);
    try testing.expectEqual(.eq, edge.order(try one.shiftLeft(alloc, 129)));
    try testing.expectEqual(max.small, (try edge.arithmetic(alloc, .sub, one)).small);
    const min: Number = .{ .small = std.math.minInt(Small) };
    const product = try min.arithmetic(alloc, .mul, max);
    try testing.expectEqual(.eq, (try product.arithmetic(alloc, .add, min)).order(try min.shiftLeft(alloc, 129)));
    try testing.expectEqual(min.small, (try product.divide(alloc, .trunc, max)).small);
    try testing.expectEqual(-1, (try product.divide(alloc, .trunc, try one.shiftLeft(alloc, 257))).small);
    try testing.expectError(error.DivisionByZero, product.divide(alloc, .trunc, .{ .small = 0 }));
    try testing.expectEqual(0, (try product.arithmetic(alloc, .mul, .{ .small = 0 })).small);
    const limit = try one.shiftLeft(alloc, max_bits - 1);
    try testing.expectError(error.BudgetExceeded, limit.arithmetic(alloc, .add, limit));
    try testing.expectError(error.BudgetExceeded, limit.arithmetic(alloc, .mul, limit));
    try testing.expectEqual(0, (try limit.arithmetic(alloc, .sub, limit)).small);
}

test "sign and magnitude across the asymmetric inline limit" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one: Number = .{ .small = 1 };
    const edge = try one.shiftLeft(a, 129);
    const min = try edge.negate(a);
    try testing.expectEqual(std.math.minInt(Small), min.small);
    try testing.expectEqual(.eq, edge.order(try min.negate(a)));
    try testing.expectEqual(.gt, edge.order(min));
    for (130..257) |i| {
        const n = try one.shiftLeft(a, @intCast(i));
        const neg = try n.negate(a);
        const signed = try Int.init(.signed, @intCast(i + 1));
        try testing.expect(!n.spill.fits(signed));
        try testing.expect(neg.spill.fits(signed));
        try testing.expect(!neg.spill.fits(signed.magnitude()));
        try testing.expect(n.spill.fits(signed.magnitude()));
        try testing.expectEqual(.lt, neg.order(min));
        try testing.expectEqual(.gt, n.order(edge));
    }
}

test "unaligned magnitude and shift have the same key after their source is gone" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var scratch: [128]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&scratch);
    const limbs = [_]Limb{ 0, 0, 3 };
    var bytes: [1 + @sizeOf(@TypeOf(limbs))]u8 align(@alignOf(Limb)) = undefined;
    @memcpy(bytes[1..], std.mem.asBytes(&limbs));
    const literal = try Number.fromBytes(fba.allocator(), bytes[1..]);
    const saved = try literal.spill.clone(a);
    @memset(&bytes, 0);
    @memset(&scratch, 0);
    const three: Number = .{ .small = 3 };
    const shifted = try three.shiftLeft(a, 128);
    try testing.expect(saved.eql(shifted.spill));
    var key: Io.Writer.Allocating = .init(a);
    try saved.writeKey(&key.writer);
    try testing.expectEqualStrings("+000000000000000300000000000000000000000000000000;", key.written());
}

test "shift amounts respect the host limit only after fixed-width saturation" {
    const max = std.math.maxInt(u64);
    const spill: Number = .{ .spill = .{ .value = .{ .positive = true, .limbs = &.{ 0, 0, 4 } } } };
    try testing.expect(!spill.losesBits(130));
    try testing.expect(spill.losesBits(131));
    try testing.expect(!(Number{ .small = 0 }).losesBits(max));
    try testing.expect((Number{ .small = -2 }).losesBits(max));
    try testing.expectEqual(max, try (Number{ .small = max }).shiftAmount(null));
    for ([_]Number{ .{ .small = max + 1 }, spill }) |n| {
        try testing.expectError(error.UnsupportedShift, n.shiftAmount(null));
        try testing.expectEqual(129, try n.shiftAmount(129));
    }
    for ([_]?u64{ null, 13 }) |limit| {
        try testing.expectError(error.NegativeShift, (Number{ .small = -1 }).shiftAmount(limit));
        try testing.expectEqual(12, try (Number{ .small = 12 }).shiftAmount(limit));
    }
}

test "bound shift allocation before converting the count" {
    var buf: [max_bits / 8]u8 align(@alignOf(Limb)) = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const a = fba.allocator();
    const one: Number = .{ .small = 1 };
    try testing.expectError(error.OutOfRange, one.shiftLeft(a, -1));
    try testing.expectError(error.BudgetExceeded, one.shiftLeft(a, std.math.maxInt(Small)));
    const oversized: [max_bits / 8 + @sizeOf(Limb)]u8 = @splat(0);
    try testing.expectError(error.BudgetExceeded, Number.fromBytes(a, &oversized));
    const full = try one.shiftLeft(a, max_bits - 1);
    try testing.expectEqual(buf.len, fba.end_index);
    try testing.expectError(error.BudgetExceeded, full.shiftLeft(a, 1));
}
