const std = @import("std");

const extended = @import("compiler/ir/extended.zig");
const fused = @import("compiler/ir/fused.zig");
const Plan = @import("compiler/word_math/root.zig").Plan;

fn symbol(comptime func: *const anyopaque, comptime name: []const u8) void {
    @export(func, .{ .name = name, .linkage = .weak, .visibility = .hidden });
}

fn fma16(a: u64, b: u64, c: u64) callconv(.c) u64 {
    return @intCast(fused.bits(f16, a, b, c));
}

comptime {
    symbol(&wordMath, "__bs_word_math");
    symbol(&fma16, "__bs2_fma16");
    // Keep the x87 and compiler_rt binary128 ABIs behind a two-word call.
    for (.{ f80, f128 }) |F| {
        const Math = struct {
            fn mulAdd(a: u128, b: u128, c: u128) callconv(.c) u128 {
                return fused.bits(F, a, b, c);
            }
            fn cast(a: u128) callconv(.c) u128 {
                return fused.castExtended(F, a);
            }
        };
        symbol(&Math.mulAdd, fused.symbol(F == f128));
        symbol(&Math.cast, fused.castSymbol(F == f128));
        for (.{ f16, f32, f64 }) |T| {
            const Entry = struct {
                fn widen(a: u64) callconv(.c) u128 {
                    return fused.widen(F, T, a);
                }
                fn apply(a: u128) callconv(.c) u64 {
                    return fused.narrow(F, T, a);
                }
            };
            symbol(&Entry.widen, fused.widenSymbol(F == f128, @bitSizeOf(T)));
            symbol(&Entry.apply, fused.narrowSymbol(F == f128, @bitSizeOf(T)));
        }
        for (std.enums.values(extended.Unary)) |op| {
            const Entry = struct {
                fn apply(a: u128) callconv(.c) u128 {
                    return op.bits(F, a);
                }
            };
            symbol(&Entry.apply, op.symbol(F == f128));
        }
        for (std.enums.values(extended.Op)) |op| {
            const Entry = struct {
                fn apply(a: u128, b: u128) callconv(.c) u128 {
                    return op.bits(F, a, b);
                }
            };
            symbol(&Entry.apply, op.symbol(F == f128));
        }
    }
}

pub const panic = std.debug.no_panic;

fn wordMath(dst: [*]u8, lhs: [*]const u8, rhs: [*]const u8, plan: u32) callconv(.c) u64 {
    const p: Plan = @bitCast(plan);
    const n = p.bytes();
    return @intFromBool(p.run(dst[0..n], lhs[0..n], rhs[0..n]) catch @trap());
}
