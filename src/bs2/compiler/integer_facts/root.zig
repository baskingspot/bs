//! Local integer proofs over validated IR. Borrow one immutable function and
//! answer queries for a single block. An unproved operation keeps its check.

const std = @import("std");
const testing = std.testing;

const cursor_window = @import("cursor_window");
const ir = @import("ir");

pub fn forBlock(f: *const ir.Function, block: usize) Block {
    const parent = if (block == 0) 0 else f.parent(block) catch unreachable;
    return .{
        .function = f,
        .block = block,
        .parent = parent,
        .guard = incomingBranch(f.*, parent, block),
        .window = cursor_window.body(f.*, block),
    };
}

pub const Block = struct {
    function: *const ir.Function,
    block: usize,
    parent: usize,
    guard: ?ir.Branch,
    window: ?cursor_window.Window,

    /// The checked add, subtract or multiply fits its logical result type. This
    /// never licenses dropping padding, saturation or an observed overflow bit.
    pub fn arithmetic(facts: Block, i: usize) bool {
        const f = facts.function.*;
        const v = f.values[i];
        const op = v.kind.binary;
        if (op.pointer_check == .distance) return false;
        if (cursor_window.fits(facts.window, f.values, i) or facts.stepFits(i)) return true;
        if (op.op != .add or op.bits != 0) return false;
        if (v.width == .qword and (stackElement(f, facts.block, op) or suffixIndex(f, facts.block, op))) return true;
        return boundedIncrement(f, i, .including_batches);
    }

    // A join has no incoming comparison of its own, but every branch arm
    // dominating the split still holds. Stop at the operand's definition.
    fn stepFits(facts: Block, index: usize) bool {
        const f = facts.function.*;
        const b = f.values[index].kind.binary;
        const step = switch (b.op) {
            .add, .sub, .add_signed, .sub_signed => f.values[b.rhs].kind == .constant,
            else => false,
        };
        const guard = if (step and facts.guard != null) arithmeticGuard(f, facts.guard.?, b.lhs) else facts.guard;
        if (arithmeticFits(f.values, index, guard)) return true;
        if (!step) return false;
        var child = facts.parent;
        for (0..16) |_| {
            if (child == 0) break;
            const parent = f.parent(child) catch unreachable;
            if (b.lhs >= f.blocks[parent].end) break;
            if (incomingBranch(f, parent, child)) |direct| {
                const bound = arithmeticGuard(f, direct, b.lhs);
                if ((bound.lhs == b.lhs or bound.rhs == b.lhs) and arithmeticFits(f.values, index, bound)) return true;
            }
            child = parent;
        }
        return false;
    }

    pub fn bounds(facts: Block, i: usize) bool {
        const input = facts.function.*;
        if (cursor_window.contains(facts.window, input.values, i) or fitsTable(input.values, i)) return true;
        const check = input.values[i].kind.bounds;
        if (below(input, facts.block, check.index, check.len)) return true;
        if (facts.guard) |b| {
            const op = if (check.index == b.lhs) b.op else b.op.reverse();
            const same = (b.lhs == check.index and b.rhs == check.len) or (b.rhs == check.index and b.lhs == check.len);
            if (!b.signed and same and (op == .lt or (check.inclusive and op == .lte))) return true;
        }
        // Nearby accesses often repeat the same SSA index, or a smaller
        // constant. Cap the search even for very large straight-line blocks.
        const start = if (facts.block == 0) 0 else input.blocks[facts.block - 1].end;
        for (input.values[@max(start, i -| 24)..i]) |v| {
            if (v.kind != .bounds) continue;
            const prev = v.kind.bounds;
            if (prev.len != check.len or (prev.inclusive and !check.inclusive)) continue;
            if (prev.index == check.index) return true;
            const a = input.values[prev.index].kind;
            const b = input.values[check.index].kind;
            if (a == .constant and b == .constant and a.constant >= b.constant) return true;
        }
        return false;
    }
};

pub fn inverse(op: std.math.CompareOperator) std.math.CompareOperator {
    return switch (op) {
        .eq => .neq,
        .neq => .eq,
        .gt => .lte,
        .gte => .lt,
        .lt => .gte,
        .lte => .gt,
    };
}

// Validated branch arms have a single predecessor. A merge's parent is
// the split, but neither edge targets the merge itself.
fn incomingBranch(f: ir.Function, parent: usize, block: usize) ?ir.Branch {
    if (block == 0) return null;
    const exit = f.blocks[parent].exit;
    if (exit != .branch) return null;
    var b = exit.branch;
    if (b.no == block) b.op = inverse(b.op) else if (b.yes != block) return null;
    return b;
}

// In `a and b`, the false arm supplies zero. A nonzero result proves
// that the split took its true arm. Follow at most two scalar merges:
// the short circuit and the comparison materialized as a boolean.
fn arithmeticGuard(f: ir.Function, guard: ir.Branch, ref: ir.Ref) ir.Branch {
    if (guard.op != .neq or f.values[guard.rhs].kind != .constant or f.values[guard.rhs].kind.constant != 0) return guard;
    var result = guard.lhs;
    for (0..2) |_| {
        const value = f.values[result].kind;
        if (value != .merge) break;
        const m = value.merge;
        const no = f.blocks[m.no].exit.jump;
        if (no.len != 1) break;
        const fallback = f.values[no.value].kind;
        if (fallback != .constant or fallback.constant != 0) break;
        const split = f.blocks[m.branch].exit.branch;
        if (split.lhs == ref or split.rhs == ref) return split;
        result = f.blocks[m.yes].exit.jump.value;
    }
    return guard;
}

// Endpoints in operand bit representation, ordered by the operation's
// signedness. Strict comparisons can cross zero (-1 to 0 or vice versa).
fn endpoints(values: []const ir.Value, ref: ir.Ref, signed: bool, guard: ?ir.Branch) [2]u64 {
    const v = values[ref];
    const mask = v.width.mask();
    const full: [2]u64 = if (signed) .{ (mask >> 1) + 1, mask >> 1 } else .{ 0, mask };
    switch (v.kind) {
        .constant => |n| return .{ n, n },
        .widen => |src| return .{ 0, values[src].width.mask() },
        .widen_signed => |src| if (signed) {
            const max = values[src].width.mask() >> 1;
            return .{ mask ^ max, max };
        },
        .binary => |b| if (b.op == .bit_and and values[b.rhs].kind == .constant) {
            const max = values[b.rhs].kind.constant;
            if (max <= full[1]) return .{ 0, max };
        },
        else => {},
    }
    const b = guard orelse return full;
    if (b.signed != signed or (ref != b.lhs and ref != b.rhs)) return full;
    const other = values[if (ref == b.lhs) b.rhs else b.lhs].kind;
    const op = if (ref == b.lhs) b.op else b.op.reverse();
    // Even against a runtime limit, a strict inequality excludes one extreme.
    const lo = if (other == .constant) other.constant else full[0];
    const hi = if (other == .constant) other.constant else full[1];
    return switch (op) {
        .lt => .{ full[0], (hi -% 1) & mask },
        .lte => .{ full[0], hi },
        .gt => .{ (lo +% 1) & mask, full[1] },
        .gte => .{ lo, full[1] },
        .eq => .{ lo, hi },
        .neq => full,
    };
}

fn arithmeticFits(values: []const ir.Value, index: usize, guard: ?ir.Branch) bool {
    const v = values[index];
    const b = v.kind.binary;
    const signed = switch (b.op) {
        .add, .sub, .mul => false,
        .add_signed, .sub_signed, .mul_signed => true,
        else => return false,
    };
    const left = endpoints(values, b.lhs, signed, guard);
    const right = endpoints(values, b.rhs, signed, guard);
    // Each operation is linear in either input with the other fixed.
    // Include opposite signs and check the logical bit width.
    for (left) |x| for (right) |y| {
        _ = b.op.evalBits(v.width, b.bits, x, y) catch return false;
    };
    return true;
}

// A widened byte or a masked cursor can cover a whole fixed table.
fn fitsTable(values: []const ir.Value, i: usize) bool {
    const check = values[i].kind.bounds;
    const len = values[check.len].kind;
    if (len != .constant) return false;
    const max = endpoints(values, check.index, false, null)[1];
    return max < len.constant or (check.inclusive and max == len.constant);
}

fn increment(f: ir.Function, ref: ir.Ref, base: ir.Ref) bool {
    const kind = f.values[ref].kind;
    if (kind != .binary) return false;
    const op = kind.binary;
    const step = f.values[op.rhs].kind;
    return op.op == .add and op.lhs == base and op.bits == 0 and op.pointer_check == .none and step == .constant and step.constant == 1;
}

pub fn zero(f: ir.Function, ref: ir.Ref) bool {
    const k = f.values[ref].kind;
    return k == .constant and k.constant == 0;
}

// A zero-based prefix has length end - 0.
fn prefixEnd(f: ir.Function, len: ir.Ref) ir.Ref {
    const k = f.values[len].kind;
    if (k == .binary and k.binary.op == .sub and k.binary.bits == 0 and zero(f, k.binary.rhs)) return k.binary.lhs;
    return len;
}

// In the first block of a for body, i < n. A preheader bounds check
// proves n <= capacity, so even the last element starts inside the slot.
fn stackElement(f: ir.Function, b: usize, op: anytype) bool {
    if (b < 2 or op.op != .add or op.pointer_check != .offset or op.bits != 0) return false;
    const base = f.values[op.lhs].kind;
    if (base != .binary or base.binary.op != .add or !zero(f, base.binary.rhs)) return false;
    const slot = f.values[base.binary.lhs].kind;
    const offset = f.values[op.rhs].kind;
    if (slot != .alloc or offset != .binary or offset.binary.op != .mul) return false;
    const stride = f.values[offset.binary.rhs].kind;
    if (stride != .constant or stride.constant == 0) return false;
    const header = f.blocks[b - 1];
    if (header.exit != .branch or f.blocks[b - 2].exit != .enter) return false;
    const br = header.exit.branch;
    if (br.signed or br.op != .lt or br.yes != b or br.lhs != offset.binary.lhs) return false;
    const end = prefixEnd(f, br.rhs);
    const start = if (b == 2) 0 else f.blocks[b - 3].end;
    for (f.values[start..f.blocks[b - 2].end]) |v| {
        if (v.kind != .bounds or v.kind.bounds.index != end) continue;
        const cap = f.values[v.kind.bounds.len].kind;
        if (cap == .constant and cap.constant <= slot.alloc.size / stride.constant) return true;
    }
    return false;
}

// An outer loop carries count <= total. The inner preheader has already
// checked total + n, so seed + index + 1 fits whenever index < n. The
// inner exit restores the invariant; every other outer edge must preserve it.
fn batchBound(f: ir.Function, count: ir.Ref, seed: ir.Ref, limit: ir.Ref) bool {
    if (f.values[seed].kind != .loop_param) return false;
    const outer = f.values[seed].kind.loop_param;
    const inner = f.values[count].kind.loop_param;
    if (outer.guard >= inner.entry or outer.back != inner.back + 1) return false;
    const entry = f.blocks[outer.entry];
    const enter = entry.exit.enter;
    const slot = seed - entry.end;
    if (!zero(f, f.arguments[enter.start + slot])) return false;
    const back = f.blocks[outer.back].exit.repeat;
    if (back.target != enter.target or f.arguments[back.start + slot] != count) return false;
    const end = f.blocks[inner.entry].end;
    if (limit >= end) return false;
    for (f.arguments[back.start..][0..back.len], 0..) |sum, i| {
        if (sum < f.blocks[inner.entry - 1].end or sum >= end) continue;
        const v = f.values[sum];
        if (v.width != f.values[count].width or v.kind != .binary) continue;
        const op = v.kind.binary;
        const total = entry.end + @as(ir.Ref, @intCast(i));
        if (op.op != .add or op.bits != 0 or op.pointer_check != .none or op.lhs != total) continue;
        if (limit != op.rhs and prefixEnd(f, limit) != op.rhs) continue;
        for (f.blocks[outer.guard + 1 .. outer.back]) |block| {
            if (block.exit != .repeat or block.exit.repeat.target != enter.target) continue;
            const start = block.exit.repeat.start;
            if (f.arguments[start + slot] != seed or f.arguments[start + i] != total) return false;
        }
        return true;
    }
    return false;
}

// At the header 0 <= count <= seed + index. The sole back edge advances index
// once and selects either count or count+1. Inside the unsigned index < n
// arm even the larger choice fits. The predicate need not be a byte test.
pub fn boundedIncrement(f: ir.Function, site: usize, seeds: enum { zero_only, including_batches }) bool {
    const count = f.values[site].kind.binary.lhs;
    const value = f.values[count];
    if (value.kind != .loop_param or !increment(f, @intCast(site), count)) return false;
    const loop = value.kind.loop_param;
    const entry = f.blocks[loop.entry];
    const header = f.blocks[loop.guard];
    const latch = f.blocks[loop.back];
    if (loop.guard != loop.entry + 1 or site < header.end or site >= latch.end) return false;
    const guard = header.exit.branch;
    const index = guard.lhs;
    const enter = entry.exit.enter;
    if (guard.signed or guard.op != .lt or guard.yes != loop.guard + 1 or index < entry.end or index - entry.end >= enter.len) return false;
    if (f.values[index].width != value.width) return false;
    const seed = f.arguments[enter.start + (count - entry.end)];
    if (!zero(f, seed) and !(seeds == .including_batches and batchBound(f, count, seed, guard.rhs))) return false;
    const back = latch.exit.repeat;
    if (back.target != loop.guard or back.exits) return false;
    for (f.blocks[loop.guard + 1 .. loop.back]) |block| {
        if (block.exit == .repeat and block.exit.repeat.target == loop.guard) return false;
    }
    const args = f.arguments[back.start..][0..back.len];
    if (!increment(f, args[index - entry.end], index)) return false;
    const next = args[count - entry.end];
    if (next == site) return true;
    if (f.values[next].kind != .merge) return false;
    const m = f.values[next].kind.merge;
    const yes = f.blocks[m.yes].exit.jump;
    const no = f.blocks[m.no].exit.jump;
    if (yes.len != 1 or no.len != 1) return false;
    return (yes.value == count and no.value == site) or (no.value == count and yes.value == site);
}

// On the true edge of i < end - start, checked subtraction guarantees
// start + i < end, including when end is the largest usize.
fn suffixIndex(f: ir.Function, b: usize, op: anytype) bool {
    if (b == 0 or op.op != .add or op.bits != 0 or op.pointer_check != .none) return false;
    const exit = f.blocks[b - 1].exit;
    if (exit != .branch) return false;
    const br = exit.branch;
    if (br.signed or br.op != .lt or br.yes != b or br.lhs != op.rhs) return false;
    const len = f.values[br.rhs].kind;
    return len == .binary and len.binary.op == .sub and len.binary.bits == 0 and len.binary.pointer_check == .none and len.binary.rhs == op.lhs;
}

/// A loop whose guard is an unsigned index < len, with len from before it.
/// Validation puts every repeat behind the guard's true edge, so each block
/// after the guard up to the last repeat has passed it on the same trip.
const Indexed = struct {
    entry: usize,
    guard: usize,
    back: usize,
    index: ir.Ref,
    len: ir.Ref,
};

fn indexed(f: ir.Function, param: ir.Ref) ?Indexed {
    const loop = f.values[param].kind.loop_param;
    const b = f.blocks[loop.guard].exit.branch;
    if (b.signed or b.op != .lt or b.yes != loop.guard + 1 or b.rhs >= f.blocks[loop.entry].end) return null;
    return .{ .entry = loop.entry, .guard = loop.guard, .back = loop.back, .index = b.lhs, .len = b.rhs };
}

// The guarded index itself, or a parameter that every repeat sets to it.
// The first trip needs its own proof: a trip has len > index >= 0, so a zero
// seed is below len. A checked len - n is too, unless n is zero.
fn below(f: ir.Function, block: usize, ref: ir.Ref, len: ir.Ref) bool {
    if (f.values[ref].kind != .loop_param) return false;
    const loop = indexed(f, ref) orelse return false;
    const end = prefixEnd(f, len);
    if (prefixEnd(f, loop.len) != end or block <= loop.guard or block > loop.back) return false;
    if (ref == loop.index) return true;
    const entry = f.blocks[loop.entry];
    const slot = ref - entry.end;
    const seed = f.arguments[entry.exit.enter.start + slot];
    if (!zero(f, seed)) {
        if (f.values[seed].kind != .binary) return false;
        const op = f.values[seed].kind.binary;
        if (op.op != .sub or prefixEnd(f, op.lhs) != end or op.bits != 0 or op.pointer_check != .none) return false;
        if (f.values[op.rhs].kind != .constant or zero(f, op.rhs)) return false;
    }
    for (f.blocks[loop.guard + 1 .. loop.back + 1]) |b| {
        if (b.exit != .repeat or b.exit.repeat.target != entry.exit.enter.target) continue;
        if (f.arguments[b.exit.repeat.start + slot] != loop.index) return false;
    }
    return true;
}

/// One test before a loop that decides all checks left in its body. If len is
/// below 2^32 and each base below 2^63, base + index * stride stays below
/// 2^63 + 2^62, which leaves room for any fields the body adds to it.
/// Otherwise every address still needs its own checks, in their own place.
pub const LoopGuard = struct {
    pub const max_bases = 4;
    const max_stride = 1 << 30;

    first: ir.Ref,
    len: ir.Ref,
    bases: [max_bases]?ir.Ref = @splat(null),
    /// Bit i: the multiply or add at first + i.
    checks: u128 = 0,

    pub fn covers(g: LoopGuard, i: usize) bool {
        return i >= g.first and i - g.first < @bitSizeOf(u128) and g.checks >> @intCast(i - g.first) & 1 != 0;
    }

    fn cover(g: *LoopGuard, f: ir.Function, block: usize, i: usize) bool {
        const op = f.values[i].kind.binary;
        if (f.values[i].width != .qword or op.bits != 0) return false;
        if (op.op == .mul and op.pointer_check == .none) {
            const stride = f.values[op.rhs].kind;
            if (stride != .constant or stride.constant > max_stride) return false;
            const index = f.values[op.lhs].kind;
            if (!below(f, block, if (index == .bounds) index.bounds.index else op.lhs, g.len)) return false;
        } else if (op.op == .add and op.pointer_check == .offset) {
            const offset = f.values[op.rhs].kind;
            const small = switch (offset) {
                .constant => |n| n <= max_stride,
                .binary => |product| product.op == .mul and g.covers(op.rhs),
                else => false,
            };
            if (!small) return false;
            // Only one product, but each value can add one more field.
            if (op.lhs >= g.first) {
                if (offset != .constant or !g.covers(op.lhs)) return false;
            } else for (&g.bases) |*slot| {
                if (slot.* == null) slot.* = op.lhs;
                if (slot.* == op.lhs) break;
            } else return false;
        } else return false;
        g.checks |= @as(u128, 1) << @intCast(i - g.first);
        return true;
    }
};

/// A guard for the loop entered from this block, however its body branches.
/// Null unless it removes the last check: a remaining trap, call or volatile
/// access would keep the trips in order and leave a second copy to pay for.
pub fn loopGuard(f: *const ir.Function, entry: usize) ?LoopGuard {
    const loop = indexed(f.*, f.blocks[entry].end) orelse return null;
    if (loop.guard != entry + 1 or f.values[loop.len].width != .qword) return null;
    var start = f.blocks[entry].end;
    if (f.blocks[loop.back].end - start > @bitSizeOf(u128)) return null;
    var g: LoopGuard = .{ .first = start, .len = loop.len };
    for (f.blocks[loop.guard .. loop.back + 1], loop.guard..) |block, b| {
        if (block.exit == .enter or block.exit == .trap) return null;
        const facts = forBlock(f, b);
        for (f.values[start..block.end], start..) |v, i| switch (v.kind) {
            .constant, .copy, .widen, .widen_signed, .merge, .loop_param, .alloc, .copy_bytes => {},
            .float_binary, .float_compare, .float_cast, .float_from_int => {},
            .narrow => |n| if (n.checked) return null,
            inline .load, .store => |access| if (access.is_volatile) return null,
            .bounds => if (!facts.bounds(i)) return null,
            .binary => |op| switch (op.op) {
                .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor => if (op.pointer_check != .none) return null,
                else => if (!g.cover(f.*, b, i) and !facts.arithmetic(i)) return null,
            },
            else => return null,
        };
        start = block.end;
    }
    return if (g.bases[0] == null) null else g;
}

test "a constant field offset cannot give an address guard a narrow length" {
    // There need not be an indexed load to establish the loop's counter width.
    for ([_]ir.Width{ .byte, .word, .dword, .qword }) |width| {
        const values = [_]ir.Value{
            .{ .width = width, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = width, .kind = .{ .constant = 0 } },
            .{ .width = width, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } },
            .{ .width = .qword, .kind = .{ .constant = 4 } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 1, .rhs = 4, .pointer_check = .offset } } },
            .{ .width = width, .kind = .{ .constant = 1 } },
            .{ .width = width, .kind = .{ .binary = .{ .op = .add_wrap, .lhs = 3, .rhs = 6 } } },
        };
        const blocks = [_]ir.Block{
            .{ .end = 3, .exit = .{ .enter = .carry(1, 0, 1) } },
            .{ .end = 4, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 3, .rhs = 0, .yes = 2, .no = 3 } } },
            .{ .end = 8, .exit = .{ .repeat = .carry(1, 1, 1) } },
            .{ .end = 8, .exit = .{ .ret = 1 } },
        };
        const f: ir.Function = .{ .values = &values, .blocks = &blocks, .arguments = &.{ 2, 7 }, .result = .qword };
        try f.validate();
        try testing.expectEqual(width == .qword, loopGuard(&f, 0) != null);
    }
}

test "an index from the previous trip is in bounds only if the seed and every repeat are" {
    const param: @FieldType(ir.Value, "kind") = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 4 } };
    const add: @FieldType(ir.Value, "kind") = .{ .binary = .{ .op = .add, .lhs = 5, .rhs = 8 } };
    // Parameters len and other, a constant, zero and the seed. Then the index
    // i, a second index j, and one check in the body and one after the loop.
    var values: [11]ir.Value = undefined;
    for (&values, [_]@FieldType(ir.Value, "kind"){
        .{ .parameter = 0 }, .{ .parameter = 1 }, .{ .constant = 0 }, .{ .constant = 0 }, undefined, param, param, undefined, .{ .constant = 1 }, add, undefined,
    }) |*v, kind| v.* = .{ .width = .qword, .kind = kind };
    // Either repeat can run on any trip, depending on other.
    const blocks = [_]ir.Block{
        .{ .end = 5, .exit = .{ .enter = .carry(1, 0, 2) } },
        .{ .end = 7, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 5, .rhs = 0, .yes = 2, .no = 5 } } },
        .{ .end = 10, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 5, .rhs = 1, .yes = 3, .no = 4 } } },
        .{ .end = 10, .exit = .{ .repeat = .carry(1, 2, 2) } },
        .{ .end = 10, .exit = .{ .repeat = .carry(1, 4, 2) } },
        .{ .end = 11, .exit = .{ .ret = 10 } },
    };
    var arguments = [_]ir.Ref{ 3, 4, 9, undefined, 9, undefined };
    const f: ir.Function = .{ .values = &values, .arguments = &arguments, .blocks = &blocks, .result = .qword };
    const harmless: ir.Value = .{ .width = .qword, .kind = .{ .bounds = .{ .index = 3, .len = 0, .inclusive = true } } };
    var proved: usize = 0;
    for ([_]bool{ false, true }) |constant| for ([_]u64{ 0, 1, 255 }) |n| {
        values[2].kind.constant = n;
        values[4].kind = if (constant) .{ .constant = n } else .{ .binary = .{ .op = .sub, .lhs = 0, .rhs = 2 } };
        // i, j, i + 1 and zero.
        for ([_]ir.Ref{ 5, 6, 9, 3 }) |first| for ([_]ir.Ref{ 5, 6, 9, 3 }) |second| {
            arguments[3] = first;
            arguments[5] = second;
            for ([_]ir.Ref{ 0, 1 }) |len| for ([_]usize{ 7, 10 }) |site| {
                values[7] = harmless;
                values[10] = harmless;
                values[site].kind = .{ .bounds = .{ .index = 6, .len = len } };
                try f.validate();
                var fails = false;
                for ([_]u64{ 0, 1, 2, 5, 256 }) |a| for ([_]u64{ 0, 1, 3, 5, 6 }) |b| {
                    var scratch: [values.len]u64 = undefined;
                    if (f.execute(&.{ a, b }, &.{}, &scratch, 10_000)) |_| {} else |err| switch (err) {
                        // The seed traps before the loop.
                        error.Overflow => {},
                        error.OutOfBounds => fails = true,
                        else => return err,
                    }
                };
                const safe = forBlock(&f, if (site == 7) 2 else 5).bounds(site);
                try testing.expect(!(safe and fails));
                const expected = site == 7 and len == 0 and first == 5 and second == 5 and constant == (n == 0);
                try testing.expectEqual(expected, safe);
                proved += @intFromBool(safe);
            };
        };
    };
    try testing.expectEqual(3, proved);
}

test "arithmetic guards respect extension, sign and logical product width" {
    // -128 * 256 fits i16, but -128 * -256 does not. A masked or
    // zero-extended byte times 128 fits u15, while 129 is too large.
    for ([_]i16{ 256, -256, 128, 129 }) |factor| {
        const values = [_]ir.Value{
            .{ .width = .byte, .kind = .{ .parameter = 0 } },
            .{ .width = .word, .kind = .{ .parameter = 1 } },
            .{ .width = .word, .kind = .{ .constant = 255 } },
            .{ .width = .word, .kind = .{ .constant = @as(u16, @bitCast(factor)) } },
            .{ .width = .word, .kind = .{ .widen_signed = 0 } },
            .{ .width = .word, .kind = .{ .widen = 0 } },
            .{ .width = .word, .kind = .{ .binary = .{ .op = .bit_and, .lhs = 1, .rhs = 2 } } },
            .{ .width = .word, .kind = .{ .binary = .{ .op = .mul_signed, .lhs = 4, .rhs = 3 } } },
            .{ .width = .word, .kind = .{ .binary = .{ .op = .mul, .lhs = 5, .rhs = 3, .bits = 15 } } },
            .{ .width = .word, .kind = .{ .binary = .{ .op = .mul, .lhs = 3, .rhs = 6, .bits = 15 } } },
        };
        try testing.expectEqual(factor != -256, arithmeticFits(&values, 7, null));
        try testing.expectEqual(factor == 128, arithmeticFits(&values, 8, null));
        try testing.expectEqual(factor == 128, arithmeticFits(&values, 9, null));
    }
}

test "guarded byte arithmetic agrees with enumerating the reachable operands" {
    var values = [_]ir.Value{
        .{ .width = .byte, .kind = .{ .parameter = 0 } },
        .{ .width = .byte, .kind = .{ .constant = 0 } },
        .{ .width = .byte, .kind = .{ .constant = 0 } },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 2 } } },
    };
    var blocks = [_]ir.Block{
        .{ .end = 3, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 0, .rhs = 1, .yes = 1, .no = 2 } } },
        .{ .end = 4, .exit = .{ .ret = 3 } },
        .{ .end = 4, .exit = .{ .ret = 0 } },
    };
    const f: ir.Function = .{ .values = &values, .blocks = &blocks, .arguments = &.{}, .result = .byte };
    const br = &blocks[0].exit.branch;
    for ([_]ir.Op{ .add, .sub, .mul, .add_signed, .sub_signed, .mul_signed }) |op| {
        const signed = op == .add_signed or op == .sub_signed or op == .mul_signed;
        br.signed = signed;
        values[3].kind.binary.op = op;
        const lo: i32 = if (signed) -128 else 0;
        const hi = lo + 255;
        for ([_]std.math.CompareOperator{ .lt, .lte, .gt, .gte }) |cmp| {
            br.op = cmp;
            for ([_]bool{ false, true }) |swap| {
                br.lhs = @intFromBool(swap);
                br.rhs = @intFromBool(!swap);
                for ([_]bool{ false, true }) |taken| {
                    br.yes = if (taken) 1 else 2;
                    br.no = if (taken) 2 else 1;
                    try f.validate();
                    const facts = forBlock(&f, 1);
                    for ([_]i32{ lo, lo + 1, 0, 1, hi - 1, hi }) |limit| {
                        values[1].kind.constant = @as(u32, @bitCast(limit)) & 255;
                        for ([_]i32{ lo, 0, 1, 2, hi }) |k| {
                            values[2].kind.constant = @as(u32, @bitCast(k)) & 255;
                            var reachable = false;
                            var fits = true;
                            var x = lo;
                            while (x <= hi) : (x += 1) {
                                const yes = if (swap) std.math.compare(limit, cmp, x) else std.math.compare(x, cmp, limit);
                                if (yes != taken) continue;
                                reachable = true;
                                const result = switch (op) {
                                    .add, .add_signed => x + k,
                                    .sub, .sub_signed => x - k,
                                    .mul, .mul_signed => x * k,
                                    else => unreachable,
                                };
                                if (result < lo or result > hi) {
                                    fits = false;
                                    break;
                                }
                            }
                            if (reachable) try testing.expectEqual(fits, facts.arithmetic(3));
                        }
                    }
                }
            }
        }
    }
}
