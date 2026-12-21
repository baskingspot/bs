//! Append the linked image's cache digest to the installed Linux compiler.
//! The ELF loader ignores the trailer. Treat installed images as immutable.

const std = @import("std");
const Cache = std.Build.Cache;
const Io = std.Io;

const magic = "bs2-compiler-v1:";

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const io = init.io;
    const input = try Io.Dir.cwd().openFile(io, args[1], .{});
    defer input.close(io);
    const output = try Io.Dir.cwd().createFile(io, args[2], .{ .permissions = .executable_file });
    defer output.close(io);
    try stamp(io, input, output);
}

fn stamp(io: Io, input: Io.File, output: Io.File) !void {
    var hash = Cache.hasher_init;
    var buffer: [64 * 1024]u8 = undefined;
    while (true) {
        const n = input.readStreaming(io, &.{&buffer}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        hash.update(buffer[0..n]);
        try output.writeStreamingAll(io, buffer[0..n]);
    }
    var digest: Cache.BinDigest = undefined;
    hash.final(&digest);
    try output.writeStreamingAll(io, magic ++ digest);
}

pub fn read(io: Io, image: Io.File) !?Cache.BinDigest {
    var tail: [magic.len + @sizeOf(Cache.BinDigest)]u8 = undefined;
    const len = try image.length(io);
    if (len < tail.len or try image.readPositionalAll(io, &tail, len - tail.len) != tail.len) return null;
    if (!std.mem.startsWith(u8, &tail, magic)) return null;
    return tail[magic.len..].*;
}

test "the stamp identifies the entire original image across buffer boundaries" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var bytes: [64 * 1024 + 1]u8 = @splat(0);
    bytes[0] = 1;
    bytes[bytes.len - 1] = 2;
    try tmp.dir.writeFile(io, .{ .sub_path = "linked", .data = &bytes });
    const input = try tmp.dir.openFile(io, "linked", .{});
    defer input.close(io);
    const output = try tmp.dir.createFile(io, "installed", .{ .read = true });
    defer output.close(io);
    try std.testing.expect(try read(io, input) == null);
    try stamp(io, input, output);
    var hash = Cache.hasher_init;
    hash.update(&bytes);
    var expected: Cache.BinDigest = undefined;
    hash.final(&expected);
    try std.testing.expectEqual(expected, (try read(io, output)).?);
    try output.writeStreamingAll(io, "x");
    try std.testing.expect(try read(io, output) == null);
}
