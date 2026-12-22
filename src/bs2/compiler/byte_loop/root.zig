//! A fixed-size streaming copy or swap in validated IR. Widening requires
//! disjoint, non-wrapping byte ranges. Otherwise run the original loop.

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

fn writes(v: ir.Value, ptr: ir.Ref, value: ir.Ref) bool {
    if (v.width != .byte or v.kind != .store) return false;
    const s = v.kind.store;
    return !s.is_volatile and s.offset == 0 and s.ptr == ptr and s.value == value;
}
