//! Only breaks to the conditional itself supply operands. An outer break
//! (including a loop continue) leaves the expression just like a return.

const testing = @import("std").testing;

pub const Plan = struct {
    yes: Arm,
    no: Arm,

    pub const Arm = enum { skip, exit, value };
    pub const Result = enum { none, yes, no, join };

    pub fn result(p: Plan) Result {
        if (p.yes == .value) return if (p.no == .value) .join else .yes;
        return if (p.no == .value) .no else .none;
    }
};

pub fn plan(known: ?bool, block: u32, yes_target: ?u32, no_target: ?u32) Plan {
    return .{
        .yes = if (known == false) .skip else if (yes_target == block) .value else .exit,
        .no = if (known == true) .skip else if (no_target == block) .value else .exit,
    };
}

test "enumerating possible executions gives the same arms and result transfers" {
    const targets = [_]?u32{ null, 3, 7 };
    for ([_]?bool{ null, false, true }) |known| {
        for (targets) |yes| {
            for (targets) |no| {
                var arms = [2]Plan.Arm{ .skip, .skip };
                var mask: usize = 0;
                for ([_]?u32{ yes, no }, 0..) |target, i| {
                    if (known) |taken| if (taken != (i == 0)) continue;
                    arms[i] = .exit;
                    if (target == 7) {
                        arms[i] = .value;
                        mask |= @as(usize, 1) << @intCast(i);
                    }
                }
                const got = plan(known, 7, yes, no);
                try testing.expectEqual(arms, [2]Plan.Arm{ got.yes, got.no });
                try testing.expectEqual(([_]Plan.Result{ .none, .yes, .no, .join })[mask], got.result());
            }
        }
    }
}
