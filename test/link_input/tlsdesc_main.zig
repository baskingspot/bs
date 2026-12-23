//! exit: 0
//! link: tlsdesc.c
//! stderr: "main: 507 9 5 9 true\nset: 2121 31 21 31 true\nthread: 507 9 5 9 true\nafter: 2121 31 21 31 true\n"
//! Thread-locals of a C object compiled with -mtls-dialect=gnu2, read and
//! written from Zig and C, on two threads (test/link_input/tlsdesc.c).
const std = @import("std");

export threadlocal var z_tls: c_int = 9;
extern threadlocal var desc_tls: c_int;
extern fn desc_get() c_int;
extern fn desc_set(c_int) void;
extern fn c_get_z() c_int;
extern fn c_set_z(c_int) void;
extern fn c_addr() *c_int;

fn show(tag: []const u8) void {
    std.debug.print("{s}: {d} {d} {d} {d} {}\n", .{ tag, desc_get(), c_get_z(), desc_tls, z_tls, c_addr() == &desc_tls });
}

pub fn main() !void {
    show("main");
    desc_set(20);
    c_set_z(30);
    desc_tls += 1;
    z_tls += 1;
    show("set");
    const t = try std.Thread.spawn(.{}, show, .{"thread"});
    t.join();
    show("after");
}
