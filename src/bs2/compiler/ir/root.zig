//! Sealed input to function lowering. The caller keeps the definitions
//! immutable through lowering and owns the separate bindings in call order.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const Branches = @import("comptime_budget").Branches;
const binary16 = @import("half");
const memory = @import("memory");
const Int = @import("types").Int;

pub const word_math = @import("word_math");

pub const ExtendedOp = @import("extended.zig").Op;
pub const FloatUnary = @import("extended.zig").Unary;
pub const fused = @import("fused.zig");

pub const Width = enum(u8) {
    byte = 8,
    word = 16,
    dword = 32,
    qword = 64,

    pub fn forBits(bits: u16) ?Width {
        return switch (bits) {
            0...8 => .byte,
            9...16 => .word,
            17...32 => .dword,
            33...64 => .qword,
            else => null,
        };
    }

    pub fn integer(w: Width) Int {
        return Int.init(.unsigned, @backingInt(w)) catch unreachable;
    }

    pub fn signedInteger(w: Width) Int {
        return Int.init(.signed, @backingInt(w)) catch unreachable;
    }

    pub fn signedValue(w: Width, bits: u64) i64 {
        const shift: u6 = @intCast(64 - @backingInt(w));
        return @as(i64, @bitCast(bits << shift)) >> shift;
    }

    pub inline fn mask(w: Width) u64 {
        return ~@as(u64, 0) >> @intCast(64 - @backingInt(w));
    }

    /// First integer above the range, exactly representable even for u64.
    pub fn floatLimit(w: Width, sign: std.lang.Signedness) f64 {
        const exponent = @backingInt(w) - @intFromBool(sign == .signed);
        return @floatFromInt(@as(u128, 1) << @intCast(exponent));
    }
};

pub fn lowMask(bits: u8) u64 {
    if (bits == 0) return 0;
    return ~@as(u64, 0) >> @intCast(64 - bits);
}

pub const Unary = enum {
    byte_swap,
    bit_reverse,

    pub fn eval(op: Unary, width: Width, input: u64) u64 {
        const reversed = switch (op) {
            .byte_swap => @byteSwap(input),
            .bit_reverse => @bitReverse(input),
        };
        return reversed >> @intCast(64 - @backingInt(width));
    }
};

pub const BitCount = struct {
    op: enum { clz, ctz, pop_count },
    operand: Ref,
    // A count can itself be counted. Its logical width can be below a byte.
    bits: u8,

    pub fn eval(c: BitCount, input: u64) u64 {
        const value = input & lowMask(c.bits);
        return switch (c.op) {
            .clz => @clz(value) - (64 - c.bits),
            .ctz => @min(@ctz(value), c.bits),
            .pop_count => @popCount(value),
        };
    }
};

pub const Shift = enum {
    left,
    right,
    right_signed,
    left_exact,
    left_exact_signed,
    right_exact,
    right_exact_signed,
    left_sat,
    left_sat_signed,

    pub fn saturating(op: Shift) bool {
        return op == .left_sat or op == .left_sat_signed;
    }

    pub fn eval(op: Shift, width: Width, value: u64, count: u64) error{ InvalidShiftCount, Overflow }!u64 {
        if (!op.saturating() and count >= @backingInt(width)) return error.InvalidShiftCount;
        const mask = width.mask();
        return switch (op) {
            .left => (value << @intCast(count)) & mask,
            .left_exact, .left_sat => blk: {
                const n = @as(u128, value) << @intCast(@min(count, @backingInt(width)));
                if (op == .left_exact and n > mask) return error.Overflow;
                break :blk @intCast(@min(n, mask));
            },
            .left_exact_signed, .left_sat_signed => blk: {
                const n = @as(i128, width.signedValue(value)) << @intCast(@min(count, @backingInt(width)));
                const max: i128 = mask / 2;
                const bounded = std.math.clamp(n, ~max, max);
                if (op == .left_exact_signed and n != bounded) return error.Overflow;
                break :blk @intCast(bounded & mask);
            },
            .right, .right_signed, .right_exact, .right_exact_signed => blk: {
                if ((op == .right_exact or op == .right_exact_signed) and value & lowMask(@intCast(count)) != 0) return error.Overflow;
                if (op == .right or op == .right_exact) break :blk value >> @intCast(count);
                break :blk @as(u64, @bitCast(width.signedValue(value) >> @intCast(count))) & mask;
            },
        };
    }
};

pub const FloatOp = enum {
    add,
    sub,
    mul,
    div,
    min,
    max,
    rem,
    mod,

    pub fn libcall(op: FloatOp, width: Width) ?[]const u8 {
        if (op != .rem and op != .mod) return null;
        return if (width == .qword) "fmod" else "fmodf";
    }

    pub fn extended(op: FloatOp) ExtendedOp {
        return switch (op) {
            .min, .max => unreachable, // Extrema compare before coercing the winner.
            inline else => |t| @field(ExtendedOp, @tagName(t)),
        };
    }
};

/// A rounded division first produces a quotient at the operand width.
/// Folding and runtime lowering must apply the same second operation.
pub const FloatArithmetic = enum {
    add,
    sub,
    mul,
    div,
    div_floor,
    div_ceil,
    div_trunc,
    div_exact,
    rem,
    mod,
    mod_rem,

    pub fn binary(op: FloatArithmetic) FloatOp {
        return switch (op) {
            .div_floor, .div_ceil, .div_trunc, .div_exact => .div,
            .mod_rem => .rem,
            inline else => |t| @field(FloatOp, @tagName(t)),
        };
    }

    pub fn rounding(op: FloatArithmetic) ?FloatUnary {
        return switch (op) {
            .div_floor => .floor,
            .div_ceil => .ceil,
            .div_trunc, .div_exact => .trunc,
            else => null,
        };
    }

    pub fn fold(op: FloatArithmetic, a: anytype, b: @TypeOf(a)) !@TypeOf(a) {
        if (op == .div_exact) {
            if (b == 0) return error.DivisionByZero;
            if (@rem(a, b) != 0) return error.UnexpectedRemainder;
        }
        const result = floatArithmetic(op.binary(), a, b, true);
        if (op == .mod_rem and !(a >= 0 and b >= 0) and result != 0) return error.UnsupportedSignedDivision;
        return if (op.rounding()) |round| round.apply(result) else result;
    }

    pub fn foldBits(op: FloatArithmetic, width: Width, left: u64, right: u64) !u64 {
        switch (width) {
            inline .word, .dword, .qword => |w| {
                const U = @Int(.unsigned, @backingInt(w));
                const a: FloatType(w) = @bitCast(@as(U, @truncate(left)));
                const b: FloatType(w) = @bitCast(@as(U, @truncate(right)));
                return @as(U, @bitCast(try op.fold(a, b)));
            },
            .byte => unreachable,
        }
    }
};

fn floatArithmetic(op: FloatOp, a: anytype, b: @TypeOf(a), folded: bool) @TypeOf(a) {
    // Zig 0.17.1's constant folder reduces twice for negative dividends.
    if (folded and op == .mod) {
        const r = @rem(a, b);
        return if (a < 0) @rem(r + b, b) else r;
    }
    return op.extended().apply(a, b);
}

pub const ExtendedBinary = struct {
    /// Low then high word of each operand. The result uses pair_high.
    args: [4]Ref,
    quad: bool,
    op: ExtendedOp,

    pub fn libcall(b: ExtendedBinary) []const u8 {
        return b.op.symbol(b.quad);
    }

    fn eval(b: ExtendedBinary, scratch: []const u64) u128 {
        const lhs = @as(u128, scratch[b.args[1]]) << 64 | scratch[b.args[0]];
        const rhs = @as(u128, scratch[b.args[3]]) << 64 | scratch[b.args[2]];
        return if (b.quad) b.op.bits(f128, lhs, rhs) else b.op.bits(f80, lhs, rhs);
    }
};

pub fn FloatType(comptime w: Width) type {
    return switch (w) {
        .word => f16,
        .dword => f32,
        .qword => f64,
        .byte => unreachable,
    };
}

pub const ExtendedMulAdd = struct {
    args: [6]Ref,
    quad: bool,

    pub fn libcall(m: ExtendedMulAdd) []const u8 {
        return fused.symbol(m.quad);
    }

    fn eval(m: ExtendedMulAdd, scratch: []const u64) u128 {
        var operands: [3]u128 = undefined;
        for (&operands, 0..) |*x, i| x.* = @as(u128, scratch[m.args[2 * i + 1]]) << 64 | scratch[m.args[2 * i]];
        const a, const b, const c = operands;
        return if (m.quad) fused.bits(f128, a, b, c) else fused.bits(f80, a, b, c);
    }
};

pub const ExtendedNarrow = struct {
    args: [2]Ref,
    quad: bool,

    pub fn libcall(m: ExtendedNarrow, width: Width) []const u8 {
        return fused.narrowSymbol(m.quad, @backingInt(width));
    }

    fn eval(m: ExtendedNarrow, width: Width, scratch: []const u64) u64 {
        const x = @as(u128, scratch[m.args[1]]) << 64 | scratch[m.args[0]];
        return switch (width) {
            inline .word, .dword, .qword => |w| if (m.quad) fused.narrow(f128, FloatType(w), x) else fused.narrow(f80, FloatType(w), x),
            .byte => unreachable,
        };
    }
};

pub const ExtendedCast = struct {
    args: [2]Ref,
    quad: bool,

    pub fn libcall(m: ExtendedCast) []const u8 {
        return fused.castSymbol(m.quad);
    }

    fn eval(m: ExtendedCast, scratch: []const u64) u128 {
        const x = @as(u128, scratch[m.args[1]]) << 64 | scratch[m.args[0]];
        return if (m.quad) fused.castExtended(f128, x) else fused.castExtended(f80, x);
    }
};

pub const ExtendedWiden = struct {
    args: [1]Ref,
    from: Width,
    quad: bool,

    pub fn libcall(m: ExtendedWiden) []const u8 {
        return fused.widenSymbol(m.quad, @backingInt(m.from));
    }

    fn eval(m: ExtendedWiden, scratch: []const u64) u128 {
        const x = scratch[m.args[0]];
        return switch (m.from) {
            inline .word, .dword, .qword => |w| if (m.quad) fused.widen(f128, FloatType(w), x) else fused.widen(f80, FloatType(w), x),
            .byte => unreachable,
        };
    }
};

pub fn mulAddSymbol(width: Width) []const u8 {
    return switch (width) {
        .word => "__bs2_fma16",
        .dword => "fmaf",
        .qword => "fma",
        .byte => unreachable,
    };
}

pub fn mulAddBits(width: Width, a: u64, b: u64, c: u64) u64 {
    switch (width) {
        .word => return @intCast(fused.bits(f16, a, b, c)),
        inline .dword, .qword => |w| {
            const U = @Int(.unsigned, @backingInt(w));
            const F = FloatType(w);
            const x: F = @bitCast(@as(U, @truncate(a)));
            const y: F = @bitCast(@as(U, @truncate(b)));
            const z: F = @bitCast(@as(U, @truncate(c)));
            return @as(U, @bitCast(@mulAdd(F, x, y, z)));
        },
        else => unreachable,
    }
}

pub const ExtendedUnary = struct {
    args: [2]Ref,
    quad: bool,
    op: FloatUnary,

    pub fn libcall(u: ExtendedUnary) []const u8 {
        return u.op.symbol(u.quad);
    }

    fn eval(u: ExtendedUnary, scratch: []const u64) u128 {
        const x = @as(u128, scratch[u.args[1]]) << 64 | scratch[u.args[0]];
        return if (u.quad) u.op.bits(f128, x) else u.op.bits(f80, x);
    }
};

pub fn floatUnaryBits(op: FloatUnary, width: Width, input: u64, folded: bool) u64 {
    switch (width) {
        inline .word, .dword, .qword => |w| {
            const U = @Int(.unsigned, @backingInt(w));
            const F = FloatType(w);
            const x: F = @bitCast(@as(U, @truncate(input)));
            if (w == .word) {
                const single = binary16.widen(f32, @truncate(input));
                if (!folded and op.libcall(w) == null) {
                    if (op == .sqrt and !(single >= 0)) return 0x7e00;
                    if (op != .round and std.math.isNan(single)) return input;
                }
                return binary16.narrow(op.apply(single));
            }
            // Zig folds rounding operations without quieting signaling NaNs.
            // SSE rounds quiet them; Debug @round passes them through.
            if (op != .sqrt and op.libcall(w) == null and std.math.isNan(x)) {
                if (folded or op == .round) return input;
                return input | (@as(U, 1) << (std.math.floatMantissaBits(F) - 1));
            }
            return @as(U, @bitCast(op.apply(x)));
        },
        else => unreachable,
    }
}

pub fn floatValue(width: Width, bits: u64) f64 {
    return switch (width) {
        .word => @as(f16, @bitCast(@as(u16, @truncate(bits)))),
        .dword => @as(f32, @bitCast(@as(u32, @truncate(bits)))),
        .qword => @bitCast(bits),
        .byte => unreachable,
    };
}

pub fn floatCastBits(from: Width, to: Width, bits: u64, folded: bool) u64 {
    if (from == to) return bits;
    if (to == .word) return binary16.narrow(floatValue(from, bits));
    if (from == .word) {
        const single = binary16.widen(f32, @truncate(bits));
        if (to == .dword) return @as(u32, @bitCast(single));
        // Zig's folder quiets signaling NaNs when extending to double.
        if (folded) return @bitCast(@as(f64, single));
        return @bitCast(binary16.widen(f64, @truncate(bits)));
    }
    if (to == .qword) return @bitCast(floatValue(from, bits));
    return @as(u32, @bitCast(@as(f32, @floatCast(@as(f64, @bitCast(bits))))));
}

pub fn intFromFloat(width: Width, sign: std.lang.Signedness, input: anytype) error{OutOfRange}!u64 {
    const n = @trunc(input);
    const limit: @TypeOf(input) = width.floatLimit(sign);
    const min = if (sign == .signed) -limit else 0;
    if (!(n >= min and n < limit)) return error.OutOfRange;
    if (sign == .unsigned) return @intFromFloat(n);
    return @as(u64, @bitCast(@as(i64, @intFromFloat(n)))) & width.mask();
}

/// Zig folds ties to the right; Debug x86 keeps the left signed zero.
/// A pair of NaNs selects the right payload in either mode.
pub fn keepFloatLeft(lhs: anytype, rhs: @TypeOf(lhs), minimum: bool, folded: bool) bool {
    if (std.math.isNan(lhs)) return false;
    if (std.math.isNan(rhs)) return true;
    if (lhs == rhs) return !folded;
    return (lhs < rhs) == minimum;
}

pub fn evalFloat(width: Width, op: anytype, left: u64, right: u64, folded: bool) u64 {
    switch (width) {
        inline .word, .dword, .qword => |w| {
            const U = @Int(.unsigned, @backingInt(w));
            const F = FloatType(w);
            const lhs: F = @bitCast(@as(U, @truncate(left)));
            const rhs: F = @bitCast(@as(U, @truncate(right)));
            if (@TypeOf(op) == std.math.CompareOperator) return @intFromBool(std.math.compare(lhs, op, rhs));
            if (op == .min or op == .max) {
                const winner = if (keepFloatLeft(lhs, rhs, op == .min, folded)) left else right;
                // Runtime binary16 narrows the selected single, quieting a signaling NaN.
                return if (w == .word and !folded and winner & 0x7fff > 0x7c00) winner | 0x200 else winner;
            }
            if (w == .word and !folded) {
                if (std.math.isNan(lhs)) return left | 0x200;
                if (std.math.isNan(rhs)) return (right | 0x200) ^ @as(u16, if (op == .sub) 0x8000 else 0);
            }
            const result = floatArithmetic(op, lhs, rhs, folded);
            // Unlike the half arithmetic helpers, fmodf preserves the sign
            // of the invalid-operation NaN when narrowing back to half.
            if (w == .word and !folded and op != .rem and op != .mod and std.math.isNan(result)) return 0x7e00;
            return @as(U, @bitCast(result));
        },
        else => unreachable,
    }
}

pub const Op = enum {
    add,
    sub,
    mul,
    mul_high, // Upper half of the unsigned product.
    div,
    div_exact,
    div_ceil,
    mod,
    add_wrap,
    sub_wrap,
    mul_wrap,
    add_sat,
    sub_sat,
    mul_sat,
    bit_and,
    bit_or,
    xor,
    add_signed,
    sub_signed,
    mul_signed,
    add_sat_signed,
    sub_sat_signed,
    mul_sat_signed,
    div_trunc_signed,
    div_exact_signed,
    div_floor_signed,
    div_ceil_signed,
    rem_signed,
    mod_signed,

    pub fn supportsPadding(op: Op) bool {
        return switch (op) {
            .add, .sub, .mul, .add_wrap, .sub_wrap, .mul_wrap, .add_sat, .sub_sat, .mul_sat => true,
            .div_trunc_signed, .div_exact_signed, .div_floor_signed, .div_ceil_signed => true,
            else => false,
        };
    }

    pub fn unsignedDivision(op: Op) bool {
        return op == .div or op == .div_exact or op == .div_ceil or op == .mod;
    }

    pub fn signedDivision(op: Op) bool {
        return switch (op) {
            .div_trunc_signed, .div_exact_signed, .div_floor_signed, .div_ceil_signed, .rem_signed, .mod_signed => true,
            else => false,
        };
    }

    pub fn overflowed(op: Op, sign: std.lang.Signedness, width: Width, left: u64, right: u64) bool {
        const checked: Op = switch (op) {
            .add_wrap => if (sign == .signed) .add_signed else .add,
            .sub_wrap => if (sign == .signed) .sub_signed else .sub,
            .mul_wrap => if (sign == .signed) .mul_signed else .mul,
            else => unreachable,
        };
        _ = checked.eval(width, left, right) catch |err| switch (err) {
            error.Overflow => return true,
            error.DivisionByZero, error.UnexpectedRemainder => unreachable,
        };
        return false;
    }

    pub fn eval(op: Op, width: Width, left: u64, right: u64) error{ Overflow, DivisionByZero, UnexpectedRemainder }!u64 {
        return op.evalBits(width, 0, left, right);
    }

    pub fn evalBits(op: Op, width: Width, bits: u6, left: u64, right: u64) error{ Overflow, DivisionByZero, UnexpectedRemainder }!u64 {
        // The full product fits in u128. A wrapped difference on underflow
        // exceeds every width's mask and retains the correct low bits.
        const lhs: u128 = left;
        const rhs: u128 = right;
        const mask = if (bits == 0) width.mask() else lowMask(bits);
        const result = switch (op) {
            .add, .add_wrap, .add_sat => lhs + rhs,
            .sub, .sub_wrap => lhs -% rhs,
            .sub_sat => lhs -| rhs,
            .mul, .mul_wrap, .mul_sat => lhs * rhs,
            .mul_high => return @intCast((lhs * rhs) >> @intCast(@backingInt(width))),
            .div => if (right == 0) return error.DivisionByZero else left / right,
            .div_exact => try std.math.divExact(u64, left, right),
            .div_ceil => if (right == 0) return error.DivisionByZero else @divCeil(left, right),
            .mod => if (right == 0) return error.DivisionByZero else left % right,
            .div_trunc_signed, .div_exact_signed, .div_floor_signed, .div_ceil_signed, .rem_signed, .mod_signed => {
                const a = width.signedValue(left);
                const b = width.signedValue(right);
                if (b == 0) return error.DivisionByZero;
                // Remainders use the carrier's quotient; only a returned
                // quotient must also fit the logical signed width.
                if (b == -1 and a == ~@as(i64, @intCast(mask >> 1))) return error.Overflow;
                const n = switch (op) {
                    .div_trunc_signed => @divTrunc(a, b),
                    .div_exact_signed => try std.math.divExact(i64, a, b),
                    .div_floor_signed => @divFloor(a, b),
                    .div_ceil_signed => @divCeil(a, b),
                    .rem_signed => @rem(a, b),
                    .mod_signed => @mod(a, b),
                    else => unreachable,
                };
                return @as(u64, @bitCast(n)) & width.mask();
            },
            .bit_and => lhs & rhs,
            .bit_or => lhs | rhs,
            .xor => lhs ^ rhs,
            .add_signed, .sub_signed, .mul_signed, .add_sat_signed, .sub_sat_signed, .mul_sat_signed => blk: {
                const a: i128 = width.signedValue(left);
                const b: i128 = width.signedValue(right);
                const n = switch (op) {
                    .add_signed, .add_sat_signed => a + b,
                    .sub_signed, .sub_sat_signed => a - b,
                    .mul_signed, .mul_sat_signed => a * b,
                    else => unreachable,
                };
                const max = width.mask() >> 1;
                if (n < ~@as(i128, max) or n > max) {
                    if (op == .add_signed or op == .sub_signed or op == .mul_signed) return error.Overflow;
                    return if (n < 0) max + 1 else max;
                }
                break :blk @as(u128, @bitCast(n));
            },
        };
        switch (op) {
            .add, .sub, .mul => if (result > mask) return error.Overflow,
            .add_sat, .sub_sat, .mul_sat => return @intCast(@min(result, mask)),
            .add_signed, .sub_signed, .mul_signed, .add_sat_signed, .sub_sat_signed, .mul_sat_signed => {},
            .mul_high, .div_trunc_signed, .div_exact_signed, .div_floor_signed, .div_ceil_signed, .rem_signed, .mod_signed => unreachable,
            .div, .div_exact, .div_ceil, .mod, .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor => {},
        }
        return @intCast(result & mask);
    }
};
pub const Ref = u32;
/// One machine word per slot mask. Even if every argument takes two
/// aligned stack slots, the SysV cursor still fits in a byte.
pub const max_arguments = 64;

/// Require an exact high load/store so a partial eightbyte never crosses the object.
pub fn recordHigh(bytes: u32) ?Width {
    return switch (bytes) {
        9 => .byte,
        10 => .word,
        12 => .dword,
        16 => .qword,
        else => null,
    };
}

/// Save XMM0 (binary128) or ST(0) (binary80) here and yield the low word.
pub const ExtendedResult = struct { ptr: Ref, quad: bool };

/// Keep call-only metadata out of every Value. Each IR owner saves one
/// immutable copy, sharing the default for plain integer calls.
pub const CallAbi = struct {
    floats: FloatAbi,
    signed: std.bit_set.Static(max_arguments),
    extended_result: ?ExtendedResult,
    /// A second INTEGER result follows the call as pair_high (RDX).
    high_result: ?Width = null,
    /// Snapshot byte counts: two INTEGER eightbytes up to 16, MEMORY above.
    memory: []const u32 = &.{},

    pub const empty: CallAbi = .{ .floats = .empty, .signed = .empty, .extended_result = null };

    pub fn save(abi: CallAbi, arena: Allocator) !*const CallAbi {
        if (std.meta.eql(abi, empty)) return &empty;
        const saved = try arena.create(CallAbi);
        saved.* = abi;
        if (abi.memory.len != 0) saved.memory = try arena.dupe(u32, abi.memory);
        return saved;
    }
};

/// Width alone cannot distinguish a C float from its integer bit carrier.
/// Private scalar floats use integer carriers; vectors use the SSE bank.
pub const FloatAbi = struct {
    args: std.bit_set.Static(max_arguments),
    /// One qword reference to an immutable 16-byte snapshot in the IR.
    /// Native calls transfer the contents by value, never the reference.
    vectors: std.bit_set.Static(max_arguments),
    /// Like vectors, but passed on the stack even with free SSE registers.
    x87: std.bit_set.Static(max_arguments),
    result: bool,

    pub const empty: FloatAbi = .{ .args = .empty, .vectors = .empty, .x87 = .empty, .result = false };

    pub fn setScalar(abi: *FloatAbi, slot: usize) void {
        abi.args.set(slot);
    }

    pub fn snapshots(abi: FloatAbi) std.bit_set.Static(max_arguments) {
        return abi.vectors.unionWith(abi.x87);
    }

    fn validate(abi: FloatAbi, len: u8, result: Width) !void {
        if (abi.args.findLastSet()) |last| if (last >= len) return error.InvalidRef;
        if (abi.snapshots().findLastSet()) |last| if (last >= len) return error.InvalidRef;
        if (abi.vectors.intersectWith(abi.x87).count() != 0 or abi.snapshots().intersectWith(abi.args).count() != 0) return error.InvalidRef;
        if (abi.result and result == .byte) return error.WidthMismatch;
    }
};
pub const max_loop_values = 16;
// Forward joins can carry a full set of assignments plus the taken flag,
// status and payload pointer of an inlined early return. Loop transfers
// have their own parallel-copy budget.
pub const max_join_values = max_loop_values + 3;

pub const Reduce = enum { And, Or };

/// A checked range or a broadcast. Each result bit represents one byte.
pub const ByteVector = struct {
    kind: enum { address, splat },
    ref: Ref,

    fn read(vec: ByteVector, comptime len: u8, scratch: []const u64, mem: *const memory.Memory) !@Vector(len, u8) {
        return switch (vec.kind) {
            .address => mem.loadBytes(scratch[vec.ref], len),
            .splat => @splat(@as(u8, @truncate(scratch[vec.ref]))),
        };
    }
};

pub const AtomicRmw = enum { Xchg, Add, Sub, And, Nand, Or, Xor, Min, Max, FAdd, FSub, FMin, FMax };

pub const PackedFloat = enum {
    add,
    sub,
    mul,
    abs,
    negate,

    pub fn unary(op: PackedFloat) bool {
        return op == .abs or op == .negate;
    }

    pub fn lanes(width: Width) usize {
        // Half values occupy the low word of each dword, like scalar homes.
        return if (width == .qword) 2 else 4;
    }
};

pub const VectorCast = enum {
    widen,
    narrow,
    from_i32,
    from_u32,
    to_i32,
    to_u32,

    pub fn input(op: VectorCast) Width {
        return if (op == .narrow) .qword else .dword;
    }

    pub fn output(op: VectorCast) Width {
        return if (op == .widen) .qword else .dword;
    }

    pub fn lanes(op: VectorCast) usize {
        return if (op == .widen or op == .narrow) 2 else 4;
    }

    fn convert(op: VectorCast, bits: u64, folded: bool) !u64 {
        switch (op) {
            .widen, .narrow => return floatCastBits(op.input(), op.output(), bits, folded),
            .from_i32, .from_u32 => {
                const n: i64 = if (op == .from_i32) Width.dword.signedValue(bits) else @intCast(bits);
                return @as(u32, @bitCast(@as(f32, @floatFromInt(n))));
            },
            .to_i32, .to_u32 => {
                const x = floatValue(.dword, bits);
                if (!folded and std.math.isNan(x)) return if (op == .to_i32) 0x80000000 else 0xffffffff;
                return intFromFloat(.dword, if (op == .to_i32) .signed else .unsigned, x);
            },
        }
    }
};

pub const BaseAddress = struct { base: Ref, offset: usize };

pub fn baseAddress(values: []const Value, ref: Ref) !?BaseAddress {
    // Each subslice adds a byte offset. A fixed length alone doesn't prove a known start.
    var base = ref;
    var offset: usize = 0;
    while (true) {
        const ptr = values[base].kind;
        if (ptr == .data or ptr == .constant or ptr == .alloc) return .{ .base = base, .offset = offset };
        if (ptr != .binary or ptr.binary.op != .add) return null;
        const start = values[ptr.binary.rhs].kind;
        if (start != .constant) return null;
        offset = try std.math.add(usize, offset, start.constant);
        base = ptr.binary.lhs;
    }
}

pub const Load = @FieldType(@FieldType(Value, "kind"), "load");

/// A definition's index in Function.values is its Ref. All uses point back.
pub const Value = struct {
    /// Relative to the declaration. Synthetic values inherit the last row.
    line: ?u32 = null,
    width: Width,
    kind: union(enum) {
        parameter: u8,
        constant: u64,
        pause,
        breakpoint,
        return_address,
        frame_address,
        /// Read the current thread's self pointer without a TLS symbol relocation.
        thread_pointer,
        /// Address of a mutable va_list after this many named arguments.
        va_start: u8,
        /// Snapshot the pointed-to cursor and return the new cursor's address.
        va_copy: Ref,
        va_arg: Ref,
        /// Fetch a promoted double from the SSE bank or overflow area.
        va_arg_float: Ref,
        /// Block indices of the split and each arm's final jump, in branch order.
        merge: struct { branch: Ref, yes: Ref, no: Ref },
        /// Entry supplies the initial values. Back is the body's last repeat,
        /// even if it continues an outer loop, so codegen sees every call. Guard
        /// is the final comparison block, the header itself for a simple guard.
        loop_param: struct { entry: Ref, guard: Ref, back: Ref },
        call: struct {
            /// Qword callee address, or null for a direct binding by site.
            target: ?Ref = null,
            variadic: bool = false,
            start: Ref,
            len: u8,
            abi: *const CallAbi = &CallAbi.empty,
        },
        /// Volatile Linux syscall: RAX in/out, then RDI, RSI, RDX, R10, R8, R9 in order.
        /// Clobbers RCX, R11 and memory. No symbol binding or relocation.
        syscall: struct {
            start: Ref,
            len: u8,
            /// With two immediate numbers the only inputs are RDI and RSI.
            /// Clear RDI before the second syscall, with no spills or reloads.
            pair: ?[2]u32 = null,
        },
        /// Volatile Valgrind client request: RAX points to the request,
        /// RDX carries the default and result. May read and write memory.
        client_request: struct { ptr: Ref, default: Ref },
        /// Volatile EAX, ECX query. EAX is followed by EBX, ECX, EDX packed lanes.
        cpuid: [2]Ref,
        /// Volatile low half of XGETBV with ECX = 0. Clobbers ECX and EDX.
        xcr0,
        /// Volatile stores through one fixed register. No spills between ops.
        register_stores: struct { ptr: Ref, base: Naked.Reg, ops: []const Naked },
        alloc: struct { size: u32, alignment: u32, scalar: bool = false },
        data: u32,
        /// Same binding ordinals as data, resolved in the current thread.
        tls_address: u32,
        /// A volatile access executes exactly once in program order, even
        /// when its result is unused. It does not imply atomic ordering.
        load: struct { ptr: Ref, offset: u32, is_volatile: bool = false },
        /// Literal freezing needs proof that a stored pointer outlives the frame.
        store: struct { ptr: Ref, offset: u32, value: Ref, is_volatile: bool = false, nonlocal_pointer: bool = false },
        /// Naturally aligned, in program order. Loads and RMWs always
        /// provide seq_cst; only stores need a weaker variant on x86.
        atomic_load: Ref,
        atomic_store: struct { ptr: Ref, value: Ref, seq_cst: bool },
        atomic_rmw: struct { ptr: Ref, value: Ref, op: AtomicRmw, signed: bool },
        cmpxchg: struct { ptr: Ref, expected: Ref, value: Ref },
        /// Pointer to the active std.lang.StackTrace and its current index.
        error_trace,
        trace_save,
        /// Restore a saved qword index. Both trace effects return qword zero.
        trace_restore: Ref,
        /// Record this site on nonzero failure, regardless of operand width.
        trace_push: Ref,
        /// Charge one expanded call or unrolled repeat, plus this many nested folds.
        comptime_branch: u32,
        /// Raise the shared quota only if execution reaches this directive.
        comptime_quota: u32,
        /// Mark storage undefined and return dst. Only native Debug code chooses a byte pattern.
        poison: struct {
            dst: Ref,
            bytes: Ref,
            /// Explicit assignment to a borrowed scalar, not its initial allocation.
            local: ?Width = null,
        },
        /// Interpreter-only storage transfer, preserving undefined bytes.
        comptime_move: struct { src: Ref, dst: Ref, bytes: u32 },
        /// Copy into disjoint storage, preserving undefined bytes. Returns dst.
        copy_bytes: struct { src: Ref, dst: Ref, bytes: u32 },
        /// Fresh byte array on each execution, owned by this evaluation.
        comptime_snapshot: struct { src: Ref, len: Ref, seal: ?struct { ty: u32, alignment: u32 } = null },
        comptime_concat: struct { prefix: Ref, bytes: Ref, suffix: Ref, size: u32, alignment: u32 },
        /// A projection and its inverse share a declaration identity, even at offset zero.
        comptime_field: struct { ptr: Ref, identity: *const anyopaque, recover: bool },
        /// Copy one unaligned vector into a private allocation and return its address.
        snapshot_bytes: struct { src: Ref, dst: Ref, mask_width: Width },
        store_widened_bytes: struct { src: Ref, dst: Ref },
        and_bytes: struct { lhs: ByteVector, rhs: ByteVector, dst: Ref, mask_width: Width },
        /// Replace a private 128-bit chunk with unsigned lane magnitudes and return its address.
        abs_vector: struct { ptr: Ref, lane: Width },
        /// Four lhs lanes followed by four rhs lanes in arguments. Return dst.
        binary_dwords: struct { start: Ref, dst: Ref, op: Op },
        /// First result of one zero-padded chunk. Remaining lanes immediately follow.
        cast_vector: struct { start: Ref, op: VectorCast },
        /// One packed input for sign changes, two for arithmetic, in source order.
        float_chunk: struct { start: Ref, op: PackedFloat },
        packed_lane: u8,
        /// Bit i records equality at lane i at this point, independent of later writes.
        eq_bytes: struct { lhs: ByteVector, rhs: ByteVector },
        reduce_mask: struct { mask: Ref, op: Reduce },
        /// Lowest or highest true lane, or the false-lane splat for an empty mask.
        scan_mask: struct { mask: Ref, empty: u8, reverse: bool },
        /// Unsigned dividend and divisor, low words first, then remainder storage.
        /// Returns the low quotient word; pair_high immediately follows.
        divmod: [5]Ref,
        extended_binary: ExtendedBinary,
        extended_unary: ExtendedUnary,
        extended_mul_add: ExtendedMulAdd,
        extended_cast: ExtendedCast,
        extended_widen: ExtendedWiden,
        extended_narrow: ExtendedNarrow,
        pair_high,
        /// Fresh destination and two operands, all by address. Returns the overflow bit.
        word_math: struct { args: [3]Ref, plan: word_math.Plan },
        check_exact: Ref,
        float_unary: struct { op: FloatUnary, operand: Ref },
        mul_add: [3]Ref,
        float_binary: struct { op: FloatOp, lhs: Ref, rhs: Ref },
        float_compare: struct { op: std.math.CompareOperator, lhs: Ref, rhs: Ref },
        float_cast: Ref,
        float_from_int: struct { operand: Ref, sign: std.lang.Signedness },
        int_from_float: struct { operand: Ref, sign: std.lang.Signedness, reject_nan: bool = false },
        bounds: struct { index: Ref, len: Ref, inclusive: bool = false },
        copy: Ref,
        unary: struct { op: Unary, operand: Ref },
        bit_count: BitCount,
        shift: struct { op: Shift, operand: Ref, count: Ref },
        /// Logical bits for padded unsigned arithmetic and signed quotients; zero uses storage width.
        binary: struct { op: Op, lhs: Ref, rhs: Ref, bits: u6 = 0, overflow_site: u32 = 0, pointer_check: enum { none, offset, distance } = .none },
        /// Second result of the immediately preceding wrapping binary in this block.
        overflow: std.lang.Signedness,
        /// A multiword operation combines all lost bits in one word. Trap if any are set.
        check_overflow: Ref,
        widen: Ref,
        widen_signed: Ref,
        /// Changing signedness at equal width requires a clear sign bit.
        nonnegative: Ref,
        narrow_signed: struct { operand: Ref, bits: u8 },
        /// Shift counts and checked casts to u0 use a byte carrier.
        narrow: struct { operand: Ref, bits: u8, checked: bool },
    },
};

/// Append definitions for one source location. The caller owns the list
/// and discards the unfinished function on failure. Only indices survive add.
pub const Emitter = struct {
    values: *std.ArrayList(Value),
    arena: Allocator,
    line: ?u32,

    pub fn add(e: Emitter, value: Value) !Ref {
        const ref = std.math.cast(Ref, e.values.items.len) orelse return error.FunctionTooLarge;
        try e.values.append(e.arena, value);
        e.values.items[ref].line = e.line;
        return ref;
    }
};

/// One observed call for execution without a symbol table.
pub const Call = struct { target: ?u64 = null, arguments: []const u64, result: u64 };

/// Both successors are forward indices in Function.blocks.
pub const Branch = struct {
    op: std.math.CompareOperator,
    signed: bool,
    lhs: Ref,
    rhs: Ref,
    yes: Ref,
    no: Ref,
};

/// Supply the header's leading loop parameters in parallel, in definition order.
pub const LoopTransfer = struct {
    target: Ref,
    start: Ref,
    len: u8,
    /// A break returns through the header without executing a Zig repeat.
    exits: bool,

    pub fn carry(target: Ref, start: Ref, len: u8) LoopTransfer {
        return .{ .target = target, .start = start, .len = len, .exits = false };
    }
};

/// Definitions run from the previous end (or zero) up to but excluding end.
pub const Block = struct {
    const Transfer = struct {
        target: Ref,
        /// A scalar Ref, or the start of len exact-width Refs in arguments.
        value: Ref,
        /// Zero when a label break is the sole predecessor of its continuation.
        len: u8 = 1,
        sign_extend: bool = false,
    };

    /// Source line of the exit, relative to the function declaration.
    line: ?u32 = null,
    /// A direct error return, even when the status is computed at runtime.
    returns_error: bool = false,
    end: Ref,
    exit: union(enum) {
        ret: Ref,
        trap,
        branch: Branch,
        jump: Transfer,
        enter: LoopTransfer,
        repeat: LoopTransfer,
    },
};

/// Naked bodies have no SSA values, stack slots or implicit return.
pub const Naked = struct {
    line: u32,
    op: Naked.Op,

    pub const Reg = u4;
    const Pair = struct { src: Reg, dst: Reg };
    pub const Address = struct { base: Reg, displacement: i32 };
    const Memory = struct { reg: Reg, address: Address };
    const Immediate = struct { dst: Reg, value: i32 };
    pub const Op = union(enum) {
        movl: Immediate,
        movl_reg: Pair,
        movq: Pair,
        loadq: Memory,
        storeq: Memory,
        lea_rip: Reg,
        andq: Immediate,
        subq: Immediate,
        testq: Pair,
        xorl: Pair,
        popq: Reg,
        callq: Reg,
        undefined_rip,
        label: u8,
        jz: usize,
        syscall,
        ret,
        ud2,
    };
};

pub const Function = struct {
    naked: ?[]const Naked = null,
    values: []const Value,
    /// Calls, transfers and packed arithmetic select contiguous operands here.
    arguments: []const Ref,
    blocks: []const Block,
    result: Width,
    /// Only exported integer results need ABI extension beyond their logical width.
    result_extension: ?std.lang.Signedness = null,
    /// Only exported functions receive arguments in the SysV float registers.
    floats: ?FloatAbi = null,
    /// Entry and C boundaries calling auto own 32 addresses. Auto inherits.
    trace: ?enum { owner, inherited } = null,

    fn start(f: *const Function, block: usize) Ref {
        return if (block == 0) 0 else f.blocks[block - 1].end;
    }

    fn accessMask(f: Function, local: Ref, access: anytype, width: Width) u64 {
        const addr = (baseAddress(f.values, access.ptr) catch return 0) orelse return 0;
        const offset = addr.offset +| access.offset;
        if (addr.base != local or offset >= 8) return 0;
        return width.mask() << @intCast(offset * 8);
    }

    /// After validation, follow only surviving assignments. A byte is undefined
    /// at a join if any incoming edge still carries it. Calls prove no stores.
    pub fn undefinedLoad(f: Function, arena: Allocator) !?Ref {
        const Edge = struct { block: Ref, mask: u64 };
        var pending: std.ArrayList(Edge) = .empty;
        var seen: []u64 = &.{};
        for (f.blocks, 0..) |origin, i| {
            for (f.values[f.start(i)..origin.end], f.start(i)..) |value, site| {
                if (value.kind != .poison) continue;
                const poison = value.kind.poison;
                var mask = (poison.local orelse continue).mask();
                if (seen.len == 0) seen = try arena.alloc(u64, f.blocks.len);
                @memset(seen, 0);
                var block = origin;
                var first = site + 1;
                while (true) {
                    for (f.values[first..block.end], first..) |v, index| switch (v.kind) {
                        .store => |w| {
                            mask &= ~f.accessMask(poison.dst, w, v.width);
                            if (mask == 0) break;
                        },
                        .load => |r| if (mask & f.accessMask(poison.dst, r, v.width) != 0) return @intCast(index),
                        else => {},
                    } else switch (block.exit) {
                        .trap, .ret => {},
                        .branch => |b| {
                            try pending.append(arena, .{ .block = b.yes, .mask = mask });
                            try pending.append(arena, .{ .block = b.no, .mask = mask });
                        },
                        inline .jump, .enter => |j| try pending.append(arena, .{ .block = j.target, .mask = mask }),
                        .repeat => |r| {
                            // A break feeds the header its terminating arguments.
                            const guard = f.values[f.start(r.target)].kind.loop_param.guard;
                            try pending.append(arena, .{ .block = if (r.exits) f.blocks[guard].exit.branch.no else r.target, .mask = mask });
                        },
                    }
                    while (pending.pop()) |edge| {
                        mask = edge.mask & ~seen[edge.block];
                        if (mask == 0) continue;
                        seen[edge.block] |= mask;
                        block = f.blocks[edge.block];
                        first = f.start(edge.block);
                        break;
                    } else break;
                }
            }
        }
        return null;
    }

    fn split(f: Function, block: usize) ?Ref {
        const first = f.start(block);
        if (first == f.blocks[block].end) return null;
        const kind = f.values[first].kind;
        return if (kind == .merge) kind.merge.branch else null;
    }

    pub fn parent(f: Function, block: usize) !usize {
        if (f.split(block)) |branch| return branch;
        // Only entry dominates the header, even on later iterations.
        if (block > 0 and f.blocks[block - 1].exit == .enter) return block - 1;
        var i = block;
        while (i > 0) {
            i -= 1;
            switch (f.blocks[i].exit) {
                .ret, .trap, .enter, .repeat => {},
                .jump => |j| if (j.len == 0 and j.target == block) return i,
                .branch => |b| if (b.yes == block or b.no == block) return i,
            }
        }
        return error.InvalidRef;
    }

    // Consecutive simple diamonds have a dominating split every three blocks.
    // Keep just the current run so even repeated uses of a distant merge can
    // find their owner by binary search without a table of dominators.
    const Chain = struct { first: usize = 0, last: usize = 0 };

    fn widthOf(f: Function, chain: Chain, block: usize, end: usize, ref: Ref) !Width {
        if (ref >= end) return error.InvalidRef;
        // Entry definitions dominate every block. Walking back to entry
        // for every guard on a parameter makes a chain quadratic.
        if (ref < f.blocks[0].end) return f.values[ref].width;
        var owner = block;
        while (ref < f.start(owner)) {
            owner = try f.parent(owner);
            if (ref >= f.blocks[owner].end) return error.InvalidRef;
            if (owner <= chain.first or owner > chain.last or ref >= f.start(owner)) continue;

            // Only splits can be parents in this run. Locate the definition
            // and reject either arm between consecutive splits.
            var lo = chain.first;
            var hi = owner;
            while (lo < hi) {
                const mid = lo + (hi - lo) / 2;
                if (ref < f.blocks[mid].end) hi = mid else lo = mid + 1;
            }
            if ((lo - chain.first) % 3 != 0) return error.InvalidRef;
            owner = lo;
        }
        return f.values[ref].width;
    }

    /// The binding owner checks call signatures. Each incoming edge of a
    /// merge selects how to extend its value to the declared width.
    pub fn validate(f: Function) !void {
        if (f.naked != null) {
            if (f.values.len != 0 or f.blocks.len != 0 or f.arguments.len != 0 or f.floats != null or f.result_extension != null) return error.InvalidRef;
            const ops = f.naked.?;
            for (ops, 0..) |inst, i| if (inst.op == .jz) {
                const target = inst.op.jz;
                if (target <= i or target >= ops.len or ops[target].op != .label) return error.InvalidRef;
            };
            return;
        }
        // Ordinary blocks prove one branch or jump edge, joins two transfers and
        // headers one entry plus each validated repeat.
        // Matching the total rules out extra edges without a predecessor table.
        var edges: usize = 0;
        var joins: usize = 0;
        var first_nested = f.blocks.len;
        var chain: Chain = .{};
        for (f.blocks, 0..) |block, index| {
            if (block.end < f.start(index) or block.end > f.values.len) return error.InvalidRef;
            if (f.split(index)) |branch| {
                if (index != chain.last + 3 or branch != chain.last) chain.first = index;
                chain.last = index;
                joins += 1;
            } else if (index != 0) _ = try f.parent(index);
            try f.validateValues(index, chain);
            switch (block.exit) {
                .trap => {},
                .ret => |ref| if (try f.widthOf(chain, index, block.end, ref) != f.result) return error.WidthMismatch,
                .jump => |j| {
                    if (j.target <= index or j.target >= f.blocks.len) return error.InvalidRef;
                    if (j.len == 0 and (j.value != 0 or j.sign_extend)) return error.InvalidRef;
                    edges += 1;
                },
                .enter => |e| {
                    if (e.target != index + 1 or e.target >= f.blocks.len) return error.InvalidRef;
                    try f.validateTransfer(chain, index, e);
                    // An inlined condition can start with a loop. It must
                    // finish before the enclosing guard tests the result.
                    const first = f.start(index);
                    if (first < block.end and f.values[first].kind == .loop_param and
                        f.values[block.end].kind.loop_param.back >= f.values[first].kind.loop_param.guard) return error.InvalidRef;
                    edges += 1;
                },
                .repeat => |r| {
                    if (r.target >= index) return error.InvalidRef;
                    try f.validateTransfer(chain, index, r);
                    joins += 1;
                    // Only now have all joins in the guard been validated.
                    const loop = f.values[f.start(r.target)].kind.loop_param;
                    if (loop.guard >= index) return error.InvalidRef;
                    try f.validatePath(r.target, loop.guard);
                    const exit = f.blocks[loop.guard].exit;
                    if (exit != .branch or exit.branch.no != loop.back + 1) return error.InvalidRef;
                    try f.validateBody(exit.branch.yes, index);
                    if (f.blocks[loop.back].exit.repeat.target != r.target) first_nested = @min(first_nested, loop.entry);
                    edges += 1;
                },
                .branch => |b| {
                    if (b.yes <= index or b.no <= index or b.yes >= f.blocks.len or b.no >= f.blocks.len) return error.InvalidRef;
                    edges += 2;
                    if (try f.widthOf(chain, index, block.end, b.lhs) != try f.widthOf(chain, index, block.end, b.rhs)) return error.WidthMismatch;
                },
            }
        }
        if (edges + 1 != f.blocks.len + joins or f.start(f.blocks.len) != f.values.len) return error.InvalidRef;

        // A final outer repeat must also belong to the inner body. Only
        // walk its parents once the intervening joins have been checked.
        for (f.blocks[first_nested..]) |block| {
            if (block.exit != .enter) continue;
            const header = block.exit.enter.target;
            const loop = f.values[block.end].kind.loop_param;
            const target = f.blocks[loop.back].exit.repeat.target;
            if (target == header) continue;
            const outer = f.values[f.start(target)].kind.loop_param;
            if (outer.guard >= header or outer.back <= loop.back) return error.InvalidRef;
            try f.validateBody(f.blocks[loop.guard].exit.branch.yes, loop.back);
        }
    }

    fn validateBody(f: Function, body: Ref, repeat: usize) !void {
        var owner = repeat;
        while (owner > body) owner = try f.parent(owner);
        if (owner != body) return error.InvalidRef;
    }

    fn validateTransfer(f: Function, chain: Chain, index: usize, edge: LoopTransfer) !void {
        if (edge.len == 0 or edge.len > max_loop_values) return error.InvalidRef;
        if (edge.start > f.arguments.len or edge.len > f.arguments.len - edge.start) return error.InvalidRef;
        // On entry the header's end has not yet been validated.
        const first = f.start(edge.target);
        const end = f.blocks[edge.target].end;
        if (end > f.values.len or first > end or edge.len > end - first) return error.InvalidRef;
        for (f.arguments[edge.start..][0..edge.len], f.values[first..][0..edge.len]) |ref, param| {
            if (param.kind != .loop_param) return error.InvalidRef;
            const p = param.kind.loop_param;
            const loop = f.values[first].kind.loop_param;
            if (p.guard != loop.guard or p.back != loop.back) return error.InvalidRef;
            if (index < edge.target) {
                if (p.entry != index) return error.InvalidRef;
            } else if (index > p.back or edge.len != f.blocks[p.entry].exit.enter.len) return error.InvalidRef;
            if (try f.widthOf(chain, index, f.blocks[index].end, ref) != param.width) return error.WidthMismatch;
        }
    }

    fn validatePath(f: Function, first: Ref, last: usize) !void {
        // Collapse nested diamonds, loops and guards. A checked unwrap
        // traps and a failed try returns; only the other edge can continue.
        var arm = last;
        var skipped: [64]Ref = undefined;
        var depth: usize = 0;
        while (arm > first) {
            if (f.split(arm)) |branch| {
                arm = branch;
                continue;
            }
            // A loop falls through on its guard's false edge. The final
            // repeat has already proved the path from header to guard.
            const prev = f.blocks[arm - 1].exit;
            if (prev == .repeat and prev.repeat.target >= first) {
                const loop = f.values[f.start(prev.repeat.target)].kind.loop_param;
                if (loop.back == arm - 1) {
                    if (f.blocks[loop.guard].exit.branch.no != arm) return error.InvalidRef;
                    arm = loop.entry;
                    continue;
                }
            }
            const predecessor = try f.parent(arm);
            const start_skip = predecessor + 1;
            switch (f.blocks[predecessor].exit) {
                .jump => if (start_skip >= arm) return error.InvalidRef,
                .branch => |guard| {
                    if (guard.yes != start_skip) return error.InvalidRef;
                    if (guard.yes == arm) {
                        if (depth == 0 or skipped[depth - 1] != guard.no) return error.InvalidRef;
                        depth -= 1;
                        arm = predecessor;
                        continue;
                    }
                    if (guard.no != arm) return error.InvalidRef;
                },
                else => return error.InvalidRef,
            }
            // One break can skip several nested else arms. Each starts
            // beyond the reach of all forward edges in the previous arm.
            const base = depth;
            var reach = predecessor;
            for (f.blocks[start_skip..arm], start_skip..) |block, index| {
                if (index > reach and f.blocks[predecessor].exit == .jump) {
                    if (depth == skipped.len) return error.InvalidRef;
                    skipped[depth] = @intCast(index);
                    depth += 1;
                }
                switch (block.exit) {
                    .trap, .ret => {},
                    .enter => |e| {
                        if (e.target >= arm) return error.InvalidRef;
                        reach = @max(reach, f.values[f.start(e.target)].kind.loop_param.back);
                    },
                    .repeat => |back| {
                        const loop = f.values[f.start(back.target)].kind.loop_param;
                        if (loop.entry >= start_skip and loop.back < arm) continue;
                        // A failed try can leave the current loop before the join.
                        if (loop.guard >= first or loop.back < last) return error.InvalidRef;
                    },
                    .branch => |b| reach = @max(reach, b.yes, b.no),
                    .jump => |j| reach = @max(reach, j.target),
                }
                if (reach >= arm) return error.InvalidRef;
            }
            // The backward walk encounters the innermost guard first.
            std.mem.reverse(Ref, skipped[base..depth]);
            arm = predecessor;
        }
        if (arm != first or depth != 0) return error.InvalidRef;
    }

    fn validateArm(f: Function, chain: Chain, first: Ref, last: Ref, join: usize, params: []const Value) !void {
        if (last >= join) return error.InvalidRef;
        const block = f.blocks[last];
        if (block.exit != .jump or block.exit.jump.target != join) return error.InvalidRef;
        try f.validatePath(first, last);
        const edge = block.exit.jump;
        if (edge.len != params.len) return error.InvalidRef;
        if (edge.len == 1) {
            const from = try f.widthOf(chain, last, block.end, edge.value);
            if (edge.sign_extend and from == params[0].width) return error.InvalidWiden;
            if (!from.integer().canCoerceTo(params[0].width.integer())) return error.WidthMismatch;
            return;
        }
        if (edge.sign_extend) return error.InvalidWiden;
        if (edge.value > f.arguments.len or edge.len > f.arguments.len - edge.value) return error.InvalidRef;
        for (f.arguments[edge.value..][0..edge.len], params) |ref, param| {
            if (try f.widthOf(chain, last, block.end, ref) != param.width) return error.WidthMismatch;
        }
    }

    fn vectorAddress(f: Function, chain: Chain, index: usize, i: usize, ref: Ref, mask_width: Width) !void {
        if (try f.widthOf(chain, index, i, ref) != .qword) return error.WidthMismatch;
        const ptr = f.values[ref].kind;
        if (ptr == .alloc and ptr.alloc.size < @backingInt(mask_width)) return error.OutOfBounds;
        if (ptr == .snapshot_bytes and ptr.snapshot_bytes.mask_width != mask_width) return error.WidthMismatch;
        if (ptr == .and_bytes and ptr.and_bytes.mask_width != mask_width) return error.WidthMismatch;
    }

    fn validateLanes(f: Function, index: usize, i: usize, count: usize) !void {
        if (f.blocks[index].end - i < count) return error.InvalidRef;
        for (1..count) |j| {
            const lane = f.values[i + j];
            if (lane.kind != .packed_lane or lane.kind.packed_lane != j or lane.width != f.values[i].width) return error.InvalidRef;
        }
    }

    fn validateValues(f: Function, index: usize, chain: Chain) !void {
        var parameters: u8 = 0;
        var merged: usize = 0;
        const floats = f.floats orelse FloatAbi.empty;
        for (f.start(index)..f.blocks[index].end) |i| {
            const v = f.values[i];
            switch (v.kind) {
                .parameter => |slot| {
                    if (index != 0 or slot != i or slot != parameters or slot >= max_arguments) return error.InvalidRef;
                    if (floats.args.isSet(slot) and v.width == .byte) return error.WidthMismatch;
                    if (floats.snapshots().isSet(slot) and v.width != .qword) return error.WidthMismatch;
                    parameters += 1;
                },
                .constant => |n| if (n > v.width.mask()) return error.OutOfRange,
                .comptime_branch, .comptime_quota => {},
                .error_trace, .trace_save, .trace_restore, .trace_push => {
                    if (f.trace == null) return error.InvalidRef;
                    if (v.width != .qword) return error.WidthMismatch;
                    switch (v.kind) {
                        .trace_restore => |ref| if (try f.widthOf(chain, index, i, ref) != .qword) return error.WidthMismatch,
                        .trace_push => |ref| _ = try f.widthOf(chain, index, i, ref),
                        else => {},
                    }
                },
                .alloc => |a| {
                    if (v.width != .qword) return error.WidthMismatch;
                    if (a.size == 0) return error.InvalidSize;
                    if (@popCount(a.alignment) != 1) return error.InvalidAlignment;
                },
                .pause, .breakpoint => if (v.width != .byte) return error.WidthMismatch,
                .xcr0 => if (v.width != .dword) return error.WidthMismatch,
                .data, .tls_address, .return_address, .frame_address, .thread_pointer => if (v.width != .qword) return error.WidthMismatch,
                .va_start => |prefix| {
                    if (index != 0 or prefix != parameters or floats.snapshots().count() != 0) return error.InvalidRef;
                    for (f.values[parameters..i]) |prior| if (prior.kind != .constant) return error.InvalidRef;
                    if (v.width != .qword) return error.WidthMismatch;
                },
                .va_copy, .va_arg, .va_arg_float => |cursor| {
                    if (try f.widthOf(chain, index, i, cursor) != .qword) return error.WidthMismatch;
                    const source = f.values[cursor].kind;
                    if (source != .va_start and source != .va_copy and source != .parameter) return error.InvalidRef;
                    if (v.width != .qword and !(v.kind == .va_arg and v.width == .dword)) return error.WidthMismatch;
                },
                inline .load, .store => |access, tag| {
                    if (try f.widthOf(chain, index, i, access.ptr) != .qword) return error.WidthMismatch;
                    if (access.offset > std.math.maxInt(i32)) return error.OutOfRange;
                    if (tag == .store and try f.widthOf(chain, index, i, access.value) != v.width) return error.WidthMismatch;
                },
                .atomic_load => |ptr| if (try f.widthOf(chain, index, i, ptr) != .qword) return error.WidthMismatch,
                inline .atomic_store, .atomic_rmw, .cmpxchg => |a, tag| {
                    if (try f.widthOf(chain, index, i, a.ptr) != .qword or
                        try f.widthOf(chain, index, i, a.value) != v.width) return error.WidthMismatch;
                    if (tag == .cmpxchg and try f.widthOf(chain, index, i, a.expected) != v.width) return error.WidthMismatch;
                    if (tag == .atomic_rmw) switch (a.op) {
                        .FAdd, .FSub, .FMin, .FMax => if (v.width != .dword and v.width != .qword) return error.WidthMismatch,
                        else => {},
                    };
                },
                .poison => |r| {
                    if (v.width != .qword or try f.widthOf(chain, index, i, r.dst) != .qword or
                        try f.widthOf(chain, index, i, r.bytes) != .qword) return error.WidthMismatch;
                },
                inline .comptime_move, .copy_bytes => |r| {
                    if (v.width != .qword or try f.widthOf(chain, index, i, r.src) != .qword or
                        try f.widthOf(chain, index, i, r.dst) != .qword) return error.WidthMismatch;
                },
                .comptime_snapshot => |r| {
                    if (v.width != .qword or try f.widthOf(chain, index, i, r.src) != .qword or
                        try f.widthOf(chain, index, i, r.len) != .qword) return error.WidthMismatch;
                },
                .comptime_concat => |r| {
                    if (v.width != .qword) return error.WidthMismatch;
                    for ([_]Ref{ r.prefix, r.bytes, r.suffix }) |ref| if (try f.widthOf(chain, index, i, ref) != .qword) return error.WidthMismatch;
                },
                .comptime_field => |r| {
                    if (v.width != .qword or try f.widthOf(chain, index, i, r.ptr) != .qword) return error.WidthMismatch;
                },
                .store_widened_bytes => |r| {
                    if (v.width != .qword) return error.WidthMismatch;
                    try f.vectorAddress(chain, index, i, r.src, .byte);
                    try f.vectorAddress(chain, index, i, r.dst, .word);
                },
                .snapshot_bytes => |r| {
                    if (v.width != .qword or (r.mask_width != .byte and r.mask_width != .word)) return error.WidthMismatch;
                    try f.vectorAddress(chain, index, i, r.src, r.mask_width);
                    try f.vectorAddress(chain, index, i, r.dst, r.mask_width);
                    if (f.values[r.dst].kind != .alloc) return error.InvalidRef;
                },
                .abs_vector => |r| {
                    if (v.width != .qword) return error.WidthMismatch;
                    try f.vectorAddress(chain, index, i, r.ptr, .word);
                    if (f.values[r.ptr].kind != .alloc) return error.InvalidRef;
                },
                inline .cast_vector, .float_chunk => |r, tag| {
                    const cast = tag == .cast_vector;
                    if (cast) {
                        if (v.width != r.op.output()) return error.WidthMismatch;
                    } else if (v.width == .byte or (v.width == .word and !r.op.unary())) return error.WidthMismatch;
                    const count = if (cast) r.op.lanes() else PackedFloat.lanes(v.width);
                    const inputs = if (cast or r.op.unary()) count else 2 * count;
                    const width = if (cast) r.op.input() else v.width;
                    if (r.start > f.arguments.len or f.arguments.len - r.start < inputs) return error.InvalidRef;
                    try f.validateLanes(index, i, count);
                    for (f.arguments[r.start..][0..inputs]) |ref| if (try f.widthOf(chain, index, i, ref) != width) return error.WidthMismatch;
                },
                .cpuid => |inputs| {
                    if (v.width != .dword) return error.WidthMismatch;
                    for (inputs) |ref| if (try f.widthOf(chain, index, i, ref) != .dword) return error.WidthMismatch;
                    try f.validateLanes(index, i, 4);
                },
                .packed_lane => |j| {
                    if (j == 0 or j > i - f.start(index)) return error.InvalidRef;
                    const head = f.values[i - j].kind;
                    const count = switch (head) {
                        .cast_vector => |r| r.op.lanes(),
                        .float_chunk => PackedFloat.lanes(v.width),
                        .cpuid => 4,
                        else => return error.InvalidRef,
                    };
                    if (j >= count) return error.InvalidRef;
                },
                .binary_dwords => |r| {
                    if (v.width != .qword) return error.WidthMismatch;
                    try f.vectorAddress(chain, index, i, r.dst, .word);
                    if (f.values[r.dst].kind != .alloc) return error.InvalidRef;
                    if (r.start > f.arguments.len or f.arguments.len - r.start < 8) return error.InvalidRef;
                    for (f.arguments[r.start..][0..8]) |ref| if (try f.widthOf(chain, index, i, ref) != .dword) return error.WidthMismatch;
                    switch (r.op) {
                        .add, .sub, .mul, .add_signed, .sub_signed, .mul_signed, .add_wrap, .sub_wrap, .mul_wrap => {},
                        else => return error.InvalidRef,
                    }
                },
                inline .eq_bytes, .and_bytes => |r, tag| {
                    const width = if (tag == .eq_bytes) v.width else r.mask_width;
                    if (width != .byte and width != .word) return error.WidthMismatch;
                    if (tag == .and_bytes) {
                        if (v.width != .qword) return error.WidthMismatch;
                        try f.vectorAddress(chain, index, i, r.dst, width);
                        if (f.values[r.dst].kind != .alloc) return error.InvalidRef;
                    }
                    for ([_]ByteVector{ r.lhs, r.rhs }) |vec| switch (vec.kind) {
                        .address => try f.vectorAddress(chain, index, i, vec.ref, width),
                        .splat => if (try f.widthOf(chain, index, i, vec.ref) != .byte) return error.WidthMismatch,
                    };
                },
                inline .reduce_mask, .scan_mask => |r| {
                    const width = try f.widthOf(chain, index, i, r.mask);
                    if (v.width != .byte or (width != .byte and width != .word)) return error.WidthMismatch;
                },
                .bounds => |b| {
                    const idx = try f.widthOf(chain, index, i, b.index);
                    const len = try f.widthOf(chain, index, i, b.len);
                    if (idx != .qword or len != .qword or v.width != .qword) return error.WidthMismatch;
                },
                .loop_param => |p| {
                    if (index == 0 or (f.blocks[index].exit != .branch and f.blocks[index].exit != .enter)) return error.InvalidRef;
                    const entry = f.blocks[index - 1].exit;
                    if (entry != .enter or i - f.start(index) >= entry.enter.len) return error.InvalidRef;
                    if (p.back <= index or p.back >= f.blocks.len) return error.InvalidRef;
                    const back = f.blocks[p.back].exit;
                    if (back != .repeat) return error.InvalidRef;
                    if (back.repeat.target == index) {
                        if (back.repeat.len != entry.enter.len) return error.InvalidRef;
                    } else if (i == f.start(index)) {
                        // Another arm must still supply this header's parameters.
                        if (back.repeat.target >= index or p.guard < index or p.guard >= p.back) return error.InvalidRef;
                        for (f.blocks[p.guard + 1 .. p.back]) |arm| {
                            if (arm.exit == .repeat and arm.exit.repeat.target == index) break;
                        } else return error.InvalidRef;
                    }
                },
                .merge => |m| {
                    if (i < merged) continue;
                    if (i != f.start(index) or m.branch >= index or m.yes == m.no) return error.InvalidRef;
                    const exit = f.blocks[m.branch].exit;
                    if (exit != .branch) return error.InvalidRef;
                    merged = i + 1;
                    while (merged < f.blocks[index].end and f.values[merged].kind == .merge) : (merged += 1) {
                        if (merged - i >= max_join_values or !std.meta.eql(m, f.values[merged].kind.merge)) return error.InvalidRef;
                    }
                    try f.validateArm(chain, exit.branch.yes, m.yes, index, f.values[i..merged]);
                    try f.validateArm(chain, exit.branch.no, m.no, index, f.values[i..merged]);
                },
                .call => |call| {
                    if (call.variadic and (call.target != null or call.abi.floats.snapshots().count() != 0)) return error.InvalidRef;
                    if (call.abi.high_result != null) {
                        if (call.variadic or call.target != null or call.abi.floats.result or v.width != .qword) return error.InvalidRef;
                        if (i + 1 >= f.blocks[index].end or f.values[i + 1].kind != .pair_high) return error.InvalidRef;
                    }
                    if (call.target) |ref| {
                        if (try f.widthOf(chain, index, i, ref) != .qword) return error.WidthMismatch;
                    }
                    if (call.abi.extended_result) |result| {
                        if (call.target == null or call.abi.floats.result or v.width != .qword) return error.InvalidRef;
                        try f.vectorAddress(chain, index, i, result.ptr, .word);
                        if (f.values[result.ptr].kind != .alloc) return error.InvalidRef;
                    }
                    if (call.len > max_arguments or call.start > f.arguments.len or call.len > f.arguments.len - call.start) return error.InvalidRef;
                    try call.abi.floats.validate(call.len, v.width);
                    const sizes = call.abi.memory;
                    if (sizes.len != 0 and (sizes.len != call.len or call.variadic)) return error.InvalidRef;
                    if (call.abi.signed.findLastSet()) |last| if (last >= call.len) return error.InvalidRef;
                    if (call.abi.signed.intersectWith(call.abi.floats.snapshots().unionWith(call.abi.floats.args)).count() != 0) return error.InvalidRef;
                    for (f.arguments[call.start..][0..call.len], 0..) |ref, slot| {
                        if (sizes.len != 0 and sizes[slot] != 0) {
                            if ((sizes[slot] <= 16 and recordHigh(sizes[slot]) == null) or call.abi.signed.isSet(slot) or call.abi.floats.args.isSet(slot) or
                                call.abi.floats.snapshots().isSet(slot)) return error.InvalidRef;
                            if (try f.widthOf(chain, index, i, ref) != .qword) return error.WidthMismatch;
                            const ptr = f.values[ref].kind;
                            if (ptr == .alloc and ptr.alloc.size < sizes[slot]) return error.OutOfBounds;
                            continue;
                        }
                        if (call.abi.floats.snapshots().isSet(slot)) {
                            try f.vectorAddress(chain, index, i, ref, .word);
                            continue;
                        }
                        const width = try f.widthOf(chain, index, i, ref);
                        if (call.abi.floats.args.isSet(slot) and width == .byte) return error.WidthMismatch;
                    }
                },
                .register_stores => |stores| {
                    if (v.width != .qword or try f.widthOf(chain, index, i, stores.ptr) != .qword) return error.WidthMismatch;
                    switch (stores.base) {
                        1, 2, 6...11 => {},
                        else => return error.InvalidRef,
                    }
                    for (stores.ops) |inst| switch (inst.op) {
                        .storeq => |m| if (m.address.base != stores.base) return error.InvalidRef,
                        .lea_rip => |reg| if (reg != 0) return error.InvalidRef,
                        else => return error.InvalidRef,
                    };
                },
                .client_request => |request| {
                    if (v.width != .qword or try f.widthOf(chain, index, i, request.ptr) != .qword or
                        try f.widthOf(chain, index, i, request.default) != .qword) return error.WidthMismatch;
                },
                .syscall => |args| {
                    if (args.len == 0 or args.len > 7 or args.start > f.arguments.len or args.len > f.arguments.len - args.start) return error.InvalidRef;
                    if (args.pair != null and args.len != 2) return error.InvalidRef;
                    if (v.width != .qword) return error.WidthMismatch;
                    for (f.arguments[args.start..][0..args.len]) |ref| {
                        if (try f.widthOf(chain, index, i, ref) != .qword) return error.WidthMismatch;
                    }
                },
                .copy => |ref| if (try f.widthOf(chain, index, i, ref) != v.width) return error.WidthMismatch,
                .unary => |u| if (try f.widthOf(chain, index, i, u.operand) != v.width) return error.WidthMismatch,
                .bit_count => |c| {
                    const from = try f.widthOf(chain, index, i, c.operand);
                    if (c.bits == 0 or Width.forBits(c.bits) != from or v.width != .byte) return error.WidthMismatch;
                },
                .nonnegative => |ref| if (try f.widthOf(chain, index, i, ref) != v.width) return error.WidthMismatch,
                .check_overflow, .check_exact => |ref| if (v.width != .qword or try f.widthOf(chain, index, i, ref) != .qword) return error.WidthMismatch,
                .word_math => |d| {
                    if (v.width != .qword or d.plan.bits <= 128) return error.WidthMismatch;
                    for (d.args) |ref| if (try f.widthOf(chain, index, i, ref) != .qword) return error.WidthMismatch;
                    const dst = f.values[d.args[0]].kind;
                    if (dst != .alloc or dst.alloc.size < d.plan.bytes()) return error.InvalidRef;
                },
                .extended_narrow => |n| {
                    if (v.width == .byte) return error.WidthMismatch;
                    for (n.args) |ref| if (try f.widthOf(chain, index, i, ref) != .qword) return error.WidthMismatch;
                },
                inline .divmod, .extended_binary, .extended_unary, .extended_mul_add, .extended_cast, .extended_widen => |value, tag| {
                    const args = if (tag == .divmod) value else value.args;
                    if (v.width != .qword) return error.WidthMismatch;
                    const width: Width = if (tag == .extended_widen) value.from else .qword;
                    if (width == .byte) return error.WidthMismatch;
                    for (args) |ref| if (try f.widthOf(chain, index, i, ref) != width) return error.WidthMismatch;
                    if (tag == .divmod) {
                        const dst = f.values[args[4]].kind;
                        if (dst != .alloc or dst.alloc.size < 16 or dst.alloc.alignment < 16) return error.InvalidRef;
                    }
                    if (i + 1 >= f.blocks[index].end or f.values[i + 1].kind != .pair_high) return error.InvalidRef;
                },
                .pair_high => {
                    if (i == f.start(index)) return error.InvalidRef;
                    const width: Width = switch (f.values[i - 1].kind) {
                        .call => |call| call.abi.high_result orelse return error.InvalidRef,
                        .divmod, .extended_binary, .extended_unary, .extended_mul_add, .extended_cast, .extended_widen => .qword,
                        else => return error.InvalidRef,
                    };
                    if (v.width != width) return error.WidthMismatch;
                },

                .shift => |s| {
                    if (try f.widthOf(chain, index, i, s.operand) != v.width) return error.WidthMismatch;
                    const count_width = try f.widthOf(chain, index, i, s.count);
                    if (s.op.saturating()) continue;
                    if (count_width != .byte) return error.WidthMismatch;
                    const count = f.values[s.count].kind;
                    if (count == .constant and count.constant >= @backingInt(v.width)) return error.InvalidShiftCount;
                },
                inline .binary, .float_binary, .float_compare => |b, tag| {
                    const lhs = try f.widthOf(chain, index, i, b.lhs);
                    const rhs = try f.widthOf(chain, index, i, b.rhs);
                    if (tag == .float_binary and lhs == .byte) return error.WidthMismatch;
                    if (tag == .float_compare and lhs != .dword and lhs != .qword) return error.WidthMismatch;
                    if (tag == .binary and b.bits != 0 and (Width.forBits(b.bits) != lhs or b.bits >= @backingInt(lhs) or !b.op.supportsPadding())) return error.WidthMismatch;
                    if (lhs != rhs or v.width != (if (tag == .float_compare) .byte else lhs)) return error.WidthMismatch;
                },
                .mul_add => |args| {
                    if (v.width == .byte) return error.WidthMismatch;
                    for (args) |arg| if (try f.widthOf(chain, index, i, arg) != v.width) return error.WidthMismatch;
                },
                .float_unary => |u| {
                    const from = try f.widthOf(chain, index, i, u.operand);
                    if (from != v.width or from == .byte) return error.WidthMismatch;
                },
                .float_cast => |ref| {
                    const from = try f.widthOf(chain, index, i, ref);
                    if (from == .byte or v.width == .byte or from == v.width) return error.WidthMismatch;
                },
                .float_from_int => |c| {
                    _ = try f.widthOf(chain, index, i, c.operand);
                    if (v.width != .dword and v.width != .qword) return error.WidthMismatch;
                },
                .int_from_float => |c| {
                    const from = try f.widthOf(chain, index, i, c.operand);
                    if (from != .dword and from != .qword) return error.WidthMismatch;
                },
                .overflow => {
                    if (v.width != .byte) return error.WidthMismatch;
                    if (i == f.start(index) or f.values[i - 1].kind != .binary) return error.InvalidRef;
                    if (f.values[i - 1].kind.binary.bits != 0) return error.InvalidRef;
                    switch (f.values[i - 1].kind.binary.op) {
                        .add_wrap, .sub_wrap, .mul_wrap => {},
                        else => return error.InvalidRef,
                    }
                },
                .widen, .widen_signed => |ref| {
                    const from = try f.widthOf(chain, index, i, ref);
                    if (@backingInt(from) >= @backingInt(v.width)) return error.InvalidWiden;
                },
                .narrow => |n| {
                    const from = try f.widthOf(chain, index, i, n.operand);
                    if (n.bits >= @backingInt(from) or Width.forBits(n.bits) != v.width) return error.InvalidNarrow;
                },
                .narrow_signed => |n| {
                    const from = try f.widthOf(chain, index, i, n.operand);
                    if (n.bits == 0 or n.bits >= @backingInt(from) or Width.forBits(n.bits) != v.width) return error.InvalidNarrow;
                },
            }
        }
        if (index == 0) try floats.validate(parameters, f.result);
    }

    /// Scalar replay has no storage or data bindings.
    pub fn execute(f: Function, parameters: []const u64, calls: []const Call, scratch: []u64, fuel: usize) !u64 {
        return (try f.prepareReplay()).execute(parameters, calls, scratch, fuel);
    }

    /// Borrows the function and its slices. Keep them unchanged until the last replay.
    pub fn prepareReplay(f: Function) !Replay {
        try f.validate();
        return .{ .body = f };
    }

    pub const Replay = struct {
        body: Function,

        pub fn execute(r: Replay, parameters: []const u64, calls: []const Call, scratch: []u64, fuel: usize) !u64 {
            var mem = memory.Memory.init(&.{});
            return r.executeMemory(parameters, calls, scratch, fuel, &mem, &.{});
        }

        pub fn executeMemory(r: Replay, parameters: []const u64, calls: []const Call, scratch: []u64, fuel: usize, mem: *memory.Memory, data: []const u64) !u64 {
            const f = r.body;
            if (scratch.len < f.values.len) return error.NoSpaceLeft;
            try f.checkArity(parameters.len);
            f.clearAllocations(scratch);
            var frame: Frame = .init(0, f, data);
            var pending: Trace.Addresses = @splat(0);
            var budget: Budget = .{ .blocks = fuel };
            var remaining = calls;
            while (true) {
                if (try f.runUntilCall(&frame, parameters, scratch, &budget, mem, data, null, &frame.trace, &pending, &.{})) |result| {
                    if (remaining.len != 0) return error.CallMismatch;
                    return result;
                }
                const site = frame.next.? - 1;
                const call = f.values[site].kind.call;
                if (remaining.len == 0 or remaining[0].arguments.len != call.len) return error.CallMismatch;
                const target: ?u64 = if (call.target) |ref| scratch[ref] else null;
                if (target != remaining[0].target) return error.CallMismatch;
                for (f.arguments[call.start..][0..call.len], remaining[0].arguments) |ref, expected| {
                    if (scratch[ref] != expected) return error.CallMismatch;
                }
                if (remaining[0].result > f.values[site].width.mask()) return error.OutOfRange;
                scratch[site] = remaining[0].result;
                remaining = remaining[1..];
            }
        }
    };

    /// Replay every reached definition, even unused ones, until a trap or return.
    /// Supply one scratch slot per definition, disjoint from the inputs.
    /// Apart from clearing allocation slots, only reached definitions write scratch.
    /// Charge one unit of fuel before running each reached block.
    pub fn executeMemory(f: Function, parameters: []const u64, calls: []const Call, scratch: []u64, fuel: usize, mem: *memory.Memory, data: []const u64) !u64 {
        return (try f.prepareReplay()).executeMemory(parameters, calls, scratch, fuel, mem, data);
    }

    fn checkArity(f: Function, len: usize) !void {
        var count: usize = 0;
        while (count < f.values.len and f.values[count].kind == .parameter) count += 1;
        if (len < count) return error.MissingParameter;
        if (len > count) return error.ExtraParameter;
    }

    fn clearAllocations(f: *const Function, scratch: []u64) void {
        // Memory never hands out zero. Reserve each object on first use only,
        // even when the definition sits inside a repeated block.
        for (f.values, 0..) |*v, i| {
            if (v.kind == .alloc) scratch[i] = 0;
        }
    }

    fn runWordMath(plan: word_math.Plan, mem: *memory.Memory, dst: u64, lhs: u64, rhs: u64) !u64 {
        var buffers: [3][8192]u8 = undefined;
        const n = plan.bytes();
        for ([_]u64{ lhs, rhs }, buffers[0..2]) |ptr, *buf| {
            for (0..n / 8) |i| std.mem.writeInt(u64, buf[i * 8 ..][0..8], try mem.load(ptr + i * 8, 8), .little);
        }
        const overflow = try plan.run(buffers[2][0..n], buffers[0][0..n], buffers[1][0..n]);
        for (0..n / 8) |i| try mem.store(dst + i * 8, 8, std.mem.readInt(u64, buffers[2][i * 8 ..][0..8], .little));
        return @intFromBool(overflow);
    }

    // Follow only unchanged arguments. The same callee can be invoked with
    // different projections, so check the live call chain on each recovery.
    fn projectedField(f: *const Function, callers: []const Frame, ptr: Ref) ?*const anyopaque {
        var value = f.values[ptr].kind;
        var n = callers.len;
        while (value == .parameter and n != 0) {
            n -= 1;
            const caller = callers[n];
            const call = caller.body.values[caller.next.? - 1].kind.call;
            const ref = caller.body.arguments[call.start + value.parameter];
            value = caller.body.values[ref].kind;
        }
        return if (value == .comptime_field and !value.comptime_field.recover) value.comptime_field.identity else null;
    }

    /// Null suspends at a call. Write its result to next - 1 before resuming.
    fn runUntilCall(f: *const Function, frame: *Frame, parameters: []const u64, scratch: []u64, budget: *Budget, mem: *memory.Memory, data: []const u64, fold: ?*Machine.Fold, trace: *Trace, pending: ?*Trace.Addresses, callers: []const Frame) !?u64 {
        const folded = fold != null;
        if (f.naked != null) return error.UnsupportedExecution;
        var index = frame.block;
        // Merges and loop parameters always precede the first possible call.
        var incoming: [max_join_values]u64 = undefined;
        while (true) {
            const block = &f.blocks[index];
            const first = frame.next orelse blk: {
                if (budget.blocks == 0) return error.BudgetExceeded;
                budget.blocks -= 1;
                break :blk f.start(index);
            };
            frame.next = null;
            for (first..block.end) |i| {
                const v = &f.values[i];
                const value: u64 = switch (v.kind) {
                    .parameter => |slot| parameters[slot],
                    .constant => |n| n,
                    .error_trace => if (folded) 0 else try trace.expose(mem, pending),
                    .trace_save => if (folded) 0 else try trace.index(mem),
                    .trace_restore => |ref| blk: {
                        if (!folded) try trace.setIndex(mem, scratch[ref]);
                        break :blk 0;
                    },
                    .trace_push => |ref| blk: {
                        if (scratch[ref] == 0) break :blk 0;
                        if (fold) |ctx| {
                            const count = if (ctx.caller) |caller| caller.kind.call.len else 0;
                            try ctx.returns.append(ctx.arena, .{
                                .site = v,
                                .function = frame.function,
                                .arguments = try ctx.arena.dupe(u64, parameters[0..count]),
                                .status = scratch[ref],
                                .caller = ctx.caller,
                                .operand = &f.values[ref],
                            });
                        } else {
                            // Model the PC immediately after this site, independent of host addresses.
                            const pc = (@as(u64, frame.function) << 32) | (i + 1);
                            try trace.push(mem, pending, pc);
                        }
                        break :blk 0;
                    },
                    .alloc => |a| if (scratch[i] != 0) scratch[i] else try mem.alloc(a.size, a.alignment),
                    .data, .tls_address => |slot| if (slot < data.len) data[slot] else return error.InvalidRef,
                    .load => |l| blk: {
                        errdefer {
                            frame.block = index;
                            frame.failed_load = @intCast(i);
                        }
                        const address = std.math.add(u64, scratch[l.ptr], l.offset) catch return error.OutOfBounds;
                        break :blk try mem.load(address, @backingInt(v.width) / 8);
                    },
                    .atomic_load => |ptr| try mem.load(scratch[ptr], @backingInt(v.width) / 8),
                    .atomic_store => |a| blk: {
                        try mem.store(scratch[a.ptr], @backingInt(v.width) / 8, scratch[a.value]);
                        break :blk scratch[a.value];
                    },
                    .cmpxchg => |a| blk: {
                        const bytes = @backingInt(v.width) / 8;
                        const old = try mem.load(scratch[a.ptr], bytes);
                        if (old == scratch[a.expected]) try mem.store(scratch[a.ptr], bytes, scratch[a.value]);
                        break :blk old;
                    },
                    .atomic_rmw => |a| blk: {
                        // Replay owns Memory exclusively. No suspension between read and commit.
                        const bytes = @backingInt(v.width) / 8;
                        const old = try mem.load(scratch[a.ptr], bytes);
                        const operand = scratch[a.value];
                        try mem.store(scratch[a.ptr], bytes, switch (a.op) {
                            .Xchg => operand,
                            .FAdd => evalFloat(v.width, FloatOp.add, old, operand, folded),
                            .FSub => evalFloat(v.width, FloatOp.sub, old, operand, folded),
                            // Zig Debug emits MINSS/MAXSS (or SD) with the operand
                            // second: ties and unordered pairs select its exact bits.
                            .FMin, .FMax => extrema: {
                                const min = a.op == .FMin;
                                if (folded) break :extrema evalFloat(v.width, if (min) FloatOp.min else FloatOp.max, old, operand, true);
                                const cmp: std.math.CompareOperator = if (min) .lt else .gt;
                                break :extrema if (evalFloat(v.width, cmp, old, operand, false) != 0) old else operand;
                            },
                            .Add => old +% operand,
                            .Sub => old -% operand,
                            .And => old & operand,
                            .Nand => ~(old & operand),
                            .Or => old | operand,
                            .Xor => old ^ operand,
                            .Min, .Max => blk2: {
                                const less = if (a.signed) v.width.signedValue(old) < v.width.signedValue(operand) else old < operand;
                                break :blk2 if (less == (a.op == .Min)) old else operand;
                            },
                        });
                        break :blk old;
                    },
                    .poison => |r| blk: {
                        try mem.poison(scratch[r.dst], scratch[r.bytes]);
                        break :blk scratch[r.dst];
                    },
                    inline .comptime_move, .copy_bytes => |r| blk: {
                        try mem.move(scratch[r.dst], scratch[r.src], r.bytes);
                        break :blk scratch[r.dst];
                    },
                    .comptime_snapshot => |r| blk: {
                        const len = scratch[r.len];
                        if (r.seal) |s| break :blk try mem.seal(scratch[r.src], len, s.alignment, s.ty);
                        break :blk try mem.immutableCopy(scratch[r.src], len, 1);
                    },
                    .comptime_concat => |r| try mem.immutableConcat(.{ scratch[r.prefix], scratch[r.suffix] }, .{ scratch[r.bytes], r.size }, r.alignment),
                    .comptime_field => |r| blk: {
                        if (r.recover and f.projectedField(callers, r.ptr) != r.identity) return error.TypeMismatch;
                        break :blk scratch[r.ptr];
                    },
                    .store_widened_bytes => |r| blk: {
                        const bytes: [8]u8 = try mem.loadBytes(scratch[r.src], 8);
                        for (0..8) |j| try mem.store(scratch[r.dst] + 2 * j, 2, bytes[j]);
                        break :blk scratch[r.dst];
                    },
                    inline .snapshot_bytes, .and_bytes => |r, tag| switch (r.mask_width) {
                        inline .byte, .word => |width| blk: {
                            const len = @backingInt(width);
                            const words: [len / 8]u64 = if (tag == .snapshot_bytes)
                                @bitCast(try mem.loadBytes(scratch[r.src], len))
                            else
                                @bitCast(try r.lhs.read(len, scratch, mem) & try r.rhs.read(len, scratch, mem));
                            const dst = scratch[r.dst];
                            for (words, 0..) |word, j| try mem.store(dst + 8 * j, 8, word);
                            break :blk dst;
                        },
                        else => unreachable,
                    },
                    .abs_vector => |r| blk: {
                        const ptr = scratch[r.ptr];
                        const size = @backingInt(r.lane) / 8;
                        var offset: usize = 0;
                        while (offset < 16) : (offset += size) {
                            const bits = try mem.load(ptr + offset, size);
                            try mem.store(ptr + offset, size, @abs(r.lane.signedValue(bits)));
                        }
                        break :blk ptr;
                    },
                    .cast_vector => |r| blk: {
                        for (f.arguments[r.start..][0..r.op.lanes()], 0..) |ref, j| {
                            scratch[i + j] = try r.op.convert(scratch[ref], folded);
                        }
                        break :blk scratch[i];
                    },
                    .float_chunk => |r| blk: {
                        const count = PackedFloat.lanes(v.width);
                        const args = f.arguments[r.start..];
                        const sign = (v.width.mask() >> 1) + 1;
                        for (args[0..count], 0..) |ref, j| {
                            const x = scratch[ref];
                            scratch[i + j] = switch (r.op) {
                                .abs => x & (sign - 1),
                                .negate => x ^ sign,
                                inline .add, .sub, .mul => |op| evalFloat(v.width, @field(FloatOp, @tagName(op)), x, scratch[args[count + j]], folded),
                            };
                        }
                        break :blk scratch[i];
                    },
                    .packed_lane => scratch[i],
                    .binary_dwords => |r| blk: {
                        frame.overflow_site = 0;
                        const ptr = scratch[r.dst];
                        const lanes = f.arguments[r.start..][0..8];
                        for (0..4) |j| {
                            try mem.store(ptr + 4 * j, 4, try r.op.eval(.dword, scratch[lanes[j]], scratch[lanes[4 + j]]));
                        }
                        break :blk ptr;
                    },
                    .eq_bytes => |r| switch (v.width) {
                        inline .byte, .word => |width| blk: {
                            const len = @backingInt(width);
                            const lhs = try r.lhs.read(len, scratch, mem);
                            const rhs = try r.rhs.read(len, scratch, mem);
                            break :blk @as(@Int(.unsigned, len), @bitCast(lhs == rhs));
                        },
                        else => unreachable,
                    },
                    .reduce_mask => |r| @intFromBool(if (r.op == .And) scratch[r.mask] == f.values[r.mask].width.mask() else scratch[r.mask] != 0),
                    .scan_mask => |r| if (scratch[r.mask] == 0) r.empty else if (r.reverse) 63 - @clz(scratch[r.mask]) else @ctz(scratch[r.mask]),
                    .store => |s| blk: {
                        errdefer frame.failed_store = @intCast(i);
                        const address = std.math.add(u64, scratch[s.ptr], s.offset) catch return error.OutOfBounds;
                        try mem.store(address, @backingInt(v.width) / 8, scratch[s.value]);
                        break :blk scratch[s.value];
                    },
                    .bounds => |b| if (std.math.compare(scratch[b.index], if (b.inclusive) .lte else .lt, scratch[b.len])) scratch[b.index] else return error.OutOfBounds,
                    .merge, .loop_param => incoming[i - f.start(index)],
                    .pause => 0,
                    .breakpoint => return error.UnsupportedExecution,
                    .syscall, .client_request, .cpuid, .xcr0, .register_stores, .return_address, .frame_address, .thread_pointer, .va_start, .va_copy, .va_arg, .va_arg_float => return error.UnsupportedExecution,
                    .comptime_branch => |nested| blk: {
                        if (budget.branches) |counter| {
                            if (nested >= counter.left) return error.BranchQuotaExceeded;
                            counter.spend(nested + 1);
                        }
                        break :blk 0;
                    },
                    .comptime_quota => |requested| blk: {
                        const counter = budget.branches orelse return error.UnsupportedExecution;
                        counter.raise(requested);
                        break :blk 0;
                    },
                    .call => |call| {
                        if (call.abi.extended_result != null or call.abi.high_result != null or call.abi.memory.len != 0) return error.UnsupportedExecution;
                        try budget.chargeBranch();
                        frame.block = index;
                        frame.next = @intCast(i + 1);
                        return null;
                    },
                    .float_unary => |u| floatUnaryBits(u.op, v.width, scratch[u.operand], folded),
                    .mul_add => |a| mulAddBits(v.width, scratch[a[0]], scratch[a[1]], scratch[a[2]]),
                    inline .float_binary, .float_compare => |b| evalFloat(f.values[b.lhs].width, b.op, scratch[b.lhs], scratch[b.rhs], folded),
                    .float_from_int => |c| blk: {
                        const bits = scratch[c.operand];
                        const n: i128 = if (c.sign == .signed) f.values[c.operand].width.signedValue(bits) else bits;
                        if (v.width == .dword) break :blk @as(u32, @bitCast(@as(f32, @floatFromInt(n))));
                        break :blk @bitCast(@as(f64, @floatFromInt(n)));
                    },
                    .int_from_float => |c| blk: {
                        const x = floatValue(f.values[c.operand].width, scratch[c.operand]);
                        // Zig 0.17.1's ordered runtime checks let NaN reach CVTT.
                        // Its indefinite integer is truncated to the result width.
                        if (!c.reject_nan and std.math.isNan(x)) {
                            if (v.width == .dword and c.sign == .signed) break :blk 1 << 31;
                            break :blk if (v.width == .qword) 1 << 63 else 0;
                        }
                        break :blk try intFromFloat(v.width, c.sign, x);
                    },
                    .float_cast => |ref| floatCastBits(f.values[ref].width, v.width, scratch[ref], folded),
                    .extended_narrow => |n| n.eval(v.width, scratch),
                    .unary => |u| u.op.eval(v.width, scratch[u.operand]),
                    .bit_count => |c| c.eval(scratch[c.operand]),
                    .shift => |s| try s.op.eval(v.width, scratch[s.operand], scratch[s.count]),
                    .binary => |b| blk: {
                        // Only offsets into one allocation have a comptime distance.
                        if (b.pointer_check == .distance) mem.checkOffset(scratch[b.lhs], scratch[b.rhs]) catch return error.RuntimeArgument;
                        const result = b.op.evalBits(v.width, b.bits, scratch[b.lhs], scratch[b.rhs]) catch |err| {
                            frame.overflow_site = b.overflow_site;
                            return err;
                        };
                        if (b.pointer_check == .offset) try mem.checkOffset(scratch[b.lhs], result);
                        break :blk result;
                    },
                    .overflow => |sign| blk: {
                        const prev = f.values[i - 1];
                        const b = prev.kind.binary;
                        break :blk @intFromBool(b.op.overflowed(sign, prev.width, scratch[b.lhs], scratch[b.rhs]));
                    },
                    .copy, .widen => |ref| scratch[ref],
                    .word_math => |d| try runWordMath(d.plan, mem, scratch[d.args[0]], scratch[d.args[1]], scratch[d.args[2]]),
                    .divmod => |args| blk: {
                        const a = @as(u128, scratch[args[1]]) << 64 | scratch[args[0]];
                        const b = @as(u128, scratch[args[3]]) << 64 | scratch[args[2]];
                        if (b == 0) return error.DivisionByZero;
                        const q = a / b;
                        const r = a % b;
                        try mem.store(scratch[args[4]], 8, @truncate(r));
                        try mem.store(scratch[args[4]] + 8, 8, @intCast(r >> 64));
                        scratch[i + 1] = @intCast(q >> 64);
                        break :blk @truncate(q);
                    },
                    inline .extended_binary, .extended_unary, .extended_mul_add, .extended_cast, .extended_widen => |b| blk: {
                        const result = b.eval(scratch);
                        scratch[i + 1] = @intCast(result >> 64);
                        break :blk @truncate(result);
                    },
                    .pair_high => scratch[i],
                    .check_exact => |ref| if (scratch[ref] != 0) return error.UnexpectedRemainder else 0,
                    .check_overflow => |ref| if (scratch[ref] != 0) return error.Overflow else 0,
                    .nonnegative => |ref| if (v.width.signedValue(scratch[ref]) < 0) return error.OutOfRange else scratch[ref],
                    .widen_signed => |ref| @as(u64, @bitCast(f.values[ref].width.signedValue(scratch[ref]))) & v.width.mask(),
                    .narrow_signed => |cast| blk: {
                        const n = f.values[cast.operand].width.signedValue(scratch[cast.operand]);
                        const to = Int.init(.signed, cast.bits) catch unreachable;
                        if (!to.fits(n)) return error.OutOfRange;
                        break :blk @as(u64, @bitCast(n)) & v.width.mask();
                    },
                    .narrow => |n| blk: {
                        const operand = scratch[n.operand];
                        const mask = lowMask(n.bits);
                        if (n.checked and operand > mask) return error.OutOfRange;
                        break :blk operand & mask;
                    },
                };
                if (value > v.width.mask()) return error.OutOfRange;
                scratch[i] = value;
            }
            switch (block.exit) {
                .trap => {
                    frame.block = index;
                    return error.ReachedUnreachable;
                },
                .ret => |ref| return scratch[ref],
                .branch => |b| {
                    const width = f.values[b.lhs].width;
                    const take = if (b.signed)
                        std.math.compare(width.signedValue(scratch[b.lhs]), b.op, width.signedValue(scratch[b.rhs]))
                    else
                        std.math.compare(scratch[b.lhs], b.op, scratch[b.rhs]);
                    index = if (take) b.yes else b.no;
                },
                .jump => |j| {
                    if (j.len == 1) {
                        const n = scratch[j.value];
                        const to = f.values[f.start(j.target)].width;
                        incoming[0] = if (j.sign_extend) @as(u64, @bitCast(f.values[j.value].width.signedValue(n))) & to.mask() else n;
                    } else for (f.arguments[j.value..][0..j.len], 0..) |ref, slot| {
                        incoming[slot] = scratch[ref];
                    }
                    index = j.target;
                },
                .enter, .repeat => |j| {
                    if (block.exit == .repeat and !j.exits) {
                        try budget.chargeBranch();
                        budget.coverEntry();
                    }
                    // Snapshot all sources before the header overwrites any of them.
                    for (f.arguments[j.start..][0..j.len], 0..) |ref, slot| incoming[slot] = scratch[ref];
                    index = j.target;
                },
            }
        }
    }
};

pub const Budget = struct {
    blocks: usize,
    /// How many callee entries and repeated headers the branch quota covers.
    /// Replay callers that specify only blocks pay for every block as before.
    branch_blocks: usize = 0,
    /// Entry is free. Only executed calls and source repeats count against
    /// this quota, shared across frames and evaluations in one declaration.
    branches: ?*Branches = null,

    fn chargeBranch(b: Budget) !void {
        if (b.branches) |counter| try counter.charge();
    }

    // Only an actual transfer enters a new block. Inline charges and
    // memoized calls must not buy fuel for unrelated forward branches.
    fn coverEntry(b: *Budget) void {
        if (b.branches == null or b.branch_blocks == 0) return;
        b.branch_blocks -= 1;
        b.blocks += 1;
    }
};

const Trace = struct {
    const Addresses = [32]u64;
    const header = @sizeOf(std.lang.StackTrace);
    const count = @offsetOf(std.lang.StackTrace, "index");
    const slice = @offsetOf(std.lang.StackTrace, "instruction_addresses");

    address: u64 = 0,
    saved: u64 = 0,

    fn index(t: Trace, mem: *memory.Memory) !u64 {
        return if (t.address == 0) t.saved else mem.load(t.address + count, 8);
    }

    fn setIndex(t: *Trace, mem: *memory.Memory, n: u64) !void {
        if (t.address == 0) t.saved = n else try mem.store(t.address + count, 8, n);
    }

    fn expose(t: *Trace, mem: *memory.Memory, pending: ?*Addresses) !u64 {
        if (t.address != 0) return t.address;
        const ptr = try mem.alloc(header + @sizeOf(Addresses), 8);
        try mem.store(ptr + count, 8, t.saved);
        try mem.store(ptr + slice, 8, ptr + header);
        try mem.store(ptr + slice + 8, 8, 32);
        if (pending) |pcs| {
            // Restoring the index never clears previously written addresses.
            for (pcs, 0..) |pc, i| {
                if (pc != 0) try mem.store(ptr + header + i * 8, 8, pc);
            }
        }
        t.address = ptr;
        return ptr;
    }

    fn push(t: *Trace, mem: *memory.Memory, pending: ?*Addresses, pc: u64) !void {
        const n = try t.index(mem);
        if (t.address != 0) {
            // Once exposed, the caller may replace or resize the slice.
            if (n < try mem.load(t.address + slice + 8, 8)) {
                const base = try mem.load(t.address + slice, 8);
                const offset = std.math.mul(u64, n, 8) catch return error.OutOfBounds;
                const dst = std.math.add(u64, base, offset) catch return error.OutOfBounds;
                try mem.checkOffset(base, dst);
                try mem.store(dst, 8, pc);
            }
        } else if (n < 32) {
            if (pending) |pcs| {
                pcs[n] = pc;
            } else {
                const ptr = try t.expose(mem, pending);
                try mem.store(ptr + header + n * 8, 8, pc);
            }
        }
        try t.setIndex(mem, n +% 1);
    }
};

pub const Frame = struct {
    function: Ref,
    block: Ref,
    next: ?Ref,
    /// Opaque diagnostic index, set only on failure of a binary instruction.
    overflow_site: u32,
    failed_load: ?Ref = null,
    failed_store: ?Ref = null,
    body: Function,
    data: []const u64,
    owner: usize,
    trace: Trace,

    fn init(function: Ref, body: Function, data: []const u64) Frame {
        return .{ .function = function, .block = 0, .next = null, .overflow_site = 0, .body = body, .data = data, .owner = 0, .trace = .{} };
    }
};

fn validateBody(body: Function, data: []const u64) !void {
    try body.validate();
    for (body.values) |v| switch (v.kind) {
        .data, .tls_address => |slot| if (slot >= data.len) return error.InvalidRef,
        else => {},
    };
}

fn validateCall(caller: Function, site: Ref, callee: Function) !void {
    const v = caller.values[site];
    const call = v.kind.call;
    try callee.checkArity(call.len);
    const floats = callee.floats orelse FloatAbi.empty;
    if (!std.meta.eql(call.abi.floats, floats)) return error.CallMismatch;
    if (callee.result != v.width) return error.WidthMismatch;
    for (caller.arguments[call.start..][0..call.len], 0..) |ref, slot| {
        if (caller.values[ref].width != callee.values[slot].width) return error.WidthMismatch;
    }
}

/// Borrow immutable bodies and data through each invocation's return, and
/// parameters, disjoint workspaces and memory through the entire evaluation.
/// Discard after failure or completion. Memory effects and quota charges survive.
pub const Machine = struct {
    /// Comptime records the executed return instructions for diagnostics.
    /// They never become a program-visible @errorReturnTrace pointer.
    pub const Fold = struct {
        arena: Allocator,
        caller: ?*const Value = null,
        returns: std.ArrayList(struct {
            site: *const Value,
            function: Ref,
            arguments: []const u64,
            status: u64,
            caller: ?*const Value,
            operand: *const Value,
        }) = .empty,
    };

    fold: ?*Fold = null,
    /// Even zero-cell replays can propagate errors until a program requests
    /// the entry trace pointer. Nested owners use Memory on first failure.
    pending: Trace.Addresses,
    parameters: []const u64,
    frames: []Frame,
    scratch: []u64,
    budget: Budget,
    mem: *memory.Memory,
    depth: usize,
    used: usize,
    state: enum { running, suspended, stopped },

    pub const Event = union(enum) {
        done: u64,
        call: struct {
            caller: Ref,
            site: Ref,
            /// Opaque callee bits for the graph to resolve. Null only for direct calls.
            target: ?u64,
            /// Actual values in operand order, borrowed until enter.
            arguments: []const u64,
        },
    };

    pub fn init(id: Ref, body: Function, data: []const u64, parameters: []const u64, frames: []Frame, scratch: []u64, limit: Budget, mem: *memory.Memory) !Machine {
        try validateBody(body, data);
        return start(id, body, data, parameters, frames, scratch, limit, mem);
    }

    fn start(id: Ref, body: Function, data: []const u64, parameters: []const u64, frames: []Frame, scratch: []u64, limit: Budget, mem: *memory.Memory) !Machine {
        try body.checkArity(parameters.len);
        if (frames.len == 0) return error.DepthExceeded;
        var m: Machine = .{
            .pending = @splat(0),
            .parameters = parameters,
            .frames = frames,
            .scratch = scratch,
            .budget = limit,
            .mem = mem,
            .depth = 0,
            .used = 0,
            .state = .running,
        };
        try m.push(id, body, data);
        return m;
    }

    fn push(m: *Machine, id: Ref, body: Function, data: []const u64) !void {
        if (body.values.len > m.scratch.len - m.used) return error.NoSpaceLeft;
        if (m.depth != 0) m.budget.coverEntry();
        body.clearAllocations(m.scratch[m.used..]);
        m.frames[m.depth] = Frame.init(id, body, data);
        m.frames[m.depth].owner = if (body.trace == .inherited and m.depth != 0) m.frames[m.depth - 1].owner else m.depth;
        m.depth += 1;
        m.used += body.values.len;
        m.state = .running;
    }

    /// Supply the body for the last call. IDs are opaque to the machine.
    pub fn enter(m: *Machine, id: Ref, body: Function, data: []const u64) !void {
        if (m.state != .suspended) return error.CallMismatch;
        errdefer m.state = .stopped;
        try m.enterPrepared(id, try Callee.prepare(.{ .body = body, .data = data, .calls = &.{} }));
    }

    /// Borrows a definition. Its body and data bindings must stay immutable
    /// until the last call, just as for Program.Replay.
    pub const Callee = struct {
        definition: Program.Definition,

        pub fn prepare(def: Program.Definition) !Callee {
            try validateBody(def.body, def.data);
            return .{ .definition = def };
        }
    };

    pub fn enterPrepared(m: *Machine, id: Ref, callee: Callee) !void {
        if (m.state != .suspended) return error.CallMismatch;
        errdefer m.state = .stopped;
        const caller = m.frames[m.depth - 1];
        const def = callee.definition;
        try validateCall(caller.body, caller.next.? - 1, def.body);
        try m.push(id, def.body, def.data);
    }

    /// Complete a suspended call with a previously computed scalar result.
    pub fn returnWord(m: *Machine, bits: u64) !void {
        if (m.state != .suspended) return error.CallMismatch;
        const caller = m.frames[m.depth - 1];
        m.scratch[m.used - caller.body.values.len + (caller.next.? - 1)] = bits;
        m.state = .running;
    }

    /// Run through nested returns until the next call or the entry's return.
    pub fn step(m: *Machine) !Event {
        if (m.state != .running) return error.CallMismatch;
        m.state = .stopped;
        while (true) {
            const frame = &m.frames[m.depth - 1];
            const f = &frame.body;
            const slots = m.scratch[m.used - f.values.len .. m.used];
            const args = if (m.depth == 1) m.parameters else slots;
            const trace = &m.frames[frame.owner].trace;
            const pending = if (frame.owner == 0) &m.pending else null;
            if (m.fold) |ctx| ctx.caller = if (m.depth == 1) null else blk: {
                const caller = &m.frames[m.depth - 2];
                break :blk &caller.body.values[caller.next.? - 1];
            };
            if (try f.runUntilCall(frame, args, slots, &m.budget, m.mem, frame.data, m.fold, trace, pending, m.frames[0 .. m.depth - 1])) |result| {
                if (m.depth == 1) return .{ .done = result };
                // A replay stands for machine code, where the caller's next
                // call reuses this frame. Comptime results may still name it.
                if (!m.mem.tagged) for (f.values, slots) |v, address| {
                    if (v.kind == .alloc and address != 0) try m.mem.expire(address, v.kind.alloc.size);
                };
                m.depth -= 1;
                m.used -= slots.len;
                const caller = &m.frames[m.depth - 1];
                m.scratch[m.used - caller.body.values.len + (caller.next.? - 1)] = result;
                continue;
            }

            if (m.depth == m.frames.len) return error.DepthExceeded;
            const site = frame.next.? - 1;
            const call = f.values[site].kind.call;
            // Stage directly in the next frame's leading parameter slots.
            if (call.len > m.scratch.len - m.used) return error.NoSpaceLeft;
            const actual = m.scratch[m.used..][0..call.len];
            for (f.arguments[call.start..][0..call.len], actual) |ref, *arg| arg.* = slots[ref];
            m.state = .suspended;
            const target: ?u64 = if (call.target) |ref| slots[ref] else null;
            return .{ .call = .{ .caller = frame.function, .site = site, .target = target, .arguments = actual } };
        }
    }
};

pub const Program = struct {
    functions: []const Definition,

    /// Replay uses the top 2^32 addresses for function tokens. Keep Memory below them.
    pub fn functionToken(index: Ref) u64 {
        return 0xffff_ffff_0000_0000 | @as(u64, index);
    }

    pub const Definition = struct {
        body: Function,
        /// One binding per direct call in definition order, even in skipped arms.
        calls: []const Target,
        /// Virtual addresses indexed by .data and .tls_address. Each replay
        /// context supplies its own TLS addresses alongside shared globals.
        data: []const u64,

        pub fn target(def: Definition, site: Ref) !Ref {
            const index = std.sort.binarySearch(Target, def.calls, site, Target.compare) orelse return error.CallMismatch;
            return def.calls[index].function;
        }
    };

    pub const Target = struct {
        site: Ref,
        function: Ref,

        fn compare(site: Ref, target: Target) std.math.Order {
            return std.math.order(site, target.site);
        }
    };

    /// Borrows the entire graph. Keep bodies, call bindings and data addresses
    /// unchanged until the last replay. Memory contents may change between runs.
    pub fn prepareReplay(p: Program, entry: Ref) !Replay {
        if (entry >= p.functions.len) return error.InvalidRef;
        for (p.functions) |def| try validateBody(def.body, def.data);
        for (p.functions) |def| {
            const f = def.body;
            var targets = def.calls;
            for (f.values, 0..) |v, i| {
                if (v.kind != .call or v.kind.call.target != null) continue;
                if (targets.len == 0 or targets[0].site != i) return error.CallMismatch;
                if (targets[0].function >= p.functions.len) return error.InvalidRef;
                try validateCall(f, targets[0].site, p.functions[targets[0].function].body);
                targets = targets[1..];
            }
            if (targets.len != 0) return error.CallMismatch;
        }
        return .{ .program = p, .entry = entry };
    }

    /// Borrow immutable inputs and disjoint workspaces. Each active invocation
    /// including entry needs one frame and one scratch word per definition.
    /// Charge each block entry once across all calls. Validate before effects;
    /// thereafter stores survive return or failure until reset. A callee's
    /// allocations expire when it returns.
    pub fn execute(p: Program, entry: Ref, parameters: []const u64, frames: []Frame, scratch: []u64, limit: Budget, mem: *memory.Memory) !u64 {
        return (try p.prepareReplay(entry)).execute(parameters, frames, scratch, limit, mem);
    }

    pub const Replay = struct {
        program: Program,
        entry: Ref,

        pub fn execute(r: Replay, parameters: []const u64, frames: []Frame, scratch: []u64, limit: Budget, mem: *memory.Memory) !u64 {
            const functions = r.program.functions;
            const root = functions[r.entry];
            var m = try Machine.start(r.entry, root.body, root.data, parameters, frames, scratch, limit, mem);
            while (true) switch (try m.step()) {
                .done => |result| return result,
                .call => |call| {
                    const target = if (call.target) |token| blk: {
                        const index: Ref = @truncate(token);
                        if (token != functionToken(index) or index >= functions.len) return error.InvalidRef;
                        try validateCall(functions[call.caller].body, call.site, functions[index].body);
                        break :blk index;
                    } else try functions[call.caller].target(call.site);
                    const def = functions[target];
                    try m.push(target, def.body, def.data);
                },
            };
        }
    };
};

const widths = [_]Width{ .byte, .word, .dword, .qword };
const limits = [_]u64{ 255, 65535, 4294967295, 0xffff_ffff_ffff_ffff };

test "runtime float conversion admits unordered inputs but rejects both i64 neighbors outside the range" {
    const f: Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .int_from_float = .{ .operand = 0, .sign = .signed } } },
        },
        .arguments = &.{},
        .blocks = &.{returns(2, 1)},
        .result = .qword,
    };
    const replay = try f.prepareReplay();
    var scratch: [2]u64 = undefined;
    for ([_]f64{ std.math.nan(f64), -0x1p63 }) |x|
        try testing.expectEqual(1 << 63, try replay.execute(&.{@bitCast(x)}, &.{}, &scratch, 1));
    for ([_]f64{ -0x1.0000000000001p63, 0x1p63 }) |x|
        try testing.expectError(error.OutOfRange, replay.execute(&.{@bitCast(x)}, &.{}, &scratch, 1));
}

test "folded extrema retain the right zero and NaN payload at each width" {
    inline for (.{ Width.word, Width.dword, Width.qword }) |width| {
        const F = FloatType(width);
        const U = @Int(.unsigned, @bitSizeOf(F));
        const signal: F = @bitCast(@as(U, @bitCast(std.math.inf(F))) + 3);
        const quiet = -std.math.nan(F);
        const p: F = 0.0;
        const m: F = -0.0;
        inline for (.{ p, m, signal, quiet, signal, m }, .{ m, p, quiet, signal, m, signal }) |a, b| {
            const x: U = @bitCast(a);
            const y: U = @bitCast(b);
            try testing.expectEqual(@as(U, @bitCast(comptime @min(a, b))), evalFloat(width, FloatOp.min, x, y, true));
            try testing.expectEqual(@as(U, @bitCast(comptime @max(a, b))), evalFloat(width, FloatOp.max, x, y, true));
        }
    }
}

test "extended rounding preserves signed zero and the last two fractional bits" {
    inline for (.{ f80, f128 }) |F| {
        const U = @Int(.unsigned, @bitSizeOf(F));
        const high = @as(u128, 1) << std.math.floatFractionalBits(F);
        for ([_]FloatUnary{ .floor, .ceil, .trunc, .round }) |op| {
            const values = [_]Value{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .parameter = 1 } },
                .{ .width = .qword, .kind = .{ .extended_unary = .{ .args = .{ 0, 1 }, .quad = F == f128, .op = op } } },
                .{ .width = .qword, .kind = .pair_high },
            };
            const f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &.{returns(4, 2)}, .result = .qword };
            const replay = try f.prepareReplay();
            var scratch: [4]u64 = undefined;
            for ([_]u128{ 0, high }) |base| for (0..64) |n| for ([_]bool{ false, true }) |negative| {
                const quarters = base + n;
                const increment = switch (op) {
                    .floor => negative and quarters % 4 != 0,
                    .ceil => !negative and quarters % 4 != 0,
                    .trunc => false,
                    .round => quarters % 4 >= 2,
                    else => unreachable,
                };
                const x = @as(F, @floatFromInt(quarters)) * 0.25;
                const y: F = @floatFromInt(quarters / 4 + @intFromBool(increment));
                const bits: U = @bitCast(if (negative) -x else x);
                const expected: U = @bitCast(if (negative) -y else y);
                const lo = try replay.execute(&.{ @truncate(bits), @intCast(bits >> 64) }, &.{}, &scratch, 1);
                try testing.expectEqual(@as(u128, expected), @as(u128, scratch[3]) << 64 | lo);
            };
        }
    }
}

test "float operands and results require exact carriers and earlier definitions" {
    var values = [_]Value{
        .{ .width = .dword, .kind = .{ .parameter = 0 } },
        .{ .width = .dword, .kind = .{ .parameter = 1 } },
        .{ .width = .dword, .kind = .{ .float_binary = .{ .op = .add, .lhs = 0, .rhs = 1 } } },
    };
    var f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &.{returns(3, 2)}, .result = .dword };
    var scratch: [3]u64 = undefined;
    try testing.expectError(error.OutOfRange, f.execute(&.{ 0x100000000, 0 }, &.{}, &scratch, 1));
    values[2].kind.float_binary.rhs = 2;
    try testing.expectError(error.InvalidRef, f.validate());
    values[2].kind.float_binary.rhs = 1;
    for (widths) |a| for (widths) |b| for (widths) |result| {
        values[0].width = a;
        values[1].width = b;
        values[2].width = result;
        f.result = result;
        const pair = (a == .dword or a == .qword) and a == b;
        values[2].kind = .{ .float_unary = .{ .op = .sqrt, .operand = 0 } };
        if (a != .byte and result == a) try f.validate() else try testing.expectError(error.WidthMismatch, f.validate());
        values[2].kind = .{ .float_binary = .{ .op = .div, .lhs = 0, .rhs = 1 } };
        if (a != .byte and a == b and result == a) try f.validate() else try testing.expectError(error.WidthMismatch, f.validate());
        values[2].kind = .{ .float_compare = .{ .op = .lt, .lhs = 0, .rhs = 1 } };
        if (pair and result == .byte) try f.validate() else try testing.expectError(error.WidthMismatch, f.validate());
        values[2].kind = .{ .float_cast = 0 };
        if (a != .byte and result != .byte and a != result) try f.validate() else try testing.expectError(error.WidthMismatch, f.validate());
        values[2].kind = .{ .float_from_int = .{ .operand = 0, .sign = .unsigned } };
        if (result == .dword or result == .qword) try f.validate() else try testing.expectError(error.WidthMismatch, f.validate());
        values[2].kind = .{ .int_from_float = .{ .operand = 0, .sign = .signed } };
        if (a == .dword or a == .qword) try f.validate() else try testing.expectError(error.WidthMismatch, f.validate());
    };
}

fn returns(end: Ref, ref: Ref) Block {
    return .{ .end = end, .exit = .{ .ret = ref } };
}

fn jumps(end: Ref, target: Ref, value: Ref) Block {
    return .{ .end = end, .exit = .{ .jump = .{ .target = target, .value = value } } };
}

test "overflow flags only follow a wrapping operation in the same block" {
    var values = [_]Value{
        .{ .width = .byte, .kind = .{ .parameter = 0 } },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .mul_wrap, .lhs = 0, .rhs = 0 } } },
        .{ .width = .byte, .kind = .{ .overflow = .signed } },
    };
    var f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &.{returns(3, 2)}, .result = .byte };
    try f.validate();
    values[1].kind.binary.op = .mul_signed;
    try testing.expectError(error.InvalidRef, f.validate());
    values[1].kind.binary.bits = 5;
    try testing.expectError(error.WidthMismatch, f.validate());
    values[1].kind.binary.op = .mul_wrap;
    try testing.expectError(error.InvalidRef, f.validate());
    values[1].kind.binary.bits = 0;
    f.blocks = &.{
        branches(2, 0, .eq, 1, 1, 2),
        returns(3, 2),
        returns(3, 0),
    };
    try testing.expectError(error.InvalidRef, f.validate());
}

fn branches(end: Ref, lhs: Ref, op: std.math.CompareOperator, rhs: Ref, yes: Ref, no: Ref) Block {
    return .{ .end = end, .exit = .{ .branch = .{ .signed = false, .lhs = lhs, .op = op, .rhs = rhs, .yes = yes, .no = no } } };
}

fn definition(body: Function, calls: []const Program.Target) Program.Definition {
    return .{ .body = body, .calls = calls, .data = &.{} };
}

test "nested auto failures share the entry trace and a C boundary starts independently" {
    const call: Value = .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 0 } } };
    const entry: Function = .{
        .trace = .owner,
        .values = &.{
            call,
            .{ .width = .qword, .kind = .error_trace },
            .{ .width = .qword, .kind = .trace_save },
            call,
            .{ .width = .qword, .kind = .trace_save },
            .{ .width = .qword, .kind = .{ .trace_restore = 2 } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 1, .offset = 0 } } },
        },
        .arguments = &.{},
        .blocks = &.{returns(7, 6)},
        .result = .qword,
    };
    const middle: Function = .{
        .trace = .inherited,
        .values = &.{ call, .{ .width = .qword, .kind = .{ .trace_push = 0 } } },
        .arguments = &.{},
        .blocks = &.{returns(2, 0)},
        .result = .qword,
    };
    const leaf: Function = .{
        .trace = .inherited,
        .values = &.{
            .{ .width = .byte, .kind = .{ .constant = 1 } },
            .{ .width = .qword, .kind = .{ .trace_push = 0 } },
            .{ .width = .qword, .kind = .{ .trace_push = 1 } },
            .{ .width = .qword, .kind = .error_trace },
        },
        .arguments = &.{},
        .blocks = &.{returns(4, 3)},
        .result = .qword,
    };
    var stack: [3]Frame = undefined;
    var words: [13]u64 = undefined;
    var cells: [560]memory.Cell = undefined;
    for ([_]bool{ false, true }) |independent| {
        var boundary = middle;
        if (independent) boundary.trace = .owner;
        const p: Program = .{ .functions = &.{
            definition(entry, &.{ .{ .site = 0, .function = 1 }, .{ .site = 3, .function = 3 } }),
            definition(middle, &.{.{ .site = 0, .function = 2 }}),
            definition(leaf, &.{}),
            definition(boundary, &.{.{ .site = 0, .function = 2 }}),
        } };
        var mem = memory.Memory.init(if (independent) &cells else cells[0..280]);
        try testing.expectEqual(2, try p.execute(0, &.{}, &stack, &words, .{ .blocks = 5 }, &mem));
        try testing.expectEqual(words[0], words[1]);
        try testing.expectEqual(independent, words[0] != words[3]);
        try testing.expectEqual(@as(u64, if (independent) 2 else 4), words[4]);
        try testing.expectEqual(0, words[5]);
        try testing.expectEqual(2, try mem.load(words[3], 8));
        const pcs = try mem.load(words[1] + 8, 8);
        try testing.expectEqual(32, try mem.load(words[1] + 16, 8));
        try testing.expectEqual(0x200000002, try mem.load(pcs, 8));
        try testing.expectEqual(0x100000002, try mem.load(pcs + 8, 8));
    }
}

test "exhausted error trace keeps its first 32 PCs and counts every failure" {
    var values: [37]Value = undefined;
    values[0] = .{ .width = .dword, .kind = .{ .constant = 0x80000000 } };
    @memset(values[1..36], .{ .width = .qword, .kind = .{ .trace_push = 0 } });
    values[36] = .{ .width = .qword, .kind = .trace_save };
    const f: Function = .{
        .trace = .inherited,
        .values = &values,
        .arguments = &.{},
        .blocks = &.{returns(37, 36)},
        .result = .qword,
    };
    var words: [37]u64 = undefined;
    try testing.expectEqual(35, try f.execute(&.{}, &.{}, &words, 1));
    values[36].kind = .error_trace;
    var cells: [280]memory.Cell = undefined;
    var mem = memory.Memory.init(cells[0..279]);
    try testing.expectError(error.Exhausted, f.executeMemory(&.{}, &.{}, &words, 1, &mem, &.{}));
    try testing.expectEqual(0, mem.used);
    var stack: [1]Frame = undefined;
    var m = try Machine.init(0, f, &.{}, &.{}, &stack, &words, .{ .blocks = 1 }, &mem);
    var fold: Machine.Fold = .{ .arena = testing.allocator };
    defer fold.returns.deinit(testing.allocator);
    m.fold = &fold;
    try testing.expectEqual(0, (try m.step()).done);
    try testing.expectEqual(35, fold.returns.items.len);
    try testing.expectEqual(&values[35], fold.returns.items[34].site);
    try testing.expectEqual(0, mem.used);
    mem = .init(&cells);
    const ptr = try f.executeMemory(&.{}, &.{}, &words, 1, &mem, &.{});
    try testing.expectEqual(35, try mem.load(ptr, 8));
    const pcs = try mem.load(ptr + 8, 8);
    for (0..32) |i| try testing.expectEqual(i + 2, try mem.load(pcs + i * 8, 8));
    values[1].kind = .error_trace;
    mem.reset();
    const early = try f.executeMemory(&.{}, &.{}, &words, 1, &mem, &.{});
    try testing.expectEqual(34, try mem.load(early, 8));
    const addresses = try mem.load(early + 8, 8);
    for (0..32) |i| try testing.expectEqual(i + 3, try mem.load(addresses + i * 8, 8));
}

test "exposed trace follows the live address slice and checks virtual offsets" {
    const f: Function = .{
        .trace = .owner,
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .parameter = 2 } },
            .{ .width = .qword, .kind = .error_trace },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 8, .value = 0 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 16, .value = 1 } } },
            .{ .width = .qword, .kind = .{ .trace_restore = 2 } },
            .{ .width = .qword, .kind = .{ .trace_push = 3 } },
            .{ .width = .qword, .kind = .{ .trace_push = 3 } },
            .{ .width = .qword, .kind = .trace_save },
        },
        .arguments = &.{},
        .blocks = &.{returns(10, 9)},
        .result = .qword,
    };
    var words: [10]u64 = undefined;
    var cells: [280 + 34 * 8]memory.Cell = undefined;
    for ([_]u64{ 0, 32 }) |start| {
        var mem = memory.Memory.init(&cells);
        const dst = try mem.alloc(34 * 8, 8);
        try mem.store(dst + (start + 1) * 8, 8, 99);
        try testing.expectEqual(start + 2, try f.executeMemory(&.{ dst, start + 1, start }, &.{}, &words, 1, &mem, &.{}));
        try testing.expectEqual(8, try mem.load(dst + start * 8, 8));
        try testing.expectEqual(99, try mem.load(dst + (start + 1) * 8, 8));
    }
    const max = std.math.maxInt(u64);
    // Wrapping either operation would target the trace itself at address 8.
    var mem = memory.Memory.init(&cells);
    try testing.expectError(error.OutOfBounds, f.executeMemory(&.{ max - 7, 3, 2 }, &.{}, &words, 1, &mem, &.{}));
    mem = .init(&cells);
    try testing.expectError(error.OutOfBounds, f.executeMemory(&.{ 8, max, 1 << 61 }, &.{}, &words, 1, &mem, &.{}));
}

test "trace effects require a trace, a qword result and a dominating operand" {
    var values = [_]Value{
        .{ .width = .word, .kind = .{ .constant = 256 } },
        .{ .width = .qword, .kind = .{ .trace_push = 0 } },
    };
    var f: Function = .{
        .values = &values,
        .arguments = &.{},
        .blocks = &.{returns(2, 1)},
        .result = .qword,
    };
    try testing.expectError(error.InvalidRef, f.validate());
    f.trace = .owner;
    try f.validate();
    values[1].kind = .{ .trace_restore = 0 };
    try testing.expectError(error.WidthMismatch, f.validate());
    values[1].kind = .{ .trace_push = 1 };
    try testing.expectError(error.InvalidRef, f.validate());
    values[1] = .{ .width = .byte, .kind = .trace_save };
    f.result = .byte;
    try testing.expectError(error.WidthMismatch, f.validate());
}

test "direct calls match a triangular sum at exact stack and block limits" {
    const sum: Function = .{
        .values = &.{
            .{ .width = .byte, .kind = .{ .parameter = 0 } },
            .{ .width = .byte, .kind = .{ .constant = 0 } },
            .{ .width = .byte, .kind = .{ .constant = 1 } },
            .{ .width = .byte, .kind = .{ .binary = .{ .op = .sub, .lhs = 0, .rhs = 2 } } },
            .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
            .{ .width = .byte, .kind = .{ .call = .{ .start = 1, .len = 2 } } },
        },
        .arguments = &.{ 3, 4, 0 },
        .blocks = &.{
            branches(2, 0, .eq, 1, 1, 2),
            returns(2, 1),
            returns(6, 5),
        },
        .result = .byte,
    };
    const subtract: Function = .{
        .values = &.{
            .{ .width = .byte, .kind = .{ .parameter = 0 } },
            .{ .width = .byte, .kind = .{ .parameter = 1 } },
            .{ .width = .byte, .kind = .{ .binary = .{ .op = .sub_wrap, .lhs = 0, .rhs = 1 } } },
        },
        .arguments = &.{},
        .blocks = &.{returns(3, 2)},
        .result = .byte,
    };
    const p: Program = .{ .functions = &.{
        definition(subtract, &.{}),
        definition(sum, &.{ .{ .site = 4, .function = 1 }, .{ .site = 5, .function = 0 } }),
    } };
    var mem = memory.Memory.init(&.{});
    var stack: [256]Frame = undefined;
    var words: [256 * 6]u64 = undefined;
    const replay = try p.prepareReplay(1);
    try testing.expectError(error.MissingParameter, replay.execute(&.{}, &stack, &words, .{ .blocks = 2 }, &mem));
    try testing.expectError(error.ExtraParameter, replay.execute(&.{ 0, 0 }, &stack, &words, .{ .blocks = 2 }, &mem));
    try testing.expectError(error.OutOfRange, replay.execute(&.{256}, &stack, &words, .{ .blocks = 2 }, &mem));
    for (0..256) |n| {
        const args = [_]u64{n};
        const frames = stack[0 .. n + 1];
        const scratch = words[0 .. 6 * (n + 1)];
        const fuel = 3 * n + 2;
        const expected = 0 -% @as(u8, @truncate(n * (n + 1) / 2));
        // One recursive call and one subtraction call per nonzero argument.
        var counter: Branches = .init(@intCast(2 * n));
        try testing.expectEqual(expected, try replay.execute(&args, frames, scratch, .{ .blocks = fuel, .branches = &counter }, &mem));
        try testing.expectEqual(0, counter.left);
        try testing.expectError(error.BudgetExceeded, replay.execute(&args, frames, scratch, .{ .blocks = fuel - 1 }, &mem));
        try testing.expectError(error.DepthExceeded, replay.execute(&args, frames[0..n], scratch, .{ .blocks = fuel }, &mem));
        try testing.expectError(error.NoSpaceLeft, replay.execute(&args, frames, scratch[0 .. scratch.len - 1], .{ .blocks = fuel }, &mem));
    }
}

test "identical calls each charge the call and its repeats, independently of block fuel" {
    const twice: Function = .{
        .values = &.{
            .{ .width = .word, .kind = .{ .parameter = 0 } },
            .{ .width = .word, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
            .{ .width = .word, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        },
        .arguments = &.{0},
        .blocks = &.{returns(3, 2)},
        .result = .word,
    };
    const countdown: Function = .{
        .values = &.{
            .{ .width = .word, .kind = .{ .parameter = 0 } },
            .{ .width = .word, .kind = .{ .constant = 1 } },
            .{ .width = .word, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } },
            .{ .width = .word, .kind = .{ .binary = .{ .op = .sub, .lhs = 2, .rhs = 1 } } },
        },
        .arguments = &.{ 0, 3 },
        .blocks = &.{
            .{ .end = 2, .exit = .{ .enter = .carry(1, 0, 1) } },
            branches(3, 2, .gte, 1, 2, 3),
            .{ .end = 4, .exit = .{ .repeat = .carry(1, 1, 1) } },
            returns(4, 2),
        },
        .result = .word,
    };
    const p: Program = .{ .functions = &.{
        definition(twice, &.{ .{ .site = 1, .function = 1 }, .{ .site = 2, .function = 1 } }),
        definition(countdown, &.{}),
    } };
    var mem = memory.Memory.init(&.{});
    var stack: [2]Frame = undefined;
    var words: [7]u64 = undefined;
    var counter: Branches = .init(1000);
    const limit: Budget = .{ .blocks = 2007, .branches = &counter };
    try testing.expectEqual(0, try p.execute(0, &.{499}, &stack, &words, limit, &mem));
    try testing.expectEqual(0, counter.left);
    try testing.expectEqual(0, try p.execute(1, &.{0}, &stack, &words, limit, &mem));
    try testing.expectError(error.BranchQuotaExceeded, p.execute(0, &.{0}, &stack, &words, limit, &mem));
    counter = .init(1000);
    try testing.expectError(error.BranchQuotaExceeded, p.execute(0, &.{500}, &stack, &words, limit, &mem));
    try testing.expectEqual(0, counter.left);
    counter = .init(1000);
    try testing.expectError(error.BudgetExceeded, p.execute(1, &.{1}, &stack, &words, .{ .blocks = 3, .branches = &counter }, &mem));
    try testing.expectEqual(999, counter.left);

    // Two calls with one repeat each visit 11 blocks. Exactly four entries
    // can use branch fuel, even if there is more to spare.
    counter = .init(4);
    try testing.expectEqual(0, try p.execute(0, &.{1}, &stack, &words, .{ .blocks = 7, .branch_blocks = 4, .branches = &counter }, &mem));
    try testing.expectEqual(0, counter.left);
    counter = .init(1000);
    try testing.expectError(error.BudgetExceeded, p.execute(0, &.{1}, &stack, &words, .{ .blocks = 7, .branch_blocks = 3, .branches = &counter }, &mem));
    try testing.expectError(error.BudgetExceeded, p.execute(0, &.{1}, &stack, &words, .{ .blocks = 6, .branch_blocks = 1000, .branches = &counter }, &mem));
}

test "direct calls bind by site across skipped arms and propagate unused traps" {
    const choose: Function = .{
        .values = &.{
            .{ .width = .byte, .kind = .{ .parameter = 0 } },
            .{ .width = .byte, .kind = .{ .constant = 0 } },
            .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
            .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        },
        .arguments = &.{0},
        .blocks = &.{
            branches(2, 0, .eq, 1, 1, 2),
            returns(3, 1),
            returns(4, 3),
        },
        .result = .byte,
    };
    var param = [_]Value{.{ .width = .byte, .kind = .{ .parameter = 0 } }};
    const fail: Function = .{ .values = &param, .arguments = &.{}, .blocks = &.{.{ .end = 1, .exit = .trap }}, .result = .byte };
    const identity: Function = .{ .values = choose.values[0..1], .arguments = &.{}, .blocks = &.{returns(1, 0)}, .result = .byte };
    const p: Program = .{ .functions = &.{
        definition(choose, &.{ .{ .site = 2, .function = 1 }, .{ .site = 3, .function = 2 } }),
        definition(fail, &.{}),
        definition(identity, &.{}),
    } };
    var mem = memory.Memory.init(&.{});
    var stack: [2]Frame = undefined;
    var words: [5]u64 = undefined;
    try testing.expectEqual(17, try p.execute(0, &.{17}, &stack, &words, .{ .blocks = 3 }, &mem));
    try testing.expectError(error.ReachedUnreachable, p.execute(0, &.{0}, &stack, &words, .{ .blocks = 3 }, &mem));
    param[0].width = .word;
    try testing.expectError(error.WidthMismatch, p.execute(0, &.{17}, &stack, &words, .{ .blocks = 3 }, &mem));

    // Lazy execution never asks for the incompatible arm.
    var m = try Machine.init(41, choose, &.{}, &.{17}, &stack, &words, .{ .blocks = 3 }, &mem);
    const call = (try m.step()).call;
    try testing.expectEqual(41, call.caller);
    try testing.expectEqual(3, call.site);
    try testing.expectEqualSlices(u64, &.{17}, call.arguments);
    try testing.expectError(error.CallMismatch, m.step());
    try m.enter(97, identity, &.{});
    try testing.expectEqual(17, (try m.step()).done);
    try testing.expectError(error.CallMismatch, m.step());

    m = try Machine.init(41, choose, &.{}, &.{0}, &stack, &words, .{ .blocks = 3 }, &mem);
    try testing.expectEqual(2, (try m.step()).call.site);
    try testing.expectError(error.WidthMismatch, m.enter(98, fail, &.{}));
    try testing.expectError(error.CallMismatch, m.step());
}

test "indirect calls resolve only on the taken arm and check the selected signature" {
    var values = [_]Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .byte, .kind = .{ .parameter = 1 } },
        .{ .width = .byte, .kind = .{ .constant = 0 } },
        .{ .width = .byte, .kind = .{ .call = .{ .target = 0, .start = 0, .len = 1 } } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
    };
    const choose: Function = .{
        .values = &values,
        .arguments = &.{1},
        .blocks = &.{ branches(3, 1, .neq, 2, 1, 2), returns(4, 3), returns(5, 4) },
        .result = .byte,
    };
    const identity: Function = .{
        .values = &.{.{ .width = .byte, .kind = .{ .parameter = 0 } }},
        .arguments = &.{},
        .blocks = &.{returns(1, 0)},
        .result = .byte,
    };
    const zero: Function = .{ .values = values[2..3], .arguments = &.{}, .blocks = &.{returns(1, 0)}, .result = .byte };
    const p: Program = .{ .functions = &.{
        definition(choose, &.{.{ .site = 4, .function = 1 }}),
        definition(identity, &.{}),
        definition(zero, &.{}),
    } };
    var mem = memory.Memory.init(&.{});
    var stack: [2]Frame = undefined;
    var words: [10]u64 = undefined;
    const limit: Budget = .{ .blocks = 3 };
    const token = Program.functionToken(1);
    const replay = try p.prepareReplay(0);
    try testing.expectEqual(37, try replay.execute(&.{ token, 37 }, &stack, &words, limit, &mem));
    try testing.expectEqual(0, try replay.execute(&.{ 0, 0 }, &stack, &words, limit, &mem));
    for ([_]u64{ 0, 1, Program.functionToken(3) }) |bad| {
        try testing.expectError(error.InvalidRef, replay.execute(&.{ bad, 37 }, &stack, &words, limit, &mem));
    }
    try testing.expectError(error.MissingParameter, replay.execute(&.{ Program.functionToken(0), 37 }, &stack, &words, limit, &mem));
    try testing.expectError(error.ExtraParameter, replay.execute(&.{ Program.functionToken(2), 37 }, &stack, &words, limit, &mem));
    try testing.expectError(error.CallMismatch, choose.execute(&.{ token, 37 }, &.{.{ .arguments = &.{37}, .result = 9 }}, &words, 2));
    try testing.expectEqual(9, try choose.execute(&.{ token, 37 }, &.{.{ .target = token, .arguments = &.{37}, .result = 9 }}, &words, 2));

    values[3].kind.call.target = 1;
    try testing.expectError(error.WidthMismatch, choose.validate());
    values[3].kind.call.target = 3;
    try testing.expectError(error.InvalidRef, choose.validate());
    values[3].kind.call.target = 0;
    values[4].kind.call.target = 3;
    try testing.expectError(error.InvalidRef, choose.validate());
}

test "suspended calls stage ordered arguments and check each frame before execution" {
    const caller: Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 2 } } },
        },
        .arguments = &.{ 1, 0 },
        .blocks = &.{returns(4, 3)},
        .result = .qword,
    };
    const leaf: Function = .{
        .values = &.{ caller.values[0], caller.values[1], .{ .width = .qword, .kind = .{ .data = 0 } } },
        .arguments = &.{},
        .blocks = &.{returns(3, 2)},
        .result = .qword,
    };
    var mem = memory.Memory.init(&.{});
    var stack: [3]Frame = undefined;
    var words: [11]u64 = undefined;
    const limit: Budget = .{ .blocks = 3 };
    const args = [_]u64{ 5, 13 };
    var m = try Machine.init(7, caller, &.{}, &args, &stack, &words, limit, &mem);
    try testing.expectError(error.CallMismatch, m.enter(9, caller, &.{}));
    try testing.expectEqualSlices(u64, &.{ 13, 5 }, (try m.step()).call.arguments);
    try m.enter(9, caller, &.{});
    const inner = (try m.step()).call;
    try testing.expectEqual(9, inner.caller);
    try testing.expectEqualSlices(u64, &args, inner.arguments);
    // Equal-width words can still arrive in different register banks.
    var other = leaf;
    other.floats = .empty;
    other.floats.?.result = true;
    var rejected = m;
    try testing.expectError(error.CallMismatch, rejected.enter(11, other, &.{24}));
    other.floats.?.result = false;
    other.floats.?.setScalar(1);
    rejected = m;
    try testing.expectError(error.CallMismatch, rejected.enter(11, other, &.{24}));
    other.floats.?.args = .empty;
    other.floats.?.vectors.mask = 0b10;
    rejected = m;
    try testing.expectError(error.CallMismatch, rejected.enter(11, other, &.{24}));
    const prepared = try Machine.Callee.prepare(.{ .body = leaf, .data = &.{24}, .calls = &.{} });
    try m.enterPrepared(11, prepared);
    try testing.expectEqual(42, (try m.step()).done);

    m = try Machine.init(7, caller, &.{}, &args, &stack, &words, limit, &mem);
    _ = try m.step();
    try testing.expectError(error.InvalidRef, m.enter(11, leaf, &.{}));
    m = try Machine.init(7, caller, &.{}, &args, stack[0..1], &words, limit, &mem);
    try testing.expectError(error.DepthExceeded, m.step());
    m = try Machine.init(7, caller, &.{}, &args, &stack, words[0..5], limit, &mem);
    try testing.expectError(error.NoSpaceLeft, m.step());
    m = try Machine.init(7, caller, &.{}, &args, &stack, words[0..6], limit, &mem);
    _ = try m.step();
    try testing.expectError(error.NoSpaceLeft, m.enter(11, leaf, &.{24}));
    m = try Machine.init(7, caller, &.{}, &args, &stack, &words, .{ .blocks = 1 }, &mem);
    _ = try m.step();
    try m.enterPrepared(11, prepared);
    try testing.expectError(error.BudgetExceeded, m.step());
}

test "direct calls share effects and allocate fresh objects on frame reuse" {
    const caller: Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 1, .alignment = 1 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
            .{ .width = .byte, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
        },
        .arguments = &.{0},
        .blocks = &.{returns(4, 3)},
        .result = .byte,
    };
    const write: Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .data = 0 } },
            .{ .width = .byte, .kind = .{ .load = .{ .ptr = 1, .offset = 0 } } },
            .{ .width = .byte, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 2 } } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 1, .alignment = 1 } } },
        },
        .arguments = &.{},
        .blocks = &.{returns(5, 4)},
        .result = .qword,
    };
    var cells: [4]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const input = try mem.input("x", 1);
    var targets = [_]Program.Target{ .{ .site = 1, .function = 1 }, .{ .site = 2, .function = 1 } };
    var defs = [_]Program.Definition{ definition(caller, &targets), .{ .body = write, .calls = &.{}, .data = &.{input} } };
    const p: Program = .{ .functions = &defs };
    var stack: [2]Frame = undefined;
    var words: [9]u64 = undefined;
    targets[1].function = 2;
    try testing.expectError(error.InvalidRef, p.execute(0, &.{}, &stack, &words, .{ .blocks = 3 }, &mem));
    targets[1] = targets[0];
    try testing.expectError(error.CallMismatch, p.execute(0, &.{}, &stack, &words, .{ .blocks = 3 }, &mem));
    targets[1].site = 2;
    defs[1].body = .{ .values = write.values, .arguments = &.{}, .blocks = &.{returns(5, 3)}, .result = .byte };
    try testing.expectError(error.WidthMismatch, p.execute(0, &.{}, &stack, &words, .{ .blocks = 3 }, &mem));
    try testing.expectEqual(1, mem.used);
    defs[1].body = write;
    try testing.expectEqual('x', try p.execute(0, &.{}, &stack, &words, .{ .blocks = 3 }, &mem));
    try testing.expectEqualSlices(u64, &.{ 2, 3, 4 }, words[0..3]);
    try testing.expectEqual('x', try mem.load(words[0], 1));
    for (words[1..3]) |address| try testing.expectError(error.OutOfBounds, mem.store(address, 1, 7));
    mem.reset();
    defs[1].data = &.{try mem.input("y", 1)};
    try testing.expectError(error.BudgetExceeded, p.execute(0, &.{}, &stack, &words, .{ .blocks = 2 }, &mem));
    try testing.expectEqual('y', try mem.load(6, 1));
    try testing.expectError(error.OutOfBounds, mem.load(2, 1));

    // Comptime can still freeze the objects returned by either invocation.
    mem = memory.Memory.initComptime(&cells);
    defs[1].data = &.{try mem.input("z", 1)};
    try testing.expectEqual('z', try p.execute(0, &.{}, &stack, &words, .{ .blocks = 3 }, &mem));
    try mem.store(words[1], 1, 17);
    try mem.store(words[2], 1, 91);
    try testing.expectEqual(17, try mem.load(words[1], 1));
    try testing.expectEqual(91, try mem.load(words[2], 1));
}

test "memory operands require dominating definitions, exact widths and encodable displacements" {
    var values = [_]Value{
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 1, .alignment = 1 } } },
        .{ .width = .qword, .kind = .{ .data = 0 } },
        .{ .width = .byte, .kind = .{ .constant = 7 } },
        .{ .width = .byte, .kind = .{ .load = .{ .ptr = 1, .offset = 0x7fff_ffff } } },
        .{ .width = .byte, .kind = .{ .store = .{ .ptr = 0, .offset = 0x7fff_ffff, .value = 3 } } },
        .{ .width = .qword, .kind = .{ .bounds = .{ .index = 0, .len = 1 } } },
    };
    const f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &.{returns(6, 2)}, .result = .byte };
    const original = values;
    for ([_]u32{ 1, 2, 4, 8, 16, 32, 4096 }) |alignment| {
        values[0].kind.alloc.alignment = alignment;
        try f.validate();
    }
    for ([_]u32{ 0, 3, 4097 }) |alignment| {
        values[0].kind.alloc.alignment = alignment;
        try testing.expectError(error.InvalidAlignment, f.validate());
    }
    values = original;
    values[0].kind.alloc.size = 0;
    try testing.expectError(error.InvalidSize, f.validate());
    for ([_]usize{ 0, 1, 4, 5 }) |i| {
        values = original;
        values[i].width = .dword;
        try testing.expectError(error.WidthMismatch, f.validate());
    }
    values = original;
    for ([_]*u32{ &values[3].kind.load.offset, &values[4].kind.store.offset }) |offset| {
        offset.* = 0x8000_0000;
        try testing.expectError(error.OutOfRange, f.validate());
        offset.* = 0;
    }
    const refs = [_]*Ref{
        &values[3].kind.load.ptr,
        &values[4].kind.store.ptr,
        &values[4].kind.store.value,
        &values[5].kind.bounds.index,
        &values[5].kind.bounds.len,
    };
    for (refs, [_]Ref{ 2, 2, 0, 2, 2 }) |ref, wrong_width| {
        ref.* = 5;
        try testing.expectError(error.InvalidRef, f.validate());
        ref.* = wrong_width;
        try testing.expectError(error.WidthMismatch, f.validate());
        values = original;
    }
}

test "vector and x87 calls require a full snapshot and a distinct in-range slot" {
    var values = [_]Value{
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 1 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
    };
    const f: Function = .{ .values = &values, .arguments = &.{0}, .blocks = &.{returns(2, 1)}, .result = .qword };
    var call: CallAbi = .empty;
    values[1].kind.call.abi = &call;
    const abi = &call.floats;
    abi.vectors.mask = 1;
    try f.validate();
    call.signed.set(20);
    try testing.expectError(error.InvalidRef, f.validate());
    call.signed.unset(20);
    call.signed.set(0);
    try testing.expectError(error.InvalidRef, f.validate());
    call.signed = .empty;
    abi.setScalar(0);
    try testing.expectError(error.InvalidRef, f.validate());
    abi.args = .empty;
    abi.vectors.mask = 0b11;
    try testing.expectError(error.InvalidRef, f.validate());
    abi.vectors.mask = 1;
    abi.x87.mask = 1;
    try testing.expectError(error.InvalidRef, f.validate());
    abi.vectors = .empty;
    try f.validate();
    values[0].kind.alloc.size = 15;
    try testing.expectError(error.OutOfBounds, f.validate());
    abi.x87 = .empty;
    abi.vectors.mask = 1;
    try testing.expectError(error.OutOfBounds, f.validate());
}

test "MEMORY arguments require a distinct slot and a complete snapshot" {
    var abi: CallAbi = .empty;
    var values = [_]Value{
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 17, .alignment = 1 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1, .abi = &abi } } },
    };
    const f: Function = .{ .values = &values, .arguments = &.{0}, .blocks = &.{returns(2, 1)}, .result = .qword };
    abi.memory = &.{17};
    try f.validate();
    values[0].kind.alloc.size = 16;
    try testing.expectError(error.OutOfBounds, f.validate());
    values[0].kind.alloc.size = 17;
    abi.floats.setScalar(0);
    try testing.expectError(error.InvalidRef, f.validate());
    abi.floats = .empty;
    abi.memory = &.{ 0, 17 };
    try testing.expectError(error.InvalidRef, f.validate());
    abi.memory = &.{16};
    try f.validate();
    abi.memory = &.{11};
    try testing.expectError(error.InvalidRef, f.validate());
}

test "vector snapshots require a readable source and a full local destination" {
    var values = [_]Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 1 } } },
        .{ .width = .qword, .kind = .{ .snapshot_bytes = .{ .src = 0, .dst = 1, .mask_width = .word } } },
    };
    const f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &.{returns(3, 2)}, .result = .qword };
    var scratch: [3]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const short = try mem.input("abcdefghijklmno", 1);
    try testing.expectError(error.OutOfBounds, f.executeMemory(&.{short}, &.{}, &scratch, 1, &mem, &.{}));
    values[1].kind.alloc.size = 15;
    try testing.expectError(error.OutOfBounds, f.validate());
    values[2].kind.snapshot_bytes.mask_width = .byte;
    values[1].kind.alloc.size = 8;
    try testing.expectError(error.OutOfBounds, f.executeMemory(&.{short + 8}, &.{}, &scratch, 1, &mem, &.{}));
    values[1].kind.alloc.size = 7;
    try testing.expectError(error.OutOfBounds, f.validate());
    values[2].kind.snapshot_bytes.dst = 0;
    try testing.expectError(error.InvalidRef, f.validate());
}

test "byte equality requires dominating vector operands and a byte or word result" {
    var values = [_]Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 1 } } },
        .{ .width = .byte, .kind = .{ .constant = 0 } },
        .{ .width = .qword, .kind = .{ .copy = 0 } },
        .{ .width = .word, .kind = .{ .eq_bytes = .{ .lhs = .{ .kind = .address, .ref = 0 }, .rhs = .{ .kind = .address, .ref = 1 } } } },
        .{ .width = .byte, .kind = .{ .reduce_mask = .{ .mask = 4, .op = .And } } },
    };
    const f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &.{ branches(3, 0, .eq, 1, 1, 2), returns(4, 2), returns(6, 5) }, .result = .byte };
    try f.validate();
    const original = values;
    const r = &values[4].kind.eq_bytes;
    for ([_]*Ref{ &r.lhs.ref, &r.rhs.ref }) |ref| {
        for ([_]Ref{ 3, 4, 99 }) |invalid| {
            ref.* = invalid;
            try testing.expectError(error.InvalidRef, f.validate());
        }
        ref.* = 2;
        try testing.expectError(error.WidthMismatch, f.validate());
        values = original;
    }
    r.lhs.kind = .splat;
    try testing.expectError(error.WidthMismatch, f.validate());
    r.lhs.ref = 2;
    try f.validate();
    values[5].kind.reduce_mask.mask = 0;
    try testing.expectError(error.WidthMismatch, f.validate());
    values = original;
    values[4].width = .dword;
    try testing.expectError(error.WidthMismatch, f.validate());
    values = original;
    values[1].kind.alloc.size = 15;
    try testing.expectError(error.OutOfBounds, f.validate());
}

test "byte equality reads both full objects even when lane zero decides the result" {
    for (std.enums.values(Reduce)) |op| {
        const f: Function = .{
            .values = &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .parameter = 1 } },
                .{ .width = .word, .kind = .{ .eq_bytes = .{ .lhs = .{ .kind = .address, .ref = 0 }, .rhs = .{ .kind = .address, .ref = 1 } } } },
                .{ .width = .byte, .kind = .{ .reduce_mask = .{ .mask = 2, .op = op } } },
            },
            .arguments = &.{},
            .blocks = &.{returns(4, 3)},
            .result = .byte,
        };
        var scratch: [4]u64 = undefined;
        var cells: [64]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const a = try mem.input("0123456789abcdef", 1);
        const b = try mem.alloc(16, 1);
        const split = try mem.input("01234567", 1);
        _ = try mem.input("89abcdef", 1);
        for ([_]u64{ a + 1, split, std.math.maxInt(u64) }) |bad| {
            try testing.expectError(error.OutOfBounds, f.executeMemory(&.{ a, bad }, &.{}, &scratch, 1, &mem, &.{}));
            try testing.expectError(error.OutOfBounds, f.executeMemory(&.{ bad, a }, &.{}, &scratch, 1, &mem, &.{}));
        }
        for (0..16) |i| try mem.store(b + i, 1, if (i == 15) 0 else try mem.load(a + i, 1));
        try testing.expectEqual(@intFromBool(op == .Or), try f.executeMemory(&.{ a, b }, &.{}, &scratch, 1, &mem, &.{}));
        try testing.expectEqual(1, try f.executeMemory(&.{ a, a }, &.{}, &scratch, 1, &mem, &.{}));
        const partial = try mem.alloc(16, 1);
        try mem.store(partial, 1, if (op == .And) 0 else '0');
        try testing.expectError(error.Uninitialized, f.executeMemory(&.{ a, partial }, &.{}, &scratch, 1, &mem, &.{}));
    }
}

test "interleaved replays share a global but resolve TLS in their own context" {
    var values = [_]Value{
        .{ .width = .qword, .kind = .{ .data = 0 } },
        .{ .width = .qword, .kind = .{ .tls_address = 1 } },
        .{ .width = .byte, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
        .{ .width = .byte, .kind = .{ .load = .{ .ptr = 1, .offset = 0 } } },
        .{ .width = .byte, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 3 } } },
        .{ .width = .byte, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 2 } } },
    };
    const body: Function = .{ .values = &values, .arguments = &.{}, .blocks = &.{returns(6, 3)}, .result = .byte };
    values[1].width = .dword;
    try testing.expectError(error.WidthMismatch, body.validate());
    values[1].width = .qword;
    var cells: [3]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const shared = try mem.alloc(1, 1);
    const a = try mem.alloc(1, 1);
    const b = try mem.alloc(1, 1);
    try mem.store(shared, 1, 7);
    try mem.store(a, 1, 11);
    try mem.store(b, 1, 23);
    const short: Program = .{ .functions = &.{.{ .body = body, .calls = &.{}, .data = &.{shared} }} };
    try testing.expectError(error.InvalidRef, short.prepareReplay(0));
    const first: Program = .{ .functions = &.{.{ .body = body, .calls = &.{}, .data = &.{ shared, a } }} };
    const second: Program = .{ .functions = &.{.{ .body = body, .calls = &.{}, .data = &.{ shared, b } }} };
    const contexts = [_]Program.Replay{ try first.prepareReplay(0), try second.prepareReplay(0) };
    var stack: [1]Frame = undefined;
    var words: [values.len]u64 = undefined;
    // Each invocation swaps the selected thread's byte with the global.
    for ([_]usize{ 0, 1, 0, 1 }, [_][3]u64{ .{ 11, 7, 23 }, .{ 23, 7, 11 }, .{ 7, 23, 11 }, .{ 11, 23, 7 } }) |id, expected| {
        try testing.expectEqual(expected[0], try contexts[id].execute(&.{}, &stack, &words, .{ .blocks = 1 }, &mem));
        for ([_]u64{ shared, a, b }, expected) |addr, byte| try testing.expectEqual(byte, try mem.load(addr, 1));
    }
}

test "ordered overlapping stores preserve earlier loads and yield the stored bits" {
    for (widths, [_]u64{ 0x21, 0x4321, 0x87654321, 0xfedcba0987654321 }) |width, expected| {
        const values = [_]Value{
            .{ .width = .qword, .kind = .{ .data = 1 } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 10, .alignment = 16 } } },
            .{ .width = width, .kind = .{ .load = .{ .ptr = 0, .offset = 1 } } },
            .{ .width = width, .kind = .{ .store = .{ .ptr = 1, .offset = 2, .value = 2 } } },
            .{ .width = width, .kind = .{ .load = .{ .ptr = 1, .offset = 2 } } },
            .{ .width = .byte, .kind = .{ .constant = 0xab } },
            .{ .width = .byte, .kind = .{ .store = .{ .ptr = 1, .offset = 2, .value = 5 } } },
            .{ .width = width, .kind = .{ .load = .{ .ptr = 1, .offset = 2 } } },
        };
        const f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &.{returns(8, 7)}, .result = width };
        var cells: [25]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const input = try mem.input("_\x21\x43\x65\x87\x09\xba\xdc\xfe", 1);
        var scratch: [values.len]u64 = undefined;
        const result = try f.executeMemory(&.{}, &.{}, &scratch, 1, &mem, &.{ 0, input });
        try testing.expectEqual(expected - 0x21 + 0xab, result);
        try testing.expectEqualSlices(u64, &.{ input, 16, expected, expected, expected, 0xab, 0xab }, scratch[0..7]);
        try testing.expectError(error.Uninitialized, mem.load(17, 1));
    }
}

test "bounds trap before later effects and memory errors stop replay" {
    var values = [_]Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .constant = 0x1_0000_0001 } },
        .{ .width = .qword, .kind = .{ .bounds = .{ .index = 0, .len = 1 } } },
        .{ .width = .qword, .kind = .{ .data = 0 } },
        .{ .width = .byte, .kind = .{ .load = .{ .ptr = 3, .offset = 2 } } },
        .{ .width = .byte, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 4 } } },
    };
    const f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &.{returns(6, 2)}, .result = .qword };
    var scratch: [values.len]u64 = undefined;
    var cells: [6]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const input = try mem.input("abc", 1);
    const output = try mem.alloc(3, 1);
    for ([_]u64{ 0x1_0000_0001, 0x1_0000_0002, limits[3] }) |idx| {
        try testing.expectError(error.OutOfBounds, f.executeMemory(&.{idx}, &.{}, &scratch, 1, &mem, &.{}));
    }
    const args = [_]u64{0x1_0000_0000};
    try testing.expectError(error.InvalidRef, f.executeMemory(&args, &.{}, &scratch, 1, &mem, &.{}));
    try testing.expectError(error.ReadOnly, f.executeMemory(&args, &.{}, &scratch, 1, &mem, &.{input}));
    try testing.expectError(error.Uninitialized, f.executeMemory(&args, &.{}, &scratch, 1, &mem, &.{output}));
    try testing.expectError(error.OutOfBounds, f.executeMemory(&args, &.{}, &scratch, 1, &mem, &.{limits[3]}));
    try mem.store(output + 2, 1, 42);
    try testing.expectEqual(args[0], try f.executeMemory(&args, &.{}, &scratch, 1, &mem, &.{output}));
    try testing.expectEqual(42, try mem.load(output, 1));
    values[5].kind.store.offset = 3;
    try testing.expectError(error.OutOfBounds, f.executeMemory(&args, &.{}, &scratch, 1, &mem, &.{output}));
}

test "loop allocations consume one object per reached definition per invocation" {
    const values = [_]Value{
        .{ .width = .byte, .kind = .{ .parameter = 0 } },
        .{ .width = .byte, .kind = .{ .constant = 1 } },
        .{ .width = .byte, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 1, .alignment = 1 } } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 1, .alignment = 1 } } },
        .{ .width = .byte, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 2 } } },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .sub, .lhs = 2, .rhs = 1 } } },
    };
    const blocks = [_]Block{
        .{ .end = 2, .exit = .{ .enter = .carry(1, 0, 1) } },
        branches(3, 2, .gte, 1, 2, 3),
        .{ .end = 7, .exit = .{ .repeat = .carry(1, 1, 1) } },
        returns(7, 2),
    };
    const f: Function = .{ .values = &values, .arguments = &.{ 0, 6 }, .blocks = &blocks, .result = .byte };
    var cells: [2]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    var scratch: [values.len]u64 = @splat(99);
    try testing.expectEqual(0, try f.executeMemory(&.{0}, &.{}, &scratch, 3, &mem, &.{}));
    try testing.expectEqual(0, try f.executeMemory(&.{8}, &.{}, &scratch, 19, &mem, &.{}));
    try testing.expectEqualSlices(u64, &.{ 1, 2 }, scratch[3..5]);
    try testing.expectEqual(1, try mem.load(1, 1));
    try testing.expectError(error.Exhausted, f.executeMemory(&.{1}, &.{}, &scratch, 5, &mem, &.{}));
    mem.reset();
    try testing.expectError(error.BudgetExceeded, f.executeMemory(&.{8}, &.{}, &scratch, 5, &mem, &.{}));
    try testing.expectEqual(7, try mem.load(3, 1));
}

test "loop charges entry, every guard and body, and the exit before writing scratch" {
    for (widths) |width| {
        const values = [_]Value{
            .{ .width = width, .kind = .{ .parameter = 0 } },
            .{ .width = width, .kind = .{ .constant = 1 } },
            .{ .width = width, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } },
            .{ .width = width, .kind = .{ .binary = .{ .op = .sub, .lhs = 2, .rhs = 1 } } },
            .{ .width = width, .kind = .{ .binary = .{ .op = .add, .lhs = 2, .rhs = 1 } } },
        };
        const blocks = [_]Block{
            .{ .end = 2, .exit = .{ .enter = .carry(1, 0, 1) } },
            branches(3, 2, .gte, 1, 2, 3),
            .{ .end = 4, .exit = .{ .repeat = .carry(1, 1, 1) } },
            returns(5, 4),
        };
        var arguments = [_]Ref{ 0, 3 };
        const f: Function = .{ .values = &values, .arguments = &arguments, .blocks = &blocks, .result = width };
        var scratch: [values.len]u64 = @splat(999);
        const replay = try f.prepareReplay();
        try testing.expectError(error.BudgetExceeded, replay.execute(&.{1}, &.{}, &scratch, 0));
        try testing.expectEqual(999, scratch[0]);
        for (0..256) |n| {
            const inputs = [_]u64{@intCast(n)};
            const fuel = 3 + 2 * n;
            scratch[4] = 999;
            try testing.expectError(error.BudgetExceeded, replay.execute(&inputs, &.{}, &scratch, fuel - 1));
            try testing.expectEqual(999, scratch[4]);
            try testing.expectEqual(1, try replay.execute(&inputs, &.{}, &scratch, fuel));
        }
        arguments[1] = 2;
        try testing.expectError(error.BudgetExceeded, f.execute(&.{7}, &.{}, &scratch, 100));
    }
}

test "loop rotates one to fifteen qwords alongside a byte countdown" {
    const base: u64 = 0x8000_0000_0000_0000;
    var values: [36]Value = undefined;
    values[0] = .{ .width = .byte, .kind = .{ .parameter = 0 } };
    values[1] = .{ .width = .byte, .kind = .{ .constant = 1 } };
    for (values[2..18], 0..) |*v, i| v.* = .{ .width = .qword, .kind = .{ .constant = base + i } };
    values[18] = .{ .width = .byte, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } };
    for (1..17) |size| {
        const len: u8 = @intCast(size + 1);
        const next: Ref = 18 + len;
        var arguments: [34]Ref = undefined;
        arguments[0] = 0;
        arguments[len] = next;
        for (values[19..next], 0..) |*v, i| {
            v.* = .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } };
            arguments[1 + i] = @intCast(2 + i);
            arguments[len + 1 + i] = if (i + 1 == size) 19 else @intCast(20 + i);
        }
        values[next] = .{ .width = .byte, .kind = .{ .binary = .{ .op = .sub, .lhs = 18, .rhs = 1 } } };
        const blocks = [_]Block{
            .{ .end = 18, .exit = .{ .enter = .carry(1, 0, len) } },
            branches(next, 18, .gte, 1, 2, 3),
            .{ .end = next + 1, .exit = .{ .repeat = .carry(1, len, len) } },
            returns(next + 1, 19),
        };
        const f: Function = .{ .values = values[0 .. next + 1], .arguments = arguments[0 .. 2 * len], .blocks = &blocks, .result = .qword };
        if (len == 17) {
            try testing.expectError(error.InvalidRef, f.validate());
            continue;
        }
        const replay = try f.prepareReplay();
        var scratch: [values.len]u64 = undefined;
        for (0..2 * size + 1) |n| {
            const inputs = [_]u64{@intCast(n)};
            const result = try replay.execute(&inputs, &.{}, &scratch, 3 + 2 * n);
            try testing.expectEqual(base + n % size, result);
            for (scratch[19..next], 0..) |word, i| try testing.expectEqual(base + (i + n) % size, word);
        }
        try testing.expectError(error.BudgetExceeded, replay.execute(&.{1}, &.{}, &scratch, 3));
        try testing.expectEqual(1, scratch[18]);
        try testing.expectEqual(base, scratch[19]);
    }
}

test "loop requires matching predecessors, exact widths and a dominating exit value" {
    var values = [_]Value{
        .{ .width = .byte, .kind = .{ .constant = 1 } },
        .{ .width = .word, .kind = .{ .constant = 2 } },
        .{ .width = .byte, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } },
        .{ .width = .word, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } },
        .{ .width = .word, .kind = .{ .constant = 0 } },
    };
    var blocks = [_]Block{
        .{ .end = 2, .exit = .{ .enter = .carry(1, 0, 2) } },
        branches(4, 3, .eq, 1, 2, 3),
        .{ .end = 5, .exit = .{ .repeat = .carry(1, 2, 2) } },
        returns(5, 3),
    };
    var arguments = [_]Ref{ 0, 1, 2, 4 };
    const f: Function = .{ .values = &values, .arguments = &arguments, .blocks = &blocks, .result = .word };
    try f.validate();
    for ([_]*LoopTransfer{ &blocks[0].exit.enter, &blocks[2].exit.repeat }) |edge| {
        const saved = edge.*;
        for ([_]Ref{ 0, 2, 3, 0xffffffff }) |bad| {
            edge.target = bad;
            try testing.expectError(error.InvalidRef, f.validate());
        }
        edge.* = saved;
        for ([_]Ref{ 3, 4, 0xffffffff }) |bad| {
            edge.start = bad;
            try testing.expectError(error.InvalidRef, f.validate());
        }
        edge.* = saved;
        for ([_]u8{ 0, 1, 3, 17, 255 }) |bad| {
            edge.len = bad;
            try testing.expectError(error.InvalidRef, f.validate());
        }
        edge.* = saved;
        const second = &arguments[edge.start + 1];
        const ref = second.*;
        second.* = 0;
        try testing.expectError(error.WidthMismatch, f.validate());
        second.* = ref + 1;
        try testing.expectError(error.InvalidRef, f.validate());
        second.* = ref;
    }
    const param = values[3];
    for ([_]Ref{ 1, 3, 0xffffffff }) |bad| {
        values[3].kind.loop_param.entry = bad;
        try testing.expectError(error.InvalidRef, f.validate());
        values[3] = param;
        values[3].kind.loop_param.back = bad;
        try testing.expectError(error.InvalidRef, f.validate());
        values[3] = param;
    }
    values[3].kind.loop_param.guard = 2;
    try testing.expectError(error.InvalidRef, f.validate());
    values[3] = values[4];
    try testing.expectError(error.InvalidRef, f.validate());
    values[3] = param;
    blocks[3].exit.ret = 4;
    try testing.expectError(error.InvalidRef, f.validate());
    blocks[3].exit.ret = 3;
    blocks[1].exit.branch.yes = 3;
    blocks[1].exit.branch.no = 2;
    try testing.expectError(error.InvalidRef, f.validate());
}

test "loop guard rejoins both short circuits and skips calls and division at zero" {
    var values = [_]Value{
        .{ .width = .byte, .kind = .{ .constant = 2 } },
        .{ .width = .byte, .kind = .{ .constant = 1 } },
        .{ .width = .byte, .kind = .{ .constant = 0 } },
        .{ .width = .byte, .kind = .{ .loop_param = .{ .entry = 0, .guard = 7, .back = 8 } } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 2, .len = 1 } } },
        .{ .width = .byte, .kind = .{ .merge = .{ .branch = 1, .yes = 2, .no = 3 } } },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .div, .lhs = 0, .rhs = 3 } } },
        .{ .width = .byte, .kind = .{ .merge = .{ .branch = 4, .yes = 5, .no = 6 } } },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .sub, .lhs = 3, .rhs = 1 } } },
    };
    var blocks = [_]Block{
        .{ .end = 3, .exit = .{ .enter = .carry(1, 0, 1) } },
        branches(4, 3, .gt, 2, 2, 3),
        jumps(5, 4, 4),
        jumps(5, 4, 2),
        branches(6, 5, .gt, 2, 5, 6),
        jumps(7, 7, 6),
        jumps(7, 7, 2),
        branches(8, 7, .gt, 2, 8, 9),
        .{ .end = 9, .exit = .{ .repeat = .carry(1, 1, 1) } },
        returns(9, 3),
    };
    const f: Function = .{ .values = &values, .arguments = &.{ 0, 8, 3 }, .blocks = &blocks, .result = .byte };
    const calls = [_]Call{ .{ .arguments = &.{2}, .result = 1 }, .{ .arguments = &.{1}, .result = 1 } };
    var scratch: [values.len]u64 = undefined;
    try testing.expectEqual(0, try f.execute(&.{}, &calls, &scratch, 19));
    try testing.expectError(error.BudgetExceeded, f.execute(&.{}, &calls, &scratch, 18));

    const identity: Function = .{
        .values = &.{.{ .width = .byte, .kind = .{ .parameter = 0 } }},
        .arguments = &.{},
        .blocks = &.{returns(1, 0)},
        .result = .byte,
    };
    var mem = memory.Memory.init(&.{});
    var stack: [2]Frame = undefined;
    var words: [10]u64 = undefined;
    var counter: Branches = .init(4);
    var m = try Machine.init(8, f, &.{}, &.{}, &stack, &words, .{ .blocks = 21, .branches = &counter }, &mem);
    for ([_]u64{ 2, 1 }) |n| {
        const call = (try m.step()).call;
        try testing.expectEqual(8, call.caller);
        try testing.expectEqual(4, call.site);
        try testing.expectEqualSlices(u64, &.{n}, call.arguments);
        try m.enter(3, identity, &.{});
    }
    try testing.expectEqual(0, (try m.step()).done);
    try testing.expectEqual(0, counter.left);

    for ([_]Ref{ 0, 1, 2, 4, 6, 8, 9, 0xffffffff }) |bad| {
        values[3].kind.loop_param.guard = bad;
        try testing.expectError(error.InvalidRef, f.validate());
    }
    values[3].kind.loop_param.guard = 7;
    blocks[7].exit.branch.yes = 9;
    blocks[7].exit.branch.no = 8;
    try testing.expectError(error.InvalidRef, f.validate());
}

test "a loop guard can start by running another loop to completion" {
    // Count down from three. Each guard first reduces a copy of the
    // counter to at most one and uses that copy as its predicate.
    var values = [_]Value{
        .{ .width = .byte, .kind = .{ .constant = 3 } },
        .{ .width = .byte, .kind = .{ .constant = 1 } },
        .{ .width = .byte, .kind = .{ .constant = 0 } },
        .{ .width = .byte, .kind = .{ .loop_param = .{ .entry = 0, .guard = 4, .back = 5 } } },
        .{ .width = .byte, .kind = .{ .loop_param = .{ .entry = 1, .guard = 2, .back = 3 } } },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .sub, .lhs = 4, .rhs = 1 } } },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .sub, .lhs = 3, .rhs = 1 } } },
    };
    const blocks = [_]Block{
        .{ .end = 3, .exit = .{ .enter = .carry(1, 0, 1) } },
        .{ .end = 4, .exit = .{ .enter = .carry(2, 1, 1) } },
        branches(5, 4, .gt, 1, 3, 4),
        .{ .end = 6, .exit = .{ .repeat = .carry(2, 2, 1) } },
        branches(6, 4, .gt, 2, 5, 6),
        .{ .end = 7, .exit = .{ .repeat = .carry(1, 3, 1) } },
        returns(7, 3),
    };
    const f: Function = .{ .values = &values, .arguments = &.{ 0, 3, 5, 6 }, .blocks = &blocks, .result = .byte };
    var scratch: [values.len]u64 = undefined;
    try testing.expectEqual(0, try f.execute(&.{}, &.{}, &scratch, 23));
    try testing.expectError(error.BudgetExceeded, f.execute(&.{}, &.{}, &scratch, 22));
    for ([_]Ref{ 1, 2, 3 }) |bad| {
        values[3].kind.loop_param.guard = bad;
        try testing.expectError(error.InvalidRef, f.validate());
    }
}

test "an early repeat must supply the full header from inside the body" {
    var values = [_]Value{
        .{ .width = .byte, .kind = .{ .constant = 1 } },
        .{ .width = .byte, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 4 } } },
        .{ .width = .byte, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 4 } } },
    };
    var blocks = [_]Block{
        .{ .end = 1, .exit = .{ .enter = .carry(1, 0, 2) } },
        branches(3, 1, .eq, 0, 2, 5),
        branches(3, 2, .eq, 0, 3, 4),
        .{ .end = 3, .exit = .{ .repeat = .carry(1, 2, 2) } },
        .{ .end = 3, .exit = .{ .repeat = .carry(1, 2, 2) } },
        returns(3, 1),
    };
    const f: Function = .{ .values = &values, .arguments = &.{ 0, 0, 2, 1 }, .blocks = &blocks, .result = .byte };
    try f.validate();
    blocks[3].exit.repeat.len = 1;
    try testing.expectError(error.InvalidRef, f.validate());
    blocks[3].exit.repeat.len = 2;
    for (values[1..]) |*v| v.kind.loop_param.back = 3;
    try testing.expectError(error.InvalidRef, f.validate());
    for (values[1..]) |*v| v.kind.loop_param.back = 4;
    blocks[1].exit.branch.no = 3;
    blocks[2].exit.branch.yes = 5;
    try testing.expectError(error.InvalidRef, f.validate());
}

test "a final outer repeat must belong to the inner body" {
    var values = [_]Value{
        .{ .width = .byte, .kind = .{ .constant = 0 } },
        .{ .width = .byte, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 8 } } },
        .{ .width = .byte, .kind = .{ .loop_param = .{ .entry = 3, .guard = 4, .back = 7 } } },
        .{ .width = .byte, .kind = .{ .loop_param = .{ .entry = 3, .guard = 4, .back = 7 } } },
    };
    var blocks = [_]Block{
        .{ .end = 1, .exit = .{ .enter = .carry(1, 0, 1) } },
        branches(2, 1, .eq, 0, 2, 9),
        branches(2, 1, .eq, 0, 3, 10),
        .{ .end = 2, .exit = .{ .enter = .carry(4, 0, 2) } },
        branches(4, 2, .eq, 0, 5, 8),
        branches(4, 3, .eq, 0, 6, 7),
        .{ .end = 4, .exit = .{ .repeat = .carry(4, 0, 2) } },
        .{ .end = 4, .exit = .{ .repeat = .carry(1, 0, 1) } },
        .{ .end = 4, .exit = .{ .repeat = .carry(1, 0, 1) } },
        returns(4, 0),
        returns(4, 0),
    };
    const f: Function = .{ .values = &values, .arguments = &.{ 0, 0 }, .blocks = &blocks, .result = .byte };
    try f.validate();
    values[3].kind.loop_param.guard = 5;
    try testing.expectError(error.InvalidRef, f.validate());
    values[3].kind.loop_param.guard = 4;
    values[3].kind.loop_param.back = 6;
    try testing.expectError(error.InvalidRef, f.validate());
    values[2].kind.loop_param.back = 6;
    try testing.expectError(error.InvalidRef, f.validate());
    for (values[2..]) |*v| v.kind.loop_param.back = 7;
    const inner = blocks[6];
    blocks[6] = blocks[7];
    try testing.expectError(error.InvalidRef, f.validate());
    blocks[6] = inner;

    // The outer repeat still reaches its own header from the true arm,
    // but now bypasses the inner loop entirely.
    std.mem.swap(Ref, &blocks[2].exit.branch.no, &blocks[5].exit.branch.no);
    try testing.expectError(error.InvalidRef, f.validate());
}

test "loop guard cannot bypass an unjoined fork even when its true arm repeats" {
    const values = [_]Value{
        .{ .width = .byte, .kind = .{ .constant = 1 } },
        .{ .width = .byte, .kind = .{ .loop_param = .{ .entry = 0, .guard = 2, .back = 3 } } },
    };
    const blocks = [_]Block{
        .{ .end = 1, .exit = .{ .enter = .carry(1, 0, 1) } },
        branches(2, 1, .eq, 0, 2, 5),
        branches(2, 1, .eq, 0, 3, 4),
        .{ .end = 2, .exit = .{ .repeat = .carry(1, 0, 1) } },
        returns(2, 1),
        returns(2, 1),
    };
    const f: Function = .{ .values = &values, .arguments = &.{0}, .blocks = &blocks, .result = .byte };
    try testing.expectError(error.InvalidRef, f.validate());
}

test "a nested branch in a terminating guard arm cannot escape past the continuation" {
    const values = [_]Value{
        .{ .width = .byte, .kind = .{ .constant = 1 } },
        .{ .width = .byte, .kind = .{ .loop_param = .{ .entry = 0, .guard = 4, .back = 5 } } },
    };
    const blocks = [_]Block{
        .{ .end = 1, .exit = .{ .enter = .carry(1, 0, 1) } },
        branches(2, 1, .eq, 0, 2, 4),
        branches(2, 1, .eq, 0, 3, 7),
        returns(2, 1),
        branches(2, 1, .eq, 0, 5, 6),
        .{ .end = 2, .exit = .{ .repeat = .carry(1, 0, 1) } },
        returns(2, 1),
        returns(2, 1),
    };
    const f: Function = .{ .values = &values, .arguments = &.{0}, .blocks = &blocks, .result = .byte };
    try testing.expectError(error.InvalidRef, f.validate());
}

test "loop closes nested diamonds and carries only values visible at repeat" {
    const values = [_]Value{
        .{ .width = .byte, .kind = .{ .constant = 3 } },
        .{ .width = .byte, .kind = .{ .constant = 1 } },
        .{ .width = .byte, .kind = .{ .constant = 0 } },
        .{ .width = .byte, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 8 } } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        .{ .width = .byte, .kind = .{ .merge = .{ .branch = 3, .yes = 5, .no = 6 } } },
        .{ .width = .byte, .kind = .{ .merge = .{ .branch = 2, .yes = 7, .no = 4 } } },
    };
    const blocks = [_]Block{
        .{ .end = 3, .exit = .{ .enter = .carry(1, 1, 1) } },
        branches(4, 3, .gt, 2, 2, 9),
        branches(4, 3, .gt, 1, 3, 4),
        branches(4, 3, .eq, 0, 5, 6),
        jumps(4, 8, 2),
        jumps(5, 7, 4),
        jumps(5, 7, 1),
        jumps(6, 8, 5),
        .{ .end = 7, .exit = .{ .repeat = .carry(1, 2, 1) } },
        returns(7, 3),
    };
    var arguments = [_]Ref{ 3, 0, 6 };
    const f: Function = .{ .values = &values, .arguments = &arguments, .blocks = &blocks, .result = .byte };
    var scratch: [values.len]u64 = undefined;
    const calls = [_]Call{.{ .arguments = &.{3}, .result = 2 }};
    try testing.expectEqual(0, try f.execute(&.{}, &calls, &scratch, 19));
    try testing.expectError(error.BudgetExceeded, f.execute(&.{}, &calls, &scratch, 18));
    for ([_]Ref{ 4, 5 }) |bad| {
        arguments[2] = bad;
        try testing.expectError(error.InvalidRef, f.validate());
    }
}

test "long diamond chains can reuse distant joins but not their arm values" {
    const count = 4096;
    var blocks: [3 * count + 1]Block = undefined;
    var values: [2 * count + 1]Value = undefined;
    values[0] = .{ .width = .byte, .kind = .{ .constant = 0 } };
    for (0..count) |i| {
        const split: Ref = @intCast(3 * i);
        const current: Ref = @intCast(2 * i);
        const earlier: Ref = @intCast(2 * (i / 2));
        blocks[split] = branches(current + 1, current, .eq, earlier, split + 1, split + 2);
        values[current + 1] = .{ .width = .byte, .kind = .{ .constant = 1 } };
        // Alternate which arm defines the odd ref. The other path skips it.
        const yes = i % 2 == 0;
        blocks[split + 1] = jumps(if (yes) current + 2 else current + 1, split + 3, if (yes) current + 1 else earlier);
        blocks[split + 2] = jumps(current + 2, split + 3, if (yes) earlier else current + 1);
        values[current + 2] = .{ .width = .byte, .kind = .{ .merge = .{ .branch = split, .yes = split + 1, .no = split + 2 } } };
    }
    const last = blocks.len - 1;
    blocks[last] = returns(values.len, 2);
    const f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &blocks, .result = .byte };
    try f.validate();
    for ([_]Ref{ 1, 3, count - 1, 2 * count - 3, 2 * count - 1 }) |bad| {
        blocks[last].exit.ret = bad;
        try testing.expectError(error.InvalidRef, f.validate());
    }
}

test "a sole forward jump carries only its own reaching definitions" {
    const values = [_]Value{
        .{ .width = .byte, .kind = .{ .parameter = 0 } },
        .{ .width = .byte, .kind = .{ .constant = 0 } },
        .{ .width = .byte, .kind = .{ .constant = 13 } },
        .{ .width = .byte, .kind = .{ .constant = 29 } },
    };
    var blocks = [_]Block{
        branches(2, 0, .eq, 1, 1, 2),
        .{ .end = 3, .exit = .{ .jump = .{ .target = 3, .value = 0, .len = 0 } } },
        returns(4, 3),
        returns(4, 2),
    };
    const f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &blocks, .result = .byte };
    var scratch: [values.len]u64 = undefined;
    try testing.expectEqual(13, try f.execute(&.{0}, &.{}, &scratch, blocks.len));
    try testing.expectEqual(29, try f.execute(&.{1}, &.{}, &scratch, blocks.len));
    // The jump alone cannot prove the skipped return belongs to this path.
    try f.validatePath(0, 3);
    try testing.expectError(error.InvalidRef, f.validatePath(1, 3));
    blocks[3].exit.ret = 3;
    try testing.expectError(error.InvalidRef, f.validate());
    blocks[3].exit.ret = 2;
    blocks[1].exit.jump.value = 1;
    try testing.expectError(error.InvalidRef, f.validate());
}

test "nested sole jumps must match their own terminating else arms" {
    var blocks = [_]Block{
        branches(1, 0, .eq, 0, 1, 5),
        branches(1, 0, .eq, 0, 2, 3),
        .{ .end = 1, .exit = .{ .jump = .{ .target = 4, .value = 0, .len = 0 } } },
        returns(1, 0),
        .{ .end = 1, .exit = .{ .jump = .{ .target = 6, .value = 0, .len = 0 } } },
        returns(1, 0),
        returns(1, 0),
    };
    const f: Function = .{ .values = &.{.{ .width = .byte, .kind = .{ .constant = 0 } }}, .arguments = &.{}, .blocks = &blocks, .result = .byte };
    try f.validate();
    try f.validatePath(0, 6);
    try testing.expectError(error.InvalidRef, f.validatePath(1, 6));
    blocks[1].exit.branch.no = 5;
    try testing.expectError(error.InvalidRef, f.validatePath(0, 6));
}

test "one sole jump can skip two terminating else arms" {
    var blocks = [_]Block{
        branches(1, 0, .eq, 0, 1, 4),
        branches(1, 0, .eq, 0, 2, 3),
        .{ .end = 1, .exit = .{ .jump = .{ .target = 5, .value = 0, .len = 0 } } },
        returns(1, 0),
        returns(1, 0),
        returns(1, 0),
    };
    const f: Function = .{ .values = &.{.{ .width = .byte, .kind = .{ .constant = 0 } }}, .arguments = &.{}, .blocks = &blocks, .result = .byte };
    try f.validatePath(0, 5);
    try testing.expectError(error.InvalidRef, f.validatePath(1, 5));
    blocks[0].exit.branch.no = 3;
    try testing.expectError(error.InvalidRef, f.validatePath(0, 5));
}

test "nested merges carry only the chosen value and skip calls and traps" {
    var values = [_]Value{
        .{ .width = .byte, .kind = .{ .parameter = 0 } },
        .{ .width = .byte, .kind = .{ .constant = 10 } },
        .{ .width = .byte, .kind = .{ .constant = 1 } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .div, .lhs = 1, .rhs = 0 } } },
        .{ .width = .byte, .kind = .{ .merge = .{ .branch = 1, .yes = 3, .no = 4 } } },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .add, .lhs = 5, .rhs = 2 } } },
        .{ .width = .byte, .kind = .{ .merge = .{ .branch = 0, .yes = 5, .no = 2 } } },
        .{ .width = .word, .kind = .{ .widen = 7 } },
    };
    var blocks = [_]Block{
        branches(2, 0, .lt, 1, 1, 2),
        branches(3, 0, .eq, 2, 3, 4),
        jumps(3, 6, 0),
        jumps(4, 5, 3),
        jumps(5, 5, 4),
        jumps(7, 6, 6),
        returns(9, 8),
    };
    const f: Function = .{ .values = &values, .arguments = &.{0}, .blocks = &blocks, .result = .word };
    var scratch: [values.len]u64 = @splat(999);
    try testing.expectEqual(200, try f.execute(&.{200}, &.{}, &scratch, f.blocks.len));
    try testing.expectEqualSlices(u64, &.{ 999, 999, 999, 999, 999 }, scratch[2..7]);
    try testing.expectEqual(42, try f.execute(&.{1}, &.{.{ .arguments = &.{1}, .result = 41 }}, &scratch, f.blocks.len));
    try testing.expectEqual(6, try f.execute(&.{2}, &.{}, &scratch, f.blocks.len));
    try testing.expectError(error.DivisionByZero, f.execute(&.{0}, &.{}, &scratch, f.blocks.len));

    // Neither the outer nor the inner join can see an arm-local definition.
    for (2..7) |ref| {
        values[8].kind.widen = @intCast(ref);
        try testing.expectError(error.InvalidRef, f.validate());
    }
    values[8].kind.widen = 7;
    blocks[5].exit.jump.value = 4;
    try testing.expectError(error.InvalidRef, f.validate());
    blocks[5].exit.jump.value = 6;
    blocks[4].exit.jump.value = 3;
    try testing.expectError(error.InvalidRef, f.validate());
}

test "each arm supplies every merge with a visible value of the right width" {
    const merge: Value = .{ .width = .byte, .kind = .{ .merge = .{ .branch = 0, .yes = 1, .no = 2 } } };
    var values = [_]Value{
        .{ .width = .byte, .kind = .{ .constant = 1 } },
        .{ .width = .word, .kind = .{ .constant = 300 } },
        .{ .width = .word, .kind = .{ .constant = 400 } },
        merge,
        .{ .width = .word, .kind = merge.kind },
    };
    var blocks = [_]Block{ branches(1, 0, .eq, 0, 1, 2), jumps(2, 3, 0), jumps(3, 3, 2), returns(5, 4) };
    for (blocks[1..3]) |*block| block.exit.jump.len = 2;
    var args = [_]Ref{ 0, 1, 0, 2 };
    const f: Function = .{ .values = &values, .blocks = &blocks, .arguments = &args, .result = .word };
    try f.validate();
    args[3] = 1; // Only the other arm defines this value.
    try testing.expectError(error.InvalidRef, f.validate());
    args[3] = 0;
    try testing.expectError(error.WidthMismatch, f.validate());
    args[3] = 2;
    blocks[2].exit.jump.value = 3;
    try testing.expectError(error.InvalidRef, f.validate());
    blocks[2].exit.jump.value = 2;
    values[4].kind.merge.no = 1;
    try testing.expectError(error.InvalidRef, f.validate());
}

test "a nested join cannot take the enclosing branch's other arm" {
    var values = [_]Value{
        .{ .width = .byte, .kind = .{ .constant = 1 } },
        .{ .width = .byte, .kind = .{ .merge = .{ .branch = 1, .yes = 2, .no = 3 } } },
        .{ .width = .byte, .kind = .{ .merge = .{ .branch = 0, .yes = 5, .no = 4 } } },
    };
    var blocks = [_]Block{
        branches(1, 0, .eq, 0, 1, 4),
        branches(1, 0, .eq, 0, 2, 3),
        jumps(1, 5, 0),
        jumps(1, 5, 0),
        jumps(1, 6, 0),
        jumps(2, 6, 1),
        returns(3, 2),
    };
    const f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &blocks, .result = .byte };
    try f.validate();
    // Both joins still have two matching jumps, but block 4 bypasses split 1.
    blocks[3].exit.jump.target = 6;
    blocks[4].exit.jump.target = 5;
    values[1].kind.merge.no = 4;
    values[2].kind.merge.yes = 3;
    values[2].kind.merge.no = 5;
    try testing.expectError(error.InvalidRef, f.validate());
}

test "a scalar join requires one leading merge and two matching forward jumps in split order" {
    const constant: Value = .{ .width = .byte, .kind = .{ .constant = 9 } };
    const merge: Value = .{ .width = .byte, .kind = .{ .merge = .{ .branch = 0, .yes = 2, .no = 1 } } };
    var values = [_]Value{ constant, .{ .width = .word, .kind = .{ .constant = 9 } }, merge, constant };
    var blocks = [_]Block{
        branches(2, 0, .eq, 0, 2, 1),
        jumps(2, 3, 0),
        jumps(2, 3, 0),
        returns(4, 2),
    };
    const f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &blocks, .result = .byte };
    try f.validate();
    for (1..3) |arm| {
        const saved = blocks[arm];
        blocks[arm].exit.jump.value = 1;
        try testing.expectError(error.WidthMismatch, f.validate());
        for ([_]Block{ returns(2, 0), jumps(2, 3, 2), jumps(2, 1, 0), jumps(2, 2, 0), jumps(2, 4, 0) }) |bad| {
            blocks[arm] = bad;
            try testing.expectError(error.InvalidRef, f.validate());
        }
        blocks[arm] = saved;
    }
    for ([_]Ref{ 1, 2, 3, 0xffffffff }) |bad| {
        values[2].kind.merge.branch = bad;
        try testing.expectError(error.InvalidRef, f.validate());
    }
    values[2] = merge;
    for ([_]Ref{ 0, 1, 3, 0xffffffff }) |bad| {
        values[2].kind.merge.yes = bad;
        try testing.expectError(error.InvalidRef, f.validate());
    }
    values[2].kind.merge.no = 2;
    values[2].kind.merge.yes = 1;
    try testing.expectError(error.InvalidRef, f.validate());
    values[2] = merge;
    values[3] = merge;
    try testing.expectError(error.InvalidRef, f.validate());
    values[2] = constant;
    try testing.expectError(error.InvalidRef, f.validate());
    values[3] = constant;
    try testing.expectError(error.InvalidRef, f.validate());
}

test "a branch can return prefix values but cannot read the opposite arm" {
    var values = [_]Value{
        .{ .width = .byte, .kind = .{ .parameter = 0 } },
        .{ .width = .byte, .kind = .{ .constant = 128 } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .sub, .lhs = 0, .rhs = 1 } } },
    };
    var blocks = [_]Block{
        branches(2, 0, .lt, 1, 1, 2),
        returns(3, 2),
        returns(4, 3),
    };
    var f: Function = .{ .values = &values, .arguments = &.{0}, .blocks = &blocks, .result = .byte };
    var scratch: [4]u64 = undefined;
    for (0..256) |i| {
        const n: u32 = @intCast(i);
        const calls: []const Call = if (n < 128) &.{.{ .arguments = &.{n}, .result = n }} else &.{};
        try testing.expectEqual(n % 128, try f.execute(&.{n}, calls, &scratch, f.blocks.len));
    }
    values[3].kind.binary.lhs = 2;
    try testing.expectError(error.InvalidRef, f.validate());
    values[3].kind = .{ .unary = .{ .op = .bit_reverse, .operand = 2 } };
    try testing.expectError(error.InvalidRef, f.validate());
    f.values = values[0..2];
    blocks[1] = returns(2, 0);
    blocks[2] = returns(2, 1);
    try testing.expectEqual(9, try f.execute(&.{9}, &.{}, &scratch, f.blocks.len));
    try testing.expectEqual(128, try f.execute(&.{200}, &.{}, &scratch, f.blocks.len));
}

test "nested exits see ancestors across intervening siblings and replay only reached calls" {
    const values = [_]Value{
        .{ .width = .byte, .kind = .{ .parameter = 0 } },
        .{ .width = .byte, .kind = .{ .constant = 10 } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 1, .len = 1 } } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 2, .len = 2 } } },
    };
    var blocks = [_]Block{
        branches(2, 0, .lt, 1, 1, 2),
        branches(3, 2, .gt, 1, 4, 3),
        returns(4, 3),
        returns(4, 2),
        returns(5, 4),
    };
    var arguments = [_]Ref{ 0, 1, 0, 2 };
    const f: Function = .{ .values = &values, .arguments = &arguments, .blocks = &blocks, .result = .byte };
    var scratch: [values.len]u64 = undefined;
    try testing.expectEqual(31, try f.execute(&.{10}, &.{.{ .arguments = &.{10}, .result = 31 }}, &scratch, f.blocks.len));
    try testing.expectEqual(8, try f.execute(&.{7}, &.{.{ .arguments = &.{7}, .result = 8 }}, &scratch, f.blocks.len));
    try testing.expectEqual(42, try f.execute(&.{7}, &.{ .{ .arguments = &.{7}, .result = 11 }, .{ .arguments = &.{ 7, 11 }, .result = 42 } }, &scratch, f.blocks.len));
    arguments[3] = 3;
    try testing.expectError(error.InvalidRef, f.validate());
    arguments[3] = 2;
    blocks[3].exit.ret = 3;
    try testing.expectError(error.InvalidRef, f.validate());
    blocks[3].exit.ret = 2;
    blocks[2].exit.ret = 2;
    try testing.expectError(error.InvalidRef, f.validate());
}

test "empty branches still check scope, forward edges, unique parents and complete coverage" {
    const values = [_]Value{
        .{ .width = .byte, .kind = .{ .parameter = 0 } },
        .{ .width = .byte, .kind = .{ .constant = 1 } },
    };
    var blocks = [_]Block{
        branches(1, 0, .neq, 0, 1, 2),
        returns(2, 1),
        branches(2, 0, .eq, 0, 3, 4),
        returns(2, 0),
        returns(2, 0),
    };
    var f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &blocks, .result = .byte };
    var scratch: [2]u64 = undefined;
    try testing.expectEqual(9, try f.execute(&.{9}, &.{}, &scratch, f.blocks.len));
    blocks[2].exit.branch.rhs = 1;
    try testing.expectError(error.InvalidRef, f.validate());
    blocks[2].exit.branch.rhs = 0;
    for ([_]Ref{ 1, 2, 3, 5 }) |target| {
        blocks[2].exit.branch.no = target;
        try testing.expectError(error.InvalidRef, f.validate());
    }
    blocks[2].exit.branch.no = 3;
    f.blocks = blocks[0..4];
    try testing.expectError(error.InvalidRef, f.validate());
    blocks[2].exit.branch.no = 4;
    f.blocks = &blocks;
    for ([_]Ref{ 1, 3 }) |end| {
        blocks[4].end = end;
        try testing.expectError(error.InvalidRef, f.validate());
    }
    f.blocks = &.{returns(1, 0)};
    try testing.expectError(error.InvalidRef, f.validate());
    f.blocks = &.{};
    try testing.expectError(error.InvalidRef, f.validate());
}

test "only earlier definitions are visible and return sees the entire body" {
    const param: Value = .{ .width = .byte, .kind = .{ .parameter = 0 } };
    var values = [_]Value{ param, param, .{ .width = .byte, .kind = .{ .constant = 0 } } };
    var blocks = [_]Block{returns(3, 0)};
    var arguments = [_]Ref{ 0, 0 };
    const f: Function = .{ .values = &values, .arguments = &arguments, .result = .byte, .blocks = &blocks };
    try testing.expectError(error.InvalidRef, f.validate());
    try testing.expectError(error.InvalidRef, (Function{ .values = &.{}, .arguments = &.{}, .result = .byte, .blocks = &.{returns(0, 0)} }).validate());
    for ([_]Ref{ 0, 1, 2, 3, 0xffffffff }) |ref| {
        arguments[1] = ref;
        for ([_]Value{
            .{ .width = .word, .kind = .{ .widen = ref } },
            .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
            .{ .width = .byte, .kind = .{ .unary = .{ .op = .byte_swap, .operand = ref } } },
            .{ .width = .byte, .kind = .{ .binary = .{ .op = .add, .lhs = ref, .rhs = 0 } } },
            .{ .width = .byte, .kind = .{ .binary = .{ .op = .sub, .lhs = 0, .rhs = ref } } },
        }) |v| {
            values[1] = v;
            if (ref == 0) try f.validate() else try testing.expectError(error.InvalidRef, f.validate());
        }
        blocks[0].exit.ret = ref;
        values[1].kind = .{ .call = .{ .start = 0, .len = 0 } };
        if (ref < 3) try f.validate() else try testing.expectError(error.InvalidRef, f.validate());
        blocks[0].exit.ret = 0;
    }
}

test "constants, widening, both binary operands and return obey unsigned intervals" {
    for (widths, limits) |a, max_a| {
        var values = [_]Value{
            .{ .width = a, .kind = .{ .constant = max_a } },
            .{ .width = a, .kind = .{ .widen = 0 } },
            .{ .width = a, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 1 } } },
        };
        var f: Function = .{ .values = values[0..1], .arguments = &.{}, .blocks = &.{returns(1, 0)}, .result = a };
        try f.validate();
        try testing.expectEqual(max_a, a.mask());
        if (max_a < std.math.maxInt(u64)) {
            values[0].kind.constant += 1;
            try testing.expectError(error.OutOfRange, f.validate());
            values[0].kind.constant = max_a;
        }
        for (widths, limits) |b, max_b| {
            f = .{ .values = values[0..1], .arguments = &.{}, .blocks = &.{returns(1, 0)}, .result = b };
            if (max_a == max_b) try f.validate() else try testing.expectError(error.WidthMismatch, f.validate());
            values[1] = .{ .width = b, .kind = .{ .widen = 0 } };
            f = .{ .values = values[0..2], .arguments = &.{}, .blocks = &.{returns(2, 1)}, .result = b };
            if (max_a < max_b) try f.validate() else try testing.expectError(error.InvalidWiden, f.validate());
            values[1].kind = .{ .constant = 0 };
            for (widths, limits) |c, max_c| {
                values[2].width = c;
                f = .{ .values = &values, .arguments = &.{}, .blocks = &.{returns(3, 2)}, .result = c };
                if (max_a == max_c and max_b == max_c) try f.validate() else try testing.expectError(error.WidthMismatch, f.validate());
            }
        }
    }
}

test "signed casts preserve low bits and reject both sides of the destination interval" {
    inline for (.{ i8, i16, i32, i64 }, widths) |From, from| {
        inline for (.{ i8, i16, i32, i64 }, widths) |To, to| {
            var values = [_]Value{
                .{ .width = from, .kind = .{ .parameter = 0 } },
                .{ .width = to, .kind = .{ .narrow_signed = .{ .operand = 0, .bits = @bitSizeOf(To) } } },
            };
            const f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &.{returns(2, 1)}, .result = to };
            if (@bitSizeOf(From) <= @bitSizeOf(To)) try testing.expectError(error.InvalidNarrow, f.validate());
            values[1].kind = .{ .widen_signed = 0 };
            if (@bitSizeOf(From) >= @bitSizeOf(To)) try testing.expectError(error.InvalidWiden, f.validate());
            if (From == To) continue;
            const lo = std.math.minInt(To);
            const hi = std.math.maxInt(To);
            const narrow = @bitSizeOf(From) > @bitSizeOf(To);
            if (narrow) values[1].kind = .{ .narrow_signed = .{ .operand = 0, .bits = @bitSizeOf(To) } };
            var scratch: [2]u64 = undefined;
            const inputs = if (narrow) [_]From{ lo - 1, lo, -1, 0, hi, hi + 1 } else [_]From{ std.math.minInt(From), -1, 0, std.math.maxInt(From) };
            for (inputs) |input| {
                const bits: @Int(.unsigned, @bitSizeOf(From)) = @bitCast(input);
                const actual = f.execute(&.{bits}, &.{}, &scratch, 1);
                if (std.math.cast(To, input)) |expected| {
                    try testing.expectEqual(@as(@Int(.unsigned, @bitSizeOf(To)), @bitCast(expected)), try actual);
                } else try testing.expectError(error.OutOfRange, actual);
            }
        }
    }
}

test "signed branches compare the declared width even across the sign boundary" {
    inline for (.{ i8, i16, i32, i64 }, widths) |T, width| {
        const U = @Int(.unsigned, @bitSizeOf(T));
        const inputs = [_]T{ std.math.minInt(T), -1, 0, std.math.maxInt(T) };
        for (std.enums.values(std.math.CompareOperator)) |op| {
            const f: Function = .{
                .values = &.{
                    .{ .width = width, .kind = .{ .parameter = 0 } },
                    .{ .width = width, .kind = .{ .parameter = 1 } },
                    .{ .width = .byte, .kind = .{ .constant = 1 } },
                    .{ .width = .byte, .kind = .{ .constant = 0 } },
                },
                .arguments = &.{},
                .blocks = &.{
                    .{ .end = 4, .exit = .{ .branch = .{ .signed = true, .op = op, .lhs = 0, .rhs = 1, .yes = 1, .no = 2 } } },
                    returns(4, 2),
                    returns(4, 3),
                },
                .result = .byte,
            };
            var scratch: [4]u64 = undefined;
            for (inputs) |a| {
                for (inputs) |b| {
                    const actual = try f.execute(&.{ @as(U, @bitCast(a)), @as(U, @bitCast(b)) }, &.{}, &scratch, 2);
                    try testing.expectEqual(@intFromBool(std.math.compare(a, op, b)), actual);
                }
            }
        }
    }
}

test "narrowing matches native unsigned casts and truncation at width boundaries" {
    inline for (.{ u8, u16, u32, u64 }, widths) |From, from| {
        inline for (.{ u0, u8, u9, u16, u21, u32, u63, u64 }, [_]Width{ .byte, .byte, .word, .word, .dword, .dword, .qword, .qword }) |To, to| {
            var values = [_]Value{
                .{ .width = from, .kind = .{ .parameter = 0 } },
                .{ .width = to, .kind = .{ .narrow = .{ .operand = 0, .bits = @bitSizeOf(To), .checked = true } } },
            };
            const f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &.{returns(2, 1)}, .result = to };
            if (@bitSizeOf(From) <= @bitSizeOf(To)) {
                try testing.expectError(error.InvalidNarrow, f.validate());
                values[1].kind.narrow.checked = false;
                try testing.expectError(error.InvalidNarrow, f.validate());
                continue;
            }
            const max: From = std.math.maxInt(To);
            var scratch: [2]u64 = undefined;
            for ([_]From{ 0, 1, max -| 1, max, max + 1, max + 2, std.math.maxInt(From) }) |input| {
                values[1].kind.narrow.checked = true;
                const actual = f.execute(&.{input}, &.{}, &scratch, f.blocks.len);
                if (std.math.cast(To, input)) |expected| {
                    try testing.expectEqual(expected, try actual);
                } else try testing.expectError(error.OutOfRange, actual);
                values[1].kind.narrow.checked = false;
                try testing.expectEqual(@as(To, @truncate(input)), try f.execute(&.{input}, &.{}, &scratch, f.blocks.len));
            }
        }
    }
}

test "only reached narrowings trap and their operands must dominate them" {
    var values = [_]Value{
        .{ .width = .word, .kind = .{ .parameter = 0 } },
        .{ .width = .word, .kind = .{ .constant = 256 } },
        .{ .width = .word, .kind = .{ .constant = 42 } },
        .{ .width = .byte, .kind = .{ .narrow = .{ .operand = 0, .bits = 8, .checked = true } } },
    };
    const blocks = [_]Block{
        branches(2, 0, .eq, 1, 1, 2),
        returns(3, 2),
        returns(4, 0),
    };
    const f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &blocks, .result = .word };
    var scratch: [4]u64 = undefined;
    try testing.expectEqual(42, try f.execute(&.{256}, &.{}, &scratch, f.blocks.len));
    try testing.expectError(error.OutOfRange, f.execute(&.{257}, &.{}, &scratch, f.blocks.len));
    for ([_]Ref{ 2, 3, 4 }) |ref| {
        values[3].kind.narrow.operand = ref;
        try testing.expectError(error.InvalidRef, f.validate());
    }
}

test "unary operations move each bit within the operand width" {
    for (widths) |width| {
        const bits = @backingInt(width);
        for (std.enums.values(Unary)) |op| {
            var values = [_]Value{
                .{ .width = width, .kind = .{ .parameter = 0 } },
                .{ .width = width, .kind = .{ .unary = .{ .op = op, .operand = 0 } } },
            };
            const f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &.{returns(2, 1)}, .result = width };
            var scratch: [2]u64 = undefined;
            for (0..bits) |i| {
                const dest = switch (op) {
                    .byte_swap => (bits / 8 - 1 - i / 8) * 8 + i % 8,
                    .bit_reverse => bits - 1 - i,
                };
                const input = @as(u64, 1) << @intCast(i);
                const expected = @as(u64, 1) << @intCast(dest);
                try testing.expectEqual(expected, try f.execute(&.{input}, &.{}, &scratch, 1));
            }
            for (widths) |other| {
                if (other == width) continue;
                values[0].width = other;
                try testing.expectError(error.WidthMismatch, f.validate());
            }
        }
    }
}

test "binary operations match native results and traps before zero extension" {
    inline for (.{ u8, u16, u32, u64 }, widths) |T, width| {
        const max = std.math.maxInt(T);
        const half = 1 << (@bitSizeOf(T) / 2);
        const alternating = max / 3;
        const inputs = [_]T{ 0, 1, 2, half - 1, half, half + 1, alternating, max / 2, max / 2 + 1, max - alternating, max - 1, max };
        for (std.enums.values(Op)) |op| {
            const values = [_]Value{
                .{ .width = width, .kind = .{ .parameter = 0 } },
                .{ .width = width, .kind = .{ .call = .{ .start = 0, .len = 0 } } },
                .{ .width = width, .kind = .{ .binary = .{ .op = op, .lhs = 0, .rhs = 1 } } },
                .{ .width = .qword, .kind = .{ .widen = 2 } },
            };
            const ret = if (T == u64) 2 else 3;
            const f: Function = .{ .values = values[0 .. ret + 1], .arguments = &.{}, .blocks = &.{returns(ret + 1, ret)}, .result = .qword };
            const replay = try f.prepareReplay();
            var scratch: [4]u64 = undefined;
            for (inputs) |lhs| {
                for (inputs) |rhs| {
                    const actual = replay.execute(&.{lhs}, &.{.{ .arguments = &.{}, .result = rhs }}, &scratch, f.blocks.len);
                    if ((op == .div or op == .div_exact or op == .div_ceil or op == .mod) and rhs == 0) {
                        try testing.expectError(error.DivisionByZero, actual);
                        continue;
                    }
                    if (op == .div_exact and lhs % rhs != 0) {
                        try testing.expectError(error.UnexpectedRemainder, actual);
                        continue;
                    }
                    const S = @Int(.signed, @bitSizeOf(T));
                    const a: S = @bitCast(lhs);
                    const b: S = @bitCast(rhs);
                    const expected: struct { T, u1 } = switch (op) {
                        .add_signed, .sub_signed, .mul_signed => blk: {
                            const n, const overflow = switch (op) {
                                .add_signed => @addWithOverflow(a, b),
                                .sub_signed => @subWithOverflow(a, b),
                                .mul_signed => @mulWithOverflow(a, b),
                                else => unreachable,
                            };
                            break :blk .{ @bitCast(n), overflow };
                        },
                        .add => @addWithOverflow(lhs, rhs),
                        .sub => @subWithOverflow(lhs, rhs),
                        .mul => @mulWithOverflow(lhs, rhs),
                        .mul_high => .{ @intCast(@as(u128, lhs) * rhs / (1 << @bitSizeOf(T))), 0 },
                        .div, .div_exact => .{ lhs / rhs, 0 },
                        .div_ceil => .{ @intCast((@as(u128, lhs) + rhs - 1) / rhs), 0 },
                        .mod => .{ lhs % rhs, 0 },
                        .div_trunc_signed, .div_exact_signed, .div_floor_signed, .div_ceil_signed, .rem_signed, .mod_signed => blk: {
                            if (b == 0) {
                                try testing.expectError(error.DivisionByZero, actual);
                                continue;
                            }
                            if (a == std.math.minInt(S) and b == -1) break :blk .{ 0, 1 };
                            const magnitude: i128 = @abs(a) / @abs(b);
                            const opposite = (a < 0) != (b < 0);
                            const trunc = if (opposite) -magnitude else magnitude;
                            if (op == .div_exact_signed and trunc * b != a) {
                                try testing.expectError(error.UnexpectedRemainder, actual);
                                continue;
                            }
                            const floor = if (opposite and trunc * b != a) trunc - 1 else trunc;
                            const n: S = @intCast(switch (op) {
                                .div_trunc_signed, .div_exact_signed => trunc,
                                .div_floor_signed => floor,
                                .div_ceil_signed => if (!opposite and trunc * b != a) trunc + 1 else trunc,
                                .rem_signed => a - trunc * b,
                                .mod_signed => a - floor * b,
                                else => unreachable,
                            });
                            break :blk .{ @bitCast(n), 0 };
                        },
                        .add_wrap => .{ lhs +% rhs, 0 },
                        .sub_wrap => .{ lhs -% rhs, 0 },
                        .mul_wrap => .{ lhs *% rhs, 0 },
                        .add_sat => .{ lhs +| rhs, 0 },
                        .sub_sat => .{ lhs -| rhs, 0 },
                        .mul_sat => .{ lhs *| rhs, 0 },
                        .add_sat_signed => .{ @bitCast(a +| b), 0 },
                        .sub_sat_signed => .{ @bitCast(a -| b), 0 },
                        .mul_sat_signed => .{ @bitCast(a *| b), 0 },
                        .bit_and => .{ lhs & rhs, 0 },
                        .bit_or => .{ lhs | rhs, 0 },
                        .xor => .{ lhs ^ rhs, 0 },
                    };
                    if (expected[1] != 0) try testing.expectError(error.Overflow, actual) else try testing.expectEqual(expected[0], try actual);
                }
            }
        }
    }
}

test "shift counts fail at validation when constant and at execution otherwise" {
    var values = [_]Value{
        .{ .width = .word, .kind = .{ .parameter = 0 } },
        .{ .width = .byte, .kind = .{ .parameter = 1 } },
        .{ .width = .word, .kind = .{ .shift = .{ .op = .right, .operand = 0, .count = 1 } } },
    };
    const f: Function = .{ .values = &values, .arguments = &.{}, .blocks = &.{returns(3, 2)}, .result = .word };
    var scratch: [3]u64 = undefined;
    try testing.expectEqual(1, try f.execute(&.{ 0x8000, 15 }, &.{}, &scratch, 1));
    try testing.expectError(error.InvalidShiftCount, f.execute(&.{ 0x8000, 16 }, &.{}, &scratch, 1));
    values[1].kind = .{ .constant = 16 };
    try testing.expectError(error.InvalidShiftCount, f.validate());
    values[1].width = .word;
    try testing.expectError(error.WidthMismatch, f.validate());
}

test "shifts agree with modular multiplication and integer division by powers of two" {
    for (widths, limits) |width, max| {
        var factor: u128 = 1;
        for (0..@backingInt(width)) |count| {
            for (0..256) |i| {
                const x = i * (max / 255);
                try testing.expectEqual((x * factor) % (@as(u128, max) + 1), try Shift.left.eval(width, x, count));
                try testing.expectEqual(x / factor, try Shift.right.eval(width, x, count));
                const signed: i128 = if (x > max / 2) @as(i128, x) - max - 1 else x;
                const quotient = @divFloor(signed, @as(i128, @intCast(factor)));
                try testing.expectEqual(quotient & max, try Shift.right_signed.eval(width, x, count));
                const product = signed * @as(i128, @intCast(factor));
                const high: i128 = max / 2;
                const low = -high - 1;
                try testing.expectEqual(@min(x * factor, max), try Shift.left_sat.eval(width, x, count));
                try testing.expectEqual(@max(low, @min(product, high)) & max, try Shift.left_sat_signed.eval(width, x, count));
                const left = Shift.left_exact.eval(width, x, count);
                const left_signed = Shift.left_exact_signed.eval(width, x, count);
                if (x * factor > max) try testing.expectError(error.Overflow, left) else try testing.expectEqual(x * factor, try left);
                if (product < low or product > high) try testing.expectError(error.Overflow, left_signed) else try testing.expectEqual(product & max, try left_signed);
                const right = Shift.right_exact.eval(width, x, count);
                const right_signed = Shift.right_exact_signed.eval(width, x, count);
                if (x % factor == 0) {
                    try testing.expectEqual(x / factor, try right);
                    try testing.expectEqual(quotient & max, try right_signed);
                } else {
                    try testing.expectError(error.Overflow, right);
                    try testing.expectError(error.Overflow, right_signed);
                }
            }
            factor *= 2;
        }
        for (std.enums.values(Shift)) |op| {
            if (op.saturating()) continue;
            try testing.expectError(error.InvalidShiftCount, op.eval(width, 0, @backingInt(width)));
        }
        for ([_]u64{ @backingInt(width), 256, std.math.maxInt(u64) }) |count| {
            try testing.expectEqual(0, try Shift.left_sat.eval(width, 0, count));
            try testing.expectEqual(max, try Shift.left_sat.eval(width, 1, count));
            try testing.expectEqual(max / 2, try Shift.left_sat_signed.eval(width, 1, count));
            try testing.expectEqual(max / 2 + 1, try Shift.left_sat_signed.eval(width, max, count));
        }
    }
}

test "unsigned quotient and bounded remainder reconstruct the dividend" {
    for (widths, limits) |width, max| {
        const stride = max / 255;
        for (0..256) |i| {
            const dividend = @as(u64, @intCast(i)) * stride;
            for (1..256) |j| {
                const divisor = @as(u64, @intCast(j)) * stride;
                const quotient = try Op.div.eval(width, dividend, divisor);
                const remainder = try Op.mod.eval(width, dividend, divisor);
                try testing.expect(remainder < divisor);
                try testing.expectEqual(dividend, @as(u128, quotient) * divisor + remainder);
            }
        }
    }
}

test "six mixed-width parameters replay in operand order at a nonzero offset" {
    var values = [_]Value{
        .{ .width = .byte, .kind = .{ .parameter = 0 } },
        .{ .width = .word, .kind = .{ .parameter = 1 } },
        .{ .width = .dword, .kind = .{ .parameter = 2 } },
        .{ .width = .qword, .kind = .{ .parameter = 3 } },
        .{ .width = .word, .kind = .{ .parameter = 4 } },
        .{ .width = .byte, .kind = .{ .parameter = 5 } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 1, .len = 6 } } },
    };
    const f: Function = .{ .values = &values, .arguments = &.{ 0, 5, 2, 0, 4, 1, 3 }, .blocks = &.{returns(7, 6)}, .result = .byte };
    var scratch: [7]u64 = undefined;
    const high = 0x8000_0000_0000_0004;
    const inputs = [_]u64{ 1, 300, 0xffffffff, high, 65535, 6 };
    const expected = [_]u64{ 6, 0xffffffff, 1, 65535, 300, high };
    var calls = [_]Call{.{ .arguments = &expected, .result = 42 }};
    try testing.expectEqual(42, try f.execute(&inputs, &calls, &scratch, f.blocks.len));
    try testing.expectError(error.MissingParameter, f.execute(inputs[0..5], &calls, &scratch, f.blocks.len));
    try testing.expectError(error.ExtraParameter, f.execute(&(inputs ++ .{7}), &calls, &scratch, f.blocks.len));
    try testing.expectError(error.OutOfRange, f.execute(&.{ 1, 300, 0xffffffff, 4, 65535, 256 }, &calls, &scratch, f.blocks.len));
    calls[0].arguments = expected[0..5];
    try testing.expectError(error.CallMismatch, f.execute(&inputs, &calls, &scratch, f.blocks.len));
    calls[0].arguments = &.{ 6, 0xffffffff, 1, 65535, high, 300 };
    try testing.expectError(error.CallMismatch, f.execute(&inputs, &calls, &scratch, f.blocks.len));
    calls[0].arguments = &.{ 6, 0xffffffff, 1, 65535, 300, 4 };
    try testing.expectError(error.CallMismatch, f.execute(&inputs, &calls, &scratch, f.blocks.len));

    for ([_]Ref{ 2, 7, 0xffffffff }) |start| {
        values[6].kind.call.start = start;
        try testing.expectError(error.InvalidRef, f.validate());
    }
    values[6].kind = .{ .constant = 0 };
    values[4].kind = .{ .constant = 0 };
    try testing.expectError(error.InvalidRef, f.validate());
}

test "stack arguments replay through the last scalar slot and reject one more" {
    var values: [max_arguments + 1]Value = undefined;
    var arguments: [max_arguments + 1]Ref = undefined;
    var inputs: [max_arguments]u64 = undefined;
    var expected: [max_arguments]u64 = undefined;
    for (&inputs, 0..) |*input, i| {
        values[i] = .{ .width = .qword, .kind = .{ .parameter = @intCast(i) } };
        input.* = 0x100000000 + i;
        arguments[i] = @intCast(max_arguments - 1 - i);
        expected[max_arguments - 1 - i] = input.*;
    }
    arguments[max_arguments] = 0;
    const last = &values[max_arguments];
    last.* = .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = max_arguments } } };
    const f: Function = .{ .values = &values, .arguments = &arguments, .blocks = &.{returns(values.len, max_arguments)}, .result = .qword };
    var scratch: [values.len]u64 = undefined;
    try testing.expectEqual(42, try f.execute(&inputs, &.{.{ .arguments = &expected, .result = 42 }}, &scratch, 1));
    last.kind.call.len += 1;
    try testing.expectError(error.InvalidRef, f.validate());
    last.kind = .{ .parameter = max_arguments };
    try testing.expectError(error.InvalidRef, f.validate());
}

test "ordered call trace, reused values, bounded scratch and unused traps" {
    const values = [_]Value{
        .{ .width = .byte, .kind = .{ .parameter = 0 } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 0 } } },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .sub, .lhs = 1, .rhs = 0 } } },
        .{ .width = .word, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        .{ .width = .byte, .kind = .{ .constant = 1 } },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .add, .lhs = 1, .rhs = 4 } } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 1, .len = 1 } } },
    };
    const f: Function = .{ .values = &values, .arguments = &.{ 2, 5 }, .blocks = &.{returns(values.len, 3)}, .result = .word };
    var calls = [_]Call{ .{ .arguments = &.{}, .result = 42 }, .{ .arguments = &.{39}, .result = 60000 }, .{ .arguments = &.{43}, .result = 0 } };
    var scratch: [values.len]u64 = undefined;
    for (0..values.len) |n| try testing.expectError(error.NoSpaceLeft, f.execute(&.{3}, &calls, scratch[0..n], f.blocks.len));
    try testing.expectEqual(60000, try f.execute(&.{3}, &calls, &scratch, f.blocks.len));
    try testing.expectError(error.MissingParameter, f.execute(&.{}, &calls, &scratch, f.blocks.len));
    try testing.expectError(error.OutOfRange, f.execute(&.{256}, &calls, &scratch, f.blocks.len));
    try testing.expectError(error.CallMismatch, f.execute(&.{4}, &calls, &scratch, f.blocks.len));
    try testing.expectError(error.CallMismatch, f.execute(&.{3}, calls[0..2], &scratch, f.blocks.len));
    calls[0].result = 256;
    try testing.expectError(error.OutOfRange, f.execute(&.{3}, &calls, &scratch, f.blocks.len));
    calls[0].result = 255;
    try testing.expectError(error.Overflow, f.execute(&.{216}, calls[0..2], &scratch, f.blocks.len));
}
