// `.{ .a = x }` without a result type is a struct, not a tuple, although
// both have fields known by their order.
pub fn main() void {}
var x: u8 = 3;
export fn missing_field() void {
    var s = .{ .a = x, .b = x };
    s = .{ .a = x };
}
export fn missing_fields_of_type() void {
    const s = .{ .a = x, .b = x };
    _ = &@TypeOf(s){};
}
export fn missing_tuple_field() void {
    var s = .{ x, x };
    s = .{ .@"0" = 1 };
}
export fn array_init() void {
    var s = .{ .a = x, .b = x };
    s = .{ x, x };
}
export fn array_init_through_pointer() void {
    const s = .{ .a = x, .b = x };
    const p: *const @TypeOf(s) = &.{ x, x };
    _ = p;
}
export fn array_init_known() void {
    const s = .{ .a = 1, .b = 2 };
    const p: *const @TypeOf(s) = &.{ 1, 2 };
    _ = p;
}
export fn to_vector() void {
    const s = .{ .a = x, .b = x };
    const v: @Vector(2, u8) = s;
    _ = v;
}
export fn to_other_literal() void {
    const s = .{ .a = x };
    const t = .{ .a = x };
    const p: *const @TypeOf(s) = &t;
    _ = p;
}
export fn destructure() void {
    const s = .{ .a = x, .b = x };
    const a, const b = s;
    _ = .{ a, b };
}

// error
// anon_struct.zig:7:10: error[bad-init]: missing struct field: b
//   | s = .{ .a = x };
// anon_struct.zig:11:20: error[bad-init]: missing struct field: a
//   | _ = &@TypeOf(s){};
//   note anon_struct.zig:11:20: missing struct field: b
// anon_struct.zig:15:10: error[bad-init]: missing tuple field with index 1
//   | s = .{ .@"0" = 1 };
// anon_struct.zig:19:12: error[bad-init]: type 'anon_struct.array_init__struct_5' does not support array initialization syntax
//   | s = .{ x, x };
// anon_struct.zig:23:36: error[bad-init]: type 'anon_struct.array_init_through_pointer__struct_4' does not support array initialization syntax
//   | const p: *const @TypeOf(s) = &.{ x, x };
// anon_struct.zig:28:36: error[bad-init]: type 'anon_struct.array_init_known__struct_3' does not support array initialization syntax
//   | const p: *const @TypeOf(s) = &.{ 1, 2 };
// anon_struct.zig:33:31: error[type-mismatch]: expected type '@Vector(2, u8)', found 'anon_struct.to_vector__struct_4'
//   | const v: @Vector(2, u8) = s;
// anon_struct.zig:39:34: error[type-mismatch]: expected type '*const anon_struct.to_other_literal__struct_3', found '*const anon_struct.to_other_literal__struct_8'
//   | const p: *const @TypeOf(s) = &t;
//   note anon_struct.zig:39:34: pointer type child 'anon_struct.to_other_literal__struct_8' cannot cast into pointer type child 'anon_struct.to_other_literal__struct_3'
// anon_struct.zig:44:24: error[bad-destructure]: type 'anon_struct.destructure__struct_4' cannot be destructured
//   | const a, const b = s;
// 9 errors
