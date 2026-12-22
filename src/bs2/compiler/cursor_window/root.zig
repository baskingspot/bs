//! Facts on the true edge of a checked unsigned cursor + span <= len.
//! Validated IR gives a direct branch arm exactly one predecessor.

const std = @import("std");

const ir = @import("ir");

pub const Window = struct {
    cursor: ir.Ref,
    len: ir.Ref,
    span: u64,
};

pub fn offset(values: []const ir.Value, ref: usize, cursor: ir.Ref) ?u64 {
    const v = values[ref];
    if (v.width != .qword or v.kind != .binary) return null;
    const op = v.kind.binary;
    if (op.op != .add or op.lhs != cursor or op.bits != 0 or op.pointer_check != .none) return null;
    const rhs = values[op.rhs].kind;
    return if (rhs == .constant) rhs.constant else null;
}

fn guarded(f: ir.Function, block: usize) ?Window {
    if (block == 0 or f.blocks[block - 1].exit != .branch) return null;
    const b = f.blocks[block - 1].exit.branch;
    if (b.yes != block or b.signed or b.op != .lte or f.values[b.lhs].kind != .binary) return null;
    const cursor = f.values[b.lhs].kind.binary.lhs;
    return .{ .cursor = cursor, .len = b.rhs, .span = offset(f.values, b.lhs, cursor) orelse return null };
}

pub fn body(f: ir.Function, block: usize) ?Window {
    if (guarded(f, block)) |window| return window;
    if (block < 3 or f.blocks[block].exit != .repeat) return null;
    const entry = f.blocks[block - 2];
    const header = f.blocks[block - 1];
    if (entry.exit != .enter or header.exit != .branch) return null;
    const back = f.blocks[block].exit.repeat;
    const b = header.exit.branch;
    // Every repeat lies after the guard and at or before the final back
    // edge. With adjacent guard and final repeat there is only one step.
    if (back.target != block - 1 or back.exits or f.values[entry.end].kind.loop_param.back != block) return null;
    if (b.yes != block or b.signed or b.op != .lt) return null;
    const enter = entry.exit.enter;
    if (b.lhs < entry.end or b.lhs - entry.end >= enter.len) return null;
    const slot = b.lhs - entry.end;
    const seed = f.values[f.arguments[enter.start + slot]].kind;
    const trips = f.values[b.rhs].kind;
    if (seed != .constant or seed.constant != 0 or trips != .constant or trips.constant == 0) return null;
    if (offset(f.values, f.arguments[back.start + slot], b.lhs) != 1) return null;
    const outer = guarded(f, block - 2) orelse return null;
    // At iteration k the cursor is outer.cursor + k * stride. Divide to
    // prove the last window fits without overflowing the proof itself.
    for (0..enter.len) |i| {
        if (f.arguments[enter.start + i] != outer.cursor) continue;
        const cursor = entry.end + @as(ir.Ref, @intCast(i));
        const stride = offset(f.values, f.arguments[back.start + i], cursor) orelse continue;
        if (stride <= outer.span / trips.constant) return .{ .cursor = cursor, .len = outer.len, .span = stride };
    }
    return null;
}

pub fn fits(window: ?Window, values: []const ir.Value, i: usize) bool {
    const w = window orelse return false;
    return (offset(values, i, w.cursor) orelse return false) <= w.span;
}

pub fn contains(window: ?Window, values: []const ir.Value, i: usize) bool {
    const w = window orelse return false;
    const check = values[i].kind.bounds;
    if (check.len != w.len) return false;
    const delta = if (check.index == w.cursor) 0 else offset(values, check.index, w.cursor) orelse return false;
    return delta < w.span or (check.inclusive and delta == w.span);
}

test "a checked end proves additions through the end and reads strictly before it" {
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 2 } } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 4 } } },
        .{ .width = .qword, .kind = .{ .bounds = .{ .index = 5, .len = 1 } } },
    };
    const f: ir.Function = .{
        .values = &values,
        .arguments = &.{},
        .blocks = &.{
            .{ .end = 4, .exit = .{ .branch = .{ .op = .lte, .signed = false, .lhs = 3, .rhs = 1, .yes = 1, .no = 2 } } },
            .{ .end = 7, .exit = .{ .ret = 6 } },
            .{ .end = 7, .exit = .{ .ret = 0 } },
        },
        .result = .qword,
    };
    try f.validate();
    const limit = std.math.maxInt(u64);
    for ([_]u64{ 0, 1, 2, 16, limit - 1, limit }) |span| {
        values[2].kind.constant = span;
        const window = body(f, 1);
        try std.testing.expect(body(f, 2) == null);
        // The latest possible cursor and shortest slice witness every
        // failing offset. Compute the mathematical index without wrapping.
        const cursor: u128 = limit - span;
        for ([_]u64{ 0, 1, span -| 1, span, span +| 1, limit }) |delta| {
            values[4].kind.constant = delta;
            const index = cursor + delta;
            try std.testing.expectEqual(index <= limit, fits(window, &values, 5));
            for ([_]bool{ false, true }) |inclusive| {
                values[6].kind.bounds.inclusive = inclusive;
                try std.testing.expectEqual(index < @as(u128, limit) + @intFromBool(inclusive), contains(window, &values, 6));
            }
        }
    }
}
