const In = struct { k: u8, arr: [2]i64 };
fn parentOfK(kp: *u8) *In {
    return @fieldParentPtr("k", kp);
}
fn parentOfKCast(kp: *u8) *In {
    return @alignCast(@fieldParentPtr("k", kp));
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
pub fn main() void {
    _ = .{ &otherElement, &addsSentinel, &dropsNull };
    var in: In = .{ .k = 1, .arr = .{ 2, 3 } };
    _ = parentOfK(&in.k);
    _ = parentOfKCast(&in.k);
}

// error
// field_parent_align.zig:3:12: error[bad-cast]: @fieldParentPtr increases pointer alignment
//   | return @fieldParentPtr("k", kp);
//   note field_parent_align.zig:3:12: parent pointer type '*field_parent_align.In' has alignment '8'; field 'k' limits it to '1'
//   note field_parent_align.zig:3:12: use @alignCast to assert pointer alignment
//   ref: main field_parent_align.zig:20:18 (+3 std frames)
// field_parent_align.zig:9:12: error[type-mismatch]: pointer element type 'u32' cannot coerce into element type 'i64'
//   | return @alignCast(p);
//   note field_parent_align.zig:9:12: use @ptrCast to cast pointer element type
//   ref: main field_parent_align.zig:18:13 (+3 std frames)
// field_parent_align.zig:12:12: error[bad-cast]: destination pointer requires '0' sentinel
//   | return @alignCast(p);
//   note field_parent_align.zig:12:12: use @ptrCast to cast pointer sentinel
//   ref: main field_parent_align.zig:18:28 (+3 std frames)
// field_parent_align.zig:15:12: error[bad-cast]: '?*align(1) u16' could have null values which are illegal in type '*u16'
//   | return @alignCast(p);
//   note field_parent_align.zig:15:12: use @ptrCast to assert the pointer is not null
//   ref: main field_parent_align.zig:18:43 (+3 std frames)
// 4 errors
