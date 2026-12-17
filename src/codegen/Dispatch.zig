//! The worker side of one CodeGen queue, under Pool.mutex. Publishing
//! grows the job slice. Stopping drains it; only a merge resets indices.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const Dispatch = @This();

taken: usize,
finished: usize,
stopping: bool,

pub const empty: Dispatch = .{ .taken = 0, .finished = 0, .stopping = false };
pub const Action = union(enum) { wait, exit, run: usize };

pub fn next(d: *Dispatch, published: usize) Action {
    if (d.taken == published) return if (d.stopping) .exit else .wait;
    const i = d.taken;
    d.taken += 1;
    return .{ .run = i };
}

/// Only the last completion wakes the merger, even when more jobs
/// were published while the worker ran.
pub fn finish(d: *Dispatch, published: usize) bool {
    assert(d.finished < d.taken);
    d.finished += 1;
    return d.finished == published;
}

test "dispatch drains in publication order under every two-worker schedule" {
    // Reference model: each job has an owner until that worker finishes.
    // Enumerate publication, shutdown, and both workers' moves, including
    // shutdown with queued work and completion in reverse order.
    const Model = struct {
        const Job = enum { queued, left, right, done };
        jobs: [4]Job = @splat(.queued),
        count: usize = 0,
        closed: bool = false,

        const Self = @This();

        fn check(m: Self, queue: Dispatch) !void {
            const jobs = m.jobs[0..m.count];
            const idle = std.mem.allEqual(Job, jobs, .done);
            try testing.expectEqual(idle, queue.finished == m.count);
            if (!m.closed) {
                var stop = queue;
                stop.stopping = true;
                var end = m;
                end.closed = true;
                try end.check(stop);
                if (m.count < m.jobs.len) {
                    var more = m;
                    more.count += 1;
                    try more.check(queue);
                }
            }
            for ([_]Job{ .left, .right }) |worker| {
                var d = queue;
                var after = m;
                if (std.mem.findScalar(Job, jobs, worker)) |i| {
                    after.jobs[i] = .done;
                    const last = std.mem.allEqual(Job, after.jobs[0..m.count], .done);
                    try testing.expectEqual(last, d.finish(m.count));
                } else if (std.mem.findScalar(Job, jobs, .queued)) |i| {
                    try testing.expectEqualDeep(Action{ .run = i }, d.next(m.count));
                    after.jobs[i] = worker;
                } else {
                    try testing.expectEqualDeep(@as(Action, if (m.closed) .exit else .wait), d.next(m.count));
                    try testing.expectEqualDeep(queue, d);
                    continue;
                }
                try after.check(d);
            }
        }
    };
    try (Model{}).check(.empty);
}
