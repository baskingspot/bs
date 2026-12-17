const ir = @import("ir");
const x86 = @import("x86_64");

// Frame and spill slot (12), two widened calls (26), spill/reload (6),
// subtraction and move (5), trap (4), widening (3), return (2).
pub const Code = struct {
    bytes: [58]u8,
    len: usize,
    rel32: [2]u8,

    fn put(code: *Code, inst: x86.Instruction) void {
        code.len += x86.encode(code.bytes[code.len..], inst) catch unreachable;
    }

    fn callAt(code: *Code, index: usize, arg: ?u32) void {
        if (arg) |n| code.put(.{ .mov_edi = n });
        code.put(.{ .call_rel32 = 0 });
        code.rel32[index] = @intCast(code.len - 4);
    }

    fn widen(code: *Code, from: ir.Width, to: ir.Width) void {
        if (from != to) code.put(if (from == .byte) .movzx_eax_al else .movzx_eax_ax);
    }

    fn checkCarry(code: *Code) void {
        code.put(.{ .jnc_rel8 = 2 });
        code.put(.ud2);
    }
};

pub fn emit(input: ir.Function) Code {
    var code: Code = .{ .bytes = @splat(0), .len = 0, .rel32 = @splat(0) };
    code.put(.push_rbp);
    code.put(.mov_rbp_rsp);
    switch (input.body) {
        .literal => |n| code.put(switch (input.result) {
            .byte => .{ .mov_al = @intCast(n) },
            .word => .{ .mov_ax = @intCast(n) },
            .dword => .{ .mov_eax = n },
        }),
        .pair => |pair| {
            const width = pair.peer();
            code.put(.sub_rsp_16);
            code.callAt(0, pair.args[0]);
            code.widen(pair.widths[0], width);
            code.put(.store_eax_rbp_minus_4);
            code.callAt(1, pair.args[1]);
            code.widen(pair.widths[1], width);
            code.put(.load_ecx_rbp_minus_4);
            code.put(.add_rsp_16);
            code.put(switch (width) {
                .byte => if (pair.op == .add) .add_al_cl else .sub_cl_al,
                .word => if (pair.op == .add) .add_ax_cx else .sub_cx_ax,
                .dword => if (pair.op == .add) .add_eax_ecx else .sub_ecx_eax,
            });
            code.checkCarry();
            if (pair.op == .sub) code.put(.mov_eax_ecx);
            code.widen(width, input.result);
        },
        .runtime => |call| {
            switch (call.source) {
                .parameter => code.put(switch (call.operand) {
                    .byte => .movzx_eax_dil,
                    .word => .movzx_eax_di,
                    .dword => .mov_eax_edi,
                }),
                .call => |arg| code.callAt(0, arg),
            }
            if (call.arithmetic) |a| {
                code.put(switch (call.operand) {
                    .byte => if (a.op == .add) .{ .add_al = @intCast(a.rhs) } else .{ .sub_al = @intCast(a.rhs) },
                    .word => if (a.op == .add) .{ .add_ax = @intCast(a.rhs) } else .{ .sub_ax = @intCast(a.rhs) },
                    .dword => if (a.op == .add) .{ .add_eax = a.rhs } else .{ .sub_eax = a.rhs },
                });
                code.checkCarry();
            }
            code.widen(call.operand, input.result);
        },
    }
    code.put(.pop_rbp);
    code.put(.ret);
    return code;
}
