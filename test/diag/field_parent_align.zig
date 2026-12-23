const In = struct { k: u8, arr: [2]i64 };
fn parentOfK(kp: *u8) *In {
    return @fieldParentPtr("k", kp);
}
fn parentOfKCast(kp: *u8) *In {
    return @alignCast(@fieldParentPtr("k", kp));
}
fn otherField(p: *u16) *Pair {
    return @alignCast(@fieldParentPtr("b", @as(*i16, @ptrCast(p))));
}
fn dropsVolatile(p: *volatile u16) *Pair {
    return @alignCast(@fieldParentPtr("b", p));
}
fn otherElement(p: *align(1) u32) *i64 {
    return @alignCast(p);
}
fn addsSentinel(p: [*]align(1) u16) [*:0]u16 {
    return @alignCast(p);
}
fn dropsNull(p: ?*align(1) u16) *u16 {
    return @alignCast(p);
}
const Pair = struct { a: u32, b: u16 };
pub fn main() void {
    _ = .{ &otherField, &dropsVolatile, &otherElement, &addsSentinel, &dropsNull };
    var in: In = .{ .k = 1, .arr = .{ 2, 3 } };
    _ = parentOfK(&in.k);
    _ = parentOfKCast(&in.k);
}

// error
// field_parent_align.zig:3:12: error[bad-cast]: @fieldParentPtr increases pointer alignment
//   | return @fieldParentPtr("k", kp);
//   note field_parent_align.zig:3:12: parent pointer type '*field_parent_align.In' has alignment '8'; field 'k' limits it to '1'
//   note field_parent_align.zig:3:12: use @alignCast to assert pointer alignment
//   ref: main field_parent_align.zig:27:18 (+3 std frames)
// field_parent_align.zig:9:23: error[type-mismatch]: pointer element type 'i16' cannot coerce into element type 'u16'
//   | return @alignCast(@fieldParentPtr("b", @as(*i16, @ptrCast(p))));
//   note field_parent_align.zig:9:23: unsigned 16-bit int cannot represent all possible signed 16-bit values
//   note field_parent_align.zig:9:23: use @ptrCast to cast pointer element type
//   ref: main field_parent_align.zig:25:13 (+3 std frames)
// field_parent_align.zig:12:23: error[bad-cast]: @fieldParentPtr discards volatile qualifier
//   | return @alignCast(@fieldParentPtr("b", p));
//   note field_parent_align.zig:12:23: use @volatileCast to discard volatile qualifier
//   ref: main field_parent_align.zig:25:26 (+3 std frames)
// field_parent_align.zig:15:12: error[type-mismatch]: pointer element type 'u32' cannot coerce into element type 'i64'
//   | return @alignCast(p);
//   note field_parent_align.zig:15:12: use @ptrCast to cast pointer element type
//   ref: main field_parent_align.zig:25:42 (+3 std frames)
// field_parent_align.zig:18:12: error[bad-cast]: destination pointer requires '0' sentinel
//   | return @alignCast(p);
//   note field_parent_align.zig:18:12: use @ptrCast to cast pointer sentinel
//   ref: main field_parent_align.zig:25:57 (+3 std frames)
// field_parent_align.zig:21:12: error[bad-cast]: '?*align(1) u16' could have null values which are illegal in type '*u16'
//   | return @alignCast(p);
//   note field_parent_align.zig:21:12: use @ptrCast to assert the pointer is not null
//   ref: main field_parent_align.zig:25:72 (+3 std frames)
// 6 errors
