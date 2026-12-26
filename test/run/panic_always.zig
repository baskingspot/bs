//! signal: ABRT
//! stderr-contains: "panic: oh no\n"
//! frames: fail:23:5 baz:17:9 foo:14:8 main:10:8
//! targets: x86_64-linux
// Functions whose first block panics, inlined into `main`, and `main` into
// std's start code: each call keeps its frame, as when only a branch panics
// (panic_inlined.zig).

pub fn main() void {
    foo();
    bar();
}
fn foo() void {
    baz(3);
}
fn baz(x: u32) void {
    fail(x);
}
fn bar() void {
    baz(2);
}
fn fail(_: u32) noreturn {
    @panic("oh no");
}
