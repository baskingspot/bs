//! Linux x86_64 syscall effects. Check the caller, wrapper and instruction
//! separately, joining their facts by relocation each revision.

const std = @import("std");

const call_borrow = @import("call_borrow");
const ir = @import("ir");
const Location = @import("source").Location;

pub const Body = union(enum) { unknown, syscall3, syscall4, recvmsg: u32, sendmsg: u32, sendmmsg: u32, futex: u32, wait4: u32, decoder };
pub const Requirement = struct { wait: u32, decoder: u32, site: Location };

fn constant(f: ir.Function, ref: ir.Ref, n: u64) bool {
    const k = f.values[ref].kind;
    return k == .constant and k.constant == n;
}

fn arguments(f: ir.Function, ref: ir.Ref, len: usize) ?[]const ir.Ref {
    const k = f.values[ref].kind;
    if (k != .call or k.call.target != null or k.call.len != len or k.call.variadic or
        k.call.abi.extended_result != null or !std.meta.eql(k.call.abi.floats, ir.FloatAbi.empty)) return null;
    return f.arguments[k.call.start..][0..len];
}

pub fn classify(f: ir.Function, bindings: anytype) Body {
    if (f.result == .word and rejectsErrors(f)) return .decoder;
    if (f.result != .qword or f.blocks.len != 1 or f.blocks[0].exit != .ret) return .unknown;
    const result = f.blocks[0].exit.ret;
    const v = f.values;
    if (result + 1 != v.len) return .unknown;
    if (v[result].kind == .syscall) {
        const op = v[result].kind.syscall;
        if (op.pair != null or op.len != result or (op.len != 4 and op.len != 5)) return .unknown;
        for (f.arguments[op.start..][0..op.len], 0..) |arg, i| {
            if (v[arg].kind != .parameter or v[arg].kind.parameter != i or v[arg].width != .qword) return .unknown;
        }
        return if (op.len == 4) .syscall3 else .syscall4;
    }
    // Count every parameter, widening, syscall number and call. Nothing
    // else (in particular no store of an address) can execute.
    const args = arguments(f, result, switch (v.len) {
        7 => 4,
        8, 9 => 5,
        else => return .unknown,
    }) orelse return .unknown;
    const nr = v[args[0]];
    if (nr.width != .qword or nr.kind != .constant) return .unknown;
    const Sys = std.os.linux.syscalls.X64;
    const binding = call_borrow.bindingIndex(bindings, result) orelse return .unknown;
    const body: Body = switch (nr.kind.constant) {
        @backingInt(Sys.recvmsg) => if (v.len == 7) .{ .recvmsg = binding } else return .unknown,
        @backingInt(Sys.sendmsg) => if (v.len == 7) .{ .sendmsg = binding } else return .unknown,
        @backingInt(Sys.wait4) => if (v.len == 8) .{ .wait4 = binding } else return .unknown,
        @backingInt(Sys.futex) => if (v.len == 8) .{ .futex = binding } else return .unknown,
        @backingInt(Sys.sendmmsg) => if (v.len == 9) .{ .sendmmsg = binding } else return .unknown,
        else => return .unknown,
    };
    for (args[1..], 0..) |arg, i| {
        if (v[arg].width != .qword) return .unknown;
        const narrow = switch (body) {
            .futex => i == 1 or i == 2,
            .sendmmsg => i != 1,
            else => i == 0 or i == 2,
        };
        if (narrow and v[arg].kind != .widen) return .unknown;
        const param = if (narrow) v[arg].kind.widen else arg;
        if (v[param].kind != .parameter or v[param].kind.parameter != i or
            v[param].width != (if (narrow) ir.Width.dword else .qword)) return .unknown;
    }
    return body;
}

// Follow one path for the entire kernel error range. Ordered comparisons
// against a constant are monotone, so the endpoints must agree. After
// a short-circuit merge we know the exact boolean on that path.
fn rejectsErrors(f: ir.Function) bool {
    const Fact = union(enum) { input, errno, known: u64 };
    var facts: [24]Fact = undefined;
    if (f.values.len > facts.len or f.values.len == 0 or f.blocks.len > 16 or
        f.values[0].kind != .parameter or f.values[0].width != .qword or f.blocks[0].exit != .branch) return false;
    var incoming: ?Fact = null;
    var index: usize = 0;
    while (true) {
        const block = f.blocks[index];
        const start = if (index == 0) 0 else f.blocks[index - 1].end;
        for (f.values[start..block.end], start..) |v, i| facts[i] = switch (v.kind) {
            .parameter => if (i == 0) .input else return false,
            .constant => |n| .{ .known = n },
            .merge => incoming orelse return false,
            .binary => |b| if (b.op == .sub_signed and v.width == .qword and b.bits == 0 and
                constant(f, b.lhs, 0) and b.rhs == 0) .errno else return false,
            .narrow => |n| if (n.bits >= 12 and facts[n.operand] == .errno) .errno else return false,
            else => return false,
        };
        switch (block.exit) {
            .ret => |ref| return facts[ref] == .errno,
            .jump => |j| {
                if (j.len != 1 or j.sign_extend or f.values[j.value].width != f.values[f.blocks[j.target - 1].end].width) return false;
                incoming = facts[j.value];
                index = j.target;
            },
            .branch => |b| {
                const rhs = facts[b.rhs];
                if (rhs != .known) return false;
                const take = switch (facts[b.lhs]) {
                    .input => blk: {
                        if (!b.signed or b.op == .eq or b.op == .neq) return false;
                        const bound: i64 = @bitCast(rhs.known);
                        const low = std.math.compare(@as(i64, -4095), b.op, bound);
                        if (low != std.math.compare(@as(i64, -1), b.op, bound)) return false;
                        break :blk low;
                    },
                    .known => |n| if (!b.signed) std.math.compare(n, b.op, rhs.known) else return false,
                    .errno => return false,
                };
                index = if (take) b.yes else b.no;
            },
            else => return false,
        }
    }
}

// wait4 writes the status on a positive return. With flags zero there is
// no non-error zero return.
pub const Read = struct {
    slot: ir.Ref,
    load: ir.Ref,
    site: Location,

    pub fn prove(r: Read, f: ir.Function, bindings: anytype) ?Requirement {
        if (r.load >= f.values.len or r.slot >= r.load) return null;
        const value = f.values[r.load];
        if (value.kind != .load or value.kind.load.ptr != r.slot or value.kind.load.offset != 0 or value.width != .dword) return null;
        var block: usize = 0;
        while (f.blocks[block].end <= r.load) block += 1;
        while (block != 0) {
            const child = block;
            block = f.parent(child) catch return null;
            const exit = f.blocks[block].exit;
            if (exit != .branch) continue;
            const b = exit.branch;
            if (child != b.yes or b.op != .eq or !constant(f, b.rhs, 0)) continue;
            const decode = arguments(f, b.lhs, 1) orelse continue;
            const wait = decode[0];
            const args = arguments(f, wait, 4) orelse continue;
            // Both calls must execute on this trip through the guard.
            if (block != 0 and wait < f.blocks[block - 1].end) continue;
            if (args[1] != r.slot or !constant(f, args[2], 0) or f.values[wait].width != .qword or
                f.values[b.lhs].width != .word or !private(f, r.slot, wait, r.load)) continue;
            return .{
                .wait = call_borrow.bindingIndex(bindings, wait) orelse return null,
                .decoder = call_borrow.bindingIndex(bindings, b.lhs) orelse return null,
                .site = r.site,
            };
        }
        return null;
    }
};

// A private address permits unrelated calls and stores in the success arm.
// Reject even a potential escape on a back edge. The initial poison also
// returns the address, so it must not be used as an alias.
fn private(f: ir.Function, slot: ir.Ref, wait: ir.Ref, load: ir.Ref) bool {
    const alloc = f.values[slot].kind;
    if (alloc != .alloc or alloc.alloc.size != 4 or !alloc.alloc.scalar) return false;
    const poison = slot + 2;
    if (poison >= wait or f.values[poison].kind != .poison or f.values[poison].kind.poison.dst != slot) return false;
    for ([_]ir.Ref{ slot, poison }) |ptr| {
        for (f.arguments, 0..) |arg, i| if (arg == ptr and (ptr != slot or i != f.values[wait].kind.call.start + 1)) return false;
        for (f.blocks) |b| switch (b.exit) {
            .jump => |j| if (j.len == 1 and j.value == ptr) return false,
            .branch => |br| if (br.lhs == ptr or br.rhs == ptr) return false,
            .ret => |ref| if (ref == ptr) return false,
            .enter, .repeat, .trap => {},
        };
        for (f.values[slot + 1 ..], slot + 1..) |v, i| switch (v.kind) {
            .alloc, .constant, .loop_param, .merge => {},
            .load => |l| if (l.ptr == ptr and i != load) return false,
            .poison => |p| if ((i != poison and p.dst == ptr) or p.bytes == ptr) return false,
            .call => |c| if (c.target == ptr or (c.abi.extended_result != null and c.abi.extended_result.?.ptr == ptr)) return false,
            .binary => |b| if (b.lhs == ptr or b.rhs == ptr) return false,
            .shift => |s| if (s.operand == ptr or s.count == ptr) return false,
            .store => |s| if (s.ptr == ptr or s.value == ptr) return false,
            .copy_bytes => |c| if (c.src == ptr or c.dst == ptr) return false,
            .narrow => |n| if (n.operand == ptr) return false,
            .trace_push, .widen => |ref| if (ref == ptr) return false,
            else => return false,
        };
    }
    return true;
}
