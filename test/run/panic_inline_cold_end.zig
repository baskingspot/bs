//! signal: ABRT
//! stderr-contains: "panic: oh no\n"
//! frames: boom:19:16 step:14:9
//! targets: x86_64-linux
// The code after an inline call ends the program, so it is emitted out of
// line, and the call's end with it: a frame in the call keeps its name.
pub fn main() void {
    var x: u32 = 2;
    _ = &x;
    step(x);
    @import("std").process.exit(1);
}
inline fn step(x: u32) void {
    boom(x);
    if (x == 3) after = x;
}
var after: u32 = 0;
noinline fn boom(x: u32) void {
    @panic(if (x == 2) "oh no" else "no");
}
