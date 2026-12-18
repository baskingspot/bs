//! Build C input for `zig translate-c`. Zig 0.17.1 has no @cImport
//! builtins; the operations here describe already resolved directives.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Request = struct {
    header: []const u8,
    target: []const u8,
    /// Validated preprocessor, cache and server arguments in command-line order.
    options: []const []const u8,

    /// The caller owns the vector. Strings borrow zig and the parsed command.
    pub fn plan(r: Request, gpa: Allocator, zig: []const u8) ![]const []const u8 {
        return std.mem.concat(gpa, []const u8, &.{
            &.{ zig, "translate-c", "-target", r.target, "-O", "Debug" },
            r.options,
            &.{r.header},
        });
    }
};

pub const Operation = union(enum) {
    include: []const u8,
    define: struct {
        name: []const u8,
        /// null is a void definition. An empty string still adds a space.
        value: ?[]const u8,
    },
    undef: []const u8,
};

/// Copy operands verbatim in execution order. Inputs need only live for
/// this call. The caller frees the result with gpa. Use a bounded allocator
/// to cap storage; exhaustion frees all partial output.
pub fn buildSource(gpa: Allocator, operations: []const Operation) Allocator.Error![]u8 {
    var source: std.ArrayList(u8) = .empty;
    errdefer source.deinit(gpa);
    for (operations) |op| switch (op) {
        .include => |header| try source.print(gpa, "#include <{s}>\n", .{header}),
        .define => |def| if (def.value) |value|
            try source.print(gpa, "#define {s} {s}\n", .{ def.name, value })
        else
            try source.print(gpa, "#define {s}\n", .{def.name}),
        .undef => |name| try source.print(gpa, "#undef {s}\n", .{name}),
    };
    return source.toOwnedSlice(gpa);
}

const testing = std.testing;

fn checkSource(gpa: Allocator) !void {
    const source = try buildSource(gpa, &.{
        .{ .define = .{ .name = "FLAG", .value = null } },
        .{ .define = .{ .name = "EMPTY", .value = "" } },
        .{ .define = .{ .name = "N", .value = "(2 + 3)" } },
        .{ .include = "probe.h" },
        .{ .undef = "FLAG" },
        .{ .undef = "N" },
        .{ .define = .{ .name = "N", .value = "17" } },
        .{ .include = "probe.h" },
    });
    defer gpa.free(source);
    // Exact cimport.h bytes from Zig 0.16.0, the last release with @cImport.
    try testing.expectEqualStrings("#define FLAG\n#define EMPTY \n#define N (2 + 3)\n" ++
        "#include <probe.h>\n#undef FLAG\n#undef N\n#define N 17\n#include <probe.h>\n", source);
}

test "repeated includes see definitions in order, with no partial output on failure" {
    try testing.checkAllAllocationFailures(testing.allocator, checkSource, .{});
}

test "no operations need no storage" {
    const source = try buildSource(testing.failing_allocator, &.{});
    defer testing.failing_allocator.free(source);
    try testing.expectEqualStrings("", source);
}
