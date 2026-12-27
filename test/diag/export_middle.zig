// A pointer past the start of a global, or into a type without a defined
// layout, has no symbol to export.
const Plain = struct { a: u32 };
const Fixed = extern struct { a: u32, b: u32 };
var plain: Plain = .{ .a = 1 };
var fixed: Fixed = .{ .a = 1, .b = 2 };
var list = [_]u32{ 1, 2 };

comptime {
    @export(&plain.a, .{ .name = "plain_a" });
}
comptime {
    @export(&fixed.b, .{ .name = "fixed_b" });
}
comptime {
    @export(&list[1], .{ .name = "list_1" });
}

pub fn main() void {}

// error
// export_middle.zig:10:13: error[bad-export]: TODO: export pointer in middle of value
//   | @export(&plain.a, .{ .name = "plain_a" });
// export_middle.zig:13:13: error[bad-export]: TODO: export pointer in middle of value
//   | @export(&fixed.b, .{ .name = "fixed_b" });
// export_middle.zig:16:13: error[bad-export]: TODO: export pointer in middle of value
//   | @export(&list[1], .{ .name = "list_1" });
// 3 errors
