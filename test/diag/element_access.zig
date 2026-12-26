// Members and elements that arrays, slices and tuples do not have, reported
// at the name or index with the type that was accessed.
fn two() struct { u8, u16 } {
    return .{ 1, 2 };
}
export fn outsideValue() void {
    _ = two()[5];
}
export fn outsideKnown() void {
    const t = .{ 1, 2 };
    _ = t[5];
}
export fn outsideStore() void {
    var t: struct { u8, u16 } = .{ 1, 2 };
    t[7] = 1;
}
export fn emptyTuple() void {
    const t = .{};
    _ = &t[0];
}
export fn outsideName() void {
    const t = .{ 1, 2 };
    _ = t.@"2";
}
export fn lenElement() void {
    const t = .{ 1, 2 };
    _ = t.len[1];
}
export fn anonStruct() void {
    const s = .{ .a = 1 };
    _ = s[0];
}
export fn anonStructPtr() void {
    const s = &.{ .a = 1 };
    _ = s[0];
}
export fn anonStructLoop() void {
    const s = .{ .a = 1 };
    for (s) |x| _ = x;
}
export fn indexType() void {
    const a: [2]u8 = .{ 1, 2 };
    _ = a["a"];
}
export fn arrayMember() void {
    const a = "abc".*;
    _ = a.foo;
}
export fn arrayPtrMember(a: *[2]u8) void {
    _ = &a.foo;
}
export fn sliceMember() void {
    const s: []const u8 = "abc";
    _ = s.foo;
}
export fn slicePtrMember() void {
    const s: []const u8 = "abc";
    const p = &s;
    _ = p.foo;
}
export fn intMember() void {
    const x: usize = .foo;
    _ = x;
}
pub fn main() void {}

// error
// element_access.zig:7:15: error[out-of-bounds]: index '5' out of bounds of tuple 'struct { u8, u16 }'
//   | _ = two()[5];
// element_access.zig:11:11: error[out-of-bounds]: index 5 outside tuple of length 2
//   | _ = t[5];
// element_access.zig:15:7: error[out-of-bounds]: index '7' out of bounds of tuple 'struct { u8, u16 }'
//   | t[7] = 1;
// element_access.zig:19:11: error[out-of-bounds]: indexing into empty tuple is not allowed
//   | _ = &t[0];
// element_access.zig:23:11: error[out-of-bounds]: index '2' out of bounds of tuple 'struct { comptime comptime_int = 1, comptime comptime_int = 2 }'
//   | _ = t.@"2";
// element_access.zig:27:14: error[bad-access]: type 'usize' does not support indexing
//   | _ = t.len[1];
//   note element_access.zig:27:14: operand must be an array, slice, tuple, or vector
// element_access.zig:31:10: error[bad-access]: type 'element_access.anonStruct__struct_2' does not support indexing
//   | _ = s[0];
//   note element_access.zig:31:10: operand must be an array, slice, tuple, or vector
// element_access.zig:35:10: error[bad-access]: type '*const element_access.anonStructPtr__struct_2' does not support indexing
//   | _ = s[0];
//   note element_access.zig:35:10: operand must be an array, slice, tuple, or vector
// element_access.zig:39:10: error[bad-access]: type 'element_access.anonStructLoop__struct_2' is not indexable and not a range
//   | for (s) |x| _ = x;
//   note element_access.zig:39:10: for loop operand must be a range, array, slice, tuple, or vector
// element_access.zig:43:11: error[type-mismatch]: expected type 'usize', found '*const [1:0]u8'
//   | _ = a["a"];
// element_access.zig:47:11: error[no-member]: no member named 'foo' in '[3:0]u8'
//   | _ = a.foo;
// element_access.zig:50:12: error[no-member]: no member named 'foo' in '*[2]u8'
//   | _ = &a.foo;
// element_access.zig:54:11: error[no-member]: no member named 'foo' in '[]const u8'
//   | _ = s.foo;
// element_access.zig:59:11: error[no-member]: no member named 'foo' in '*const []const u8'
//   | _ = p.foo;
// element_access.zig:62:23: error[no-member]: type 'usize' has no members
//   | const x: usize = .foo;
// 15 errors
