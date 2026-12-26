//! exit: 0
//! link: tls_gcc.s tlsdesc_gcc.s
//! stderr: "main: 712 312 507 9\nset: 1713 313 2021 1\nthread: 712 312 507 9\n"
//! Thread-locals through GCC's sequences, on two threads.
const std = @import("std");
extern threadlocal var gcc_gd: c_int;
export threadlocal var gcc_z_tls: c_int = 9;
extern fn gcc_tls() c_int;
extern fn gcc_tls_noplt() c_int;
extern fn gcc_desc_get() c_int;
extern fn gcc_desc_set(c_int) void;
extern fn gcc_get_z() c_int;
extern fn gcc_set_z(c_int) void;

fn show(tag: []const u8) void {
    std.debug.print("{s}: {d} {d} {d} {d}\n", .{ tag, gcc_tls(), gcc_tls_noplt(), gcc_desc_get(), gcc_get_z() });
}

pub fn main() !void {
    show("main");
    gcc_gd = 17;
    gcc_desc_set(20);
    gcc_set_z(1);
    show("set");
    const t = try std.Thread.spawn(.{}, show, .{"thread"});
    t.join();
}
