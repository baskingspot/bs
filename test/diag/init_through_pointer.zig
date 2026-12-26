//! `.{ ... }` where the result is a pointer or another type without fields
//! or elements: nothing may be written through the pointer it would become.
const S = struct { a: u8 };
const Holder = struct { p: *S };
fn returned(x: u8) *S {
    return .{ .a = x };
}
fn variable(x: u8) void {
    var p: *S = .{ .a = x };
    _ = &p;
}
fn optional(p: *?*S) void {
    p.* = .{ .a = 1 };
}
fn nested(x: u8) Holder {
    return .{ .p = .{ .a = x } };
}
fn slice(x: usize) []u8 {
    return .{ .len = x };
}
fn scalar(p: *f32, x: f32) void {
    p.* = .{ .a = x };
}
fn arrayPointer(p: **[2]u8, x: u8) void {
    p.* = .{ x, x };
}
fn sliceElements(p: *[]const u8, x: u8) void {
    p.* = .{ x, x };
}
fn reduce(v: @Vector(2, u8)) u8 {
    return @reduce(u8, v);
}
fn accepted(p: *?S, q: **S, r: *anyerror![2]u8, t: **struct { u8, u8 }, x: u8) void {
    p.* = .{ .a = x };
    q.*.* = .{ .a = x };
    r.* = .{ x, x };
    t.*.* = .{ x, x };
    const zero: *u0 = undefined;
    zero.* = 0;
}
/// A C pointer points to one value, not to an array of them.
fn cPointer(x: u8) [*c]const u8 {
    return &.{ x, x };
}
pub fn main() void {
    _ = .{ &returned, &variable, &optional, &nested, &slice, &scalar, &arrayPointer, &sliceElements, &reduce, &accepted, &cPointer };
}

// error
// init_through_pointer.zig:6:20: error[bad-init]: type '*init_through_pointer.S' does not support struct initialization syntax
//   | return .{ .a = x };
//   ref: main init_through_pointer.zig:46:13 (+3 std frames)
// init_through_pointer.zig:9:25: error[bad-init]: type '*init_through_pointer.S' does not support struct initialization syntax
//   | var p: *S = .{ .a = x };
//   ref: main init_through_pointer.zig:46:24 (+3 std frames)
// init_through_pointer.zig:13:19: error[bad-init]: type '*init_through_pointer.S' does not support struct initialization syntax
//   | p.* = .{ .a = 1 };
//   ref: main init_through_pointer.zig:46:35 (+3 std frames)
// init_through_pointer.zig:16:28: error[bad-init]: type '*init_through_pointer.S' does not support struct initialization syntax
//   | return .{ .p = .{ .a = x } };
//   ref: main init_through_pointer.zig:46:46 (+3 std frames)
// init_through_pointer.zig:19:22: error[bad-init]: type '[]u8' does not support struct initialization syntax
//   | return .{ .len = x };
//   ref: main init_through_pointer.zig:46:55 (+3 std frames)
// init_through_pointer.zig:22:19: error[bad-init]: type 'f32' does not support struct initialization syntax
//   | p.* = .{ .a = x };
//   ref: main init_through_pointer.zig:46:63 (+3 std frames)
// init_through_pointer.zig:25:14: error[bad-init]: type '*[2]u8' does not support array initialization syntax
//   | p.* = .{ x, x };
//   ref: main init_through_pointer.zig:46:72 (+3 std frames)
// init_through_pointer.zig:28:14: error[bad-init]: type '[]const u8' does not support array initialization syntax
//   | p.* = .{ x, x };
//   note init_through_pointer.zig:28:14: inferred array length is specified with an underscore: '[_]u8'
//   ref: main init_through_pointer.zig:46:87 (+3 std frames)
// init_through_pointer.zig:31:20: error[type-mismatch]: expected type 'lang.ReduceOp', found 'type'
//   | return @reduce(u8, v);
//   note std/lang.zig:44:22: enum declared here: pub const ReduceOp = enum {
//   ref: main init_through_pointer.zig:46:103 (+3 std frames)
// init_through_pointer.zig:43:14: error[bad-init]: type 'u8' does not support array initialization syntax
//   | return &.{ x, x };
//   ref: main init_through_pointer.zig:46:123 (+3 std frames)
// 10 errors
