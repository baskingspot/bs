//! Builtins whose operand upstream refuses, reported at the operand.
fn disjoint(e: error{A}) error{B} {
    return @errorCast(e);
}
fn emptySource(e: error{}) anyerror {
    return @errorCast(e);
}
fn emptyTarget(e: anyerror) error{} {
    return @errorCast(e);
}
fn intoUnion(e: error{A}) error{B}!u8 {
    return @errorCast(e);
}
fn safety() void {
    @setRuntimeSafety(1);
}
fn select(v: @Vector(4, u8)) @Vector(4, u8) {
    return @select(u8, true, v, v);
}
fn shuffle(v: @Vector(4, u8)) @Vector(2, u8) {
    return @shuffle(u8, v, undefined, .{ 0, 4 });
}
fn squareRoot(x: i32) i32 {
    return @sqrt(x);
}
fn swap(x: u7) u7 {
    return @byteSwap(x);
}
fn distance() usize {
    const bytes = "abc";
    const first: [*]const u8 = bytes;
    const last: [*]const u8 = bytes[2..];
    if (last - first != 2) unreachable;
    return first - last;
}
// Two error unions share their payload even when no error is common.
fn accepted(e: error{ A, B }, u: error{A}!u8) error{B}!u8 {
    if (e == error.B) return @as(error{B}, @errorCast(e));
    return @errorCast(u);
}
pub fn main() void {
    _ = .{ &disjoint, &emptySource, &emptyTarget, &intoUnion, &safety, &select, &shuffle, &squareRoot, &swap, &distance };
    _ = &accepted;
}

// error
// refused_operands.zig:3:12: error[bad-cast]: error sets 'error{A}' and 'error{B}' have no common errors
//   | return @errorCast(e);
//   ref: main refused_operands.zig:42:13 (+3 std frames)
// refused_operands.zig:6:12: error[bad-cast]: error sets 'error{}' and 'anyerror' have no common errors
//   | return @errorCast(e);
//   ref: main refused_operands.zig:42:24 (+3 std frames)
// refused_operands.zig:9:12: error[bad-cast]: error sets 'anyerror' and 'error{}' have no common errors
//   | return @errorCast(e);
//   ref: main refused_operands.zig:42:38 (+3 std frames)
// refused_operands.zig:12:12: error[bad-cast]: error sets 'error{A}' and 'error{B}' have no common errors
//   | return @errorCast(e);
//   ref: main refused_operands.zig:42:52 (+3 std frames)
// refused_operands.zig:15:23: error[type-mismatch]: expected type 'bool', found 'comptime_int'
//   | @setRuntimeSafety(1);
//   ref: main refused_operands.zig:42:64 (+3 std frames)
// refused_operands.zig:18:24: error[operand-type]: expected vector or array, found 'bool'
//   | return @select(u8, true, v, v);
//   ref: main refused_operands.zig:42:73 (+3 std frames)
// refused_operands.zig:21:40: error[operand-type]: expected vector or array, found 'struct { comptime comptime_int = 0, comptime comptime_int = 4 }'
//   | return @shuffle(u8, v, undefined, .{ 0, 4 });
//   ref: main refused_operands.zig:42:82 (+3 std frames)
// refused_operands.zig:24:18: error[operand-type]: expected vector of floats or float type, found 'i32'
//   | return @sqrt(x);
//   ref: main refused_operands.zig:42:92 (+3 std frames)
// refused_operands.zig:27:22: error[bad-operands]: @byteSwap requires the number of bits to be evenly divisible by 8, but u7 has 7 bits
//   | return @byteSwap(x);
//   ref: main refused_operands.zig:42:105 (+3 std frames)
// refused_operands.zig:34:18: error[integer-overflow]: operation results in overflow
//   | return first - last;
//   ref: main refused_operands.zig:42:112 (+3 std frames)
// 10 errors
