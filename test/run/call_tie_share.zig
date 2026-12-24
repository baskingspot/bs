//! exit: 0
//! stderr: "101 102 102 5 6\n"
//! A call through a callee computed just before it (an extern's address,
//! a loaded function pointer) whose result is stored to a variable read
//! by its argument: the callee is not computed in the variable's
//! register, which still holds the argument. Nor is a value computed there
//! that is stored after another store to the variable.
const std = @import("std");
export fn addOne(x: i32) callconv(.c) i32 {
    return x + 1;
}
var fp: *const fn (i32) callconv(.c) i32 = &addOne;
noinline fn f(x: i32) i32 {
    return x + 100;
}
noinline fn viaExtern() i32 {
    const add = @extern(*const fn (i32) callconv(.c) i32, .{ .name = "addOne" });
    var x: i32 = 0;
    x = f(x);
    x = add(x);
    return x;
}
noinline fn viaPointer() i32 {
    var x: i32 = 1;
    x = f(x);
    x = fp(x);
    return x;
}
noinline fn twice() i32 {
    var x: i32 = 0;
    x = f(x);
    x = fp(x);
    x = fp(x);
    return x;
}
noinline fn restore(n: u32) u32 {
    var x = n;
    const old = x;
    x = 9;
    x = old;
    return x;
}
noinline fn restoreNext(n: u32) u32 {
    var x = n;
    const next = x +% 1;
    x = 9;
    x = next;
    return x;
}
pub fn main() void {
    std.debug.print("{d} {d} {d} {d} {d}\n", .{ viaExtern(), viaPointer(), twice(), restore(5), restoreNext(5) });
}
