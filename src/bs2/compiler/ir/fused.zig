const std = @import("std");
const print = std.debug.print;
const math = std.math;
const testing = std.testing;

pub fn symbol(quad: bool) []const u8 {
    return if (quad) "__bs2_fma128" else "__bs2_fma80";
}

pub fn castSymbol(quad: bool) []const u8 {
    return if (quad) "__bs2_cast80_128" else "__bs2_cast128_80";
}

pub fn castExtended(comptime T: type, raw: u128) u128 {
    const F = if (T == f128) f80 else f128;
    const x: F = @bitCast(@as(@Int(.unsigned, @bitSizeOf(F)), @truncate(raw)));
    return @as(@Int(.unsigned, @bitSizeOf(T)), @bitCast(@as(T, @floatCast(x))));
}

pub fn widenSymbol(quad: bool, bits_in: u8) []const u8 {
    return switch (bits_in) {
        inline 16, 32, 64 => |n| if (quad) std.fmt.comptimePrint("__bs2_widen{d}_128", .{n}) else std.fmt.comptimePrint("__bs2_widen{d}_80", .{n}),
        else => unreachable,
    };
}

pub fn widen(comptime F: type, comptime T: type, raw: u64) u128 {
    const x: T = @bitCast(@as(@Int(.unsigned, @bitSizeOf(T)), @truncate(raw)));
    return @as(@Int(.unsigned, @bitSizeOf(F)), @bitCast(@as(F, x)));
}

pub fn narrowSymbol(quad: bool, bits_out: u8) []const u8 {
    return switch (bits_out) {
        inline 16, 32, 64 => |n| if (quad) std.fmt.comptimePrint("__bs2_narrow128_{d}", .{n}) else std.fmt.comptimePrint("__bs2_narrow80_{d}", .{n}),
        else => unreachable,
    };
}

pub fn narrow(comptime F: type, comptime T: type, raw: u128) u64 {
    const x: F = @bitCast(@as(@Int(.unsigned, @bitSizeOf(F)), @truncate(raw)));
    return @as(@Int(.unsigned, @bitSizeOf(T)), @bitCast(@as(T, @floatCast(x))));
}

// The leading one is at bit 126, even for subnormals. A product therefore
// fits in 254 bits, leaving room for a carry and at least 27 low zeros.
const Parts = struct {
    sig: u128,
    exp: i32,

    fn unpack(comptime F: type, raw: u128) Parts {
        const frac = math.floatFractionalBits(F);
        const exp: i32 = @intCast((raw >> math.floatMantissaBits(F)) & (2 * math.floatExponentMax(F) + 1));
        const one = @as(u128, 1) << frac;
        const sig = if (F == f80) raw & math.maxInt(u64) else (raw & (one - 1)) | (if (exp == 0) 0 else one);
        const shift: u7 = @intCast(@clz(sig) - 1);
        const unbiased = @as(i32, @max(exp, 1)) - math.floatExponentMax(F);
        return .{ .sig = sig << shift, .exp = unbiased + 126 - frac - @as(i32, shift) };
    }
};

fn alignRight(sig: u256, distance: i32) u256 {
    const shift: u8 = @intCast(@min(distance, 255));
    const high = sig >> shift;
    return high | @as(u256, @intFromBool(high << shift != sig));
}

/// Round the exact product plus addend once. compiler_rt's f16 and f80
/// wrappers round through f32 and f128, which can erase a midpoint nudge.
pub fn bits(comptime F: type, a: u128, b: u128, c: u128) u128 {
    const U = @Int(.unsigned, @bitSizeOf(F));
    const inf = @as(U, @bitCast(math.inf(F)));
    const nan = @as(U, @bitCast(math.nan(F)));
    const sign = @as(u128, 1) << (@bitSizeOf(F) - 1);
    const ps = (a ^ b) & sign;
    const qs = c & sign;
    const x = a & (sign - 1);
    const y = b & (sign - 1);
    const z = c & (sign - 1);
    // Nonzero x87 exponents require an explicit integer bit.
    if (F == f80) for ([_]u128{ x, y, z }) |v| {
        if (v >> 64 != 0 and v >> 63 & 1 == 0) return nan;
    };
    if (x > inf or y > inf or z > inf) return nan;
    if (x == inf or y == inf) {
        if (x == 0 or y == 0 or (z == inf and ps != qs)) return nan;
        return ps | inf;
    }
    if (x == 0 or y == 0) return if (z == 0) ps & qs else qs | z;
    if (z == inf) return qs | inf;

    const l: Parts = .unpack(F, a);
    const r: Parts = .unpack(F, b);
    const t: Parts = if (z == 0) .{ .sig = 0, .exp = l.exp + r.exp } else .unpack(F, c);
    const base = @max(l.exp + r.exp, t.exp);
    // Only the smaller term can lose bits. If it does, cancellation
    // cannot reach the sticky bit, even when subtracting from a power of two.
    const p = alignRight(@as(u256, l.sig) *% r.sig, base - (l.exp + r.exp));
    const q = alignRight(@as(u256, t.sig) << 126, base - t.exp);
    const s = if (p >= q) ps else qs;
    const sum = if (ps == qs) p + q else @max(p, q) - @min(p, q);
    if (sum == 0) return 0;

    const bias = math.floatExponentMax(F);
    const frac = math.floatFractionalBits(F);
    const one = @as(u128, 1) << frac;
    const zeros: u8 = @intCast(@clz(sum));
    const top = base + 3 - @as(i32, zeros);
    var exp = @max(1 - bias, top);
    const normalized = alignRight(sum << zeros, exp - top);
    const rounded = alignRight(normalized, 253 - frac);
    var sig: u128 = @truncate(rounded >> 2);
    if (rounded & 3 == 3 or (rounded & 3 == 2 and sig & 1 != 0)) sig += 1;
    if (sig == one * 2) {
        sig = one;
        exp += 1;
    }
    if (exp > bias) return s | inf;
    if (sig < one) return s | sig;
    return s | (@as(u128, @intCast(exp + bias)) << math.floatMantissaBits(F)) | (if (F == f80) sig else sig - one);
}

test "half fused rounding chooses the nearest neighbor of the exact fixed-point result" {
    const Model = struct {
        // All finite halves are integer multiples of 2^-24. The next
        // magnitude after the last finite half represents 65536 here.
        fn units(raw: u16) i128 {
            const exp = (raw >> 10) & 31;
            const frac: i128 = raw & 1023;
            const n = if (exp == 0) frac else (1024 + frac) << @intCast(exp - 1);
            return if (raw < 0x8000) n else -n;
        }

        fn nearest(a: u16, b: u16, c: u16) u16 {
            const sum = units(a) * units(b) + (units(c) << 24);
            if (sum == 0) return (a ^ b) & c & 0x8000;
            const magnitude: i128 = @intCast(@abs(sum));
            var lo: u16 = 0;
            var hi: u16 = 0x7c00;
            while (hi - lo > 1) {
                const mid = (lo + hi) / 2;
                if (units(mid) << 24 <= magnitude) lo = mid else hi = mid;
            }
            const below = magnitude - (units(lo) << 24);
            const above = (units(hi) << 24) - magnitude;
            const rounded = if (below < above or (below == above and lo & 1 == 0)) lo else hi;
            return if (sum < 0) rounded | 0x8000 else rounded;
        }
    };
    const values = [_]u16{ 0, 0x8000, 1, 0x8001, 0x03ff, 0x0400, 0x8401, 0x3800, 0x3bff, 0x3c00, 0xbc00, 0x3c03, 0x3e00, 0x4000, 0x7bff, 0xfbff };
    for (values) |a| for (values) |b| for (values) |c| {
        errdefer print("half bits: {x} * {x} + {x}\n", .{ a, b, c });
        try testing.expectEqual(Model.nearest(a, b, c), bits(f16, a, b, c));
    };
}
