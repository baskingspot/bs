//! signal: ABRT
//! link: trace.c
//! stderr-contains: "panic: stack smashing detected\n"
//! A smashed stack in C reaches compiler_rt's stack protector.
extern fn c_smash(s: [*:0]const u8) void;
pub fn main() void {
    c_smash("this string is far too long for eight bytes");
}
