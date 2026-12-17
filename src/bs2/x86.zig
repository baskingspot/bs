const std = @import("std");
const Allocator = std.mem.Allocator;

const ir = @import("ir");
const x86 = @import("x86_64");

pub const Code = struct {
    bytes: []const u8,
    rel32: []const usize,
};

// Calls, arithmetic and widening replace EAX. Constants can be rematerialized
// and the incoming parameter stays in EDI until the first call.
const Frame = struct {
    values: []const ir.Value,
    slots: []i32,
    size: u32 = 0,
    calls: usize = 0,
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
            .parameter => if (f.calls == 0) return,
            else => if (!arg and f.eax == ref) return,
        }
        try f.reserve(ref);
    }

    fn plan(f: *Frame, input: ir.Function) !void {
        @memset(f.slots, 0);
        if (input.branch) |b| {
            try f.reserve(b.rhs);
            try f.reserve(b.lhs);
            try f.reserve(b.then_ret);
            try f.reserve(input.ret);
        }
        for (f.values, 0..) |v, i| {
            if (input.branch) |b| {
                if (i == b.then_start or i == b.else_start) f.eax = null;
            }
            switch (v.kind) {
                .constant, .parameter => continue,
                .call => |arg| {
                    if (arg) |ref| try f.use(ref, true);
                    f.calls += 1;
                },
                .binary => |b| {
                    if (f.values[b.rhs].kind == .constant) {
                        try f.use(b.lhs, false);
                    } else {
                        // Register subtraction computes ECX - EAX.
                        try f.reserve(b.lhs);
                        try f.use(b.rhs, false);
                    }
                },
                .widen => |ref| try f.use(ref, false),
            }
            f.eax = @intCast(i);
        }
        try f.use(input.ret, false);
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

    fn jumpIfFalse(e: *Emitter, b: ir.Branch) !usize {
        try e.load(b.lhs);
        try e.put(.{ .load_ecx_rbp = e.frame.slots[b.rhs] });
        try e.put(switch (e.frame.values[b.lhs].width) {
            .byte => .cmp_al_cl,
            .word => .cmp_ax_cx,
            .dword => .cmp_eax_ecx,
        });
        const inverse: x86.Condition = switch (b.op) {
            .eq => .ne,
            .neq => .eq,
            .gt => .below_equal,
            .gte => .below,
            .lt => .above_equal,
            .lte => .above,
        };
        try e.put(.{ .jcc_rel32 = .{ .condition = inverse, .displacement = 0 } });
        return e.bytes.items.len;
    }

    fn bind(e: *Emitter, after: usize) !void {
        const distance = std.math.cast(i32, e.bytes.items.len - after) orelse return error.FunctionTooLarge;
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
            .parameter => try e.put(.mov_eax_edi),
            else => {}, // Still in EAX.
        }
    }

    fn binary(e: *Emitter, width: ir.Width, op: ir.Op, lhs: ir.Ref, rhs: ir.Ref) !void {
        const add = op == .add;
        const operand = e.frame.values[rhs].kind;
        if (operand == .constant) {
            try e.load(lhs);
            const n = operand.constant;
            try e.put(switch (width) {
                .byte => if (add) .{ .add_al = @intCast(n) } else .{ .sub_al = @intCast(n) },
                .word => if (add) .{ .add_ax = @intCast(n) } else .{ .sub_ax = @intCast(n) },
                .dword => if (add) .{ .add_eax = n } else .{ .sub_eax = n },
            });
        } else {
            try e.load(rhs);
            try e.put(.{ .load_ecx_rbp = e.frame.slots[lhs] });
            try e.put(switch (width) {
                .byte => if (add) .add_al_cl else .sub_cl_al,
                .word => if (add) .add_ax_cx else .sub_cx_ax,
                .dword => if (add) .add_eax_ecx else .sub_ecx_eax,
            });
        }
        try e.put(.{ .jnc_rel8 = 2 });
        try e.put(.ud2);
        if (!add and operand != .constant) try e.put(.mov_eax_ecx);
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
        // EDI may already be clobbered by the time .parameter appears.
        for (input.values, e.frame.slots) |v, slot| {
            if (slot == 0) continue;
            switch (v.kind) {
                .parameter => try e.put(.mov_eax_edi),
                .constant => |n| try e.put(.{ .mov_eax = n }),
                else => continue,
            }
            try e.put(.{ .store_eax_rbp = slot });
        }
    }

    var calls: usize = 0;
    var to_else: usize = undefined;
    var to_end: usize = undefined;
    for (0..input.values.len + 1) |i| {
        if (input.branch) |b| {
            if (i == b.then_start) to_else = try e.jumpIfFalse(b);
            if (i == b.else_start) {
                try e.load(b.then_ret);
                try e.put(.{ .jmp_rel32 = 0 });
                to_end = e.bytes.items.len;
                try e.bind(to_else);
            }
        }
        if (i == input.values.len) break;
        const v = input.values[i];
        const slot = e.frame.slots[i];
        switch (v.kind) {
            .parameter, .constant => continue,
            .call => |arg| {
                if (arg) |ref| switch (input.values[ref].kind) {
                    .constant => |n| try e.put(.{ .mov_edi = n }),
                    else => if (e.frame.slots[ref] != 0) try e.put(.{ .load_edi_rbp = e.frame.slots[ref] }),
                };
                try e.put(.{ .call_rel32 = 0 });
                rel32[calls] = e.bytes.items.len - 4;
                calls += 1;
            },
            .binary => |b| try e.binary(v.width, b.op, b.lhs, b.rhs),
            .widen => |ref| {
                try e.load(ref);
                try e.put(if (input.values[ref].width == .byte) .movzx_eax_al else .movzx_eax_ax);
            },
        }
        if (slot != 0) try e.put(.{ .store_eax_rbp = slot });
    }
    try e.load(input.ret);
    if (input.branch != null) try e.bind(to_end);
    if (e.frame.size != 0) try e.put(.{ .add_rsp = e.frame.size });
    try e.put(.pop_rbp);
    try e.put(.ret);
    return .{ .bytes = e.bytes.items, .rel32 = rel32 };
}
