//! signal: ABRT
//! stderr-contains: "panic: index out of bounds: index 6, len 3\n"
//! stderr-contains: "panic_inlined.zig:22:13: 0x"
//! stderr-contains: " in leaf ("
//! stderr-contains: "panic_inlined.zig:25:16: 0x"
//! stderr-contains: " in middle ("
//! stderr-contains: "panic_inlined.zig:31:17: 0x"
//! stderr-contains: " in top ("
//! stderr-contains: "panic_inlined.zig:36:35: 0x"
//! stderr-contains: " in main ("
//! stderr-contains: " in _start ("
//! frames: leaf:22:13 middle:25:16 top:31:17 main:36:35
//! targets: x86_64-linux
// A panic in functions the backend inlines into `main` (`leaf`, `upper`,
// `top`), through Sema's inline call of `middle`: the stack trace has the
// frames of the uninlined calls, as upstream's, which `zig build test`
// also compares with bs's trace of the program built without inlining.
// Upstream folds `middle` into `upper`'s frame, which keeps `upper`'s
// call's line under `middle`'s name.
const std = @import("std");
fn leaf(s: []const u8, i: usize) u8 {
    return s[i];
}
inline fn middle(s: []const u8, i: usize) u8 {
    return leaf(s, i) +% 1;
}
fn upper(s: []const u8, i: usize) u8 {
    return middle(s, i + 1);
}
fn top(s: []const u8, i: usize) u8 {
    return upper(s, i) | 1;
}
pub fn main() void {
    var i: usize = 5;
    _ = &i;
    std.debug.print("{d}\n", .{top("abc", i)});
}
