//! Byte loops in validated IR. Copies and swaps require non-wrapping
//! ranges in which no byte is read again after it changed. Prefix scans
//! require page-bounded reads.
//! Backends only translate these facts: a new condition belongs here.

const std = @import("std");
const testing = std.testing;

const ir = @import("ir");
const memory = @import("memory");

/// A copy or swap of a small constant number of bytes, all on one line.
pub const Loop = struct {
    src: ir.Ref,
    dst: ir.Ref,
    bytes: u8,
    swap: bool,

    /// Unsigned 64-bit conditions under which loading each whole view and
    /// then storing it equals the original loop, in memory and in traps:
    /// `src <= last_base`, `dst <= last_base` and either
    /// `src -% dst +% bias >= apart` or, with `same`, `src == dst`.
    /// Otherwise run the original loop: it can trap after some stores, or
    /// read bytes it has just written.
    pub const Guard = struct {
        /// The highest base whose last byte still has an address.
        last_base: u64,
        /// Shifts the overlapping differences to start at zero. A copy only
        /// rereads its stores if dst is ahead of src: [1-n, -1]. A swap does
        /// so in both directions, [1-n, n-1], except from one range to itself.
        bias: u64,
        apart: u64,
        same: bool,
    };

    pub fn guard(loop: Loop) Guard {
        const n: u64 = loop.bytes;
        return .{ .last_base = 0 -% n, .bias = n - 1, .apart = if (loop.swap) 2 * n - 1 else n - 1, .same = loop.swap };
    }
};

// A byte index already is its offset. Only checked full-width MUL is
// eligible: wrapping products can supply flags to a following overflow.
pub fn unitStride(values: []const ir.Value, index: usize) bool {
    const v = values[index];
    const b = v.kind.binary;
    return v.width == .qword and b.op == .mul and b.bits == 0 and
        values[b.rhs].kind == .constant and values[b.rhs].kind.constant == 1;
}

// Match a transfer that one wide access per view can replace. Only widen
// one source line, so every trap and store keeps its line.
pub fn match(input: ir.Function, entry: ir.Block) ?Loop {
    const t = Transfer.match(input, entry) orelse return null;
    const stop = input.values[t.len].kind;
    if (stop != .constant or stop.constant < 4 or stop.constant > 64 or stop.constant % 4 != 0) return null;
    const header = entry.exit.enter.target;
    for (input.blocks[header..][0..2]) |block| if (block.line != entry.line) return null;
    for (input.values[entry.end..input.blocks[header + 1].end]) |v| if (v.line != entry.line) return null;
    return .{ .src = t.src, .dst = t.dst, .bytes = @intCast(stop.constant), .swap = t.swap };
}

/// A complete loop over i in [0, len) whose only effects copy byte i of
/// `src` to `dst`, or exchange the two. Both addresses are formed before
/// either access. The views may overlap, so later reads can see earlier
/// stores, and either address can overflow after some stores.
pub const Transfer = struct {
    src: ir.Ref,
    dst: ir.Ref,
    len: ir.Ref,
    swap: bool,

    pub fn match(input: ir.Function, entry: ir.Block) ?Transfer {
        const b = countedFromZero(input, entry) orelse return null;
        const body = input.blocks[b.yes];
        if (body.exit != .repeat or body.exit.repeat.target != entry.exit.enter.target or body.exit.repeat.exits) return null;
        const first = b.lhs + 1;
        const ops = input.values[first..body.end];
        if (ops.len != 10 and ops.len != 12) return null;

        // Both addresses must be invariant base + index * 1.
        var bases: [2]ir.Ref = undefined;
        for (&bases, [_]u32{ 0, 3 }) |*base, i| {
            base.* = byteBase(input.values, first + i, b.lhs) orelse return null;
            if (base.* >= b.lhs) return null;
        }
        if (!increments(input, body, b.lhs)) return null;

        // The first load picks the source, whichever address came first.
        const swap = ops.len == 12;
        const from_second = !reads(ops[6], first + 2);
        const src = first + @as(u32, if (from_second) 5 else 2);
        const dst = first + @as(u32, if (from_second) 2 else 5);
        if (!reads(ops[6], src) or !writes(ops[ops.len - 3], dst, first + 6)) return null;
        if (swap and (!reads(ops[7], dst) or !writes(ops[8], src, first + 7))) return null;
        return .{ .src = bases[@intFromBool(from_second)], .dst = bases[@intFromBool(!from_second)], .len = b.rhs, .swap = swap };
    }
};

// Match a header that only tests its first parameter against an invariant
// limit, unsigned, and falls through to the body.
fn counted(input: ir.Function, entry: ir.Block) ?ir.Branch {
    if (entry.exit != .enter) return null;
    const header = entry.exit.enter.target;
    const guard = input.blocks[header];
    const i = entry.end;
    if (guard.end != i + entry.exit.enter.len or guard.exit != .branch) return null;
    const b = guard.exit.branch;
    if (b.signed or b.op != .lt or b.lhs != i or b.rhs >= i or b.yes != header + 1) return null;
    return b;
}

fn countedFromZero(input: ir.Function, entry: ir.Block) ?ir.Branch {
    const b = counted(input, entry) orelse return null;
    const start = input.values[input.arguments[entry.exit.enter.start]].kind;
    if (entry.exit.enter.len != 1 or start != .constant or start.constant != 0) return null;
    return b;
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
    return elementBase(values, first, i, 1);
}

// Three adjacent values form the checked address base + i * stride.
pub fn elementBase(values: []const ir.Value, first: ir.Ref, i: ir.Ref, stride: u64) ?ir.Ref {
    const scale = values[first].kind;
    const mul = values[first + 1].kind;
    const add = values[first + 2].kind;
    if (scale != .constant or scale.constant != stride or
        values[first + 1].width != .qword or mul != .binary or mul.binary.op != .mul or mul.binary.bits != 0 or
        mul.binary.lhs != i or mul.binary.rhs != first or mul.binary.pointer_check != .none or
        add != .binary or add.binary.op != .add or add.binary.bits != 0 or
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

/// A byte search that can do arbitrary work on a hit. On a miss only the
/// cursor may change, including through a join with the hit arm, so any
/// run of misses can be skipped by advancing the cursor alone.
pub const Scan = struct {
    base: ir.Ref,
    needle: ir.Ref,

    pub fn match(input: ir.Function, entry: ir.Block) ?Scan {
        const b = counted(input, entry) orelse return null;
        const header = entry.exit.enter.target;
        const i = b.lhs;
        const start = input.blocks[header].end;
        const body = input.blocks[b.yes];
        if (body.end != start + 4 or body.exit != .branch) return null;
        const cmp = body.exit.branch;
        if (cmp.lhs != body.end - 1 or cmp.rhs >= i or !reads(input.values[cmp.lhs], cmp.lhs - 1)) return null;
        const base = byteBase(input.values, start, i) orelse return null;
        if (base >= i) return null;
        const miss = switch (cmp.op) {
            .eq => cmp.no,
            .neq => cmp.yes,
            else => return null,
        };
        const arm = input.blocks[miss];
        const join = arm.exit == .jump;
        if (join and (arm.end != input.blocks[miss - 1].end or arm.exit.jump.len != 1)) return null;
        const next = if (join) arm.exit.jump.target else miss;
        const first = input.blocks[next - 1].end;
        const back = input.blocks[next];
        if (back.exit != .repeat or back.exit.repeat.target != header or back.exit.repeat.exits or
            back.end != first + 2 + @as(u32, @intFromBool(join)) or !increments(input, back, i)) return null;
        if (join and input.values[first].kind != .merge) return null;
        const t = back.exit.repeat;
        for (input.arguments[t.start..][1..t.len], i + 1..) |ref, param| {
            const source = if (join and ref == first) arm.exit.jump.value else ref;
            if (source != param) return null;
        }
        return .{ .base = base, .needle = cmp.rhs };
    }
};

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
        const b = countedFromZero(input, entry) orelse return null;
        const header = entry.exit.enter.target;
        const i = b.lhs;
        const body = input.blocks[b.yes];
        const first = i + 1;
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

test "the wide transfer guard is exact for every overlap and address limit" {
    // Tag each byte with its first offset, then compare the byte loop with
    // reading both whole views before storing either.
    for ([_]bool{ false, true }) |swap| {
        var n: u8 = 4;
        while (n <= 64) : (n += 4) {
            const g = (Loop{ .src = 0, .dst = 0, .bytes = n, .swap = swap }).guard();
            const span: u8 = n + 2;
            for (0..2 * @as(usize, span) + 1) |src| {
                const dst = span;
                var stream: [3 * 66 + 1]u8 = undefined;
                for (&stream, 0..) |*byte, i| byte.* = @intCast(i);
                const before = stream;
                var whole = before;
                for (0..n) |i| {
                    const byte = stream[src + i];
                    if (swap) stream[src + i] = stream[dst + i];
                    stream[dst + i] = byte;
                }
                if (swap) @memcpy(whole[src..][0..n], before[dst..][0..n]);
                @memcpy(whole[dst..][0..n], before[src..][0..n]);
                const equal = std.mem.eql(u8, &stream, &whole);
                for ([_]i128{ 0, 1 << 63, 1 << 64 }) |center| {
                    var i = -@as(i128, span);
                    while (i <= span) : (i += 1) {
                        // Wide integers state the limits without wrapping. The
                        // addresses themselves can lie on either side of zero.
                        const x = @mod(center + i + @as(i128, @intCast(src)) - dst, 1 << 64);
                        const y = @mod(center + i, 1 << 64);
                        const fits = x + n <= 1 << 64 and y + n <= 1 << 64;
                        const from: u64 = @intCast(x);
                        const to: u64 = @intCast(y);
                        const clear = from -% to +% g.bias >= g.apart or (g.same and from == to);
                        try testing.expectEqual(fits and equal, from <= g.last_base and to <= g.last_base and clear);
                    }
                }
            }
        }
    }
}

test "transfers stream in the direction of their first load through any overlap" {
    const one: ir.Value = .{ .width = .qword, .kind = .{ .constant = 1 } };
    // Try every sequence of two or four byte loads and stores to the two
    // addresses, where a store can use the value of any earlier access.
    for ([_]u32{ 2, 4 }) |count| {
        var accepted: usize = 0;
        var sequences: usize = 1;
        for (0..count) |k| sequences *= 2 + 2 * k;
        for (0..sequences) |sequence| {
            var values: [17]ir.Value = undefined;
            values[0..11].* = .{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .parameter = 1 } },
                .{ .width = .qword, .kind = .{ .parameter = 2 } },
                .{ .width = .qword, .kind = .{ .constant = 0 } },
                .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } },
                one,
                .{ .width = .qword, .kind = .{ .binary = .{ .op = .mul, .lhs = 4, .rhs = 5 } } },
                .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 6, .pointer_check = .offset } } },
                one,
                .{ .width = .qword, .kind = .{ .binary = .{ .op = .mul, .lhs = 4, .rhs = 8 } } },
                .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 1, .rhs = 9, .pointer_check = .offset } } },
            };
            var rest: u32 = @intCast(sequence);
            for (0..count) |k| {
                const choices: u32 = @intCast(2 + 2 * k);
                const choice = rest % choices;
                rest /= choices;
                const ptr: ir.Ref = if (choice % 2 == 0) 7 else 10;
                values[11 + k] = .{ .width = .byte, .kind = if (choice < 2)
                    .{ .load = .{ .ptr = ptr, .offset = 0 } }
                else
                    .{ .store = .{ .ptr = ptr, .offset = 0, .value = 10 + choice / 2 } } };
            }
            const end = 13 + count;
            values[end - 2] = one;
            values[end - 1] = .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 4, .rhs = end - 2 } } };
            var blocks = [_]ir.Block{
                .{ .end = 4, .exit = .{ .enter = .carry(1, 0, 1) } },
                .{ .end = 5, .exit = .{ .branch = .{ .lhs = 4, .rhs = 2, .op = .lt, .signed = false, .yes = 2, .no = 3 } } },
                .{ .end = end, .exit = .{ .repeat = .carry(1, 1, 1) } },
                .{ .end = end, .exit = .{ .ret = 4 } },
            };
            const f: ir.Function = .{ .values = values[0..end], .arguments = &.{ 3, end - 1 }, .blocks = &blocks, .result = .qword };
            try f.validate();
            const t = Transfer.match(f, blocks[0]) orelse continue;
            accepted += 1;
            try testing.expectEqual(2, t.len);
            for (0..6) |len| for (0..8) |src| for (0..8) |dst| {
                var expected: [13]u8 = undefined;
                for (&expected, 0..) |*byte, i| byte.* = @intCast(i * 19 + 1);
                var cells: [expected.len]memory.Cell = undefined;
                var mem = memory.Memory.init(&cells);
                const base = try mem.alloc(expected.len, 1);
                for (expected, 0..) |byte, i| try mem.store(base + i, 1, byte);
                // Run the facts one byte at a time over plain bytes.
                const views = [_]usize{ src, dst };
                for (0..len) |i| {
                    const byte = expected[views[t.src] + i];
                    if (t.swap) expected[views[t.src] + i] = expected[views[t.dst] + i];
                    expected[views[t.dst] + i] = byte;
                }
                var scratch: [values.len]u64 = undefined;
                try testing.expectEqual(len, try f.executeMemory(&.{ base + src, base + dst, len }, &.{}, scratch[0..end], 32, &mem, &.{}));
                for (expected, 0..) |byte, i| try testing.expectEqual(byte, try mem.load(base + i, 1));
            };
            // Each change copies other bytes, or a different number of them.
            for ([_]usize{ 3, 5, 8, end - 2 }) |constant| {
                const n = &values[constant].kind.constant;
                n.* += 1;
                try testing.expect(Transfer.match(f, blocks[0]) == null);
                n.* -= 1;
            }
            const b = &blocks[1].exit.branch;
            b.signed = true;
            try testing.expect(Transfer.match(f, blocks[0]) == null);
            b.signed = false;
            b.op = .lte;
            try testing.expect(Transfer.match(f, blocks[0]) == null);
        }
        // One copy or swap starting from each side.
        try testing.expectEqual(2, accepted);
    }
}

test "scans skip only bytes whose whole iteration just advances the cursor" {
    const one: ir.Value = .{ .width = .qword, .kind = .{ .constant = 1 } };
    const param: ir.Value = .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 5 } } };
    const values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .byte, .kind = .{ .parameter = 2 } },
        .{ .width = .qword, .kind = .{ .parameter = 3 } },
        .{ .width = .qword, .kind = .{ .constant = 99 } },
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
    // Each arm either records the cursor or keeps the state.
    var accepted: usize = 0;
    for (std.enums.values(std.math.CompareOperator)) |op| for ([_]ir.Ref{ 5, 6 }) |yes| for ([_]ir.Ref{ 5, 6 }) |no| {
        const blocks = [_]ir.Block{
            .{ .end = 5, .exit = .{ .enter = .carry(1, 0, 2) } },
            .{ .end = 7, .exit = .{ .branch = .{ .lhs = 5, .rhs = 1, .op = .lt, .signed = false, .yes = 2, .no = 6 } } },
            .{ .end = 11, .exit = .{ .branch = .{ .lhs = 10, .rhs = 2, .op = op, .signed = false, .yes = 3, .no = 4 } } },
            .{ .end = 11, .exit = .{ .jump = .{ .target = 5, .value = yes } } },
            .{ .end = 11, .exit = .{ .jump = .{ .target = 5, .value = no } } },
            .{ .end = 14, .exit = .{ .repeat = .carry(1, 2, 2) } },
            .{ .end = 14, .exit = .{ .ret = 6 } },
        };
        const f: ir.Function = .{ .values = &values, .arguments = &.{ 3, 4, 13, 11 }, .blocks = &blocks, .result = .qword };
        try f.validate();
        const scan = Scan.match(f, blocks[0]) orelse continue;
        accepted += 1;
        try testing.expectEqual(Scan{ .base = 0, .needle = 2 }, scan);
        // From any cursor, a byte on either side of the needle is a miss.
        for (0..4) |start| for ([_]u8{ 6, 8 }) |byte| {
            var cells: [4]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const base = try mem.input(&@as([4]u8, @splat(byte)), 1);
            var scratch: [values.len]u64 = undefined;
            try testing.expectEqual(99, try f.executeMemory(&.{ base, 4, 7, start }, &.{}, &scratch, 64, &mem, &.{}));
        };
    };
    // Equality and inequality, whatever the hit does.
    try testing.expectEqual(4, accepted);
}
