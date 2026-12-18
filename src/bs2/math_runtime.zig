const std = @import("std");

const rt = @import("compiler_rt");

const ExtendedOp = @import("compiler/ir/extended.zig").Op;
const Plan = @import("compiler/word_math/root.zig").Plan;

comptime {
    rt.symbol(&wordMath, "__bs_word_math");
    // Keep the x87 and compiler_rt binary128 ABIs behind a two-word call.
    for (.{ f80, f128 }) |F| {
        for (std.enums.values(ExtendedOp)) |op| {
            const Entry = struct {
                fn apply(a: u128, b: u128) callconv(.c) u128 {
                    return op.bits(F, a, b);
                }
            };
            rt.symbol(&Entry.apply, op.symbol(F == f128));
        }
    }
}

pub const panic = rt.panic;

fn wordMath(dst: [*]u8, lhs: [*]const u8, rhs: [*]const u8, plan: u32) callconv(.c) u64 {
    const p: Plan = @bitCast(plan);
    const n = p.bytes();
    return @intFromBool(p.run(dst[0..n], lhs[0..n], rhs[0..n]) catch @trap());
}
