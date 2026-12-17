const std = @import("std");
const print = std.debug.print;
const testing = std.testing;

const scheduler = @import("root.zig");

const Queue = scheduler.Scheduler(u8, u16);
const Unit = struct { state: Queue.State };

// Enumerate every interleaving of issue and successful delivery. At each
// prefix also probe rejected deliveries, finish, and cancellation with retry.
// The model stores sets of missing results and outstanding tickets, no cursor.
const Model = struct {
    missing: u4,
    outstanding: u4 = 0,
    cached: u4,

    fn check(m: Model, queue: Queue, batch: [4]Unit) !void {
        errdefer print("cached {b}, missing {b}, outstanding {b}\n", .{ m.cached, m.missing, m.outstanding });
        var q = queue;
        var units = batch;
        try testing.expectError(error.Busy, q.begin());
        const waiting = m.missing & ~m.outstanding;
        if (waiting == 0) try testing.expectEqual(null, q.next(&units));
        for (&units, 0..) |*unit, i| {
            const bit = @as(u4, 1) << @intCast(i);
            const expected: Queue.State = if (m.outstanding & bit != 0)
                .issued
            else if (m.missing & bit != 0)
                .{ .ready = @intCast(10 + i) }
            else
                .{ .done = @intCast(if (m.cached & bit != 0) 100 + i else 300 + i) };
            try testing.expectEqualDeep(expected, unit.state);
            const ticket: scheduler.Ticket = .{ .generation = 1, .index = i };
            if (m.outstanding & bit == 0) {
                try testing.expect(!q.accept(&units, ticket, 999));
                continue;
            }
            var delivered = units;
            try testing.expect(q.accept(&delivered, ticket, @intCast(300 + i)));
            var after = m;
            after.missing &= ~bit;
            after.outstanding &= ~bit;
            try after.check(q, delivered);
        }
        try testing.expect(!q.accept(&units, .{ .generation = 1, .index = units.len }, 999));
        try testing.expectEqualDeep(batch, units);

        var retry = q;
        retry.cancel();
        try testing.expectError(error.Idle, retry.finish(&units));
        try testing.expectEqual(null, retry.next(&units));
        try retry.begin();
        var fresh: [4]Unit = @splat(.{ .state = .{ .ready = 7 } });
        for (0..fresh.len) |i| {
            const job = retry.next(&fresh).?;
            try testing.expectEqual(i, job.ticket.index);
            try testing.expect(!retry.accept(&fresh, .{ .generation = 1, .index = i }, 999));
            try testing.expect(retry.accept(&fresh, job.ticket, 8));
        }
        try retry.finish(&fresh);

        if (m.missing == 0) {
            try q.finish(&units);
            try testing.expectError(error.Idle, q.finish(&units));
            try q.begin();
            try q.finish(&units);
            return;
        }
        try testing.expectError(error.Pending, q.finish(&units));
        if (waiting == 0) return;
        const index: u8 = @ctz(waiting);
        const job: Queue.Job = .{ .ticket = .{ .generation = 1, .index = index }, .input = 10 + index };
        try testing.expectEqualDeep(@as(?Queue.Job, job), q.next(&units));
        var after = m;
        after.outstanding |= @as(u4, 1) << @intCast(index);
        try after.check(q, units);
    }
};

test "all cache masks and schedules for four units" {
    for (0..16) |mask| {
        const cached: u4 = @intCast(mask);
        var units: [4]Unit = undefined;
        for (&units, 0..) |*unit, i| {
            unit.state = if (cached & (@as(u4, 1) << @intCast(i)) != 0)
                .{ .done = @intCast(100 + i) }
            else
                .{ .ready = @intCast(10 + i) };
        }
        var q: Queue = .empty;
        try q.begin();
        try (Model{ .missing = ~cached, .cached = cached }).check(q, units);
    }
}

test "empty batch and cancelled last generation never wrap" {
    var q: Queue = .{ .generation = std.math.maxInt(u64) - 2, .cursor = null };
    var units = [_]Unit{.{ .state = .{ .ready = 1 } }};
    try q.begin();
    try testing.expectEqual(null, q.next(units[0..0]));
    try q.finish(units[0..0]);
    try q.begin();
    const job = q.next(&units).?;
    try testing.expectEqual(std.math.maxInt(u64), job.ticket.generation);
    try testing.expectError(error.Busy, q.begin());
    q.cancel();
    try testing.expect(!q.accept(&units, job.ticket, 3));
    try testing.expectError(error.GenerationExhausted, q.begin());
    try testing.expectError(error.GenerationExhausted, q.begin());
    try testing.expectError(error.Idle, q.finish(&units));
}
