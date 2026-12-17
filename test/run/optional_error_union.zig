//! exit: 0
//! A completed operation's error belongs inside the optional, distinct
//! from both a timeout and an error of the enclosing function.
const std = @import("std");
const Result = error{Failed}!u8;
const Race = union(enum) { done: Result, expired };

noinline fn within(race: Race) !?Result {
    return switch (race) {
        .done => |r| r,
        .expired => null,
    };
}

pub fn main() !void {
    try std.testing.expectError(error.Failed, (try within(.{ .done = error.Failed })).?);
    try std.testing.expectEqual(@as(u8, 42), try (try within(.{ .done = 42 })).?);
    try std.testing.expect(try within(.expired) == null);
}
