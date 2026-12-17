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

pub const Op = enum { add, sub };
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

/// A terminal comparison splits the definitions into a common prefix and
/// two disjoint arms. Function.ret returns from the false arm.
pub const Branch = struct {
    op: std.math.CompareOperator,
    lhs: Ref,
    rhs: Ref,
    then_start: Ref,
    else_start: Ref,
    then_ret: Ref,
};

pub const Function = struct {
    values: []const Value,
    ret: Ref,
    result: Width,
    branch: ?Branch = null,

    fn widthOf(f: Function, end: usize, ref: Ref) !Width {
        if (ref >= end) return error.InvalidRef;
        if (f.branch) |b| {
            if (end >= b.else_start and ref >= b.then_start and ref < b.else_start) return error.InvalidRef;
        }
        return f.values[ref].width;
    }

    /// The binding owner checks call signatures. All coercions are explicit.
    pub fn validate(f: Function) !void {
        if (f.branch) |b| {
            if (b.then_start > b.else_start or b.else_start > f.values.len or b.then_ret >= b.else_start) return error.InvalidRef;
            if (try f.widthOf(b.then_start, b.lhs) != try f.widthOf(b.then_start, b.rhs)) return error.WidthMismatch;
            if (f.values[b.then_ret].width != f.result) return error.WidthMismatch;
        }
        var has_parameter = false;
        for (f.values, 0..) |v, i| {
            switch (v.kind) {
                .parameter => {
                    if (f.branch) |b| if (i >= b.then_start) return error.InvalidRef;
                    if (has_parameter) return error.DuplicateParameter;
                    has_parameter = true;
                },
                .constant => |n| if (!v.width.integer().fits(n)) return error.OutOfRange,
                .call => |arg| if (arg) |ref| {
                    _ = try f.widthOf(i, ref);
                },
                .binary => |b| {
                    const lhs = try f.widthOf(i, b.lhs);
                    const rhs = try f.widthOf(i, b.rhs);
                    if (lhs != v.width or rhs != v.width) return error.WidthMismatch;
                },
                .widen => |ref| {
                    const from = try f.widthOf(i, ref);
                    if (@backingInt(from) >= @backingInt(v.width)) return error.InvalidWiden;
                },
            }
        }
        if (try f.widthOf(f.values.len, f.ret) != f.result) return error.WidthMismatch;
    }

    /// Replay every reached definition, even unused ones, until a trap or return.
    /// Supply one scratch slot per definition, disjoint from the inputs.
    /// On failure scratch may contain a prefix of the intermediate results.
    pub fn execute(f: Function, parameter: ?u32, calls: []const Call, scratch: []u32) !u32 {
        try f.validate();
        if (scratch.len < f.values.len) return error.NoSpaceLeft;
        var remaining = calls;
        var ret = f.ret;
        var end = f.values.len;
        var i: usize = 0;
        while (true) : (i += 1) {
            if (f.branch) |b| if (i == b.then_start) {
                if (std.math.compare(scratch[b.lhs], b.op, scratch[b.rhs])) {
                    ret = b.then_ret;
                    end = b.else_start;
                } else i = b.else_start;
            };
            if (i == end) break;
            const v = f.values[i];
            const value: i64 = switch (v.kind) {
                .parameter => parameter orelse return error.MissingParameter,
                .constant => |n| n,
                .call => |arg| blk: {
                    const actual = if (arg) |ref| scratch[ref] else null;
                    if (remaining.len == 0 or remaining[0].argument != actual) return error.CallMismatch;
                    const result = remaining[0].result;
                    remaining = remaining[1..];
                    break :blk result;
                },
                .binary => |b| blk: {
                    const lhs: i64 = scratch[b.lhs];
                    const rhs: i64 = scratch[b.rhs];
                    break :blk switch (b.op) {
                        .add => lhs + rhs,
                        .sub => lhs - rhs,
                    };
                },
                .widen => |ref| scratch[ref],
            };
            if (!v.width.integer().fits(value)) return if (v.kind == .binary) error.Overflow else error.OutOfRange;
            scratch[i] = @intCast(value);
        }
        if (remaining.len != 0) return error.CallMismatch;
        return scratch[ret];
    }
};

const widths = [_]Width{ .byte, .word, .dword };
const limits = [_]u32{ 255, 65535, 4294967295 };

test "a branch can return prefix values but cannot read the opposite arm" {
    var values = [_]Value{
        .{ .width = .byte, .kind = .parameter },
        .{ .width = .byte, .kind = .{ .constant = 128 } },
        .{ .width = .byte, .kind = .{ .call = 0 } },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .sub, .lhs = 0, .rhs = 1 } } },
    };
    var f: Function = .{ .values = &values, .ret = 3, .result = .byte, .branch = .{
        .lhs = 0,
        .rhs = 1,
        .op = .lt,
        .then_start = 2,
        .else_start = 3,
        .then_ret = 2,
    } };
    var scratch: [4]u32 = undefined;
    for (0..256) |i| {
        const n: u32 = @intCast(i);
        const calls: []const Call = if (n < 128) &.{.{ .argument = n, .result = n }} else &.{};
        try testing.expectEqual(n % 128, try f.execute(n, calls, &scratch));
    }
    values[3].kind.binary.lhs = 2;
    try testing.expectError(error.InvalidRef, f.validate());
    f.values = values[0..2];
    f.branch.?.else_start = 2;
    f.branch.?.then_ret = 0;
    f.ret = 1;
    try testing.expectEqual(9, try f.execute(9, &.{}, &scratch));
    try testing.expectEqual(128, try f.execute(200, &.{}, &scratch));
}

test "only earlier definitions are visible and return sees the entire body" {
    const param: Value = .{ .width = .byte, .kind = .parameter };
    var values = [_]Value{ param, param, .{ .width = .byte, .kind = .{ .constant = 0 } } };
    var f: Function = .{ .values = &values, .result = .byte, .ret = 0 };
    try testing.expectError(error.DuplicateParameter, f.validate());
    try testing.expectError(error.InvalidRef, (Function{ .values = &.{}, .result = .byte, .ret = 0 }).validate());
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
        f.ret = ref;
        values[1].kind = .{ .call = null };
        if (ref < 3) try f.validate() else try testing.expectError(error.InvalidRef, f.validate());
        f.ret = 0;
    }
}

test "constants, widening, both binary operands and return obey unsigned intervals" {
    for (widths, limits) |a, max_a| {
        var values = [_]Value{
            .{ .width = a, .kind = .{ .constant = max_a } },
            .{ .width = a, .kind = .{ .widen = 0 } },
            .{ .width = a, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 1 } } },
        };
        var f: Function = .{ .values = values[0..1], .ret = 0, .result = a };
        try f.validate();
        if (max_a < 0xffffffff) {
            values[0].kind.constant += 1;
            try testing.expectError(error.OutOfRange, f.validate());
            values[0].kind.constant = max_a;
        }
        for (widths, limits) |b, max_b| {
            f = .{ .values = values[0..1], .ret = 0, .result = b };
            if (max_a == max_b) try f.validate() else try testing.expectError(error.WidthMismatch, f.validate());
            values[1] = .{ .width = b, .kind = .{ .widen = 0 } };
            f = .{ .values = values[0..2], .ret = 1, .result = b };
            if (max_a < max_b) try f.validate() else try testing.expectError(error.InvalidWiden, f.validate());
            values[1].kind = .parameter;
            for (widths, limits) |c, max_c| {
                values[2].width = c;
                f = .{ .values = &values, .ret = 2, .result = c };
                if (max_a == max_c and max_b == max_c) try f.validate() else try testing.expectError(error.WidthMismatch, f.validate());
            }
        }
    }
}

test "arithmetic traps at its own width before widening, like native unsigned operations" {
    inline for (.{ u8, u16, u32 }, widths) |T, width| {
        const max = std.math.maxInt(T);
        const inputs = [_]T{ 0, 1, 2, max / 2, max / 2 + 1, max - 1, max };
        for ([_]Op{ .add, .sub }) |op| {
            const values = [_]Value{
                .{ .width = width, .kind = .parameter },
                .{ .width = width, .kind = .{ .call = null } },
                .{ .width = width, .kind = .{ .binary = .{ .op = op, .lhs = 0, .rhs = 1 } } },
                .{ .width = .dword, .kind = .{ .widen = 2 } },
            };
            const ret = if (T == u32) 2 else 3;
            const f: Function = .{ .values = values[0 .. ret + 1], .ret = ret, .result = .dword };
            var scratch: [4]u32 = undefined;
            for (inputs) |lhs| {
                for (inputs) |rhs| {
                    const expected = if (op == .add) @addWithOverflow(lhs, rhs) else @subWithOverflow(lhs, rhs);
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
    const f: Function = .{ .values = &values, .ret = 3, .result = .word };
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
