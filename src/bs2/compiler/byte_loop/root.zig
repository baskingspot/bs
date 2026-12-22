//! Byte loops in validated IR. Copies and swaps require disjoint,
//! non-wrapping ranges. Prefix scans require page-bounded reads.

const std = @import("std");

const ir = @import("ir");

pub const Loop = struct {
    src: ir.Ref,
    dst: ir.Ref,
    bytes: u8,
    swap: bool,
};

// A byte index already is its offset. Only checked full-width MUL is
// eligible: wrapping products can supply flags to a following overflow.
pub fn unitStride(values: []const ir.Value, index: usize) bool {
    const v = values[index];
    const b = v.kind.binary;
    return v.width == .qword and b.op == .mul and b.bits == 0 and
        values[b.rhs].kind == .constant and values[b.rhs].kind.constant == 1;
}

// Match a complete zero-based loop over two fixed byte views. Only
// widen one source line, with no other effects or carried values.
pub fn match(input: ir.Function, entry: ir.Block) ?Loop {
    if (entry.exit != .enter or entry.exit.enter.len != 1) return null;
    const header = entry.exit.enter.target;
    const guard = input.blocks[header];
    const index = entry.end;
    if (guard.end != index + 1 or guard.exit != .branch) return null;
    const b = guard.exit.branch;
    if (b.signed or b.op != .lt or b.lhs != index or b.yes != header + 1) return null;
    const body = input.blocks[b.yes];
    if (body.exit != .repeat or body.exit.repeat.target != header or body.exit.repeat.exits) return null;
    const ops = input.values[guard.end..body.end];
    if (ops.len != 10 and ops.len != 12) return null;
    const start = input.values[input.arguments[entry.exit.enter.start]].kind;
    const stop = input.values[b.rhs].kind;
    if (start != .constant or start.constant != 0 or stop != .constant) return null;
    if (stop.constant < 4 or stop.constant > 64 or stop.constant % 4 != 0) return null;
    if (guard.line != entry.line or body.line != entry.line or input.values[index].line != entry.line) return null;
    for (ops) |v| if (v.line != entry.line) return null;

    // Both addresses must be invariant base + index * 1.
    var bases: [2]ir.Ref = undefined;
    for (&bases, [_]u32{ 0, 3 }) |*base, i| {
        base.* = byteBase(input.values, guard.end + i, index) orelse return null;
        if (base.* >= index) return null;
    }
    if (!increments(input, body, index)) return null;

    const swap = ops.len == 12;
    const src = guard.end + 2;
    const dst = guard.end + 5;
    if (!reads(ops[6], src) or !writes(ops[ops.len - 3], dst, guard.end + 6)) return null;
    if (swap and (!reads(ops[7], dst) or !writes(ops[8], src, guard.end + 7))) return null;
    return .{ .src = bases[0], .dst = bases[1], .bytes = @intCast(stop.constant), .swap = swap };
}

pub fn increments(input: ir.Function, back: ir.Block, index: ir.Ref) bool {
    const last = back.end - 1;
    const inc = input.values[last].kind;
    const one = input.values[last - 1].kind;
    return input.arguments[back.exit.repeat.start] == last and one == .constant and one.constant == 1 and
        inc == .binary and inc.binary.op == .add and inc.binary.bits == 0 and inc.binary.pointer_check == .none and
        inc.binary.lhs == index and inc.binary.rhs == last - 1;
}

pub fn byteBase(values: []const ir.Value, first: ir.Ref, i: ir.Ref) ?ir.Ref {
    const mul = values[first + 1].kind;
    const add = values[first + 2].kind;
    if (mul != .binary or mul.binary.lhs != i or mul.binary.rhs != first or mul.binary.pointer_check != .none or
        !unitStride(values, first + 1) or add != .binary or add.binary.op != .add or add.binary.bits != 0 or
        add.binary.pointer_check != .offset or add.binary.rhs != first + 1) return null;
    return add.binary.lhs;
}

pub fn reads(v: ir.Value, ptr: ir.Ref) bool {
    if (v.width != .byte or v.kind != .load) return false;
    const l = v.kind.load;
    return !l.is_volatile and l.offset == 0 and l.ptr == ptr;
}

pub fn writes(v: ir.Value, ptr: ir.Ref, value: ir.Ref) bool {
    if (v.width != .byte or v.kind != .store) return false;
    const s = v.kind.store;
    return !s.is_volatile and s.offset == 0 and s.ptr == ptr and s.value == value;
}

// Skip equal bytes before entering a checked comparison loop. The two
// unequal arms remain ordinary code: they can return, break or do work.
pub const Prefix = struct {
    lhs: ir.Ref,
    len: ir.Ref,
    rhs: ir.Ref,
    limit: ir.Ref,
    indirect: bool,
    repeated: ?ir.Ref,

    pub fn match(input: ir.Function, entry: ir.Block) ?Prefix {
        if (entry.exit != .enter or entry.exit.enter.len != 1) return null;
        const header = entry.exit.enter.target;
        const guard = input.blocks[header];
        const i = entry.end;
        const zero = input.values[input.arguments[entry.exit.enter.start]].kind;
        if (zero != .constant or zero.constant != 0 or guard.end != i + 1 or guard.exit != .branch) return null;
        const b = guard.exit.branch;
        if (b.signed or b.op != .lt or b.lhs != i or b.rhs >= i or b.yes != header + 1) return null;
        const body = input.blocks[b.yes];
        const first = guard.end;
        if (body.exit != .branch or (body.end != first + 9 and body.end != first + 11)) return null;
        const cmp = body.exit.branch;
        if (cmp.lhs != first + 3 or cmp.rhs != body.end - 1) return null;
        for ([_]ir.Ref{ cmp.lhs, cmp.rhs }) |ref| if (!reads(input.values[ref], ref - 1)) return null;
        const lhs = byteBase(input.values, first, i) orelse return null;
        const rhs = byteBase(input.values, body.end - 4, i) orelse return null;
        const check = input.values[body.end - 5].kind;
        if (lhs >= i or check != .bounds or check.bounds.inclusive or check.bounds.index != i) return null;
        const limit = check.bounds.len;
        // The second slice is either loop-invariant SSA or reloaded from
        // a struct. The equal path cannot write the struct or call out.
        const indirect = body.end == first + 11;
        if (indirect) {
            if (rhs != first + 4 or limit != first + 5) return null;
            for (input.values[rhs .. limit + 1]) |v| {
                if (v.kind != .load or v.kind.load.is_volatile or v.kind.load.ptr >= i) return null;
            }
        } else if (rhs >= i or limit >= i) return null;

        // Follow the equality path through either one test or two ordered
        // tests of the same bytes. No intervening effects may be skipped.
        var next = equalArm(cmp);
        var repeated: ?ir.Ref = null;
        if (input.blocks[next].exit == .branch) {
            if (!repeatsComparison(input, next, input.blocks[next - 1].end, cmp)) return null;
            repeated = next;
            next = equalArm(input.blocks[next].exit.branch);
        }
        const back = input.blocks[next];
        if (back.exit != .repeat or back.exit.repeat.target != header or back.exit.repeat.exits or
            back.end != input.blocks[next - 1].end + 2 or !increments(input, back, i)) return null;
        return .{ .lhs = lhs, .len = b.rhs, .rhs = rhs, .limit = limit, .indirect = indirect, .repeated = repeated };
    }

    pub const Order = struct { less: ir.Ref, greater: ir.Ref, equal: ir.Ref };

    // A complete unsigned ordering can dispatch straight to its exits if
    // none needs the loop index, either byte, or any other loop definition.
    pub fn order(p: Prefix, input: ir.Function, header: ir.Ref) ?Order {
        const guard = input.blocks[header].exit.branch;
        const a = input.blocks[guard.yes].exit.branch;
        const b = input.blocks[p.repeated orelse return null].exit.branch;
        if (a.signed or b.signed) return null;
        const result: Order = if (a.op == .lt and b.op == .gt)
            .{ .less = a.yes, .greater = b.yes, .equal = guard.no }
        else if (a.op == .gt and b.op == .lt)
            .{ .less = b.yes, .greater = a.yes, .equal = guard.no }
        else
            return null;
        for ([_]ir.Ref{ result.less, result.greater, result.equal }) |target| {
            const arm = input.blocks[target];
            const first = input.blocks[target - 1].end;
            if (arm.exit != .ret or arm.end != first + 1 or arm.exit.ret != first or input.values[first].kind != .constant) return null;
        }
        return result;
    }

    fn equalArm(b: ir.Branch) ir.Ref {
        return if (std.math.compare(0, b.op, 0)) b.yes else b.no;
    }
};

// A direct arm may repeat the tail of its parent's comparison with a
// different predicate. Match only reads and pure operations: each
// repeated check already passed on this path.
pub fn repeatsComparison(input: ir.Function, index: usize, start: usize, guard: ir.Branch) bool {
    const block = input.blocks[index];
    if (block.exit != .branch or block.end == start) return false;
    const b = block.exit.branch;
    const count = block.end - start;
    const parent = input.parent(index) catch unreachable;
    // loopLimit can compare against a different stop on the taken edge.
    if (parent != 0 and input.blocks[parent - 1].exit == .enter) return false;
    const end = input.blocks[parent].end;
    if (count > end - (if (parent == 0) 0 else input.blocks[parent - 1].end)) return false;
    const Match = struct {
        first: usize,
        distance: ir.Ref,

        const Self = @This();

        fn original(m: Self, ref: ir.Ref) ir.Ref {
            return if (ref < m.first) ref else ref - m.distance;
        }
    };
    const m: Match = .{ .first = start, .distance = block.end - end };
    if (guard.lhs != m.original(b.lhs) or guard.rhs != m.original(b.rhs)) return false;
    for (input.values[end - count .. end], input.values[start..block.end]) |prev, v| {
        if (prev.width != v.width or std.meta.activeTag(prev.kind) != std.meta.activeTag(v.kind)) return false;
        switch (v.kind) {
            .constant => |n| if (prev.kind.constant != n) return false,
            .load => |l| {
                const p = prev.kind.load;
                if (l.is_volatile or p.is_volatile or p.offset != l.offset or p.ptr != m.original(l.ptr)) return false;
            },
            .bounds => |c| {
                const p = prev.kind.bounds;
                if (p.inclusive != c.inclusive or p.index != m.original(c.index) or p.len != m.original(c.len)) return false;
            },
            .binary => |a| {
                const p = prev.kind.binary;
                if ((a.op != .add and a.op != .mul) or p.op != a.op or p.bits != a.bits or p.pointer_check != a.pointer_check or
                    p.lhs != m.original(a.lhs) or p.rhs != m.original(a.rhs)) return false;
            },
            else => return false,
        }
    }
    return true;
}
