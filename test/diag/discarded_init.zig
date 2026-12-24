// The initializer of a value nobody reads is checked, and the untagged and
// self-referential types that crashed the analysis are errors.
const S = struct { a: u8 = 0 };
const X = extern union { a: u8, b: u8 };
const P = packed struct(@TypeOf(@as(P, undefined).a)) { a: u8 };
fn missingElement() void {
    _ = [2]u8{1};
}
fn optionalStruct() void {
    _ = ?S{};
}
fn concat() void {
    _ = .{ .a = 1 } ++ .{2};
}
fn call() void {
    @call(.auto, concat, .{ .a = 1 });
}
fn switchExtern(x: X) void {
    switch (x) {
        .a => {},
        else => {},
    }
}
fn compareExtern(x: X) bool {
    return x == .a;
}
fn selfBacked() void {
    _ = @as(P, undefined);
}
comptime {
    @export(@as(*const u32, undefined), .{ .name = "u" });
}
comptime {
    @export(&S{}, .{ .name = "s" });
}
pub fn main() void {
    _ = .{ &missingElement, &optionalStruct, &concat, &call, &switchExtern, &compareExtern, &selfBacked };
}

// error
// discarded_init.zig:5:50: error[dependency-loop]: type 'discarded_init.P' depends on itself here
//   | const P = packed struct(@TypeOf(@as(P, undefined).a)) { a: u8 };
//   ref: selfBacked discarded_init.zig:28:16 <- main discarded_init.zig:37:94 (+3 std frames)
// discarded_init.zig:7:14: error[bad-init]: expected 2 array elements; found 1
//   | _ = [2]u8{1};
//   ref: main discarded_init.zig:37:13 (+3 std frames)
// discarded_init.zig:10:11: error[bad-init]: type '?discarded_init.S' does not support array initialization syntax
//   | _ = ?S{};
//   ref: main discarded_init.zig:37:30 (+3 std frames)
// discarded_init.zig:13:10: error[bad-access]: expected indexable; found 'discarded_init.concat__struct_2'
//   | _ = .{ .a = 1 } ++ .{2};
//   ref: main discarded_init.zig:37:47 (+3 std frames)
// discarded_init.zig:16:27: error[operand-type]: expected a tuple, found 'discarded_init.call__struct_5'
//   | @call(.auto, concat, .{ .a = 1 });
//   ref: main discarded_init.zig:37:56 (+3 std frames)
// discarded_init.zig:19:13: error[bad-switch]: switch on union with no attached enum
//   | switch (x) {
//   note discarded_init.zig:4:18: consider 'union(enum)' here
//   ref: main discarded_init.zig:37:63 (+3 std frames)
// discarded_init.zig:25:12: error[bad-operands]: comparison of union and enum literal is only valid for tagged union types
//   | return x == .a;
//   note discarded_init.zig:4:18: union 'discarded_init.X' is not a tagged union
//   ref: main discarded_init.zig:37:78 (+3 std frames)
// discarded_init.zig:31:13: error[undefined-value]: use of undefined value here causes illegal behavior
//   | @export(@as(*const u32, undefined), .{ .name = "u" });
// discarded_init.zig:34:5: error[bad-export]: unable to export type 'discarded_init.S'
//   | @export(&S{}, .{ .name = "s" });
//   note discarded_init.zig:34:5: struct with automatic layout has no guaranteed in-memory representation
//   note discarded_init.zig:3:11: struct declared here: const S = struct { a: u8 = 0 };
// 9 errors
