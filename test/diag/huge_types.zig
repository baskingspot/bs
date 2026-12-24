//! Types larger than a stack frame or the address space, whose sizes must
//! not overflow in the compiler.
const huge = 1 << 63;
const S = struct { a: [huge]u8, b: [huge]u8, c: u32 };
const U = union(enum) { a: [huge][2]u8, b: u32 };
fn variable() usize {
    var x: [huge][4]u8 = undefined;
    return @intFromPtr(&x);
}
fn inferred(p: *[1 << 40]u8) usize {
    var x = p.*;
    return @intFromPtr(&x);
}
fn concatenated(p: *[1 << 31]u8) usize {
    return @intFromPtr(&(p.* ++ p.*));
}
fn field(s: *S) *u32 {
    return &s.c;
}
fn payload(u: *U) usize {
    return @sizeOf(@TypeOf(u.*));
}
fn accepted(p: *[huge][4]u8, i: usize) usize {
    const n: usize = @sizeOf(?[huge][4]u8) | @sizeOf(anyerror![huge][4]u8) | @bitSizeOf([huge]u32) | @sizeOf(struct { [huge]u16, u8 });
    return n - p[i][1] % n;
}
pub fn main() void {
    _ = variable();
    _ = .{ &inferred, &concatenated, &field, &payload, &accepted };
}

// error
// huge_types.zig:4:11: error[bad-container]: struct layout requires size 18446744073709551612, this compiler implementation supports up to 4294967295
//   | const S = struct { a: [huge]u8, b: [huge]u8, c: u32 };
//   ref: field huge_types.zig:18:14 <- main huge_types.zig:29:39 (+3 std frames)
// huge_types.zig:5:11: error[bad-container]: union layout requires size 18446744073709551612, this compiler implementation supports up to 4294967295
//   | const U = union(enum) { a: [huge][2]u8, b: u32 };
//   ref: payload huge_types.zig:21:29 <- main huge_types.zig:29:47 (+3 std frames)
// huge_types.zig:7:5: error[bad-type]: type '[9223372036854775808][4]u8' too big to fit into stack frame
//   | var x: [huge][4]u8 = undefined;
//   ref: main huge_types.zig:28:17 (+3 std frames)
// huge_types.zig:11:5: error[bad-type]: type '[1099511627776]u8' too big to fit into stack frame
//   | var x = p.*;
//   ref: main huge_types.zig:29:13 (+3 std frames)
// huge_types.zig:15:30: error[bad-type]: type '[4294967296]u8' too big to fit into stack frame
//   | return @intFromPtr(&(p.* ++ p.*));
//   ref: main huge_types.zig:29:24 (+3 std frames)
// 5 errors
