//! Verification throughput, including parsing and linking but excluding
//! source generation, process startup and comparison with the clean image.

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const Allocator = std.mem.Allocator;

const Session = @import("Session.zig");

fn source(gpa: Allocator, count: usize, leaf: u8, alt: bool) ![:0]u8 {
    var out = Io.Writer.Allocating.init(gpa);
    defer out.deinit();
    const w = &out.writer;
    try w.print("const Config = struct {{ {s} }};\nfn leaf() u8 {{ return {d}; }}\n", .{ if (alt) "pub const alt: u8 = 42;" else "", leaf });
    for (0..count) |i| {
        try w.print("export fn caller{d}() u8 {{ return if (@hasDecl(Config, \"alt\")) Config.alt else leaf(); }}\n", .{i});
    }
    return out.toOwnedSliceSentinel(0);
}

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.smp_allocator;
    const clock = Io.Clock.awake;
    print("exports   fresh   unchanged   leaf   lookup   (median µs, Debug)\n", .{});
    for ([_]usize{ 256, 1024, 4096 }) |count| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const inputs = [_][:0]const u8{ try source(a, count, 7, false), try source(a, count, 9, false), try source(a, count, 9, true) };
        var images: [inputs.len][]const u8 = undefined;
        var times: [4][7]u64 = undefined;
        for (0..times[0].len) |run| {
            var s = Session.init(gpa);
            defer s.deinit();
            for ([_]usize{ 0, 0, 1, 2 }, 0..) |index, scenario| {
                const start = Io.Timestamp.now(init.io, clock);
                const image = try s.compile(inputs[index], "caller0");
                defer gpa.free(image);
                times[scenario][run] = @intCast(start.durationTo(Io.Timestamp.now(init.io, clock)).nanoseconds);
                if (run == 0 and scenario != 1) {
                    var fresh = Session.init(a);
                    defer fresh.deinit();
                    images[index] = try fresh.compile(inputs[index], "caller0");
                }
                if (!std.mem.eql(u8, images[index], image)) return error.ImageMismatch;
                const expected = [_]usize{ 0, count + 1, count, 0 };
                if (s.committed.?.reused != expected[scenario]) return error.WrongReuse;
            }
        }
        print("{d:7}", .{count});
        for (&times) |*samples| {
            std.mem.sort(u64, samples, {}, std.sort.asc(u64));
            print(" {d:9}", .{samples[samples.len / 2] / 1000});
        }
        print("\n", .{});
    }
}
