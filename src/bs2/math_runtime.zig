const rt = @import("compiler_rt");

const Plan = @import("compiler/division/root.zig").Plan;

comptime {
    rt.symbol(&divide, "__bs_divide");
}

pub const panic = rt.panic;

fn divide(dst: [*]u8, lhs: [*]const u8, rhs: [*]const u8, plan: u32) callconv(.c) [*]u8 {
    const p: Plan = @bitCast(plan);
    const n = p.bytes();
    p.run(dst[0..n], lhs[0..n], rhs[0..n]) catch @trap();
    return dst;
}
