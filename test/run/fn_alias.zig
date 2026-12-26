//! exit: 0
//! The address of a constant that holds a function is the function's, at
//! comptime and at run time (sysdeck's tests compare them to see which
//! function a target takes).
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

fn plain(x: u8) u8 {
    return x;
}
fn fails(x: u8) !u8 {
    return if (x == 9) error.Nine else x;
}
fn generic(x: anytype) @TypeOf(x) {
    return x;
}
export fn exported(x: u8) u8 {
    return x;
}
const names = struct {
    extern fn exported(x: u8) u8;
};
const S = struct {
    fn method(_: S) void {}
    const alias = method;
};

const plain_alias = if (@sizeOf(usize) == 8) plain else exported;
const alias_of_alias = plain_alias;
const typed: fn (u8) u8 = plain;
const fails_alias = fails;
const generic_alias = generic;
const extern_alias = names.exported;

fn main() callconv(.c) noreturn {
    comptime {
        if (&plain_alias != &plain or &alias_of_alias != &plain or &typed != &plain) unreachable;
        if (&fails_alias != &fails or &generic_alias != &generic or &S.alias != &S.method) unreachable;
        if (&extern_alias != &names.exported) unreachable;
    }
    var p = &plain_alias;
    _ = &p;
    if (p != &plain or p(3) != 3) rt.exit(1);
    var f = &fails_alias;
    _ = &f;
    if (f != &fails or (f(9) catch 0) != 0) rt.exit(2);
    var e = &extern_alias;
    _ = &e;
    if (e != &names.exported or e(5) != 5) rt.exit(3);
    rt.exit(0);
}
