// A function whose error set is inferred cannot ask for its names before its
// body is analyzed: the switch would miss `error.Late`.
fn recursive(n: u8) !void {
    if (n == 0) return error.Early;
    recursive(n - 1) catch |err| switch (err) {
        error.Early => {},
    };
    if (n == 5) return error.Late;
}
// A comparison needs no names.
fn compares(n: u8) !void {
    if (n == 0) return error.Early;
    compares(n - 1) catch |err| if (err == error.Early) return;
}
// Joining it with another error set does.
fn joins(n: u8) !u8 {
    const x = if (n > 1) joins(n - 1) else error.Early;
    return x;
}
// An inline call names the body's missing return as a run-time one does.
inline fn falls(n: u8) u8 {
    if (n == 1) return 1;
}
export fn callsJoins() u8 {
    return joins(3) catch 0;
}
export fn callsFalls() u8 {
    return falls(3);
}
pub fn main() void {
    recursive(3) catch {};
    compares(3) catch {};
}

// error
// own_error_set.zig:5:34: error[dependency-loop]: function 'own_error_set.recursive' uses its own inferred error set here
//   | recursive(n - 1) catch |err| switch (err) {
//   ref: main own_error_set.zig:31:14 (+3 std frames)
// own_error_set.zig:17:15: error[dependency-loop]: function 'own_error_set.joins' uses its own inferred error set here
//   | const x = if (n > 1) joins(n - 1) else error.Early;
//   ref: callsJoins own_error_set.zig:25:17
// own_error_set.zig:21:24: error[bad-return]: function with non-void return type 'u8' implicitly returns
//   | inline fn falls(n: u8) u8 {
//   note own_error_set.zig:23:1: control flow reaches end of body here
//   call: own_error_set.zig:28:17 inline
// 3 errors
