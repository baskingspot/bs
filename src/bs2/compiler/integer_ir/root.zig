//! Lower scalar integers and arithmetic on limbs of wider integers.
//! Signed scalars extend the sign; indirect integers store zero padding.

const std = @import("std");
const testing = std.testing;

const ir = @import("ir");
const Extrema = @import("types").Extrema;
const Int = @import("types").Int;
const Literal = Int.Literal;

pub const Typed = struct { ref: ir.Ref, ty: Int, address: ?ir.Ref = null };

pub const Operand = union(enum) {
    literal: Literal,
    value: Typed,

    pub fn typed(ty: Int, ref: ir.Ref) Operand {
        return .{ .value = .{ .ty = ty, .ref = ref } };
    }

    pub fn extrema(input: Operand, values: []const ir.Value) Extrema {
        if (input.known(values)) |n| return .known(n, input == .literal);
        return .runtime(input.value.ty);
    }

    pub fn known(input: Operand, values: []const ir.Value) ?Literal {
        return switch (input) {
            .literal => |n| n,
            // The call or checked cast producing a u0 still has effects.
            .value => |v| if (v.ty.bits() == 0) 0 else switch (values[v.ref].kind) {
                .constant => |n| decode(v.ty, n),
                else => null,
            },
        };
    }
};

pub fn commonType(lhs: Operand, rhs: Operand) !?Int {
    if (lhs == .literal) return if (rhs == .literal) null else rhs.value.ty;
    if (rhs == .literal) return lhs.value.ty;
    const peer = try lhs.value.ty.peer(rhs.value.ty);
    return peer;
}

const Predicate = std.math.CompareOperator;
pub const Comparison = union(enum) {
    known: bool,
    carrier: Int,
    split: struct { reverse: bool, sign: Predicate, magnitude: Predicate, combine: ir.Op },
};

pub fn comparison(lhs: Operand, op: Predicate, rhs: Operand, values: []const ir.Value) Comparison {
    const a = lhs.extrema(values);
    const b = rhs.extrema(values);
    if (a.all_known and b.all_known) return .{ .known = std.math.compare(a.inputs.lo, op, b.inputs.lo) };
    if (a.all_known or b.all_known) {
        // Ordering is monotone. Equality can change inside the interval.
        if (op == .eq or op == .neq) {
            if (a.inputs.hi < b.inputs.lo or b.inputs.hi < a.inputs.lo) return .{ .known = op == .neq };
        } else {
            const low = std.math.compare(a.inputs.lo, op, b.inputs.hi);
            if (low == std.math.compare(a.inputs.hi, op, b.inputs.lo)) return .{ .known = low };
        }
    }
    // Unlike arithmetic, comparisons may widen past both operand types.
    if (commonType(lhs, rhs) catch null) |ty| return .{ .carrier = ty };
    if (a.inputs.hull(b.inputs).comparisonType() catch null) |ty| return .{ .carrier = ty };

    // No word covers both ranges. Put the signed operand first: negatives
    // precede every unsigned value, and otherwise the unsigned order holds.
    const reverse = lhs.value.ty.signedness() == .unsigned;
    const pred = if (reverse) op.reverse() else op;
    const negative = std.math.compare(-1, pred, 0);
    return .{ .split = .{
        .reverse = reverse,
        .sign = if (negative) .lt else .gte,
        .magnitude = pred,
        .combine = if (negative) .bit_or else .bit_and,
    } };
}

pub fn decode(ty: Int, n: u64) i128 {
    return if (ty.signedness() == .signed) ir.Width.forBits(ty.bits()).?.signedValue(n) else n;
}

pub fn constant(n: Literal, to: Int) !ir.Value {
    if (!to.fits(n)) return error.OutOfRange;
    const width = ir.Width.forBits(to.bits()).?;
    return .{ .width = width, .kind = .{ .constant = @intCast(n & width.mask()) } };
}

pub const Position = enum { high, low };

// Reversal puts the logical sign bit at the top. A change of signedness
// must first move it there so the right shift restores all padding bits.
pub fn restorePadding(e: ir.Emitter, ty: Int, ref: ir.Ref, position: Position) !ir.Ref {
    if (ty.bits() == @backingInt(ir.Width.forBits(ty.bits()).?)) return ref;
    const right: ir.Shift = if (ty.signedness() == .signed) .right_signed else .right;
    const high = if (position == .high) ref else try shiftPadding(e, ty, ref, .left);
    return shiftPadding(e, ty, high, right);
}

fn shiftPadding(e: ir.Emitter, ty: Int, ref: ir.Ref, op: ir.Shift) !ir.Ref {
    const width = ir.Width.forBits(ty.bits()).?;
    const padding = @backingInt(width) - ty.bits();
    const input = e.values.items[ref].kind;
    if (input == .constant) {
        return e.add(.{ .width = width, .kind = .{ .constant = try op.eval(width, input.constant, padding) } });
    }
    const count = try e.add(.{ .width = .byte, .kind = .{ .constant = padding } });
    return e.add(.{ .width = width, .kind = .{ .shift = .{ .op = op, .operand = ref, .count = count } } });
}

pub const Conversion = enum {
    coerce,
    checked,
    /// A memory-dependent guard may exit first. Check typed constants at
    /// execution if folding them here would reject an untaken path.
    guarded,
    truncate,
};

pub fn convert(e: ir.Emitter, input: Operand, to: Int, mode: Conversion) !ir.Ref {
    if (mode == .coerce and input == .value and input.value.ty == to) return input.value.ref;
    const bits: u8 = @intCast(to.bits());
    const width = ir.Width.forBits(bits).?;
    if (mode == .truncate) {
        if (bits == 0) return e.add(try constant(0, to));
        if (input == .value and !input.value.ty.canTruncateTo(to)) return error.UnsupportedTruncate;
    }
    if (input.known(e.values.items)) |n| {
        if (mode == .truncate) {
            const low = try e.add(.{ .width = width, .kind = .{ .constant = @intCast(n & ir.lowMask(bits)) } });
            return if (to.signedness() == .signed) restorePadding(e, to, low, .low) else low;
        }
        if (mode != .guarded or input == .literal or to.fits(n)) return e.add(try constant(n, to));
    }
    const from = input.value.ty;
    const ref = input.value.ref;
    if (from.canCoerceTo(to)) {
        if (ir.Width.forBits(from.bits()).? == width) return ref;
        return e.add(.{ .width = width, .kind = if (from.signedness() == .signed) .{ .widen_signed = ref } else .{ .widen = ref } });
    }
    if (mode == .coerce) return error.NarrowingReturn;
    if (mode != .truncate and to.signedness() == .signed) {
        if (from.signedness() == .signed) return e.add(.{ .width = width, .kind = .{ .narrow_signed = .{ .operand = ref, .bits = bits } } });
        // Only magnitude bits may be set, even if both carriers match.
        const magnitude = ir.Width.forBits(bits - 1).?;
        const low = try e.add(.{ .width = magnitude, .kind = .{ .narrow = .{ .operand = ref, .bits = bits - 1, .checked = true } } });
        if (magnitude == width) return low;
        return e.add(.{ .width = width, .kind = .{ .widen = low } });
    }
    if (from.bits() <= bits) {
        const source = ir.Width.forBits(from.bits()).?;
        const positive = try e.add(.{ .width = source, .kind = .{ .nonnegative = ref } });
        if (source == width) return positive;
        return e.add(.{ .width = width, .kind = .{ .widen = positive } });
    }
    const low = try e.add(.{ .width = width, .kind = .{ .narrow = .{ .operand = ref, .bits = bits, .checked = mode != .truncate } } });
    return if (to.signedness() == .signed) restorePadding(e, to, low, .low) else low;
}

/// Both operands already have type ty. A wrapping operation can also return
/// its carry or overflow bit. Only emitted operations use the caller's site.
pub fn binary(e: ir.Emitter, operation: ir.Op, ty: Int, lhs: ir.Ref, rhs: ir.Ref, flag: ?*ir.Ref, overflow_site: u32) !ir.Ref {
    if (ty.bits() == 0) switch (operation) {
        .bit_and, .bit_or, .xor => return lhs,
        .add_wrap, .sub_wrap, .mul_wrap => {
            if (flag) |out| out.* = lhs;
            return lhs;
        },
        else => return error.UnsupportedExpression,
    };
    const width = ir.Width.forBits(ty.bits()).?;
    var bits: u6 = 0;
    var scale = false;
    if (ty.bits() != @backingInt(width)) switch (operation) {
        .bit_and, .bit_or, .xor => {}, // Canonical padding survives bitwise operations.
        .div, .div_ceil, .div_exact, .mod, .mod_signed, .rem_signed => {},
        .div_trunc_signed, .div_floor_signed, .div_ceil_signed, .div_exact_signed => bits = @intCast(ty.bits()),
        else => {
            if (!operation.supportsPadding()) return error.UnsupportedExpression;
            scale = ty.signedness() == .signed or flag != null;
            if (!scale) bits = @intCast(ty.bits());
        },
    };
    const op: ir.Op = if (ty.signedness() == .unsigned) operation else switch (operation) {
        .add => .add_signed,
        .sub => .sub_signed,
        .mul => .mul_signed,
        .add_sat => .add_sat_signed,
        .sub_sat => .sub_sat_signed,
        .mul_sat => .mul_sat_signed,
        else => operation,
    };
    // Align the logical sign or carry bit with the top of the carrier.
    // A product needs the scale factor on only one operand.
    const l = if (scale) try shiftPadding(e, ty, lhs, .left) else lhs;
    const r = if (scale and operation != .mul and operation != .mul_wrap and operation != .mul_sat)
        try shiftPadding(e, ty, rhs, .left)
    else
        rhs;
    const left = e.values.items[l].kind;
    const right = e.values.items[r].kind;
    const folded = left == .constant and right == .constant;
    const result = if (folded) blk: {
        // Comptime remainders need no representable quotient, unlike x86 IDIV.
        const n = if ((op == .rem_signed or op == .mod_signed) and right.constant == width.mask())
            0
        else
            try op.evalBits(width, bits, left.constant, right.constant);
        break :blk try e.add(.{ .width = width, .kind = .{ .constant = n } });
    } else try e.add(.{ .width = width, .kind = .{ .binary = .{
        .op = op,
        .lhs = l,
        .rhs = r,
        .bits = bits,
        .overflow_site = overflow_site,
    } } });
    // Read the aligned operation's flags before shifting its result back.
    if (flag) |out| {
        out.* = if (folded) blk: {
            const bit = op.overflowed(ty.signedness(), width, left.constant, right.constant);
            break :blk try e.add(.{ .width = .byte, .kind = .{ .constant = @intFromBool(bit) } });
        } else try e.add(.{ .width = .byte, .kind = .{ .overflow = ty.signedness() } });
    }
    return if (scale) restorePadding(e, ty, result, .high) else result;
}

pub fn topBits(ty: Int) u8 {
    return @intCast((ty.bits() - 1) % 64 + 1);
}

fn wordOp(e: ir.Emitter, op: ir.Op, a: ir.Ref, b: ir.Ref) !ir.Ref {
    return binary(e, op, .usize, a, b, null, 0);
}

pub fn wordWithFlag(e: ir.Emitter, op: ir.Op, sign: std.lang.Signedness, a: ir.Ref, b: ir.Ref) !struct { ir.Ref, ir.Ref } {
    var flag: ir.Ref = undefined;
    const result = try binary(e, op, if (sign == .signed) .isize else .usize, a, b, &flag, 0);
    return .{ result, try convert(e, .typed(ir.Width.byte.integer(), flag), .usize, .coerce) };
}

/// The top limb of ty, or .usize for an interior limb. The caller masks
/// padding on store. Any nonzero second result signals overflow.
pub fn addSubWord(e: ir.Emitter, op: ir.Op, ty: Int, left: ir.Ref, right: ir.Ref, carry: ir.Ref) !struct { ir.Ref, ir.Ref } {
    const bits = topBits(ty);
    const signed = ty.signedness() == .signed;
    if (bits == 64) {
        // A carry can undo signed overflow (min + -1 + 1). Unsigned
        // carry or borrow can only go one way.
        const upper, const first = try wordWithFlag(e, op, ty.signedness(), left, right);
        const result, const second = try wordWithFlag(e, op, ty.signedness(), upper, carry);
        return .{ result, try wordOp(e, if (signed) .xor else .bit_or, first, second) };
    }
    const result = try wordOp(e, op, try wordOp(e, op, left, right), carry);
    // Zero padding leaves the carry or borrow just above the logical width.
    const bit = try e.add(try constant(@as(u64, 1) << @intCast(if (signed) bits - 1 else bits), .usize));
    if (!signed) return .{ result, try wordOp(e, .bit_and, result, bit) };
    // Addition needs both signs to differ from the result. Subtraction
    // needs opposite inputs and a change from the left sign.
    const changed = try wordOp(e, .xor, left, result);
    const other = try wordOp(e, .xor, right, if (op == .sub_wrap) left else result);
    return .{ result, try wordOp(e, .bit_and, bit, try wordOp(e, .bit_and, changed, other)) };
}

/// Fold low to high. Equality accumulates differing bits; order carries
/// the unsigned borrow, which the caller negates for <= and >=. Pass
/// .usize below the top limb and the stored integer type at the top.
pub fn compareWord(e: ir.Emitter, op: Predicate, ty: Int, a: ir.Ref, b: ir.Ref, previous: ?ir.Ref) !ir.Ref {
    if (op == .eq or op == .neq) {
        const diff = try wordOp(e, .xor, a, b);
        return if (previous) |bits| wordOp(e, .bit_or, bits, diff) else diff;
    }
    const reverse = op == .gt or op == .lte;
    var x = if (reverse) b else a;
    var y = if (reverse) a else b;
    if (ty.signedness() == .signed) {
        const sign = try e.add(try constant(@as(u64, 1) << @intCast(topBits(ty) - 1), .usize));
        x = try wordOp(e, .xor, x, sign);
        y = try wordOp(e, .xor, y, sign);
    }
    _, const borrow = if (previous) |low|
        try addSubWord(e, .sub_wrap, .usize, x, y, low)
    else
        try wordWithFlag(e, .sub_wrap, .unsigned, x, y);
    return borrow;
}

/// Repeated lower limb and top limb, before masking padding on store.
pub fn saturationLimits(e: ir.Emitter, ty: Int, left: ir.Ref, subtract: bool) !struct { ir.Ref, ir.Ref } {
    const signed = ty.signedness() == .signed;
    const limit = try e.add(try constant(if (!signed and subtract) 0 else std.math.maxInt(u64), .usize));
    if (!signed) return .{ limit, limit };
    const position = topBits(ty) - 1;
    const count = try e.add(try constant(position, ir.Width.byte.integer()));
    const sign = try shift(e, .right, .{ .ty = .usize, .ref = left }, count);
    const negative = try wordOp(e, .sub_wrap, try e.add(try constant(0, .usize)), sign.value.ref);
    const low = try wordOp(e, .xor, negative, limit);
    const high = try wordOp(e, .xor, negative, try e.add(try constant(ir.lowMask(position), .usize)));
    return .{ low, high };
}

pub fn bitNot(e: ir.Emitter, ty: Int, ref: ir.Ref) !ir.Ref {
    if (ty.bits() == 0) return ref;
    // Signed padding tracks the sign bit, so invert it too.
    const ones = if (ty.signedness() == .signed) -1 else ty.maximum();
    return binary(e, .xor, ty, ref, try e.add(try constant(ones, ty)), null, 0);
}

/// Word counts combine in a byte before the caller assigns the logical result type.
pub fn countBits(e: ir.Emitter, count: ir.BitCount) !Operand {
    const byte = ir.Width.byte.integer();
    if (count.bits == 0) return .typed(byte, count.operand);
    const input = e.values.items[count.operand].kind;
    return .typed(byte, try e.add(.{ .width = .byte, .kind = if (input == .constant)
        .{ .constant = count.eval(input.constant) }
    else
        .{ .bit_count = count } }));
}

pub fn reverseBits(e: ir.Emitter, op: ir.Unary, operand: Typed) !Operand {
    const ty = operand.ty;
    if (op == .byte_swap and ty.bits() % 8 != 0) return error.UnsupportedExpression;
    if (ty.bits() <= 1 or (op == .byte_swap and ty.bits() == 8)) return .{ .value = operand };
    const input = e.values.items[operand.ref];
    const reversed = try e.add(.{ .width = input.width, .kind = if (input.kind == .constant)
        .{ .constant = op.eval(input.width, input.kind.constant) }
    else
        .{ .unary = .{ .op = op, .operand = operand.ref } } });
    return .typed(ty, try restorePadding(e, ty, reversed, .high));
}

pub const Shift = enum { left, right, left_exact, right_exact, left_sat };

/// The caller checks the count against the logical width unless saturating.
pub fn shift(e: ir.Emitter, operation: Shift, lhs: Typed, count: ir.Ref) !Operand {
    const ty = lhs.ty;
    if (ty.bits() == 0) return .{ .value = lhs };
    const width = ir.Width.forBits(ty.bits()).?;
    const signed = ty.signedness() == .signed;
    const op: ir.Shift = switch (operation) {
        .left => .left,
        .right => if (signed) .right_signed else .right,
        .left_exact => if (signed) .left_exact_signed else .left_exact,
        .right_exact => if (signed) .right_exact_signed else .right_exact,
        .left_sat => if (signed) .left_sat_signed else .left_sat,
    };
    // Align left shifts with the carrier's sign bit for exactness and
    // saturation. Arithmetic right shifts already see sign extension.
    const padded = ty.bits() != @backingInt(width);
    const scale = padded and (operation == .left_exact or operation == .left_sat or (signed and operation == .left));
    const operand = if (scale) try shiftPadding(e, ty, lhs.ref, .left) else lhs.ref;
    const left = e.values.items[operand].kind;
    const right = e.values.items[count].kind;
    const shifted = if (left == .constant and right == .constant)
        try e.add(.{ .width = width, .kind = .{ .constant = try op.eval(width, left.constant, right.constant) } })
    else
        try e.add(.{ .width = width, .kind = .{ .shift = .{ .op = op, .operand = operand, .count = count } } });
    if (scale) return .typed(ty, try restorePadding(e, ty, shifted, .high));
    return .typed(ty, if (operation == .left) try restorePadding(e, ty, shifted, .low) else shifted);
}

const Range = struct {
    first: i128,
    last: i128,
    mask: i128,

    fn init(ty: Int) Range {
        const size = @as(i128, 1) << @intCast(ty.bits());
        const first = if (ty.signedness() == .signed) -@divExact(size, 2) else 0;
        const carrier: u7 = if (ty.bits() <= 8) 8 else if (ty.bits() <= 16) 16 else if (ty.bits() <= 32) 32 else 64;
        return .{ .first = first, .last = first + size - 1, .mask = (@as(i128, 1) << carrier) - 1 };
    }
};

test "integer comparison plans agree with exact order across word and literal boundaries" {
    const values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .constant = std.math.maxInt(u64) } },
    };
    const Sample = struct { ty: ?Int = null, n: Literal, ref: ?ir.Ref = null };
    const widths = [_]u16{ 0, 1, 7, 8, 9, 16, 31, 32, 63, 64 };
    const literals = [_]Literal{ std.math.minInt(Literal), -1, 0, 1, 255, 256, 1 << 63, 1 << 64, std.math.maxInt(Literal) };
    var samples: [literals.len + 2 + widths.len * 2 * 5]Sample = undefined;
    var inputs: std.ArrayList(Sample) = .initBuffer(&samples);
    for (literals) |n| inputs.appendAssumeCapacity(.{ .n = n });
    inputs.appendAssumeCapacity(.{ .ty = .isize, .n = -1, .ref = 2 });
    inputs.appendAssumeCapacity(.{ .ty = .usize, .n = std.math.maxInt(u64), .ref = 2 });
    for (widths) |bits| for ([_]std.lang.Signedness{ .unsigned, .signed }) |sign| {
        if (bits == 0 and sign == .signed) continue;
        const ty = try Int.init(sign, bits);
        const r: Range = .init(ty);
        for ([_]i128{ r.first, -1, 0, 1, r.last }) |n| {
            if (n >= r.first and n <= r.last) inputs.appendAssumeCapacity(.{ .ty = ty, .n = n });
        }
    };
    for (inputs.items) |a| for (inputs.items) |b| for (std.enums.values(Predicate)) |op| {
        const lhs: Operand = if (a.ty) |ty| .typed(ty, a.ref orelse 0) else .{ .literal = a.n };
        const rhs: Operand = if (b.ty) |ty| .typed(ty, b.ref orelse 1) else .{ .literal = b.n };
        const plan = comparison(lhs, op, rhs, &values);
        errdefer std.debug.print("{any} {s} {any}: {any}\n", .{ a, @tagName(op), b, plan });
        if ((a.ty == null or a.ref != null or a.ty.?.bits() == 0) and
            (b.ty == null or b.ref != null or b.ty.?.bits() == 0)) try testing.expect(plan == .known);
        const actual = switch (plan) {
            .known => |result| result,
            .carrier => |ty| blk: {
                const r = Range.init(ty);
                try testing.expect(a.n >= r.first and a.n <= r.last and b.n >= r.first and b.n <= r.last);
                break :blk std.math.compare(a.n, op, b.n);
            },
            .split => |p| blk: {
                const x: i64 = @intCast(if (p.reverse) b.n else a.n);
                const y: u64 = @intCast(if (p.reverse) a.n else b.n);
                const sign = std.math.compare(x, p.sign, 0);
                const magnitude = std.math.compare(@as(u64, @bitCast(x)), p.magnitude, y);
                break :blk try p.combine.eval(.byte, @intFromBool(sign), @intFromBool(magnitude)) != 0;
            },
        };
        try testing.expectEqual(std.math.order(a.n, b.n).compare(op), actual);
    };
}

test "folded and runtime arithmetic use the logical range for overflow, wrapping and saturation" {
    var buf: [10]ir.Value = undefined;
    var slots: [buf.len]u64 = undefined;
    var values: std.ArrayList(ir.Value) = .initBuffer(&buf);
    const e: ir.Emitter = .{ .arena = testing.failing_allocator, .values = &values, .line = null };
    for ([_]std.lang.Signedness{ .unsigned, .signed }) |sign| for (1..65) |bits| {
        const ty = try Int.init(sign, @intCast(bits));
        const range: Range = .init(ty);
        const width = ir.Width.forBits(ty.bits()).?;
        const samples = [_]i128{ range.first, range.first + 1, -1, 0, 1, 2, range.last - 1, range.last };
        for ([_]ir.Op{ .add, .sub, .mul, .add_sat, .sub_sat, .mul_sat, .add_wrap, .sub_wrap, .mul_wrap }) |op| {
            const wrapping = op == .add_wrap or op == .sub_wrap or op == .mul_wrap;
            const checked = op == .add or op == .sub or op == .mul;
            for ([_]bool{ false, true }) |flagged| {
                if (flagged and !wrapping) continue;
                errdefer std.debug.print("{s} {s} {d} flagged={}\n", .{ @tagName(op), @tagName(sign), bits, flagged });
                values.clearRetainingCapacity();
                const lhs = try e.add(.{ .width = width, .kind = .{ .parameter = 0 } });
                const rhs = try e.add(.{ .width = width, .kind = .{ .parameter = 1 } });
                var flag: ir.Ref = undefined;
                const ref = try binary(e, op, ty, lhs, rhs, if (flagged) &flag else null, 19);
                const f: ir.Function = .{
                    .values = values.items,
                    .arguments = &.{},
                    .blocks = &.{.{ .end = @intCast(values.items.len), .exit = .{ .ret = ref } }},
                    .result = width,
                };
                const replay = try f.prepareReplay();
                for (values.items) |v| if (v.kind == .binary) try testing.expectEqual(19, v.kind.binary.overflow_site);
                for (samples) |a| for (samples) |b| {
                    if (a < range.first or a > range.last or b < range.first or b > range.last) continue;
                    errdefer std.debug.print("a={d} b={d}\n", .{ a, b });
                    // Even the square of the largest u64 fits in this signed domain.
                    const exact = switch (op) {
                        .add, .add_wrap, .add_sat => @as(i130, a) + b,
                        .sub, .sub_wrap, .sub_sat => @as(i130, a) - b,
                        .mul, .mul_wrap, .mul_sat => @as(i130, a) * b,
                        else => unreachable,
                    };
                    const overflow = exact < range.first or exact > range.last;
                    const actual = replay.execute(&.{ @intCast(a & range.mask), @intCast(b & range.mask) }, &.{}, &slots, 1);
                    var folded: [7]ir.Value = undefined;
                    var list: std.ArrayList(ir.Value) = .initBuffer(&folded);
                    const fold: ir.Emitter = .{ .arena = testing.failing_allocator, .values = &list, .line = null };
                    const l = try fold.add(try constant(a, ty));
                    const r = try fold.add(try constant(b, ty));
                    var carry: ir.Ref = undefined;
                    const stored = binary(fold, op, ty, l, r, if (flagged) &carry else null, 0);
                    if (checked and overflow) {
                        try testing.expectError(error.Overflow, actual);
                        try testing.expectError(error.Overflow, stored);
                        continue;
                    }
                    const expected = if (wrapping)
                        range.first + ((exact - range.first) & (range.last - range.first))
                    else
                        std.math.clamp(exact, range.first, range.last);
                    const word: u64 = @intCast(expected & range.mask);
                    try testing.expectEqual(word, try actual);
                    try testing.expectEqual(word, list.items[try stored].kind.constant);
                    if (flagged) {
                        try testing.expectEqual(@intFromBool(overflow), slots[flag]);
                        try testing.expectEqual(@intFromBool(overflow), list.items[carry].kind.constant);
                    }
                };
            }
        }
    };
}

test "wide carry, borrow and saturation agree with widened arithmetic" {
    var buf: [48]ir.Value = undefined;
    var slots: [buf.len]u64 = undefined;
    var values: std.ArrayList(ir.Value) = .initBuffer(&buf);
    const e: ir.Emitter = .{ .arena = testing.failing_allocator, .values = &values, .line = null };
    for ([_]std.lang.Signedness{ .signed, .unsigned }) |sign| for (129..193) |bits| {
        const ty = try Int.init(sign, @intCast(bits));
        const size = @as(i194, 1) << @intCast(bits);
        const first = if (sign == .signed) -@divExact(size, 2) else 0;
        const last = first + size - 1;
        const mask: u64 = @intCast((size - 1) >> 128);
        const unit = @as(i194, 1) << 128;
        // (min + unit - 1) + -1 makes the top limb add min + -1,
        // then a carry through both lower limbs cancels that overflow.
        const samples = [_]i194{ first, first + unit - 1, -1, 0, 1, unit - 1, last - unit + 1, last - 1, last };
        for ([_]ir.Op{ .add_wrap, .sub_wrap }) |op| {
            values.clearRetainingCapacity();
            var args: [6]ir.Ref = undefined;
            for (&args, 0..) |*arg, i| arg.* = try e.add(.{ .width = .qword, .kind = .{ .parameter = @intCast(i) } });
            const lo, const carry = try wordWithFlag(e, op, .unsigned, args[0], args[3]);
            const mid, const next = try addSubWord(e, op, .usize, args[1], args[4], carry);
            const hi, const lost = try addSubWord(e, op, ty, args[2], args[5], next);
            const low, const high = try saturationLimits(e, ty, args[2], op == .sub_wrap);
            const f: ir.Function = .{
                .values = values.items,
                .arguments = &.{},
                .blocks = &.{.{ .end = @intCast(values.items.len), .exit = .{ .ret = hi } }},
                .result = .qword,
            };
            const replay = try f.prepareReplay();
            for (samples) |a| for (samples) |b| {
                if (a < first or a > last or b < first or b > last) continue;
                errdefer std.debug.print("{s} {s} {d} a={d} b={d}\n", .{ @tagName(op), @tagName(sign), bits, a, b });
                var input: [6]u64 = undefined;
                for ([_]i194{ a, b }, 0..) |n, i| {
                    const raw: u192 = @intCast(n & (size - 1));
                    input[i * 3] = @truncate(raw);
                    input[i * 3 + 1] = @truncate(raw >> 64);
                    input[i * 3 + 2] = @intCast(raw >> 128);
                }
                const top = try replay.execute(&input, &.{}, &slots, 1);
                const exact = if (op == .add_wrap) a + b else a - b;
                const wrapped = (@as(i194, top & mask) << 128) | (@as(i194, slots[mid]) << 64) | slots[lo];
                try testing.expectEqual(@mod(exact, size), wrapped);
                const clamped = std.math.clamp(exact, first, last);
                try testing.expectEqual(exact != clamped, slots[lost] != 0);
                if (exact != clamped) {
                    const limit = (@as(i194, slots[high] & mask) << 128) | (@as(i194, slots[low]) << 64) | slots[low];
                    try testing.expectEqual(@mod(clamped, size), limit);
                }
            };
        }
    };
}

test "folded and runtime unary bits agree with individual logical bits" {
    var buf: [4]ir.Value = undefined;
    var slots: [buf.len]u64 = undefined;
    var values: std.ArrayList(ir.Value) = .initBuffer(&buf);
    const e: ir.Emitter = .{ .arena = testing.failing_allocator, .values = &values, .line = null };
    const Op = enum { bit_not, bit_reverse, byte_swap, clz, ctz, pop_count };
    for ([_]std.lang.Signedness{ .unsigned, .signed }) |sign| for (0..65) |bits| {
        if (bits == 0 and sign == .signed) continue;
        const ty = try Int.init(sign, @intCast(bits));
        const range: Range = .init(ty);
        const size = range.last - range.first + 1;
        const width = ir.Width.forBits(ty.bits()).?;
        const mixed = range.first + @mod(0x8123_4567_89ab_cde2, size);
        for ([_]i128{ range.first, range.first + 1, -1, 0, 1, mixed, range.last }) |n| {
            if (n < range.first or n > range.last) continue;
            var leading: i128 = bits;
            var trailing: i128 = bits;
            var ones: i128 = 0;
            var reversed: i128 = 0;
            var swapped: i128 = 0;
            for (0..bits) |i| {
                if (n & (@as(i128, 1) << @intCast(i)) == 0) continue;
                leading = bits - 1 - i;
                trailing = @min(trailing, i);
                ones += 1;
                reversed += @as(i128, 1) << @intCast(bits - 1 - i);
                if (bits % 8 == 0) swapped += @as(i128, 1) << @intCast(bits - 8 - i / 8 * 8 + i % 8);
            }
            for (std.enums.values(Op)) |op| for ([_]bool{ false, true }) |fold| {
                errdefer std.debug.print("{s} {s}{d} n={d} fold={}\n", .{ @tagName(op), @tagName(sign), bits, n, fold });
                values.clearRetainingCapacity();
                const ref = try e.add(if (fold) try constant(n, ty) else .{ .width = width, .kind = .{ .parameter = 0 } });
                const result: Operand = switch (op) {
                    .bit_not => .typed(ty, try bitNot(e, ty, ref)),
                    .bit_reverse, .byte_swap => blk: {
                        const out = reverseBits(e, if (op == .byte_swap) .byte_swap else .bit_reverse, .{ .ty = ty, .ref = ref });
                        if (op == .byte_swap and bits % 8 != 0) {
                            try testing.expectError(error.UnsupportedExpression, out);
                            continue;
                        }
                        break :blk try out;
                    },
                    inline .clz, .ctz, .pop_count => |tag| try countBits(e, .{ .op = @field(@FieldType(ir.BitCount, "op"), @tagName(tag)), .operand = ref, .bits = @intCast(bits) }),
                };
                const count = op == .clz or op == .ctz or op == .pop_count;
                const exact = switch (op) {
                    .bit_not => range.first + range.last - n,
                    .bit_reverse => reversed,
                    .byte_swap => swapped,
                    .clz => leading,
                    .ctz => trailing,
                    .pop_count => ones,
                };
                const expected: u64 = @intCast(if (count) exact else (range.first + @mod(exact - range.first, size)) & range.mask);
                try testing.expectEqual(if (count) ir.Width.byte.integer() else ty, result.value.ty);
                if (fold) {
                    try testing.expectEqual(expected, values.items[result.value.ref].kind.constant);
                    continue;
                }
                const f: ir.Function = .{
                    .values = values.items,
                    .arguments = &.{},
                    .blocks = &.{.{ .end = @intCast(values.items.len), .exit = .{ .ret = result.value.ref } }},
                    .result = if (count) .byte else width,
                };
                const replay = try f.prepareReplay();
                try testing.expectEqual(expected, try replay.execute(&.{@intCast(n & range.mask)}, &.{}, &slots, 1));
            };
        }
    };
}

test "folded and runtime shifts agree with multiplication and floor division" {
    var buf: [7]ir.Value = undefined;
    var slots: [buf.len]u64 = undefined;
    var values: std.ArrayList(ir.Value) = .initBuffer(&buf);
    const e: ir.Emitter = .{ .arena = testing.failing_allocator, .values = &values, .line = null };
    var folded: [5]ir.Value = undefined;
    var list: std.ArrayList(ir.Value) = .initBuffer(&folded);
    const fold: ir.Emitter = .{ .arena = testing.failing_allocator, .values = &list, .line = null };
    for ([_]std.lang.Signedness{ .unsigned, .signed }) |sign| for (1..65) |bits| {
        const ty = try Int.init(sign, @intCast(bits));
        const range: Range = .init(ty);
        const width = ir.Width.forBits(ty.bits()).?;
        for (std.enums.values(Shift)) |op| {
            values.clearRetainingCapacity();
            const lhs = try e.add(.{ .width = width, .kind = .{ .parameter = 0 } });
            const rhs = try e.add(.{ .width = .byte, .kind = .{ .parameter = 1 } });
            const result = try shift(e, op, .{ .ty = ty, .ref = lhs }, rhs);
            const f: ir.Function = .{
                .values = values.items,
                .arguments = &.{},
                .blocks = &.{.{ .end = @intCast(values.items.len), .exit = .{ .ret = result.value.ref } }},
                .result = width,
            };
            const replay = try f.prepareReplay();
            for ([_]usize{ 0, 1, bits / 2, bits - 1, bits }) |count| {
                if (count >= bits and op != .left_sat) continue;
                const factor = @as(i130, 1) << @intCast(count);
                for ([_]i128{ range.first, range.first + 1, -1, 0, 1, range.last - 1, range.last }) |n| {
                    if (n < range.first or n > range.last) continue;
                    errdefer std.debug.print("{s} {s}{d} n={d} count={d}\n", .{ @tagName(op), @tagName(sign), bits, n, count });
                    const actual = replay.execute(&.{ @intCast(n & range.mask), count }, &.{}, &slots, 1);
                    list.clearRetainingCapacity();
                    const l = try fold.add(try constant(n, ty));
                    const r = try fold.add(.{ .width = .byte, .kind = .{ .constant = count } });
                    const stored = shift(fold, op, .{ .ty = ty, .ref = l }, r);
                    const product = n * factor;
                    const expected: ?i130 = switch (op) {
                        .left => range.first + @mod(product - range.first, range.last - range.first + 1),
                        .left_exact => if (product < range.first or product > range.last) null else product,
                        .left_sat => std.math.clamp(product, range.first, range.last),
                        .right => @divFloor(n, factor),
                        .right_exact => if (@rem(n, factor) != 0) null else @divExact(n, factor),
                    };
                    if (expected) |value| {
                        const word: u64 = @intCast(value & range.mask);
                        try testing.expectEqual(word, try actual);
                        try testing.expectEqual(word, list.items[(try stored).value.ref].kind.constant);
                    } else {
                        try testing.expectError(error.Overflow, actual);
                        try testing.expectError(error.Overflow, stored);
                    }
                }
            }
        }
    };
}

test "folded and runtime conversions agree with mathematical intervals and modular reduction" {
    var buf: [8]ir.Value = undefined;
    var values: std.ArrayList(ir.Value) = .initBuffer(&buf);
    const e: ir.Emitter = .{ .arena = testing.failing_allocator, .values = &values, .line = 17 };
    var slots: [buf.len]u64 = undefined;
    for (0..129) |i| {
        const from = try Int.init(if (i <= 64) .unsigned else .signed, @intCast(if (i <= 64) i else i - 64));
        const src: Range = .init(from);
        for (0..129) |j| {
            const to = try Int.init(if (j <= 64) .unsigned else .signed, @intCast(if (j <= 64) j else j - 64));
            const dst: Range = .init(to);
            for ([_]Conversion{ .coerce, .checked, .truncate }) |mode| {
                errdefer std.debug.print("{s} {d} -> {d}\n", .{ @tagName(mode), @backingInt(from), @backingInt(to) });
                values.clearRetainingCapacity();
                const param = try e.add(.{ .width = ir.Width.forBits(from.bits()).?, .kind = .{ .parameter = 0 } });
                const result = convert(e, .typed(from, param), to, mode);
                if (mode == .truncate and from.signedness() != to.signedness() and to.bits() != 0) {
                    try testing.expectError(error.UnsupportedTruncate, result);
                    continue;
                }
                if (mode == .coerce and (src.first < dst.first or src.last > dst.last)) {
                    try testing.expectError(error.NarrowingReturn, result);
                    continue;
                }
                const f: ir.Function = .{
                    .values = values.items,
                    .arguments = &.{},
                    .blocks = &.{.{ .end = @intCast(values.items.len), .exit = .{ .ret = try result } }},
                    .result = ir.Width.forBits(to.bits()).?,
                };
                const replay = try f.prepareReplay();
                for (values.items) |v| try testing.expectEqual(17, v.line.?);
                for ([_]i128{ src.first, src.last, dst.first - 1, dst.first, dst.last, dst.last + 1, -1, 0, 1 }) |n| {
                    if (n < src.first or n > src.last) continue;
                    const actual = replay.execute(&.{@intCast(n & src.mask)}, &.{}, &slots, 1);
                    var folded: [4]ir.Value = undefined;
                    var list: std.ArrayList(ir.Value) = .initBuffer(&folded);
                    const fold: ir.Emitter = .{ .arena = testing.failing_allocator, .values = &list, .line = null };
                    const ref = try fold.add(try constant(n, from));
                    const stored = convert(fold, .typed(from, ref), to, mode);
                    if (mode == .checked and (n < dst.first or n > dst.last)) {
                        try testing.expectError(error.OutOfRange, actual);
                        try testing.expectError(error.OutOfRange, stored);
                    } else {
                        const expected = dst.first + @mod(n - dst.first, dst.last - dst.first + 1);
                        try testing.expectEqual(@as(u64, @intCast(expected & dst.mask)), try actual);
                        try testing.expectEqual(expected, decode(to, list.items[try stored].kind.constant));
                    }
                }
            }
        }
    }
}

test "a guarded failing conversion stays on its path even when the result has zero bits" {
    var buf: [4]ir.Value = undefined;
    var values: std.ArrayList(ir.Value) = .initBuffer(&buf);
    const e: ir.Emitter = .{ .arena = testing.failing_allocator, .values = &values, .line = null };
    const zero = try Int.init(.unsigned, 0);
    const byte = ir.Width.byte.integer();
    const ref = try e.add(try constant(1, byte));
    try testing.expectError(error.OutOfRange, convert(e, .{ .literal = 1 }, zero, .guarded));
    const narrowed = try convert(e, .typed(byte, ref), zero, .guarded);
    const result = try convert(e, .typed(zero, narrowed), byte, .coerce);
    try testing.expectEqual(0, values.items[result].kind.constant);
    const f: ir.Function = .{ .values = values.items, .arguments = &.{}, .blocks = &.{.{ .end = @intCast(values.items.len), .exit = .{ .ret = result } }}, .result = .byte };
    var slots: [buf.len]u64 = undefined;
    try testing.expectError(error.OutOfRange, f.execute(&.{}, &.{}, &slots, 1));
}
