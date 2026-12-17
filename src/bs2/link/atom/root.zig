//! Borrowed machine code and references. The producer keeps all slices alive
//! until linking completes. The linker patches the image, never these bytes.

const std = @import("std");
const testing = std.testing;

pub const Rel32 = struct {
    target: []const u8,
    /// First byte of the displacement, relative to the start of the atom.
    offset: usize,
};

pub const Atom = struct {
    name: []const u8,
    code: []const u8,
    calls: []const Rel32,
    file: []const u8,
    line: u32,

    pub fn validate(a: Atom) !void {
        if (a.line == 0 or a.code.len == 0 or a.name.len == 0 or
            std.mem.findScalar(u8, a.name, 0) != null) return error.InvalidAtom;
        var end: usize = 0;
        for (a.calls) |call| {
            if (call.offset < end or call.offset > a.code.len or a.code.len - call.offset < 4) return error.InvalidCall;
            end = call.offset + 4;
        }
    }
};

test "ordered displacement fields fit without overlap" {
    const offsets = [_]usize{ 0, 1, 3, 4, 5, 6, 7, 8, std.math.maxInt(usize) };
    for (offsets) |i| for (offsets) |j| {
        const a: Atom = .{ .name = "f", .code = &@as([10]u8, @splat(0)), .file = "a.zig", .line = 1, .calls = &.{
            .{ .offset = i, .target = "g" }, .{ .offset = j, .target = "f" },
        } };
        if (i <= 2 and j >= i + 4 and j <= 6) try a.validate() else try testing.expectError(error.InvalidCall, a.validate());
    };
}
