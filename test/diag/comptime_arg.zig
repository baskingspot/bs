// A runtime-known argument to a comptime parameter is the error, not what
// the types that use the parameter then lack.
fn returns(comptime n: usize) [n]u8 {
    return @splat(1);
}
fn takes(comptime n: usize, array: *[n]u8) void {
    _ = array;
}
extern var len: usize;
extern var bytes: [4]u8;
pub fn main() void {
    _ = if (bytes[0] == 1) returns(len);
    takes(len, &bytes);
}

// error
// comptime_arg.zig:12:36: error[comptime-required]: unable to resolve comptime value
//   | _ = if (bytes[0] == 1) returns(len);
//   note comptime_arg.zig:12:36: argument to comptime parameter must be comptime-known
//   note comptime_arg.zig:3:12: parameter declared comptime here
// 1 error
