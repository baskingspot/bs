// A constant pointer is a symbol and a 32-bit offset, in code and in data.
var x: u8 = 0;
const start: [*]u8 = @ptrCast(&x);
var in_data: *u8 = &start[1 << 31];

pub fn main() void {
    start[(1 << 31) - 1] = 1;
    start[1 << 31] = 2;
    in_data.* = 3;
}

// error
// bs-only: upstream's aarch64 backend links it
// error[unsupported]: bs does not support a constant pointer 2 GiB or more into a variable yet
// 1 error
