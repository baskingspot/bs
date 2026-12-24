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
pub fn main() void {
    recursive(3) catch {};
    compares(3) catch {};
}

// error
// own_error_set.zig:5:34: error[dependency-loop]: function 'own_error_set.recursive' uses its own inferred error set here
//   | recursive(n - 1) catch |err| switch (err) {
//   ref: main own_error_set.zig:16:14 (+3 std frames)
// 1 error
