const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");

const Row = @import("atom").Atom.Row;
const byte_loop = @import("byte_loop");
const constant_joins = @import("constant_joins");
const cursor_window = @import("cursor_window");
const IntegerFacts = @import("integer_facts");
const ir = @import("ir");
const memory = @import("memory");
const copies = @import("parallel_copies");
const reduction = @import("reduction");
const sysv = @import("sysv_amd64");
const x86 = @import("x86_64");

pub const Code = struct {
    bytes: []const u8,
    rows: []const Row,
    undefined_rip: ?usize = null,
    /// Patch sites for direct calls, RIP-relative data and TLS offsets in definition order.
    rel32: []const usize,
};

fn isMultiply(op: ir.Op) bool {
    return op == .mul or op == .mul_high or op == .mul_signed or op == .mul_wrap or op == .mul_sat or op == .mul_sat_signed;
}

fn isAdd(op: ir.Op) bool {
    return op == .add or op == .add_signed or op == .add_wrap or op == .add_sat or op == .add_sat_signed;
}

// A write to ECX zero-extends into RCX. Materialize small factors and
// divisors at the use instead of spilling them in the function prologue.
fn ecxImmediate(v: ir.Value) ?u32 {
    if (v.kind != .constant) return null;
    return std.math.cast(u32, v.kind.constant);
}

fn poisonWidth(count: ir.Value) ?ir.Width {
    if (count.kind != .constant) return null;
    return switch (count.kind.constant) {
        1 => .byte,
        2 => .word,
        4 => .dword,
        8 => .qword,
        else => null,
    };
}

fn argument(cursor: *sysv.Arguments, abi: *const ir.FloatAbi, index: usize) sysv.Location {
    if (abi.x87.isSet(index)) return cursor.stack16();
    if (abi.vectors.isSet(index)) return cursor.vector();
    return cursor.next(abi.args.isSet(index));
}

fn callArgument(cursor: *sysv.Arguments, abi: *const ir.CallAbi, index: usize) sysv.Location {
    if (abi.memory.len != 0 and abi.memory[index] != 0) return cursor.record(abi.memory[index]);
    return argument(cursor, &abi.floats, index);
}

// x86_64 std.lang.StackTrace: index, slice pointer, slice length.
const Trace = struct {
    const index = 0;
    const ptr = 8;
    const len = 16;
    const pcs = 24;
    const capacity = 32;
    const saved = pcs + capacity * 8;
};

// A straight-line loop can test i < min(stop, len) once per trip. On
// failure the original guard distinguishes normal exit from a bad index.
// Both limits must already exist on entry, and nothing may precede the
// check in the body. Single-block bodies cannot nest, so one slot suffices.
fn loopLimit(input: ir.Function, header: usize) ?ir.Ref {
    const guard = input.blocks[header];
    if (guard.exit != .branch) return null;
    const b = guard.exit.branch;
    if (b.signed or b.op != .lt or b.yes != header + 1) return null;
    const body = input.blocks[b.yes];
    if (body.exit != .repeat or body.exit.repeat.target != header or guard.end == body.end) return null;
    const first = input.values[guard.end].kind;
    if (first != .bounds) return null;
    const check = first.bounds;
    const entry = input.blocks[header - 1].end;
    if (check.inclusive or check.index != b.lhs or check.len == b.rhs or check.len >= entry or b.rhs >= entry) return null;
    return check.len;
}

// Local registers never survive a block boundary. A later use forces a
// stack home, in which case the definition must stay.
fn localComparison(input: ir.Function, index: usize, frame: *const Frame) bool {
    if (!frame.local_only) return false;
    for (frame.slots[input.blocks[index - 1].end..input.blocks[index].end]) |slot| {
        // R10 and R11 are block-local here, callee-saved homes are not.
        if (slot != 0 and (Frame.register(slot) orelse return false) != 10 and Frame.register(slot) != 11) return false;
    }
    return true;
}

fn matchPrefix(input: ir.Function, entry: ir.Block, frame: *const Frame) ?byte_loop.Prefix {
    const loop = byte_loop.Prefix.match(input, entry) orelse return null;
    if (loop.repeated) |index| if (!localComparison(input, index, frame)) return null;
    return loop;
}

// Qword ALU instructions sign-extend even unsigned operands.
fn qwordImmediate(v: ir.Value) ?i32 {
    if (v.kind != .constant) return null;
    return std.math.cast(i32, @as(i64, @bitCast(v.kind.constant)));
}

fn compareImmediate(v: ir.Value) ?x86.Instruction {
    if (v.kind != .constant) return null;
    const n = v.kind.constant;
    return switch (v.width) {
        .byte => .{ .cmp_al = @intCast(n) },
        .word => .{ .cmp_ax = @intCast(n) },
        .dword => .{ .cmp_eax = @intCast(n) },
        .qword => .{ .cmp_rax = qwordImmediate(v) orelse return null },
    };
}

// Except for signed zero, each non-NaN float has a unique bit pattern.
// Shifting out the sign tests both zeros without accepting any other value.
fn floatImmediate(v: ir.Value, op: std.math.CompareOperator) ?x86.Instruction {
    if (v.kind != .constant or (op != .eq and op != .neq)) return null;
    const bits = v.kind.constant & (v.width.mask() >> 1);
    const inf: u64 = if (v.width == .dword) 0x7f800000 else 0x7ff0000000000000;
    if (bits > inf) return null;
    if (bits == 0) return if (v.width == .dword) .{ .shl_eax = 1 } else .{ .shl_rax = 1 };
    return compareImmediate(v);
}

// An unspilled result needs no trip through RAX if the next instruction
// can read it from XMM0. Round also reads its input bits in RAX.
fn keepFloat(input: ir.Function, block: ir.Block, i: usize) bool {
    const values = input.values;
    if (values[i].width != .dword and values[i].width != .qword) return false;
    for (values[i + 1 .. block.end]) |next| switch (next.kind) {
        .constant => continue, // Materialized at use, often as the RHS.
        .float_binary => |b| return b.op.libcall(next.width) == null and
            (b.lhs == i or (b.rhs == i and b.op != .min and b.op != .max)),
        .float_compare => |b| return (b.lhs == i or b.rhs == i) and b.lhs != b.rhs and floatImmediate(values[b.rhs], b.op) == null,
        .float_unary => |u| return u.operand == i and u.op != .round,
        .int_from_float => |c| return c.operand == i,
        .float_cast => |ref| return ref == i and next.width != .word,
        .store => |s| return s.value == i and values[i].kind != .load,
        .call => |c| return c.len != 0 and input.arguments[c.start] == i and c.abi.floats.args.isSet(0) and !c.abi.floats.vectors.isSet(0),
        else => return false,
    };
    return switch (block.exit) {
        .ret => |ref| ref == i and input.floats != null and input.floats.?.result,
        else => false,
    };
}

// Adjacent scalar loads can go straight to their final XMM registers.
fn floatPair(values: []const ir.Value, start: usize, i: usize) ?x86.Xmm {
    if (i < start + 2 or values[i - 2].kind != .load or values[i - 1].kind != .load) return null;
    switch (values[i].kind) {
        inline .float_compare, .float_binary => |b, tag| {
            if (b.lhs != i - 2 or b.rhs != i - 1) return null;
            if (tag == .float_compare) return if (b.op == .gt or b.op == .gte) .xmm1 else .xmm0;
            if (values[i].width == .word or b.op.libcall(values[i].width) != null) return null;
            return if (b.op == .min or b.op == .max) .xmm1 else .xmm0;
        },
        else => return null,
    }
}

// The copy rematerializes the destination address after reading its
// source. Keep the source in RAX through a same-line stack allocation.
fn copyDestination(values: []const ir.Value, i: usize, end: usize) bool {
    if (i + 1 >= end) return false;
    const next = values[i + 1];
    return next.kind == .copy_bytes and next.kind.copy_bytes.dst == i and
        (values[i].line == null or next.line == null or next.line == values[i].line);
}

const gp = [_]u4{ 7, 6, 2, 1, 8, 9 };

// Calls, arithmetic and widening replace RAX. Constants can be rematerialized
// and incoming parameters stay in their registers until the first clobber.
// Scalar arithmetic uses RDX, RCX and XMM0/1; packed dwords also use XMM2–4.
const Frame = struct {
    incoming: [ir.max_arguments]sysv.Location = undefined,
    values: []const ir.Value,
    slots: []i32,
    size: u32 = 0,
    trace_base: i32 = 0,
    limit_slot: i32 = 0,
    // Interval ends and weighted accesses, empty in functions without loops.
    homes: []Home = &.{},
    loops: [16]Loop = undefined,
    depth: usize = 0,
    saved_base: i32 = 0,
    saved: u16 = 0,
    relocations: usize = 0,
    args_intact: bool = true,
    variadic: ?sysv.Arguments = null,
    rax: ?ir.Ref = null,
    free: u16 = 0,
    local_only: bool = false,
    first_temp: u4 = 10,
    position: usize = 0,
    temps: [2]Temp = @splat(.{}),

    // R10 and R11 are outside the SysV argument set. At first use, a
    // definition can take a register if it follows the last known read
    // or clobber. A result is written after its own operands are read.
    const Temp = struct {
        owner: ?ir.Ref = null,
        until: usize = 0,
    };

    // Blocks are in source order: control only moves backward through a
    // loop's header. A home is therefore live from its definition to its
    // last access, or to the end of any later loop containing an access.
    const Home = struct {
        end: u32 = 0,
        weight: i32 = 0,
        // A backedge result writing directly to its parameter's slot.
        shares: ?ir.Ref = null,
    };

    const Loop = struct { start: u32, end: u32 };

    // SysV callee-saved registers survive calls. R15 holds the error trace.
    const preserved = [_]u4{ 12, 13, 14, 3 };

    fn touch(f: *Frame, ref: ir.Ref) void {
        if (f.homes.len == 0) return;
        const home = &f.homes[ref];
        home.weight +|= f.scale();
        const end = for (f.loops[0..f.depth]) |loop| {
            if (loop.start > ref) break loop.end;
        } else @as(u32, @intCast(f.position));
        home.end = @max(home.end, end);
    }

    fn scale(f: *const Frame) i32 {
        return @as(i32, 1) << @intCast(@min(3 * f.depth, 18));
    }

    // Scalar SSE operands load straight from memory.
    fn preferMemory(f: *Frame, ref: ir.Ref) void {
        if (f.homes.len != 0) f.homes[ref].weight = std.math.minInt(i32) / 2;
    }

    // Linear scan over the spilled values that loops access. Of overlapping
    // intervals the most often used per definition spanned win a register.
    fn promote(f: *Frame, input: ir.Function, usable: []const u4) !void {
        const Active = struct { ref: ?ir.Ref = null, end: i64 = -1, density: i64 = 0 };
        var active: [preserved.len]Active = @splat(.{});
        var stack: [preserved.len]i32 = undefined;
        for (f.homes, f.values, 0..) |home, v, i| {
            const slot = f.slots[i];
            if (slot >= 0 or register(slot) != null or home.weight < 16 or home.shares != null) continue;
            const first: usize = switch (v.kind) {
                .loop_param => |loop| input.blocks[loop.entry].end,
                // Several values reach a join already stored by either arm.
                .merge => |m| if (input.blocks[m.yes].exit.jump.len > 1) @min(input.blocks[m.yes].end, input.blocks[m.no].end) else i,
                .parameter => |index| if (f.incoming[index] == .gp) 0 else continue,
                .binary, .unary, .shift, .bit_count, .overflow, .load, .copy, .widen, .widen_signed, .narrow, .narrow_signed, .nonnegative, .check_overflow, .check_exact, .data, .call, .int_from_float => i,
                else => continue,
            };
            const span = @as(i64, home.end) - @as(i64, @intCast(first)) + 1;
            const density = @divTrunc(@as(i64, home.weight) << 16, span);
            var best: usize = 0;
            for (active[0..usable.len], 0..) |a, j| {
                if (a.end < first) {
                    best = j;
                    break;
                }
                if (a.density < active[best].density) best = j;
            }
            const a = &active[best];
            if (a.end >= first) {
                if (first != i or a.density >= density) continue;
                f.slots[a.ref.?] = stack[best];
            }
            stack[best] = slot;
            a.* = .{ .ref = @intCast(i), .end = home.end, .density = density };
            f.slots[i] = std.math.minInt(i32) + @as(i32, usable[best]);
        }
        for (f.homes, f.slots) |home, *slot| {
            if (home.shares) |param| slot.* = f.slots[param];
            if (register(slot.*)) |reg| f.saved |= @as(u16, 1) << reg;
        }
        f.saved &= 1 << 3 | 1 << 12 | 1 << 13 | 1 << 14;
        f.size = std.mem.alignForward(u32, f.size, 8) + 8 * @as(u32, @popCount(f.saved));
        if (f.size > 0x7fff_fff0) return error.FrameTooLarge;
        f.saved_base = -@as(i32, @intCast(f.size));
    }

    // Scalar leaves can keep whole-function homes in unused argument
    // registers and in R10 unless a shift or loop helper needs it.
    // R11 always remains available for block-local intervals.
    // Any unknown clobber or operation needing an addressable slot opts out.
    fn available(input: ir.Function) u16 {
        if (input.floats) |abi| if (abi.snapshots().count() != 0) return 0;
        var regs: u16 = (1 << 10) | (1 << 9) | (1 << 8) | (1 << 7) | (1 << 6);
        for (input.values) |v| switch (v.kind) {
            .shift, .bounds => regs &= ~@as(u16, 1 << 10),
            .parameter, .constant, .loop_param, .merge, .binary, .unary, .bit_count, .overflow, .copy, .widen, .widen_signed, .nonnegative, .check_overflow, .check_exact, .narrow, .narrow_signed, .load, .store, .data => {},
            else => return 0,
        };
        return regs;
    }

    // The frame size limit leaves the bottom 16 displacements unused.
    fn register(slot: i32) ?u4 {
        return if (slot < -0x7fff_fff0) @truncate(@as(u32, @bitCast(slot))) else null;
    }

    // For ordinary stack objects the slot names the object itself. Only
    // stricter alignments need a saved, dynamically rounded pointer.
    fn object(f: *const Frame, ref: usize) ?i32 {
        const k = f.values[ref].kind;
        // A scalar copy returns its destination. Give it the same home so
        // later field loads can use RBP without materializing the pointer.
        if (k == .copy_bytes) {
            const r = k.copy_bytes;
            if (r.bytes == 1 or r.bytes == 2 or r.bytes == 4 or r.bytes == 8) {
                const dst = f.values[r.dst].kind;
                if (dst == .alloc and dst.alloc.alignment <= 16) return f.slots[r.dst];
            }
        }
        return if (k == .alloc and k.alloc.alignment <= 16) f.slots[ref] else null;
    }

    // The stack home holding this value itself, not an object's address.
    fn memory(f: *const Frame, ref: ir.Ref) ?x86.memory.Address {
        const slot = f.slots[ref];
        if (slot == 0 or register(slot) != null or f.object(ref) != null) return null;
        return .{ .base = 5, .displacement = slot };
    }

    fn address(f: *const Frame, ref: ir.Ref, offset: i32) ?x86.memory.Address {
        if (f.object(ref)) |d| return .{ .base = 5, .displacement = d + offset };
        if (register(f.slots[ref])) |reg| return .{ .base = reg, .displacement = offset };
        // A slotless GP parameter still lives in its incoming register.
        const k = f.values[ref].kind;
        if (f.slots[ref] == 0 and k == .parameter) switch (f.incoming[k.parameter]) {
            .gp => |index| return .{ .base = gp[index], .displacement = offset },
            else => {},
        };
        return null;
    }

    fn reserve(f: *Frame, ref: ir.Ref) !void {
        f.touch(ref);
        try f.allocate(ref);
    }

    fn allocate(f: *Frame, ref: ir.Ref) !void {
        if (f.slots[ref] != 0) {
            const reg = register(f.slots[ref]) orelse return;
            if (reg < f.first_temp) return;
            const temp = &f.temps[reg - 10];
            if (temp.owner == ref) {
                temp.until = f.position;
                return;
            }
            // A later use crossed a clobber or another definition. Move
            // the whole interval to a permanent register or stack slot.
        } else {
            switch (f.values[ref].kind) {
                .binary, .unary, .load, .widen, .widen_signed, .copy, .call, .narrow, .narrow_signed, .data => {
                    for (&f.temps, 10..) |*temp, reg| {
                        if (reg < f.first_temp or ref < temp.until) continue;
                        temp.* = .{ .owner = ref, .until = f.position };
                        f.slots[ref] = std.math.minInt(i32) + @as(i32, @intCast(reg));
                        return;
                    }
                },
                else => {},
            }
        }
        if (f.free != 0) {
            f.slots[ref] = std.math.minInt(i32) + @as(i32, @ctz(f.free));
            f.free &= f.free - 1;
            return;
        }
        f.size += if (f.values[ref].width == .qword) @as(u32, 8) else 4;
        if (f.size > 0x7fff_fff0) return error.FrameTooLarge;
        f.slots[ref] = -@as(i32, @intCast(f.size));
    }

    fn use(f: *Frame, ref: ir.Ref, arg: bool) !void {
        f.touch(ref);
        switch (f.values[ref].kind) {
            .constant => return,
            .parameter => |index| if (!arg and f.args_intact) switch (f.incoming[index]) {
                .gp => |reg| if (reg != 2 and reg != 3) return,
                .xmm => |reg| if (reg >= 2) return,
                .stack => return,
            },
            else => if (!arg and f.rax == ref) return,
        }
        try f.allocate(ref);
    }

    // Store a backedge result directly over its old loop parameter when
    // neither the remaining arithmetic nor another copy needs the old value.
    fn reuseLoopSlots(f: *Frame, first: ir.Ref, refs: []const ir.Ref, start: usize, end: usize) void {
        next: for (refs, first..) |ref, dst| {
            if (ref < start or f.slots[ref] != 0) continue;
            switch (f.values[ref].kind) {
                .binary, .call, .merge => {},
                else => continue,
            }
            if (std.mem.findScalar(ir.Ref, refs, @intCast(dst)) != null) continue;
            for (f.values[ref + 1 .. end]) |v| switch (v.kind) {
                .constant => {},
                .binary => |b| if (b.lhs == dst or b.rhs == dst) continue :next,
                else => continue :next,
            };
            f.slots[ref] = f.slots[dst];
            if (f.homes.len != 0) f.homes[ref].shares = @intCast(dst);
        }
    }

    fn plan(f: *Frame, input: ir.Function) !void {
        @memset(f.slots, 0);
        f.free = available(input);
        f.local_only = f.free == 0;
        if (f.free & (1 << 10) != 0) f.first_temp = 11;
        var outgoing: usize = 0;
        var incoming: sysv.Arguments = .empty;
        const floats_in = input.floats orelse ir.FloatAbi.empty;
        var observes_registers = false;
        var usable: []const u4 = &preserved;
        @memset(f.homes, .{});
        var start: usize = 0;
        for (input.blocks, 0..) |block, block_index| {
            const facts = IntegerFacts.forBlock(&input, block_index);
            // A direct arm has only one predecessor. CMP leaves a tested
            // call result in RAX on both edges, including the error path.
            // An existing R10/R11 home still needs its cross-block spill:
            // loads prefer that home, and recording the PC clobbers R10.
            f.rax = null;
            if (facts.guard) |b| {
                if (f.slots[b.lhs] == 0 and f.values[b.lhs].kind == .call) f.rax = b.lhs;
            }
            f.temps = @splat(.{ .until = start });
            while (f.depth != 0 and f.loops[f.depth - 1].end <= start) f.depth -= 1;
            for (f.values[start..block.end], start..) |v, i| {
                f.position = i;
                switch (v.kind) {
                    .parameter, .constant, .alloc, .binary, .unary, .bit_count, .overflow, .copy, .widen, .widen_signed, .nonnegative, .check_overflow, .check_exact, .narrow, .narrow_signed, .load, .store, .data, .bounds, .call => {},
                    else => f.temps = @splat(.{ .until = i }),
                }
                switch (v.kind) {
                    .constant => continue,
                    .va_start, .va_copy => {
                        if (v.kind == .va_start) {
                            f.variadic = incoming;
                            f.size = sysv.save_size;
                        } else try f.use(v.kind.va_copy, false);
                        f.size = std.mem.alignForward(u32, f.size, 8) + @sizeOf(std.lang.VaListX86_64);
                        try f.reserve(@intCast(i));
                    },
                    .va_arg, .va_arg_float => |cursor| try f.use(cursor, false),
                    .error_trace, .trace_save => {},
                    .trace_restore => |ref| try f.use(ref, false),
                    .trace_push => |ref| {
                        try f.use(ref, false);
                        // Recording a PC preserves the status, not the push's zero result.
                        if (f.rax != ref) f.rax = null;
                        continue;
                    },
                    .return_address => {
                        // CALL saved RIP just above the prologue's saved RBP.
                        f.slots[i] = 8;
                        continue;
                    },
                    .parameter => |index| {
                        // Stack arguments already have stable homes above saved RBP and RIP.
                        const loc = argument(&incoming, &floats_in, index);
                        f.incoming[index] = loc;
                        if (floats_in.snapshots().isSet(index)) {
                            // The IR reads a pointer. Only register values need a local copy.
                            if (loc == .xmm) f.size += 16;
                            try f.reserve(index);
                        } else if (loc == .stack) {
                            f.slots[i] = @intCast(16 + 8 * loc.stack);
                        } else if (f.free != 0 and loc == .gp and loc.gp != 2 and loc.gp != 3) {
                            // Parameters precede every reservation. Keep the incoming home.
                            const reg = gp[loc.gp];
                            f.free &= ~(@as(u16, 1) << reg);
                            f.slots[i] = std.math.minInt(i32) + @as(i32, reg);
                        }
                        continue;
                    },
                    .merge => |m| if (input.blocks[m.yes].exit.jump.len > 1) {
                        try f.reserve(@intCast(i));
                        continue;
                    },
                    .overflow => {}, // The preceding binary supplies flags.
                    .loop_param => |loop| {
                        // A later call in the loop precedes even the guard on re-entry.
                        if (i == start and f.args_intact) for (f.values[i..input.blocks[loop.back].end]) |body| {
                            if (body.kind == .call or body.kind == .divmod or body.kind == .extended_binary or body.kind == .extended_unary or body.kind == .extended_mul_add or body.kind == .extended_cast or body.kind == .extended_widen or body.kind == .extended_narrow or body.kind == .word_math or body.kind == .mul_add or body.kind == .syscall or body.kind == .poison or body.kind == .copy_bytes or body.kind == .binary_dwords or
                                body.kind == .cast_vector or body.kind == .float_chunk or body.kind == .register_stores or
                                (body.kind == .float_unary and body.kind.float_unary.op.libcall(body.width) != null) or
                                (body.kind == .float_binary and body.kind.float_binary.op.libcall(body.width) != null))
                            {
                                f.args_intact = false;
                                break;
                            }
                        };
                        if (f.homes.len != 0) f.homes[i] = .{ .end = input.blocks[loop.back].end, .weight = f.scale() };
                        if (input.blocks[loop.entry].exit.enter.len > 1) {
                            try f.reserve(@intCast(i));
                            continue;
                        }
                    },
                    .alloc => |a| {
                        // Align full vector copies to RBP's 16-byte boundary.
                        // For stricter alignment reserve the worst-case adjustment.
                        const alignment = if (a.size >= 16) 16 else @min(a.alignment, 16);
                        const end = std.mem.alignForward(u64, @as(u64, f.size) + a.size, alignment);
                        const bottom = end + (a.alignment -| 16);
                        if (bottom > 0x7fff_fff0) return error.FrameTooLarge;
                        f.size = @intCast(bottom);
                        if (a.alignment <= 16) {
                            f.slots[i] = -@as(i32, @intCast(bottom));
                            if (copyDestination(f.values, i, block.end)) continue;
                        } else try f.reserve(@intCast(i));
                    },
                    .pause, .breakpoint, .frame_address, .thread_pointer, .xcr0 => {},
                    .data, .tls_address => f.relocations += 1,
                    .load => |l| try f.use(l.ptr, false),
                    .atomic_load => |ptr| try f.use(ptr, false),
                    .poison => |r| if (poisonWidth(f.values[r.bytes]) != null) {
                        try f.use(r.dst, false);
                    } else {
                        try f.reserve(r.dst);
                        try f.reserve(r.bytes);
                        f.args_intact = false; // REP STOSB advances RDI.
                    },
                    .copy_bytes => |r| {
                        try f.reserve(r.dst);
                        try f.use(r.src, false);
                        if (f.object(i)) |d| {
                            f.slots[i] = d;
                            f.rax = null;
                            continue;
                        }
                        f.args_intact = false; // REP MOVSB advances both RDI and RSI.
                    },
                    .comptime_branch, .comptime_quota, .comptime_move, .comptime_snapshot, .comptime_concat, .comptime_field => return error.UnsupportedExecution,
                    .abs_vector => |r| try f.use(r.ptr, false),
                    inline .binary_dwords, .cast_vector, .float_chunk => |r, tag| {
                        // XMM2 through XMM4 can hold incoming arguments.
                        if (floats_in.args.count() > 2) f.args_intact = false;
                        f.rax = null;
                        const count = if (tag == .cast_vector) r.op.lanes() else if (tag == .float_chunk) ir.PackedFloat.lanes(v.width) else 8;
                        const inputs = if (tag == .float_chunk and !r.op.unary()) count * 2 else count;
                        for (input.arguments[r.start..][0..inputs]) |ref| try f.use(ref, false);
                        if (tag == .binary_dwords) {
                            try f.reserve(r.dst);
                        } else {
                            // A single XMM store defines every lane's scalar home.
                            f.size += 16;
                            if (f.size > 0x7fff_fff0) return error.FrameTooLarge;
                            const stride: usize = if (v.width == .qword) 8 else 4;
                            for (0..count) |j| f.slots[i + j] = -@as(i32, @intCast(f.size - j * stride));
                        }
                    },
                    .packed_lane => continue,
                    inline .snapshot_bytes, .store_widened_bytes => |r| {
                        try f.use(r.src, false);
                        try f.reserve(r.dst);
                    },
                    inline .store, .atomic_store, .atomic_rmw, .cmpxchg => |s, tag| {
                        try f.use(s.value, false);
                        if (tag != .store or f.rax != s.ptr) try f.reserve(s.ptr) else f.touch(s.ptr);
                        if (tag == .cmpxchg) try f.use(s.expected, true);
                    },
                    .bounds => |b| {
                        try f.use(b.index, false);
                        if (facts.bounds(i)) {
                            // Either emit nothing or reload the same index for a used result.
                            if (f.rax != b.index) f.rax = null;
                            continue;
                        }
                        try f.reserve(b.len);
                        f.rax = null;
                        continue;
                    },
                    .cpuid => |refs| {
                        usable = preserved[0..3]; // CPUID writes RBX.
                        try f.use(refs[0], false);
                        try f.reserve(refs[1]);
                        for (0..4) |j| try f.reserve(@intCast(i + j));
                    },
                    .register_stores => |stores| {
                        observes_registers = true;
                        try f.reserve(stores.ptr);
                        f.args_intact = false;
                    },
                    .client_request => |request| {
                        try f.use(request.default, false);
                        try f.reserve(request.ptr);
                    },
                    inline .call, .syscall => |args, tag| {
                        if (tag == .call) {
                            if (args.abi.memory.len == 0 and args.abi.floats.snapshots().count() == 0) {
                                outgoing = @max(outgoing, sysv.stackSlots(args.len, @intCast(args.abi.floats.args.count())));
                            } else {
                                var cursor: sysv.Arguments = .empty;
                                for (0..args.len) |index| _ = callArgument(&cursor, args.abi, index);
                                outgoing = @max(outgoing, cursor.stack);
                            }
                            if (args.target) |ref| {
                                try f.use(ref, true);
                            } else f.relocations += 1;
                        }
                        // GP transfers write their destinations in order. Only a
                        // large immediate goes through RAX before the call.
                        var direct = tag == .call and args.abi.memory.len == 0 and args.abi.floats.args.count() == 0 and args.abi.floats.snapshots().count() == 0;
                        for (input.arguments[args.start..][0..args.len], 0..) |ref, arg| {
                            if (direct and arg < gp.len) {
                                const kind = f.values[ref].kind;
                                if (kind == .constant and kind.constant > std.math.maxInt(u32)) direct = false;
                                if (f.slots[ref] == 0 and f.rax == ref) continue;
                                if (kind == .parameter and f.incoming[ref] == .gp and f.incoming[ref].gp >= arg) {
                                    try f.use(ref, false);
                                    continue;
                                }
                            }
                            try f.use(ref, true);
                        }
                        if (tag == .call) {
                            f.temps = @splat(.{ .until = i });
                            if (args.abi.extended_result) |result| try f.use(result.ptr, true);
                        }
                        f.args_intact = false;
                    },
                    inline .divmod, .mul_add, .word_math, .extended_binary, .extended_unary, .extended_mul_add, .extended_cast, .extended_widen, .extended_narrow => |payload, tag| {
                        const args = if (tag == .divmod or tag == .mul_add) payload else payload.args;
                        for (args) |ref| try f.use(ref, true);
                        f.relocations += 1;
                        f.args_intact = false;
                    },
                    .pair_high => {},
                    .unary => |u| try f.use(u.operand, false),
                    .float_unary => |u| {
                        try f.use(u.operand, false);
                        if (u.op.libcall(v.width) != null) {
                            f.relocations += 1;
                            f.args_intact = false;
                        }
                    },
                    inline .float_from_int, .int_from_float => |c| try f.use(c.operand, false),
                    .bit_count => |c| try f.use(c.operand, false),
                    .shift => |s| {
                        try f.use(s.operand, false);
                        if (f.values[s.count].kind != .constant) try f.reserve(s.count);
                    },
                    .binary => |b| {
                        if ((isMultiply(b.op) and f.rax != b.rhs) or b.op.unsignedDivision() or b.op.signedDivision()) {
                            try f.use(b.lhs, false);
                            if (ecxImmediate(f.values[b.rhs]) == null) try f.reserve(b.rhs);
                        } else if (f.values[b.rhs].kind == .constant) {
                            try f.use(b.lhs, false);
                        } else if (v.width == .qword and isAdd(b.op) and f.rax == b.lhs) {
                            // Keep the live addend in RAX. Only the other needs a home.
                            try f.reserve(b.rhs);
                        } else {
                            // Register subtraction computes RCX - RAX.
                            try f.reserve(b.lhs);
                            try f.use(b.rhs, false);
                        }
                    },
                    inline .reduce_mask, .scan_mask => |r| try f.use(r.mask, false),
                    inline .float_binary, .float_compare, .eq_bytes, .and_bytes => |b, tag| {
                        if (floatPair(f.values, start, i) != null) {
                            f.rax = @intCast(i);
                            continue;
                        }
                        if (tag == .float_binary and b.op.libcall(v.width) != null) {
                            f.relocations += 1;
                            f.args_intact = false;
                        }
                        const vector = tag == .eq_bytes or tag == .and_bytes;
                        if (!vector and f.rax == b.rhs and b.lhs != b.rhs and v.width != .word and
                            (tag == .float_compare or (b.op.libcall(v.width) == null and b.op != .min and b.op != .max)))
                        {
                            // The emitter moves a live rhs aside before loading lhs.
                            try f.use(b.lhs, false);
                            f.preferMemory(b.lhs);
                            f.rax = @intCast(i);
                            continue;
                        }
                        try f.use(if (vector) b.lhs.ref else b.lhs, false);
                        f.rax = null; // Loading lhs can overwrite a live rhs.
                        try f.use(if (vector) b.rhs.ref else b.rhs, false);
                        if (!vector) {
                            f.preferMemory(b.lhs);
                            f.preferMemory(b.rhs);
                        }
                        if (tag == .and_bytes) try f.reserve(b.dst);
                    },
                    .copy, .widen, .widen_signed, .nonnegative, .check_overflow, .check_exact, .float_cast => |ref| try f.use(ref, false),
                    .narrow_signed => |n| try f.use(n.operand, false),
                    .narrow => |n| try f.use(n.operand, false),
                }
                f.rax = @intCast(i);
            }
            f.position = block.end;
            switch (block.exit) {
                .trap => {},
                .ret => |ref| try f.use(ref, false),
                .jump => |j| if (j.len == 1) {
                    try f.use(j.value, false);
                } else {
                    f.rax = null;
                    for (input.arguments[j.value..][0..j.len]) |ref| try f.use(ref, false);
                },
                .enter, .repeat => |t| {
                    if (block.exit == .enter and loopLimit(input, t.target) != null) {
                        // The minimum on entry and the exit check both read stop in RCX.
                        try f.reserve(input.blocks[t.target].exit.branch.rhs);
                        if (f.limit_slot == 0) {
                            f.size += 8;
                            if (f.size > 0x7fff_fff0) return error.FrameTooLarge;
                            f.limit_slot = -@as(i32, @intCast(f.size));
                        }
                    }
                    // Parallel copies can load their sources in any order.
                    const refs = input.arguments[t.start..][0..t.len];
                    if (block.exit == .repeat and t.len > 1) f.reuseLoopSlots(input.blocks[t.target - 1].end, refs, start, block.end);
                    if (t.len > 1) f.rax = null;
                    for (refs) |ref| try f.use(ref, false);
                    if (block.exit == .enter) {
                        if (f.depth == f.loops.len) f.homes = &.{} else {
                            const loop = f.values[block.end].kind.loop_param;
                            f.loops[f.depth] = .{ .start = block.end, .end = input.blocks[loop.back].end };
                            f.depth += 1;
                        }
                    }
                },
                .branch => |b| {
                    try f.use(b.lhs, false);
                    if (f.rax != b.rhs and compareImmediate(f.values[b.rhs]) == null) try f.reserve(b.rhs);
                },
            }
            start = block.end;
        }
        if (f.homes.len != 0 and !observes_registers) try f.promote(input, usable);
        if (input.trace == .owner) {
            f.size = std.mem.alignForward(u32, f.size, 8) + Trace.saved + 8;
            if (f.size > 0x7fff_fff0) return error.FrameTooLarge;
            f.trace_base = -@as(i32, @intCast(f.size));
        }
        // All calls share the bottom of the frame. Padding goes above the arguments.
        if (f.size + outgoing * 8 > 0x7fff_fff0) return error.FrameTooLarge;
        f.size += @intCast(outgoing * 8);
        f.size = std.mem.alignForward(u32, f.size, 16);
    }
};

const Emitter = struct {
    arena: Allocator,
    frame: Frame,
    bytes: std.ArrayList(u8) = .empty,
    rows: std.ArrayList(Row) = .empty,
    traps: std.ArrayList(Row) = .empty,
    // Zero is before the prologue, so no reload can match it.
    spill_end: usize = 0,
    spilled: ir.Ref = undefined,
    // XMM0 holds this value while no instruction follows.
    float_end: usize = 0,
    float: ir.Ref = undefined,

    // Successful checks fall through. Save the branch end and the line
    // an inline UD2 would inherit, before record installs this value's row.
    fn trapIf(e: *Emitter, condition: x86.Condition, line: ?u32) !void {
        try e.put(.{ .jcc_rel32 = .{ .condition = condition, .displacement = 0 } });
        try e.traps.append(e.arena, .{
            .offset = e.bytes.items.len,
            .line_delta = line orelse if (e.rows.getLastOrNull()) |row| row.line_delta else 0,
        });
    }

    fn record(e: *Emitter, offset: usize, line: u32) !void {
        if (offset == e.bytes.items.len) return;
        try e.rowAt(offset, line);
    }

    // A removed check still supplies the line for synthetic instructions
    // that follow it. An explicit line at that same PC takes precedence.
    fn rowAt(e: *Emitter, offset: usize, line: u32) !void {
        if (e.rows.getLastOrNull()) |row| {
            if (row.offset == offset) _ = e.rows.pop();
        }
        const previous = if (e.rows.getLastOrNull()) |row| row.line_delta else 0;
        if (line != previous) try e.rows.append(e.arena, .{ .offset = offset, .line_delta = line });
    }

    fn put(e: *Emitter, inst: x86.Instruction) !void {
        try e.bytes.ensureUnusedCapacity(e.arena, 15);
        e.bytes.items.len += try x86.encode(e.bytes.unusedCapacitySlice(), inst);
    }

    fn explicit(e: *Emitter, op: ir.Naked.Op) !void {
        try e.bytes.ensureUnusedCapacity(e.arena, 15);
        e.bytes.items.len += try x86.naked.encode(e.bytes.unusedCapacitySlice()[0..15], op);
    }

    fn preserve(e: *Emitter, comptime op: std.meta.Tag(ir.Naked.Op)) !void {
        var regs = e.frame.saved;
        var slot = e.frame.saved_base;
        while (regs != 0) : (regs &= regs - 1) {
            try e.explicit(@unionInit(ir.Naked.Op, @tagName(op), .{ .reg = @as(u4, @intCast(@ctz(regs))), .address = .{ .base = 5, .displacement = slot } }));
            slot += 8;
        }
    }

    fn memory(e: *Emitter, inst: x86.memory.Instruction) !void {
        try e.bytes.ensureUnusedCapacity(e.arena, 15);
        e.bytes.items.len += try x86.memory.encode(e.bytes.unusedCapacitySlice(), inst);
    }

    // RAX holds this value until the next instruction.
    fn keepRax(e: *Emitter, ref: ir.Ref) void {
        e.spill_end = e.bytes.items.len;
        e.spilled = ref;
    }

    fn keepXmm(e: *Emitter, ref: ir.Ref) void {
        e.float_end = e.bytes.items.len;
        e.float = ref;
    }

    fn inXmm(e: *const Emitter, ref: ir.Ref) bool {
        return e.float_end == e.bytes.items.len and e.float == ref;
    }

    const Live = union(enum) { none, lhs, flags, predicate: x86.Condition };

    fn compare(e: *Emitter, b: ir.Branch, invert: bool, live: Live) !x86.Condition {
        if (live == .flags) return branchCondition(b, invert);
        if (live == .predicate) {
            // The low bit of an x86 condition selects its complement.
            const flip = invert != (b.op == .eq);
            return @fromBackingInt(@backingInt(live.predicate) ^ @as(u8, @intFromBool(flip)));
        }
        if (compareImmediate(e.frame.values[b.rhs])) |inst| {
            if (live != .lhs) try e.load(b.lhs);
            try e.put(inst);
        } else if (e.frame.values[b.lhs].width == .qword and e.frame.slots[b.rhs] != 0) {
            try e.load(b.lhs);
            try e.aluHome(.cmp, b.rhs);
        } else {
            // A slotless rhs is still in RAX. Save it before loading lhs.
            if (e.frame.slots[b.rhs] == 0) try e.put(.mov_rcx_rax) else try e.loadRcx(b.rhs);
            try e.load(b.lhs);
            try e.put(switch (e.frame.values[b.lhs].width) {
                .byte => .cmp_al_cl,
                .word => .cmp_ax_cx,
                .dword => .cmp_eax_ecx,
                .qword => .cmp_rax_rcx,
            });
        }
        return branchCondition(b, invert);
    }

    fn branchCondition(b: ir.Branch, invert: bool) x86.Condition {
        const op = if (invert) IntegerFacts.inverse(b.op) else b.op;
        return switch (op) {
            .eq => .eq,
            .neq => .ne,
            .gt => if (b.signed) .greater else .above,
            .gte => if (b.signed) .greater_equal else .above_equal,
            .lt => if (b.signed) .less else .below,
            .lte => if (b.signed) .less_equal else .below_equal,
        };
    }

    fn branch(e: *Emitter, b: ir.Branch, next: usize, patches: []usize, live: Live) !void {
        const invert = b.yes == next;
        const condition = try e.compare(b, invert, live);
        try e.put(.{ .jcc_rel32 = .{ .condition = condition, .displacement = 0 } });
        e.link(&patches[if (invert) b.no else b.yes], e.bytes.items.len);
        const other = if (invert) b.yes else b.no;
        e.link(&patches[other], try e.jump(other, next));
    }

    // Unbound jumps to one block form a list through their displacements.
    fn link(e: *Emitter, head: *usize, after: usize) void {
        if (after == 0) return;
        std.mem.writeInt(u32, e.bytes.items[after - 4 ..][0..4], @intCast(head.*), .little);
        head.* = after;
    }

    fn bindAll(e: *Emitter, head: usize, target: usize) !void {
        var after = head;
        while (after != 0) {
            const rest = std.mem.readInt(u32, e.bytes.items[after - 4 ..][0..4], .little);
            try e.bind(after, target);
            after = rest;
        }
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

    fn tracePush(e: *Emitter, ref: ir.Ref) !void {
        try e.load(ref);
        // Ignore dirty ABI padding without disturbing the return register.
        try e.put(switch (e.frame.values[ref].width) {
            .byte => .{ .cmp_al = 0 },
            .word => .{ .cmp_ax = 0 },
            .dword => .test_eax_eax,
            .qword => .{ .cmp_rax = 0 },
        });
        try e.put(.{ .je_rel8 = 0 });
        const success = e.bytes.items.len;
        // Count omitted frames too, but only store PCs inside the slice.
        try e.put(.{ .load_rcx_r15 = Trace.index });
        try e.put(.{ .inc_qword_r15 = Trace.index });
        try e.put(.{ .cmp_rcx_m64_r15 = Trace.len });
        try e.put(.{ .jnc_rel8 = 0 });
        const full = e.bytes.items.len;
        try e.explicit(.{ .lea_rip = 10 });
        try e.explicit(.{ .loadq = .{ .reg = 2, .address = .{ .base = 15, .displacement = Trace.ptr } } });
        try e.put(.store_r10_rdx_rcx8);
        e.bytes.items[success - 1] = @intCast(e.bytes.items.len - success);
        e.bytes.items[full - 1] = @intCast(e.bytes.items.len - full);
    }

    fn aluHome(e: *Emitter, op: x86.memory.AccumulatorOp, ref: ir.Ref) !void {
        // An object's home names its address, not a spilled pointer.
        if (e.frame.object(ref)) |_| {
            try e.loadRcx(ref);
            return e.put(if (op == .add) .add_rax_rcx else .cmp_rax_rcx);
        }
        const slot = e.frame.slots[ref];
        assert(slot != 0);
        try e.memory(.{ .alu_rax = .{ .op = op, .src = if (Frame.register(slot)) |r| .{ .reg = r } else .{ .rbp = slot } } });
    }

    fn loadRcx(e: *Emitter, ref: usize) !void {
        if (ecxImmediate(e.frame.values[ref])) |n| return e.put(.{ .mov_arg = .{ .index = 3, .value = n } });
        if (e.frame.object(ref)) |d| return e.memory(.{ .lea_reg_rbp = .{ .reg = 1, .displacement = d } });
        const slot = e.frame.slots[ref];
        if (Frame.register(slot)) |reg| return e.move(ref, reg, 1);
        try e.put(if (e.frame.values[ref].width == .qword) .{ .load_rcx_rbp = slot } else .{ .load_ecx_rbp = slot });
    }

    fn move(e: *Emitter, ref: usize, src: u4, dst: u4) !void {
        try e.explicit(if (e.frame.values[ref].width == .qword)
            .{ .movq = .{ .src = src, .dst = dst } }
        else
            .{ .movl_reg = .{ .src = src, .dst = dst } });
    }

    fn store(e: *Emitter, ref: usize) !void {
        const slot = e.frame.slots[ref];
        if (Frame.register(slot)) |reg| return e.move(ref, 0, reg);
        try e.put(if (e.frame.values[ref].width == .qword) .{ .store_rax_rbp = slot } else .{ .store_eax_rbp = slot });
    }

    fn load(e: *Emitter, ref: ir.Ref) !void {
        const v = e.frame.values[ref];
        const slot = e.frame.slots[ref];
        // A spill leaves RAX intact. Match the end PC so even a scratch
        // instruction between the spill and reload invalidates forwarding.
        if (e.spill_end == e.bytes.items.len and e.spilled == ref) {
            if (v.width != .qword) try e.put(.mov_eax_eax);
            return;
        }
        if (e.inXmm(ref)) return e.fromXmm(v.width, .xmm0);
        if (e.frame.object(ref)) |d| return e.memory(.{ .lea_rax_rbp = d });
        if (Frame.register(slot)) |reg| return e.move(ref, reg, 0);
        if (slot != 0) return e.put(if (v.width == .qword) .{ .load_rax_rbp = slot } else .{ .load_eax_rbp = slot });
        try e.materialize(v);
    }

    fn materialize(e: *Emitter, v: ir.Value) !void {
        switch (v.kind) {
            .constant => |n| try e.put(switch (v.width) {
                .byte => .{ .mov_al = @intCast(n) },
                .word => .{ .mov_ax = @intCast(n) },
                .dword => .{ .mov_eax = @intCast(n) },
                .qword => .{ .mov_rax = n },
            }),
            .parameter => |index| switch (e.frame.incoming[index]) {
                .gp => |reg| try e.put(if (v.width == .qword) .{ .mov_rax_arg = reg } else .{ .mov_eax_arg = reg }),
                .xmm => |reg| try e.fromXmm(v.width, @fromBackingInt(reg)),
                .stack => unreachable,
            },
            else => {}, // Still in RAX.
        }
    }

    fn signExtend(e: *Emitter, from: ir.Width) !void {
        try e.put(switch (from) {
            .byte => .movsx_rax_al,
            .word => .movsx_rax_ax,
            .dword => .movsxd_rax_eax,
            .qword => unreachable,
        });
    }

    fn loadVector(e: *Emitter, width: ir.Width, reg: x86.Xmm) !void {
        try e.put(if (width == .byte) .{ .movq_xmm_m64_rax = reg } else .{ .movdqu_xmm_m128_rax = reg });
    }

    fn lockedCompareExchange(e: *Emitter, width: ir.Width) !void {
        try e.put(switch (width) {
            .byte => .lock_cmpxchg_dl_rcx,
            .word => .lock_cmpxchg_dx_rcx,
            .dword => .lock_cmpxchg_edx_rcx,
            .qword => .lock_cmpxchg_rdx_rcx,
        });
    }

    fn commitOrRetry(e: *Emitter, width: ir.Width, retry: usize) !void {
        try e.lockedCompareExchange(width);
        try e.put(.{ .jnz_rel8 = -@as(i8, @intCast(e.bytes.items.len + 2 - retry)) });
    }

    fn loadAddress(e: *Emitter, ptr: ir.Ref, offset: i32) !x86.memory.Address {
        if (e.frame.address(ptr, offset)) |address| return address;
        try e.load(ptr);
        return .{ .base = 0, .displacement = offset };
    }

    fn loadAt(e: *Emitter, width: ir.Width, ptr: ir.Ref, offset: i32) !void {
        try e.loadScalar(width, try e.loadAddress(ptr, offset));
    }

    fn loadScalar(e: *Emitter, width: ir.Width, address: x86.memory.Address) !void {
        try e.memory(switch (width) {
            .byte => .{ .movzx_eax_byte = address },
            .word => .{ .movzx_eax_word = address },
            .dword => .{ .load_eax = address },
            .qword => .{ .load_rax = address },
        });
    }

    fn storeScalar(e: *Emitter, width: ir.Width, address: x86.memory.Address) !void {
        try e.memory(switch (width) {
            .byte => .{ .store_al = address },
            .word => .{ .store_ax = address },
            .dword => .{ .store_eax = address },
            .qword => .{ .store_rax = address },
        });
    }

    fn packedOp(e: *Emitter, op: x86.Packed, dst: x86.Xmm, src: x86.Xmm) !void {
        try e.put(.{ .packed_rr = .{ .op = op, .dst = dst, .src = src } });
    }

    fn packDwords(e: *Emitter, dst: x86.Xmm, lanes: *const [4]ir.Ref) !void {
        try e.load(lanes[0]);
        try e.toXmm(.dword, dst);
        if (std.mem.allEqual(ir.Ref, lanes, lanes[0])) return e.put(.{ .pshufd = .{ .dst = dst, .src = dst, .mask = 0 } });
        try e.load(lanes[1]);
        try e.toXmm(.dword, .xmm2);
        try e.packedOp(.punpckldq, dst, .xmm2);
        try e.load(lanes[2]);
        try e.toXmm(.dword, .xmm2);
        try e.load(lanes[3]);
        try e.toXmm(.dword, .xmm3);
        try e.packedOp(.punpckldq, .xmm2, .xmm3);
        try e.packedOp(.punpcklqdq, dst, .xmm2);
    }

    fn packFloats(e: *Emitter, width: ir.Width, dst: x86.Xmm, lanes: []const ir.Ref, live: ?usize) !void {
        if (e.frame.values[lanes[0]].kind == .float_chunk) {
            for (lanes[0..ir.PackedFloat.lanes(width)], 0..) |lane, j| {
                if (lane != lanes[0] + j) break;
            } else {
                if (live == lanes[0]) return;
                try e.memory(.{ .lea_rax_rbp = e.frame.slots[lanes[0]] });
                return e.loadVector(.word, dst);
            }
        }
        if (width != .qword) {
            var bits: [4]u64 = undefined;
            for (lanes[0..4], &bits) |lane, *word| {
                const k = e.frame.values[lane].kind;
                if (k != .constant) return e.packDwords(dst, lanes[0..4]);
                word.* = k.constant;
            }
            try e.put(.{ .mov_rax = bits[0] | bits[1] << 32 });
            try e.toXmm(.qword, dst);
            if (bits[0] == bits[2] and bits[1] == bits[3]) return e.packedOp(.punpcklqdq, dst, dst);
            try e.put(.{ .mov_rax = bits[2] | bits[3] << 32 });
            try e.toXmm(.qword, .xmm2);
            return e.packedOp(.punpcklqdq, dst, .xmm2);
        }
        try e.load(lanes[0]);
        try e.toXmm(.qword, dst);
        try e.load(lanes[1]);
        try e.toXmm(.qword, .xmm2);
        try e.packedOp(.punpcklqdq, dst, .xmm2);
    }

    fn floatChunk(e: *Emitter, width: ir.Width, op: ir.PackedFloat, lanes: []const ir.Ref, live: ?usize) !void {
        try e.packFloats(width, .xmm0, lanes, live);
        if (op.unary()) {
            const signs: u64 = switch (width) {
                .word => 0x0000800000008000,
                .dword => 0x8000000080000000,
                .qword => 0x8000000000000000,
                .byte => unreachable,
            };
            try e.put(.{ .mov_rax = if (op == .abs) ~signs else signs });
            try e.toXmm(.qword, .xmm1);
            try e.packedOp(.punpcklqdq, .xmm1, .xmm1);
            return e.packedOp(if (op == .abs) .pand else .pxor, .xmm0, .xmm1);
        }
        try e.packFloats(width, .xmm1, lanes[ir.PackedFloat.lanes(width)..], null);
        try e.put(.{ .packed_float_xmm0_xmm1 = .{ .double = width == .qword, .op = switch (op) {
            .add => .add,
            .sub => .sub,
            .mul => .mul,
            else => unreachable,
        } } });
    }

    fn splatSingle(e: *Emitter, dst: x86.Xmm, x: f32) !void {
        try e.put(.{ .mov_eax = @bitCast(x) });
        try e.toXmm(.dword, dst);
        try e.put(.{ .pshufd = .{ .dst = dst, .src = dst, .mask = 0 } });
    }

    fn castVector(e: *Emitter, op: ir.VectorCast, lanes: []const ir.Ref) !void {
        if (lanes.len == 2) {
            try e.load(lanes[0]);
            try e.toXmm(op.input(), .xmm0);
            try e.load(lanes[1]);
            try e.toXmm(op.input(), .xmm1);
            try e.packedOp(if (op == .widen) .punpckldq else .punpcklqdq, .xmm0, .xmm1);
            return e.put(if (op == .widen) .cvtps2pd_xmm0 else .cvtpd2ps_xmm0);
        }
        // A preceding conversion already spilled its result in lane order.
        if (e.frame.values[lanes[0]].kind == .cast_vector and e.frame.values[lanes[0]].kind.cast_vector.op.lanes() == 4 and
            lanes[1] == lanes[0] + 1 and lanes[2] == lanes[0] + 2 and lanes[3] == lanes[0] + 3)
        {
            try e.memory(.{ .lea_rax_rbp = e.frame.slots[lanes[0]] });
            try e.loadVector(.word, .xmm0);
        } else try e.packDwords(.xmm0, lanes[0..4]);
        if (op == .from_i32) return e.put(.{ .cvtdq2ps = .xmm0 });
        if (op == .from_u32) {
            // Both halves convert exactly. Only the final addition rounds.
            try e.packedOp(.movdqa, .xmm1, .xmm0);
            try e.put(.{ .psrld_16 = .xmm1 });
            try e.packedOp(.pcmpeqd, .xmm2, .xmm2);
            try e.put(.{ .psrld_16 = .xmm2 });
            try e.packedOp(.pand, .xmm0, .xmm2);
            try e.put(.{ .cvtdq2ps = .xmm0 });
            try e.put(.{ .cvtdq2ps = .xmm1 });
            try e.splatSingle(.xmm2, 0x1p16);
            try e.put(.mulps_xmm1_xmm2);
            return e.put(.{ .packed_float_xmm0_xmm1 = .{ .double = false, .op = .add } });
        }

        // Test all lanes before truncating. The next f32 below -2^31 is
        // already out of range, while unsigned accepts fractions above -1.
        const signed = op == .to_i32;
        try e.packedOp(.movdqa, .xmm1, .xmm0);
        try e.splatSingle(.xmm2, if (signed) -0x1p31 else -1);
        try e.put(.{ .cmpps = .{ .dst = .xmm1, .src = .xmm2, .predicate = if (signed) .lt else .lte } });
        try e.splatSingle(.xmm2, if (signed) 0x1p31 else 0x1p32);
        try e.put(.{ .cmpps = .{ .dst = .xmm2, .src = .xmm0, .predicate = .lte } });
        try e.packedOp(.por, .xmm1, .xmm2);
        try e.put(.{ .movmskps_eax = .xmm1 });
        try e.put(.test_eax_eax);
        try e.put(.{ .je_rel8 = 2 });
        try e.put(.ud2);
        if (signed) return e.put(.cvttps2dq_xmm0);

        // Subtract 2^31 exactly in upper-half lanes and restore bit 31.
        // Zig 0.17.1 x86 Debug maps unordered vector lanes to maxInt(u32).
        try e.packedOp(.movdqa, .xmm3, .xmm0);
        try e.put(.{ .cmpps = .{ .dst = .xmm3, .src = .xmm0, .predicate = .unordered } });
        try e.splatSingle(.xmm1, 0x1p31);
        try e.packedOp(.movdqa, .xmm2, .xmm1);
        try e.put(.{ .cmpps = .{ .dst = .xmm1, .src = .xmm0, .predicate = .lte } });
        try e.packedOp(.pand, .xmm2, .xmm1);
        try e.put(.{ .pslld_31 = .xmm1 });
        try e.put(.subps_xmm0_xmm2);
        try e.put(.cvttps2dq_xmm0);
        try e.packedOp(.por, .xmm0, .xmm1);
        try e.packedOp(.por, .xmm0, .xmm3);
    }

    // SSE2 multiplies even lanes to full qwords. Collect the low halves
    // in source order and, for checked products, compare all high halves.
    fn multiplyDwords(e: *Emitter, op: ir.Op) !void {
        try e.put(.{ .pshufd = .{ .dst = .xmm2, .src = .xmm0, .mask = 0xf5 } });
        try e.put(.{ .pshufd = .{ .dst = .xmm3, .src = .xmm1, .mask = 0xf5 } });
        try e.packedOp(.pmuludq, .xmm2, .xmm3);
        try e.packedOp(.movdqa, .xmm3, .xmm0);
        try e.packedOp(.pmuludq, .xmm3, .xmm1);
        if (op != .mul_wrap) {
            try e.packedOp(.movdqa, .xmm4, .xmm3);
            try e.put(.{ .shufps = .{ .dst = .xmm4, .src = .xmm2, .mask = 0xdd } });
            try e.put(.{ .pshufd = .{ .dst = .xmm4, .src = .xmm4, .mask = 0xd8 } });
        }
        try e.put(.{ .shufps = .{ .dst = .xmm3, .src = .xmm2, .mask = 0x88 } });
        if (op == .mul_signed) {
            // Each negative factor contributes -2^32 times the other factor.
            try e.packedOp(.movdqa, .xmm2, .xmm0);
            try e.put(.{ .psrad_31 = .xmm2 });
            try e.packedOp(.pand, .xmm2, .xmm1);
            try e.packedOp(.psubd, .xmm4, .xmm2);
            try e.put(.{ .psrad_31 = .xmm1 });
            try e.packedOp(.pand, .xmm1, .xmm0);
            try e.packedOp(.psubd, .xmm4, .xmm1);
        }
        try e.put(.{ .pshufd = .{ .dst = .xmm0, .src = .xmm3, .mask = 0xd8 } });
        if (op == .mul_wrap) return;
        if (op == .mul_signed) {
            try e.packedOp(.movdqa, .xmm1, .xmm0);
            try e.put(.{ .psrad_31 = .xmm1 });
        } else try e.packedOp(.pxor, .xmm1, .xmm1);
        try e.packedOp(.pcmpeqd, .xmm4, .xmm1);
        try e.put(.{ .movmskps_eax = .xmm4 });
        try e.put(.{ .cmp_eax = 15 });
        try e.put(.{ .je_rel8 = 2 });
        try e.put(.ud2);
    }

    fn binaryDwords(e: *Emitter, op: ir.Op) !void {
        if (isMultiply(op)) return e.multiplyDwords(op);
        const add = op == .add or op == .add_signed or op == .add_wrap;
        const wrap = op == .add_wrap or op == .sub_wrap;
        if (!wrap) try e.packedOp(.movdqa, .xmm2, .xmm0);
        try e.packedOp(if (add) .paddd else .psubd, .xmm0, .xmm1);
        if (wrap) return;
        if (op == .add_signed or op == .sub_signed) {
            // Overflow flips the left sign when input signs agree for
            // addition or differ for subtraction. Only sign bits matter.
            try e.packedOp(.pxor, .xmm1, if (add) .xmm0 else .xmm2);
            try e.packedOp(.pxor, .xmm2, .xmm0);
            try e.packedOp(.pand, .xmm2, .xmm1);
            try e.put(.{ .movmskps_eax = .xmm2 });
        } else {
            // Bias for a signed comparison: carry iff lhs > sum, borrow iff difference > lhs.
            try e.packedOp(.pcmpeqd, .xmm1, .xmm1);
            try e.put(.{ .pslld_31 = .xmm1 });
            try e.packedOp(.pxor, .xmm2, .xmm1);
            try e.packedOp(.pxor, .xmm1, .xmm0);
            const mask: x86.Xmm = if (add) .xmm2 else .xmm1;
            try e.packedOp(.pcmpgtd, mask, if (add) .xmm1 else .xmm2);
            try e.put(.{ .movmskps_eax = mask });
        }
        try e.put(.test_eax_eax);
        try e.put(.{ .je_rel8 = 2 });
        try e.put(.ud2);
    }

    fn widen(e: *Emitter, from: ir.Width) !void {
        try e.put(switch (from) {
            .byte => .movzx_eax_al,
            .word => .movzx_eax_ax,
            .dword => .mov_eax_eax,
            .qword => unreachable,
        });
    }

    // Clang passes narrow integers extended to 32 bits. Incoming values
    // can have dirty padding (notably Zig's stack arguments and results).
    fn extendAbi(e: *Emitter, width: ir.Width, signed: bool) !void {
        if (width == .byte or width == .word) {
            if (signed) try e.signExtend(width) else try e.widen(width);
        }
    }

    fn splatByte(e: *Emitter, width: ir.Width, reg: x86.Xmm) !void {
        try e.put(.{ .movd_xmm_eax = reg });
        // Baseline x86_64 has SSE2, not SSSE3's pshufb.
        try e.put(.{ .punpcklbw_self = reg });
        try e.put(.{ .pshuflw_zero = reg });
        if (width == .word) try e.put(.{ .pshufd = .{ .dst = reg, .src = reg, .mask = 0 } });
    }

    fn byteScan(e: *Emitter, b: ir.Branch, scan: byte_loop.Scan) !void {
        // Keep the original checked loop for short tails, address wrap
        // and page crossings. A hit may stop before the next page.
        const top = e.bytes.items.len;
        try e.load(b.rhs);
        try e.put(.mov_rcx_rax);
        try e.load(b.lhs);
        try e.put(.sub_rcx_rax);
        try e.put(.{ .jcc_rel32 = .{ .condition = .below, .displacement = 0 } });
        const past = e.bytes.items.len;
        try e.put(.{ .cmp_rcx = 16 });
        try e.put(.{ .jcc_rel32 = .{ .condition = .below, .displacement = 0 } });
        const tail = e.bytes.items.len;
        try e.load(scan.base);
        try e.aluHome(.add, b.lhs);
        try e.put(.{ .jcc_rel32 = .{ .condition = .below, .displacement = 0 } });
        const wrap = e.bytes.items.len;
        try e.put(.mov_rcx_rax);
        try e.put(.{ .and_eax = 4095 });
        try e.put(.{ .cmp_eax = 4096 - 16 });
        try e.put(.{ .jcc_rel32 = .{ .condition = .above, .displacement = 0 } });
        const edge = e.bytes.items.len;
        try e.load(scan.needle);
        try e.splatByte(.word, .xmm1);
        try e.memory(.{ .load_xmm0_rcx = .{ .offset = 0, .size = .sixteen } });
        try e.put(.pcmpeqb_xmm0_xmm1);
        try e.put(.pmovmskb_eax_xmm0);
        // Bit 16 advances a full vector on a miss. Resume scalar code
        // at the first hit so it sees the original byte and index.
        try e.put(.{ .or_eax = 1 << 16 });
        try e.put(.bsf_rcx_rax);
        try e.load(b.lhs);
        try e.put(.add_rax_rcx);
        try e.store(b.lhs);
        try e.put(.{ .cmp_rcx = 16 });
        try e.put(.{ .jcc_rel32 = .{ .condition = .eq, .displacement = 0 } });
        try e.bind(e.bytes.items.len, top);
        for ([_]usize{ past, tail, wrap, edge }) |after| try e.bind(after, e.bytes.items.len);
    }

    fn prefixOperand(e: *Emitter, ref: ir.Ref, indirect: bool) !void {
        if (!indirect) return e.load(ref);
        const l = e.frame.values[ref].kind.load;
        try e.loadAt(.qword, l.ptr, @intCast(l.offset));
    }

    fn prefix(e: *Emitter, loop: byte_loop.Prefix) !void {
        // Do not touch the other slice descriptor on a zero-trip loop.
        try e.load(loop.len);
        try e.put(.{ .cmp_rax = 0 });
        try e.put(.{ .jcc_rel32 = .{ .condition = .eq, .displacement = 0 } });
        const empty = e.bytes.items.len;
        try e.move(loop.len, 0, 2);
        try e.prefixOperand(loop.limit, loop.indirect);
        try e.put(.cmp_rax_rdx);
        try e.put(.cmovb_rdx_rax);

        // Cap the common length in RDX at both page ends. This proves
        // address additions fit and never faults on a page past a mismatch.
        for ([_]ir.Ref{ loop.lhs, loop.rhs }, 0..) |ref, side| {
            try e.prefixOperand(ref, side == 1 and loop.indirect);
            // The bounds check excludes R10 from whole-function homes.
            if (side == 1) try e.put(.mov_r10_rax);
            try e.put(.{ .xor_eax = 4095 });
            try e.put(.{ .and_eax = 4095 });
            try e.put(.inc_rax);
            try e.put(.cmp_rax_rdx);
            try e.put(.cmovb_rdx_rax);
        }
        try e.put(.mov_rax_rdx);
        try e.put(.{ .cmp_rax = 16 });
        try e.put(.{ .jcc_rel32 = .{ .condition = .below, .displacement = 0 } });
        const tail = e.bytes.items.len;
        try e.put(.xor_edx_edx);
        try e.put(.{ .add_rax = -16 });
        try e.put(.mov_rcx_rax);

        // RDX is the cursor, RCX the last legal vector start. A mismatch
        // returns to the original loop at its first unequal byte.
        const top = e.bytes.items.len;
        try e.load(loop.lhs);
        try e.put(.movups_xmm0_rax_rdx);
        try e.put(.movups_xmm1_r10_rdx);
        try e.put(.pcmpeqb_xmm0_xmm1);
        try e.put(.pmovmskb_eax_xmm0);
        try e.put(.{ .xor_eax = 0xffff });
        try e.put(.{ .jcc_rel32 = .{ .condition = .ne, .displacement = 0 } });
        const mismatch = e.bytes.items.len;
        // Overlap the last vector with bytes already known equal.
        try e.put(.mov_rax_rdx);
        try e.put(.cmp_rax_rcx);
        try e.put(.{ .jcc_rel32 = .{ .condition = .eq, .displacement = 0 } });
        const last = e.bytes.items.len;
        try e.put(.{ .add_rax = 16 });
        try e.move(loop.len, 0, 2);
        try e.put(.mov_rax_rcx);
        try e.put(.cmp_rax_rdx);
        try e.put(.cmovb_rdx_rax);
        try e.put(.{ .jmp_rel32 = 0 });
        try e.bind(e.bytes.items.len, top);
        try e.bind(last, e.bytes.items.len);
        try e.put(.{ .add_rax = 16 });
        try e.put(.{ .jmp_rel32 = 0 });
        const done = e.bytes.items.len;
        try e.bind(mismatch, done);
        try e.put(.bsf_rcx_rax);
        try e.put(.mov_rax_rdx);
        try e.put(.add_rax_rcx);
        try e.put(.{ .jmp_rel32 = 0 });
        const found = e.bytes.items.len;

        // Below one vector, keep both bases and the page-bounded limit
        // in registers. R11 is block-local. Resume the checked loop at
        // the first mismatch or the limit, including a short right slice.
        try e.bind(tail, found);
        try e.load(loop.lhs);
        try e.put(.mov_rcx_rax);
        try e.put(.{ .mov_eax = 0 });
        try e.put(.cmp_rax_rdx);
        try e.put(.{ .jcc_rel32 = .{ .condition = .eq, .displacement = 0 } });
        const scalar = e.bytes.items.len;
        try e.put(.movzx_r11d_rcx_rax);
        try e.put(.cmp_r11b_r10_rax);
        try e.put(.{ .jcc_rel32 = .{ .condition = .ne, .displacement = 0 } });
        const different = e.bytes.items.len;
        try e.put(.inc_rax);
        try e.put(.cmp_rax_rdx);
        try e.put(.{ .jcc_rel32 = .{ .condition = .below, .displacement = 0 } });
        try e.bind(e.bytes.items.len, scalar);
        for ([_]usize{ empty, done, found, scalar, different }) |after| try e.bind(after, e.bytes.items.len);
    }

    fn byteLoop(e: *Emitter, loop: byte_loop.Loop) !void {
        const guard = loop.guard();
        var slow: [3]usize = undefined;
        for ([_]ir.Ref{ loop.src, loop.dst }, 0..) |ref, i| {
            try e.load(ref);
            try e.put(.{ .cmp_rax = @intCast(@as(i64, @bitCast(guard.last_base))) });
            try e.put(.{ .jcc_rel32 = .{ .condition = .above, .displacement = 0 } });
            slow[i] = e.bytes.items.len;
            if (i == 0) try e.put(.mov_rcx_rax);
        }
        try e.put(.sub_rcx_rax);
        if (guard.same) try e.put(.{ .je_rel8 = 0 });
        const differ = e.bytes.items.len;
        try e.put(.mov_rax_rcx);
        try e.put(.{ .add_rax = @intCast(guard.bias) });
        try e.put(.{ .cmp_rax = @intCast(guard.apart) });
        try e.put(.{ .jcc_rel32 = .{ .condition = .below, .displacement = 0 } });
        slow[2] = e.bytes.items.len;
        if (guard.same) e.bytes.items[differ - 1] = @intCast(slow[2] - differ);

        try e.load(loop.src);
        try e.put(.mov_rcx_rax);
        try e.load(loop.dst);
        const n: i32 = loop.bytes;
        var offset: i32 = 0;
        while (offset < n) {
            const left = n - offset;
            const c: x86.memory.Chunk = .{ .offset = offset, .size = if (left >= 16) .sixteen else if (left >= 8) .eight else .four };
            try e.memory(.{ .load_xmm0_rcx = c });
            if (loop.swap) try e.memory(.{ .load_xmm1_rax = c });
            try e.memory(.{ .store_rax_xmm0 = c });
            if (loop.swap) try e.memory(.{ .store_rcx_xmm1 = c });
            offset += @backingInt(c.size);
        }
        // Enter the ordinary header with the final counter or with zero.
        try e.put(.{ .mov_eax = loop.bytes });
        try e.put(.{ .jmp_rel32 = 0 });
        const done = e.bytes.items.len;
        for (slow) |after| try e.bind(after, done);
        try e.put(.{ .mov_eax = 0 });
        try e.bind(done, e.bytes.items.len);
    }

    fn loopTransfer(e: *Emitter, first: ir.Ref, refs: []const ir.Ref) !void {
        if (refs.len == 1) return e.load(refs[0]);
        var buffer: copies.Buffer = undefined;
        for (copies.schedule(first, refs, &buffer)) |step| switch (step) {
            .save => |i| try e.loadRcx(first + i),
            .copy => |dst| {
                const to = e.frame.slots[first + dst];
                const from = e.frame.slots[refs[dst]];
                if (from == to) continue;
                if (Frame.register(from)) |src| if (Frame.register(to)) |reg| {
                    try e.move(first + dst, src, reg);
                    continue;
                };
                try e.load(refs[dst]);
                try e.store(first + dst);
            },
            .restore => |dst| {
                const width = e.frame.values[first + dst].width;
                try e.put(if (width == .qword) .mov_rax_rcx else .mov_eax_ecx);
                try e.store(first + dst);
            },
        };
    }

    fn clearPadding(e: *Emitter, bits: u8) !void {
        if (bits < 32) return e.put(.{ .and_eax = @intCast(ir.lowMask(bits)) });
        // AND r64 sign-extends its immediate, so use shifts for u33...u63.
        try e.put(.{ .shl_rax = 64 - bits });
        try e.put(.{ .shr_rax = 64 - bits });
    }

    fn bitCount(e: *Emitter, c: ir.BitCount) !void {
        try e.load(c.operand);
        const width = e.frame.values[c.operand].width;
        if (c.bits < @backingInt(width)) {
            try e.clearPadding(c.bits);
        } else if (width != .qword) try e.widen(width);
        if (c.op == .pop_count) return e.put(.popcnt_rax_rax);

        // A highest set bit of -1 gives exactly bits zeros.
        try e.bitScan(c.op == .clz, if (c.op == .clz) 0xffffffff else c.bits);
        if (c.op == .clz) {
            try e.put(.neg_eax);
            try e.put(.{ .add_eax = c.bits - 1 });
        }
    }

    fn bitScan(e: *Emitter, reverse: bool, empty: u32) !void {
        // BSF/BSR leave the destination undefined for zero. Keep the fallback in EAX.
        try e.put(if (reverse) .bsr_rcx_rax else .bsf_rcx_rax);
        try e.put(.{ .mov_eax = empty });
        try e.put(.cmovnz_eax_ecx);
    }

    fn unary(e: *Emitter, width: ir.Width, op: ir.Unary, operand: ir.Ref) !void {
        try e.load(operand);
        switch (width) {
            .byte => {},
            .word => try e.put(.rol_ax_8),
            .dword => try e.put(.bswap_eax),
            .qword => try e.put(.bswap_rax),
        }
        if (op == .byte_swap) return;

        // Swap adjacent groups within each byte. Mask after shifting right
        // so bits from above a narrow value never enter its top byte.
        for ([_]u8{ 1, 2, 4 }, [_]u32{ 0x55555555, 0x33333333, 0x0f0f0f0f }) |shift, mask| {
            if (width == .qword) {
                try e.put(.mov_rcx_rax);
                try e.put(.{ .shr_rcx = shift });
                try e.put(.{ .mov_rdx = @as(u64, mask) << 32 | mask });
                try e.put(.and_rcx_rdx);
                try e.put(.and_rax_rdx);
                try e.put(.{ .shl_rax = shift });
                try e.put(.or_rax_rcx);
                continue;
            }
            try e.put(.mov_ecx_eax);
            try e.put(.{ .shr_ecx = shift });
            try e.put(.{ .and_ecx = mask });
            try e.put(.{ .and_eax = mask });
            try e.put(.{ .shl_eax = shift });
            try e.put(.or_eax_ecx);
        }
    }

    fn emitShift(e: *Emitter, width: ir.Width, op: ir.Shift, operand: ir.Ref, count: ir.Ref) !void {
        try e.load(operand);
        const rhs = e.frame.values[count];
        const immediate: ?u8 = if (rhs.kind == .constant) @intCast(@min(rhs.kind.constant, @backingInt(width))) else null;
        if (immediate == 0) return;
        const checked = op != .left and op != .right and op != .right_signed;
        const signed = op == .right_signed or op == .right_exact_signed or op == .left_exact_signed or op == .left_sat_signed;
        const right = op == .right or op == .right_signed or op == .right_exact or op == .right_exact_signed;
        // Compare the original and reversed shift at full width, ignoring dirty padding.
        if (width != .qword) {
            if (signed) try e.signExtend(width) else if (checked or (right and width != .dword)) try e.widen(width);
        }
        if (checked) try e.put(.{ .mov_arg_rax = 2 }); // RDX
        if (immediate == null) {
            try e.loadRcx(count);
            if (op.saturating()) {
                // x86 masks CL. Force an oversized shift to round-trip only zero.
                if (rhs.width == .byte) try e.put(.movzx_ecx_cl);
                if (rhs.width == .word) try e.put(.movzx_ecx_cx);
                try e.put(.{ .cmp_rcx = @backingInt(width) - 1 });
                try e.put(.{ .jbe_rel8 = 5 });
                try e.put(.{ .mov_eax = 0 });
            } else {
                try e.put(.{ .cmp_cl = @backingInt(width) - 1 });
                try e.put(.{ .jbe_rel8 = 2 });
                try e.put(.ud2);
            }
        }
        if (immediate == @backingInt(width)) {
            try e.put(.{ .mov_eax = 0 });
        } else {
            try e.shiftRax(right, signed, width == .qword, immediate);
            if (!checked) return;
            if (!right and width != .qword) {
                if (signed) try e.signExtend(width) else try e.widen(width);
            }
            try e.put(.mov_r10_rax);
            try e.shiftRax(!right, signed, true, immediate);
        }
        try e.put(.cmp_rax_rdx);
        if (immediate != @backingInt(width)) try e.put(.mov_rax_r10);
        try e.put(.{ .je_rel8 = 0 });
        const after = e.bytes.items.len;
        if (!op.saturating()) {
            try e.put(.ud2);
        } else if (signed) {
            try e.put(.mov_rax_rdx);
            try e.put(.{ .sar_rax = 63 });
            try e.put(.mov_rcx_rax);
            try e.put(.{ .mov_rax = width.mask() / 2 });
            try e.put(.xor_rax_rcx);
        } else try e.put(.{ .mov_rax = width.mask() });
        e.bytes.items[after - 1] = @intCast(e.bytes.items.len - after);
    }

    fn shiftRax(e: *Emitter, right: bool, signed: bool, wide: bool, immediate: ?u8) !void {
        if (immediate) |n| {
            if (!right) return e.put(if (wide) .{ .shl_rax = n } else .{ .shl_eax = n });
            if (signed) return e.put(.{ .sar_rax = n });
            return e.put(if (wide) .{ .shr_rax = n } else .{ .shr_eax = n });
        }
        if (!right) return e.put(if (wide) .shl_rax_cl else .shl_eax_cl);
        if (signed) return e.put(.sar_rax_cl);
        try e.put(if (wide) .shr_rax_cl else .shr_eax_cl);
    }

    fn requireExact(e: *Emitter) !void {
        try e.put(.test_rdx_rdx);
        try e.put(.{ .je_rel8 = 2 });
        try e.put(.ud2);
    }

    fn signedDivision(e: *Emitter, width: ir.Width, bits: u6, op: ir.Op, lhs: ir.Ref, rhs: ir.Ref) !void {
        try e.load(lhs);
        try e.loadRcx(rhs);
        if (width != .qword) {
            try e.signExtend(width);
            try e.put(switch (width) {
                .byte => .movsx_rcx_cl,
                .word => .movsx_rcx_cx,
                .dword => .movsxd_rcx_ecx,
                .qword => unreachable,
            });
        }
        const divisor = e.frame.values[rhs].kind;
        if (divisor != .constant) {
            try e.put(.test_rcx_rcx);
            try e.put(.{ .jnz_rel8 = 2 });
            try e.put(.ud2);
        }
        // Widened IDIV would miss narrow quotient overflow, and qword IDIV
        // would raise SIGFPE instead of the usual Debug trap.
        if (divisor != .constant or divisor.constant == width.mask()) {
            if (divisor != .constant) {
                try e.put(.cmp_rcx_neg_one);
                try e.put(.{ .jnz_rel8 = 17 });
            }
            const mask = if (bits == 0) width.mask() else ir.lowMask(bits);
            try e.put(.{ .mov_rdx = ~(mask >> 1) });
            try e.put(.cmp_rax_rdx);
            try e.put(.{ .jnz_rel8 = 2 });
            try e.put(.ud2);
        }
        try e.put(.cqo);
        try e.put(.idiv_rcx);
        if (op == .div_exact_signed) return e.requireExact();
        if (op == .rem_signed or op == .mod_signed) try e.put(.mov_rax_rdx);
        const ceiling = op == .div_ceil_signed;
        if (ceiling or op == .div_floor_signed or op == .mod_signed) {
            // IDIV's nonzero remainder has the dividend's sign. Equal signs
            // need rounding up for ceil, opposite signs down for floor and mod.
            try e.put(.test_rdx_rdx);
            try e.put(.{ .je_rel8 = 8 });
            try e.put(.xor_rdx_rcx);
            try e.put(if (ceiling) .{ .js_rel8 = 3 } else .{ .jns_rel8 = 3 });
            try e.put(if (ceiling) .inc_rax else if (op == .mod_signed) .add_rax_rcx else .dec_rax);
        }
    }

    fn fromXmm(e: *Emitter, width: ir.Width, reg: x86.Xmm) !void {
        try e.put(if (width == .qword) .{ .movq_rax_xmm = reg } else .{ .movd_eax_xmm = reg });
    }

    fn toXmm(e: *Emitter, width: ir.Width, reg: x86.Xmm) !void {
        try e.put(if (width == .qword) .{ .movq_xmm_rax = reg } else .{ .movd_xmm_eax = reg });
    }

    fn widenHalf(e: *Emitter, to: ir.Width) !void {
        const wide = to == .qword;
        const bias: u32 = if (wide) 1023 else 127;
        try e.put(.mov_rcx_rax);
        try e.put(.{ .and_ecx = 0x8000 });
        try e.put(.{ .and_eax = 0x7fff });
        try e.put(.{ .cmp_eax = 0x400 });
        try e.put(.{ .jcc_rel32 = .{ .condition = .below, .displacement = 0 } });
        const subnormal = e.bytes.items.len;
        // Rebase the exponent before shifting the fraction into place. All
        // ones maps to all ones without quieting a signaling NaN.
        try e.put(.{ .cmp_eax = 0x7c00 });
        try e.put(.{ .jcc_rel32 = .{ .condition = .below, .displacement = 0 } });
        const normal = e.bytes.items.len;
        try e.put(.{ .add_eax = (bias - 15) << 10 });
        try e.bind(normal, e.bytes.items.len);
        try e.put(.{ .add_eax = (bias - 15) << 10 });
        try e.put(.{ .shl_rax = if (wide) 42 else 13 });
        try e.put(.{ .jmp_rel32 = 0 });
        const sign = e.bytes.items.len;
        try e.bind(subnormal, e.bytes.items.len);
        // One ulp at 0.5f is exactly the binary16 subnormal step, 2^-24.
        try e.put(.{ .or_eax = 0x3f000000 });
        try e.toXmm(.dword, .xmm0);
        try e.put(.{ .mov_eax = 0x3f000000 });
        try e.toXmm(.dword, .xmm1);
        try e.put(.{ .scalar_xmm0_xmm1 = .{ .size = .single, .op = .sub } });
        if (wide) try e.put(.cvtss2sd_xmm0_xmm0);
        try e.fromXmm(to, .xmm0);
        try e.bind(sign, e.bytes.items.len);
        try e.put(.{ .shl_rcx = if (wide) 48 else 16 });
        try e.put(.or_rax_rcx);
    }

    fn halfBinary(e: *Emitter, op: ir.FloatOp, lhs: ir.Ref, rhs: ir.Ref) !void {
        // Zig's software helpers propagate the first NaN (sub negates rhs),
        // but synthesize positive NaN on invalid operations, unlike SSE.
        var nan: [2]usize = undefined;
        for ([_]ir.Ref{ lhs, rhs }, 0..) |ref, i| {
            try e.load(ref);
            try e.widen(.word);
            if (i == 1 and op == .sub) try e.put(.{ .xor_eax = 0x8000 });
            try e.put(.mov_ecx_eax);
            try e.put(.{ .and_eax = 0x7fff });
            try e.put(.{ .cmp_eax = 0x7c00 });
            try e.put(.mov_eax_ecx);
            try e.put(.{ .jcc_rel32 = .{ .condition = .above, .displacement = 0 } });
            nan[i] = e.bytes.items.len;
            try e.widenHalf(.dword);
            if (i == 0) try e.put(.mov_r10_rax);
        }
        try e.toXmm(.dword, .xmm1);
        try e.put(.mov_rax_r10);
        try e.toXmm(.dword, .xmm0);
        try e.put(.{ .scalar_xmm0_xmm1 = .{ .size = .single, .op = switch (op) {
            .add, .sub => .add,
            .mul => .mul,
            .div => .div,
            .min, .max, .rem, .mod => unreachable,
        } } });
        try e.fromXmm(.dword, .xmm0);
        try e.narrowHalf(.dword);
        try e.put(.{ .cmp_eax = 0xfe00 });
        try e.put(.{ .jcc_rel32 = .{ .condition = .ne, .displacement = 0 } });
        const done = e.bytes.items.len;
        try e.put(.{ .mov_eax = 0x7e00 });
        for (nan) |after| try e.bind(after, e.bytes.items.len);
        try e.put(.{ .or_eax = 0x200 });
        try e.bind(done, e.bytes.items.len);
    }

    fn narrowHalf(e: *Emitter, from: ir.Width) !void {
        // f32 extends exactly. Never pass f64 through f32 on the way down.
        if (from == .dword) {
            try e.toXmm(.dword, .xmm0);
            try e.put(.cvtss2sd_xmm0_xmm0);
            try e.fromXmm(.qword, .xmm0);
        }
        try e.put(.mov_r10_rax);
        try e.put(.{ .mov_rdx = 0x7fffffffffffffff });
        try e.put(.and_rax_rdx);
        try e.put(.{ .mov_rdx = @bitCast(@as(f64, 65520)) });
        try e.put(.cmp_rax_rdx);
        try e.put(.{ .jcc_rel32 = .{ .condition = .above_equal, .displacement = 0 } });
        const overflow = e.bytes.items.len;
        try e.put(.{ .mov_rdx = @bitCast(@as(f64, 0x1p-14)) });
        try e.put(.cmp_rax_rdx);
        try e.put(.{ .jcc_rel32 = .{ .condition = .below, .displacement = 0 } });
        const subnormal = e.bytes.items.len;
        // Discard 42 bits. Add half a step minus one, plus the retained
        // low bit so that only odd ties round up. Carry may raise the exponent.
        try e.put(.mov_rcx_rax);
        try e.put(.{ .shr_rcx = 42 });
        try e.put(.{ .and_ecx = 1 });
        try e.put(.add_rax_rcx);
        try e.put(.mov_rcx_rax);
        try e.put(.{ .mov_rax = (1 << 41) - 1 });
        try e.put(.add_rax_rcx);
        try e.put(.{ .shr_rax = 42 });
        try e.put(.{ .sub_eax = (1023 - 15) << 10 });
        try e.put(.{ .jmp_rel32 = 0 });
        const normal_done = e.bytes.items.len;
        try e.bind(subnormal, e.bytes.items.len);
        // One ulp at 2^28 in f64 is 2^-24. The add rounds once to that grid.
        try e.toXmm(.qword, .xmm0);
        try e.floatLimit(0x1p28);
        try e.put(.{ .scalar_xmm0_xmm1 = .{ .size = .double, .op = .add } });
        try e.fromXmm(.dword, .xmm0);
        try e.put(.{ .jmp_rel32 = 0 });
        const small_done = e.bytes.items.len;
        try e.bind(overflow, e.bytes.items.len);
        try e.put(.mov_rcx_rax);
        try e.put(.{ .mov_rdx = @bitCast(std.math.inf(f64)) });
        try e.put(.cmp_rax_rdx);
        try e.put(.{ .mov_eax = 0x7c00 });
        try e.put(.{ .jcc_rel32 = .{ .condition = .below_equal, .displacement = 0 } });
        const inf_done = e.bytes.items.len;
        try e.put(.{ .shr_rcx = 42 });
        try e.put(.{ .and_ecx = 0x3ff });
        try e.put(.{ .or_eax = 0x200 });
        try e.put(.or_eax_ecx);
        for ([_]usize{ normal_done, small_done, inf_done }) |after| try e.bind(after, e.bytes.items.len);
        try e.put(.mov_ecx_eax);
        try e.put(.mov_rax_r10);
        try e.put(.{ .shr_rax = 48 });
        try e.put(.{ .and_eax = 0x8000 });
        try e.put(.or_eax_ecx);
    }

    fn floatUnary(e: *Emitter, width: ir.Width, op: ir.FloatUnary, operand: ir.Ref, rel32: []usize, relocation: *usize) !void {
        const bits = width == .word or op == .round;
        if (bits) try e.load(operand) else try e.floatOperand(operand, .xmm0);
        const work: ir.Width = if (width == .word) .dword else width;
        const size: x86.Scalar = if (work == .dword) .single else .double;
        var skip: usize = 0;
        if (width == .word) {
            try e.widen(.word);
            switch (op) {
                .sqrt => {
                    // __sqrth canonicalizes negative inputs and NaNs, except -0.
                    try e.put(.{ .cmp_eax = 0x8000 });
                    try e.put(.{ .jcc_rel32 = .{ .condition = .eq, .displacement = 0 } });
                    const zero = e.bytes.items.len;
                    try e.put(.mov_ecx_eax);
                    try e.put(.{ .cmp_eax = 0x7c00 });
                    try e.put(.{ .mov_eax = 0x7e00 });
                    try e.put(.{ .jcc_rel32 = .{ .condition = .above, .displacement = 0 } });
                    skip = e.bytes.items.len;
                    try e.put(.mov_eax_ecx);
                    try e.bind(zero, e.bytes.items.len);
                },
                .floor, .ceil, .trunc => {
                    // These operations preserve signaling NaNs on x86-64-v2.
                    try e.put(.mov_ecx_eax);
                    try e.put(.{ .and_eax = 0x7fff });
                    try e.put(.{ .cmp_eax = 0x6400 });
                    try e.put(.mov_eax_ecx);
                    try e.put(.{ .jcc_rel32 = .{ .condition = .above_equal, .displacement = 0 } });
                    skip = e.bytes.items.len;
                },
                else => {},
            }
            try e.widenHalf(work);
        }
        if (bits) try e.toXmm(work, .xmm0);
        switch (op) {
            .sqrt => try e.put(.{ .sqrt_scalar_xmm0 = size }),
            inline .floor, .ceil, .trunc => |mode| try e.put(.{ .round_scalar_xmm0 = .{ .size = size, .mode = @field(x86.RoundMode, @tagName(mode)) } }),
            .round => {
                // Skip integral magnitudes and preserve even signaling NaNs.
                if (size == .double) try e.put(.{ .shr_rax = 32 });
                try e.put(.mov_rcx_rax);
                try e.put(.{ .and_eax = 0x7fffffff });
                try e.put(.{ .cmp_eax = if (size == .single) 0x4b000000 else 0x43300000 });
                try e.put(.{ .jcc_rel32 = .{ .condition = .above_equal, .displacement = 0 } });
                const done = e.bytes.items.len;
                // Add the signed predecessor of 0.5, then truncate. Exactly
                // 0.5 rounds up to 1 in the add, its predecessor stays below 1.
                try e.put(.mov_rax_rcx);
                try e.put(.{ .and_eax = 0x80000000 });
                if (size == .single) {
                    try e.put(.{ .or_eax = 0x3effffff });
                } else {
                    try e.put(.{ .shl_rax = 32 });
                    try e.put(.mov_rcx_rax);
                    try e.put(.{ .mov_rax = 0x3fdfffffffffffff });
                    try e.put(.or_rax_rcx);
                }
                try e.toXmm(work, .xmm1);
                try e.put(.{ .scalar_xmm0_xmm1 = .{ .size = size, .op = .add } });
                try e.put(.{ .round_scalar_xmm0 = .{ .size = size, .mode = .trunc } });
                try e.bind(done, e.bytes.items.len);
            },
            else => {
                try e.put(.{ .call_rel32 = 0 });
                rel32[relocation.*] = e.bytes.items.len - 4;
                relocation.* += 1;
            },
        }
        if (width == .word) {
            try e.fromXmm(work, .xmm0);
            try e.narrowHalf(work);
        }
        try e.bind(skip, e.bytes.items.len);
    }

    fn loadFloat(e: *Emitter, width: ir.Width, reg: x86.Xmm, src: x86.memory.Address) !void {
        try e.memory(.{ .load_scalar_xmm = .{ .src = src, .reg = @intCast(@backingInt(reg)), .wide = width == .qword } });
    }

    fn storeFloat(e: *Emitter, width: ir.Width, reg: x86.Xmm, dst: x86.memory.Address) !void {
        try e.memory(.{ .store_scalar_xmm = .{ .dst = dst, .reg = @intCast(@backingInt(reg)), .wide = width == .qword } });
    }

    fn floatOperand(e: *Emitter, ref: ir.Ref, reg: x86.Xmm) !void {
        const width = e.frame.values[ref].width;
        if (e.inXmm(ref)) return if (reg != .xmm0) e.packedOp(.movdqa, reg, .xmm0);
        if (e.frame.memory(ref)) |src| return e.loadFloat(width, reg, src);
        if (e.frame.slots[ref] == 0 and e.frame.values[ref].kind == .parameter) switch (e.frame.incoming[e.frame.values[ref].kind.parameter]) {
            .xmm => |src| return e.packedOp(.movdqa, reg, @fromBackingInt(src)),
            else => {},
        };
        try e.load(ref);
        try e.toXmm(width, reg);
    }

    fn floatOperands(e: *Emitter, lhs: ir.Ref, rhs: ir.Ref, swap: bool, paired: bool, extrema: bool) !x86.Scalar {
        if (e.frame.values[lhs].width == .word) {
            // Only extrema reach here for halves. Widening uses both XMMs,
            // so save lhs until rhs is ready and leave rhs in RAX as well.
            assert(swap);
            try e.load(lhs);
            try e.widenHalf(.dword);
            try e.put(.mov_r10_rax);
            try e.load(rhs);
            try e.widenHalf(.dword);
            try e.toXmm(.dword, .xmm0);
            try e.put(.mov_rax_r10);
            try e.toXmm(.dword, .xmm1);
            try e.fromXmm(.dword, .xmm0);
            return .single;
        }
        const wide = e.frame.values[lhs].width == .qword;
        const first: x86.Xmm = if (swap) .xmm1 else .xmm0;
        const second: x86.Xmm = if (swap) .xmm0 else .xmm1;
        if (!paired) {
            if (extrema) {
                try e.floatOperand(lhs, first);
                try e.load(rhs); // NaN restoration needs rhs in RAX.
                try e.toXmm(e.frame.values[rhs].width, second);
            } else {
                // Loading lhs overwrites an rhs that is still in XMM0 or RAX.
                const live = lhs != rhs and (e.inXmm(rhs) or (e.frame.slots[rhs] == 0 and switch (e.frame.values[rhs].kind) {
                    .constant, .parameter => false,
                    else => true,
                }));
                if (live) try e.floatOperand(rhs, second);
                try e.floatOperand(lhs, first);
                if (!live) try e.floatOperand(rhs, second);
            }
        }
        return if (wide) .double else .single;
    }

    fn remainderOperand(e: *Emitter, ref: ir.Ref) !void {
        try e.load(ref);
        if (e.frame.values[ref].width == .word) {
            try e.widen(.word);
            try e.widenHalf(.dword);
        }
    }

    fn floatRemainder(e: *Emitter, width: ir.Width, op: ir.FloatOp, lhs: ir.Ref, rhs: ir.Ref) !usize {
        // A half remainder is exact in single precision. Widening a subnormal
        // uses both XMM registers, so keep the other operand in R10.
        const w: ir.Width = if (width == .word) .dword else width;
        try e.remainderOperand(lhs);
        try e.put(.mov_r10_rax);
        try e.remainderOperand(rhs);
        try e.toXmm(w, .xmm1);
        try e.put(.mov_rax_r10);
        try e.toXmm(w, .xmm0);
        try e.put(.{ .call_rel32 = 0 });
        const relocation = e.bytes.items.len - 4;
        try e.fromXmm(w, .xmm0);
        if (op == .mod) {
            try e.put(.mov_r10_rax);
            try e.remainderOperand(rhs);
            try e.toXmm(w, .xmm1);
            // Flipping the remainder's sign by the divisor's sign leaves
            // an unsigned value above -0 exactly when adjustment is needed.
            const sign: u64 = (w.mask() >> 1) + 1;
            try e.put(.{ .mov_rdx = sign });
            try e.put(.and_rax_rdx);
            try e.put(.mov_rcx_rax);
            try e.put(.mov_rax_r10);
            try e.toXmm(w, .xmm0);
            try e.put(.xor_rax_rcx);
            try e.put(.cmp_rax_rdx);
            try e.put(.{ .jcc_rel32 = .{ .condition = .below_equal, .displacement = 0 } });
            const skip = e.bytes.items.len;
            try e.put(.{ .scalar_xmm0_xmm1 = .{ .size = if (w == .dword) .single else .double, .op = .add } });
            try e.bind(skip, e.bytes.items.len);
            try e.fromXmm(w, .xmm0);
        }
        if (width == .word) try e.narrowHalf(.dword);
        return relocation;
    }

    fn floatLimit(e: *Emitter, limit: f64) !void {
        try e.put(.{ .mov_rax = @bitCast(limit) });
        try e.put(.{ .movq_xmm_rax = .xmm1 });
    }

    fn intFromFloat(e: *Emitter, ref: ir.Ref, width: ir.Width, sign: std.lang.Signedness, reject_nan: bool) !void {
        try e.floatOperand(ref, .xmm0);
        if (e.frame.values[ref].width == .dword) try e.put(.cvtss2sd_xmm0_xmm0);

        // Widening f32 is exact. Only i64's min - 1 is not representable
        // in f64, so there test min inclusively.
        const signed = sign == .signed;
        const limit = width.floatLimit(sign);
        const inclusive = signed and width == .qword;
        try e.floatLimit(if (inclusive) -limit else if (signed) -limit - 1 else -1);
        try e.put(.ucomisd_xmm1_xmm0);
        try e.put(.{ .jcc_rel32 = .{ .condition = if (inclusive) .below_equal else .below, .displacement = 2 } });
        try e.put(.ud2);
        try e.floatLimit(limit);
        // Unordered sets CF and ZF: below admits NaN, above rejects it.
        try e.put(if (reject_nan) .ucomisd_xmm1_xmm0 else .ucomisd_xmm0_xmm1);
        try e.put(.{ .jcc_rel32 = .{ .condition = if (reject_nan) .above else .below, .displacement = 2 } });
        try e.put(.ud2);

        if (!signed and width == .qword) {
            // CVTT preserves flags. For the upper half, subtract exactly
            // 2^63 before converting and restore the high bit afterwards.
            try e.floatLimit(0x1p63);
            try e.put(.ucomisd_xmm0_xmm1);
            try e.put(.cvttsd2si_rax_xmm0);
            try e.put(.{ .jcc_rel32 = .{ .condition = .below, .displacement = 0 } });
            const done = e.bytes.items.len;
            try e.put(.{ .scalar_xmm0_xmm1 = .{ .size = .double, .op = .sub } });
            try e.put(.cvttsd2si_rax_xmm0);
            try e.put(.{ .bts_rax = 63 });
            try e.bind(done, e.bytes.items.len);
        } else try e.put(if (signed and width == .dword) .cvttsd2si_eax_xmm0 else .cvttsd2si_rax_xmm0);
    }

    fn binary(e: *Emitter, index: usize, fits: bool) !void {
        const value = e.frame.values[index];
        const width = value.width;
        const b = value.kind.binary;
        const op = b.op;
        const lhs = b.lhs;
        const rhs = b.rhs;
        if (op.signedDivision()) return e.signedDivision(width, b.bits, op, lhs, rhs);
        const wide = width == .qword;
        const add = isAdd(op);
        const operand = e.frame.values[rhs].kind;
        if (op.unsignedDivision()) {
            try e.load(lhs);
            try e.loadRcx(rhs);
            // DIV reads all of EDX:EAX and ECX, even for a narrow Zig value.
            if (width == .byte or width == .word) {
                try e.put(if (width == .byte) .movzx_eax_al else .movzx_eax_ax);
                try e.put(if (width == .byte) .movzx_ecx_cl else .movzx_ecx_cx);
            }
            if (operand != .constant) {
                try e.put(if (wide) .test_rcx_rcx else .test_ecx_ecx);
                try e.put(.{ .jnz_rel8 = 2 });
                try e.put(.ud2);
            }
            try e.put(.xor_edx_edx);
            try e.put(if (wide) .div_rcx else .div_ecx);
            if (op == .div_exact) return e.requireExact();
            if (op == .mod) try e.put(if (wide) .mov_rax_rdx else .mov_eax_edx);
            if (op == .div_ceil) {
                try e.put(.test_rdx_rdx);
                try e.put(.{ .je_rel8 = 3 });
                try e.put(.inc_rax);
            }
        } else if (isMultiply(op)) {
            if (byte_loop.unitStride(e.frame.values, index)) return e.load(lhs);
            // An unreserved nonconstant rhs is already in RAX. MUL is commutative.
            const swap = operand != .constant and e.frame.slots[rhs] == 0;
            try e.load(if (swap) rhs else lhs);
            try e.loadRcx(if (swap) lhs else rhs);
            // MUL and IMUL agree on the low bits, but not on overflow.
            const next = index + 1;
            const signed = op == .mul_signed or op == .mul_sat_signed or
                (next < e.frame.values.len and e.frame.values[next].kind == .overflow and e.frame.values[next].kind.overflow == .signed);
            try e.put(switch (width) {
                .byte => if (signed) .imul_cl else .mul_cl,
                .word => if (signed) .imul_cx else .mul_cx,
                .dword => if (signed) .imul_ecx else .mul_ecx,
                .qword => if (signed) .imul_rcx else .mul_rcx,
            });
        } else if (!wide and operand == .constant) {
            try e.load(lhs);
            const n: u32 = @intCast(operand.constant);
            try e.put(switch (op) {
                .bit_and => .{ .and_eax = n },
                .bit_or => .{ .or_eax = n },
                .xor => .{ .xor_eax = n },
                else => switch (width) {
                    .byte => if (add) .{ .add_al = @intCast(n) } else .{ .sub_al = @intCast(n) },
                    .word => if (add) .{ .add_ax = @intCast(n) } else .{ .sub_ax = @intCast(n) },
                    .dword => if (add) .{ .add_eax = n } else .{ .sub_eax = n },
                    .qword => unreachable,
                },
            });
        } else if (qwordImmediate(e.frame.values[rhs])) |n| {
            // SUB preserves borrow for checks and saturation. Adding -n would not.
            try e.load(lhs);
            try e.put(switch (op) {
                .bit_and => .{ .and_rax = n },
                .bit_or => .{ .or_rax = n },
                .xor => .{ .xor_rax = n },
                else => if (add) .{ .add_rax = n } else .{ .sub_rax = n },
            });
        } else if (add and wide and operand != .constant) {
            const swap = e.frame.slots[lhs] == 0;
            try e.load(if (swap) lhs else rhs);
            try e.aluHome(.add, if (swap) rhs else lhs);
        } else {
            if (operand == .constant) {
                // Qword immediates sign-extend from 32 bits. Keep the full rhs.
                try e.load(lhs);
                try e.put(.mov_rcx_rax);
                try e.put(.{ .mov_rax = operand.constant });
            } else {
                try e.load(rhs);
                try e.loadRcx(lhs);
            }
            try e.put(switch (op) {
                .bit_and => if (wide) .and_rax_rcx else .and_eax_ecx,
                .bit_or => if (wide) .or_rax_rcx else .or_eax_ecx,
                .xor => if (wide) .xor_rax_rcx else .xor_eax_ecx,
                else => switch (width) {
                    .byte => if (add) .add_al_cl else .sub_cl_al,
                    .word => if (add) .add_ax_cx else .sub_cx_ax,
                    .dword => if (add) .add_eax_ecx else .sub_ecx_eax,
                    .qword => if (add) .add_rax_rcx else .sub_rcx_rax,
                },
            });
            // MOV preserves both borrow and signed overflow.
            if (op == .sub or op == .sub_signed or op == .sub_wrap or op == .sub_sat or op == .sub_sat_signed) try e.put(if (wide) .mov_rax_rcx else .mov_eax_ecx);
        }
        if (fits) return;
        if (b.bits != 0) {
            switch (op) {
                .add_wrap, .sub_wrap, .mul_wrap => return e.clearPadding(b.bits),
                .add, .mul, .add_sat, .mul_sat => {
                    const max = ir.lowMask(b.bits);
                    const checked = op == .add or op == .mul;
                    const fail: x86.Instruction = if (checked) .ud2 else if (wide) .{ .mov_rax = max } else .{ .mov_eax = @intCast(max) };
                    const skip: i8 = if (checked) 2 else if (wide) 10 else 5;
                    // A padded sum fits the carrier. A product can lose its high
                    // half before comparison, except for byte MUL which leaves AX.
                    if (!add and width != .byte) {
                        try e.put(.{ .jnc_rel8 = skip });
                        try e.put(fail);
                    }
                    if (wide) {
                        try e.put(.{ .mov_rdx = max });
                        try e.put(.cmp_rax_rdx);
                    } else {
                        if (width != .dword) try e.widen(if (add) width else .word);
                        try e.put(.{ .cmp_eax = @intCast(max) });
                    }
                    try e.put(.{ .jbe_rel8 = skip });
                    return e.put(fail);
                },
                // Borrow already means underflow at every unsigned width.
                .sub, .sub_sat => {},
                else => unreachable,
            }
        }
        switch (op) {
            .add_signed, .sub_signed, .mul_signed => try e.trapIf(.overflow, value.line),
            .add_sat_signed, .sub_sat_signed, .mul_sat_signed => {
                try e.put(.{ .jno_rel8 = 0 });
                const after = e.bytes.items.len;
                // Overflow flips the sign of a sum or difference. A product
                // can wrap many times, so use its true sign in AX or DX:AX.
                const product = op == .mul_sat_signed;
                if (product and width != .byte) try e.put(if (wide) .mov_rax_rdx else .mov_eax_edx);
                if (!wide) try e.signExtend(if (product and width == .byte) .word else width);
                try e.put(.{ .sar_rax = 63 });
                const max = width.mask() >> 1;
                const limit = if (product) max else max + 1;
                if (wide) {
                    try e.put(.mov_rcx_rax);
                    try e.put(.{ .mov_rax = limit });
                    try e.put(.xor_rax_rcx);
                } else try e.put(.{ .xor_eax = @intCast(limit) });
                e.bytes.items[after - 1] = @intCast(e.bytes.items.len - after);
            },
            .add, .sub, .mul => try e.trapIf(.below, value.line),
            .add_sat, .sub_sat, .mul_sat => {
                // MUL sets carry when the high half of the product is nonzero.
                const limit = if (op == .sub_sat) 0 else width.mask();
                if (limit > std.math.maxInt(u32)) {
                    try e.put(.{ .jnc_rel8 = 10 });
                    try e.put(.{ .mov_rax = limit });
                } else {
                    try e.put(.{ .jnc_rel8 = 5 });
                    try e.put(.{ .mov_eax = @intCast(limit) });
                }
            },
            .mul_high => try e.put(switch (width) {
                .byte => .{ .shr_eax = 8 },
                .word, .dword => .mov_eax_edx,
                .qword => .mov_rax_rdx,
            }),
            .div_exact, .div_trunc_signed, .div_exact_signed, .div_floor_signed, .div_ceil_signed, .rem_signed, .mod_signed => unreachable,
            .div, .div_ceil, .mod, .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor => {},
        }
    }
};

// Scalar loads and stores leave their low bytes in RAX, even after a spill.
// Only inspect the immediate predecessor in this block: no intervening
// write, synchronization, trap or register clobber can invalidate the proof.
fn loadedInRax(block: []const ir.Value, index: usize) bool {
    const v = &block[index];
    const l = v.kind.load;
    if (index == 0 or l.is_volatile) return false;
    const prev = &block[index - 1];
    if (prev.width != v.width) return false;
    return switch (prev.kind) {
        inline .load, .store => |p| !p.is_volatile and p.ptr == l.ptr and p.offset == l.offset,
        else => false,
    };
}

// Only constants can intervene: even an instruction preserving RAX may
// clobber the flags. A used result on another edge also needs its byte.
fn branchesOnPredicate(values: []const ir.Value, block: ir.Block, i: usize, slot: i32) bool {
    if (slot != 0 or block.exit != .branch) return false;
    const b = block.exit.branch;
    if (b.lhs != i or (b.op != .eq and b.op != .neq)) return false;
    const rhs = values[b.rhs];
    if (rhs.kind != .constant or rhs.kind.constant != 0) return false;
    for (values[i + 1 .. block.end]) |v| if (v.kind != .constant) return false;
    return true;
}

// Two constant-only arms delivering opposite booleans to a byte merge
// need only SETcc. Keep any distinct arm lines and all executable work.
fn booleanMerge(input: ir.Function, index: usize, b: ir.Branch) ?bool {
    if (b.yes != index + 1 or b.no != index + 2) return null;
    const split = input.blocks[index];
    var bits: [2]u64 = undefined;
    for (input.blocks[index + 1 .. index + 3], &bits) |arm, *bit| {
        if (arm.line != null and arm.line != split.line) return null;
        if (arm.exit != .jump or arm.exit.jump.target != index + 3 or arm.exit.jump.len != 1) return null;
        const v = input.values[arm.exit.jump.value];
        if (v.kind != .constant or v.kind.constant > 1) return null;
        bit.* = v.kind.constant;
    }
    const end = input.blocks[b.no].end;
    if (bits[0] == bits[1] or input.values[end].width != .byte) return null;
    for (input.values[split.end..end]) |v| if (v.kind != .constant) return null;
    return bits[0] == 0;
}

// Where a branch edge really leads once constants decide the joins after it.
fn threadEdge(input: ir.Function, slots: []const i32, line: ?u32, target: ir.Ref) ir.Ref {
    var result = target;
    var at = target;
    for (0..8) |_| {
        const next = constant_joins.outcome(input, slots, line, at) orelse break;
        at = next.arm;
        // SETcc replaces both arms, so only a later outcome is a target.
        if (booleanMerge(input, next.join, input.blocks[next.join].exit.branch) == null) result = at;
    }
    return result;
}

// Neither a bypassed arm nor a join that lost both arms emits any code.
const bypassed = std.math.maxInt(usize);

fn bypass(input: ir.Function, patches: []usize, arm: usize) void {
    var from = arm;
    while (true) {
        patches[from] = bypassed;
        if (input.blocks[from].exit != .jump) return;
        const target = input.blocks[from].exit.jump.target;
        const m = input.values[input.blocks[target - 1].end].kind.merge;
        if (patches[if (m.yes == from) m.no else m.yes] != bypassed) return;
        from = target;
    }
}

fn nextBlock(patches: []const usize, index: usize) usize {
    var next = index + 1;
    while (patches[next] == bypassed) next += 1;
    return next;
}

pub fn emit(arena: Allocator, input: ir.Function) !Code {
    var e: Emitter = .{ .arena = arena, .frame = .{
        .values = input.values,
        .slots = try arena.alloc(i32, input.values.len),
    } };
    for (input.blocks) |block| if (block.exit == .enter) {
        e.frame.homes = try arena.alloc(Frame.Home, input.values.len);
        break;
    };
    if (input.naked) |ops| {
        const offsets = try arena.alloc(usize, ops.len);
        var undefined_rip: ?usize = null;
        for (ops, offsets) |inst, *offset| {
            offset.* = e.bytes.items.len;
            if (inst.op == .undefined_rip and undefined_rip == null) undefined_rip = offset.*;
            try e.explicit(inst.op);
            // The declaration owns offset zero, even without a prologue.
            if (offset.* != 0) try e.record(offset.*, inst.line);
        }
        for (ops, 0..) |inst, i| if (inst.op == .jz) try e.bind(offsets[i + 1], offsets[inst.op.jz]);
        // Falling off a naked function is implicitly unreachable in Zig.
        try e.put(.ud2);
        return .{ .bytes = e.bytes.items, .rows = e.rows.items, .rel32 = &.{}, .undefined_rip = undefined_rip };
    }
    try e.frame.plan(input);
    const rel32 = try arena.alloc(usize, e.frame.relocations);
    try e.put(.push_rbp);
    try e.put(.mov_rbp_rsp);
    if (e.frame.size != 0) try e.put(.{ .sub_rsp = e.frame.size });
    try e.preserve(.storeq);
    {
        if (input.trace == .owner) {
            const base = e.frame.trace_base;
            try e.put(.{ .store_r15_rbp = base + Trace.saved });
            try e.put(.{ .lea_r15_rbp = base });
            try e.put(.{ .mov_eax = 0 });
            try e.put(.{ .store_rax_r15 = Trace.index });
            try e.memory(.{ .lea_rax_rbp = base + Trace.pcs });
            try e.put(.{ .store_rax_r15 = Trace.ptr });
            try e.put(.{ .mov_eax = Trace.capacity });
            try e.put(.{ .store_rax_r15 = Trace.len });
        }
        if (e.frame.variadic) |named| {
            for (named.gp..sysv.gp_count) |index| {
                try e.memory(.{ .store_reg_rbp = .{ .reg = gp[index], .displacement = @as(i32, @intCast(index * 8)) - sysv.save_size, .wide = true } });
            }
            for (named.xmm..sysv.xmm_count) |index| {
                try e.memory(.{ .lea_rax_rbp = sysv.fp_base + @as(i32, @intCast(index * 16)) - sysv.save_size });
                try e.put(.{ .movdqu_m128_rax_xmm = @fromBackingInt(@intCast(index)) });
            }
        }
        // Save incoming arguments before any register shuffles or arithmetic.
        for (input.values, e.frame.slots, 0..) |v, slot, i| {
            if (slot >= 0 or (v.kind != .parameter and v.kind != .constant)) continue;
            if (v.kind == .parameter and e.frame.incoming[i] == .gp) {
                const src = gp[e.frame.incoming[i].gp];
                if (Frame.register(slot)) |dst| {
                    if (src != dst) try e.move(i, src, dst);
                } else try e.memory(.{ .store_reg_rbp = .{ .reg = src, .displacement = slot, .wide = v.width == .qword } });
                continue;
            }
            if (v.kind == .parameter and input.floats != null and input.floats.?.snapshots().isSet(i)) {
                switch (e.frame.incoming[i]) {
                    .xmm => |reg| {
                        try e.memory(.{ .lea_rax_rbp = slot + 8 });
                        try e.put(.{ .movdqu_m128_rax_xmm = @fromBackingInt(reg) });
                    },
                    .stack => |n| try e.memory(.{ .lea_rax_rbp = @intCast(16 + 8 * n) }),
                    .gp => unreachable,
                }
            } else try e.materialize(v);
            try e.store(i);
        }
    }

    var relocation: usize = 0;
    // Branches list their jump ends at the destination, zero for fallthrough.
    // A merge's predecessors record their outgoing jumps instead, and a
    // loop header records its own offset for the backward jump.
    const patches: []usize = if (input.blocks.len == 1) &.{} else try arena.alloc(usize, input.blocks.len);
    @memset(patches, 0);
    var start: usize = 0;
    var guarded: ?usize = null;
    var tested: ?ir.Ref = null;
    var index: usize = 0;
    while (index < input.blocks.len) : (index += 1) {
        const block = input.blocks[index];
        if (patches.len != 0 and patches[index] == bypassed) {
            start = block.end;
            continue;
        }
        const here = e.bytes.items.len;
        e.spill_end = 0;
        e.float_end = 0;
        // A comparison leaves its left operand in RAX for the arm it falls into.
        if (tested) |ref| e.keepRax(ref);
        tested = null;
        if (start < block.end and input.values[start].kind == .merge) {
            const m = input.values[start].kind.merge;
            for ([_]usize{ m.yes, m.no }) |arm| if (patches[arm] != bypassed) try e.bind(patches[arm], here);
        } else if (start < block.end and input.values[start].kind == .loop_param) {
            patches[index] = here;
        } else if (index != 0) try e.bindAll(patches[index], here);
        const facts = IntegerFacts.forBlock(&input, index);
        const guard = facts.guard;
        const sums = reduction.body(input, index);
        const flags = guard != null and localComparison(input, index, &e.frame) and byte_loop.repeatsComparison(input, index, start, guard.?);
        if (flags) {
            for (input.values[start..block.end]) |v| if (v.line) |line| try e.rowAt(here, line);
            start = block.end;
        }
        var predicate: ?x86.Condition = null;
        for (input.values[start..block.end], start..) |v, i| {
            const offset_before = e.bytes.items.len;
            const slot = e.frame.slots[i];
            var float = false;
            switch (v.kind) {
                .parameter, .constant, .return_address => continue,
                .error_trace => try e.put(.mov_rax_r15),
                .trace_save => try e.put(.{ .load_rax_r15 = Trace.index }),
                .trace_restore => |ref| {
                    try e.load(ref);
                    try e.put(.{ .store_rax_r15 = Trace.index });
                    try e.put(.{ .mov_eax = 0 });
                },
                .trace_push => |ref| try e.tracePush(ref),
                .va_start => {
                    const named = e.frame.variadic.?;
                    try e.put(.{ .mov_rax = named.vaOffsets() });
                    try e.put(.{ .store_rax_rbp = slot + 8 });
                    try e.memory(.{ .lea_rax_rbp = @intCast(16 + named.stack * 8) });
                    try e.put(.{ .store_rax_rbp = slot + 16 });
                    try e.memory(.{ .lea_rax_rbp = -sysv.save_size });
                    try e.put(.{ .store_rax_rbp = slot + 24 });
                    try e.memory(.{ .lea_rax_rbp = slot + 8 });
                },
                .va_copy => |cursor| {
                    try e.load(cursor);
                    try e.put(.mov_rcx_rax);
                    inline for (.{ 0, 8, 16 }) |offset| {
                        try e.loadScalar(.qword, .{ .base = 1, .displacement = offset });
                        try e.put(.{ .store_rax_rbp = slot + 8 + offset });
                    }
                    try e.memory(.{ .lea_rax_rbp = slot + 8 });
                },
                inline .va_arg, .va_arg_float => |cursor, tag| {
                    const fp = tag == .va_arg_float;
                    const field = if (fp) 4 else 0;
                    try e.load(cursor);
                    try e.put(.mov_rcx_rax);
                    try e.loadScalar(.dword, .{ .base = 1, .displacement = field });
                    try e.put(.{ .cmp_eax = if (fp) sysv.save_size else sysv.fp_base });
                    try e.put(.{ .jcc_rel32 = .{ .condition = .above_equal, .displacement = 0 } });
                    const stack = e.bytes.items.len;
                    try e.put(.{ .add_rax = if (fp) 16 else 8 });
                    try e.storeScalar(.dword, .{ .base = 1, .displacement = field });
                    // Both paths join with RAX one eightbyte past the value.
                    if (fp) try e.put(.{ .add_rax = -8 });
                    try e.memory(.{ .add_rax_m64_rcx = 16 });
                    try e.put(.{ .jmp_rel32 = 0 });
                    const next = e.bytes.items.len;
                    try e.bind(stack, next);
                    try e.loadScalar(.qword, .{ .base = 1, .displacement = 8 });
                    try e.put(.{ .add_rax = 8 });
                    try e.storeScalar(.qword, .{ .base = 1, .displacement = 8 });
                    try e.bind(next, e.bytes.items.len);
                    try e.loadScalar(v.width, .{ .base = 0, .displacement = -8 });
                },
                .merge => |m| if (input.blocks[m.yes].exit.jump.len > 1) continue,
                .loop_param => |loop| if (input.blocks[loop.entry].exit.enter.len > 1) continue,
                .alloc => |a| {
                    if (e.frame.object(i)) |d| {
                        if (v.line) |line| {
                            if (copyDestination(input.values, i, block.end)) {
                                try e.rowAt(offset_before, line);
                                continue;
                            }
                            try e.memory(.{ .lea_rax_rbp = d });
                            try e.record(offset_before, line);
                        }
                        continue;
                    }
                    const slack: i32 = @intCast(a.alignment -| 16);
                    try e.memory(.{ .lea_rax_rbp = slot + 8 + slack });
                    if (slack != 0) try e.put(.{ .and_rax = -@as(i32, @intCast(a.alignment)) });
                },
                .pause, .breakpoint => {
                    try e.put(if (v.kind == .pause) .pause else .int3);
                    continue;
                },
                .frame_address => try e.memory(.{ .lea_rax_rbp = 0 }),
                .thread_pointer => try e.memory(.load_rax_fs_zero),
                .data, .tls_address => {
                    if (v.kind == .tls_address) {
                        try e.memory(.load_rax_fs_zero);
                        try e.memory(.{ .lea_rax_rax_disp32 = 0 });
                    } else try e.memory(.{ .lea_rax_rip = 0 });
                    rel32[relocation] = e.bytes.items.len - 4;
                    relocation += 1;
                },
                inline .load, .atomic_load => |l, tag| {
                    const first = if (tag == .load and i + 2 < block.end) floatPair(input.values, start, i + 2) else null;
                    const prev = if (tag == .load and i + 1 < block.end) floatPair(input.values, start, i + 1) else null;
                    const dest: ?x86.Xmm = if (prev) |reg| (if (reg == .xmm0) .xmm1 else .xmm0) else first;
                    if (tag == .load and dest != null) {
                        const next = input.values[i + 1].kind;
                        const restore = next == .float_binary and (next.float_binary.op == .min or next.float_binary.op == .max);
                        const address = try e.loadAddress(l.ptr, @intCast(l.offset));
                        if (slot == 0 and !restore) {
                            try e.loadFloat(v.width, dest.?, address);
                        } else {
                            try e.loadScalar(v.width, address);
                            try e.toXmm(v.width, dest.?);
                        }
                    } else if (tag == .load and loadedInRax(input.values[start..block.end], i - start)) {
                        const before = input.values[i - 1].kind;
                        // The earlier access can have used XMM0 instead.
                        float = e.inXmm(if (before == .store) before.store.value else @intCast(i - 1));
                        // A store, unlike a load, can leave dirty upper bits.
                        if (v.width != .qword and before == .store and !float) try e.widen(v.width);
                        if (!float and slot == 0 and offset_before == e.bytes.items.len) {
                            if (v.line) |line| try e.rowAt(offset_before, line);
                            continue;
                        }
                    } else if (tag == .load and Frame.register(slot) == null and keepFloat(input, block, i)) {
                        try e.loadFloat(v.width, .xmm0, try e.loadAddress(l.ptr, @intCast(l.offset)));
                        float = true;
                    } else {
                        const ptr = if (tag == .load) l.ptr else l;
                        const offset: i32 = if (tag == .load) @intCast(l.offset) else 0;
                        try e.loadAt(v.width, ptr, offset);
                    }
                },
                .poison => |r| if (poisonWidth(input.values[r.bytes])) |width| {
                    try e.load(r.dst);
                    try e.put(.mov_rcx_rax);
                    try e.put(if (width == .qword) .{ .mov_rax = 0xaaaaaaaaaaaaaaaa } else .{ .mov_eax = 0xaaaaaaaa });
                    try e.storeScalar(width, .{ .base = 1, .displacement = 0 });
                    try e.put(.mov_rax_rcx);
                } else {
                    try e.load(r.dst);
                    try e.put(.{ .mov_arg_rax = 0 });
                    try e.loadRcx(r.bytes);
                    try e.put(.{ .mov_al = 0xaa });
                    try e.put(.rep_stosb);
                    try e.load(r.dst);
                },
                inline .copy_bytes, .snapshot_bytes => |r, tag| {
                    const bytes: u32 = if (tag == .copy_bytes) r.bytes else @backingInt(r.mask_width);
                    if (e.frame.object(i)) |d| {
                        const width: ir.Width = @fromBackingInt(@as(u8, @intCast(bytes * 8)));
                        try e.loadAt(width, r.src, 0);
                        try e.storeScalar(width, .{ .base = 5, .displacement = d });
                        if (v.line) |line| try e.record(offset_before, line);
                        continue;
                    }
                    switch (bytes) {
                        1, 2, 4 => {
                            const width: ir.Width = @fromBackingInt(@as(u8, @intCast(bytes * 8)));
                            try e.load(r.src);
                            try e.loadScalar(width, .{ .base = 0, .displacement = 0 });
                            try e.loadRcx(r.dst);
                            try e.storeScalar(width, .{ .base = 1, .displacement = 0 });
                            try e.load(r.dst);
                        },
                        8, 16 => {
                            try e.load(r.src);
                            try e.loadVector(if (bytes == 8) .byte else .word, .xmm0);
                            try e.load(r.dst);
                            try e.put(if (bytes == 8) .movq_m64_rax_xmm0 else .{ .movdqu_m128_rax_xmm = .xmm0 });
                        },
                        17...143 => {
                            // Consume a computed address before loading the destination.
                            if (e.frame.slots[r.src] == 0) {
                                try e.load(r.src);
                                try e.put(.mov_rcx_rax);
                            } else try e.loadRcx(r.src);
                            try e.load(r.dst);
                            // Keep every displacement in a signed byte. Disjoint
                            // ranges let the last vector repeat bytes of the
                            // previous one without reading past the source.
                            var offset: i32 = 0;
                            const last: i32 = @intCast(bytes - 16);
                            while (true) : (offset = @min(offset + 16, last)) {
                                try e.memory(.{ .load_xmm0_rcx = .{ .offset = offset, .size = .sixteen } });
                                try e.memory(.{ .store_rax_xmm0 = .{ .offset = offset, .size = .sixteen } });
                                if (offset == last) break;
                            }
                        },
                        else => {
                            // Leave the original destination in RAX as the result.
                            try e.load(r.src);
                            try e.put(.{ .mov_arg_rax = 1 });
                            try e.load(r.dst);
                            try e.put(.{ .mov_arg_rax = 0 });
                            try e.put(.{ .mov_arg = .{ .index = 3, .value = bytes } });
                            try e.put(.rep_movsb);
                        },
                    }
                },
                .comptime_branch, .comptime_quota, .comptime_move, .comptime_snapshot, .comptime_concat, .comptime_field => unreachable, // Rejected by Frame.plan.
                .store_widened_bytes => |r| {
                    try e.load(r.src);
                    try e.loadVector(.byte, .xmm0);
                    try e.packedOp(.pxor, .xmm1, .xmm1);
                    try e.put(.punpcklbw_xmm0_xmm1);
                    try e.load(r.dst);
                    try e.put(.{ .movdqu_m128_rax_xmm = .xmm0 });
                },
                inline .cast_vector, .float_chunk => |r, tag| {
                    if (tag == .cast_vector) {
                        try e.castVector(r.op, input.arguments[r.start..][0..r.op.lanes()]);
                    } else {
                        // The preceding chunk in this block still occupies XMM0.
                        const n = ir.PackedFloat.lanes(v.width);
                        try e.floatChunk(v.width, r.op, input.arguments[r.start..], if (i - start >= n) i - n else null);
                    }
                    try e.memory(.{ .lea_rax_rbp = slot });
                    try e.put(.{ .movdqu_m128_rax_xmm = .xmm0 });
                    if (v.line) |line| try e.record(offset_before, line);
                    continue;
                },
                .packed_lane => continue,
                .binary_dwords => |r| {
                    const lanes = input.arguments[r.start..][0..8];
                    try e.packDwords(.xmm0, lanes[0..4]);
                    try e.packDwords(.xmm1, lanes[4..8]);
                    try e.binaryDwords(r.op);
                    try e.load(r.dst);
                    try e.put(.{ .movdqu_m128_rax_xmm = .xmm0 });
                },
                .abs_vector => |r| {
                    try e.load(r.ptr);
                    try e.loadVector(.word, .xmm0);
                    // SSE2: (x ^ sign) - sign wraps independently in each lane.
                    if (r.lane == .qword) {
                        // Duplicate each high dword before broadcasting its sign.
                        try e.put(.{ .pshufd = .{ .dst = .xmm1, .src = .xmm0, .mask = 0xf5 } });
                        try e.put(.{ .psrad_31 = .xmm1 });
                    } else {
                        try e.packedOp(.pxor, .xmm1, .xmm1);
                        try e.packedOp(switch (r.lane) {
                            .byte => .pcmpgtb,
                            .word => .pcmpgtw,
                            .dword => .pcmpgtd,
                            .qword => unreachable,
                        }, .xmm1, .xmm0);
                    }
                    try e.packedOp(.pxor, .xmm0, .xmm1);
                    try e.packedOp(switch (r.lane) {
                        .byte => .psubb,
                        .word => .psubw,
                        .dword => .psubd,
                        .qword => .psubq,
                    }, .xmm0, .xmm1);
                    try e.put(.{ .movdqu_m128_rax_xmm = .xmm0 });
                },
                inline .eq_bytes, .and_bytes => |r, tag| {
                    const width = if (tag == .eq_bytes) v.width else r.mask_width;
                    for ([_]ir.ByteVector{ r.lhs, r.rhs }, [_]x86.Xmm{ .xmm0, .xmm1 }) |vec, reg| {
                        try e.load(vec.ref);
                        switch (vec.kind) {
                            .address => try e.loadVector(width, reg),
                            .splat => try e.splatByte(width, reg),
                        }
                    }
                    if (tag == .and_bytes) {
                        try e.packedOp(.pand, .xmm0, .xmm1);
                        try e.load(r.dst);
                        try e.put(if (width == .byte) .movq_m64_rax_xmm0 else .{ .movdqu_m128_rax_xmm = .xmm0 });
                    } else {
                        try e.put(.pcmpeqb_xmm0_xmm1);
                        try e.put(.pmovmskb_eax_xmm0);
                        // The zeroed upper halves compare equal, even for a miss.
                        if (width == .byte) try e.widen(.byte);
                    }
                },
                inline .reduce_mask, .scan_mask => |r, tag| {
                    try e.load(r.mask);
                    const mask = input.values[r.mask];
                    if (mask.kind != .eq_bytes) try e.widen(mask.width);
                    if (tag == .scan_mask) {
                        try e.bitScan(r.reverse, r.empty);
                    } else {
                        try e.put(if (r.op == .And) .{ .cmp_eax = @intCast(mask.width.mask()) } else .test_eax_eax);
                        try e.put(.{ .setcc_al = if (r.op == .And) .eq else .ne });
                    }
                },
                inline .store, .atomic_store => |s, tag| {
                    const offset: i32 = if (tag == .store) @intCast(s.offset) else 0;
                    if (tag == .store and e.inXmm(s.value)) {
                        try e.storeFloat(v.width, .xmm0, try e.loadAddress(s.ptr, offset));
                        e.keepXmm(s.value);
                    } else if (e.frame.address(s.ptr, offset)) |address| {
                        try e.load(s.value);
                        try e.storeScalar(v.width, address);
                    } else {
                        // Preserve a just-computed address before loading the value.
                        const live_ptr = e.frame.slots[s.ptr] == 0;
                        if (live_ptr) try e.put(.mov_rcx_rax);
                        try e.load(s.value);
                        if (!live_ptr) try e.loadRcx(s.ptr);
                        try e.storeScalar(v.width, .{ .base = 1, .displacement = offset });
                    }
                    // Aligned MOV suffices on TSO except for StoreLoad ordering.
                    if (tag == .atomic_store and s.seq_cst) try e.put(.mfence);
                },
                .cmpxchg => |a| {
                    try e.load(a.value);
                    try e.put(.{ .mov_arg_rax = 2 }); // RDX
                    try e.load(a.expected);
                    try e.loadRcx(a.ptr);
                    try e.lockedCompareExchange(v.width);
                },
                .atomic_rmw => |a| {
                    try e.load(a.value);
                    try e.loadRcx(a.ptr);
                    switch (a.op) {
                        // XCHG with memory has an implicit LOCK.
                        .Xchg => try e.put(switch (v.width) {
                            .byte => .xchg_al_rcx,
                            .word => .xchg_ax_rcx,
                            .dword => .xchg_eax_rcx,
                            .qword => .xchg_rax_rcx,
                        }),
                        .Add, .Sub => {
                            // Subtract modulo the access width, including signed MIN.
                            if (a.op == .Sub) try e.put(if (v.width == .qword) .neg_rax else .neg_eax);
                            try e.put(switch (v.width) {
                                .byte => .lock_xadd_al_rcx,
                                .word => .lock_xadd_ax_rcx,
                                .dword => .lock_xadd_eax_rcx,
                                .qword => .lock_xadd_rax_rcx,
                            });
                        },
                        .FAdd, .FSub, .FMin, .FMax => {
                            // Keep the operand in XMM1 across retries. CMPXCHG
                            // compares raw bits, even for NaNs and signed zero.
                            try e.toXmm(v.width, .xmm1);
                            try e.loadScalar(v.width, .{ .base = 1, .displacement = 0 });
                            const retry = e.bytes.items.len;
                            try e.put(.mov_r10_rax);
                            try e.toXmm(v.width, .xmm0);
                            try e.put(.{ .scalar_xmm0_xmm1 = .{
                                .size = if (v.width == .dword) .single else .double,
                                .op = switch (a.op) {
                                    .FAdd => .add,
                                    .FSub => .sub,
                                    .FMin => .min,
                                    .FMax => .max,
                                    else => unreachable,
                                },
                            } });
                            try e.fromXmm(v.width, .xmm0);
                            try e.put(.{ .mov_arg_rax = 2 });
                            try e.put(.mov_rax_r10);
                            try e.commitOrRetry(v.width, retry);
                        },
                        .And, .Nand, .Or, .Xor, .Min, .Max => {
                            // CMPXCHG leaves the observed old value in RAX. On failure
                            // recompute from that observation and the original operand.
                            try e.put(.mov_r10_rax);
                            try e.loadScalar(v.width, .{ .base = 1, .displacement = 0 });
                            const retry = e.bytes.items.len;
                            try e.put(.mov_rdx_r10);
                            switch (a.op) {
                                .And, .Nand => {
                                    try e.put(.and_rdx_rax);
                                    if (a.op == .Nand) try e.put(.not_rdx);
                                },
                                .Or => try e.put(.or_rdx_rax),
                                .Xor => try e.put(.xor_rdx_rax),
                                .Min, .Max => {
                                    try e.put(switch (v.width) {
                                        .byte => .cmp_al_dl,
                                        .word => .cmp_ax_dx,
                                        .dword => .cmp_eax_edx,
                                        .qword => .cmp_rax_rdx,
                                    });
                                    try e.put(if (a.op == .Min)
                                        if (a.signed) .cmovl_rdx_rax else .cmovb_rdx_rax
                                    else if (a.signed) .cmovg_rdx_rax else .cmova_rdx_rax);
                                },
                                else => unreachable,
                            }
                            try e.commitOrRetry(v.width, retry);
                        },
                    }
                },
                .bounds => |b| {
                    const safe = guarded == i or facts.bounds(i);
                    if (safe and slot == 0) {
                        if (v.line) |line| try e.rowAt(offset_before, line);
                        continue;
                    }
                    try e.load(b.index);
                    if (!safe) {
                        try e.aluHome(.cmp, b.len);
                        try e.trapIf(if (b.inclusive) .above else .above_equal, v.line);
                    }
                    // CMP and the untaken trap branch preserve the index.
                    if (slot == 0) e.keepRax(b.index);
                },
                .xcr0 => {
                    try e.put(.xor_ecx_ecx);
                    try e.put(.xgetbv);
                },
                .cpuid => |refs| {
                    try e.load(refs[0]);
                    try e.loadRcx(refs[1]);
                    try e.put(.push_rbx);
                    try e.put(.cpuid);
                    try e.store(i);
                    try e.put(.mov_eax_ebx);
                    try e.put(.pop_rbx);
                    try e.store(i + 1);
                    try e.put(.mov_eax_ecx);
                    try e.store(i + 2);
                    try e.put(.mov_eax_edx);
                    try e.store(i + 3);
                    if (v.line) |line| try e.record(offset_before, line);
                    continue;
                },
                .register_stores => |stores| {
                    // Load the input directly: the template can observe RAX before clobbering it.
                    if (e.frame.object(stores.ptr)) |d| {
                        try e.memory(.{ .lea_reg_rbp = .{ .reg = stores.base, .displacement = d } });
                    } else try e.explicit(.{ .loadq = .{ .reg = stores.base, .address = .{ .base = 5, .displacement = e.frame.slots[stores.ptr] } } });
                    for (stores.ops) |inst| try e.explicit(inst.op);
                },
                .client_request => |request| {
                    try e.load(request.default);
                    try e.put(.{ .mov_arg_rax = 2 });
                    try e.load(request.ptr);
                    for ([_]u8{ 3, 13, 61, 51 }) |n| try e.put(.{ .rol_rdi = n });
                    try e.put(.xchg_rbx_rbx);
                    try e.put(.mov_rax_rdx);
                },
                .syscall => |args| {
                    const operands = input.arguments[args.start..][0..args.len];
                    // Linux uses R10 for arg4: syscall overwrites SysV's RCX.
                    // Load the number last since each transfer uses RAX.
                    const registers = if (args.pair != null) operands else operands[1..];
                    for (registers, 0..) |ref, arg| {
                        try e.load(ref);
                        try e.put(if (arg == 3) .mov_r10_rax else .{ .mov_arg_rax = @intCast(arg) });
                    }
                    if (args.pair) |numbers| {
                        try e.put(.{ .mov_eax = numbers[0] });
                        try e.put(.syscall);
                        try e.put(.{ .mov_eax = numbers[1] });
                        try e.put(.xor_rdi_rdi);
                    } else try e.load(operands[0]);
                    try e.put(.syscall);
                },
                inline .divmod, .word_math, .extended_binary, .extended_unary, .extended_mul_add, .extended_cast, .extended_widen, .extended_narrow => |payload, tag| {
                    const args = if (tag == .divmod) payload else payload.args;
                    for (args, 0..) |ref, reg| {
                        try e.load(ref);
                        try e.put(.{ .mov_arg_rax = @intCast(reg) });
                    }
                    if (tag == .word_math) {
                        try e.put(.{ .mov_eax = @bitCast(payload.plan) });
                        try e.put(.{ .mov_arg_rax = 3 });
                    } else if (tag == .divmod) {
                        // __udivmodti4 takes b in RDX:RCX (low:high) and returns RDX:RAX.
                        try e.put(.mov_rax_rdx);
                        try e.put(.or_rax_rcx);
                        try e.put(.{ .jnz_rel8 = 2 });
                        try e.put(.ud2);
                    }
                    try e.put(.{ .call_rel32 = 0 });
                    rel32[relocation] = e.bytes.items.len - 4;
                    relocation += 1;
                },
                .pair_high => try e.put(.mov_rax_rdx),
                .call => |args| {
                    const operands = input.arguments[args.start..][0..args.len];
                    // REP MOVSB clobbers RDI, RSI and RCX. Copy all records
                    // before installing register arguments (including sret).
                    var stack_args: sysv.Arguments = .empty;
                    for (args.abi.memory, 0..) |bytes, arg| {
                        const loc = callArgument(&stack_args, args.abi, arg);
                        if (bytes == 0 or loc != .stack) continue;
                        const offset: i32 = @intCast(e.frame.size - loc.stack * 8);
                        try e.load(operands[arg]);
                        try e.put(.{ .mov_arg_rax = 1 });
                        try e.memory(.{ .lea_reg_rbp = .{ .reg = gp[0], .displacement = -offset } });
                        try e.put(.{ .mov_arg = .{ .index = 3, .value = bytes } });
                        try e.put(.rep_movsb);
                    }
                    var outgoing: sysv.Arguments = .empty;
                    for (operands, 0..) |ref, arg| {
                        const value = input.values[ref];
                        const reg = switch (callArgument(&outgoing, args.abi, arg)) {
                            .gp => |reg| reg,
                            .xmm => |xmm| {
                                if (!args.abi.floats.vectors.isSet(arg)) {
                                    try e.floatOperand(ref, @fromBackingInt(xmm));
                                    continue;
                                }
                                try e.load(ref);
                                try e.loadVector(.word, @fromBackingInt(xmm));
                                continue;
                            },
                            .stack => |stack_index| {
                                if (args.abi.memory.len != 0 and args.abi.memory[arg] != 0) continue;
                                const offset: i32 = @intCast(e.frame.size - stack_index * 8);
                                if (args.abi.floats.snapshots().isSet(arg)) {
                                    // Copy through RAX without disturbing live XMM arguments.
                                    for ([_]i32{ 0, 8 }) |half| {
                                        try e.load(ref);
                                        try e.loadScalar(.qword, .{ .base = 0, .displacement = half });
                                        try e.put(.{ .store_rax_rbp = half - offset });
                                    }
                                    continue;
                                }
                                try e.load(ref);
                                try e.extendAbi(value.width, args.abi.signed.isSet(arg));
                                try e.put(.{ .store_rax_rbp = -offset });
                                continue;
                            },
                        };
                        if (args.abi.memory.len != 0 and args.abi.memory[arg] != 0) {
                            const high = ir.recordHigh(args.abi.memory[arg]).?;
                            try e.load(ref);
                            try e.loadScalar(.qword, .{ .base = 0, .displacement = 0 });
                            try e.put(.{ .mov_arg_rax = reg });
                            try e.load(ref);
                            try e.loadScalar(high, .{ .base = 0, .displacement = 8 });
                            try e.put(.{ .mov_arg_rax = reg + 1 });
                            continue;
                        }
                        const displacement = e.frame.slots[ref];
                        if (e.frame.object(ref)) |d| {
                            try e.memory(.{ .lea_reg_rbp = .{ .reg = gp[reg], .displacement = d } });
                            continue;
                        }
                        // At entry the prologue only saved the incoming GP arguments.
                        // Earlier transfers in this call write distinct destinations.
                        const forwarded = args.abi.memory.len == 0 and index == 0 and offset_before == here and value.kind == .parameter and
                            e.frame.incoming[ref] == .gp and e.frame.incoming[ref].gp == reg;
                        const src: ?u4 = if (forwarded) gp[reg] else if (displacement == 0 and value.kind != .constant)
                            (if (value.kind == .parameter) gp[e.frame.incoming[ref].gp] else 0)
                        else
                            Frame.register(displacement);
                        if (src != null and (value.width == .dword or value.width == .qword)) {
                            if (src.? != gp[reg]) try e.move(ref, src.?, gp[reg]);
                            continue;
                        }
                        switch (value.kind) {
                            .constant => |n| if (n <= std.math.maxInt(u32)) {
                                const bits: u32 = if (args.abi.signed.isSet(arg)) @bitCast(@as(i32, @truncate(value.width.signedValue(n)))) else @intCast(n);
                                try e.put(.{ .mov_arg = .{ .index = reg, .value = bits } });
                            } else {
                                try e.put(.{ .mov_rax = n });
                                try e.put(.{ .mov_arg_rax = reg });
                            },
                            else => switch (value.width) {
                                .byte, .word => try e.memory(.{ .extend_arg = .{
                                    .dst = gp[reg],
                                    .src = if (src) |r| .{ .reg = r } else .{ .rbp = displacement },
                                    .word = value.width == .word,
                                    .signed = args.abi.signed.isSet(arg),
                                } }),
                                .dword => try e.put(.{ .load_arg_rbp = .{ .index = reg, .displacement = displacement } }),
                                .qword => try e.put(.{ .load_arg64_rbp = .{ .index = reg, .displacement = displacement } }),
                            },
                        }
                    }
                    if (args.target) |ref| {
                        // Argument transfers use RAX, so load the callee last.
                        try e.load(ref);
                        try e.put(.call_rax);
                    } else {
                        // SysV AL counts vector registers, after the last argument transfer.
                        if (args.variadic) try e.put(.{ .mov_al = outgoing.xmm });
                        try e.put(.{ .call_rel32 = 0 });
                        rel32[relocation] = e.bytes.items.len - 4;
                        relocation += 1;
                    }
                    if (args.abi.extended_result) |result| {
                        try e.load(result.ptr);
                        // FSTP writes only ten bytes. Keep the pair's padding zero.
                        if (!result.quad) try e.packedOp(.pxor, .xmm0, .xmm0);
                        try e.put(.{ .movdqu_m128_rax_xmm = .xmm0 });
                        if (result.quad) {
                            try e.fromXmm(.qword, .xmm0);
                        } else {
                            try e.put(.fstp_m80_rax);
                            try e.loadScalar(.qword, .{ .base = 0, .displacement = 0 });
                        }
                    } else float = args.abi.floats.result;
                },
                .float_unary => |u| {
                    try e.floatUnary(v.width, u.op, u.operand, rel32, &relocation);
                    float = v.width != .word;
                },
                .mul_add => |args| {
                    for (args, 0..) |arg, reg| {
                        try e.load(arg);
                        if (v.width == .word) try e.put(.{ .mov_arg_rax = @intCast(reg) }) else try e.toXmm(v.width, @fromBackingInt(@as(u3, @intCast(reg))));
                    }
                    try e.put(.{ .call_rel32 = 0 });
                    rel32[relocation] = e.bytes.items.len - 4;
                    relocation += 1;
                    float = v.width != .word;
                },
                .float_binary => |b| if (b.op.libcall(v.width) != null) {
                    rel32[relocation] = try e.floatRemainder(v.width, b.op, b.lhs, b.rhs);
                    relocation += 1;
                } else if (v.width == .word and b.op != .min and b.op != .max) try e.halfBinary(b.op, b.lhs, b.rhs) else {
                    // MIN/MAX choose their source on ties and unordered pairs.
                    // Put lhs there, restoring rhs from RAX only if lhs is NaN.
                    const extrema = b.op == .min or b.op == .max;
                    const paired = floatPair(input.values, start, i) != null;
                    const src = if (extrema or paired or e.inXmm(b.rhs)) null else e.frame.memory(b.rhs);
                    const size: x86.Scalar = if (src != null) size: {
                        try e.floatOperand(b.lhs, .xmm0);
                        break :size if (v.width == .dword) .single else .double;
                    } else try e.floatOperands(b.lhs, b.rhs, extrema, paired, extrema);
                    const restore = extrema and switch (input.values[b.lhs].kind) {
                        .constant => |bits| std.math.isNan(ir.floatValue(v.width, bits)),
                        else => true,
                    };
                    if (restore) {
                        try e.put(.mov_rcx_rax);
                        try e.put(.{ .ucomi_xmm1_xmm1 = size });
                    }
                    const op: x86.ScalarOp = switch (b.op) {
                        .add => .add,
                        .sub => .sub,
                        .mul => .mul,
                        .div => .div,
                        .rem, .mod => unreachable,
                        .min => .min,
                        .max => .max,
                    };
                    if (src) |address| {
                        try e.memory(.{ .scalar_xmm0 = .{ .op = op, .src = address, .wide = size == .double } });
                    } else try e.put(.{ .scalar_xmm0_xmm1 = .{ .size = size, .op = op } });
                    float = !restore and v.width != .word;
                    if (!float) try e.fromXmm(if (v.width == .word) .dword else v.width, .xmm0);
                    if (restore) try e.put(.cmovp_rax_rcx);
                    if (v.width == .word) try e.narrowHalf(.dword);
                },
                .float_compare => |b| {
                    const condition: ?x86.Condition = cond: {
                        if (b.lhs == b.rhs and input.values[b.lhs].width == .dword and (b.op == .eq or b.op == .neq)) {
                            // Only NaNs have magnitude greater than infinity.
                            try e.load(b.lhs);
                            try e.put(.{ .shl_eax = 1 });
                            try e.put(.{ .cmp_eax = 0xff000000 });
                            break :cond if (b.op == .neq) .above else .below_equal;
                        }
                        if (floatImmediate(input.values[b.rhs], b.op)) |inst| {
                            try e.load(b.lhs);
                            try e.put(inst);
                            break :cond if (b.op == .eq) .eq else .ne;
                        }
                        const size = try e.floatOperands(b.lhs, b.rhs, b.op == .gt or b.op == .gte, floatPair(input.values, start, i) != null, false);
                        if (b.op == .eq or b.op == .neq) {
                            try e.put(.{ .cmp_scalar_xmm0_xmm1 = .{ .size = size, .predicate = if (b.op == .eq) .eq else .neq } });
                            try e.fromXmm(.dword, .xmm0);
                            try e.put(.{ .shr_eax = 31 });
                            break :cond null; // Already materialized in AL.
                        }
                        // Compare in reverse so both predicates reject unordered (CF=1).
                        try e.put(.{ .comi_xmm1_xmm0 = size });
                        break :cond if (b.op == .lt or b.op == .gt) .above else .above_equal;
                    };
                    if (condition) |cc| {
                        if (branchesOnPredicate(input.values, block, i, slot)) predicate = cc else try e.put(.{ .setcc_al = cc });
                    }
                },
                .int_from_float => |c| try e.intFromFloat(c.operand, v.width, c.sign, c.reject_nan),
                .float_from_int => |c| {
                    const from = input.values[c.operand].width;
                    const size: x86.Scalar = if (v.width == .dword) .single else .double;
                    try e.load(c.operand);
                    if (from != .qword) {
                        if (c.sign == .signed) try e.signExtend(from) else try e.widen(from);
                    }
                    // Legacy CVTSI2SS/SD merges the upper lanes. Break the
                    // dependency on the previous iteration's scalar result.
                    try e.packedOp(.pxor, .xmm0, .xmm0);
                    try e.put(.{ .cvtsi2scalar_xmm0_rax = size });
                    if (from == .qword and c.sign == .unsigned) {
                        // Above i64 max, halve with a sticky low bit so an odd
                        // value just above a midpoint cannot become a tie.
                        try e.put(.mov_rcx_rax);
                        try e.put(.test_rcx_rcx);
                        try e.put(.{ .jcc_rel32 = .{ .condition = .greater_equal, .displacement = 0 } });
                        const done = e.bytes.items.len;
                        try e.put(.{ .shr_rcx = 1 });
                        try e.put(.{ .and_eax = 1 });
                        try e.put(.or_rax_rcx);
                        try e.put(.{ .cvtsi2scalar_xmm0_rax = size });
                        try e.put(.{ .add_scalar_xmm0_xmm0 = size });
                        try e.bind(done, e.bytes.items.len);
                    }
                    float = v.width != .word;
                },
                .float_cast => |ref| {
                    const from = input.values[ref].width;
                    float = from != .word and v.width != .word;
                    if (float) try e.floatOperand(ref, .xmm0) else try e.load(ref);
                    if (from == .word) {
                        try e.widenHalf(v.width);
                    } else if (v.width == .word) {
                        try e.narrowHalf(from);
                    } else if (v.width == .dword) {
                        try e.put(.cvtsd2ss_xmm0_xmm0);
                    } else {
                        try e.put(.cvtss2sd_xmm0_xmm0);
                    }
                },
                .unary => |u| try e.unary(v.width, u.op, u.operand),
                .bit_count => |c| try e.bitCount(c),
                .shift => |s| try e.emitShift(v.width, s.op, s.operand, s.count),
                .binary => |b| {
                    // A full-width unsigned MUL leaves the upper word in RDX.
                    // Only a MOV can spill the preceding low word in this block.
                    const reuse = b.op == .mul_high and v.width == .qword and i > start and blk: {
                        const prev = input.values[i - 1];
                        if (prev.kind != .binary or prev.width != .qword) break :blk false;
                        const low = prev.kind.binary;
                        break :blk low.op == .mul_wrap and low.bits == 0 and low.lhs == b.lhs and low.rhs == b.rhs;
                    };
                    if (reuse) try e.put(.mov_rax_rdx) else try e.binary(i, facts.arithmetic(i) or reduction.fits(sums, i));
                },
                // Spilling the low result uses MOV, which preserves OF and CF.
                .overflow => |sign| try e.put(.{ .setcc_al = if (sign == .signed) .overflow else .below }),
                .copy => |ref| {
                    // Keep a PC for a standalone copy with a source line.
                    if (slot == 0 and v.line != null) e.spill_end = 0;
                    try e.load(ref);
                },
                .widen => |ref| {
                    try e.load(ref);
                    try e.widen(input.values[ref].width);
                },
                .widen_signed => |ref| {
                    try e.load(ref);
                    try e.signExtend(input.values[ref].width);
                },
                .check_overflow, .check_exact => |ref| {
                    try e.load(ref);
                    try e.put(.mov_rcx_rax);
                    try e.put(.test_rcx_rcx);
                    try e.put(.{ .je_rel8 = 2 });
                    try e.put(.ud2);
                },
                .nonnegative => |ref| {
                    try e.load(ref);
                    if (reduction.fits(sums, i)) {
                        if (v.line) |line| try e.rowAt(offset_before, line);
                    } else {
                        if (v.width != .qword) try e.signExtend(v.width);
                        try e.put(.mov_rcx_rax);
                        try e.put(.test_rcx_rcx);
                        try e.put(.{ .jcc_rel32 = .{ .condition = .greater_equal, .displacement = 2 } });
                        try e.put(.ud2);
                    }
                },
                .narrow_signed => |n| {
                    // The truncated result must sign-extend back to the source bits.
                    try e.load(n.operand);
                    try e.put(.mov_rcx_rax);
                    if (n.bits == @backingInt(v.width)) {
                        try e.signExtend(v.width);
                    } else {
                        try e.put(.{ .shl_rax = 64 - n.bits });
                        try e.put(.{ .sar_rax = 64 - n.bits });
                    }
                    try e.put(switch (input.values[n.operand].width) {
                        .byte => .cmp_al_cl,
                        .word => .cmp_ax_cx,
                        .dword => .cmp_eax_ecx,
                        .qword => .cmp_rax_rcx,
                    });
                    try e.put(.{ .je_rel8 = 2 });
                    try e.put(.ud2);
                },
                .narrow => |n| {
                    try e.load(n.operand);
                    if (n.checked) {
                        const from = input.values[n.operand].width;
                        if (from == .qword) {
                            // TEST clears carry, so JBE accepts exactly zero discarded bits.
                            try e.put(.mov_rcx_rax);
                            try e.put(.{ .shr_rcx = n.bits });
                            try e.put(.test_rcx_rcx);
                        } else {
                            if (from != .dword) try e.widen(from);
                            try e.put(.{ .cmp_eax = @intCast(ir.lowMask(n.bits)) });
                        }
                        try e.put(.{ .jbe_rel8 = 2 });
                        try e.put(.ud2);
                    } else if (n.bits < @backingInt(v.width)) try e.clearPadding(n.bits);
                },
            }
            if (float) { // The result is in XMM0.
                if (Frame.register(slot) != null or (slot == 0 and !keepFloat(input, block, i))) {
                    try e.fromXmm(v.width, .xmm0);
                    if (slot != 0) {
                        try e.store(i);
                        e.keepRax(@intCast(i));
                    }
                } else {
                    if (slot != 0) try e.storeFloat(v.width, .xmm0, .{ .base = 5, .displacement = slot });
                    e.keepXmm(@intCast(i));
                }
            } else if (slot != 0 and v.kind == .trace_push) {
                // A used push has a stack home. Write zero without replacing
                // the status or advertising the zero as forwarded in RAX.
                try e.put(.{ .mov_arg = .{ .index = 3, .value = 0 } });
                try e.memory(.{ .store_reg_rbp = .{ .reg = 1, .displacement = slot, .wide = true } });
            } else if (slot != 0) {
                try e.store(i);
                e.keepRax(@intCast(i));
            }
            if (v.line) |line| {
                // A cast or shift of the value already in RAX can emit nothing.
                if (offset_before == e.bytes.items.len and v.kind != .merge and v.kind != .loop_param)
                    try e.rowAt(offset_before, line)
                else
                    try e.record(offset_before, line);
            }
        }
        start = block.end;
        const exit_offset = e.bytes.items.len;
        // A fallthrough transfer can be the only instruction on its line.
        if (block.line != null and (block.exit == .jump or block.exit == .enter)) e.spill_end = 0;
        switch (block.exit) {
            .trap => try e.put(.ud2),
            .branch => |b| {
                const header = index != 0 and input.blocks[index - 1].exit == .enter;
                if (header) {
                    if (byte_loop.Scan.match(input, input.blocks[index - 1])) |scan| try e.byteScan(b, scan);
                }
                if (header and loopLimit(input, index) != null) {
                    try e.load(b.lhs);
                    try e.put(.{ .load_rcx_rbp = e.frame.limit_slot });
                    try e.put(.cmp_rax_rcx);
                    try e.put(.{ .jcc_rel32 = .{ .condition = .below, .displacement = 0 } });
                    e.link(&patches[b.yes], e.bytes.items.len);
                    try e.loadRcx(b.rhs);
                    try e.put(.cmp_rax_rcx);
                    try e.put(.{ .jcc_rel32 = .{ .condition = .above_equal, .displacement = 0 } });
                    e.link(&patches[b.no], e.bytes.items.len);
                    if (block.line) |line| try e.record(exit_offset, line);
                    const trap = e.bytes.items.len;
                    try e.put(.ud2);
                    if (input.values[block.end].line) |line| try e.record(trap, line);
                    guarded = block.end;
                    tested = b.lhs;
                    continue;
                }
                // CMP leaves the discriminant in RAX on both edges. Only a
                // direct arm with no intervening code can reuse it.
                const live: Emitter.Live = if (predicate) |cc| .{ .predicate = cc } else if (flags) .flags else if (here == exit_offset and guard != null and guard.?.lhs == b.lhs) .lhs else .none;
                var edges = b;
                for ([_]*ir.Ref{ &edges.yes, &edges.no }) |arm| {
                    const to = threadEdge(input, e.frame.slots, block.line, arm.*);
                    // An earlier edge may already lead to this arm.
                    if (to == arm.* or patches[arm.*] != 0) continue;
                    bypass(input, patches, arm.*);
                    arm.* = to;
                }
                if (edges.yes != b.yes or edges.no != b.no) {
                    try e.branch(edges, nextBlock(patches, index), patches, live);
                } else if (booleanMerge(input, index, b)) |invert| {
                    // A float comparison already produced a canonical byte.
                    const lhs = input.values[b.lhs];
                    const rhs = input.values[b.rhs];
                    if (predicate == null and lhs.kind == .float_compare and rhs.kind == .constant and rhs.kind.constant == 0 and
                        b.op == (if (invert) std.math.CompareOperator.eq else .neq) and (block.line == null or block.line == lhs.line))
                    {
                        if (live == .none) try e.load(b.lhs);
                    } else try e.put(.{ .setcc_al = try e.compare(b, invert, live) });
                    // Both edges fall through with the merge value in AL.
                    patches[b.yes] = 0;
                    patches[b.no] = 0;
                    start = input.blocks[b.no].end;
                    index += 2;
                } else {
                    try e.branch(b, index + 1, patches, live);
                    if ((live == .none or live == .lhs) and (b.yes == index + 1 or b.no == index + 1)) tested = b.lhs;
                }
            },
            .jump => |j| {
                const first = input.blocks[j.target - 1].end;
                if (j.len == 1) {
                    try e.load(j.value);
                    const from = input.values[j.value].width;
                    const to = input.values[first].width;
                    if (j.sign_extend) try e.signExtend(from) else if (from != to) try e.widen(from);
                } else for (input.arguments[j.value..][0..j.len], first..) |ref, dst| {
                    // Forward joins always have fresh slots, so copies cannot cycle.
                    try e.load(ref);
                    try e.store(dst);
                }
                const after = try e.jump(j.target, nextBlock(patches, index));
                if (j.len == 0) e.link(&patches[j.target], after) else patches[index] = after;
            },
            .enter, .repeat => |t| {
                if (byte_loop.match(input, block)) |loop| {
                    try e.byteLoop(loop);
                } else if (matchPrefix(input, block, &e.frame)) |loop| {
                    try e.prefix(loop);
                } else try e.loopTransfer(input.blocks[t.target - 1].end, input.arguments[t.start..][0..t.len]);
                if (block.exit == .enter) if (loopLimit(input, t.target)) |len| {
                    // A single loop parameter travels in RAX.
                    if (t.len == 1) try e.put(.mov_r10_rax);
                    try e.load(len);
                    try e.loadRcx(input.blocks[t.target].exit.branch.rhs);
                    try e.put(.cmp_rax_rcx);
                    try e.put(.{ .jbe_rel8 = 3 });
                    try e.put(.mov_rax_rcx);
                    try e.put(.{ .store_rax_rbp = e.frame.limit_slot });
                    if (t.len == 1) try e.put(.mov_rax_r10);
                };
                if (block.exit == .repeat) try e.bind(try e.jump(t.target, index + 1), patches[t.target]);
            },
            .ret => |ref| {
                const float_result = input.floats != null and input.floats.?.result;
                const kept = float_result and input.values[ref].width == input.result and e.inXmm(ref);
                if (!kept) try e.load(ref);
                if (input.result_extension) |sign| try e.extendAbi(input.result, sign == .signed);
                if (float_result and !kept) try e.toXmm(input.result, .xmm0);
                if (input.trace == .owner) try e.put(.{ .load_r15_rbp = e.frame.trace_base + Trace.saved });
                try e.preserve(.loadq);
                if (e.frame.size != 0) try e.put(.{ .add_rsp = e.frame.size });
                try e.put(.pop_rbp);
                try e.put(.ret);
            },
        }
        if (block.line) |line| try e.record(exit_offset, line);
    }
    for (e.traps.items) |trap| {
        const target = e.bytes.items.len;
        try e.bind(trap.offset, target);
        try e.put(.ud2);
        try e.record(target, trap.line_delta);
    }
    return .{ .bytes = e.bytes.items, .rows = e.rows.items, .rel32 = rel32 };
}

test "native boolean merges match Debug Zig for both polarities and preserve distinct lines" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for (std.enums.values(std.math.CompareOperator)) |op| {
        for ([_]bool{ false, true }) |signed| for ([_]bool{ false, true }) |invert| {
            var blocks = [_]ir.Block{
                .{ .end = 2, .line = 1, .exit = .{ .branch = .{ .lhs = 0, .rhs = 1, .op = op, .signed = signed, .yes = 1, .no = 2 } } },
                .{ .end = 3, .exit = .{ .jump = .{ .target = 3, .value = 2 } } },
                .{ .end = 4, .exit = .{ .jump = .{ .target = 3, .value = 3 } } },
                .{ .end = 5, .exit = .{ .ret = 4 } },
            };
            const input: ir.Function = .{
                .values = &.{
                    .{ .width = .byte, .kind = .{ .parameter = 0 } },
                    .{ .width = .byte, .kind = .{ .parameter = 1 } },
                    .{ .width = .byte, .kind = .{ .constant = @intFromBool(!invert) } },
                    .{ .width = .byte, .kind = .{ .constant = @intFromBool(invert) } },
                    .{ .width = .byte, .kind = .{ .merge = .{ .branch = 0, .yes = 1, .no = 2 } } },
                },
                .arguments = &.{},
                .blocks = &blocks,
                .result = .byte,
            };
            try input.validate();
            const code = try emit(arena.allocator(), input);
            blocks[1].line = 2;
            const separate = try emit(arena.allocator(), input);
            try testing.expectEqual(2, separate.rows[1].line_delta);
            try testing.expect(code.bytes.len < separate.bytes.len);
            const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
            defer std.posix.munmap(page);
            @memcpy(page, code.bytes);
            try std.process.protectMemory(page, .{ .read = true, .execute = true });
            const run: *const fn (u8, u8) callconv(.c) u8 = @ptrCast(page.ptr);
            const edges = [_]u8{ 0, 1, 127, 128, 255 };
            for (edges) |a| for (edges) |b| {
                const result = if (signed) std.math.compare(@as(i8, @bitCast(a)), op, @as(i8, @bitCast(b))) else std.math.compare(a, op, b);
                try testing.expectEqual(@as(u8, @intFromBool(result != invert)), run(a, b));
            };
        };
    }
}

test "constant arms skip joins on one source line and keep them on two" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    // status = if (x == 0) one else y; return first (status == 1), either as
    // the boolean itself (SETcc removes both arms) or through more returns.
    for ([_]bool{ false, true }) |boolean| for ([_]u8{ 1, 2, 0 }) |one| {
        var blocks = [_]ir.Block{
            .{ .end = 6, .line = 3, .exit = .{ .branch = .{ .op = .eq, .signed = false, .lhs = 0, .rhs = 2, .yes = 1, .no = 2 } } },
            .{ .end = 6, .exit = .{ .jump = .{ .target = 3, .value = 4 } } },
            .{ .end = 6, .exit = .{ .jump = .{ .target = 3, .value = 1 } } },
            .{ .end = 7, .line = 3, .exit = .{ .branch = .{ .op = .eq, .signed = false, .lhs = 6, .rhs = 3, .yes = 4, .no = 5 } } },
            .{ .end = 7, .exit = if (boolean) .{ .jump = .{ .target = 6, .value = 3 } } else .{ .ret = 3 } },
            .{ .end = 7, .exit = if (boolean) .{ .jump = .{ .target = 6, .value = 2 } } else .{ .ret = 5 } },
            .{ .end = 8, .line = 4, .exit = .{ .ret = 7 } },
        };
        const input: ir.Function = .{
            .values = (&[_]ir.Value{
                .{ .width = .byte, .kind = .{ .parameter = 0 } },
                .{ .width = .byte, .kind = .{ .parameter = 1 } },
                .{ .width = .byte, .kind = .{ .constant = 0 } },
                .{ .width = .byte, .kind = .{ .constant = 1 } },
                .{ .width = .byte, .kind = .{ .constant = one } },
                .{ .width = .byte, .kind = .{ .constant = 9 } },
                .{ .width = .byte, .kind = .{ .merge = .{ .branch = 0, .yes = 1, .no = 2 } } },
                .{ .width = .byte, .kind = .{ .merge = .{ .branch = 3, .yes = 4, .no = 5 } } },
            })[0..if (boolean) 8 else 7],
            .arguments = &.{},
            .blocks = blocks[0..if (boolean) 7 else 6],
            .result = .byte,
        };
        var sizes: [2]usize = undefined;
        for (&sizes, [_]u32{ 3, 5 }) |*size, line| {
            blocks[3].line = line;
            try input.validate();
            const code = try emit(arena.allocator(), input);
            size.* = code.bytes.len;
            // The second line keeps its own test.
            var found = false;
            for (code.rows) |row| found = found or row.line_delta == 5;
            try testing.expectEqual(line == 5, found);
            const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
            defer std.posix.munmap(page);
            @memcpy(page, code.bytes);
            try std.process.protectMemory(page, .{ .read = true, .execute = true });
            const run: *const fn (u8, u8) callconv(.c) u8 = @ptrCast(page.ptr);
            for ([_]u8{ 0, 1, 128 }) |x| for ([_]u8{ 0, 1, 2 }) |y| {
                const status = if (x == 0) one else y;
                try testing.expectEqual(@as(u8, if (status == 1) 1 else if (boolean) 0 else 9), run(x, y));
            };
        }
        try testing.expectEqual(!boolean, sizes[0] < sizes[1]);
    };
}

test "successive immediate tests reuse the discriminant only across an empty arm" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for ([_]bool{ false, true }) |clobber| {
        const input: ir.Function = .{
            .values = &.{
                .{ .width = .byte, .kind = .{ .parameter = 0 } },
                .{ .width = .byte, .kind = .{ .constant = 7 } },
                .{ .width = .byte, .kind = .{ .constant = 8 } },
                .{ .width = .byte, .kind = if (clobber) .{ .copy = 1 } else .{ .constant = 0 } },
            },
            .arguments = &.{},
            .blocks = &.{
                .{ .end = 3, .line = 1, .exit = .{ .branch = .{ .lhs = 0, .rhs = 1, .op = .eq, .signed = false, .yes = 1, .no = 2 } } },
                .{ .end = 3, .exit = .{ .ret = 2 } },
                .{ .end = 4, .line = 2, .exit = .{ .branch = .{ .lhs = 0, .rhs = 2, .op = .eq, .signed = false, .yes = 3, .no = 4 } } },
                .{ .end = 4, .exit = .{ .ret = 1 } },
                .{ .end = 4, .exit = .{ .ret = 0 } },
            },
            .result = .byte,
        };
        try input.validate();
        const code = try emit(arena.allocator(), input);
        try testing.expectEqual(2, code.rows[1].line_delta);
        try testing.expectEqual(!clobber, std.mem.startsWith(u8, code.bytes[code.rows[1].offset..], "\x3c\x08"));
        const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(page);
        @memcpy(page, code.bytes);
        try std.process.protectMemory(page, .{ .read = true, .execute = true });
        const run: *const fn (u8) callconv(.c) u8 = @ptrCast(page.ptr);
        for (0..256) |i| try testing.expectEqual(if (i == 7) 8 else if (i == 8) 7 else i, run(@intCast(i)));
    }
}

test "an index stays in RAX after its bounds check but not after another write" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    // Either 10 * i, or 10 * i after an unrelated sum has replaced RAX. The
    // branch exercises the fallthrough arm and the arm reached by a jump.
    for ([_]bool{ false, true }) |clobber| {
        const input: ir.Function = .{
            .values = &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .parameter = 1 } },
                .{ .width = .qword, .kind = .{ .constant = 10 } },
                .{ .width = .qword, .kind = .{ .constant = 5 } },
                .{ .width = .qword, .line = 2, .kind = .{ .bounds = .{ .index = 0, .len = 1 } } },
                .{ .width = .qword, .line = 2, .kind = if (clobber) .{ .binary = .{ .op = .add_wrap, .lhs = 1, .rhs = 3 } } else .{ .constant = 0 } },
                .{ .width = .qword, .line = 2, .kind = .{ .binary = .{ .op = .mul_wrap, .lhs = 0, .rhs = 2 } } },
                .{ .width = .qword, .kind = .{ .binary = .{ .op = .mul_wrap, .lhs = 0, .rhs = 3 } } },
                .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 0, .rhs = 3 } } },
            },
            .arguments = &.{},
            .blocks = &.{
                .{ .end = 4, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 0, .rhs = 2, .yes = 1, .no = 2 } } },
                .{ .end = 7, .exit = .{ .ret = 6 } },
                .{ .end = 7, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 0, .rhs = 1, .yes = 3, .no = 4 } } },
                .{ .end = 8, .exit = .{ .ret = 7 } },
                .{ .end = 9, .exit = .{ .ret = 8 } },
            },
            .result = .qword,
        };
        try input.validate();
        const code = try emit(arena.allocator(), input);
        const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(page);
        @memcpy(page, code.bytes);
        try std.process.protectMemory(page, .{ .read = true, .execute = true });
        const run: *const fn (u64, u64) callconv(.c) u64 = @ptrCast(page.ptr);
        for ([_]u64{ 0, 1, 9, 10, 11, 1 << 40 }) |i| for ([_]u64{ 10, 11, 1 << 41 }) |len| {
            try testing.expectEqual(if (i < 10) i * 10 else if (i < len) i * 5 else i + 5, run(i, len));
        };
        const guarded = code.bytes[0 .. std.mem.find(u8, code.bytes, "\xc3").? + 1];
        // mov %rdi,%rax runs once for both comparisons and the product.
        try testing.expectEqual(@as(usize, if (clobber) 2 else 1), std.mem.count(u8, guarded, "\x48\x89\xf8"));
    }
}

test "a cast that emits nothing after a bounds check still gives the next trap its line" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    // The index is still in RAX, so neither the truncation nor the shift by
    // zero needs an instruction. The increment has no line of its own.
    for ([_]ir.Value{
        .{ .width = .dword, .line = 3, .kind = .{ .narrow = .{ .operand = 0, .bits = 32, .checked = false } } },
        .{ .width = .qword, .line = 3, .kind = .{ .shift = .{ .op = .left, .operand = 0, .count = 2 } } },
    }) |cast| {
        const input: ir.Function = .{
            .values = &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .parameter = 1 } },
                .{ .width = .byte, .kind = .{ .constant = 0 } },
                .{ .width = cast.width, .kind = .{ .constant = 1 } },
                .{ .width = .qword, .line = 2, .kind = .{ .bounds = .{ .index = 0, .len = 1 } } },
                cast,
                .{ .width = cast.width, .kind = .{ .binary = .{ .op = .add, .lhs = 5, .rhs = 3 } } },
            },
            .arguments = &.{},
            .blocks = &.{.{ .end = 7, .exit = .{ .ret = 6 } }},
            .result = cast.width,
        };
        try input.validate();
        const code = try emit(arena.allocator(), input);
        // The increment's trap is the last cold UD2.
        const last = code.rows[code.rows.len - 1];
        try testing.expectEqual(3, last.line_delta);
        try testing.expectEqual(code.bytes.len - 2, last.offset);
    }
}

test "only a repeated checked read with no escaping result can reuse comparison flags" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    const Case = enum { same, other_offset, volatile_read, stricter, escape };
    for (std.enums.values(Case)) |case| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const input: ir.Function = .{
            .values = &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .parameter = 1 } },
                .{ .width = .qword, .kind = .{ .parameter = 2 } },
                .{ .width = .byte, .kind = .{ .parameter = 3 } },
                .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
                .{ .width = .byte, .kind = .{ .constant = 10 } },
                .{ .width = .byte, .kind = .{ .constant = 20 } },
                .{ .width = .byte, .kind = .{ .constant = 30 } },
                .{ .width = .qword, .line = 11, .kind = .{ .bounds = .{ .index = 1, .len = 2, .inclusive = case == .stricter } } },
                .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 1 } } },
                .{ .width = .byte, .kind = .{ .load = .{ .ptr = 9, .offset = 0 } } },
                .{ .width = .qword, .line = 12, .kind = .{ .bounds = .{ .index = 1, .len = 2 } } },
                .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 1 } } },
                .{ .width = .byte, .kind = .{ .load = .{ .ptr = 12, .offset = @intFromBool(case == .other_offset), .is_volatile = case == .volatile_read } } },
            },
            .arguments = &.{},
            .blocks = &.{
                .{ .end = 11, .exit = .{ .branch = .{ .lhs = 3, .rhs = 10, .op = .lt, .signed = false, .yes = 1, .no = 2 } } },
                .{ .end = 11, .exit = .{ .ret = 5 } },
                .{ .end = 14, .exit = .{ .branch = .{ .lhs = 3, .rhs = 13, .op = .gt, .signed = false, .yes = 3, .no = 4 } } },
                .{ .end = 14, .exit = .{ .ret = if (case == .escape) 13 else 6 } },
                .{ .end = 14, .exit = .{ .ret = 7 } },
            },
            .result = .byte,
        };
        try input.validate();
        const code = try emit(arena.allocator(), input);
        try testing.expectEqual(if (case == .same) @as(usize, 2) else 4, std.mem.count(u8, code.bytes, "\x0f\x0b"));
        const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(page);
        @memcpy(page, code.bytes);
        // Return the failing index instead of taking the Debug trap.
        const trap = std.mem.find(u8, code.bytes, "\x0f\x0b").?;
        @memcpy(page[trap..][0..2], "\xc9\xc3");
        try std.process.protectMemory(page, .{ .read = true, .execute = true });
        const run: *const fn ([*]const u8, usize, usize, u8) callconv(.c) u8 = @ptrCast(page.ptr);
        const bytes = [_]u8{ 0, 7, 9 };
        try testing.expectEqual(3, run(&bytes, 3, 2, 7));
        try testing.expectEqual(10, run(&bytes, 1, 3, 6));
        try testing.expectEqual(30, run(&bytes, 1, 3, 7));
        const expected: u8 = if (case == .other_offset) 30 else if (case == .escape) 7 else 20;
        try testing.expectEqual(expected, run(&bytes, 1, 3, 8));
    }
}

test "native branches compare either operand in RAX or an immediate at its declared width" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for (std.enums.values(ir.Width)) |width| {
        const mask = width.mask();
        const sign = mask / 2 + 1;
        const edges = [_]u64{ 0, 1, 127, 128, sign - 1, sign, mask - 128, mask - 127, mask, 0x7fff_ffff, 0x8000_0000, 0xffff_ffff, 0xffff_ffff_7fff_ffff, 0xffff_ffff_8000_0000 };
        for (0..edges.len + 1) |i| for ([_]bool{ false, true }) |signed| for ([_]bool{ false, true }) |swap| {
            const live = i == edges.len;
            if (!live and edges[i] > mask) continue;
            const input: ir.Function = .{
                .values = &.{
                    .{ .width = width, .kind = .{ .parameter = 0 } },
                    .{ .width = width, .kind = .{ .parameter = 1 } },
                    .{ .width = width, .kind = if (live) .{ .copy = 1 } else .{ .constant = edges[i] } },
                    .{ .width = .byte, .kind = .{ .constant = 1 } },
                    .{ .width = .byte, .kind = .{ .constant = 0 } },
                },
                .arguments = &.{},
                .blocks = &.{
                    .{ .end = 3, .exit = .{ .branch = .{ .lhs = if (swap) 2 else 0, .rhs = if (swap) 0 else 2, .op = .lt, .signed = signed, .yes = 1, .no = 2 } } },
                    .{ .end = 4, .exit = .{ .ret = 3 } },
                    .{ .end = 5, .exit = .{ .ret = 4 } },
                },
                .result = .byte,
            };
            try input.validate();
            const code = try emit(arena.allocator(), input);
            const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
            defer std.posix.munmap(page);
            @memcpy(page, code.bytes);
            try std.process.protectMemory(page, .{ .read = true, .execute = true });
            const run: *const fn (u64, u64) callconv(.c) u8 = @ptrCast(page.ptr);
            // Flipping the sign bit maps signed order to unsigned order.
            const bias = if (signed) sign else 0;
            for (edges) |a| for (edges) |b| {
                const x = (a & mask) ^ bias;
                const y = (if (live) b & mask else edges[i]) ^ bias;
                try std.testing.expectEqual(@as(u8, @intFromBool(if (swap) y < x else x < y)), run(a, b));
            };
        };
    }
}

test "a live sum feeds either side of ADD directly from RAX" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for ([_]bool{ false, true }) |swap| {
        const input: ir.Function = .{
            .values = &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .parameter = 1 } },
                .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 0, .rhs = 1 } } },
                .{ .width = .qword, .line = 7, .kind = .{ .binary = .{ .op = .add, .lhs = if (swap) 0 else 2, .rhs = if (swap) 2 else 0 } } },
            },
            .arguments = &.{},
            .blocks = &.{.{ .end = 4, .exit = .{ .ret = 3 } }},
            .result = .qword,
        };
        try input.validate();
        const code = try emit(arena.allocator(), input);
        // mov %rsi,%rax; add %rdi,%rax; add %rdi,%rax. No intermediate spill.
        try testing.expectEqualSlices(u8, "\x48\x89\xf0\x48\x03\xc7\x48\x03\xc7", code.bytes[4..13]);
        try testing.expectEqual(Row{ .offset = 10, .line_delta = 7 }, code.rows[0]);
    }
}

test "error trace keeps the call status in RAX even when the push result is used" {
    const testing = std.testing;
    const Probe = struct {
        fn status(x: u64) callconv(.c) u64 {
            return x;
        }
    };
    const input: ir.Function = .{
        .trace = .owner,
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
            .{ .width = .qword, .kind = .{ .trace_push = 1 } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 3, .rhs = 1 } } },
        },
        .arguments = &.{0},
        .blocks = &.{
            .{ .end = 3, .exit = .{ .branch = .{ .op = .neq, .signed = false, .lhs = 1, .rhs = 2, .yes = 1, .no = 2 } } },
            .{ .end = 5, .exit = .{ .ret = 4 } },
            .{ .end = 5, .exit = .{ .ret = 1 } },
        },
        .result = .qword,
    };
    try input.validate();
    var slots: [5]i32 = undefined;
    var frame: Frame = .{ .values = input.values, .slots = &slots };
    try frame.plan(input);
    try testing.expectEqual(0, slots[1]);
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const page = try testWrapper(try emit(arena.allocator(), input), @intFromPtr(&Probe.status));
    defer std.posix.munmap(page);
    const run: *const fn (u64) callconv(.c) u64 = @ptrCast(page.ptr);
    for ([_]u64{ 0, 1, 1 << 40, 0xfedcba9876543210 }) |status| try testing.expectEqual(status, run(status));
}

test "native error trace crosses a call, counts dropped PCs and preserves R15" {
    const testing = std.testing;
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const Probe = struct {
        fn check(trace: *std.lang.StackTrace, owner: usize, start: usize, end: usize, pushed: usize, restored: usize, stack: usize) callconv(.c) usize {
            if (@intFromPtr(trace) != owner or trace.index != 33 or trace.instruction_addresses.len != 32) return 0;
            if (pushed != 0 or restored != 0 or stack != 0xface) return 0;
            var last = start;
            for (trace.instruction_addresses) |pc| {
                if (pc <= last or pc >= end) return 0;
                last = pc;
            }
            return 1;
        }
    };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var values: [47]ir.Value = undefined;
    for (values[0..7], 0..) |*v, i| v.* = .{ .width = .qword, .kind = .{ .parameter = @intCast(i) } };
    // Ignore dirty high bits on zero, then save a nonzero index and discard one failure.
    values[3].width = .byte;
    values[4].width = .word;
    values[5].width = .dword;
    values[7] = .{ .width = .qword, .kind = .{ .trace_push = 3 } };
    values[8] = .{ .width = .qword, .kind = .{ .trace_push = 4 } };
    values[9] = .{ .width = .qword, .kind = .trace_save };
    values[10] = .{ .width = .qword, .kind = .{ .trace_push = 5 } };
    values[11] = .{ .width = .qword, .kind = .{ .trace_restore = 9 } };
    values[12] = .{ .width = .qword, .kind = .{ .constant = 1 << 40 } };
    values[13] = .{ .width = .qword, .kind = .{ .trace_push = 12 } };
    for (values[14..45]) |*v| v.* = .{ .width = .qword, .kind = .{ .trace_push = 5 } };
    values[45] = .{ .width = .qword, .kind = .error_trace };
    values[46] = .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 7 } } };
    const child = try emit(arena.allocator(), .{
        .trace = .inherited,
        .values = &values,
        .arguments = &.{ 45, 0, 1, 2, 13, 11, 6 },
        .blocks = &.{.{ .end = 47, .exit = .{ .ret = 46 } }},
        .result = .qword,
    });
    const body = try testWrapper(child, @intFromPtr(&Probe.check));
    defer std.posix.munmap(body);
    const owner = try emit(arena.allocator(), .{
        .trace = .owner,
        .values = &.{
            .{ .width = .qword, .kind = .error_trace },
            .{ .width = .qword, .kind = .{ .constant = @intFromPtr(body.ptr) } },
            .{ .width = .qword, .kind = .{ .constant = @intFromPtr(body.ptr) + child.bytes.len } },
            .{ .width = .qword, .kind = .{ .constant = 0xff00 } },
            .{ .width = .qword, .kind = .{ .constant = 0x100 } },
            .{ .width = .qword, .kind = .{ .constant = 0x10000 } },
            .{ .width = .qword, .kind = .{ .constant = 0xface } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 7 } } },
        },
        .arguments = &.{ 0, 1, 2, 3, 4, 5, 6 },
        .blocks = &.{.{ .end = 8, .exit = .{ .ret = 7 } }},
        .result = .qword,
    });
    const entry = try testWrapper(owner, @intFromPtr(body.ptr));
    defer std.posix.munmap(entry);
    // push r15; mov $42,r15d; call owner; cmp $42,r15; pop r15; je ok; xor eax,eax; ok: ret
    const page = try testWrapper(.{
        .bytes = "\x41\x57\x41\xbf\x2a\x00\x00\x00\xe8\x00\x00\x00\x00\x49\x83\xff\x2a\x41\x5f\x74\x02\x31\xc0\xc3",
        .rows = &.{},
        .rel32 = &.{9},
    }, @intFromPtr(entry.ptr));
    defer std.posix.munmap(page);
    const run: *const fn () callconv(.c) usize = @ptrCast(page.ptr);
    try testing.expectEqual(1, run());
}

test "TLS patches only the LEA displacement in mixed binding order" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const input: ir.Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .data = 0 } },
            .{ .width = .qword, .kind = .{ .tls_address = 1 } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 0 } } },
            .{ .width = .qword, .kind = .{ .tls_address = 3 } },
        },
        .arguments = &.{},
        .blocks = &.{.{ .end = 4, .exit = .{ .ret = 3 } }},
        .result = .qword,
    };
    try input.validate();
    const code = try emit(arena.allocator(), input);
    // GNU as --64: lea foo(%rip), mov %fs:0 + lea tls@tpoff(%rax), call bar, second TLS.
    const tls = "\x64\x48\x8b\x04\x25\x00\x00\x00\x00\x48\x8d\x80\x00\x00\x00\x00";
    try testing.expectEqualSlices(usize, &.{ 7, 23, 28, 44 }, code.rel32);
    try testing.expectEqualSlices(u8, "\x55\x48\x89\xe5\x48\x8d\x05\x00\x00\x00\x00" ++ tls ++ "\xe8\x00\x00\x00\x00" ++ tls ++ "\x5d\xc3", code.bytes);
}

test "checked arithmetic falls through and traps on its own line" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const input: ir.Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .line = 7, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 1 } } },
            .{ .width = .qword, .kind = .{ .constant = 1 } },
            .{ .width = .qword, .line = 9, .kind = .{ .binary = .{ .op = .add_signed, .lhs = 2, .rhs = 3 } } },
        },
        .arguments = &.{},
        .blocks = &.{.{ .end = 5, .line = 10, .exit = .{ .ret = 4 } }},
        .result = .qword,
    };
    try input.validate();
    const code = try emit(arena.allocator(), input);
    try testing.expectStringEndsWith(code.bytes, "\xc3\x0f\x0b\x0f\x0b");
    const page = try std.posix.mmap(null, code.bytes.len + 14, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(page);
    @memcpy(page[0..code.bytes.len], code.bytes);
    // Redirect each UD2 to MOV EAX, line; LEAVE; RET. A swapped target
    // must fail even if both checks still detect overflow.
    for ([_]u32{ 7, 9 }, 0..) |line, i| {
        const offset = code.bytes.len - 4 + i * 2;
        try testing.expectEqual(Row{ .offset = offset, .line_delta = line }, code.rows[code.rows.len - 2 + i]);
        const stub = code.bytes.len + i * 7;
        page[offset] = 0xeb;
        page[offset + 1] = @intCast(stub - offset - 2);
        page[stub] = 0xb8;
        std.mem.writeInt(u32, page[stub + 1 ..][0..4], line, .little);
        @memcpy(page[stub + 5 ..][0..2], "\xc9\xc3");
    }
    try std.process.protectMemory(page, .{ .read = true, .execute = true });
    const run: *const fn (u64, u64) callconv(.c) u64 = @ptrCast(page.ptr);
    try testing.expectEqual(42, run(38, 3));
    try testing.expectEqual(7, run(std.math.maxInt(u64), 1));
    try testing.expectEqual(9, run(std.math.maxInt(i64), 0));
    try testing.expectEqual(std.math.maxInt(i64), run(std.math.maxInt(i64) - 1, 0));
}

test "arithmetic guards match exhaustive byte replay on either branch edge" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const Case = struct { op: ir.Op, signed: bool, limit: u8, amount: u8 };
    for ([_]Case{
        .{ .op = .sub, .signed = false, .limit = 2, .amount = 2 },
        .{ .op = .add, .signed = false, .limit = 253, .amount = 3 },
        .{ .op = .mul, .signed = false, .limit = 16, .amount = 17 },
        .{ .op = .add_signed, .signed = true, .limit = 0, .amount = 127 },
        .{ .op = .sub_signed, .signed = true, .limit = 255, .amount = 127 },
        .{ .op = .mul_signed, .signed = true, .limit = 129, .amount = 255 },
        .{ .op = .add, .signed = true, .limit = 2, .amount = 129 },
    }) |c| {
        for ([_]bool{ false, true }) |reverse| for ([_]bool{ false, true }) |yes| {
            const f: ir.Function = .{
                .values = &.{
                    .{ .width = .byte, .kind = .{ .parameter = 0 } },
                    .{ .width = .byte, .kind = .{ .constant = c.limit } },
                    .{ .width = .byte, .kind = .{ .constant = c.amount } },
                    .{ .width = .byte, .kind = .{ .binary = .{ .op = c.op, .lhs = 0, .rhs = 2 } } },
                },
                .arguments = &.{},
                .blocks = &.{
                    .{ .end = 3, .exit = .{ .branch = .{
                        .op = if (reverse) .gt else .lt,
                        .signed = c.signed,
                        .lhs = @intFromBool(reverse),
                        .rhs = @intFromBool(!reverse),
                        .yes = if (yes) 2 else 1,
                        .no = if (yes) 1 else 2,
                    } } },
                    .{ .end = 3, .exit = .{ .ret = 0 } },
                    .{ .end = 4, .exit = .{ .ret = 3 } },
                },
                .result = .byte,
            };
            const replay = try f.prepareReplay();
            var overflow = false;
            var scratch: [4]u64 = undefined;
            for (0..256) |x| {
                _ = replay.execute(&.{x}, &.{}, &scratch, 2) catch |err| {
                    if (err != error.Overflow) return err;
                    overflow = true;
                };
            }
            const code = try emit(arena.allocator(), f);
            try testing.expectEqual(overflow, std.mem.find(u8, code.bytes, "\x0f\x0b") != null);
        };
    }
}

test "a checked suffix length protects only addition to the same start" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .parameter = 2 } },
        .{ .width = .qword, .kind = .{ .parameter = 3 } },
        .{ .width = .qword, .line = 3, .kind = .{ .binary = .{ .op = .sub, .lhs = 0, .rhs = 1 } } },
        .{ .width = .qword, .line = 5, .kind = .{ .binary = .{ .op = .add, .lhs = 1, .rhs = 2 } } },
    };
    const f: ir.Function = .{
        .values = &values,
        .arguments = &.{},
        .blocks = &.{
            .{ .end = 5, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 2, .rhs = 4, .yes = 1, .no = 2 } } },
            .{ .end = 6, .exit = .{ .ret = 5 } },
            .{ .end = 6, .exit = .{ .ret = 0 } },
        },
        .result = .qword,
    };
    var scratch: [6]u64 = undefined;
    const max = std.math.maxInt(u64);
    for ([_]ir.Op{ .sub, .sub_wrap }) |op| for ([_]ir.Ref{ 1, 3 }) |base| {
        values[4].kind.binary.op = op;
        values[4].kind.binary.rhs = base;
        const code = try emit(arena.allocator(), f);
        const safe = op == .sub and base == 1;
        // Only the checked, matching case traps at the subtraction alone.
        const traps = @as(usize, @intFromBool(op == .sub)) + @intFromBool(!safe);
        try testing.expectEqual(traps, std.mem.count(u8, code.bytes, "\x0f\x0b"));
        try testing.expectEqual(max - 1, try f.execute(&.{ max, max - 2, 1, 0 }, &.{}, &scratch, 2));
        // With wrapping subtraction (3 -% max) == 4. The guarded sum
        // overflows on this input unless the subtraction traps first.
        try testing.expectError(error.Overflow, f.execute(&.{ 3, max, 1, 0 }, &.{}, &scratch, 2));
    };
}

test "a step after joins drops its trap only when a dominating comparison excludes overflow" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    // if (x op limit) { twice: if (y != 0) 1 else 2; return x +- amount; }
    const Case = struct { op: ir.Op, signed: bool, compare: std.math.CompareOperator, lhs: ir.Ref = 0, amount: u8 };
    for ([_]Case{
        .{ .op = .add, .signed = false, .compare = .lt, .amount = 1 },
        .{ .op = .add, .signed = false, .compare = .lt, .amount = 2 },
        .{ .op = .add, .signed = false, .compare = .lte, .amount = 1 },
        .{ .op = .add, .signed = false, .compare = .lt, .lhs = 1, .amount = 1 },
        .{ .op = .sub, .signed = false, .compare = .gt, .amount = 1 },
        .{ .op = .sub, .signed = false, .compare = .gte, .amount = 1 },
        .{ .op = .add_signed, .signed = true, .compare = .lt, .amount = 1 },
        .{ .op = .add_signed, .signed = false, .compare = .lt, .amount = 1 },
        .{ .op = .sub_signed, .signed = true, .compare = .gt, .amount = 1 },
    }) |c| {
        const limit: ir.Ref = 1 - c.lhs;
        const f: ir.Function = .{
            .values = &.{
                .{ .width = .byte, .kind = .{ .parameter = 0 } },
                .{ .width = .byte, .kind = .{ .parameter = 1 } },
                .{ .width = .byte, .kind = .{ .constant = 0 } },
                .{ .width = .byte, .kind = .{ .constant = c.amount } },
                .{ .width = .byte, .kind = .{ .copy = 1 } },
                .{ .width = .byte, .kind = .{ .merge = .{ .branch = 1, .yes = 2, .no = 3 } } },
                .{ .width = .byte, .kind = .{ .copy = 1 } },
                .{ .width = .byte, .kind = .{ .merge = .{ .branch = 4, .yes = 5, .no = 6 } } },
                .{ .width = .byte, .kind = .{ .binary = .{ .op = c.op, .lhs = 0, .rhs = 3 } } },
            },
            .arguments = &.{},
            .blocks = &.{
                .{ .end = 4, .exit = .{ .branch = .{ .op = c.compare, .signed = c.signed, .lhs = c.lhs, .rhs = limit, .yes = 1, .no = 8 } } },
                .{ .end = 4, .exit = .{ .branch = .{ .op = .neq, .signed = false, .lhs = 1, .rhs = 2, .yes = 2, .no = 3 } } },
                .{ .end = 5, .exit = .{ .jump = .{ .target = 4, .value = 4 } } },
                .{ .end = 5, .exit = .{ .jump = .{ .target = 4, .value = 2 } } },
                .{ .end = 6, .exit = .{ .branch = .{ .op = .neq, .signed = false, .lhs = 5, .rhs = 2, .yes = 5, .no = 6 } } },
                .{ .end = 7, .exit = .{ .jump = .{ .target = 7, .value = 6 } } },
                .{ .end = 7, .exit = .{ .jump = .{ .target = 7, .value = 2 } } },
                .{ .end = 9, .exit = .{ .ret = 8 } },
                .{ .end = 9, .exit = .{ .ret = 2 } },
            },
            .result = .byte,
        };
        const replay = try f.prepareReplay();
        var overflow = false;
        var scratch: [9]u64 = undefined;
        for (0..256) |x| for (0..256) |y| {
            _ = replay.execute(&.{ x, y }, &.{}, &scratch, 16) catch |err| {
                if (err != error.Overflow) return err;
                overflow = true;
            };
        };
        const code = try emit(arena.allocator(), f);
        try testing.expectEqual(overflow, std.mem.endsWith(u8, code.bytes, "\x0f\x0b"));
    }
}

test "arithmetic guards require both short-circuit fallbacks to exclude underflow" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    // if (enabled != 0 and x >= 128) { if (enabled != 1) return x - 128; }
    // Independently turn either false arm into true, admitting x == 0.
    for (0..3) |fallback| {
        const f: ir.Function = .{
            .values = &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .parameter = 1 } },
                .{ .width = .qword, .kind = .{ .constant = 0 } },
                .{ .width = .qword, .kind = .{ .constant = 128 } },
                .{ .width = .qword, .kind = .{ .constant = 1 } },
                .{ .width = .qword, .kind = .{ .merge = .{ .branch = 1, .yes = 2, .no = 3 } } },
                .{ .width = .qword, .kind = .{ .merge = .{ .branch = 0, .yes = 4, .no = 5 } } },
                .{ .width = .qword, .line = 19, .kind = .{ .binary = .{ .op = .sub, .lhs = 0, .rhs = 3 } } },
            },
            .arguments = &.{},
            .blocks = &.{
                .{ .end = 5, .exit = .{ .branch = .{ .lhs = 1, .rhs = 2, .op = .neq, .signed = false, .yes = 1, .no = 5 } } },
                .{ .end = 5, .exit = .{ .branch = .{ .lhs = 0, .rhs = 3, .op = .gte, .signed = false, .yes = 2, .no = 3 } } },
                .{ .end = 5, .exit = .{ .jump = .{ .target = 4, .value = 4 } } },
                .{ .end = 5, .exit = .{ .jump = .{ .target = 4, .value = if (fallback == 1) 4 else 2 } } },
                .{ .end = 6, .exit = .{ .jump = .{ .target = 6, .value = 5 } } },
                .{ .end = 6, .exit = .{ .jump = .{ .target = 6, .value = if (fallback == 2) 4 else 2 } } },
                .{ .end = 7, .exit = .{ .branch = .{ .lhs = 6, .rhs = 2, .op = .neq, .signed = false, .yes = 7, .no = 10 } } },
                .{ .end = 7, .exit = .{ .branch = .{ .lhs = 1, .rhs = 4, .op = .neq, .signed = false, .yes = 8, .no = 9 } } },
                .{ .end = 8, .exit = .{ .ret = 7 } },
                .{ .end = 8, .exit = .{ .ret = 0 } },
                .{ .end = 8, .line = 20, .exit = .{ .ret = 0 } },
            },
            .result = .qword,
        };
        try f.validate();
        const code = try emit(arena.allocator(), f);
        try testing.expectEqual(fallback != 0, std.mem.endsWith(u8, code.bytes, "\x0f\x0b"));
        const page = try std.posix.mmap(null, code.bytes.len + 2, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(page);
        @memcpy(page[0..code.bytes.len], code.bytes);
        if (fallback != 0) {
            try testing.expectEqual(Row{ .offset = code.bytes.len - 2, .line_delta = 19 }, code.rows[code.rows.len - 1]);
            @memcpy(page[code.bytes.len - 2 ..][0..4], "\x31\xc0\xc9\xc3");
        }
        try std.process.protectMemory(page, .{ .read = true, .execute = true });
        const run: *const fn (u64, u64) callconv(.c) u64 = @ptrCast(page.ptr);
        for (0..3) |enabled| for ([_]u64{ 7, 127, 128, 129, std.math.maxInt(u64) }) |x| {
            const take = if (enabled == 0) fallback == 2 else x >= 128 or fallback == 1;
            try testing.expectEqual(if (take and enabled != 1) x -| 128 else x, run(x, enabled));
        };
    }
}

test "qword subtraction keeps borrow and uses only sign-extending immediates" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for ([_]u64{ 1, 128, 0x7fff_ffff, 0x8000_0000, 0xffff_ffff_7fff_ffff, 0xffff_ffff_8000_0000 }) |n| {
        const input: ir.Function = .{
            .values = &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .constant = n } },
                .{ .width = .qword, .line = 17, .kind = .{ .binary = .{ .op = .sub, .lhs = 0, .rhs = 1 } } },
            },
            .arguments = &.{},
            .blocks = &.{.{ .end = 3, .line = 18, .exit = .{ .ret = 2 } }},
            .result = .qword,
        };
        try input.validate();
        const code = try emit(arena.allocator(), input);
        const full = n > 0x7fff_ffff and n < 0xffff_ffff_8000_0000;
        try testing.expectEqual(full, std.mem.find(u8, code.bytes, "\x48\xb8") != null);
        const trap = code.rows[code.rows.len - 1];
        try testing.expectEqual(Row{ .offset = code.bytes.len - 2, .line_delta = 17 }, trap);
        try testing.expectStringEndsWith(code.bytes, "\x0f\x0b");
        const page = try std.posix.mmap(null, code.bytes.len + 2, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(page);
        @memcpy(page[0..code.bytes.len], code.bytes);
        // Return zero instead of the wrapped difference on borrow.
        @memcpy(page[trap.offset..][0..4], "\x31\xc0\xc9\xc3");
        try std.process.protectMemory(page, .{ .read = true, .execute = true });
        const run: *const fn (u64) callconv(.c) u64 = @ptrCast(page.ptr);
        try testing.expectEqual(0, run(n - 1));
        try testing.expectEqual(23, run(n + 23));
    }
}

test "constant factors and divisors need no home through the unsigned ECX limit" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for ([_]u64{ 12, 0xffff_ffff, 0x1_0000_0000 }) |n| {
        for ([_]ir.Op{ .mul, .div, .div_trunc_signed }) |op| {
            const input: ir.Function = .{
                .values = &.{
                    .{ .width = .qword, .kind = .{ .parameter = 0 } },
                    .{ .width = .qword, .kind = .{ .constant = n } },
                    .{ .width = .qword, .line = 17, .kind = .{ .binary = .{ .op = op, .lhs = 0, .rhs = 1 } } },
                },
                .arguments = &.{},
                .blocks = &.{.{ .end = 3, .exit = .{ .ret = 2 } }},
                .result = .qword,
            };
            var slots: [3]i32 = undefined;
            var frame: Frame = .{ .values = input.values, .slots = &slots };
            try frame.plan(input);
            if (n < 1 << 32) try testing.expectEqual(0, slots[1]);
            const code = try emit(arena.allocator(), input);
            const page = try std.posix.mmap(null, code.bytes.len + 2, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
            defer std.posix.munmap(page);
            @memcpy(page[0..code.bytes.len], code.bytes);
            if (op == .mul) {
                try testing.expectStringEndsWith(code.bytes, "\x0f\x0b");
                try testing.expectEqual(17, code.rows[code.rows.len - 1].line_delta);
                // Return zero from the trap instead of the nonzero wrapped product.
                @memcpy(page[code.bytes.len - 2 ..][0..4], "\x31\xc0\xc9\xc3");
            }
            try std.process.protectMemory(page, .{ .read = true, .execute = true });
            const run: *const fn (u64) callconv(.c) u64 = @ptrCast(page.ptr);
            if (op == .mul) {
                try testing.expectEqual(7 * n, run(7));
                try testing.expectEqual(0, run(std.math.maxInt(u64)));
            } else try testing.expectEqual(7, run(7 * n + 1));
        }
    }
}

test "stack alignment padding must fit the frame displacement" {
    const testing = std.testing;
    var values = [_]ir.Value{.{ .width = .qword, .kind = .{ .alloc = .{ .size = 0x7fff_eff0, .alignment = 4096 } } }};
    const input: ir.Function = .{
        .values = &values,
        .arguments = &.{},
        .blocks = &.{.{ .end = 1, .exit = .{ .ret = 0 } }},
        .result = .qword,
    };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    // Worst case: 4080 bytes of padding and an eight-byte pointer slot.
    _ = try emit(arena.allocator(), input);
    values[0].kind.alloc.size += 1;
    try testing.expectError(error.FrameTooLarge, emit(arena.allocator(), input));
}

test "cursor windows include the last step but exclude the end index" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    // if (i + 12 <= n) { for (0..3) |_| { check(i + delta); i += 4; } }
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .constant = 12 } },
        .{ .width = .qword, .line = 7, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 2 } } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
        .{ .width = .qword, .kind = .{ .constant = 3 } },
        .{ .width = .qword, .kind = .{ .constant = 1 } },
        .{ .width = .qword, .kind = .{ .constant = 4 } },
        .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 1, .guard = 2, .back = 3 } } },
        .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 1, .guard = 2, .back = 3 } } },
        .{ .width = .qword, .kind = .{ .constant = 3 } },
        .{ .width = .qword, .line = 11, .kind = .{ .binary = .{ .op = .add, .lhs = 8, .rhs = 10 } } },
        .{ .width = .qword, .line = 12, .kind = .{ .bounds = .{ .index = 11, .len = 1 } } },
        .{ .width = .qword, .line = 13, .kind = .{ .binary = .{ .op = .add, .lhs = 8, .rhs = 7 } } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 9, .rhs = 6 } } },
    };
    const input: ir.Function = .{
        .values = &values,
        .arguments = &.{ 0, 4, 13, 14 },
        .blocks = &.{
            .{ .end = 4, .exit = .{ .branch = .{ .op = .lte, .signed = false, .lhs = 3, .rhs = 1, .yes = 1, .no = 5 } } },
            .{ .end = 8, .exit = .{ .enter = .carry(2, 0, 2) } },
            .{ .end = 10, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 9, .rhs = 5, .yes = 3, .no = 4 } } },
            .{ .end = 15, .exit = .{ .repeat = .carry(2, 2, 2) } },
            .{ .end = 15, .exit = .{ .ret = 8 } },
            .{ .end = 15, .exit = .{ .ret = 0 } },
        },
        .result = .qword,
    };
    const max = std.math.maxInt(u64);
    for ([_]u64{ 3, 4, 5 }) |delta| {
        values[10].kind.constant = delta;
        const replay = try input.prepareReplay();
        const code = try emit(arena.allocator(), input);
        const lines: []const u32 = switch (delta) {
            3 => &.{7},
            4 => &.{ 7, 12 },
            else => &.{ 7, 11, 12 },
        };
        try testing.expectEqual(lines.len, std.mem.count(u8, code.bytes, "\x0f\x0b"));
        const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(page);
        @memcpy(page, code.bytes);
        // LEAVE; RET exposes the failing index or wrapped sum in RAX.
        for (lines, code.rows[code.rows.len - lines.len ..]) |line, row| {
            try testing.expectEqual(line, row.line_delta);
            try testing.expectEqualSlices(u8, "\x0f\x0b", page[row.offset..][0..2]);
            @memcpy(page[row.offset..][0..2], "\xc9\xc3");
        }
        try std.process.protectMemory(page, .{ .read = true, .execute = true });
        const run: *const fn (u64, u64) callconv(.c) u64 = @ptrCast(page.ptr);
        var scratch: [values.len]u64 = undefined;
        for ([_]u64{ 2, max - 13, max - 12, max - 11 }) |i| {
            for ([_]u64{ 13, 14, 15, max }) |n| {
                const expected = replay.execute(&.{ i, n }, &.{}, &scratch, 64) catch |err| switch (err) {
                    error.Overflow => if (i > max - 12) i +% 12 else i + 8 +% delta,
                    error.OutOfBounds => i + 8 + delta,
                    else => return err,
                };
                try testing.expectEqual(expected, run(i, n));
            }
        }
    }
    values[2].kind.constant = 11;
    try testing.expect(cursor_window.body(input, 3) == null);
    values[2].kind.constant = 12;
    values[3].kind.binary.op = .add_wrap;
    try testing.expect(cursor_window.body(input, 3) == null);
}

test "a bounded reduction drops its overflow and sign checks one seed below the first overflow" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const n = 300;
    // var sum = seed; for (a[0..n], b[0..n]) |x, y| sum += @intCast((x - y) * (x - y));
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .constant = n } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
        .{ .width = .dword, .kind = .{ .constant = undefined } },
        .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } },
        .{ .width = .dword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } },
        .{ .width = .qword, .line = 1, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 5, .pointer_check = .offset } } },
        .{ .width = .byte, .kind = .{ .load = .{ .ptr = 7, .offset = 0 } } },
        .{ .width = .dword, .kind = .{ .widen = 8 } },
        .{ .width = .qword, .line = 2, .kind = .{ .binary = .{ .op = .add, .lhs = 1, .rhs = 5, .pointer_check = .offset } } },
        .{ .width = .byte, .kind = .{ .load = .{ .ptr = 10, .offset = 0 } } },
        .{ .width = .dword, .kind = .{ .widen = 11 } },
        .{ .width = .dword, .line = 3, .kind = .{ .binary = .{ .op = .sub_signed, .lhs = 9, .rhs = 12 } } },
        .{ .width = .dword, .line = 4, .kind = .{ .binary = .{ .op = .mul_signed, .lhs = 13, .rhs = 13 } } },
        .{ .width = .dword, .line = 5, .kind = .{ .nonnegative = 14 } },
        .{ .width = .dword, .line = 6, .kind = .{ .binary = .{ .op = .add, .lhs = 6, .rhs = 15 } } },
        .{ .width = .qword, .kind = .{ .constant = 1 } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 5, .rhs = 17 } } },
    };
    const input: ir.Function = .{
        .values = &values,
        .arguments = &.{ 3, 4, 18, 16 },
        .blocks = &.{
            .{ .end = 5, .exit = .{ .enter = .carry(1, 0, 2) } },
            .{ .end = 7, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 5, .rhs = 2, .yes = 2, .no = 3 } } },
            .{ .end = values.len, .exit = .{ .repeat = .carry(1, 2, 2) } },
            .{ .end = values.len, .exit = .{ .ret = 6 } },
        },
        .result = .dword,
    };
    var a: [n]u8 = undefined;
    var b: [n]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(0xb52);
    const last = std.math.maxInt(u32) - n * 255 * 255;
    for ([_]u32{ 0, last, last + 1 }) |seed| {
        values[4].kind.constant = seed;
        const replay = try input.prepareReplay();
        const code = try emit(arena.allocator(), input);
        // The addresses keep their checks. Only an unbounded sum keeps its own.
        const checks: usize = if (seed > last) 3 else 2;
        try testing.expectEqual(checks, std.mem.count(u8, code.bytes, "\x0f\x0b"));
        const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(page);
        @memcpy(page, code.bytes);
        if (checks == 3) {
            // LEAVE; RET exposes the wrapped sum in EAX.
            const trap = code.rows[code.rows.len - 1];
            try testing.expectEqual(6, trap.line_delta);
            try testing.expectEqualSlices(u8, "\x0f\x0b", page[trap.offset..][0..2]);
            @memcpy(page[trap.offset..][0..2], "\xc9\xc3");
        }
        try std.process.protectMemory(page, .{ .read = true, .execute = true });
        const run: *const fn ([*]const u8, [*]const u8) callconv(.c) u32 = @ptrCast(page.ptr);
        for (0..8) |round| {
            prng.random().bytes(&a);
            prng.random().bytes(&b);
            // The worst case in both directions, so differences change sign.
            if (round < 2) for (&a, &b, 0..) |*x, *y, i| {
                x.* = if (i % 2 == round) 255 else 0;
                y.* = 255 - x.*;
            };
            var expected: u64 = seed;
            for (a, b) |x, y| expected += std.math.pow(u64, @max(x, y) - @min(x, y), 2);
            try testing.expectEqual(round < 2 and checks == 3, expected > std.math.maxInt(u32));
            try testing.expectEqual(@as(u32, @truncate(expected)), run(&a, &b));
            var cells: [2 * n]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const ptrs = [_]u64{ try mem.input(a, 1), try mem.input(b, 1) };
            var scratch: [values.len]u64 = undefined;
            const replayed = replay.executeMemory(&ptrs, &.{}, &scratch, 2 * n + 4, &mem, &.{});
            if (expected > std.math.maxInt(u32)) try testing.expectError(error.Overflow, replayed) else try testing.expectEqual(expected, try replayed);
        }
    }
}

test "index guards distinguish loop exit from the first out-of-bounds iteration" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const input: ir.Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .parameter = 2 } },
            .{ .width = .qword, .kind = .{ .constant = 1 } },
            .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } },
            .{ .width = .qword, .line = 17, .kind = .{ .bounds = .{ .index = 4, .len = 2 } } },
            .{ .width = .qword, .line = 18, .kind = .{ .bounds = .{ .index = 4, .len = 2 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 6, .rhs = 3 } } },
            .{ .width = .qword, .kind = .{ .constant = 42 } },
        },
        .arguments = &.{ 0, 7 },
        .blocks = &.{
            .{ .end = 4, .exit = .{ .enter = .carry(1, 0, 1) } },
            .{ .end = 5, .line = 12, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 4, .rhs = 1, .yes = 2, .no = 3 } } },
            .{ .end = 8, .exit = .{ .repeat = .carry(1, 1, 1) } },
            .{ .end = 9, .exit = .{ .ret = 8 } },
        },
        .result = .qword,
    };
    const replay = try input.prepareReplay();
    const code = try emit(arena.allocator(), input);
    try testing.expectEqual(1, std.mem.count(u8, code.bytes, "\x0f\x0b"));
    const trap = std.mem.find(u8, code.bytes, "\x0f\x0b").?;
    try testing.expectEqual(Row{ .offset = trap, .line_delta = 17 }, code.rows[1]);
    const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(page);
    @memcpy(page, code.bytes);
    // Observe the failing index in RAX with LEAVE; RET in place of UD2.
    // All normal exits return 42, distinct from every tested index.
    @memcpy(page[trap..][0..2], "\xc9\xc3");
    try std.process.protectMemory(page, .{ .read = true, .execute = true });
    const run: *const fn (u64, u64, u64) callconv(.c) u64 = @ptrCast(page.ptr);
    var scratch: [9]u64 = undefined;
    for (0..5) |start| {
        for (0..5) |stop| {
            for (0..5) |len| {
                const expected = replay.execute(&.{ start, stop, len }, &.{}, &scratch, 64) catch |err| switch (err) {
                    error.OutOfBounds => @max(start, len),
                    else => return err,
                };
                try testing.expectEqual(expected, run(start, stop, len));
            }
        }
    }
}

test "index guards for fixed tables distinguish the last element from the end" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var values = [_]ir.Value{
        .{ .width = .byte, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .constant = 255 } },
        .{ .width = .qword, .kind = .{ .constant = 256 } },
        .{ .width = .qword, .kind = .{ .widen = 0 } },
        .{ .width = .qword, .kind = .{ .bounds = .{ .index = 4, .len = 3 } } },
    };
    const input: ir.Function = .{
        .values = &values,
        .arguments = &.{},
        .blocks = &.{.{ .end = 6, .exit = .{ .ret = 5 } }},
        .result = .qword,
    };
    var scratch: [6]u64 = undefined;
    for ([_]bool{ false, true }) |masked| {
        if (masked) values[4].kind = .{ .binary = .{ .op = .bit_and, .lhs = 1, .rhs = 2 } };
        for ([_]u64{ 256, 255, 254 }) |len| {
            values[3].kind.constant = len;
            for ([_]bool{ false, true }) |inclusive| {
                values[5].kind.bounds.inclusive = inclusive;
                const code = try emit(arena.allocator(), input);
                const result = input.execute(&.{ 255, 511 }, &.{}, &scratch, 8);
                if (len == 256 or (inclusive and len == 255)) {
                    try testing.expectEqual(255, try result);
                    try testing.expectEqual(0, std.mem.count(u8, code.bytes, "\x0f\x0b"));
                } else {
                    try testing.expectError(error.OutOfBounds, result);
                    try testing.expectEqual(1, std.mem.count(u8, code.bytes, "\x0f\x0b"));
                }
            }
        }
    }
}

test "index guards require the right edge, signedness and strictness" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .bounds = .{ .index = 0, .len = 1 } } },
        .{ .width = .qword, .kind = .{ .bounds = .{ .index = 0, .len = 1 } } },
    };
    var blocks = [_]ir.Block{
        .{ .end = 2, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 0, .rhs = 1, .yes = 1, .no = 2 } } },
        .{ .end = 4, .exit = .{ .ret = 3 } },
        .{ .end = 4, .exit = .{ .ret = 1 } },
    };
    const input: ir.Function = .{ .values = &values, .arguments = &.{}, .blocks = &blocks, .result = .qword };
    var scratch: [4]u64 = undefined;
    try testing.expectEqual(1, try input.execute(&.{ 1, 2 }, &.{}, &scratch, 8));
    try testing.expectEqual(0, std.mem.count(u8, (try emit(arena.allocator(), input)).bytes, "\x0f\x0b"));
    const b = &blocks[0].exit.branch;
    b.signed = true;
    try testing.expectError(error.OutOfBounds, input.execute(&.{ std.math.maxInt(u64), 2 }, &.{}, &scratch, 8));
    try testing.expect(!IntegerFacts.forBlock(&input, 1).bounds(2));
    b.signed = false;
    b.op = .lte;
    values[2].kind.bounds.inclusive = true;
    try testing.expectError(error.OutOfBounds, input.execute(&.{ 2, 2 }, &.{}, &scratch, 8));
    try testing.expect(IntegerFacts.forBlock(&input, 1).bounds(2));
    try testing.expect(!IntegerFacts.forBlock(&input, 1).bounds(3));
    std.mem.swap(ir.Ref, &b.yes, &b.no);
    try testing.expectError(error.OutOfBounds, input.execute(&.{ 3, 2 }, &.{}, &scratch, 8));
    try testing.expect(!IntegerFacts.forBlock(&input, 1).bounds(2));
}

test "a forwarded load preserves the line of a synthetic bounds trap" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const input: ir.Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .line = 3, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            .{ .width = .qword, .line = 4, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .bounds = .{ .index = 2, .len = 1 } } },
        },
        .arguments = &.{},
        .blocks = &.{.{ .end = 4, .exit = .{ .ret = 3 } }},
        .result = .qword,
    };
    try input.validate();
    const code = try emit(arena.allocator(), input);
    // The first line starts on MOV (%rdi),%rax, without a pointer copy.
    try testing.expectEqual(3, code.rows[0].line_delta);
    try testing.expectEqualSlices(u8, "\x48\x8b\x07", code.bytes[code.rows[0].offset..][0..3]);
    const trap = std.mem.find(u8, code.bytes, "\x0f\x0b").?;
    var line: u32 = 0;
    for (code.rows) |row| {
        if (row.offset > trap) break;
        line = row.line_delta;
    }
    try testing.expectEqual(4, line);
}

test "index guards for smaller constants preserve the next synthetic trap's line" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const input: ir.Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .constant = 2 } },
            .{ .width = .qword, .kind = .{ .constant = 1 } },
            .{ .width = .qword, .line = 3, .kind = .{ .bounds = .{ .index = 1, .len = 0 } } },
            .{ .width = .qword, .line = 4, .kind = .{ .bounds = .{ .index = 2, .len = 0 } } },
            .{ .width = .qword, .kind = .{ .bounds = .{ .index = 2, .len = 2 } } },
        },
        .arguments = &.{},
        .blocks = &.{.{ .end = 6, .exit = .{ .ret = 0 } }},
        .result = .qword,
    };
    var scratch: [6]u64 = undefined;
    try testing.expectError(error.OutOfBounds, input.execute(&.{3}, &.{}, &scratch, 8));
    const code = try emit(arena.allocator(), input);
    try testing.expectEqual(2, std.mem.count(u8, code.bytes, "\x0f\x0b"));
    try testing.expectEqual(4, code.rows[1].line_delta);
    const first = std.mem.find(u8, code.bytes, "\x0f\x0b").?;
    try testing.expectEqual(Row{ .offset = first, .line_delta = 3 }, code.rows[2]);
    try testing.expectEqual(Row{ .offset = first + 2, .line_delta = 4 }, code.rows[3]);
}

test "scalar leaves reuse short intervals but preserve a late read and checked lines" {
    const testing = std.testing;
    var values: [11]ir.Value = undefined;
    values[0] = .{ .width = .dword, .kind = .{ .parameter = 0 } };
    values[1] = .{ .width = .dword, .kind = .{ .parameter = 1 } };
    // Eight additions of y to x, then add the first partial sum again.
    for (values[2..], 2..) |*v, i| v.* = .{
        .width = .dword,
        .line = @intCast(i),
        .kind = .{ .binary = .{ .op = .add, .lhs = if (i == 2) 0 else @intCast(i - 1), .rhs = if (i == 10) 2 else 1 } },
    };
    const input: ir.Function = .{
        .values = &values,
        .arguments = &.{},
        .blocks = &.{.{ .end = values.len, .exit = .{ .ret = 10 } }},
        .result = .dword,
    };
    try input.validate();
    var slots: [values.len]i32 = undefined;
    var frame: Frame = .{ .values = &values, .slots = &slots };
    try frame.plan(input);
    try testing.expectEqual(0, frame.size);
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const code = try emit(arena.allocator(), input);
    const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(page);
    @memcpy(page, code.bytes);
    // Return the wrapped sum from each trap instead of terminating the test.
    for (code.rows[code.rows.len - 9 ..], 2..) |row, line| {
        try testing.expectEqual(line, row.line_delta);
        try testing.expectEqualSlices(u8, "\x0f\x0b", page[row.offset..][0..2]);
        @memcpy(page[row.offset..][0..2], "\xc9\xc3");
    }
    try std.process.protectMemory(page, .{ .read = true, .execute = true });
    const run: *const fn (u32, u32) callconv(.c) u32 = @ptrCast(page.ptr);
    try testing.expectEqual(2 * 17 + 9 * 5, run(17, 5));
    for (0..8) |i| try testing.expectEqual(2, run(std.math.maxInt(u32) - @as(u32, @intCast(i)) * 3, 3));
}

test "loop updates reuse dead parameter slots but preserve later reads and parallel copies" {
    const testing = std.testing;
    const param: ir.Value = .{ .width = .dword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } };
    // After one trip from (0, 1), return old i + 1, 1 + old i, j + 1, or old i.
    for ([_]ir.Ref{ 2, 1, 3, 4 }, [_]u32{ 1, 1, 2, 0 }) |later, expected| {
        const values = [_]ir.Value{
            .{ .width = .dword, .kind = .{ .constant = 0 } },
            .{ .width = .dword, .kind = .{ .constant = 1 } },
            param,
            param,
            .{ .width = .dword, .kind = .{ .binary = .{ .op = .add, .lhs = 2, .rhs = 1 } } },
            .{ .width = .dword, .kind = .{ .binary = .{ .op = .add, .lhs = later, .rhs = if (later == 1) 2 else 1 } } },
        };
        const input: ir.Function = .{
            .values = &values,
            .arguments = &.{ 0, 1, 4, if (later == 4) 2 else 5 },
            .blocks = &.{
                .{ .end = 2, .exit = .{ .enter = .carry(1, 0, 2) } },
                .{ .end = 4, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 2, .rhs = 1, .yes = 2, .no = 3 } } },
                .{ .end = 6, .exit = .{ .repeat = .carry(1, 2, 2) } },
                .{ .end = 6, .exit = .{ .ret = 3 } },
            },
            .result = .dword,
        };
        try input.validate();
        var slots: [values.len]i32 = undefined;
        var frame: Frame = .{ .values = &values, .slots = &slots };
        try frame.plan(input);
        if (builtin.os.tag == .linux and builtin.cpu.arch == .x86_64) {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const code = try emit(arena.allocator(), input);
            const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
            defer std.posix.munmap(page);
            @memcpy(page, code.bytes);
            try std.process.protectMemory(page, .{ .read = true, .execute = true });
            const run: *const fn () callconv(.c) u32 = @ptrCast(page.ptr);
            try testing.expectEqual(expected, run());
        }
        try testing.expectEqual(later == 3, slots[2] == slots[4]);
        try testing.expectEqual(0, frame.size);
    }
}

test "a scalar leaf keeps the loop counter in a register after exhausting argument registers" {
    const testing = std.testing;
    var values: [9]ir.Value = undefined;
    for (values[0..6], 0..) |*v, i| v.* = .{ .width = .qword, .kind = .{ .parameter = @intCast(i) } };
    values[6] = .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } };
    values[7] = .{ .width = .qword, .kind = .{ .bounds = .{ .index = 6, .len = 5 } } };
    values[8] = .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 7, .rhs = 4 } } };
    const input: ir.Function = .{
        .values = &values,
        .arguments = &.{ 0, 8 },
        .blocks = &.{
            .{ .end = 6, .exit = .{ .enter = .carry(1, 0, 1) } },
            .{ .end = 7, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 6, .rhs = 1, .yes = 2, .no = 3 } } },
            .{ .end = 9, .exit = .{ .repeat = .carry(1, 1, 1) } },
            .{ .end = 9, .exit = .{ .ret = 6 } },
        },
        .result = .qword,
    };
    try input.validate();
    var slots: [values.len]i32 = undefined;
    var homes: [values.len]Frame.Home = undefined;
    var frame: Frame = .{ .values = &values, .slots = &slots, .homes = &homes };
    try frame.plan(input);
    try testing.expect(Frame.register(slots[6]) != null);
}

test "a loop carrying two values merges either step directly into its register counter" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    const Callee = struct {
        fn step(i: u64) callconv(.c) u64 {
            return i + 3;
        }
    };
    // Advance by one on the first trip and by three thereafter.
    const param: ir.Value = .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 5 } } };
    const input: ir.Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
            .{ .width = .qword, .kind = .{ .constant = 1 } },
            param,
            param,
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 4, .rhs = 3 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 2, .len = 1 } } },
            .{ .width = .qword, .kind = .{ .merge = .{ .branch = 2, .yes = 3, .no = 4 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 5, .rhs = 3 } } },
        },
        .arguments = &.{ 0, 2, 4, 8, 9 },
        .blocks = &.{
            .{ .end = 4, .exit = .{ .enter = .carry(1, 0, 2) } },
            .{ .end = 6, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 4, .rhs = 1, .yes = 2, .no = 6 } } },
            .{ .end = 6, .exit = .{ .branch = .{ .op = .eq, .signed = false, .lhs = 5, .rhs = 2, .yes = 3, .no = 4 } } },
            .{ .end = 7, .exit = .{ .jump = .{ .target = 5, .value = 6 } } },
            .{ .end = 8, .exit = .{ .jump = .{ .target = 5, .value = 7 } } },
            .{ .end = 10, .exit = .{ .repeat = .carry(1, 3, 2) } },
            .{ .end = 10, .exit = .{ .ret = 5 } },
        },
        .result = .qword,
    };
    try input.validate();
    var slots: [10]i32 = undefined;
    var homes: [10]Frame.Home = undefined;
    var frame: Frame = .{ .values = input.values, .slots = &slots, .homes = &homes };
    try frame.plan(input);
    try testing.expect(Frame.register(slots[4]) != null);
    try testing.expectEqual(slots[4], slots[8]);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const page = try testWrapper(try emit(arena.allocator(), input), @intFromPtr(&Callee.step));
    defer std.posix.munmap(page);
    const run: *const fn (u64, u64) callconv(.c) u64 = @ptrCast(page.ptr);
    try testing.expectEqual(0, run(13, 13));
    try testing.expectEqual(2, run(13, 15));
    try testing.expectEqual(4, run(0xffff_fffe, 0x100000008));
}

test "nested loops keep their values in callee-saved registers across calls and restore the caller's" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    const Callee = struct {
        fn mix(x: u64) callconv(.c) u64 {
            return x *% 7 +% 1;
        }

        fn model(n: u64, m: u64) u64 {
            const x = n +% m;
            var a: u64 = 1;
            var b: u64 = 0;
            for (0..n) |i| {
                const y = i +% x;
                var c = a;
                var d = b;
                for (0..m) |_| {
                    const sum = c +% y +% d;
                    const next = mix(sum) +% sum;
                    c = d;
                    d = next;
                }
                a = c ^ n;
                b = d;
            }
            return a +% b +% 1;
        }
    };
    const outer: ir.Value = .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 5 } } };
    const inner: ir.Value = .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 2, .guard = 3, .back = 4 } } };
    const input: ir.Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
            .{ .width = .qword, .kind = .{ .constant = 1 } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 0, .rhs = 1 } } },
            outer,
            outer,
            outer,
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 5, .rhs = 4 } } },
            inner,
            inner,
            inner,
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 10, .rhs = 8 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 12, .rhs = 11 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 12, .len = 1 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 14, .rhs = 13 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 9, .rhs = 3 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 5, .rhs = 3 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .xor, .lhs = 10, .rhs = 0 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 6, .rhs = 7 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 19, .rhs = 3 } } },
        },
        .arguments = &.{ 2, 3, 2, 2, 6, 7, 16, 11, 15, 17, 18, 11, 13 },
        .blocks = &.{
            .{ .end = 5, .exit = .{ .enter = .carry(1, 0, 3) } },
            .{ .end = 8, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 5, .rhs = 0, .yes = 2, .no = 6 } } },
            .{ .end = 9, .exit = .{ .enter = .carry(3, 3, 3) } },
            .{ .end = 12, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 9, .rhs = 1, .yes = 4, .no = 5 } } },
            .{ .end = 17, .exit = .{ .repeat = .carry(3, 6, 3) } },
            .{ .end = 19, .exit = .{ .repeat = .carry(1, 9, 3) } },
            .{ .end = 21, .exit = .{ .ret = 20 } },
        },
        .result = .qword,
    };
    try input.validate();
    var slots: [21]i32 = undefined;
    var homes: [21]Frame.Home = undefined;
    var frame: Frame = .{ .values = input.values, .slots = &slots, .homes = &homes };
    try frame.plan(input);
    // Every register is in use, so a wrong interval would lose a value. The
    // two loop-invariant sums have no reads after the loops that repeat them.
    try testing.expectEqual(1 << 3 | 1 << 12 | 1 << 13 | 1 << 14, frame.saved);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const page = try testWrapper(try emit(arena.allocator(), input), @intFromPtr(&Callee.mix));
    defer std.posix.munmap(page);
    // Compare all four registers with RSP after the call. Any change
    // replaces the result with zero.
    const caller = "\x53\x41\x54\x41\x55\x41\x56\x53" ++ // push %rbx, %r12, %r13, %r14, %rbx
        "\x48\x89\xe3\x49\x89\xe4\x49\x89\xe5\x49\x89\xe6" ++ // mov %rsp to each
        "\x49\xbb" ++ std.mem.toBytes(@as(u64, 0)) ++ "\x41\xff\xd3" ++ // mov $body,%r11; call *%r11
        "\x48\x29\xe3\x49\x29\xe4\x49\x29\xe5\x49\x29\xe6" ++ // sub %rsp from each
        "\x4c\x09\xe3\x4c\x09\xeb\x4c\x09\xf3" ++ // or the differences into %rbx
        "\x5b\x41\x5e\x41\x5d\x41\x5c\x5b" ++ // pop in reverse
        "\x74\x02\x31\xc0\xc3"; // je ok; xor %eax,%eax; ok: ret
    const outside = try std.posix.mmap(null, caller.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(outside);
    @memcpy(outside[0..caller.len], caller);
    std.mem.writeInt(u64, outside[22..30], @intFromPtr(page.ptr), .little);
    try std.process.protectMemory(outside, .{ .read = true, .execute = true });
    const run: *const fn (u64, u64) callconv(.c) u64 = @ptrCast(outside.ptr);
    for (0..6) |n| for (0..6) |m| {
        const expected = Callee.model(n, m);
        try testing.expect(expected != 0);
        try testing.expectEqual(expected, run(n, m));
    };
}

test "native unaligned byte equality reduces every lane mask across a call" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    const Probe = struct {
        fn identity(ptr: [*]const u8) callconv(.c) [*]const u8 {
            return ptr;
        }
    };
    var bytes: [35]u8 align(16) = undefined;
    const lhs = bytes[1..17];
    const rhs = bytes[19..35];
    for (lhs, 0..) |*byte, i| byte.* = @intCast(17 * i);
    for (std.enums.values(ir.Reduce)) |op| {
        const f: ir.Function = .{
            .values = &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .parameter = 1 } },
                .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
                .{ .width = .word, .kind = .{ .eq_bytes = .{ .lhs = .{ .kind = .address, .ref = 0 }, .rhs = .{ .kind = .address, .ref = 2 } } } },
                .{ .width = .byte, .kind = .{ .reduce_mask = .{ .mask = 3, .op = op } } },
            },
            .arguments = &.{1},
            .blocks = &.{.{ .end = 5, .exit = .{ .ret = 4 } }},
            .result = .byte,
            .result_extension = .unsigned,
        };
        try f.validate();
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const code = try emit(arena.allocator(), f);
        const page = try testWrapper(code, @intFromPtr(&Probe.identity));
        defer std.posix.munmap(page);
        const run: *const fn ([*]const u8, [*]const u8) callconv(.c) u32 = @ptrCast(page.ptr);
        for (0..65536) |mask| {
            var equal: usize = 0;
            for (lhs, rhs, 0..) |a, *b, i| {
                b.* = if (mask & (@as(usize, 1) << @intCast(i)) == 0) a else a ^ 1;
                equal += @intFromBool(a == b.*);
            }
            const expected = if (op == .And) equal == 16 else equal != 0;
            try testing.expectEqual(@as(u32, @intFromBool(expected)), run(lhs, rhs));
        }
    }
}

test "scalar float chains stay in XMM0 through checked conversion" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    inline for (.{ f32, f64 }, .{ ir.Width.dword, ir.Width.qword }) |F, width| {
        const U = if (F == f32) u32 else u64;
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const code = try emit(arena.allocator(), .{
            .values = &.{
                .{ .width = width, .kind = .{ .parameter = 0 } },
                .{ .width = width, .kind = .{ .constant = @as(U, @bitCast(@as(F, 3))) } },
                .{ .width = width, .kind = .{ .float_binary = .{ .op = .mul, .lhs = 0, .rhs = 1 } } },
                .{ .width = width, .kind = .{ .constant = @as(U, @bitCast(@as(F, 2))) } },
                .{ .width = width, .kind = .{ .float_binary = .{ .op = .sub, .lhs = 2, .rhs = 3 } } },
                .{ .width = width, .kind = .{ .float_binary = .{ .op = .sub, .lhs = 0, .rhs = 4 } } },
                .{ .width = width, .line = 7, .kind = .{ .float_unary = .{ .op = .floor, .operand = 5 } } },
                .{ .width = .dword, .line = 8, .kind = .{ .int_from_float = .{ .operand = 6, .sign = .signed } } },
            },
            .arguments = &.{},
            .blocks = &.{.{ .end = 8, .exit = .{ .ret = 7 } }},
            .result = .dword,
        });
        const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(page);
        @memcpy(page, code.bytes);
        try std.process.protectMemory(page, .{ .read = true, .execute = true });
        const run: *const fn (U) callconv(.c) i32 = @ptrCast(page.ptr);
        try testing.expectEqual(-2, run(@bitCast(@as(F, 1.75)))); // 1.75 - (1.75 * 3 - 2)
        try testing.expectEqual(7, code.rows[0].line_delta);
        try testing.expectEqual(8, code.rows[1].line_delta);
        try testing.expectEqual(2, std.mem.count(u8, code.bytes[code.rows[1].offset..], "\x0f\x0b"));
        try testing.expectEqual(0, std.mem.count(u8, code.bytes, if (F == f32) "\x66\x0f\x7e\xc0" else "\x66\x48\x0f\x7e\xc0"));
    }
}

test "random float chains agree with Zig through spills, memory and either operand" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var rng = std.Random.DefaultPrng.init(412);
    const random = rng.random();
    inline for (.{ f32, f64 }, .{ ir.Width.dword, ir.Width.qword }) |F, width| for (0..400) |_| {
        const U = if (F == f32) u32 else u64;
        const Other = if (F == f32) f64 else f32;
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const x = random.float(F) * 8 - 4;
        const y = random.float(F) + 1;
        var values: std.ArrayList(ir.Value) = .empty;
        var bits: std.ArrayList(u64) = .empty; // Of each value, computed by Zig.
        var floats: std.ArrayList(ir.Ref) = .empty;
        const append = struct {
            fn append(a: Allocator, vs: *std.ArrayList(ir.Value), bs: *std.ArrayList(u64), w: ir.Width, kind: @FieldType(ir.Value, "kind"), n: u64) !ir.Ref {
                try vs.append(a, .{ .width = w, .kind = kind });
                try bs.append(a, n);
                return @intCast(vs.items.len - 1);
            }
        }.append;
        const a = arena.allocator();
        for ([_]F{ x, y }, 0..) |n, i| {
            const n_bits: u64 = @as(U, @bitCast(n));
            try floats.append(a, try append(a, &values, &bits, width, .{ .parameter = @intCast(i) }, n_bits));
        }
        const ptr = try append(a, &values, &bits, .qword, .{ .parameter = 2 }, 0);
        const third: u64 = @as(U, @bitCast(@as(F, 0.75)));
        try floats.append(a, try append(a, &values, &bits, width, .{ .constant = third }, third));
        var model: [2]F = .{ x, y };
        for (0..random.intRangeAtMost(usize, 2, 14)) |_| {
            // Favor the latest result, which is the one a register can hold.
            var refs: [2]ir.Ref = undefined;
            for (&refs) |*ref| ref.* = if (random.boolean()) floats.getLast() else floats.items[random.uintLessThan(usize, floats.items.len)];
            const lhs: F = @bitCast(@as(U, @truncate(bits.items[refs[0]])));
            const rhs: F = @bitCast(@as(U, @truncate(bits.items[refs[1]])));
            const slot = random.uintLessThan(u32, 2);
            const result: struct { @FieldType(ir.Value, "kind"), F } = switch (random.uintLessThan(u8, 9)) {
                0 => .{ .{ .float_binary = .{ .op = .add, .lhs = refs[0], .rhs = refs[1] } }, lhs + rhs },
                1 => .{ .{ .float_binary = .{ .op = .sub, .lhs = refs[0], .rhs = refs[1] } }, lhs - rhs },
                2 => .{ .{ .float_binary = .{ .op = .mul, .lhs = refs[0], .rhs = refs[1] } }, lhs * rhs },
                3 => .{ .{ .float_binary = .{ .op = .max, .lhs = refs[0], .rhs = refs[1] } }, @max(lhs, rhs) },
                4 => .{ .{ .float_unary = .{ .op = .floor, .operand = refs[0] } }, @floor(lhs) },
                5 => result: {
                    const cast: Other = @floatCast(lhs);
                    const ref = try append(a, &values, &bits, if (Other == f32) .dword else .qword, .{ .float_cast = refs[0] }, @as(@Int(.unsigned, @bitSizeOf(Other)), @bitCast(cast)));
                    break :result .{ .{ .float_cast = ref }, @floatCast(cast) };
                },
                6 => result: {
                    const below = lhs < rhs;
                    const ref = try append(a, &values, &bits, .byte, .{ .float_compare = .{ .op = .lt, .lhs = refs[0], .rhs = refs[1] } }, @intFromBool(below));
                    break :result .{ .{ .float_from_int = .{ .operand = ref, .sign = .unsigned } }, if (below) 1 else 0 };
                },
                7 => .{ .{ .load = .{ .ptr = ptr, .offset = slot * 8 } }, model[slot] },
                else => {
                    _ = try append(a, &values, &bits, width, .{ .store = .{ .ptr = ptr, .offset = slot * 8, .value = refs[0] } }, 0);
                    model[slot] = lhs;
                    continue;
                },
            };
            try floats.append(a, try append(a, &values, &bits, width, result[0], @as(U, @bitCast(result[1]))));
        }
        const last = floats.items[floats.items.len - 1 - random.uintLessThan(usize, 2)];
        const f: ir.Function = .{ .values = values.items, .arguments = &.{}, .blocks = &.{.{ .end = @intCast(values.items.len), .exit = .{ .ret = last } }}, .result = width };
        try f.validate();
        const code = try emit(a, f);
        const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(page);
        @memcpy(page, code.bytes);
        try std.process.protectMemory(page, .{ .read = true, .execute = true });
        const run: *const fn (U, U, *[2]u64) callconv(.c) U = @ptrCast(page.ptr);
        var slots = [_]u64{ @as(U, @bitCast(x)), @as(U, @bitCast(y)) };
        errdefer for (f.values, bits.items, 0..) |v, n, i| print("{d}: {any} {x}\n", .{ i, v.kind, n });
        // Both zeros are valid results of @max, so compare values.
        try testing.expectEqual(@as(F, @bitCast(@as(U, @truncate(bits.items[last])))) + 0, @as(F, @bitCast(run(@bitCast(x), @bitCast(y), &slots))) + 0);
        for (model, slots) |expected, actual| try testing.expectEqual(expected + 0, @as(F, @bitCast(@as(U, @truncate(actual)))) + 0);
    };
}

test "float predicate branches preserve unordered results and both source lines" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    const edges = [_]f32{ 0, -0.0, 1, -1, std.math.inf(f32), -std.math.inf(f32), std.math.nan(f32), -std.math.snan(f32), std.math.floatTrueMin(f32) };
    for (std.enums.values(std.math.CompareOperator)) |op| {
        for ([_]bool{ false, true }) |invert| {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            // Equality exercises both the self-test and the signed-zero immediate.
            const self = (op == .eq or op == .neq) and invert;
            const f: ir.Function = .{
                .values = &.{
                    .{ .width = .dword, .kind = .{ .parameter = 0 } },
                    .{ .width = .dword, .kind = .{ .constant = 0 } },
                    .{ .width = .byte, .line = 7, .kind = .{ .float_compare = .{ .op = op, .lhs = 0, .rhs = if (self) 0 else 1 } } },
                    .{ .width = .byte, .kind = .{ .constant = 0 } },
                    .{ .width = .byte, .kind = .{ .constant = 1 } },
                },
                .arguments = &.{},
                .blocks = &.{
                    .{ .end = 5, .line = 8, .exit = .{ .branch = .{ .lhs = 2, .op = if (invert) .eq else .neq, .rhs = 3, .signed = false, .yes = 1, .no = 2 } } },
                    .{ .end = 5, .exit = .{ .ret = 4 } },
                    .{ .end = 5, .exit = .{ .ret = 3 } },
                },
                .result = .byte,
            };
            try f.validate();
            const code = try emit(arena.allocator(), f);
            try testing.expectEqual(7, code.rows[0].line_delta);
            try testing.expectEqual(8, code.rows[1].line_delta);
            try testing.expectEqual(0x0f, code.bytes[code.rows[1].offset]); // Jcc, no CMP AL.
            const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
            defer std.posix.munmap(page);
            @memcpy(page, code.bytes);
            try std.process.protectMemory(page, .{ .read = true, .execute = true });
            const run: *const fn (u32) callconv(.c) u8 = @ptrCast(page.ptr);
            for (edges) |x| try testing.expectEqual(@intFromBool(std.math.compare(x, op, if (self) x else 0) != invert), run(@bitCast(x)));
        }
    }
}

test "scalar floats replay and run natively like Debug Zig, including unordered branches" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var rng = std.Random.DefaultPrng.init(726);
    inline for (.{ f32, f64 }, .{ ir.Width.dword, ir.Width.qword }) |F, width| {
        const U = if (F == f32) u32 else u64;
        const edges = [_]F{ 0, -0.0, 1, -1, 3, -5, std.math.floatMax(F), -std.math.floatMax(F), std.math.inf(F), -std.math.inf(F), std.math.nan(F), std.math.snan(F), std.math.floatTrueMin(F), std.math.floatMin(F) } ++
            (if (F == f64) [_]F{ 0x1.000001p0, 0x1.000003p0, -0x1p-150, 0x1.0000000000001p-150, 0x1.ffffffp127 } else [_]F{});
        const Op = enum { add, sub, mul, div, min, max, eq, neq, lt, lte, gt, gte, cast, from_signed, from_unsigned, sqrt, floor, ceil, trunc, round };
        for (std.enums.values(Op)) |op| {
            const result: ir.Value = switch (op) {
                inline .sqrt, .floor, .ceil, .trunc, .round => |tag| .{ .width = width, .kind = .{ .float_unary = .{ .op = @field(ir.FloatUnary, @tagName(tag)), .operand = 0 } } },
                inline .add, .sub, .mul, .div, .min, .max => |tag| .{ .width = width, .kind = .{ .float_binary = .{ .op = @field(ir.FloatOp, @tagName(tag)), .lhs = 0, .rhs = 2 } } },
                .cast => .{ .width = if (F == f32) .qword else .dword, .kind = .{ .float_cast = 0 } },
                .from_signed, .from_unsigned => .{ .width = width, .kind = .{ .float_from_int = .{ .operand = 0, .sign = if (op == .from_signed) .signed else .unsigned } } },
                inline else => |tag| .{ .width = .byte, .kind = .{ .float_compare = .{ .op = @field(std.math.CompareOperator, @tagName(tag)), .lhs = 0, .rhs = 2 } } },
            };
            const values = [_]ir.Value{
                .{ .width = if (result.kind == .float_from_int) .qword else width, .kind = .{ .parameter = 0 } },
                .{ .width = width, .kind = .{ .parameter = 1 } },
                // Force a live rhs in RAX before loading lhs.
                .{ .width = width, .kind = .{ .copy = 1 } },
                result,
                .{ .width = .byte, .kind = .{ .constant = 0 } },
            };
            const compare = result.width == .byte;
            const f: ir.Function = .{
                .values = if (compare) &values else values[0..4],
                .arguments = &.{},
                .blocks = if (compare) &.{
                    .{ .end = 5, .exit = .{ .branch = .{ .lhs = 3, .op = .neq, .rhs = 4, .signed = false, .yes = 1, .no = 2 } } },
                    .{ .end = 5, .exit = .{ .ret = 3 } },
                    .{ .end = 5, .exit = .{ .ret = 4 } },
                } else &.{.{ .end = 4, .exit = .{ .ret = 3 } }},
                .result = result.width,
                .result_extension = if (compare) .unsigned else null,
            };
            const replay = try f.prepareReplay();
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const code = try emit(arena.allocator(), f);
            if (result.kind == .float_from_int) {
                const convert = if (F == f32) "\xf3\x48\x0f\x2a\xc0" else "\xf2\x48\x0f\x2a\xc0";
                try testing.expect(std.mem.find(u8, code.bytes, "\x66\x0f\xef\xc0" ++ convert) != null);
            }
            const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
            defer std.posix.munmap(page);
            @memcpy(page, code.bytes);
            try std.process.protectMemory(page, .{ .read = true, .execute = true });
            const run: *const fn (u64, u64) callconv(.c) u64 = @ptrCast(page.ptr);
            // Run the same oracle against adjacent memory operands. Both
            // loads must survive, but neither needs a frame slot.
            const pair = if (compare or result.kind == .float_binary) blk: {
                var op_value = result;
                if (compare) op_value.kind.float_compare.lhs = 1 else op_value.kind.float_binary.lhs = 1;
                const loads: ir.Function = .{
                    .values = &.{
                        .{ .width = .qword, .kind = .{ .parameter = 0 } },
                        .{ .width = width, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
                        .{ .width = width, .kind = .{ .load = .{ .ptr = 0, .offset = 8 } } },
                        op_value,
                    },
                    .arguments = &.{},
                    .blocks = &.{.{ .end = 4, .exit = .{ .ret = 3 } }},
                    .result = result.width,
                    .result_extension = f.result_extension,
                };
                try loads.validate();
                const body = try emit(arena.allocator(), loads);
                const mov = if (F == f32) "\xf3\x0f\x10" else "\xf2\x0f\x10";
                try testing.expectEqual(@as(usize, if (op == .min or op == .max) 1 else 2), std.mem.count(u8, body.bytes, mov));
                try testing.expect(!std.mem.startsWith(u8, body.bytes[4..], "\x48\x83\xec"));
                // Returning the predicate through either identity diamond
                // must emit exactly the direct return exercised below.
                if (compare) for ([_]bool{ false, true }) |invert| {
                    var merged = loads;
                    merged.values = &(loads.values[0..4].* ++ [_]ir.Value{
                        .{ .width = .byte, .kind = .{ .constant = 0 } },
                        .{ .width = .byte, .kind = .{ .constant = 1 } },
                        .{ .width = .byte, .kind = .{ .merge = .{ .branch = 0, .yes = 1, .no = 2 } } },
                    });
                    var blocks = [_]ir.Block{
                        .{ .end = 6, .exit = .{ .branch = .{ .lhs = 3, .rhs = 4, .op = if (invert) .eq else .neq, .signed = false, .yes = 1, .no = 2 } } },
                        .{ .end = 6, .exit = .{ .jump = .{ .target = 3, .value = if (invert) 4 else 5 } } },
                        .{ .end = 6, .exit = .{ .jump = .{ .target = 3, .value = if (invert) 5 else 4 } } },
                        .{ .end = 7, .exit = .{ .ret = 6 } },
                    };
                    merged.blocks = &blocks;
                    try merged.validate();
                    try testing.expectEqualSlices(u8, body.bytes, (try emit(arena.allocator(), merged)).bytes);
                    blocks[0].line = 7;
                    const separate = try emit(arena.allocator(), merged);
                    try testing.expectEqual(7, separate.rows[0].line_delta);
                };
                const mem = try std.posix.mmap(null, body.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
                @memcpy(mem, body.bytes);
                try std.process.protectMemory(mem, .{ .read = true, .execute = true });
                break :blk mem;
            } else null;
            defer if (pair) |mem| std.posix.munmap(mem);
            if (op == .eq or op == .neq) for (edges) |rhs| {
                var fixed = values;
                fixed[2].kind = .{ .constant = @as(U, @bitCast(rhs)) };
                var constant = f;
                constant.values = &fixed;
                try constant.validate();
                const body = try emit(arena.allocator(), constant);
                if (rhs == 0 or (F == f32 and !std.math.isNan(rhs))) {
                    try testing.expect(std.mem.find(u8, body.bytes, "\x0f\xc2") == null);
                }
                const mem = try std.posix.mmap(null, body.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
                defer std.posix.munmap(mem);
                @memcpy(mem, body.bytes);
                try std.process.protectMemory(mem, .{ .read = true, .execute = true });
                const check: *const fn (u64, u64) callconv(.c) u64 = @ptrCast(mem.ptr);
                for (edges) |lhs| {
                    const expected = if (op == .eq) lhs == rhs else lhs != rhs;
                    try testing.expectEqual(@as(u64, @intFromBool(expected)), check(@as(U, @bitCast(lhs)), 0));
                }
            };
            var scratch: [5]u64 = undefined;
            const unary = result.kind == .float_unary;
            const below: F = @bitCast(@as(U, @bitCast(@as(F, 0.5))) - 1);
            const unit: F = if (F == f32) 0x1p23 else 0x1p52;
            const inputs = edges ++ [_]F{ below, -below, 0.5, -0.5, 2.5, -2.5, unit - 0.5, unit + 1, -unit - 1, -std.math.floatTrueMin(F) };
            const count = if (unary) inputs.len else edges.len * edges.len;
            for (0..count + 1024) |i| {
                const a: F = if (i >= count) @bitCast(rng.random().int(U)) else if (unary) inputs[i] else edges[i / edges.len];
                const b: F = if (i < edges.len * edges.len) edges[i % edges.len] else @bitCast(rng.random().int(U));
                var args = [_]u64{ @as(U, @bitCast(a)), @as(U, @bitCast(b)) };
                if (result.kind == .float_from_int) {
                    const midpoint = if (F == f32) 0x8000008000000000 else 0x8000000000000400;
                    const ints = [_]u64{ 0, 1, 0x7fffffffffffffff, 0x8000000000000000, midpoint - 1, midpoint, midpoint + 1, 0xffffffffffffffff };
                    args[0] = if (i < ints.len) ints[i] else rng.random().int(u64);
                }
                errdefer print("{s} {s} {x} {x}\n", .{ @typeName(F), @tagName(op), args[0], args[1] });
                const expected: u64 = switch (op) {
                    .sqrt => @as(U, @bitCast(@sqrt(a))),
                    .floor => @as(U, @bitCast(@floor(a))),
                    .ceil => @as(U, @bitCast(@ceil(a))),
                    .trunc => @as(U, @bitCast(@trunc(a))),
                    .round => @as(U, @bitCast(@round(a))),
                    .add => @as(U, @bitCast(a + b)),
                    .sub => @as(U, @bitCast(a - b)),
                    .mul => @as(U, @bitCast(a * b)),
                    .div => @as(U, @bitCast(a / b)),
                    .min => @as(U, @bitCast(@min(a, b))),
                    .max => @as(U, @bitCast(@max(a, b))),
                    .eq => @intFromBool(a == b),
                    .neq => @intFromBool(a != b),
                    .lt => @intFromBool(a < b),
                    .lte => @intFromBool(a <= b),
                    .gt => @intFromBool(a > b),
                    .gte => @intFromBool(a >= b),
                    .cast => if (F == f32) @bitCast(@as(f64, a)) else @as(u32, @bitCast(@as(f32, @floatCast(a)))),
                    .from_signed => @as(U, @bitCast(@as(F, @floatFromInt(@as(i64, @bitCast(args[0])))))),
                    .from_unsigned => @as(U, @bitCast(@as(F, @floatFromInt(args[0])))),
                };
                if (unary) {
                    const folded = if (op != .sqrt and std.math.isNan(a)) args[0] else expected;
                    try testing.expectEqual(folded, ir.floatUnaryBits(result.kind.float_unary.op, width, args[0], true));
                }
                const native = run(args[0], args[1]);
                if (pair) |mem| {
                    const loaded: *const fn (*const [2]u64) callconv(.c) u64 = @ptrCast(mem.ptr);
                    try testing.expectEqual(native, loaded(&args));
                }
                for ([_]u64{ try replay.execute(&args, &.{}, &scratch, 2), native }) |actual| {
                    if (unary or op == .min or op == .max) {
                        try testing.expectEqual(expected, actual);
                    } else if (result.width == .qword and std.math.isNan(@as(f64, @bitCast(expected)))) {
                        try testing.expect(std.math.isNan(@as(f64, @bitCast(actual))));
                    } else if (result.width == .dword and std.math.isNan(@as(f32, @bitCast(@as(u32, @truncate(expected)))))) {
                        try testing.expect(std.math.isNan(@as(f32, @bitCast(@as(u32, @intCast(actual))))));
                    } else try testing.expectEqual(expected, actual);
                }
            }
        }
    }
}

test "native indirect calls preserve register and stack callees and leave the direct relocation alone" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const Callee = struct {
        fn combine(a: u64, b: u64, c: u64, d: u64, e: u64, f: u64, g: u64, h: u64) callconv(.c) u64 {
            return a +% (b *% 3) +% (c *% 5) +% (d *% 7) +% (e *% 11) +% (f *% 13) +% (g *% 17) +% (h *% 19);
        }
        fn invert(n: u64) callconv(.c) u64 {
            return ~n;
        }
        fn double(n: u64) callconv(.c) u64 {
            return n *% 2;
        }
    };
    const Combine = *const @TypeOf(Callee.combine);
    const Unary = *const @TypeOf(Callee.invert);
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var values: [13]ir.Value = undefined;
    for (values[0..10], 0..) |*v, i| v.* = .{ .width = .qword, .kind = .{ .parameter = @intCast(i) } };
    values[10] = .{ .width = .qword, .kind = .{ .call = .{ .target = 0, .start = 0, .len = 8 } } };
    values[11] = .{ .width = .qword, .kind = .{ .call = .{ .target = 9, .start = 8, .len = 1 } } };
    values[12] = .{ .width = .qword, .kind = .{ .call = .{ .start = 9, .len = 1 } } };
    const input: ir.Function = .{
        .values = &values,
        .arguments = &.{ 8, 7, 6, 5, 4, 3, 2, 1, 10, 11 },
        .blocks = &.{.{ .end = 13, .exit = .{ .ret = 12 } }},
        .result = .qword,
    };
    try input.validate();
    const code = try emit(arena.allocator(), input);
    const page = try testWrapper(code, @intFromPtr(&Callee.invert));
    defer std.posix.munmap(page);
    const run: *const fn (Combine, u64, u64, u64, u64, u64, u64, u64, u64, Unary) callconv(.c) u64 = @ptrCast(page.ptr);
    const high = 0xfedc_ba98_7654_3210;
    for ([_]Unary{ &Callee.invert, &Callee.double }) |unary| {
        const expected = Callee.invert(unary(Callee.combine(8, 7, 6, 5, 4, 3, 2, high)));
        try testing.expectEqual(expected, run(&Callee.combine, high, 2, 3, 4, 5, 6, 7, 8, unary));
    }
}

test "a comparison operand survives a clobber on either arm and a store after the join" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const Callee = struct {
        fn check(a: u64, b: u64) callconv(.c) u64 {
            asm volatile ("movl $0, %%r10d; movl $0, %%r11d" ::: .{ .r10 = true, .r11 = true });
            return a -% b;
        }
    };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const input: ir.Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .parameter = 2 } },
            .{ .width = .qword, .kind = .{ .copy = 0 } },
            .{ .width = .qword, .kind = .{ .copy = 1 } },
            // The call consumes both copies and overwrites both registers.
            .{ .width = .qword, .kind = .{ .copy = 0 } },
            .{ .width = .qword, .kind = .{ .copy = 1 } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 5, .rhs = 7 } } },
            // The exact shift saves its result in R10.
            .{ .width = .byte, .kind = .{ .constant = 1 } },
            .{ .width = .qword, .kind = .{ .copy = 0 } },
            .{ .width = .qword, .kind = .{ .shift = .{ .op = .left_exact, .operand = 1, .count = 9 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 10, .rhs = 11 } } },
            .{ .width = .qword, .kind = .{ .merge = .{ .branch = 0, .yes = 1, .no = 2 } } },
            .{ .width = .qword, .kind = .{ .copy = 2 } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 14, .offset = 0, .value = 13 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 3, .rhs = 15 } } },
        },
        .arguments = &.{ 5, 6 },
        .blocks = &.{
            .{ .end = 5, .exit = .{ .branch = .{ .lhs = 3, .rhs = 4, .op = .gt, .signed = false, .yes = 1, .no = 2 } } },
            .{ .end = 9, .exit = .{ .jump = .{ .target = 3, .value = 8 } } },
            .{ .end = 13, .exit = .{ .jump = .{ .target = 3, .value = 12 } } },
            .{ .end = 17, .exit = .{ .ret = 16 } },
        },
        .result = .qword,
    };
    try input.validate();
    const page = try testWrapper(try emit(arena.allocator(), input), @intFromPtr(&Callee.check));
    defer std.posix.munmap(page);
    const run: *const fn (u64, u64, *u64) callconv(.c) u64 = @ptrCast(page.ptr);
    var out: u64 = 0;
    try std.testing.expectEqual(0x300000009, run(0x100000004, 3, &out));
    try std.testing.expectEqual(0x200000005, out);
    try std.testing.expectEqual(26, run(4, 9, &out));
    try std.testing.expectEqual(22, out);
}

test "Debug Zig calls through a SysV wrapper into Debug Zig with three stack arguments" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    const high = 0xfedc_ba98_7654_3210;
    const Callee = struct {
        fn check(a: u8, b: u16, c: u64, d: u64, e: u64, f: u32, g: u16, h: u8, i: u64) callconv(.c) u64 {
            if (a != 209 or b != 50000 or c != high or d != 6 or e != 5 or f != 0x80000004 or g != 300 or h != 202) return 0;
            return i;
        }
    };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const widths = [_]ir.Width{ .qword, .byte, .word, .dword, .qword, .qword, .qword, .word, .byte };
    var values: [10]ir.Value = undefined;
    for (widths, 0..) |width, i| values[i] = .{ .width = width, .kind = .{ .parameter = @intCast(i) } };
    values[9] = .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 9 } } };
    const input: ir.Function = .{
        .values = &values,
        .arguments = &.{ 8, 7, 6, 5, 4, 3, 2, 1, 0 },
        .blocks = &.{.{ .end = 10, .exit = .{ .ret = 9 } }},
        .result = .qword,
    };
    try input.validate();
    const code = try emit(arena.allocator(), input);
    const page = try testWrapper(code, @intFromPtr(&Callee.check));
    defer std.posix.munmap(page);
    const run: *const fn (u64, u8, u16, u32, u64, u64, u64, u16, u8) callconv(.c) u64 = @ptrCast(page.ptr);
    try testing.expectEqual(high - 1, run(high - 1, 202, 300, 0x80000004, 5, 6, high, 50000, 209));
}

test "GP calls forward intact parameters and RAX until an earlier transfer overwrites them" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const Callee = struct {
        fn check(a: u64, b: u64, c: u64) callconv(.c) u64 {
            return a +% 3 *% b +% 7 *% c;
        }
    };
    const x = 0x1234567800000042;
    const y = 0xabcdef0000000011;
    const sources = [_]u64{ x, y, 17, 0x100000000, x + 17 };
    for (0..125) |n| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const args = [_]ir.Ref{ @intCast(n / 25), @intCast(n / 5 % 5), @intCast(n % 5) };
        const input: ir.Function = .{
            .values = &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .parameter = 1 } },
                .{ .width = .qword, .kind = .{ .constant = sources[2] } },
                .{ .width = .qword, .kind = .{ .constant = sources[3] } },
                .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 0, .rhs = 2 } } },
                .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 3 } } },
            },
            .arguments = &args,
            .blocks = &.{.{ .end = 6, .exit = .{ .ret = 5 } }},
            .result = .qword,
        };
        try input.validate();
        const code = try emit(arena.allocator(), input);
        if (std.mem.eql(ir.Ref, &args, &.{ 0, 1, 4 })) {
            var slots: [6]i32 = undefined;
            var frame: Frame = .{ .values = input.values, .slots = &slots };
            try frame.plan(input);
            for (args) |ref| try std.testing.expectEqual(0, slots[ref]);
        }
        const page = try testWrapper(code, @intFromPtr(&Callee.check));
        defer std.posix.munmap(page);
        const run: *const fn (u64, u64) callconv(.c) u64 = @ptrCast(page.ptr);
        try std.testing.expectEqual(Callee.check(sources[args[0]], sources[args[1]], sources[args[2]]), run(x, y));
    }
}

test "entry call extends narrow arguments in place and from shuffled homes" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    // Supply dirty padding and observe all 32 ABI bits in Debug Zig.
    const Callee = struct {
        fn check(a: i32, b: u32, c: i32, d: u32, e: u32, f: i32) callconv(.c) u64 {
            return @intFromBool(a == -2 and b == 0x8123 and c == -128 and d == 0xed and e == 0x80 and f == -32767);
        }
    };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var abi: ir.CallAbi = .{ .floats = .empty, .signed = .empty, .extended_result = null };
    for ([_]usize{ 0, 2, 5 }) |i| abi.signed.set(i);
    var values: [7]ir.Value = undefined;
    for ([_]ir.Width{ .byte, .word, .byte, .byte, .byte, .word }, 0..) |width, i| {
        values[i] = .{ .width = width, .kind = .{ .parameter = @intCast(i) } };
    }
    values[6] = .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 6, .abi = &abi } } };
    const input: ir.Function = .{
        .values = &values,
        .arguments = &.{ 0, 1, 4, 2, 4, 5 },
        .blocks = &.{.{ .end = 7, .exit = .{ .ret = 6 } }},
        .result = .qword,
    };
    try input.validate();
    const page = try testWrapper(try emit(arena.allocator(), input), @intFromPtr(&Callee.check));
    defer std.posix.munmap(page);
    const run: *const fn (u32, u32, u32, u32, u32, u32) callconv(.c) u64 = @ptrCast(page.ptr);
    try std.testing.expectEqual(1, run(0x1234fe, 0xabcd8123, 0xffffeded, 0, 0x123480, 0x12348001));
}

fn testShuffle(abi: ir.FloatAbi, order: []const ir.Ref, callee: usize) ![]align(std.heap.page_size_min) u8 {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const len: u8 = @intCast(order.len);
    var values: [ir.max_arguments + 1]ir.Value = undefined;
    for (values[0..len], 0..) |*v, i| v.* = .{ .width = .qword, .kind = .{ .parameter = @intCast(i) } };
    const call_abi: ir.CallAbi = .{ .floats = abi, .signed = .empty, .extended_result = null };
    values[len] = .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = len, .abi = &call_abi } } };
    const input: ir.Function = .{
        .values = values[0 .. len + 1],
        .arguments = order,
        .blocks = &.{.{ .end = len + 1, .exit = .{ .ret = len } }},
        .result = .qword,
        .floats = abi,
    };
    try input.validate();
    return testWrapper(try emit(arena.allocator(), input), callee);
}

test "Debug Zig and bs2 advance the same VaList across both register boundaries" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    const Callee = struct {
        fn check(ap: *std.lang.VaList, reg: u64, last: u64) callconv(.c) u64 {
            if (@as(f64, @bitCast(reg)) != 7 or @as(f64, @bitCast(last)) != 9.25) return 1;
            if (@cVaArg(ap, u64) != 17) return 2;
            return @cVaArg(ap, u64);
        }
    };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var abi: ir.FloatAbi = .empty;
    abi.setScalar(0);
    var values: [17]ir.Value = undefined;
    for (values[0..6], 0..) |*v, i| v.* = .{ .width = .qword, .kind = .{ .parameter = @intCast(i) } };
    values[6] = .{ .width = .qword, .kind = .{ .va_start = 6 } };
    for (values[7..16]) |*v| v.* = .{ .width = .qword, .kind = .{ .va_arg_float = 6 } };
    values[16] = .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 3 } } };
    const input: ir.Function = .{
        .values = &values,
        .arguments = &.{ 6, 13, 15 },
        .blocks = &.{.{ .end = 17, .exit = .{ .ret = 16 } }},
        .result = .qword,
        .floats = abi,
    };
    try input.validate();
    const page = try testWrapper(try emit(arena.allocator(), input), @intFromPtr(&Callee.check));
    defer std.posix.munmap(page);
    const run: *const fn (f64, u64, u64, u64, u64, u64, ...) callconv(.c) u64 = @ptrCast(page.ptr);
    try testing.expectEqual(42, run(0, 1, 2, 3, 4, 5, @as(f64, 1), @as(f64, 2), @as(f64, 3), @as(f64, 4), @as(f64, 5), @as(f64, 6), @as(f64, 7), @as(f64, 8), @as(f32, 9.25), @as(u64, 17), @as(u64, 42)));
}

test "Debug Zig exchanges late stack arguments with GP registers before a high SSE slot" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const Callee = struct {
        fn check(
            first: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            sixth: u64,
            seventh: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            _: u64,
            last: u64,
            x: f64,
        ) callconv(.c) u64 {
            return @intFromBool(first == 40 and sixth == 35 and seventh == 34 and last == 1 and x == 41.5);
        }
    };
    var abi: ir.FloatAbi = .empty;
    abi.setScalar(40);
    var order: [41]ir.Ref = undefined;
    for (order[0..40], 0..) |*ref, i| ref.* = @intCast(39 - i);
    order[40] = 40;
    const page = try testShuffle(abi, &order, @intFromPtr(&Callee.check));
    defer std.posix.munmap(page);
    const run: *const @TypeOf(Callee.check) = @ptrCast(page.ptr);
    const testing = std.testing;
    try testing.expectEqual(1, run(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41.5));
}

test "Debug Zig passes binary80 across a stack alignment hole without consuming XMM0" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const Callee = struct {
        fn check(_: u64, _: u64, _: u64, _: u64, _: u64, _: u64, first: u64, x: f80, y: f64, z: f80, last: u64) callconv(.c) u64 {
            if (first != 18 or last != 17 or y != 3.5) return 0;
            if (@as(u80, @bitCast(x)) != 0xc002c000000000000003) return 0;
            return @intFromBool(@as(u80, @bitCast(z)) == 0x3fff8000000000000001);
        }
    };
    var abi: ir.FloatAbi = .empty;
    abi.x87.mask = (1 << 7) | (1 << 9);
    abi.setScalar(8);
    const page = try testShuffle(abi, &.{ 0, 1, 2, 3, 4, 5, 10, 9, 8, 7, 6 }, @intFromPtr(&Callee.check));
    defer std.posix.munmap(page);
    const run: *const @TypeOf(Callee.check) = @ptrCast(page.ptr);
    const testing = std.testing;
    try testing.expectEqual(1, run(11, 12, 13, 14, 15, 16, 17, 0x1.0000000000000002p0, 3.5, -0x1.8000000000000006p3, 18));
}

test "Debug Zig receives two live stack vectors after eight Gpr and eight Sse arguments" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const V = @Vector(16, u8);
    const Callee = struct {
        fn check(_: u64, _: u64, _: u64, _: u64, _: u64, _: u64, _: u64, _: u64, _: V, _: V, _: V, _: V, _: V, _: V, _: V, _: V, lhs: V, rhs: V) callconv(.c) u64 {
            return @intFromBool(lhs[0] == 3 and lhs[15] == 4 and rhs[0] == 1 and rhs[15] == 2);
        }
    };
    var abi: ir.FloatAbi = .empty;
    abi.vectors.mask = 0b11_1111_1111 << 8;
    const page = try testShuffle(abi, &.{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 17, 16 }, @intFromPtr(&Callee.check));
    defer std.posix.munmap(page);
    const run: *const @TypeOf(Callee.check) = @ptrCast(page.ptr);
    const zero: V = @splat(0);
    var a: V = @splat(1);
    var b: V = @splat(3);
    a[15] = 2;
    b[15] = 4;
    const testing = std.testing;
    try testing.expectEqual(1, run(1, 2, 3, 4, 5, 6, 7, 8, zero, zero, zero, zero, zero, zero, zero, zero, a, b));
}

test "Debug Zig checks both sides of a vector shuffle with a stack alignment hole" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const V = @Vector(2, u64);
    const Callee = struct {
        fn check(a: u64, b: u64, c: u64, d: u64, e: u64, f: u64, g: u64, h: u64, i: V, j: V, k: V, l: V, m: V, n: V, o: V, p: V, lhs: V, rhs: V, tail: u64, padded: V, last: f64) callconv(.c) u64 {
            for ([_]u64{ a, b, c, d, e, f, g, h, tail }, 0..) |v, index| {
                if (v != 29 - index) return 0;
            }
            for ([_]V{ i, j, k, l, m, n, o, p, lhs, rhs, padded }, 0..) |v, index| {
                if (v[0] != 11 - index or v[1] != 111 - index) return 0;
            }
            return @intFromBool(last == 31.5);
        }
    };
    var abi: ir.FloatAbi = .empty;
    // Stack words: g h | lhs lhs | rhs rhs | tail hole | padded padded | last.
    abi.vectors.mask = (0b11_1111_1111 << 8) | (1 << 19);
    abi.setScalar(20);
    const page = try testShuffle(abi, &.{ 18, 7, 6, 5, 4, 3, 2, 1, 19, 17, 16, 15, 14, 13, 12, 11, 10, 9, 0, 8, 20 }, @intFromPtr(&Callee.check));
    defer std.posix.munmap(page);
    const run: *const @TypeOf(Callee.check) = @ptrCast(page.ptr);
    const testing = std.testing;
    try testing.expectEqual(1, run(21, 22, 23, 24, 25, 26, 27, 28, .{ 1, 101 }, .{ 2, 102 }, .{ 3, 103 }, .{ 4, 104 }, .{ 5, 105 }, .{ 6, 106 }, .{ 7, 107 }, .{ 8, 108 }, .{ 9, 109 }, .{ 10, 110 }, 29, .{ 11, 111 }, 31.5));
}

pub fn testWrapper(code: Code, callee: usize) ![]align(std.heap.page_size_min) u8 {
    const testing = std.testing;
    try testing.expectEqual(1, code.rel32.len);
    // The Zig function can be outside rel32 range. Check the caller's RSP
    // before jumping to it without disturbing the argument registers or stack.
    const stub = "\x48\x8d\x44\x24\x08\xa8\x0f" ++ // lea 8(%rsp), %rax; test $15, %al
        "\x74\x03\x31\xc0\xc3" ++ // jz aligned; xor %eax, %eax; ret
        "\xff\x25\x00\x00\x00\x00"; // aligned: jmp *0(%rip)
    const end = code.bytes.len;
    const page = try std.posix.mmap(null, end + stub.len + 8, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    errdefer std.posix.munmap(page);
    @memcpy(page[0..end], code.bytes);
    @memcpy(page[end..][0..stub.len], stub);
    std.mem.writeInt(u64, page[end + stub.len ..][0..8], callee, .little);
    const at = code.rel32[0];
    std.mem.writeInt(i32, page[at..][0..4], @intCast(end - at - 4), .little);
    try std.process.protectMemory(page, .{ .read = true, .execute = true });
    return page;
}

test "scalar accesses use register homes as bases without copying the pointers" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const input: ir.Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .byte, .line = 1, .kind = .{ .load = .{ .ptr = 0, .offset = 127 } } },
            .{ .width = .byte, .line = 2, .kind = .{ .store = .{ .ptr = 1, .offset = 128, .value = 2 } } },
        },
        .arguments = &.{},
        .blocks = &.{.{ .end = 4, .exit = .{ .ret = 3 } }},
        .result = .byte,
    };
    try input.validate();
    const code = try emit(arena.allocator(), input);
    // movzbl 127(%rdi), %eax; movb %al, 128(%rsi)
    try std.testing.expectEqualSlices(u8, "\x0f\xb6\x47\x7f\x88\x86\x80\x00\x00\x00", code.bytes[code.rows[0].offset..][0..10]);
}

test "a spilled address feeds the next load directly but survives a call" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const Probe = struct {
        fn change(p: *u64) callconv(.c) u64 {
            p.* += 7;
            return 0;
        }
    };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const input: ir.Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .copy = 0 } },
            .{ .width = .qword, .line = 3, .kind = .{ .load = .{ .ptr = 1, .offset = 0 } } },
            .{ .width = .qword, .line = 4, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
            .{ .width = .qword, .line = 5, .kind = .{ .load = .{ .ptr = 1, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 2, .rhs = 4 } } },
        },
        .arguments = &.{1},
        .blocks = &.{.{ .end = 6, .exit = .{ .ret = 5 } }},
        .result = .qword,
    };
    try input.validate();
    const code = try emit(arena.allocator(), input);
    try std.testing.expectEqual(3, code.rows[0].line_delta);
    try std.testing.expectEqualSlices(u8, "\x48\x8b\x00", code.bytes[code.rows[0].offset..][0..3]);
    const page = try testWrapper(code, @intFromPtr(&Probe.change));
    defer std.posix.munmap(page);
    const run: *const fn (*u64) callconv(.c) u64 = @ptrCast(page.ptr);
    var value: u64 = 0x100000003;
    try std.testing.expectEqual(0x20000000d, run(&value));
}

test "adjacent scalar loads reuse only the exact ordinary access in RAX" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    const Probe = struct {
        fn change(p: *u64) callconv(.c) u64 {
            p.* = 0x1234_5678_9abc_def0;
            return 42;
        }
    };
    const load: ir.Value = .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } };
    const store: ir.Value = .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 2 } } };
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .constant = 99 } },
        load,
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        load,
        store,
        load,
    };
    const input: ir.Function = .{
        .values = &values,
        .arguments = &.{0},
        .blocks = &.{.{ .end = values.len, .exit = .{ .ret = 7 } }},
        .result = .qword,
    };
    const Case = enum { forward, repeat, other_ptr, live_ptr, other_field, volatile_store, volatile_load, atomic, partial };
    for (std.enums.values(Case)) |case| {
        values[5] = load;
        values[6] = store;
        values[7] = load;
        switch (case) {
            .forward => {},
            .repeat => values[6] = load,
            .other_ptr => values[6].kind.store.ptr = 1,
            .live_ptr => {
                values[5].kind = .{ .copy = 1 };
                values[6].kind.store.ptr = 5;
            },
            .other_field => values[6].kind.store.offset = 8,
            .volatile_store => values[6].kind.store.is_volatile = true,
            .volatile_load => values[7].kind.load.is_volatile = true,
            .atomic => values[7].kind = .{ .atomic_load = 0 },
            .partial => values[6] = .{ .width = .byte, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
        }
        try input.validate();
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const code = try emit(arena.allocator(), input);
        const page = try testWrapper(code, @intFromPtr(&Probe.change));
        defer std.posix.munmap(page);
        const run: *const fn (*u64, *u64) callconv(.c) u64 = @ptrCast(page.ptr);
        for ([_]bool{ false, true }) |alias| {
            var words = [2]u64{ 1, 2 };
            const result = run(&words[0], &words[@intFromBool(!alias)]);
            var expected = [2]u64{ 0x1234_5678_9abc_def0, 2 };
            switch (case) {
                .repeat, .partial => {},
                .other_field => expected[1] = 99,
                .other_ptr, .live_ptr => expected[@intFromBool(!alias)] = 99,
                else => expected[0] = 99,
            }
            try testing.expectEqual(expected[0], result);
            try testing.expectEqual(expected, words);
        }
        // mov (%rax),%rax: both sides of the call must read memory.
        const reads: usize = if (case == .forward or case == .repeat or case == .live_ptr) 2 else 3;
        try testing.expectEqual(reads, std.mem.count(u8, code.bytes, "\x48\x8b\x00"));
    }
}

test "small poison stores touch exactly the requested bytes and return the original address" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    for (0..10) |len| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const input: ir.Function = .{
            .values = &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .constant = len } },
                .{ .width = .qword, .kind = .{ .poison = .{ .dst = 0, .bytes = 1 } } },
            },
            .arguments = &.{},
            .blocks = &.{.{ .end = 3, .exit = .{ .ret = 2 } }},
            .result = .qword,
        };
        try input.validate();
        const code = try emit(arena.allocator(), input);
        if (len != 0 and std.math.isPowerOfTwo(len)) try testing.expect(std.mem.find(u8, code.bytes, "\xf3\xaa") == null);
        const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(page);
        @memcpy(page, code.bytes);
        try std.process.protectMemory(page, .{ .read = true, .execute = true });
        const run: *const fn ([*]u8) callconv(.c) [*]u8 = @ptrCast(page.ptr);
        var dst: [12]u8 = @splat(0x55);
        var expected = dst;
        @memset(expected[1..][0..len], 0xaa);
        try testing.expect(run(dst[1..].ptr) == dst[1..].ptr);
        try testing.expectEqualSlices(u8, &expected, &dst);
    }
}

test "byte scans preserve loop state across matches and resume at the checked tail" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    // Keep the last matching index, or maxInt if no byte matched.
    const one: ir.Value = .{ .width = .qword, .kind = .{ .constant = 1 } };
    const param: ir.Value = .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 5 } } };
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .byte, .kind = .{ .parameter = 2 } },
        .{ .width = .qword, .kind = .{ .parameter = 3 } },
        .{ .width = .qword, .kind = .{ .constant = std.math.maxInt(usize) } },
        param,
        param,
        one,
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .mul, .lhs = 5, .rhs = 7 } } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 8, .pointer_check = .offset } } },
        .{ .width = .byte, .kind = .{ .load = .{ .ptr = 9, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .merge = .{ .branch = 2, .yes = 3, .no = 4 } } },
        one,
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 5, .rhs = 12 } } },
    };
    var blocks = [_]ir.Block{
        .{ .end = 5, .exit = .{ .enter = .carry(1, 0, 2) } },
        .{ .end = 7, .exit = .{ .branch = .{ .lhs = 5, .rhs = 1, .op = .lt, .signed = false, .yes = 2, .no = 6 } } },
        .{ .end = 11, .exit = .{ .branch = .{ .lhs = 10, .rhs = 2, .op = .eq, .signed = false, .yes = 3, .no = 4 } } },
        .{ .end = 11, .exit = .{ .jump = .{ .target = 5, .value = 5 } } },
        .{ .end = 11, .exit = .{ .jump = .{ .target = 5, .value = 6 } } },
        .{ .end = 14, .exit = .{ .repeat = .carry(1, 2, 2) } },
        .{ .end = 14, .exit = .{ .ret = 6 } },
    };
    const input: ir.Function = .{ .values = &values, .blocks = &blocks, .arguments = &.{ 3, 4, 13, 11 }, .result = .qword };
    try input.validate();
    const code = try emit(arena.allocator(), input);
    const compare = "\x66\x0f\x74\xc1";
    try testing.expect(std.mem.find(u8, code.bytes, compare) != null);
    const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(page);
    @memcpy(page, code.bytes);
    try std.process.protectMemory(page, .{ .read = true, .execute = true });
    const run: *const fn ([*]const u8, usize, u8, usize) callconv(.c) usize = @ptrCast(page.ptr);
    var bytes: [96]u8 align(128) = @splat(0x80);
    for (0..bytes.len) |i| {
        bytes[i] = 0xff;
        for (0..bytes.len + 1) |len| {
            const start = len % 17;
            const want = std.mem.findScalarLast(u8, bytes[@min(start, len)..len], 0xff);
            try testing.expectEqual(if (want) |k| k + start else std.math.maxInt(usize), run(&bytes, len, 0xff, start));
        }
        if (i % 23 != 0) bytes[i] = 0x80;
    }
    blocks[4].exit.jump.value = 5;
    try testing.expect(std.mem.find(u8, (try emit(arena.allocator(), input)).bytes, compare) == null);
    blocks[4].exit.jump.value = 6;
    values[10].kind.load.is_volatile = true;
    try testing.expect(std.mem.find(u8, (try emit(arena.allocator(), input)).bytes, compare) == null);
}

test "first match before a guard page stops the byte scan" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const one: ir.Value = .{ .width = .qword, .kind = .{ .constant = 1 } };
    const input: ir.Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .byte, .kind = .{ .constant = 0 } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
            .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 4 } } },
            one,
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .mul, .lhs = 4, .rhs = 5 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 6, .pointer_check = .offset } } },
            .{ .width = .byte, .kind = .{ .load = .{ .ptr = 7, .offset = 0 } } },
            one,
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 4, .rhs = 9 } } },
        },
        .arguments = &.{ 3, 10 },
        .blocks = &.{
            .{ .end = 4, .exit = .{ .enter = .carry(1, 0, 1) } },
            .{ .end = 5, .exit = .{ .branch = .{ .lhs = 4, .rhs = 1, .op = .lt, .signed = false, .yes = 2, .no = 5 } } },
            .{ .end = 9, .exit = .{ .branch = .{ .lhs = 8, .rhs = 2, .op = .neq, .signed = false, .yes = 4, .no = 3 } } },
            .{ .end = 9, .exit = .{ .ret = 4 } },
            .{ .end = 11, .exit = .{ .repeat = .carry(1, 1, 1) } },
            .{ .end = 11, .exit = .{ .ret = 4 } },
        },
        .result = .qword,
    };
    try input.validate();
    const code = try emit(arena.allocator(), input);
    try testing.expect(std.mem.find(u8, code.bytes, "\x66\x0f\x74\xc1") != null);
    const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(page);
    @memcpy(page, code.bytes);
    try std.process.protectMemory(page, .{ .read = true, .execute = true });
    const run: *const fn ([*]const u8, usize) callconv(.c) usize = @ptrCast(page.ptr);
    const size = std.heap.pageSize();
    const pages = try std.posix.mmap(null, 2 * size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(pages);
    try std.process.protectMemory(@alignCast(pages[size..]), .{});
    @memset(pages[size - 64 .. size - 1], 0x80);
    for (1..65) |distance| {
        const ptr = pages[size - distance ..].ptr;
        try testing.expectEqual(distance - 1, run(ptr, 80));
        try testing.expectEqual(distance - 1, run(ptr, distance - 1));
    }
}

test "byte comparisons skip only the equal prefix and resume checked indexing" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const one: ir.Value = .{ .width = .qword, .kind = .{ .constant = 1 } };
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .parameter = 2 } },
        .{ .width = .qword, .kind = .{ .copy = 1 } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
        .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 4 } } },
        one,
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .mul, .lhs = 5, .rhs = 6 } } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 7, .pointer_check = .offset } } },
        .{ .width = .byte, .kind = .{ .load = .{ .ptr = 8, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = 8 } } },
        .{ .width = .qword, .line = 2, .kind = .{ .bounds = .{ .index = 5, .len = 11 } } },
        one,
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .mul, .lhs = 5, .rhs = 13 } } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 10, .rhs = 14, .pointer_check = .offset } } },
        .{ .width = .byte, .kind = .{ .load = .{ .ptr = 15, .offset = 0 } } },
        one,
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 5, .rhs = 17 } } },
    };
    const input: ir.Function = .{
        .values = &values,
        .arguments = &.{ 4, 18 },
        .blocks = &.{
            .{ .end = 5, .exit = .{ .enter = .carry(1, 0, 1) } },
            .{ .end = 6, .exit = .{ .branch = .{ .lhs = 5, .rhs = 3, .op = .lt, .signed = false, .yes = 2, .no = 5 } } },
            .{ .end = 17, .exit = .{ .branch = .{ .lhs = 9, .rhs = 16, .op = .neq, .signed = false, .yes = 3, .no = 4 } } },
            .{ .end = 17, .exit = .{ .ret = 5 } },
            .{ .end = 19, .exit = .{ .repeat = .carry(1, 1, 1) } },
            .{ .end = 19, .exit = .{ .ret = 5 } },
        },
        .result = .qword,
    };
    try input.validate();
    const code = try emit(arena.allocator(), input);
    const compare = "\x66\x0f\x74\xc1";
    try testing.expect(std.mem.find(u8, code.bytes, compare) != null);
    const short_compare = "\x44\x0f\xb6\x1c\x01\x45\x3a\x1c\x02";
    try testing.expect(std.mem.find(u8, code.bytes, short_compare) != null);
    const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(page);
    @memcpy(page, code.bytes);
    // Return the failing index instead of trapping on the short right slice.
    const bounds = std.mem.find(u8, code.bytes, "\x0f\x0b").? + 2;
    try testing.expectEqualSlices(u8, "\x0f\x0b", page[bounds..][0..2]);
    @memcpy(page[bounds..][0..2], "\xc9\xc3");
    try std.process.protectMemory(page, .{ .read = true, .execute = true });
    const run: *const fn ([*]const u8, usize, *const []const u8) callconv(.c) usize = @ptrCast(page.ptr);
    const a: [66]u8 align(128) = @splat(0x80);
    var b: [66]u8 align(128) = a;
    for (0..65) |len| {
        const rhs = b[2..][0..len];
        try testing.expectEqual(len, run(a[1..].ptr, len, &rhs));
        try testing.expectEqual(len, run(a[1..].ptr, len + 1, &rhs));
        for (rhs, 0..) |*byte, i| {
            byte.* = 0;
            try testing.expectEqual(i, run(a[1..].ptr, len + 1, &rhs));
            byte.* = 0x80;
        }
    }
    // A mismatch just before a guard page must stop both reads there.
    const size = std.heap.pageSize();
    const pages = try std.posix.mmap(null, 2 * size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(pages);
    try std.process.protectMemory(@alignCast(pages[size..]), .{});
    // A zero-trip loop must not even read the second slice descriptor.
    try testing.expectEqual(0, run(&a, 0, @ptrCast(@alignCast(pages[size..].ptr))));
    for ([_]usize{ 1, 7, 15, 16, 19 }) |remaining| {
        const edge = pages[size - remaining ..][0..64];
        @memset(edge[0 .. remaining - 1], 0x80);
        try testing.expectEqual(remaining - 1, run(edge, 64, &@as([]const u8, &a)));
        try testing.expectEqual(remaining - 1, run(&a, 64, &@as([]const u8, edge)));
    }
    values[16].kind.load.is_volatile = true;
    const volatile_code = try emit(arena.allocator(), input);
    try testing.expect(std.mem.find(u8, volatile_code.bytes, compare) == null);
    try testing.expect(std.mem.find(u8, volatile_code.bytes, short_compare) == null);
}

test "fixed byte loops stream overlaps in order and stop exactly at a guard page" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    const size = std.heap.pageSize();
    const pages = try std.posix.mmap(null, 2 * size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(pages);
    try std.process.protectMemory(@alignCast(pages[size..]), .{});
    const buf = pages[size - 140 .. size];
    for ([_]bool{ false, true }) |swap| for ([_]bool{ false, true }) |from_second| for (0..66) |len| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const one: ir.Value = .{ .width = .qword, .kind = .{ .constant = 1 } };
        var values = [_]ir.Value{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .constant = len } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
            .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } },
            one,
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .mul, .lhs = 4, .rhs = 5 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 6, .pointer_check = .offset } } },
            one,
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .mul, .lhs = 4, .rhs = 8 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 1, .rhs = 9, .pointer_check = .offset } } },
            .{ .width = .byte, .kind = .{ .load = .{ .ptr = 7, .offset = 0 } } },
            .{ .width = .byte, .kind = .{ .load = .{ .ptr = 10, .offset = 0 } } },
            .{ .width = .byte, .kind = .{ .store = .{ .ptr = 7, .offset = 0, .value = 12 } } },
            .{ .width = .byte, .kind = .{ .store = .{ .ptr = 10, .offset = 0, .value = 11 } } },
            one,
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 4, .rhs = if (swap) 15 else 13 } } },
        };
        if (!swap) @memmove(values[12..15], values[14..17]);
        const end: ir.Ref = if (swap) 17 else 15;
        // Start from the second address instead of the first.
        if (from_second) for (values[11 .. end - 2]) |*v| switch (v.kind) {
            inline .load, .store => |*access| access.ptr = if (access.ptr == 7) 10 else 7,
            else => unreachable,
        };
        for (values[4..end]) |*v| v.line = 7;
        const input: ir.Function = .{
            .values = values[0..end],
            .arguments = &.{ 3, end - 1 },
            .blocks = &.{
                .{ .end = 4, .line = 7, .exit = .{ .enter = .carry(1, 0, 1) } },
                .{ .end = 5, .line = 7, .exit = .{ .branch = .{ .lhs = 4, .rhs = 2, .op = .lt, .signed = false, .yes = 2, .no = 3 } } },
                .{ .end = end, .line = 7, .exit = .{ .repeat = .carry(1, 1, 1) } },
                .{ .end = end, .line = 9, .exit = .{ .ret = 4 } },
            },
            .result = .qword,
        };
        try input.validate();
        const code = try emit(arena.allocator(), input);
        if (len == 24) {
            try testing.expect(std.mem.find(u8, code.bytes, "\xf2\x0f\x10\x41\x10") != null); // movsd 16(%rcx),%xmm0
            try testing.expectEqual(7, code.rows[0].line_delta);
            try testing.expectEqual(9, code.rows[1].line_delta);
            values[11].kind.load.is_volatile = true;
            try testing.expect(byte_loop.match(input, input.blocks[0]) == null);
            values[11].kind.load.is_volatile = false;
            values[11].line = 8;
            try testing.expect(byte_loop.match(input, input.blocks[0]) == null);
        }
        const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(page);
        @memcpy(page, code.bytes);
        try std.process.protectMemory(page, .{ .read = true, .execute = true });
        const run: *const fn ([*]u8, [*]u8) callconv(.c) usize = @ptrCast(page.ptr);
        // One view ends at the inaccessible page. Sweep both directions
        // through identical, partially overlapping, adjacent and gapped views.
        for (0..len + 3) |gap| for ([_]bool{ false, true }) |reverse| {
            const a = buf.len - len - if (reverse) 0 else gap;
            const b = buf.len - len - if (reverse) gap else 0;
            for (buf, 0..) |*byte, i| byte.* = @truncate(i * 37);
            var expected = buf[0..140].*;
            for (0..len) |i| {
                const old = expected[a + i];
                if (swap) expected[a + i] = expected[b + i];
                expected[b + i] = old;
            }
            const views = if (from_second) [_]usize{ b, a } else [_]usize{ a, b };
            try testing.expectEqual(len, run(buf[views[0]..].ptr, buf[views[1]..].ptr));
            try testing.expectEqualSlices(u8, &expected, buf);
        };
    };
}

test "fixed copies end at a guard page, preserve surrounding bytes and return the destination" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    const size = std.heap.pageSize();
    const pages = try std.posix.mmap(null, 2 * size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(pages);
    try std.process.protectMemory(@alignCast(pages[size..]), .{});
    for (pages[0..size], 0..) |*byte, i| byte.* = @truncate(i);
    for (1..146) |len| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const input: ir.Function = .{
            .values = &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .parameter = 1 } },
                .{ .width = .qword, .kind = .{ .copy_bytes = .{ .src = 0, .dst = 1, .bytes = @intCast(len) } } },
            },
            .arguments = &.{},
            .blocks = &.{.{ .end = 3, .exit = .{ .ret = 2 } }},
            .result = .qword,
        };
        try input.validate();
        const code = try emit(arena.allocator(), input);
        const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(page);
        @memcpy(page, code.bytes);
        try std.process.protectMemory(page, .{ .read = true, .execute = true });
        const run: *const fn ([*]const u8, [*]u8) callconv(.c) [*]u8 = @ptrCast(page.ptr);
        const src = pages[size - len .. size];
        var dst: [150]u8 = @splat(0x55);
        var expected = dst;
        @memcpy(expected[3..][0..len], src);
        try testing.expect(run(src.ptr, dst[3..].ptr) == dst[3..].ptr);
        try testing.expectEqualSlices(u8, &expected, &dst);
    }
}

test "stack copies consume a computed source across allocation without losing lines" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var src: [145]u8 = undefined;
    for (&src, 0..) |*byte, i| byte.* = @truncate(i * 37 + 9);
    const ptr = src[1..].ptr;
    for ([_]u32{ 1, 2, 3, 4, 8, 16, 17, 20, 24, 32, 132, 136, 143, 144 }) |len| {
        var values = [_]ir.Value{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .line = 1, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            .{ .width = .qword, .line = 2, .kind = .{ .alloc = .{ .size = len, .alignment = 1 } } },
            .{ .width = .qword, .line = 2, .kind = .{ .copy_bytes = .{ .src = 1, .dst = 2, .bytes = len } } },
            .{ .width = .byte, .kind = .{ .load = .{ .ptr = 3, .offset = len - 1 } } },
        };
        const input: ir.Function = .{
            .values = &values,
            .arguments = &.{},
            .blocks = &.{.{ .end = values.len, .exit = .{ .ret = 4 } }},
            .result = .byte,
        };
        try input.validate();
        const code = try emit(arena.allocator(), input);
        values[3].line = 3;
        const separate = try emit(arena.allocator(), input);
        try testing.expect(code.bytes.len < separate.bytes.len);
        // Neither the store nor the field read through the copy result needs LEA.
        if (len == 1 or len == 2 or len == 4 or len == 8)
            try testing.expect(std.mem.find(u8, code.bytes, "\x48\x8d") == null);
        // Forward the loaded pointer straight into RCX, with no spill or reload.
        if (len >= 17 and len <= 143)
            try testing.expect(std.mem.find(u8, code.bytes, "\x48\x8b\x07\x48\x89\xc1") != null);
        try testing.expectEqual(2, code.rows[1].line_delta);
        try testing.expectEqual(3, separate.rows[2].line_delta);
        for ([_]Code{ code, separate }) |body| {
            const page = try std.posix.mmap(null, body.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
            defer std.posix.munmap(page);
            @memcpy(page, body.bytes);
            try std.process.protectMemory(page, .{ .read = true, .execute = true });
            const run: *const fn (*const [*]const u8) callconv(.c) u8 = @ptrCast(page.ptr);
            try testing.expectEqual(src[len], run(&ptr));
        }
    }
}

test "native scalar copies keep both stack objects and loaded values live across loop calls" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    const testing = std.testing;
    const left: u64 = 0xfedc_ba98_7654_3210;
    const right: u64 = 0x1234_5678_9abc_def0;
    const step: u64 = 0xc183_a587_e98b_ad8f;
    for ([_]ir.Width{ .byte, .word, .dword, .qword }) |width| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        // Each iteration saves the old left field on the right, then adds
        // the incoming step. Full-width reads expose writes past either field.
        const input: ir.Function = .{
            .values = &.{
                .{ .width = width, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .parameter = 1 } },
                .{ .width = .qword, .line = 2, .kind = .{ .alloc = .{ .size = 137, .alignment = 16 } } },
                .{ .width = .qword, .kind = .{ .alloc = .{ .size = 9, .alignment = 16 } } },
                .{ .width = .qword, .kind = .{ .constant = left } },
                .{ .width = .qword, .kind = .{ .constant = right } },
                .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 128, .value = 4 } } },
                .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 1, .value = 5 } } },
                .{ .width = .qword, .kind = .{ .constant = 0 } },
                .{ .width = .qword, .kind = .{ .constant = 1 } },
                .{ .width = .qword, .kind = .{ .constant = 3 } },
                .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } },
                .{ .width = width, .kind = .{ .load = .{ .ptr = 2, .offset = 128 } } },
                .{ .width = .qword, .kind = .{ .call = .{ .start = 1, .len = 3 } } },
                .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 13 } } },
                .{ .width = width, .kind = .{ .store = .{ .ptr = 3, .offset = 1, .value = 12 } } },
                .{ .width = width, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 15, .rhs = 0 } } },
                .{ .width = width, .kind = .{ .store = .{ .ptr = 2, .offset = 128, .value = 16 } } },
                .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 11, .rhs = 9 } } },
                .{ .width = .qword, .kind = .{ .load = .{ .ptr = 3, .offset = 1 } } },
                .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 8, .value = 19 } } },
                .{ .width = .qword, .line = 9, .kind = .{ .load = .{ .ptr = 2, .offset = 128 } } },
            },
            .arguments = &.{ 8, 2, 3, 12, 18 },
            .blocks = &.{
                .{ .end = 11, .exit = .{ .enter = .carry(1, 0, 1) } },
                .{ .end = 12, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 11, .rhs = 10, .yes = 2, .no = 3 } } },
                .{ .end = 19, .exit = .{ .repeat = .carry(1, 4, 1) } },
                .{ .end = 22, .exit = .{ .ret = 21 } },
            },
            .result = .qword,
        };
        try input.validate();
        const code = try emit(arena.allocator(), input);
        try testing.expectEqual(1, code.rel32.len);
        try testing.expectEqual(2, code.rows[0].line_delta);
        try testing.expectEqual(9, code.rows[1].line_delta);
        // The field load itself addresses RBP, without first fetching a pointer.
        const load = code.bytes[code.rows[1].offset..];
        try testing.expectEqualSlices(u8, "\x48\x8b\x45", load[0..3]);
        // Return the low four bits of (caller RSP | left address | right address).
        // The third argument must survive the call for the next store.
        const probe = "\x45\x31\xd2\x45\x31\xdb" ++ // xor %r10d,%r10d; xor %r11d,%r11d
            "\x48\x8d\x44\x24\x08" ++ // lea 8(%rsp), %rax
            "\x48\x09\xf8\x48\x09\xf0" ++ // or %rdi, %rax; or %rsi, %rax
            "\x83\xe0\x0f\xc3"; // and $15, %eax; ret
        // The counter lives in R12 across the probe. The caller must get its
        // own R12 back, even when its value has nonzero high bits.
        try testing.expect(std.mem.find(u8, code.bytes, "\x49\x89\xc4") != null); // mov %rax,%r12
        const caller = "\x41\x54\x49\x89\xe4" ++ // push %r12; mov %rsp,%r12
            "\xe8\x0a\x00\x00\x00" ++ // call body
            "\x49\x39\xe4\x41\x5c" ++ // cmp %rsp,%r12; pop %r12
            "\x74\x02\x31\xc0\xc3"; // je ok; xor %eax,%eax; ok: ret
        const page = try std.posix.mmap(null, caller.len + code.bytes.len + probe.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(page);
        @memcpy(page[0..caller.len], caller);
        const body = page[caller.len..];
        @memcpy(body[0..code.bytes.len], code.bytes);
        @memcpy(body[code.bytes.len..], probe);
        const at = code.rel32[0];
        std.mem.writeInt(i32, body[at..][0..4], @intCast(code.bytes.len - at - 4), .little);
        try std.process.protectMemory(page, .{ .read = true, .execute = true });
        const run: *const fn (u64, *[2]u64) callconv(.c) u64 = @ptrCast(page.ptr);
        var out = [_]u64{ 99, 99 };
        const mask = width.mask();
        const result = run(step & mask, &out);
        try testing.expectEqual(0, out[0]);
        try testing.expectEqual((right & ~mask) | ((left +% step *% 2) & mask), out[1]);
        try testing.expectEqual((left & ~mask) | ((left +% step *% 3) & mask), result);
    }
}
