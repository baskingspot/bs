//! Public compiler_rt names retained by the build and requested by externs.

const std = @import("std");

// Each larger object includes all the entry points of the smaller ones.
pub const Runtime = enum {
    none,
    scalar,
    wide,
    unary,

    pub fn includes(self: Runtime, required: Runtime) bool {
        return @backingInt(self) >= @backingInt(required);
    }
};

pub const Entry = struct { []const u8, Runtime };

pub fn symbols(comptime Unary: type) []const Entry {
    return comptime blk: {
        var entries: []const Entry = &.{};
        for (std.enums.values(Unary)) |op| {
            const name = @tagName(op);
            // Only scalar transcendentals already need libcalls for builtins.
            const scalar: Runtime = if (op.libcall(.qword) != null) .scalar else .unary;
            entries = entries ++ .{
                .{ name, scalar },
                .{ name ++ "f", scalar },
                .{ "__" ++ name ++ "h", .unary },
                .{ "__" ++ name ++ "x", .unary },
                .{ name ++ "f128", .unary },
            };
        }
        break :blk entries ++ .{
            .{ "fma", .scalar }, .{ "fmaf", .scalar }, .{ "fmod", .scalar }, .{ "fmodf", .scalar },
        };
    };
}
