//! exit: 42
//! link: c_variadic.c
//! Variadic calls both ways, and AL at a call with no vector arguments.
extern fn observe(c_int, ...) c_int;
export fn va_sum(n: c_int, ...) c_int {
    var ap = @cVaStart();
    defer @cVaEnd(&ap);
    var i: usize = 0;
    var total: c_int = 0;
    while (i < n) : (i += 1) total += @cVaArg(&ap, c_int);
    return total + @cVaArg(&ap, *c_int).*;
}
pub fn main() u8 {
    var x: c_int = 11;
    return @intCast(observe(7, @as(c_int, -3), @as(c_int, 2), @as(c_int, 4), @as(c_int, 8), @as(c_int, 16), &x, @as(c_int, 32)));
}
