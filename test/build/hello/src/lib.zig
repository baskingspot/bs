//! Without std's panic, which takes a Debug bs 2 s in a -fPIC library.
pub const panic = @import("std").debug.no_panic;

export fn hello_answer() u32 {
    return 42;
}
