const ir = @import("ir");
const x86 = @import("x86_64");

// Frame (4), call (5), arithmetic (5), overflow trap (4), movzx (3), return (2).
pub const Code = struct {
    bytes: [23]u8,
    len: usize,
    rel32: ?usize,

    fn put(code: *Code, inst: x86.Instruction) void {
        code.len += x86.encode(code.bytes[code.len..], inst) catch unreachable;
    }
};

pub fn emit(input: ir.Function) Code {
    var code: Code = .{ .bytes = @splat(0), .len = 0, .rel32 = null };
    code.put(.push_rbp);
    code.put(.mov_rbp_rsp);
    switch (input.body) {
        .literal => |n| code.put(switch (input.result) {
            .byte => .{ .mov_al = @intCast(n) },
            .word => .{ .mov_ax = @intCast(n) },
            .dword => .{ .mov_eax = n },
        }),
        .call => |call| {
            code.put(.{ .call_rel32 = 0 });
            code.rel32 = code.len - 4;
            if (call.arithmetic) |a| {
                code.put(switch (call.operand) {
                    .byte => if (a.op == .add) .{ .add_al = @intCast(a.rhs) } else .{ .sub_al = @intCast(a.rhs) },
                    .word => if (a.op == .add) .{ .add_ax = @intCast(a.rhs) } else .{ .sub_ax = @intCast(a.rhs) },
                    .dword => if (a.op == .add) .{ .add_eax = a.rhs } else .{ .sub_eax = a.rhs },
                });
                // Carry means unsigned overflow on add and borrow on sub.
                code.put(.{ .jnc_rel8 = 2 });
                code.put(.ud2);
            }
            if (call.operand != input.result) code.put(if (call.operand == .byte) .movzx_eax_al else .movzx_eax_ax);
        },
    }
    code.put(.pop_rbp);
    code.put(.ret);
    return code;
}
