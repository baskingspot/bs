const std = @import("std");
const Allocator = std.mem.Allocator;

const ir = @import("ir");
const x86 = @import("x86_64");

pub const Code = struct {
    bytes: []const u8,
    rel32: []const usize,
};

// Calls, arithmetic and widening replace EAX. Constants can be rematerialized
// and incoming parameters stay in their registers until the first call,
// except EDX and ECX which arithmetic and comparisons can overwrite.
const Frame = struct {
    values: []const ir.Value,
    slots: []i32,
    size: u32 = 0,
    calls: usize = 0,
    args_intact: bool = true,
    eax: ?ir.Ref = null,

    fn reserve(f: *Frame, ref: ir.Ref) !void {
        if (f.slots[ref] != 0) return;
        if (f.size >= 0x7fff_fff0) return error.FrameTooLarge;
        f.size += 4;
        f.slots[ref] = -@as(i32, @intCast(f.size));
    }

    fn use(f: *Frame, ref: ir.Ref, arg: bool) !void {
        switch (f.values[ref].kind) {
            .constant => return,
            .parameter => |index| if (!arg and f.args_intact and index != 2 and index != 3) return,
            else => if (!arg and f.eax == ref) return,
        }
        try f.reserve(ref);
    }

    fn plan(f: *Frame, input: ir.Function) !void {
        @memset(f.slots, 0);
        var start: usize = 0;
        for (input.blocks) |block| {
            // Only trust EAX within a block. A use in a successor will
            // reserve a slot at the dominating definition.
            f.eax = null;
            for (f.values[start..block.end], start..) |v, i| {
                switch (v.kind) {
                    .constant, .parameter => continue,
                    .merge => {}, // Both predecessors supply EAX.
                    .loop_param => |loop| {
                        // A later call in the loop precedes even the guard on re-entry.
                        if (i == start and f.args_intact) for (f.values[i..input.blocks[loop.back].end]) |body| {
                            if (body.kind == .call) {
                                f.args_intact = false;
                                break;
                            }
                        };
                        if (input.blocks[loop.entry].exit.enter.len > 1) {
                            try f.reserve(@intCast(i));
                            continue;
                        }
                    },
                    .call => |args| {
                        for (input.arguments[args.start..][0..args.len]) |ref| try f.use(ref, true);
                        f.calls += 1;
                        f.args_intact = false;
                    },
                    .unary => |u| try f.use(u.operand, false),
                    .binary => |b| {
                        if (b.op == .mul or b.op == .mul_wrap or b.op == .mul_sat or b.op == .div or b.op == .mod) {
                            try f.use(b.lhs, false);
                            try f.reserve(b.rhs);
                        } else if (f.values[b.rhs].kind == .constant) {
                            try f.use(b.lhs, false);
                        } else {
                            // Register subtraction computes ECX - EAX.
                            try f.reserve(b.lhs);
                            try f.use(b.rhs, false);
                        }
                    },
                    .widen => |ref| try f.use(ref, false),
                    .narrow => |n| try f.use(n.operand, false),
                }
                f.eax = @intCast(i);
            }
            start = block.end;
            switch (block.exit) {
                .ret => |ref| try f.use(ref, false),
                .jump => |j| try f.use(j.value, false),
                .enter, .repeat => |t| {
                    // Parallel copies can load their sources in any order.
                    if (t.len > 1) f.eax = null;
                    for (input.arguments[t.start..][0..t.len]) |ref| try f.use(ref, false);
                },
                .branch => |b| {
                    try f.use(b.lhs, false);
                    try f.reserve(b.rhs);
                },
            }
        }
        f.size = std.mem.alignForward(u32, f.size, 16);
    }
};

const Emitter = struct {
    arena: Allocator,
    frame: Frame,
    bytes: std.ArrayList(u8) = .empty,

    fn put(e: *Emitter, inst: x86.Instruction) !void {
        try e.bytes.ensureUnusedCapacity(e.arena, 15);
        e.bytes.items.len += try x86.encode(e.bytes.unusedCapacitySlice(), inst);
    }

    fn branch(e: *Emitter, b: ir.Branch, next: usize, patches: []usize) !void {
        try e.load(b.lhs);
        try e.put(.{ .load_ecx_rbp = e.frame.slots[b.rhs] });
        try e.put(switch (e.frame.values[b.lhs].width) {
            .byte => .cmp_al_cl,
            .word => .cmp_ax_cx,
            .dword => .cmp_eax_ecx,
        });
        const invert = b.yes == next;
        const condition: x86.Condition = switch (b.op) {
            .eq => if (invert) .ne else .eq,
            .neq => if (invert) .eq else .ne,
            .gt => if (invert) .below_equal else .above,
            .gte => if (invert) .below else .above_equal,
            .lt => if (invert) .above_equal else .below,
            .lte => if (invert) .above else .below_equal,
        };
        try e.put(.{ .jcc_rel32 = .{ .condition = condition, .displacement = 0 } });
        patches[if (invert) b.no else b.yes] = e.bytes.items.len;
        const other = if (invert) b.yes else b.no;
        patches[other] = try e.jump(other, next);
    }

    fn jump(e: *Emitter, target: ir.Ref, next: usize) !usize {
        if (target == next) return 0;
        try e.put(.{ .jmp_rel32 = 0 });
        return e.bytes.items.len;
    }

    fn bind(e: *Emitter, after: usize, target: usize) !void {
        if (after == 0) return;
        const distance = std.math.cast(i32, @as(i128, target) - after) orelse return error.FunctionTooLarge;
        std.mem.writeInt(i32, e.bytes.items[after - 4 ..][0..4], distance, .little);
    }

    fn load(e: *Emitter, ref: ir.Ref) !void {
        const v = e.frame.values[ref];
        const slot = e.frame.slots[ref];
        if (slot != 0) return e.put(.{ .load_eax_rbp = slot });
        switch (v.kind) {
            .constant => |n| try e.put(switch (v.width) {
                .byte => .{ .mov_al = @intCast(n) },
                .word => .{ .mov_ax = @intCast(n) },
                .dword => .{ .mov_eax = n },
            }),
            .parameter => |index| try e.put(.{ .mov_eax_arg = index }),
            else => {}, // Still in EAX.
        }
    }

    fn loopTransfer(e: *Emitter, first: ir.Ref, refs: []const ir.Ref) !void {
        if (refs.len == 1) return e.load(refs[0]);
        const slots = e.frame.slots[first..][0..refs.len];
        var readers: [ir.max_loop_values]u8 = @splat(0);
        for (refs) |ref| {
            const src = ref -% first;
            if (src < refs.len) readers[src] += 1;
        }

        // Overwrite a slot only after its last reader. Follow each newly
        // freed source until another copy still needs it.
        const done = std.math.maxInt(u8);
        for (0..refs.len) |i| {
            var dst = i;
            while (readers[dst] == 0) {
                readers[dst] = done;
                try e.load(refs[dst]);
                try e.put(.{ .store_eax_rbp = slots[dst] });
                dst = refs[dst] -% first;
                if (dst >= refs.len) break;
                readers[dst] -= 1;
            }
        }

        // Only disjoint cycles remain. Save one value in ECX per cycle.
        for (refs, 0..) |ref, i| {
            if (readers[i] == done or ref == first + i) continue;
            try e.put(.{ .load_ecx_rbp = slots[i] });
            var dst = i;
            while (true) {
                readers[dst] = done;
                const src = refs[dst] - first;
                if (src == i) break;
                try e.put(.{ .load_eax_rbp = slots[src] });
                try e.put(.{ .store_eax_rbp = slots[dst] });
                dst = src;
            }
            try e.put(.mov_eax_ecx);
            try e.put(.{ .store_eax_rbp = slots[dst] });
        }
    }

    fn unary(e: *Emitter, width: ir.Width, op: ir.Unary, operand: ir.Ref) !void {
        try e.load(operand);
        switch (width) {
            .byte => {},
            .word => try e.put(.rol_ax_8),
            .dword => try e.put(.bswap_eax),
        }
        if (op == .byte_swap) return;

        // Swap adjacent groups within each byte. Mask after shifting right
        // so bits from above a narrow value never enter its top byte.
        for ([_]u8{ 1, 2, 4 }, [_]u32{ 0x55555555, 0x33333333, 0x0f0f0f0f }) |shift, mask| {
            try e.put(.mov_ecx_eax);
            try e.put(.{ .shr_ecx = shift });
            try e.put(.{ .and_ecx = mask });
            try e.put(.{ .and_eax = mask });
            try e.put(.{ .shl_eax = shift });
            try e.put(.or_eax_ecx);
        }
    }

    fn binary(e: *Emitter, width: ir.Width, op: ir.Op, lhs: ir.Ref, rhs: ir.Ref) !void {
        const add = op == .add or op == .add_wrap or op == .add_sat;
        const operand = e.frame.values[rhs].kind;
        if (op == .div or op == .mod) {
            try e.load(lhs);
            try e.put(.{ .load_ecx_rbp = e.frame.slots[rhs] });
            // DIV reads all of EDX:EAX and ECX, even for a narrow Zig value.
            if (width != .dword) {
                try e.put(if (width == .byte) .movzx_eax_al else .movzx_eax_ax);
                try e.put(if (width == .byte) .movzx_ecx_cl else .movzx_ecx_cx);
            }
            if (operand != .constant) {
                try e.put(.test_ecx_ecx);
                try e.put(.{ .jnz_rel8 = 2 });
                try e.put(.ud2);
            }
            try e.put(.xor_edx_edx);
            try e.put(.div_ecx);
            if (op == .mod) try e.put(.mov_eax_edx);
        } else if (op == .mul or op == .mul_wrap or op == .mul_sat) {
            try e.load(lhs);
            try e.put(.{ .load_ecx_rbp = e.frame.slots[rhs] });
            try e.put(switch (width) {
                .byte => .mul_cl,
                .word => .mul_cx,
                .dword => .mul_ecx,
            });
        } else if (operand == .constant) {
            try e.load(lhs);
            const n = operand.constant;
            try e.put(switch (op) {
                .bit_and => .{ .and_eax = n },
                .bit_or => .{ .or_eax = n },
                .xor => .{ .xor_eax = n },
                else => switch (width) {
                    .byte => if (add) .{ .add_al = @intCast(n) } else .{ .sub_al = @intCast(n) },
                    .word => if (add) .{ .add_ax = @intCast(n) } else .{ .sub_ax = @intCast(n) },
                    .dword => if (add) .{ .add_eax = n } else .{ .sub_eax = n },
                },
            });
        } else {
            try e.load(rhs);
            try e.put(.{ .load_ecx_rbp = e.frame.slots[lhs] });
            try e.put(switch (op) {
                .bit_and => .and_eax_ecx,
                .bit_or => .or_eax_ecx,
                .xor => .xor_eax_ecx,
                else => switch (width) {
                    .byte => if (add) .add_al_cl else .sub_cl_al,
                    .word => if (add) .add_ax_cx else .sub_cx_ax,
                    .dword => if (add) .add_eax_ecx else .sub_ecx_eax,
                },
            });
        }
        // MOV preserves the borrow flag and puts the result in EAX before saturation.
        if ((op == .sub or op == .sub_wrap or op == .sub_sat) and operand != .constant) try e.put(.mov_eax_ecx);
        switch (op) {
            .add, .sub, .mul => {
                try e.put(.{ .jnc_rel8 = 2 });
                try e.put(.ud2);
            },
            .add_sat, .sub_sat, .mul_sat => {
                // MUL sets carry when the high half of the product is nonzero.
                try e.put(.{ .jnc_rel8 = 5 });
                try e.put(.{ .mov_eax = if (op == .sub_sat) 0 else width.mask() });
            },
            .div, .mod, .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor => {},
        }
    }
};

pub fn emit(arena: Allocator, input: ir.Function) !Code {
    var e: Emitter = .{ .arena = arena, .frame = .{
        .values = input.values,
        .slots = try arena.alloc(i32, input.values.len),
    } };
    try e.frame.plan(input);
    const rel32 = try arena.alloc(usize, e.frame.calls);
    try e.put(.push_rbp);
    try e.put(.mov_rbp_rsp);
    if (e.frame.size != 0) {
        try e.put(.{ .sub_rsp = e.frame.size });
        // Save incoming arguments before any register shuffles or arithmetic.
        for (input.values, e.frame.slots) |v, slot| {
            if (slot == 0) continue;
            switch (v.kind) {
                .parameter => |index| try e.put(.{ .mov_eax_arg = index }),
                .constant => |n| try e.put(.{ .mov_eax = n }),
                else => continue,
            }
            try e.put(.{ .store_eax_rbp = slot });
        }
    }

    var calls: usize = 0;
    // Branches record the jump end at the destination, zero for fallthrough.
    // A merge's predecessors record their outgoing jumps instead, and a
    // loop header records its own offset for the backward jump.
    const patches: []usize = if (input.blocks.len == 1) &.{} else try arena.alloc(usize, input.blocks.len);
    var start: usize = 0;
    for (input.blocks, 0..) |block, index| {
        const here = e.bytes.items.len;
        if (start < block.end and input.values[start].kind == .merge) {
            const m = input.values[start].kind.merge;
            try e.bind(patches[m.yes], here);
            try e.bind(patches[m.no], here);
        } else if (start < block.end and input.values[start].kind == .loop_param) {
            patches[index] = here;
        } else if (index != 0) try e.bind(patches[index], here);
        for (input.values[start..block.end], start..) |v, i| {
            const slot = e.frame.slots[i];
            switch (v.kind) {
                .parameter, .constant => continue,
                .merge => {},
                .loop_param => |loop| if (input.blocks[loop.entry].exit.enter.len > 1) continue,
                .call => |args| {
                    for (input.arguments[args.start..][0..args.len], 0..) |ref, arg| {
                        const reg: u8 = @intCast(arg);
                        switch (input.values[ref].kind) {
                            .constant => |n| try e.put(.{ .mov_arg = .{ .index = reg, .value = n } }),
                            else => try e.put(.{ .load_arg_rbp = .{ .index = reg, .displacement = e.frame.slots[ref] } }),
                        }
                    }
                    try e.put(.{ .call_rel32 = 0 });
                    rel32[calls] = e.bytes.items.len - 4;
                    calls += 1;
                },
                .unary => |u| try e.unary(v.width, u.op, u.operand),
                .binary => |b| try e.binary(v.width, b.op, b.lhs, b.rhs),
                .widen => |ref| {
                    try e.load(ref);
                    try e.put(if (input.values[ref].width == .byte) .movzx_eax_al else .movzx_eax_ax);
                },
                .narrow => |n| {
                    try e.load(n.operand);
                    if (n.checked) {
                        if (input.values[n.operand].width == .word) try e.put(.movzx_eax_ax);
                        try e.put(.{ .cmp_eax = v.width.mask() });
                        try e.put(.{ .jbe_rel8 = 2 });
                        try e.put(.ud2);
                    }
                },
            }
            if (slot != 0) try e.put(.{ .store_eax_rbp = slot });
        }
        start = block.end;
        switch (block.exit) {
            .branch => |b| try e.branch(b, index + 1, patches),
            .jump => |j| {
                try e.load(j.value);
                const from = input.values[j.value].width;
                const to = input.values[input.blocks[j.target - 1].end].width;
                if (from != to) try e.put(if (from == .byte) .movzx_eax_al else .movzx_eax_ax);
                patches[index] = try e.jump(j.target, index + 1);
            },
            .enter, .repeat => |t| {
                try e.loopTransfer(input.blocks[t.target - 1].end, input.arguments[t.start..][0..t.len]);
                if (block.exit == .repeat) try e.bind(try e.jump(t.target, index + 1), patches[t.target]);
            },
            .ret => |ref| {
                try e.load(ref);
                if (e.frame.size != 0) try e.put(.{ .add_rsp = e.frame.size });
                try e.put(.pop_rbp);
                try e.put(.ret);
            },
        }
    }
    return .{ .bytes = e.bytes.items, .rel32 = rel32 };
}
