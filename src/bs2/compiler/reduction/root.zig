//! Bounds for sums carried around a counted loop. Input is validated IR.
//!
//! A one-block body runs at most `trips` times. If every term is at most T,
//! each prefix of seed + term + ... is at most seed + trips * T, so when that
//! fits the sum cannot overflow. An address formed in the body cannot wrap if
//! its base fits together with the largest offset any trip adds. Nothing here
//! depends on a target or pointer validity: memory operands are unknown words
//! of their width.

const std = @import("std");

const ir = @import("ir");

/// Longer bodies have no proof. One bit per value fits a register.
pub const max_values = 64;

/// A word of width w holds some integer in [lo, hi], reduced modulo 2^w.
/// Either lo >= 0 and hi < 2^w, or lo >= -2^(w-1) and hi < 2^(w-1).
const Range = struct {
    lo: i128,
    hi: i128,

    fn full(w: ir.Width) Range {
        return .{ .lo = 0, .hi = w.mask() };
    }

    fn signedLimits(w: ir.Width) Range {
        const max: i128 = w.mask() >> 1;
        return .{ .lo = -max - 1, .hi = max };
    }

    fn unsigned(r: Range, w: ir.Width) Range {
        return if (r.lo >= 0) r else full(w);
    }

    fn signed(r: Range, w: ir.Width) Range {
        const limits = signedLimits(w);
        return if (r.hi <= limits.hi) r else limits;
    }

    fn within(r: Range, limits: Range) bool {
        return r.lo >= limits.lo and r.hi <= limits.hi;
    }

    // The operation traps outside its limits. If it always does, no result
    // exists, so any range describes it.
    fn clip(r: Range, limits: Range) Range {
        const both: Range = .{ .lo = @max(r.lo, limits.lo), .hi = @min(r.hi, limits.hi) };
        return if (both.lo <= both.hi) both else limits;
    }
};

pub const Loop = struct {
    /// Definitions of the body start here.
    first: ir.Ref,
    index: ir.Ref,
    next: ir.Ref,
    start: u64,
    step: u64,
    /// The most times the body can run.
    trips: u64,
    /// Bit i: the checked operation at first + i never fails.
    safe: u64,
    guard: Guard = .{},
};

/// If base + last fits in a qword for every base, no guarded addition wraps on
/// any trip. Otherwise each one still needs its own check, in its own place.
pub const Guard = struct {
    pub const max_bases = 4;
    /// Defined before the loop. No trip can add more than last to it.
    pub const Base = struct { ref: ir.Ref, last: u64 };

    /// Bit i: the address computed at first + i. Zero without a guard.
    checks: u64 = 0,
    bases: [max_bases]?Base = @splat(null),
};

pub fn fits(loop: ?Loop, i: usize) bool {
    const l = loop orelse return false;
    return contains(l, l.safe, i);
}

pub fn guarded(loop: ?Loop, i: usize) bool {
    const l = loop orelse return false;
    return contains(l, l.guard.checks, i);
}

fn contains(l: Loop, bits: u64, i: usize) bool {
    return i >= l.first and i - l.first < max_values and bits >> @intCast(i - l.first) & 1 != 0;
}

/// Facts about a block that is the whole body of a counted loop. The index
/// may lie past the last block, as after a loop without a condition.
pub fn body(f: ir.Function, block: usize) ?Loop {
    var ranges: [max_values]Range = undefined;
    return analyze(f, block, &ranges);
}

/// The same facts, for a backend that can specialize a loop. The guard is
/// evaluated once, before the first trip.
pub fn guardedBody(f: ir.Function, block: usize) ?Loop {
    var ranges: [max_values]Range = undefined;
    var loop = analyze(f, block, &ranges) orelse return null;
    loop.guard = addressGuard(f, block, &loop, &ranges) orelse .{};
    return loop;
}

// Only worthwhile if it removes the last check from the body. One remaining
// trap, call or volatile access already keeps the trips in order.
fn addressGuard(f: ir.Function, block: usize, loop: *const Loop, ranges: *const [max_values]Range) ?Guard {
    var guard: Guard = .{};
    for (f.values[loop.first..f.blocks[block].end], loop.first..) |v, i| {
        if (fits(loop.*, i)) continue;
        switch (v.kind) {
            .constant, .copy, .widen, .widen_signed => continue,
            .narrow => |n| if (!n.checked) continue,
            inline .load, .store => |access| if (!access.is_volatile) continue,
            .binary => |op| switch (op.op) {
                .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor => if (op.pointer_check == .none) continue,
                .add => if (op.pointer_check == .offset and op.bits == 0 and v.width == .qword and op.lhs < f.blocks[block - 2].end) {
                    const last: u64 = @intCast(operand(f, loop, ranges, op.rhs).unsigned(.qword).hi);
                    // The lower half of the address space must pass, or the
                    // guard could fail for ordinary pointers.
                    if (last > std.math.maxInt(i64)) return null;
                    for (&guard.bases) |*slot| {
                        if (slot.*) |*base| {
                            if (base.ref != op.lhs) continue;
                            base.last = @max(base.last, last);
                        } else slot.* = .{ .ref = op.lhs, .last = last };
                        break;
                    } else return null;
                    guard.checks |= @as(u64, 1) << @intCast(i - loop.first);
                    continue;
                },
                else => {},
            },
            else => {},
        }
        return null;
    }
    return guard;
}

fn analyze(f: ir.Function, block: usize, ranges: *[max_values]Range) ?Loop {
    if (block < 2 or block >= f.blocks.len or f.blocks[block].exit != .repeat) return null;
    const entry = f.blocks[block - 2];
    const header = f.blocks[block - 1];
    if (entry.exit != .enter or header.exit != .branch) return null;
    const values = f.values[header.end..f.blocks[block].end];
    if (values.len > max_values) return null;
    const enter = entry.exit.enter;
    const back = f.blocks[block].exit.repeat;
    const b = header.exit.branch;
    // Every repeat lies after the guard and at or before the final back
    // edge. With adjacent guard and final repeat there is only one step.
    if (back.target != block - 1 or back.exits or f.values[entry.end].kind.loop_param.back != block) return null;
    if (b.yes != block or b.signed or b.op != .lt) return null;
    if (b.lhs < entry.end or b.lhs - entry.end >= enter.len) return null;

    // The index grows by a checked constant, so it never revisits a value
    // below the limit, even if the limit itself changes.
    const slot = b.lhs - entry.end;
    const seed = f.values[f.arguments[enter.start + slot]].kind;
    const next = f.arguments[back.start + slot];
    if (seed != .constant or next < header.end or f.values[next].kind != .binary) return null;
    const inc = f.values[next].kind.binary;
    const step = f.values[inc.rhs].kind;
    if (inc.op != .add or inc.lhs != b.lhs or step != .constant or step.constant == 0) return null;
    const limit: u64 = @intCast(outer(f.values, b.rhs).hi);
    var loop: Loop = .{
        .first = header.end,
        .index = b.lhs,
        .next = next,
        .start = seed.constant,
        .step = step.constant,
        .trips = std.math.divCeil(u64, limit -| seed.constant, step.constant) catch unreachable,
        .safe = 0,
    };
    // Without a trip the body never runs. Any claim about it holds, but
    // make none: the index would have no range.
    if (loop.trips == 0) return null;

    for (values, 0..) |v, i| {
        const result = evaluate(f, &loop, ranges, v);
        ranges[i] = result.range;
        var safe = result.safe;
        if (v.kind == .binary) carried: {
            const op = v.kind.binary;
            if (op.op != .add or op.pointer_check != .none or op.lhs < entry.end or op.lhs - entry.end >= enter.len) break :carried;
            const k = op.lhs - entry.end;
            const initial = f.values[f.arguments[enter.start + k]].kind;
            if (f.arguments[back.start + k] != header.end + i or initial != .constant) break :carried;
            const term = operand(f, &loop, ranges, op.rhs).unsigned(v.width).hi;
            const total = @as(i128, initial.constant) +| @as(i128, loop.trips) *| term;
            if (total > limitOf(v).hi) break :carried;
            safe = true;
            ranges[i] = .{ .lo = initial.constant, .hi = total };
        }
        loop.safe |= @as(u64, @intFromBool(safe)) << @intCast(i);
    }
    return loop;
}

// Definitions before the body. Only their form is known here, not the
// guards that dominate them.
fn outer(values: []const ir.Value, ref: ir.Ref) Range {
    const v = values[ref];
    return switch (v.kind) {
        .constant => |n| .{ .lo = n, .hi = n },
        .widen => |src| .full(values[src].width),
        else => .full(v.width),
    };
}

fn operand(f: ir.Function, loop: *const Loop, ranges: *const [max_values]Range, ref: ir.Ref) Range {
    if (ref >= loop.first) return ranges[ref - loop.first];
    if (ref == loop.index) return .{
        .lo = loop.start,
        .hi = @as(i128, loop.start) + @as(i128, loop.trips - 1) * loop.step,
    };
    return outer(f.values, ref);
}

// The values a checked operation can produce without trapping.
fn limitOf(v: ir.Value) Range {
    const b = v.kind.binary;
    return switch (b.op) {
        .add_signed, .sub_signed, .mul_signed => .signedLimits(v.width),
        else => if (b.bits == 0) .full(v.width) else .{ .lo = 0, .hi = ir.lowMask(b.bits) },
    };
}

fn evaluate(f: ir.Function, loop: *const Loop, ranges: *const [max_values]Range, v: ir.Value) struct { range: Range, safe: bool = false } {
    const unknown: Range = .full(v.width);
    switch (v.kind) {
        .constant => |n| return .{ .range = .{ .lo = n, .hi = n } },
        .widen => |src| return .{ .range = operand(f, loop, ranges, src).unsigned(f.values[src].width) },
        .widen_signed => |src| return .{ .range = operand(f, loop, ranges, src).signed(f.values[src].width) },
        .nonnegative => |src| {
            const r = operand(f, loop, ranges, src).signed(v.width);
            return .{ .range = r.clip(.{ .lo = 0, .hi = Range.signedLimits(v.width).hi }), .safe = r.lo >= 0 };
        },
        .binary => |b| {
            if (b.pointer_check != .none) return .{ .range = unknown };
            const limits = limitOf(v);
            const signed = limits.lo < 0;
            var x = operand(f, loop, ranges, b.lhs);
            var y = operand(f, loop, ranges, b.rhs);
            x = if (signed) x.signed(v.width) else x.unsigned(v.width);
            y = if (signed) y.signed(v.width) else y.unsigned(v.width);
            const r: Range = switch (b.op) {
                .add, .add_signed => .{ .lo = x.lo + y.lo, .hi = x.hi + y.hi },
                .sub, .sub_signed => .{ .lo = x.lo - y.hi, .hi = x.hi - y.lo },
                .mul, .mul_signed => product: {
                    // Two u64 factors can exceed i128. Saturating there is
                    // still far outside every limit.
                    const corners = [_]i128{ x.lo *| y.lo, x.lo *| y.hi, x.hi *| y.lo, x.hi *| y.hi };
                    const min, const max = std.mem.minMax(i128, &corners);
                    // Only a square of one value is nonnegative. Two different
                    // values with the same range can have opposite signs.
                    break :product .{ .lo = if (b.lhs == b.rhs) @max(min, 0) else min, .hi = max };
                },
                else => return .{ .range = unknown },
            };
            return .{ .range = r.clip(limits), .safe = r.within(limits) };
        },
        else => return .{ .range = unknown },
    }
}

/// What a value contributes to a Leaf.
pub const Role = enum { other, index, address, byte, pixel, difference, signed_difference, square, term, advance, reduce };

/// An entire function that only sums terms of bytes at two bases, for i in
/// 0..n. Every value has a role, so an emitter can replace the whole body.
/// Reading the bases as pointers is the caller's ABI obligation.
pub const Leaf = struct {
    /// Borrowed from the function.
    values: []const ir.Value,
    total: ir.Ref,
    roles: [max_values]Role,
    /// The largest term, and the largest value on the way to any term. Null
    /// if computing a term can overflow even its own width.
    term: u64,
    peak: ?u64,

    /// The largest term, if every intermediate fits the carrier too. A term
    /// multiplied by zero could have overflowed beforehand.
    pub fn maxTerm(leaf: *const Leaf, carrier: ir.Width) ?u64 {
        const peak = leaf.peak orelse return null;
        return if (peak <= carrier.mask()) leaf.term else null;
    }

    /// The largest sum over every length the parameter can hold.
    pub fn maxSum(leaf: *const Leaf, carrier: ir.Width) ?u64 {
        const sum = @as(u128, leaf.maxTerm(carrier) orelse return null) * leaf.values[2].width.mask();
        return if (sum <= carrier.mask()) @intCast(sum) else null;
    }

    /// The longest input whose sum fits, or null without a term bound.
    pub fn maxLength(leaf: *const Leaf, carrier: ir.Width) ?u64 {
        const term = leaf.maxTerm(carrier) orelse return null;
        return if (term == 0) std.math.maxInt(u64) else carrier.mask() / term;
    }
};

fn literal(v: ir.Value, n: u64) bool {
    return v.kind == .constant and v.kind.constant == n;
}

/// Match parameters (qword base, qword base, length), two zero seeds, one
/// loop and a return of the sum. Account for every value in the body.
pub fn recognize(f: ir.Function) ?Leaf {
    if (f.blocks.len != 4 or f.values.len > max_values) return null;
    var ranges: [max_values]Range = undefined;
    const loop = analyze(f, 2, &ranges) orelse return null;
    if (loop.start != 0 or loop.step != 1) return null;
    const entry, const header, const latch, const done = f.blocks[0..4].*;
    // Neither the header nor the exit may hide other work.
    if (entry.end != 5 or header.end != 7 or latch.end != done.end or done.exit != .ret) return null;
    const v = f.values;
    for (v[0..3]) |arg| if (arg.kind != .parameter) return null;
    if (v[0].width != .qword or v[1].width != .qword or !literal(v[3], 0) or !literal(v[4], 0)) return null;
    const guard = header.exit.branch;
    const index = loop.index;
    const sum = done.exit.ret;
    if (guard.rhs != 2 or guard.no != 3 or entry.exit.enter.len != 2) return null;
    if (sum < entry.end or sum >= header.end or sum == index or v[sum].width != .qword) return null;
    const total = f.arguments[latch.exit.repeat.start + (sum - entry.end)];
    if (total < header.end or v[loop.next].kind.binary.bits != 0) return null;

    var leaf: Leaf = .{ .values = v, .total = total, .roles = @splat(.other), .term = 0, .peak = 0 };
    if (v[index].width == .qword) leaf.roles[index] = .index;
    for (v[header.end..], header.end..) |value, i| {
        const role = &leaf.roles[i];
        switch (value.kind) {
            .constant => if (value.width == .qword) {
                role.* = .term;
            },
            .widen => |src| {
                if (src == index and value.width == .qword) {
                    role.* = .index;
                } else if (leaf.roles[src] == .byte) {
                    role.* = switch (value.width) {
                        .dword => .pixel,
                        .qword => .term,
                        else => return null,
                    };
                } else return null;
            },
            .widen_signed => |src| {
                if (value.width != .qword or leaf.roles[src] != .difference) return null;
                role.* = .signed_difference;
            },
            .nonnegative => |src| {
                if (leaf.roles[src] != .square) return null;
                role.* = .term;
            },
            .load => |load| {
                if (load.is_volatile or load.offset != 0 or value.width != .byte or leaf.roles[load.ptr] != .address) return null;
                role.* = .byte;
            },
            .binary => |op| {
                if (op.bits != 0) return null;
                const lhs = leaf.roles[op.lhs];
                const rhs = leaf.roles[op.rhs];
                if (op.pointer_check == .offset) {
                    if (op.op != .add or op.lhs >= 2 or rhs != .index) return null;
                    role.* = .address;
                } else if (op.pointer_check != .none) {
                    return null;
                } else if (i == loop.next) {
                    role.* = .advance;
                } else if (i == total) {
                    if (op.op != .add or op.lhs != sum or rhs != .term) return null;
                    role.* = .reduce;
                } else if (op.op == .mul and lhs == .index and literal(v[op.rhs], 1)) {
                    role.* = .index;
                } else if (op.op == .sub_signed and lhs == .pixel and rhs == .pixel) {
                    role.* = .difference;
                } else if (op.op == .mul_signed and lhs == .signed_difference and op.lhs == op.rhs) {
                    role.* = .square;
                } else if ((op.op == .add or op.op == .mul) and lhs == .term and rhs == .term) {
                    role.* = .term;
                } else return null;
            },
            else => return null,
        }
        if (role.* == .term) {
            const r = ranges[i - header.end];
            const checked = value.kind != .constant and value.kind != .widen;
            if (checked and !fits(loop, i)) leaf.peak = null;
            if (leaf.peak) |*peak| peak.* = @max(peak.*, @as(u64, @intCast(r.hi)));
        }
    }
    if (leaf.roles[total] != .reduce) return null;
    leaf.term = @intCast(ranges[v[total].kind.binary.rhs - header.end].hi);
    return leaf;
}

const testing = std.testing;

// Four unknown bytes feed a random tree of operations, whose result is added
// to a seed on every trip. Loads come from the same addresses each time, so
// one extreme term can recur on every trip.
const Sample = struct {
    values: std.ArrayList(ir.Value) = .empty,
    arguments: [6]ir.Ref = undefined,
    blocks: [4]ir.Block = undefined,

    const loads = 4;
    const header = 8; // Four bases, the length and three constants.
    const first = header + 2;

    fn add(s: *Sample, width: ir.Width, kind: @FieldType(ir.Value, "kind")) !ir.Ref {
        try s.values.append(testing.allocator, .{ .width = width, .kind = kind });
        return @intCast(s.values.items.len - 1);
    }

    fn function(s: *Sample) ir.Function {
        return .{ .values = s.values.items, .arguments = s.arguments[0..], .blocks = &s.blocks, .result = s.values.items[header + 1].width };
    }

    fn init(s: *Sample, length: ir.Width, limit: ?u64, start: u64, sum: ir.Width) !void {
        s.values.clearRetainingCapacity();
        for (0..loads) |i| _ = try s.add(.qword, .{ .parameter = @intCast(i) });
        const n = try s.add(length, .{ .parameter = loads });
        const bound = if (limit) |c| try s.add(length, .{ .constant = c }) else try s.add(length, .{ .copy = n });
        _ = try s.add(length, .{ .constant = start });
        _ = try s.add(sum, .{ .constant = 0 });
        const param: @FieldType(ir.Value, "kind") = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } };
        _ = try s.add(length, param);
        _ = try s.add(sum, param);
        s.arguments[0..2].* = .{ bound + 1, bound + 2 };
        for (0..loads) |i| _ = try s.add(.byte, .{ .load = .{ .ptr = @intCast(i), .offset = 0 } });
        s.blocks = .{
            .{ .end = header, .exit = .{ .enter = .carry(1, 0, 2) } },
            .{ .end = first, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = header, .rhs = bound, .yes = 2, .no = 3 } } },
            undefined,
            undefined,
        };
    }

    fn finish(s: *Sample, term: ir.Ref, step: u64) !void {
        const sum = s.values.items[header + 1].width;
        const total = try s.add(sum, .{ .binary = .{ .op = .add, .lhs = header + 1, .rhs = term } });
        const length = s.values.items[header].width;
        const by = try s.add(length, .{ .constant = step });
        const next = try s.add(length, .{ .binary = .{ .op = .add, .lhs = header, .rhs = by } });
        s.arguments[2..4].* = .{ next, total };
        s.blocks[2] = .{ .end = next + 1, .exit = .{ .repeat = .carry(1, 2, 2) } };
        s.blocks[3] = .{ .end = next + 1, .exit = .{ .ret = header + 1 } };
    }
};

// Each byte at both extremes and two values between them.
const Point = [Sample.loads]u64;
const points: [256]Point = blk: {
    @setEvalBranchQuota(5000);
    var result: [256]Point = undefined;
    for (&result, 0..) |*point, i| {
        for (point, 0..) |*byte, j| byte.* = ([_]u8{ 0, 1, 128, 255 })[i >> (2 * j) & 3];
    }
    break :blk result;
};

// Every node has at most one consumer, except that a square reads one twice.
// Then interval bounds are attained, so the proof must hold exactly when no
// point fails. A word read with the other signedness loses that precision.
const Node = struct {
    ref: ir.Ref,
    width: ir.Width,
    signed: bool = false,
    exact: bool = true,
    /// Null where this or an earlier operation trapped.
    words: [points.len]?u64,

    fn read(n: *const Node, signed: bool) bool {
        if (n.signed == signed) return n.exact;
        for (n.words) |word| if ((word orelse continue) > n.width.mask() >> 1) return false;
        return n.exact;
    }
};

test "checks disappear exactly when wide arithmetic cannot fail" {
    const seed = 0xb52;
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    var s: Sample = .{};
    defer s.values.deinit(testing.allocator);
    var tally: [2][2]usize = @splat(@splat(0));
    for (0..3000) |case| {
        errdefer std.debug.print("seed {d}, case {d}\n", .{ seed, case });
        const sum = random.enumValue(ir.Width);
        const limit = random.intRangeAtMost(u64, 1, 255);
        const start = random.uintLessThan(u64, limit);
        const step = random.intRangeAtMost(u64, 1, 4);
        const known = random.boolean();
        try s.init(if (known) random.enumValue(ir.Width) else .byte, if (known) limit else null, start, sum);
        var pool: std.ArrayList(Node) = .empty;
        defer pool.deinit(testing.allocator);
        for (0..Sample.loads) |i| {
            var node: Node = .{ .ref = @intCast(Sample.first + i), .width = .byte, .words = undefined };
            for (points, &node.words) |point, *word| word.* = point[i];
            const width = random.enumValue(ir.Width);
            if (width != .byte) node = .{ .ref = try s.add(width, .{ .widen = node.ref }), .width = width, .words = node.words };
            try pool.append(testing.allocator, node);
        }
        var sites: std.ArrayList(struct { ref: ir.Ref, exact: bool, fails: bool }) = .empty;
        defer sites.deinit(testing.allocator);
        var squared = false;
        for (0..random.uintLessThan(usize, 12)) |_| {
            // A square usually becomes unsigned next, as in a sum of squares.
            const convert = squared and random.boolean();
            var x = if (convert) pool.pop().? else pool.swapRemove(random.uintLessThan(usize, pool.items.len));
            var node: Node = .{ .ref = undefined, .width = x.width, .words = undefined };
            squared = false;
            switch (if (convert) 2 else random.uintLessThan(u8, 6)) {
                0, 1 => {
                    if (x.width == .qword) {
                        try pool.append(testing.allocator, x);
                        continue;
                    }
                    node.width = @fromBackingInt(@backingInt(x.width) * 2);
                    node.signed = random.boolean();
                    node.exact = x.read(node.signed);
                    node.ref = try s.add(node.width, if (node.signed) .{ .widen_signed = x.ref } else .{ .widen = x.ref });
                    for (x.words, &node.words) |word, *out| out.* = if (word) |n|
                        if (node.signed) @as(u64, @bitCast(x.width.signedValue(n))) & node.width.mask() else n
                    else
                        null;
                    try pool.append(testing.allocator, node);
                    continue;
                },
                2 => {
                    node.exact = x.read(true);
                    node.ref = try s.add(x.width, .{ .nonnegative = x.ref });
                    for (x.words, &node.words) |word, *out| out.* = if (word) |n| if (x.width.signedValue(n) >= 0) n else null else null;
                },
                else => {
                    squared = random.uintLessThan(u8, 3) == 0;
                    const op: ir.Op = if (squared)
                        if (random.boolean()) .mul else .mul_signed
                    else
                        ([_]ir.Op{ .add, .sub, .mul, .add_signed, .sub_signed, .mul_signed })[random.uintLessThan(usize, 6)];
                    node.signed = switch (op) {
                        .add_signed, .sub_signed, .mul_signed => true,
                        else => false,
                    };
                    var y: Node = undefined;
                    const other = for (pool.items, 0..) |n, i| {
                        if (n.width == x.width) break i;
                    } else null;
                    if (squared) {
                        y = x;
                    } else if (other != null and random.boolean()) {
                        y = pool.swapRemove(other.?);
                    } else {
                        const n = ([_]u64{ 0, 1, 2, 3, 255, 257, 65537, x.width.mask() >> 1, x.width.mask() })[random.uintLessThan(usize, 9)] & x.width.mask();
                        y = .{ .ref = try s.add(x.width, .{ .constant = n }), .width = x.width, .words = @splat(n) };
                    }
                    if (random.boolean()) std.mem.swap(Node, &x, &y);
                    node.exact = x.read(node.signed) and y.read(node.signed);
                    node.ref = try s.add(x.width, .{ .binary = .{ .op = op, .lhs = x.ref, .rhs = y.ref } });
                    for (&x.words, y.words, &node.words) |*a, b, *out| {
                        if (b == null) a.* = null;
                        out.* = if (a.*) |n| op.eval(x.width, n, b.?) catch null else null;
                    }
                },
            }
            // Trapping points no longer reach later operations.
            var fails = false;
            for (x.words, node.words) |before, after| fails = fails or (before != null and after == null);
            try sites.append(testing.allocator, .{ .ref = node.ref, .exact = node.exact, .fails = fails });
            node.exact = node.exact and !fails;
            // The square of -1...3 is at least zero, but only attains it if
            // the value does.
            if (squared) node.exact = node.exact and for (x.words) |word| {
                if (word != null and word.? == 0) break true;
            } else false;
            try pool.append(testing.allocator, node);
        }
        // Zero-extend some result to the sum. Its largest word is the worst term.
        const term = for (pool.items) |n| {
            if (@backingInt(n.width) <= @backingInt(sum)) break n;
        } else continue;
        var worst: ?u64 = null;
        for (term.words) |word| if (word) |n| {
            worst = @max(worst orelse 0, n);
        };
        const top = worst orelse continue;
        const ref = if (term.width == sum) term.ref else try s.add(sum, .{ .widen = term.ref });
        try s.finish(ref, step);
        // Run the loop with integers, then place the seed next to the edge.
        var total: u128 = 0;
        var i: u128 = start;
        while (i < if (known) limit else 255) : (i += step) total += top;
        const wraps = i > s.values.items[Sample.header].width.mask();
        const room = sum.mask() -| @as(u64, @truncate(@min(total, sum.mask())));
        const initial = @min(sum.mask(), switch (random.uintLessThan(u8, 3)) {
            0 => 0,
            1 => room,
            else => room +| 1,
        });
        s.values.items[Sample.header - 1].kind.constant = initial;
        const f = s.function();
        try f.validate();
        const loop = body(f, 2).?;
        const carried = s.arguments[3];
        const over = total + initial > sum.mask();
        try sites.append(testing.allocator, .{ .ref = carried, .exact = term.read(false), .fails = over });
        try sites.append(testing.allocator, .{ .ref = s.arguments[2], .exact = true, .fails = wraps });
        for (sites.items) |site| {
            const safe = fits(loop, site.ref);
            errdefer std.debug.print("value {d}: {any}\n", .{ site.ref, f.values[site.ref] });
            try testing.expect(!(safe and site.fails));
            if (site.exact) try testing.expectEqual(!site.fails, safe);
            if (site.exact) tally[@intFromBool(site.ref == carried)][@intFromBool(safe)] += 1;
        }
    }
    // Both answers must be common for both kinds of check.
    for (tally) |row| for (row) |count| try testing.expect(count > 500);
}

test "a nonzero seed and a full-width term keep the sum checked" {
    var s: Sample = .{};
    defer s.values.deinit(testing.allocator);
    try s.init(.qword, null, 0, .qword);
    s.values.items[Sample.header - 1].kind.constant = 1;
    const term = try s.add(.qword, .{ .constant = std.math.maxInt(u64) });
    try s.finish(term, 1);
    const f = s.function();
    try f.validate();
    const loop = body(f, 2).?;
    try testing.expect(!fits(loop, s.arguments[3]));
    try testing.expect(fits(loop, s.arguments[2]));
}

test "only one checked step per trip under an unsigned limit bounds the sum" {
    var s: Sample = .{};
    defer s.values.deinit(testing.allocator);
    const Change = union(enum) {
        none,
        guard: std.math.CompareOperator,
        signed,
        exits,
        early,
        seed: u32,
        step: ir.Op,
        distance,
        swap,
        wrap,
        pad: u6,
        uncarried,
        triangle,
        widened: ir.Width,
    };
    // 257 trips of at most 255 reach 65535, the largest word.
    for ([_]struct { Change, ir.Width, ?u64, bool }{
        .{ .none, .word, 257, true },
        .{ .none, .qword, 257, true },
        .{ .none, .word, 258, false },
        .{ .none, .byte, null, true },
        .{ .none, .word, null, false },
        .{ .{ .guard = .lte }, .word, 256, false },
        .{ .{ .guard = .neq }, .word, 257, false },
        .{ .signed, .word, 257, false },
        .{ .exits, .word, 257, false },
        .{ .early, .word, 257, false },
        .{ .{ .seed = Sample.header - 2 }, .word, 257, false }, // The index seed is n.
        .{ .{ .seed = Sample.header - 1 }, .word, 257, false }, // The sum seed is n.
        .{ .{ .step = .add_wrap }, .word, 257, false },
        .{ .{ .step = .sub }, .word, 257, false },
        .{ .distance, .word, 257, false },
        .{ .swap, .word, 257, false },
        .{ .wrap, .word, 257, false },
        .{ .{ .pad = 15 }, .word, 128, true }, // 128 * 255 = 32640
        .{ .{ .pad = 15 }, .word, 129, false },
        .{ .uncarried, .word, 257, false },
        .{ .triangle, .word, 256, true }, // 256 trips of at most 255
        .{ .triangle, .word, 257, false },
        .{ .{ .widened = .byte }, .qword, null, true },
        .{ .{ .widened = .word }, .qword, null, false },
    }) |case| {
        const change, const length, const limit, const expected = case;
        errdefer std.debug.print("{any}\n", .{case});
        try s.init(length, limit, 0, .word);
        const term = try s.add(.word, .{ .widen = Sample.first });
        try s.finish(term, 1);
        const v = s.values.items;
        const total = &v[term + 1].kind.binary;
        const step = &v[term + 3].kind.binary;
        switch (change) {
            .none => {},
            .guard => |op| s.blocks[1].exit.branch.op = op,
            .signed => s.blocks[1].exit.branch.signed = true,
            .exits => s.blocks[2].exit.repeat.exits = true,
            // The body is not the last block to repeat.
            .early => for (v[Sample.header..Sample.first]) |*param| {
                param.kind.loop_param.back = 3;
            },
            .seed => |ref| v[ref].kind = .{ .copy = Sample.loads },
            .step => |op| step.op = op,
            .distance => total.pointer_check = .distance,
            .swap => std.mem.swap(ir.Ref, &s.arguments[2], &s.arguments[3]),
            .wrap => total.op = .add_wrap,
            .pad => |bits| total.bits = bits,
            .uncarried => s.arguments[3] = term,
            .triangle => total.rhs = Sample.header,
            .widened => |from| {
                v[Sample.loads].width = from;
                v[Sample.loads + 1].kind = .{ .widen = Sample.loads };
            },
        }
        try testing.expectEqual(expected, fits(body(s.function(), 2), term + 1));
    }
    // A zero step never ends, so nothing bounds the trips.
    try s.init(.word, 1, 0, .word);
    try s.finish(try s.add(.word, .{ .widen = Sample.first }), 0);
    try testing.expect(body(s.function(), 2) == null);
    // The body has room for one bit per value and no more.
    for ([_]usize{ max_values, max_values + 1 }) |len| {
        try s.init(.word, 1, 0, .word);
        const term = try s.add(.word, .{ .widen = Sample.first });
        while (s.values.items.len < Sample.first + len - 3) _ = try s.add(.byte, .{ .constant = 0 });
        try s.finish(term, 1);
        const f = s.function();
        try f.validate();
        const loop = body(f, 2);
        try testing.expectEqual(len == max_values, fits(loop, s.arguments[2]));
        try testing.expect(!fits(loop, s.arguments[2] + 1) and !fits(loop, 0));
    }
}

test "a guard has the largest offset that any trip reaches from each base" {
    var prng = std.Random.DefaultPrng.init(0xadd);
    const random = prng.random();
    var s: Sample = .{};
    defer s.values.deinit(testing.allocator);
    const top = std.math.maxInt(u64);
    var tally: [2]usize = @splat(0);
    for (0..3000) |case| {
        errdefer std.debug.print("case {d}\n", .{case});
        const limit = random.intRangeAtMost(u64, 1, 255);
        const start = random.uintLessThan(u64, limit);
        const step = random.intRangeAtMost(u64, 1, 3);
        const known = random.boolean();
        try s.init(if (known) random.enumValue(ir.Width) else .byte, if (known) limit else null, start, .qword);
        var last = start;
        while (last + step < if (known) limit else 255) last += step;
        // A step past the last trip can overflow, which keeps its trap.
        var trap = last + step > s.values.items[Sample.header].width.mask();
        const wide = s.values.items[Sample.header].width == .qword;
        const index: ir.Ref = if (wide) Sample.header else try s.add(.qword, .{ .widen = Sample.header });
        var reach: [Sample.loads]?u64 = @splat(null);
        var checks: u64 = 0;
        for (0..random.intRangeAtMost(usize, 1, 6)) |_| {
            const base = random.uintLessThan(ir.Ref, Sample.loads);
            // Reach both sides of half and all of the address space.
            const edge = ([_]u64{ top / 2, top })[random.uintLessThan(usize, 2)] / @max(last, 1);
            const scale = ([_]u64{ 1, 2, 12, edge, edge +| 1 })[random.uintLessThan(usize, 5) -| random.uintLessThan(usize, 5)];
            const extra = random.uintLessThan(u64, 3);
            const by = try s.add(.qword, .{ .constant = scale });
            const product = try s.add(.qword, .{ .binary = .{ .op = .mul, .lhs = index, .rhs = by } });
            const more = try s.add(.qword, .{ .constant = extra });
            const offset = try s.add(.qword, .{ .binary = .{ .op = .add, .lhs = product, .rhs = more } });
            const sum = try s.add(.qword, .{ .binary = .{ .op = .add, .lhs = base, .rhs = offset, .pointer_check = .offset } });
            checks |= @as(u64, 1) << @intCast(sum - Sample.first);
            const reached = @as(u128, last) * scale + extra;
            if (reached > top / 2) trap = true else reach[base] = @max(reach[base] orelse 0, @as(u64, @intCast(reached)));
        }
        const term = try s.add(.qword, .{ .widen = Sample.first });
        try s.finish(term, step);
        const f = s.function();
        try f.validate();
        const loop = guardedBody(f, 2).?;
        tally[@intFromBool(trap)] += 1;
        try testing.expectEqual(if (trap) 0 else checks, loop.guard.checks);
        for (loop.guard.bases) |slot| {
            const base = slot orelse continue;
            try testing.expectEqual(reach[base.ref].?, base.last);
            reach[base.ref] = null;
        }
        if (trap) try testing.expect(loop.guard.bases[0] == null) else try testing.expectEqual(@as([Sample.loads]?u64, @splat(null)), reach);
        // Neither view changes the other proof, and only one holds a guard.
        try testing.expectEqual(loop.safe, body(f, 2).?.safe);
        try testing.expectEqual(0, body(f, 2).?.guard.checks);
    }
    for (tally) |count| try testing.expect(count > 500);
}

test "a guard needs fixed bases and must remove the last trap from the body" {
    var s: Sample = .{};
    defer s.values.deinit(testing.allocator);
    const Change = enum { none, store, volatile_load, volatile_store, checked, truncated, wrapped, divided, inner_base, carried_base, unknown_offset, distance, below, padded, sum, called, four, five };
    for (std.enums.values(Change)) |change| {
        errdefer std.debug.print("{any}\n", .{change});
        try s.init(.word, null, 0, if (change == .sum) .word else .qword);
        const index = try s.add(.qword, .{ .widen = Sample.header });
        const base: ir.Ref = switch (change) {
            .inner_base => try s.add(.qword, .{ .copy = 0 }),
            .carried_base => Sample.header + 1,
            else => 0,
        };
        const offset = if (change == .unknown_offset) try s.add(.qword, .{ .load = .{ .ptr = 1, .offset = 0 } }) else index;
        const sum = try s.add(.qword, .{ .binary = .{
            .op = if (change == .below) .sub else .add,
            .lhs = base,
            .rhs = offset,
            .bits = if (change == .padded) 63 else 0,
            .pointer_check = if (change == .distance) .distance else .offset,
        } });
        _ = switch (change) {
            .store, .volatile_store => try s.add(.byte, .{ .store = .{ .ptr = sum, .offset = 0, .value = Sample.first, .is_volatile = change == .volatile_store } }),
            .volatile_load => try s.add(.byte, .{ .load = .{ .ptr = sum, .offset = 0, .is_volatile = true } }),
            .checked, .truncated => try s.add(.byte, .{ .narrow = .{ .operand = sum, .bits = 8, .checked = change == .checked } }),
            .wrapped, .divided => try s.add(.byte, .{ .binary = .{ .op = if (change == .wrapped) .mul_wrap else .div, .lhs = Sample.first, .rhs = Sample.first + 1 } }),
            .called => try s.add(.byte, .{ .call = .{ .start = 0, .len = 0 } }),
            .four, .five => for (1..5) |i| {
                if (i == 4 and change == .four) break;
                // Past the four pointers, the zero seed is a qword from before the loop.
                const other: ir.Ref = if (i == 4) Sample.header - 1 else @intCast(i);
                _ = try s.add(.qword, .{ .binary = .{ .op = .add, .lhs = other, .rhs = index, .pointer_check = .offset } });
            },
            else => {},
        };
        try s.finish(try s.add(if (change == .sum) .word else .qword, .{ .widen = Sample.first }), 1);
        const loop = guardedBody(s.function(), 2).?;
        const guard = loop.guard;
        const expected = switch (change) {
            .none, .store, .truncated, .wrapped, .four => true,
            else => false,
        };
        try testing.expectEqual(expected, guard.checks != 0);
        if (expected) try testing.expectEqual(Guard.Base{ .ref = 0, .last = 65534 }, guard.bases[0].?);
        try testing.expectEqual(expected, guarded(loop, sum));
        try testing.expect(!guarded(loop, s.arguments[2]) and !guarded(loop, 0));
        try testing.expect(!guarded(null, sum) and !guarded(body(s.function(), 2), sum));
    }
    try testing.expect(guardedBody(s.function(), 4) == null);
}

test "a replaceable leaf bounds every intermediate and has no unexplained value" {
    const q: ir.Width = .qword;
    var values = [_]ir.Value{
        .{ .width = q, .kind = .{ .parameter = 0 } },
        .{ .width = q, .kind = .{ .parameter = 1 } },
        .{ .width = .word, .kind = .{ .parameter = 2 } },
        .{ .width = .word, .kind = .{ .constant = 0 } },
        .{ .width = q, .kind = .{ .constant = 0 } },
        .{ .width = .word, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } },
        .{ .width = q, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } },
        .{ .width = q, .kind = .{ .widen = 5 } },
        .{ .width = q, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 7, .pointer_check = .offset } } },
        .{ .width = .byte, .kind = .{ .load = .{ .ptr = 8, .offset = 0 } } },
        .{ .width = q, .kind = .{ .widen = 9 } },
        .{ .width = q, .kind = .{ .constant = 1 } },
        .{ .width = q, .kind = .{ .binary = .{ .op = .mul, .lhs = 10, .rhs = 11 } } },
        .{ .width = q, .kind = .{ .constant = 0 } },
        .{ .width = q, .kind = .{ .binary = .{ .op = .mul, .lhs = 12, .rhs = 13 } } },
        .{ .width = q, .kind = .{ .constant = 0 } },
        .{ .width = q, .kind = .{ .binary = .{ .op = .add, .lhs = 14, .rhs = 15 } } },
        .{ .width = q, .kind = .{ .binary = .{ .op = .add, .lhs = 6, .rhs = 16 } } },
        .{ .width = .word, .kind = .{ .constant = 1 } },
        .{ .width = .word, .kind = .{ .binary = .{ .op = .add, .lhs = 5, .rhs = 18 } } },
    };
    var blocks = [_]ir.Block{
        .{ .end = 5, .exit = .{ .enter = .carry(1, 0, 2) } },
        .{ .end = 7, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 5, .rhs = 2, .yes = 2, .no = 3 } } },
        .{ .end = values.len, .exit = .{ .repeat = .carry(1, 2, 2) } },
        .{ .end = values.len, .exit = .{ .ret = 6 } },
    };
    const f: ir.Function = .{ .values = &values, .arguments = &.{ 3, 4, 19, 17 }, .blocks = &blocks, .result = q };
    // sum += byte * factor * scale + extra
    for ([_]struct { u64, u64, u64, ?u64, ?u64, ?u64 }{
        // factor, scale, extra, largest term and sum in a dword, largest sum in a qword
        .{ 1, 0, 0, 0, 0, 0 },
        .{ 257, 1, 2, 65537, 0xffff_ffff, 0xffff_ffff }, // 65537 * 65535
        .{ 257, 1, 3, 65538, null, 65538 * 65535 },
        .{ 1 << 24, 0, 7, 7, 7 * 65535, 7 * 65535 }, // 255 * 2^24 fits a dword.
        .{ 1 << 25, 0, 7, null, null, 7 * 65535 },
        .{ 1 << 57, 0, 7, null, null, null }, // 255 * 2^57 overflows a qword.
        .{ 1, 1, std.math.maxInt(u64) - 255, null, null, null },
    }) |case| {
        const factor, const scale, const extra, const term, const narrow, const wide = case;
        values[11].kind.constant = factor;
        values[15].kind.constant = extra;
        values[13].kind.constant = scale;
        try f.validate();
        const leaf = recognize(f).?;
        try testing.expectEqual(term, leaf.maxTerm(.dword));
        try testing.expectEqual(narrow, leaf.maxSum(.dword));
        try testing.expectEqual(wide, leaf.maxSum(q));
        try testing.expectEqual(if (term) |t| if (t == 0) std.math.maxInt(u64) else 0xffff_ffff / t else null, leaf.maxLength(.dword));
    }
    // Each change leaves valid IR that the emitters must lower in full.
    for (0..7) |change| {
        const saved = values;
        const exits = blocks;
        defer values = saved;
        defer blocks = exits;
        switch (change) {
            0 => values[9].kind.load.is_volatile = true,
            1 => values[9].kind.load.offset = 1,
            2 => values[13].kind = .{ .store = .{ .ptr = 8, .offset = 0, .value = 10 } },
            3 => values[4].kind.constant = 1,
            4 => values[3].kind.constant = 1,
            5 => values[18].kind.constant = 2,
            6 => blocks[3].exit.ret = 4,
            else => unreachable,
        }
        try f.validate();
        errdefer std.debug.print("change {d}\n", .{change});
        try testing.expect(recognize(f) == null);
    }
}
