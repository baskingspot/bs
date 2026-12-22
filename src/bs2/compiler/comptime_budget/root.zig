//! Declarations own branch charges. Lowerings survive declaration restores
//! because even speculative execution can leave graphs in the caller's arena.

const std = @import("std");

pub const default_quota = 1000;
const initial_limit = 1024;

pub const Branches = struct {
    quota: u32,
    left: u32,
    // A caller comparing quotas above the graph ceiling needs to know if
    // execution depended on the excess. This evidence survives restores.
    exact: ?*bool = null,

    pub fn init(quota: u32) Branches {
        return .{ .quota = quota, .left = quota };
    }

    pub fn raise(b: *Branches, requested: u32) void {
        // Even a no-op raise may change a nested fold with a smaller grant.
        if (requested > Budget.max_lowerings) if (b.exact) |exact| {
            exact.* = true;
        };
        if (requested <= b.quota) return;
        b.left += requested - b.quota;
        b.quota = requested;
    }

    pub fn spend(b: *Branches, count: u32) void {
        b.left -= count;
        if (b.exact) |exact| if (b.quota - b.left > Budget.max_lowerings) {
            exact.* = true;
        };
    }

    pub fn charge(b: *Branches) !void {
        if (b.left == 0) return error.BranchQuotaExceeded;
        b.spend(1);
    }
};

pub const Graph = struct {
    remaining: usize = initial_limit,
    limit: usize = initial_limit,
    wrappers: usize = 0,
    initializer: bool = false,
    independent_child: enum { none, array, signature, named_record } = .none,
    file_dependency: bool = false,
    // The largest limit granted on request, not on exhaustion, and the
    // lowerings charged before that request.
    requested: usize = initial_limit,
    charged: usize = 0,
    // Some work here had its own graph. An initializer that shares its graph
    // would have paid for that work itself.
    split: bool = false,
};

/// What an evaluation took from the graph it ran in. `first` counts the
/// lowerings before it requested its largest limit.
pub const Cost = struct {
    lowerings: usize,
    first: usize,
    wrappers: usize,
    requested: usize,
    split: bool,

    /// Bound the cost of also doing `other`, at any point of this work. Do
    /// not count on a grant that `other` might request too late.
    pub fn plus(cost: Cost, other: Cost) Cost {
        var sum = cost;
        sum.lowerings += other.lowerings;
        sum.first += other.lowerings;
        sum.wrappers += other.wrappers;
        return sum;
    }
};

pub const Budget = struct {
    branches: Branches = .init(default_quota),
    graph: Graph = .{},
    runtime_blocks: ?Graph = null,

    /// Ordinary runtime bodies share the retained graph. Their discarded
    /// comptime blocks share one bounded scratch graph per expansion.
    pub fn beginInlineBlock(b: *Budget) !?Graph {
        if (b.graph.initializer) return null;
        if (b.runtime_blocks) |blocks| if (blocks.initializer) {
            b.graph.split = true;
            const saved = b.graph;
            b.graph = blocks;
            return saved;
        };
        const saved = try b.beginTemporaryExpression();
        // A block can read named constants without retaining their constructor graphs.
        b.graph.independent_child = .named_record;
        return saved;
    }

    pub fn endInlineBlock(b: *Budget, saved: ?Graph) void {
        const outer = saved orelse return;
        if (b.runtime_blocks != null) b.runtime_blocks = b.graph;
        b.graph = outer;
    }

    pub fn beginDeclaration(b: *Budget, quota: u32) Branches {
        const saved = b.branches;
        // A nested declaration resets branch charges, not the graph's allowance.
        b.requestLowering();
        b.branches = .init(quota);
        b.branches.exact = saved.exact;
        return saved;
    }

    /// Restore only on success. Diagnostics need the failing declaration's quota.
    pub fn restore(b: *Budget, saved: Branches) void {
        b.branches = saved;
    }

    /// A closed prefix can execute @setEvalBranchQuota. Keep its one-time
    /// graph increase even when the next lowering is outside the interpreter.
    pub fn restorePrefix(b: *Budget, saved: Branches) void {
        b.requestLowering();
        b.restore(saved);
    }

    pub const Initializer = struct { branches: Branches, graph: ?Graph };

    /// A top-level aggregate or a named record freezes its storage and releases
    /// its graph. A comptime call can request many such records. Charge each
    /// once. An independent child cannot renew the same allowance recursively.
    /// A file table outside any other table's evaluation always owns a graph,
    /// so a reader pays the same whether or not an earlier one built it.
    pub fn beginInitializer(b: *Budget, kind: enum { array, anonymous_block, named_record, file_table, file_dependency }, depth: usize) !Initializer {
        // Projecting a row through another named table adds a receiver,
        // not another dependency pool. Only the first dependency owns one.
        const own_graph = if (kind == .file_table)
            true
        else if (kind == .file_dependency)
            !b.graph.file_dependency and depth != 0
        else if (b.graph.initializer) switch (b.graph.independent_child) {
            .none => false,
            .array => depth == 1 and kind == .array,
            .signature => depth == 1 and kind == .named_record,
            .named_record => kind == .named_record,
        } else depth == 0 or kind == .named_record;
        if (own_graph) {
            try b.chargeLowering();
            b.graph.split = true;
        }
        const branches = b.beginDeclaration(default_quota);
        const saved: Initializer = .{ .branches = branches, .graph = if (own_graph) b.graph else null };
        if (own_graph) b.graph = .{
            .initializer = true,
            .independent_child = if (depth == 0 and kind == .array) .array else .none,
            .file_dependency = kind == .file_dependency,
        };
        return saved;
    }

    pub fn endInitializer(b: *Budget, saved: Initializer, outcome: enum { success, failure }) void {
        if (saved.graph) |graph| b.graph = graph;
        if (outcome == .success) b.restore(saved.branches);
    }

    /// Folded expressions release their temporary graph, but unlike declarations
    /// they spend branches from the enclosing block, including on failure.
    pub fn beginTemporaryExpression(b: *Budget) !?Graph {
        if (b.graph.initializer) return null;
        try b.chargeLowering();
        b.graph.split = true;
        const saved = b.graph;
        b.graph = .{ .initializer = true };
        return saved;
    }

    /// An isolated signature discards its expression graphs. Reserve one
    /// parent slot only if available: a pure projection needs no lowering.
    pub fn beginSignature(b: *Budget) ?Graph {
        if (b.graph.initializer) return null;
        if (b.graph.remaining == 0) b.extendLowering();
        if (b.graph.remaining == 0) return null;
        b.graph.split = true;
        const saved = b.graph;
        b.graph = .{ .initializer = true, .independent_child = .signature };
        return saved;
    }

    pub fn endSignature(b: *Budget, saved: ?Graph) void {
        const outer = saved orelse return;
        const used = b.graph.remaining != b.graph.limit or b.graph.wrappers != 0;
        b.graph = outer;
        if (used) b.graph.remaining -= 1;
    }

    pub const max_lowerings = 8192;

    pub fn loweringLimit(b: *const Budget) u32 {
        return std.math.clamp(b.branches.quota, initial_limit, max_lowerings);
    }

    /// Grant only the increase, once, even across speculative quota restores.
    fn extendLowering(b: *Budget) void {
        const limit = b.loweringLimit();
        if (limit <= b.graph.limit) return;
        b.graph.remaining += limit - b.graph.limit;
        b.graph.limit = limit;
    }

    // Unlike an increase on exhaustion, this one does not depend on how much
    // work came before it.
    fn requestLowering(b: *Budget) void {
        b.extendLowering();
        if (b.loweringLimit() <= b.graph.requested) return;
        b.graph.requested = b.loweringLimit();
        b.graph.charged = b.graph.limit - b.graph.remaining;
    }

    /// Measure the work until `endCost` in the current graph.
    pub fn beginCost(b: *Budget) Graph {
        const saved = b.graph;
        b.graph.requested = initial_limit;
        b.graph.charged = saved.limit - saved.remaining;
        b.graph.split = false;
        return saved;
    }

    pub fn endCost(b: *Budget, saved: Graph) Cost {
        const start = saved.limit - saved.remaining;
        const cost: Cost = .{
            .lowerings = b.graph.limit - b.graph.remaining - start,
            .first = b.graph.charged - start,
            .wrappers = b.graph.wrappers - saved.wrappers,
            .requested = b.graph.requested,
            .split = b.graph.split,
        };
        b.endCostFailed(saved);
        return cost;
    }

    /// Keep only the requests. A failed evaluation has no reusable cost.
    pub fn endCostFailed(b: *Budget, saved: Graph) void {
        b.graph.split = b.graph.split or saved.split;
        if (b.graph.requested > saved.requested) return;
        b.graph.requested = saved.requested;
        b.graph.charged = saved.charged;
    }

    /// Whether the same work would succeed in this graph.
    pub fn affords(b: *const Budget, cost: Cost) bool {
        const grant = cost.requested -| b.graph.limit;
        return cost.first <= b.graph.remaining and cost.lowerings <= b.graph.remaining + grant and
            b.graph.wrappers + cost.wrappers <= initial_limit;
    }

    /// Leave a graph that affords the measured work as that work would.
    pub fn chargeCost(b: *Budget, cost: Cost) void {
        const start = b.graph.limit - b.graph.remaining;
        const grant = cost.requested -| b.graph.limit;
        b.graph.limit += grant;
        b.graph.remaining = b.graph.remaining + grant - cost.lowerings;
        b.graph.wrappers += cost.wrappers;
        if (cost.requested <= b.graph.requested) return;
        b.graph.requested = cost.requested;
        b.graph.charged = start + cost.first;
    }

    pub fn chargeLowering(b: *Budget) !void {
        if (b.graph.remaining == 0) b.extendLowering();
        if (b.graph.remaining == 0) return error.BudgetExceeded;
        b.graph.remaining -= 1;
    }

    // Synthetic record wrappers must leave the full call budget to constructors.
    pub fn chargeWrapper(b: *Budget) !void {
        if (b.graph.wrappers >= b.loweringLimit()) return error.BudgetExceeded;
        b.graph.wrappers += 1;
    }
};

test "quota evidence survives restores and includes batched charges and no-op raises" {
    var exact = false;
    var b: Budget = .{ .branches = .init(9000) };
    b.branches.exact = &exact;
    const outer = b.beginDeclaration(9000);
    b.branches.spend(8192);
    try std.testing.expect(!exact);
    try b.branches.charge();
    b.restorePrefix(outer);
    try std.testing.expect(exact);
    try std.testing.expectEqual(9000, b.branches.left);
    exact = false;
    b.branches.raise(8500);
    try std.testing.expect(exact);
}

// Count work done, not fuel left. A grant lasts until the graph dies, but
// wrappers always use the current declaration's ceiling.
const Model = struct {
    quota: u32 = 1000,
    spent: u32 = 0,
    lowered: usize = 0,
    granted: usize = 1024,
    wrappers: usize = 0,

    fn ceiling(m: Model) usize {
        return @min(8192, @max(1024, m.quota));
    }

    fn check(m: Model, b: Budget) !void {
        try std.testing.expectEqual(m.quota, b.branches.quota);
        try std.testing.expectEqual(m.quota - m.spent, b.branches.left);
        try std.testing.expectEqual(m.ceiling(), b.loweringLimit());
        try std.testing.expectEqual(m.lowered, b.graph.limit - b.graph.remaining);
        try std.testing.expectEqual(m.wrappers, b.graph.wrappers);
    }

    fn work(m: *Model, b: *Budget, count: usize) !void {
        for (0..count) |_| {
            if (m.spent < m.quota) {
                try b.branches.charge();
                m.spent += 1;
            } else try std.testing.expectError(error.BranchQuotaExceeded, b.branches.charge());
            if (m.wrappers < m.ceiling()) {
                try b.chargeWrapper();
                m.wrappers += 1;
            } else try std.testing.expectError(error.BudgetExceeded, b.chargeWrapper());
            if (m.lowered < @max(m.granted, m.ceiling())) {
                try b.chargeLowering();
                m.lowered += 1;
                if (m.lowered > m.granted) m.granted = m.ceiling();
            } else try std.testing.expectError(error.BudgetExceeded, b.chargeLowering());
            try m.check(b.*);
        }
    }
};

test "array unwind keeps the failing quota and releases only a top-level graph" {
    for ([_]usize{ 0, 1, 7 }) |depth| {
        for ([_]usize{ 3, 1023, 1024 }) |prefix| {
            for ([_]bool{ false, true }) |success| {
                var b: Budget = .{};
                var caller: Model = .{};
                try caller.work(&b, prefix);
                b.branches.raise(1026);
                caller.quota = 1026;
                const saved = try b.beginInitializer(.array, depth);
                var child: Model = .{};
                if (depth == 0) {
                    caller.lowered += 1;
                    caller.granted = 1026;
                } else {
                    child.lowered = prefix;
                    child.granted = 1026;
                    child.wrappers = prefix;
                }
                try child.check(b);
                try child.work(&b, 3);
                b.branches.raise(1031);
                child.quota = 1031;
                try child.work(&b, if (success) 3 else 1032);
                b.endInitializer(saved, if (success) .success else .failure);
                var after = if (depth == 0) caller else child;
                after.quota = if (success) caller.quota else child.quota;
                after.spent = if (success) caller.spent else child.spent;
                try after.check(b);
                try after.work(&b, 2);
            }
        }
    }
}

test "direct array dependencies release sibling graphs but deeper dependencies share the limit" {
    var b: Budget = .{};
    const outer = try b.beginInitializer(.array, 0);
    b.graph.remaining = 2;
    for (0..2) |_| {
        const child = try b.beginInitializer(.array, 1);
        for (0..initial_limit) |_| try b.chargeLowering();
        const nested = try b.beginInitializer(.array, 2);
        try std.testing.expectError(error.BudgetExceeded, b.chargeLowering());
        b.endInitializer(nested, .failure);
        b.endInitializer(child, .failure);
    }
    try std.testing.expectError(error.BudgetExceeded, b.beginInitializer(.array, 1));
    b.endInitializer(outer, .failure);
}

test "named records release sibling graphs without replenishing nested initializers" {
    var b: Budget = .{};
    b.branches.raise(1026);
    for (0..2) |_| {
        const outer = try b.beginInitializer(.named_record, 1);
        for (0..1024) |_| try b.chargeLowering();
        const nested = try b.beginInitializer(.named_record, 2);
        try std.testing.expectError(error.BudgetExceeded, b.chargeLowering());
        b.endInitializer(nested, .failure);
        b.endInitializer(outer, .failure);
    }
    for (0..1024) |_| try b.chargeLowering();
    try std.testing.expectError(error.BudgetExceeded, b.chargeLowering());
}

test "successive runtime blocks share scratch but cannot refund retained work" {
    var b: Budget = .{ .runtime_blocks = .{} };
    b.graph.remaining = 2;
    const first = try b.beginInlineBlock();
    for (0..initial_limit - 1) |_| try b.chargeLowering();
    b.endInlineBlock(first);
    try b.chargeLowering();
    const second = try b.beginInlineBlock();
    try b.chargeLowering();
    try std.testing.expectError(error.BudgetExceeded, b.chargeLowering());
    b.endInlineBlock(second);
    try std.testing.expectError(error.BudgetExceeded, b.chargeLowering());
}

test "only signatures that lower expressions consume a slot" {
    var b: Budget = .{};
    b.graph.remaining = 1;
    const empty = b.beginSignature();
    b.endSignature(empty);
    try std.testing.expectEqual(1, b.graph.remaining);
    const outer = b.beginSignature();
    try std.testing.expect(b.beginSignature() == null);
    try b.chargeLowering();
    try b.chargeLowering();
    b.endSignature(outer);
    try std.testing.expect(b.beginSignature() == null);
    try std.testing.expectError(error.BudgetExceeded, b.chargeLowering());
}

test "an isolated signature can freeze a named receiver without renewing its nested budget" {
    var b: Budget = .{};
    const outer = b.beginSignature();
    const receiver = try b.beginInitializer(.named_record, 1);
    try std.testing.expect(receiver.graph != null);
    const nested = try b.beginInitializer(.named_record, 2);
    try std.testing.expect(nested.graph == null);
    try b.chargeLowering();
    b.endInitializer(nested, .success);
    try std.testing.expectEqual(initial_limit - 1, b.graph.remaining);
    b.endInitializer(receiver, .success);
    try std.testing.expectEqual(initial_limit - 1, b.graph.remaining);
    b.endSignature(outer);
    try std.testing.expectEqual(initial_limit - 1, b.graph.remaining);
}

test "a file table costs its reader one lowering whether or not the reader owns a graph" {
    for ([_]bool{ false, true }) |shares| {
        var b: Budget = .{};
        if (shares) _ = try b.beginTemporaryExpression();
        const before = b.graph.remaining;
        const saved = try b.beginInitializer(.file_table, 1);
        for (0..initial_limit) |_| try b.chargeLowering();
        try std.testing.expectError(error.BudgetExceeded, b.chargeLowering());
        // Records inside the table still share its graph.
        try std.testing.expectEqual(null, (b.beginInitializer(.named_record, 2) catch unreachable).graph);
        b.endInitializer(saved, .success);
        try std.testing.expectEqual(before - 1, b.graph.remaining);
    }
}

test "a measured cost leaves any graph that affords it as the work itself would" {
    const work = struct {
        fn run(b: *Budget, requested: u32, first: usize, rest: usize) !void {
            const outer = b.beginDeclaration(default_quota);
            for (0..first) |_| try b.chargeLowering();
            b.branches.raise(requested);
            b.restorePrefix(outer);
            for (0..rest) |_| try b.chargeLowering();
            for (0..first) |_| try b.chargeWrapper();
        }
    }.run;
    for ([_]u32{ 1000, 1025, 1500, 9000 }) |quota| for ([_]usize{ 0, 24, 1024 }) |first| for ([_]usize{ 0, 1, 476, 900 }) |rest| {
        const largest = std.math.clamp(quota, initial_limit, Budget.max_lowerings);
        var own: Budget = .{};
        const start = own.beginCost();
        work(&own, quota, first, rest) catch continue;
        const cost = own.endCost(start);
        for ([_]usize{ 0, 1, 1000, 1001 }) |prefix| for ([_]u32{ 1000, 2000 }) |granted| {
            var before: Budget = .{};
            for (0..prefix) |_| {
                try before.chargeLowering();
                try before.chargeWrapper();
            }
            const branches = before.branches;
            before.branches.raise(granted);
            before.restorePrefix(branches);
            const limit = @max(initial_limit, granted);
            const fits = prefix + first <= limit and prefix + first + rest <= @max(limit, largest) and prefix + first <= initial_limit;
            try std.testing.expectEqual(fits, before.affords(cost));
            var ran = before;
            const outcome = work(&ran, quota, first, rest);
            if (!fits) {
                try std.testing.expectError(error.BudgetExceeded, outcome);
                continue;
            }
            try outcome;
            before.chargeCost(cost);
            try std.testing.expectEqual(ran, before);
        };
    };
}

test "a combined cost that fits succeeds wherever the other work runs" {
    const run = struct {
        fn run(b: *Budget, first: usize, rest: usize, other: usize, at: ?usize) !void {
            for (0..first + rest + 1) |step| {
                if (step == at) for (0..other) |_| try b.chargeLowering();
                if (step == first) {
                    const outer = b.branches;
                    b.branches.raise(2000);
                    b.restorePrefix(outer);
                }
                if (step < first + rest) try b.chargeLowering();
            }
        }
    }.run;
    var seen: [2]bool = @splat(false);
    for ([_]usize{ 0, 11, 600 }) |first| for ([_]usize{ 0, 424, 1400 }) |rest| for ([_]usize{ 0, 1, 424, 425, 1013, 1014 }) |other| {
        var own: Budget = .{};
        const start = own.beginCost();
        try run(&own, first, rest, 0, null);
        const sum = own.endCost(start).plus(.{ .lowerings = other, .first = 0, .wrappers = 0, .requested = initial_limit, .split = false });
        const passed = for ([_]usize{ 0, first, @min(first + 1, first + rest), first + rest }) |at| {
            var b: Budget = .{};
            run(&b, first, rest, other, at) catch break false;
        } else true;
        const budget: Budget = .{};
        try std.testing.expectEqual(passed, budget.affords(sum));
        seen[@intFromBool(passed)] = true;
    };
    try std.testing.expectEqual([_]bool{ true, true }, seen);
}

test "only work in its own graph makes a cost depend on the graph around it" {
    for ([_]bool{ false, true }) |initializer| {
        var b: Budget = .{ .graph = .{ .initializer = initializer } };
        const outer = b.beginCost();
        try b.chargeLowering();
        const inner = b.beginCost();
        const saved = try b.beginInitializer(.named_record, 1);
        b.endInitializer(saved, .success);
        try std.testing.expectEqual(!initializer, b.endCost(inner).split);
        const last = b.beginCost();
        try b.chargeLowering();
        try std.testing.expect(!b.endCost(last).split);
        try std.testing.expectEqual(!initializer, b.endCost(outer).split);
    }
}

test "file dependencies charge the table once and cannot replenish their own graph" {
    var b: Budget = .{};
    const table = try b.beginInitializer(.named_record, 0);
    defer b.endInitializer(table, .success);
    b.graph.remaining = 3;
    for (1..4) |depth| {
        const dep = try b.beginInitializer(.file_dependency, depth);
        for (0..initial_limit) |_| try b.chargeLowering();
        const inner = try b.beginInitializer(.file_dependency, depth + 1);
        try std.testing.expectError(error.BudgetExceeded, b.chargeLowering());
        b.endInitializer(inner, .failure);
        b.endInitializer(dep, .success);
    }
    try std.testing.expectError(error.BudgetExceeded, b.beginInitializer(.file_dependency, 1));
}

test "temporary graphs charge the parent and cannot replenish nested work" {
    var b: Budget = .{};
    b.graph.remaining = 1;
    const outer = (try b.beginTemporaryExpression()).?;
    for (0..1024) |_| try b.chargeLowering();
    try std.testing.expect(try b.beginTemporaryExpression() == null);
    try std.testing.expectError(error.BudgetExceeded, b.chargeLowering());
    b.graph = outer;
    try std.testing.expectError(error.BudgetExceeded, b.beginTemporaryExpression());
}

test "prefix quota applies equally whether the last lowering drained the graph or left one slot" {
    for (0..2) |left| {
        var b: Budget = .{};
        for (0..initial_limit - left) |_| try b.chargeLowering();
        const saved = b.branches;
        for (0..2) |_| {
            b.branches.raise(initial_limit + 2);
            try b.branches.charge();
            b.restorePrefix(saved);
        }
        try std.testing.expectEqual(saved, b.branches);
        for (0..left + 2) |_| try b.chargeLowering();
        try std.testing.expectError(error.BudgetExceeded, b.chargeLowering());
    }
}

test "nested restores cannot refund lowerings or grant the same increase twice" {
    for ([_]u32{ 1023, 1024, 1025, 1028, 8191, 8192, 8193, std.math.maxInt(u32) }) |requested| {
        var b: Budget = .{};
        var m: Model = .{};
        try m.work(&b, 1024);
        try std.testing.expectError(error.BudgetExceeded, b.beginInitializer(.array, 0));
        try m.check(b);
        const outer = b.beginDeclaration(2);
        m.quota = 2;
        m.spent = 0;
        try m.work(&b, 3);
        const inner = b.beginDeclaration(1000);
        m.quota = 1000;
        m.spent = 0;
        try m.work(&b, 1);
        b.branches.raise(requested);
        b.branches.raise(5);
        m.quota = requested;
        try m.work(&b, 1);
        b.restore(inner);
        m.quota = 2;
        m.spent = 2;
        try m.check(b);
        try m.work(&b, 1);
        b.restore(outer);
        m.quota = 1000;
        m.spent = 1000;
        try m.check(b);
        b.branches.raise(requested);
        m.quota = requested;
        try m.work(&b, m.ceiling() - 1000 + 1);
        try std.testing.expectError(error.BudgetExceeded, b.beginInitializer(.array, 0));
        try m.check(b);
    }
}
