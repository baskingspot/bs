// A coercion of an arithmetic operand fails at that operand, as upstream,
// and so do a comparison's and a tuple's index.
fn lhs(y: u64) u64 {
    return (1 << 70) + y;
}
fn rhs(y: u8) u8 {
    return y + 3 * 100;
}
fn tag(e: enum { a, bee }) bool {
    return e == .be;
}
fn element(t: struct { u8, u8 }) u8 {
    return t[2];
}
pub fn main() void {
    _ = lhs(1);
    _ = rhs(1);
    _ = tag(.a);
    _ = element(.{ 1, 2 });
    _ = .{ 1, 2 }[3];
}

// error
// arith_operand.zig:4:12: error[lossy-conversion]: type 'u64' cannot represent integer value '1180591620717411303424'
//   | return (1 << 70) + y;
//   note arith_operand.zig:4:12: 'u64' holds 0 to 18446744073709551615; the smallest integer type that holds 1180591620717411303424 is u71; @truncate keeps its low 64 bits
//   ref: main arith_operand.zig:16:12 (+3 std frames)
// arith_operand.zig:7:18: error[lossy-conversion]: type 'u8' cannot represent integer value '300'
//   | return y + 3 * 100;
//   note arith_operand.zig:7:18: 'u8' holds 0 to 255; the smallest integer type that holds 300 is u9; @truncate keeps its low 8 bits
//   ref: main arith_operand.zig:17:12 (+3 std frames)
// arith_operand.zig:10:18: error[no-field]: no field named 'be' in enum 'arith_operand.tag__enum_1'
//   | return e == .be;
//   note arith_operand.zig:9:11: enum declared here: fn tag(e: enum { a, bee }) bool {
//   candidates: a, bee
//   fix? arith_operand.zig:10:18-10:20: "bee"
//   ref: main arith_operand.zig:18:12 (+3 std frames)
// arith_operand.zig:13:14: error[out-of-bounds]: index '2' out of bounds of tuple 'struct { u8, u8 }'
//   | return t[2];
//   ref: main arith_operand.zig:19:16 (+3 std frames)
// arith_operand.zig:20:19: error[out-of-bounds]: index 3 outside tuple of length 2
//   | _ = .{ 1, 2 }[3];
// 5 errors
