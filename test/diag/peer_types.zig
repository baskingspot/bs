//! Peers that upstream refuses though one coerces to the other, next to
//! accepted neighbours.
fn anyopaquePeer(b: bool, p: *anyopaque, q: *u8) void {
    const y = if (b) p else q;
    _ = y;
}
fn anyopaqueCompare(p: ?*anyopaque, q: [*]u8) bool {
    return p == q;
}
fn onePeer(b: bool, p: *[1]u8, q: *u8) void {
    const y = if (b) p else q;
    _ = y;
}
fn optionalWidth(x: u64, y: ?u8) bool {
    return x == y;
}
fn optionalKnown(x: u64) bool {
    return x == @as(?u8, 64);
}
fn optionalLiteral(x: ?u8) bool {
    return x == 300;
}
fn arrayAndCPtr(b: bool, p: *[2]u8, q: [*c]u8) void {
    const y = if (b) p else q;
    _ = y;
}
fn arrayLengths(p: *const [2]u8, q: *const [3]u8) bool {
    return p == q;
}
fn order(p: [*]u8, q: *[2]u8) bool {
    return p < q;
}
fn accepted(b: bool, p: *anyopaque, q: *const anyopaque, a: *[2]u8, m: [*]const u8, c: [*c]u8, x: u8, y: ?u64) bool {
    const u = if (b) p else q;
    _ = u;
    const v = if (b) a else m;
    _ = v;
    const w = if (b) m else c;
    _ = w;
    return x == y or y == 300 or y == @as(?u64, 3) or y == null;
}
comptime {
    _ = &anyopaquePeer;
    _ = &anyopaqueCompare;
    _ = &onePeer;
    _ = &optionalWidth;
    _ = &optionalKnown;
    _ = &optionalLiteral;
    _ = &arrayAndCPtr;
    _ = &arrayLengths;
    _ = &order;
    _ = &accepted;
}
pub fn main() void {}

// error
// peer_types.zig:4:15: error[type-mismatch]: incompatible types: '*anyopaque' and '*u8'
//   | const y = if (b) p else q;
//   note peer_types.zig:4:22: type '*anyopaque' here
//   note peer_types.zig:4:29: type '*u8' here
//   ref: comptime peer_types.zig:43:10
// peer_types.zig:8:14: error[type-mismatch]: incompatible types: '?*anyopaque' and '[*]u8'
//   | return p == q;
//   note peer_types.zig:8:12: type '?*anyopaque' here
//   note peer_types.zig:8:17: type '[*]u8' here
//   ref: comptime peer_types.zig:44:10
// peer_types.zig:11:15: error[type-mismatch]: incompatible types: '*[1]u8' and '*u8'
//   | const y = if (b) p else q;
//   note peer_types.zig:11:22: type '*[1]u8' here
//   note peer_types.zig:11:29: type '*u8' here
//   ref: comptime peer_types.zig:45:10
// peer_types.zig:15:17: error[type-mismatch]: expected type '?u64', found '?u8'
//   | return x == y;
//   note peer_types.zig:15:17: optional type child 'u8' cannot cast into optional type child 'u64'
//   ref: comptime peer_types.zig:46:10
// peer_types.zig:18:17: error[type-mismatch]: expected type '?u64', found '?u8'
//   | return x == @as(?u8, 64);
//   note peer_types.zig:18:17: optional type child 'u8' cannot cast into optional type child 'u64'
//   ref: comptime peer_types.zig:47:10
// peer_types.zig:21:17: error[type-mismatch]: expected type '?u8', found 'comptime_int'
//   | return x == 300;
//   note peer_types.zig:21:17: type 'u8' cannot represent value '300'
//   ref: comptime peer_types.zig:48:10
// peer_types.zig:24:15: error[type-mismatch]: incompatible types: '*[2]u8' and '[*c]u8'
//   | const y = if (b) p else q;
//   note peer_types.zig:24:22: type '*[2]u8' here
//   note peer_types.zig:24:29: type '[*c]u8' here
//   ref: comptime peer_types.zig:49:10
// peer_types.zig:28:14: error[bad-operands]: operator == not allowed for type '[]const u8'
//   | return p == q;
//   ref: comptime peer_types.zig:50:10
// peer_types.zig:31:14: error[bad-operands]: operator < not allowed for type '[*]u8'
//   | return p < q;
//   ref: comptime peer_types.zig:51:10
// 9 errors
