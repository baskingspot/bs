//! Predict the branch taken after an arm supplies a constant to joins that
//! only forward and test it. An `and` or an inlined status check lowers so.

const std = @import("std");
const testing = std.testing;

const ir = @import("ir");

pub const Outcome = struct {
    /// The join whose branch the constant decides.
    join: ir.Ref,
    /// The arm that branch selects.
    arm: ir.Ref,
};

/// Control entering this arm of a branch always leaves through the outcome,
/// with no effects in between. A nonzero entry in kept marks a join value
/// that something else reads. A block on another source line stays put.
pub fn outcome(f: ir.Function, kept: []const i32, line: ?u32, arm: ir.Ref) ?Outcome {
    const from = f.blocks[arm];
    if (from.exit != .jump or from.exit.jump.len != 1 or !sameLine(from, line)) return null;
    if (!onlyConstants(f, start(f, arm), from.end)) return null;
    const value = f.values[from.exit.jump.value].kind;
    if (value != .constant) return null;
    var edge = from.exit.jump;
    // Jumps only move forward, so this reaches a branch or gives up.
    while (true) {
        const join = f.blocks[edge.target];
        const merged = start(f, edge.target);
        if (edge.sign_extend or kept[merged] != 0 or !sameLine(join, line)) return null;
        if (!onlyConstants(f, merged + 1, join.end)) return null;
        switch (join.exit) {
            .jump => |next| {
                if (next.len != 1 or next.value != merged) return null;
                edge = next;
            },
            .branch => |b| {
                if (b.lhs != merged or f.values[b.rhs].kind != .constant) return null;
                const width = f.values[merged].width;
                const x = value.constant;
                const y = f.values[b.rhs].kind.constant;
                const taken = if (b.signed)
                    std.math.compare(width.signedValue(x), b.op, width.signedValue(y))
                else
                    std.math.compare(x, b.op, y);
                return .{ .join = edge.target, .arm = if (taken) b.yes else b.no };
            },
            else => return null,
        }
    }
}

fn start(f: ir.Function, block: ir.Ref) ir.Ref {
    return if (block == 0) 0 else f.blocks[block - 1].end;
}

fn sameLine(block: ir.Block, line: ?u32) bool {
    return block.line == null or block.line == line;
}

fn onlyConstants(f: ir.Function, first: ir.Ref, end: ir.Ref) bool {
    for (f.values[first..end]) |v| if (v.kind != .constant) return false;
    return true;
}

// if (x != 0 and y != 0) constant else x or y, forwarded through a second
// join and compared with a limit. Returns 1 or 2 for the two outcomes.
const Fixture = struct {
    values: [9]ir.Value,
    blocks: [9]ir.Block,

    const arm = 2;

    fn init(width: ir.Width, constant: u64, limit: u64, op: std.math.CompareOperator, signed: bool) Fixture {
        return .{
            .values = .{
                .{ .width = width, .kind = .{ .parameter = 0 } },
                .{ .width = width, .kind = .{ .parameter = 1 } },
                .{ .width = width, .kind = .{ .constant = 0 } },
                .{ .width = width, .kind = .{ .constant = 1 } },
                .{ .width = width, .kind = .{ .constant = 2 } },
                .{ .width = width, .kind = .{ .constant = limit } },
                .{ .width = width, .kind = .{ .constant = constant } },
                .{ .width = width, .kind = .{ .merge = .{ .branch = 1, .yes = 2, .no = 3 } } },
                .{ .width = width, .kind = .{ .merge = .{ .branch = 0, .yes = 4, .no = 5 } } },
            },
            .blocks = .{
                .{ .end = 6, .line = 7, .exit = .{ .branch = .{ .lhs = 0, .rhs = 2, .op = .neq, .signed = false, .yes = 1, .no = 5 } } },
                .{ .end = 6, .line = 7, .exit = .{ .branch = .{ .lhs = 1, .rhs = 2, .op = .neq, .signed = false, .yes = 2, .no = 3 } } },
                .{ .end = 7, .exit = .{ .jump = .{ .target = 4, .value = 6 } } },
                .{ .end = 7, .exit = .{ .jump = .{ .target = 4, .value = 1 } } },
                .{ .end = 8, .exit = .{ .jump = .{ .target = 6, .value = 7 } } },
                .{ .end = 8, .exit = .{ .jump = .{ .target = 6, .value = 0 } } },
                .{ .end = 9, .line = 7, .exit = .{ .branch = .{ .lhs = 8, .rhs = 5, .op = op, .signed = signed, .yes = 7, .no = 8 } } },
                .{ .end = 9, .exit = .{ .ret = 3 } },
                .{ .end = 9, .exit = .{ .ret = 4 } },
            },
        };
    }

    fn function(x: *const Fixture) ir.Function {
        return .{ .values = &x.values, .arguments = &.{}, .blocks = &x.blocks, .result = x.values[0].width };
    }
};

test "a constant reaches the same return through two joins as when replayed" {
    const kept: [9]i32 = @splat(0);
    for ([_]ir.Width{ .byte, .word, .dword, .qword }) |width| {
        const top = width.mask();
        const edges = [_]u64{ 0, 1, top >> 1, (top >> 1) + 1, top };
        for (std.enums.values(std.math.CompareOperator)) |op| for ([_]bool{ false, true }) |signed| {
            for (edges) |constant| for (edges) |limit| {
                const x: Fixture = .init(width, constant, limit, op, signed);
                const f = x.function();
                try f.validate();
                const found = outcome(f, &kept, 7, Fixture.arm) orelse return error.MissedOutcome;
                try testing.expectEqual(6, found.join);
                var scratch: [9]u64 = undefined;
                const returned = try f.execute(&.{ 1, 1 }, &.{}, &scratch, 16);
                try testing.expectEqual(returned, f.values[f.blocks[found.arm].exit.ret].kind.constant);
                // The sibling arms supply runtime values.
                try testing.expect(outcome(f, &kept, 7, 3) == null);
                try testing.expect(outcome(f, &kept, 7, 5) == null);
            };
        };
    }
}

test "an outcome needs an unread join, one line, no other work and an exact constant" {
    const Change = enum { none, kept_inner, kept_outer, arm_line, inner_line, outer_line, work, other_result, sign_extend, runtime_limit };
    for (std.enums.values(Change)) |change| {
        var x: Fixture = .init(.byte, 1, 0, .neq, false);
        var kept: [9]i32 = @splat(0);
        switch (change) {
            .none => {},
            .kept_inner => kept[7] = -8,
            .kept_outer => kept[8] = -8,
            .arm_line => x.blocks[2].line = 8,
            .inner_line => x.blocks[4].line = 8,
            .outer_line => x.blocks[6].line = 8,
            .work => x.values[6].kind = .{ .copy = 3 },
            .other_result => x.blocks[4].exit.jump.value = 3,
            .sign_extend => x.blocks[2].exit.jump.sign_extend = true,
            .runtime_limit => x.blocks[6].exit.branch.rhs = 1,
        }
        try testing.expectEqual(change == .none, outcome(x.function(), &kept, 7, Fixture.arm) != null);
    }
}
