//! exit: 42
//! link: c_alias.c
//! C writes through pointers that Zig passed on and reads again.
extern fn relay(*i16, *const i16, *const i16, u8, u8, u8, *const i16) i16;
export fn update(p: *i16, _: u8, _: u8, _: u8, _: u8, _: u8, q: *const i16) i16 {
    p.* += 5;
    return q.*;
}
fn borrow() u8 {
    var x: i16 = -7;
    const old = x;
    const seen = relay(&x, &old, &old, 3, 4, 5, &x);
    return @intCast(2 * seen + x);
}
extern fn check_scaled() u16;
extern fn scale(*u16, u16) void;
export fn update_scaled(p: *u16) void { scale(p, 3); p.* += 6; }

pub fn main() u8 {
    return if (check_scaled() == 42) borrow() else 1;
}
