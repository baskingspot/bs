const std = @import("std");
const Io = std.Io;

const lib = @import("hello");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var in_buffer: [4096]u8 = undefined;
    var in = Io.File.stdin().reader(io, &in_buffer);
    const words = try lib.countWords(&in.interface);

    var out_buffer: [64]u8 = undefined;
    var out = Io.File.stdout().writer(io, &out_buffer);
    try out.interface.print("{d}\n", .{words});
    try out.interface.flush();
}
