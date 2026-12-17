//! Verification throughput, including parsing and linking but excluding
//! source generation, process startup and comparison with the clean image.

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const Session = @import("Session.zig");

fn source(gpa: Allocator, count: usize, leaf: u8, alt: bool, split: bool) ![]const Session.Source {
    var out = Io.Writer.Allocating.init(gpa);
    defer out.deinit();
    const w = &out.writer;
    try w.print("const Config = struct {{ {s} }};\n", .{if (alt) "pub const alt: u8 = 42;" else ""});
    const body = try gpa.printSentinel("fn leaf() u8 {{ return {d}; }}\n", .{leaf}, 0);
    try w.writeAll(if (split) "const lib = @import(\"lib.zig\");\n" else body);
    for (0..count) |i| {
        try w.print("export fn caller{d}() u8 {{ return if (@hasDecl(Config, \"alt\")) Config.alt else {s}leaf(); }}\n", .{ i, if (split) "lib." else "" });
    }
    const files = try gpa.alloc(Session.Source, if (split) 2 else 1);
    files[0] = .{ .path = "root.zig", .bytes = try out.toOwnedSliceSentinel(0) };
    if (split) files[1] = .{ .path = "lib.zig", .bytes = try gpa.printSentinel("pub {s}", .{body}, 0) };
    return files;
}

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.smp_allocator;
    const clock = Io.Clock.awake;
    print("files exports     fresh unchanged      leaf    lookup  retained KiB   (median µs, Debug)\n", .{});
    for ([_]bool{ false, true }) |split| {
        for ([_]usize{ 256, 1024, 4096 }) |count| {
            var arena = std.heap.ArenaAllocator.init(gpa);
            defer arena.deinit();
            const a = arena.allocator();
            const inputs = [_][]const Session.Source{ try source(a, count, 7, false, split), try source(a, count, 9, false, split), try source(a, count, 9, true, split) };
            var images: [inputs.len][]const u8 = undefined;
            var retained: usize = 0;
            var times: [4][7]u64 = undefined;
            for (0..times[0].len) |run| {
                var s = Session.init(gpa);
                defer s.deinit();
                for ([_]usize{ 0, 0, 1, 2 }, 0..) |index, scenario| {
                    const start = Io.Timestamp.now(init.io, clock);
                    const image = try s.compileFiles(inputs[index], "caller0");
                    defer gpa.free(image);
                    times[scenario][run] = @intCast(start.durationTo(Io.Timestamp.now(init.io, clock)).nanoseconds);
                    if (run == 0 and scenario != 1) {
                        var meter = testing.FailingAllocator.init(gpa, .{});
                        var fresh = Session.init(meter.allocator());
                        defer fresh.deinit();
                        const clean = try fresh.compileFiles(inputs[index], "caller0");
                        defer meter.allocator().free(clean);
                        if (scenario == 0) retained = meter.allocated_bytes - meter.freed_bytes - clean.len;
                        images[index] = try a.dupe(u8, clean);
                    }
                    if (!std.mem.eql(u8, images[index], image)) return error.ImageMismatch;
                    const expected = [_]usize{ 0, count + 1, count, 0 };
                    if (s.committed.?.reused != expected[scenario]) return error.WrongReuse;
                    const parsed = [_]usize{ inputs[index].len, 0, 1, 1 };
                    if (s.committed.?.files.parsed != parsed[scenario]) return error.WrongParseCount;
                }
            }
            print("{d:5} {d:7}", .{ inputs[0].len, count });
            for (&times) |*samples| {
                std.mem.sort(u64, samples, {}, std.sort.asc(u64));
                print(" {d:9}", .{samples[samples.len / 2] / 1000});
            }
            print(" {d:13}\n", .{retained / 1024});
        }
    }
}
