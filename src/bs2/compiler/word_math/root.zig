//! IR replay and the linked Debug helper share checked products and
//! division. The literal evaluator also uses the division kernel.

const std = @import("std");
const big = std.math.big.int;
const Limb = std.math.big.Limb;
const builtin = @import("builtin");

const big_endian = builtin.cpu.arch.endian() == .big;

pub const Op = enum(u8) { trunc, floor, ceil, exact, rem, mod, mul, mul_overflow };

pub fn divide(op: Op, a: big.Const, b: big.Const, q: *big.Mutable, r: *big.Mutable, scratch: []Limb) !big.Const {
    if (b.eqlZero()) return error.DivisionByZero;
    switch (op) {
        .mul, .mul_overflow => unreachable,
        .floor, .mod => q.divFloor(r, a, b, scratch),
        .ceil => q.divCeil(r, a, b, scratch),
        .trunc, .rem, .exact => q.divTrunc(r, a, b, scratch),
    }
    if (op == .exact and !r.eqlZero()) return error.UnexpectedRemainder;
    const result = if (op == .rem or op == .mod) r else q;
    if (result.eqlZero()) result.positive = true;
    return result.toConst();
}

pub const Plan = packed struct(u32) {
    bits: u16,
    op: Op,
    signed: bool,
    reserved: u7 = 0,

    pub fn bytes(p: Plan) usize {
        return @divCeil(@as(usize, p.bits), 64) * 8;
    }

    // Indirect integers have zero padding even when negative. Bound the
    // stack by Zig's u16 width limit, with a spare limb for rounding.
    pub fn run(p: Plan, dst: []u8, lhs: []const u8, rhs: []const u8) !bool {
        // Avoid poisoning 48 KiB of Debug scratch for a few-word input.
        if (p.bits <= 512) return p.runSized(512, dst, lhs, rhs);
        return p.runSized(65535, dst, lhs, rhs);
    }

    fn runSized(p: Plan, comptime bits: u16, dst: []u8, lhs: []const u8, rhs: []const u8) !bool {
        const max = comptime big.calcNonZeroTwosCompLimbCount(bits);
        var inputs: [2][max]Limb = undefined;
        // Two rounded division outputs also hold the full product, so
        // even overflow entirely above the destination is observable.
        var outputs: [2 * (max + 1)]Limb = undefined;
        const a = p.read(&inputs[0], lhs);
        const b = p.read(&inputs[1], rhs);
        const result = if (p.op == .mul or p.op == .mul_overflow) blk: {
            var product = big.Mutable.init(&outputs, 0);
            product.mulNoAlias(a, b, null);
            break :blk product.toConst();
        } else blk: {
            var scratch: [big.calcDivLimbsBufferLen(max, max)]Limb = undefined;
            var q = big.Mutable.init(outputs[0 .. max + 1], 0);
            var r = big.Mutable.init(outputs[max + 1 ..], 0);
            break :blk try divide(p.op, a, b, &q, &r, &scratch);
        };
        const overflow = !result.fitsInTwosComp(if (p.signed) .signed else .unsigned, p.bits);
        if (overflow and p.op != .mul_overflow) return error.Overflow;
        const words = inputs[0][0 .. dst.len / @sizeOf(Limb)];
        const n = @min(words.len, result.limbs.len);
        @memcpy(words[0..n], result.limbs[0..n]);
        @memset(words[n..], 0);
        if (!result.positive) p.negate(words) else if (overflow) p.clearPadding(words);
        if (big_endian) std.mem.byteSwapAllElements(Limb, words);
        @memcpy(dst, std.mem.sliceAsBytes(words));
        return overflow;
    }

    // The ABI gives us whole little-endian words, not packed bit fields.
    fn read(p: Plan, buf: []Limb, src: []const u8) big.Const {
        const words = buf[0 .. src.len / @sizeOf(Limb)];
        @memcpy(std.mem.sliceAsBytes(words), src);
        if (big_endian) std.mem.byteSwapAllElements(Limb, words);
        const sign_bit = @as(Limb, 1) << @truncate(p.bits - 1);
        const negative = p.signed and words[words.len - 1] & sign_bit != 0;
        if (negative) p.negate(words);
        var value: big.Mutable = .{ .limbs = words, .len = words.len, .positive = !negative };
        value.normalize(words.len);
        return value.toConst();
    }

    fn negate(p: Plan, words: []Limb) void {
        var carry: u1 = 1;
        for (words) |*word| word.*, carry = @addWithOverflow(~word.*, carry);
        p.clearPadding(words);
    }

    fn clearPadding(p: Plan, words: []Limb) void {
        const padding: std.math.Log2Int(Limb) = @intCast(words.len * @bitSizeOf(Limb) - p.bits);
        words[words.len - 1] &= ~@as(Limb, 0) >> padding;
    }
};

test "indirect products and division agree with wider Zig integers including padding and faults" {
    const testing = std.testing;
    inline for (.{ i129, u129, i140, u140, i192, u192, i200, u200, i257, u257, i513, u513 }) |T| {
        const signed = @typeInfo(T).int.signedness == .signed;
        const min = std.math.minInt(T);
        const max = std.math.maxInt(T);
        const word = 1 << 64;
        const inputs = [_]T{
            min,                          min + 1,                      max,                             max - 1,                             0, 1, 2, 3, word - 1, word, word + 1,
            if (signed) -1 else 1 << 128, if (signed) -3 else 1 << 127, if (signed) -word else 3 * word, if (signed) -word - 1 else word + 7,
        };
        // Use Zig's runtime integers independently of std.math.big.
        // Leave room for min / -1 and for all 1026 product bits.
        const U = @Int(.unsigned, @bitSizeOf(T));
        const n = @divCeil(@bitSizeOf(T), 64) * 8;
        for (inputs) |x| for (inputs) |y| {
            const a: i576 = x;
            const b: i576 = y;
            var lhs: [n]u8 = @splat(0);
            var rhs: [n]u8 = @splat(0);
            std.mem.writePackedInt(U, &lhs, 0, @bitCast(x), .little);
            std.mem.writePackedInt(U, &rhs, 0, @bitCast(y), .little);
            for (std.enums.values(Op)) |op| {
                const plan: Plan = .{ .bits = @bitSizeOf(T), .signed = signed, .op = op };
                var out: [n]u8 = undefined;
                const result = plan.run(&out, &lhs, &rhs);
                if (op != .mul and op != .mul_overflow and b == 0) {
                    try testing.expectError(error.DivisionByZero, result);
                    continue;
                }
                if (op == .exact and @rem(a, b) != 0) {
                    try testing.expectError(error.UnexpectedRemainder, result);
                    continue;
                }
                const answer = switch (op) {
                    .mul, .mul_overflow => @as(i1088, a) * b,
                    .trunc, .exact => @divTrunc(a, b),
                    .floor => @divFloor(a, b),
                    .ceil => @divCeil(a, b),
                    .mod => @mod(a, b),
                    .rem => @rem(a, b),
                };
                const overflow = answer < min or answer > max;
                if (overflow and op != .mul_overflow) {
                    try testing.expectError(error.Overflow, result);
                    continue;
                }
                try testing.expectEqual(overflow, try result);
                var expected: [n]u8 = @splat(0);
                std.mem.writePackedInt(U, &expected, 0, @truncate(@as(u1088, @bitCast(answer))), .little);
                try testing.expectEqualSlices(u8, &expected, &out);
            }
        };
    }
}
