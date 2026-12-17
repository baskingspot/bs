//! Sealed input to function lowering. The caller keeps the definitions
//! immutable through lowering and owns the separate bindings in call order.

const std = @import("std");
const testing = std.testing;

const Int = @import("types").Int;

pub const Width = enum(u8) {
    byte = 8,
    word = 16,
    dword = 32,

    pub fn integer(w: Width) Int {
        return Int.init(.unsigned, @backingInt(w)) catch unreachable;
    }
};

pub const Op = enum {
    add,
    sub,
    mul,
    add_wrap,
    sub_wrap,
    mul_wrap,

    pub fn eval(op: Op, width: Width, left: u32, right: u32) error{Overflow}!u32 {
        // Preserve both the full u32 product and negative differences.
        const lhs: i128 = left;
        const rhs: i128 = right;
        const result = switch (op) {
            .add, .add_wrap => lhs + rhs,
            .sub, .sub_wrap => lhs - rhs,
            .mul, .mul_wrap => lhs * rhs,
        };
        const mask = (@as(i128, 1) << @intCast(@backingInt(width))) - 1;
        switch (op) {
            .add, .sub, .mul => if (result < 0 or result > mask) return error.Overflow,
            .add_wrap, .sub_wrap, .mul_wrap => {},
        }
        return @intCast(result & mask);
    }
};
pub const Ref = u32;

/// A definition's index in Function.values is its Ref. All uses point back.
pub const Value = struct {
    width: Width,
    kind: union(enum) {
        parameter,
        constant: u32,
        call: ?Ref,
        binary: struct { op: Op, lhs: Ref, rhs: Ref },
        widen: Ref,
    },
};

/// One observed call for execution without a symbol table.
pub const Call = struct { argument: ?u32, result: u32 };

/// Both successors are forward indices in Function.blocks.
pub const Branch = struct {
    op: std.math.CompareOperator,
    lhs: Ref,
    rhs: Ref,
    yes: Ref,
    no: Ref,
};

/// Definitions run from the previous end (or zero) up to but excluding end.
pub const Block = struct {
    end: Ref,
    exit: union(enum) { ret: Ref, branch: Branch },
};

pub const Function = struct {
    values: []const Value,
    blocks: []const Block,
    result: Width,

    fn start(f: Function, block: usize) Ref {
        return if (block == 0) 0 else f.blocks[block - 1].end;
    }

    fn parent(f: Function, block: usize) !usize {
        var i = block;
        while (i > 0) {
            i -= 1;
            switch (f.blocks[i].exit) {
                .ret => {},
                .branch => |b| if (b.yes == block or b.no == block) return i,
            }
        }
        return error.InvalidRef;
    }

    fn widthOf(f: Function, block: usize, end: usize, ref: Ref) !Width {
        if (ref >= end) return error.InvalidRef;
        // Entry definitions dominate every block. Walking back to entry
        // for every guard on a parameter makes a chain quadratic.
        if (ref < f.blocks[0].end) return f.values[ref].width;
        var owner = block;
        while (ref < f.start(owner)) {
            owner = try f.parent(owner);
            if (ref >= f.blocks[owner].end) return error.InvalidRef;
        }
        return f.values[ref].width;
    }

    /// The binding owner checks call signatures. All coercions are explicit.
    pub fn validate(f: Function) !void {
        // One incoming edge per non-entry block on average. Checking that
        // each has a parent then rules out joins without a predecessor table.
        var edges: usize = 0;
        for (f.blocks, 0..) |block, index| {
            if (block.end < f.start(index) or block.end > f.values.len) return error.InvalidRef;
            if (index != 0) _ = try f.parent(index);
            try f.validateValues(index);
            switch (block.exit) {
                .ret => |ref| if (try f.widthOf(index, block.end, ref) != f.result) return error.WidthMismatch,
                .branch => |b| {
                    if (b.yes <= index or b.no <= index or b.yes >= f.blocks.len or b.no >= f.blocks.len) return error.InvalidRef;
                    edges += 2;
                    if (try f.widthOf(index, block.end, b.lhs) != try f.widthOf(index, block.end, b.rhs)) return error.WidthMismatch;
                },
            }
        }
        if (edges + 1 != f.blocks.len or f.start(f.blocks.len) != f.values.len) return error.InvalidRef;
    }

    fn validateValues(f: Function, index: usize) !void {
        var has_parameter = false;
        for (f.start(index)..f.blocks[index].end) |i| {
            const v = f.values[i];
            switch (v.kind) {
                .parameter => {
                    if (index != 0) return error.InvalidRef;
                    if (has_parameter) return error.DuplicateParameter;
                    has_parameter = true;
                },
                .constant => |n| if (!v.width.integer().fits(n)) return error.OutOfRange,
                .call => |arg| if (arg) |ref| {
                    _ = try f.widthOf(index, i, ref);
                },
                .binary => |b| {
                    const lhs = try f.widthOf(index, i, b.lhs);
                    const rhs = try f.widthOf(index, i, b.rhs);
                    if (lhs != v.width or rhs != v.width) return error.WidthMismatch;
                },
                .widen => |ref| {
                    const from = try f.widthOf(index, i, ref);
                    if (@backingInt(from) >= @backingInt(v.width)) return error.InvalidWiden;
                },
            }
        }
    }

    /// Replay every reached definition, even unused ones, until a trap or return.
    /// Supply one scratch slot per definition, disjoint from the inputs.
    /// Only reached definitions write scratch, including on failure.
    pub fn execute(f: Function, parameter: ?u32, calls: []const Call, scratch: []u32) !u32 {
        try f.validate();
        if (scratch.len < f.values.len) return error.NoSpaceLeft;
        var remaining = calls;
        var index: Ref = 0;
        while (true) {
            const block = f.blocks[index];
            for (f.start(index)..block.end) |i| {
                const v = f.values[i];
                const value: u32 = switch (v.kind) {
                    .parameter => parameter orelse return error.MissingParameter,
                    .constant => |n| n,
                    .call => |arg| blk: {
                        const actual = if (arg) |ref| scratch[ref] else null;
                        if (remaining.len == 0 or remaining[0].argument != actual) return error.CallMismatch;
                        const result = remaining[0].result;
                        remaining = remaining[1..];
                        break :blk result;
                    },
                    .binary => |b| try b.op.eval(v.width, scratch[b.lhs], scratch[b.rhs]),
                    .widen => |ref| scratch[ref],
                };
                if (!v.width.integer().fits(value)) return error.OutOfRange;
                scratch[i] = value;
            }
            switch (block.exit) {
                .ret => |ref| {
                    if (remaining.len != 0) return error.CallMismatch;
                    return scratch[ref];
                },
                .branch => |b| index = if (std.math.compare(scratch[b.lhs], b.op, scratch[b.rhs])) b.yes else b.no,
            }
        }
    }
};

const widths = [_]Width{ .byte, .word, .dword };
const limits = [_]u32{ 255, 65535, 4294967295 };

fn returns(end: Ref, ref: Ref) Block {
    return .{ .end = end, .exit = .{ .ret = ref } };
}

test "a branch can return prefix values but cannot read the opposite arm" {
    var values = [_]Value{
        .{ .width = .byte, .kind = .parameter },
        .{ .width = .byte, .kind = .{ .constant = 128 } },
        .{ .width = .byte, .kind = .{ .call = 0 } },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .sub, .lhs = 0, .rhs = 1 } } },
    };
    var blocks = [_]Block{
        .{ .end = 2, .exit = .{ .branch = .{ .lhs = 0, .rhs = 1, .op = .lt, .yes = 1, .no = 2 } } },
        returns(3, 2),
        returns(4, 3),
    };
    var f: Function = .{ .values = &values, .blocks = &blocks, .result = .byte };
    var scratch: [4]u32 = undefined;
    for (0..256) |i| {
        const n: u32 = @intCast(i);
        const calls: []const Call = if (n < 128) &.{.{ .argument = n, .result = n }} else &.{};
        try testing.expectEqual(n % 128, try f.execute(n, calls, &scratch));
    }
    values[3].kind.binary.lhs = 2;
    try testing.expectError(error.InvalidRef, f.validate());
    f.values = values[0..2];
    blocks[1] = returns(2, 0);
    blocks[2] = returns(2, 1);
    try testing.expectEqual(9, try f.execute(9, &.{}, &scratch));
    try testing.expectEqual(128, try f.execute(200, &.{}, &scratch));
}

test "nested exits see ancestors across intervening siblings and replay only reached calls" {
    var values = [_]Value{
        .{ .width = .byte, .kind = .parameter },
        .{ .width = .byte, .kind = .{ .constant = 10 } },
        .{ .width = .byte, .kind = .{ .call = 0 } },
        .{ .width = .byte, .kind = .{ .call = 1 } },
        .{ .width = .byte, .kind = .{ .call = 2 } },
    };
    var blocks = [_]Block{
        .{ .end = 2, .exit = .{ .branch = .{ .lhs = 0, .rhs = 1, .op = .lt, .yes = 1, .no = 2 } } },
        .{ .end = 3, .exit = .{ .branch = .{ .lhs = 2, .rhs = 1, .op = .gt, .yes = 4, .no = 3 } } },
        returns(4, 3),
        returns(4, 2),
        returns(5, 4),
    };
    const f: Function = .{ .values = &values, .blocks = &blocks, .result = .byte };
    var scratch: [values.len]u32 = undefined;
    try testing.expectEqual(31, try f.execute(10, &.{.{ .argument = 10, .result = 31 }}, &scratch));
    try testing.expectEqual(8, try f.execute(7, &.{.{ .argument = 7, .result = 8 }}, &scratch));
    try testing.expectEqual(42, try f.execute(7, &.{ .{ .argument = 7, .result = 11 }, .{ .argument = 11, .result = 42 } }, &scratch));
    values[4].kind.call = 3;
    try testing.expectError(error.InvalidRef, f.validate());
    values[4].kind.call = 2;
    blocks[3].exit.ret = 3;
    try testing.expectError(error.InvalidRef, f.validate());
    blocks[3].exit.ret = 2;
    blocks[2].exit.ret = 2;
    try testing.expectError(error.InvalidRef, f.validate());
}

test "empty branches still check scope, forward edges, unique parents and complete coverage" {
    const values = [_]Value{
        .{ .width = .byte, .kind = .parameter },
        .{ .width = .byte, .kind = .{ .constant = 1 } },
    };
    var blocks = [_]Block{
        .{ .end = 1, .exit = .{ .branch = .{ .lhs = 0, .rhs = 0, .op = .neq, .yes = 1, .no = 2 } } },
        returns(2, 1),
        .{ .end = 2, .exit = .{ .branch = .{ .lhs = 0, .rhs = 0, .op = .eq, .yes = 3, .no = 4 } } },
        returns(2, 0),
        returns(2, 0),
    };
    var f: Function = .{ .values = &values, .blocks = &blocks, .result = .byte };
    var scratch: [2]u32 = undefined;
    try testing.expectEqual(9, try f.execute(9, &.{}, &scratch));
    blocks[2].exit.branch.rhs = 1;
    try testing.expectError(error.InvalidRef, f.validate());
    blocks[2].exit.branch.rhs = 0;
    for ([_]Ref{ 1, 2, 3, 5 }) |target| {
        blocks[2].exit.branch.no = target;
        try testing.expectError(error.InvalidRef, f.validate());
    }
    blocks[2].exit.branch.no = 3;
    f.blocks = blocks[0..4];
    try testing.expectError(error.InvalidRef, f.validate());
    blocks[2].exit.branch.no = 4;
    f.blocks = &blocks;
    for ([_]Ref{ 1, 3 }) |end| {
        blocks[4].end = end;
        try testing.expectError(error.InvalidRef, f.validate());
    }
    f.blocks = &.{returns(1, 0)};
    try testing.expectError(error.InvalidRef, f.validate());
    f.blocks = &.{};
    try testing.expectError(error.InvalidRef, f.validate());
}

test "only earlier definitions are visible and return sees the entire body" {
    const param: Value = .{ .width = .byte, .kind = .parameter };
    var values = [_]Value{ param, param, .{ .width = .byte, .kind = .{ .constant = 0 } } };
    var blocks = [_]Block{returns(3, 0)};
    const f: Function = .{ .values = &values, .result = .byte, .blocks = &blocks };
    try testing.expectError(error.DuplicateParameter, f.validate());
    try testing.expectError(error.InvalidRef, (Function{ .values = &.{}, .result = .byte, .blocks = &.{returns(0, 0)} }).validate());
    for ([_]Ref{ 0, 1, 2, 3, 0xffffffff }) |ref| {
        for ([_]Value{
            .{ .width = .word, .kind = .{ .widen = ref } },
            .{ .width = .byte, .kind = .{ .call = ref } },
            .{ .width = .byte, .kind = .{ .binary = .{ .op = .add, .lhs = ref, .rhs = 0 } } },
            .{ .width = .byte, .kind = .{ .binary = .{ .op = .sub, .lhs = 0, .rhs = ref } } },
        }) |v| {
            values[1] = v;
            if (ref == 0) try f.validate() else try testing.expectError(error.InvalidRef, f.validate());
        }
        blocks[0].exit.ret = ref;
        values[1].kind = .{ .call = null };
        if (ref < 3) try f.validate() else try testing.expectError(error.InvalidRef, f.validate());
        blocks[0].exit.ret = 0;
    }
}

test "constants, widening, both binary operands and return obey unsigned intervals" {
    for (widths, limits) |a, max_a| {
        var values = [_]Value{
            .{ .width = a, .kind = .{ .constant = max_a } },
            .{ .width = a, .kind = .{ .widen = 0 } },
            .{ .width = a, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 1 } } },
        };
        var f: Function = .{ .values = values[0..1], .blocks = &.{returns(1, 0)}, .result = a };
        try f.validate();
        if (max_a < 0xffffffff) {
            values[0].kind.constant += 1;
            try testing.expectError(error.OutOfRange, f.validate());
            values[0].kind.constant = max_a;
        }
        for (widths, limits) |b, max_b| {
            f = .{ .values = values[0..1], .blocks = &.{returns(1, 0)}, .result = b };
            if (max_a == max_b) try f.validate() else try testing.expectError(error.WidthMismatch, f.validate());
            values[1] = .{ .width = b, .kind = .{ .widen = 0 } };
            f = .{ .values = values[0..2], .blocks = &.{returns(2, 1)}, .result = b };
            if (max_a < max_b) try f.validate() else try testing.expectError(error.InvalidWiden, f.validate());
            values[1].kind = .parameter;
            for (widths, limits) |c, max_c| {
                values[2].width = c;
                f = .{ .values = &values, .blocks = &.{returns(3, 2)}, .result = c };
                if (max_a == max_c and max_b == max_c) try f.validate() else try testing.expectError(error.WidthMismatch, f.validate());
            }
        }
    }
}

test "arithmetic traps or wraps at its own width before widening, like native unsigned operations" {
    inline for (.{ u8, u16, u32 }, widths) |T, width| {
        const max = std.math.maxInt(T);
        const half = 1 << (@bitSizeOf(T) / 2);
        const inputs = [_]T{ 0, 1, 2, half - 1, half, half + 1, max / 2, max / 2 + 1, max - 1, max };
        for (std.enums.values(Op)) |op| {
            const values = [_]Value{
                .{ .width = width, .kind = .parameter },
                .{ .width = width, .kind = .{ .call = null } },
                .{ .width = width, .kind = .{ .binary = .{ .op = op, .lhs = 0, .rhs = 1 } } },
                .{ .width = .dword, .kind = .{ .widen = 2 } },
            };
            const ret = if (T == u32) 2 else 3;
            const f: Function = .{ .values = values[0 .. ret + 1], .blocks = &.{returns(ret + 1, ret)}, .result = .dword };
            var scratch: [4]u32 = undefined;
            for (inputs) |lhs| {
                for (inputs) |rhs| {
                    const expected: struct { T, u1 } = switch (op) {
                        .add => @addWithOverflow(lhs, rhs),
                        .sub => @subWithOverflow(lhs, rhs),
                        .mul => @mulWithOverflow(lhs, rhs),
                        .add_wrap => .{ lhs +% rhs, 0 },
                        .sub_wrap => .{ lhs -% rhs, 0 },
                        .mul_wrap => .{ lhs *% rhs, 0 },
                    };
                    const actual = f.execute(lhs, &.{.{ .argument = null, .result = rhs }}, &scratch);
                    if (expected[1] != 0) try testing.expectError(error.Overflow, actual) else try testing.expectEqual(expected[0], try actual);
                }
            }
        }
    }
}

test "ordered call trace, reused values, bounded scratch and unused traps" {
    const values = [_]Value{
        .{ .width = .byte, .kind = .{ .call = null } },
        .{ .width = .byte, .kind = .parameter },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .sub, .lhs = 0, .rhs = 1 } } },
        .{ .width = .word, .kind = .{ .call = 2 } },
        .{ .width = .byte, .kind = .{ .constant = 1 } },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 4 } } },
        .{ .width = .byte, .kind = .{ .call = 5 } },
    };
    const f: Function = .{ .values = &values, .blocks = &.{returns(values.len, 3)}, .result = .word };
    var calls = [_]Call{ .{ .argument = null, .result = 42 }, .{ .argument = 39, .result = 60000 }, .{ .argument = 43, .result = 0 } };
    var scratch: [values.len]u32 = undefined;
    for (0..values.len) |n| try testing.expectError(error.NoSpaceLeft, f.execute(3, &calls, scratch[0..n]));
    try testing.expectEqual(60000, try f.execute(3, &calls, &scratch));
    try testing.expectError(error.MissingParameter, f.execute(null, &calls, &scratch));
    try testing.expectError(error.OutOfRange, f.execute(256, &calls, &scratch));
    try testing.expectError(error.CallMismatch, f.execute(4, &calls, &scratch));
    try testing.expectError(error.CallMismatch, f.execute(3, calls[0..2], &scratch));
    calls[0].result = 256;
    try testing.expectError(error.OutOfRange, f.execute(3, &calls, &scratch));
    calls[0].result = 255;
    try testing.expectError(error.Overflow, f.execute(216, calls[0..2], &scratch));
}
