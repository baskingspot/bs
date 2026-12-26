extern "c" fn getpid() c_int;

pub fn main() void {
    _ = getpid();
}

// error
// libc_dependency.zig:1:8: error[undefined-symbol]: dependency on libc must be explicitly specified in the build command
//   | extern "c" fn getpid() c_int;
//   ref: main libc_dependency.zig:4:9 (+3 std frames)
// 1 error
