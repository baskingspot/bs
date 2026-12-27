//! exit: 0
//! libc: true
//! targets: x86_64-linux aarch64-linux
//! stdout: "true true\n"
//! `std.posix.tcgetattr` with glibc, which writes 16 bytes more than std's
//! termios holds (`Sema.isStdTermios`).
const std = @import("std");

extern "c" fn posix_openpt(flags: c_int) c_int;

pub fn main(init: std.process.Init) !void {
    const fd = posix_openpt(2);
    if (fd < 0) return error.NoTerminal;
    const term = try std.posix.tcgetattr(fd);
    var kernel: std.os.linux.termios = undefined;
    if (std.os.linux.tcgetattr(fd, &kernel) != 0) return error.NoTerminal;
    var buf: [64]u8 = undefined;
    var out = std.Io.File.stdout().writer(init.io, &buf);
    try out.interface.print("{} {}\n", .{ std.meta.eql(term.lflag, kernel.lflag), std.mem.eql(u8, &term.cc, &kernel.cc) });
    try out.interface.flush();
}
