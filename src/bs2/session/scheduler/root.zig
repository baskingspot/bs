//! Single writer. Tickets belong to one scheduler and can outlive a batch.
//! The caller owns the indexed units and their payloads. Pass the same slice
//! throughout a batch, initially with each unit.state either ready or done
//! (cached). Only the scheduler changes state until finish or cancellation.

const std = @import("std");

pub const Ticket = struct { generation: u64, index: usize };

pub fn Scheduler(comptime Input: type, comptime Output: type) type {
    return struct {
        const Self = @This();
        pub const State = union(enum) { ready: Input, issued, done: Output };
        pub const Job = struct { ticket: Ticket, input: Input };

        generation: u64,
        cursor: ?usize,

        pub const empty: Self = .{ .generation = 0, .cursor = null };

        pub fn begin(s: *Self) !void {
            if (s.cursor != null) return error.Busy;
            s.generation = std.math.add(u64, s.generation, 1) catch return error.GenerationExhausted;
            s.cursor = 0;
        }

        pub fn next(s: *Self, units: anytype) ?Job {
            var i = s.cursor orelse return null;
            while (i < units.len) : (i += 1) {
                const state = &units[i].state;
                if (state.* == .done) continue;
                const input = state.ready;
                state.* = .issued;
                s.cursor = i + 1;
                return .{ .ticket = .{ .generation = s.generation, .index = i }, .input = input };
            }
            s.cursor = i;
            return null;
        }

        pub fn accept(s: *const Self, units: anytype, ticket: Ticket, output: Output) bool {
            if (s.cursor == null or ticket.generation != s.generation or ticket.index >= units.len) return false;
            const state = &units[ticket.index].state;
            if (state.* != .issued) return false;
            state.* = .{ .done = output };
            return true;
        }

        /// Pending leaves the batch open, including work not yet issued.
        pub fn finish(s: *Self, units: anytype) !void {
            if (s.cursor == null) return error.Idle;
            for (units) |*unit| if (unit.state != .done) return error.Pending;
            s.cursor = null;
        }

        /// Discard the cancelled units. Issued inputs now live only in jobs.
        pub fn cancel(s: *Self) void {
            s.cursor = null;
        }
    };
}

test {
    _ = @import("tests.zig");
}
