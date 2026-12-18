const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const testing = std.testing;

const relocatable = @import("elf_relocatable");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

const Generic = struct {
    right: bool,
    wide: bool = false,
    increment: u8 = 1,
    offset: u8 = 0,
    bias: u8 = 7,
    action: enum { publish, cancel, bad_type } = .publish,

    fn result(r: Generic) u8 {
        const wrapped = (31 + r.increment) % @as(u8, if (r.wide) 64 else 32);
        return wrapped + r.offset + r.bias + @as(u8, if (r.right) 80 else 0);
    }

    // main passes a function value, so recheck it on every changed input.
    // apply depends on type, callback, offset and body. Only op reads bias.
    fn reuse(r: Generic, committed: ?Generic) [3]bool {
        const old = committed orelse return @splat(false);
        const same = r.right == old.right;
        return .{
            std.meta.eql(r, old),
            same and r.wide == old.wide and r.offset == old.offset and r.increment == old.increment,
            same and r.bias == old.bias,
        };
    }
};

test "generic revision model follows imported callbacks across rollback" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    for ([_]bool{ false, true }) |side| {
        const edits = [_]Generic{
            .{ .right = side },
            .{ .right = side, .bias = 11 },
            .{ .right = !side, .bias = 11 },
            .{ .right = !side, .bias = 11, .wide = true },
            .{ .right = !side, .bias = 11, .wide = true, .increment = 3 },
            .{ .right = !side, .bias = 11, .wide = true, .increment = 3, .offset = 5 },
            .{ .right = side, .action = .cancel },
            .{ .right = !side, .bias = 13, .wide = true, .increment = 3, .offset = 5, .action = .bad_type },
            .{ .right = !side, .bias = 13, .wide = true, .increment = 3, .offset = 5 },
            .{ .right = !side, .bias = 13, .wide = true, .increment = 3, .offset = 5 },
            .{ .right = side },
        };
        var s = Session.init(gpa);
        defer s.deinit();
        var worker = std.heap.ArenaAllocator.init(gpa);
        defer worker.deinit();
        var late: ?Session.Job = null;
        var committed: ?Generic = null;
        for (edits, 0..) |r, step| {
            errdefer print("side {}, step {d}: {any}\n", .{ side, step, r });
            const path = if (r.right) "b.zig" else "a.zig";
            var root: [320]u8 = undefined;
            var leaf: [80]u8 = undefined;
            const files = [_]Session.Source{
                .{ .path = "root.zig", .bytes = try std.mem.printSentinel(&root,
                    \\const lib = @import("{s}");
                    \\const T = {s};
                    \\fn apply(comptime U: type, comptime f: fn (u8) u8, x: U, comptime k: u8) u8 {{ return f(x +% {d}) + k; }}
                    \\export fn main() u8 {{ return apply(T, lib.op, 31, {d}); }}
                , .{ path, if (r.wide) "u6" else "u5", r.increment, r.offset }, 0) },
                .{ .path = path, .bytes = try std.mem.printSentinel(&leaf,
                    \\pub fn op(x: u8) {s} {{ return x + {d} + {s}; }}
                , .{ if (r.action == .bad_type) "u16" else "u8", r.bias, if (r.right) "80" else "0" }, 0) },
            };
            if (r.action == .bad_type) {
                try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "main"));
                try testing.expect(s.state == .idle);
                continue;
            }
            try s.beginFiles(&files, "main");
            const reuse = r.reuse(committed);
            const units = if (s.state == .relink) &s.committed.?.units else &s.state.building.units;
            try testing.expectEqual(3, units.count());
            var symbol: []const u8 = "main";
            var reused: usize = 0;
            for (reuse, 0..) |hit, depth| {
                errdefer print("unit {s}\n", .{symbol});
                const unit = units.get(symbol) orelse return error.MissingUnit;
                try testing.expectEqual(hit, unit.state == .done);
                reused += @intFromBool(hit);
                if (depth == 2) {
                    try testing.expectEqualStrings(if (r.right) "b.zig:op" else "a.zig:op", symbol);
                    try testing.expectEqual(0, unit.relocations.len);
                    break;
                }
                try testing.expectEqual(1, unit.relocations.len);
                try testing.expectEqual(.call, unit.relocations[0].kind);
                symbol = unit.relocations[0].target;
            }
            if (r.action == .cancel) {
                late = (try s.next(worker.allocator())).?;
                const partial = (try s.next(worker.allocator())).?;
                try testing.expect(try s.accept(try partial.run()));
                s.cancel();
                continue;
            }
            if (late) |job| {
                const current = (try s.next(worker.allocator())).?;
                try testing.expectEqual(job.ticket.index, current.ticket.index);
                try testing.expect(!try s.accept(try job.run()));
                try testing.expect(try s.accept(try current.run()));
                late = null;
            }
            try s.generate();
            const image = try s.finish();
            defer gpa.free(image);
            try testing.expectEqual(reused, s.committed.?.reused);
            try tests.checkImage(&files, "main", r.result(), image);
            committed = r;
        }
    }
}

const Revision = struct {
    right: bool,
    wide: bool,
    value: u8,
    action: enum { publish, cancel, missing } = .publish,

    // main -> pick -> imported leaf. A redirect changes pick's relocation,
    // but only a different return width changes its instructions.
    fn demand(r: Revision, committed: ?Revision) u3 {
        const old = committed orelse return 0b111;
        if (r.wide != old.wide) return 0b110;
        if (r.right != old.right or r.value != old.value) return 0b100;
        return 0;
    }
};

test "import revision demand survives cancellation, failed links and replacement objects" {
    var heap = std.heap.SafeAllocator.init(std.heap.smp_allocator, .{ .stack_trace_frames = 0 });
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    // Cross both signature directions with delivery before or after link failure.
    for (0..4) |case| {
        const seed = 0xb520 + case;
        var rng: std.Random.DefaultPrng = .init(seed);
        const random = rng.random();
        const side = random.boolean();
        const wide = case % 2 == 0;
        const value: u8 = random.int(u6);
        const edits = [_]Revision{
            .{ .right = side, .wide = wide, .value = value },
            .{ .right = !side, .wide = wide, .value = value },
            .{ .right = !side, .wide = wide, .value = value + 1 },
            .{ .right = !side, .wide = !wide, .value = value, .action = .cancel },
            .{ .right = side, .wide = !wide, .value = value + 2, .action = .missing },
            .{ .right = side, .wide = !wide, .value = value + 2 },
            .{ .right = side, .wide = !wide, .value = value + 2 },
            .{ .right = side, .wide = wide, .value = value + 2 },
        };
        var s = Session.init(gpa);
        defer s.deinit();
        var worker = std.heap.ArenaAllocator.init(gpa);
        defer worker.deinit();
        var late: ?Session.Job = null;
        var committed: ?Revision = null;
        for (edits, 0..) |r, step| {
            errdefer print("seed {x}, step {d}: {any}\n", .{ seed, step, r });
            const path = if (r.right) "b.zig" else "a.zig";
            var root: [192]u8 = undefined;
            var leaf: [64]u8 = undefined;
            const files = [_]Session.Source{
                .{ .path = "root.zig", .bytes = try std.mem.printSentinel(&root,
                    \\const lib = @import("{s}");
                    \\extern fn bias() u32;
                    \\fn pick() u32 {{ return lib.leaf(); }}
                    \\export fn main() u32 {{ return pick() + bias(); }}
                , .{path}, 0) },
                .{ .path = path, .bytes = try std.mem.printSentinel(&leaf, "pub fn leaf() {s} {{ return {d}; }}", .{ if (r.wide) "u16" else "u8", r.value }, 0) },
            };
            try s.beginFiles(&files, "main");
            var jobs: [3]Session.Job = undefined;
            var count: usize = 0;
            var pending = r.demand(committed);
            while (try s.next(worker.allocator())) |job| {
                const name = s.state.building.units.keys()[job.ticket.index];
                const bit: u3 = if (std.mem.eql(u8, name, "main")) 1 else if (std.mem.eql(u8, name, "root.zig:pick")) 2 else blk: {
                    try testing.expectEqualStrings(if (r.right) "b.zig:leaf" else "a.zig:leaf", name);
                    break :blk 4;
                };
                try testing.expect(pending & bit != 0);
                pending &= ~bit;
                jobs[count] = job;
                count += 1;
            }
            try testing.expectEqual(0, pending);
            random.shuffle(Session.Job, jobs[0..count]);
            if (r.action == .cancel) {
                try testing.expect(try s.accept(try jobs[0].run()));
                late = jobs[1];
                s.cancel();
                continue;
            }
            // Deliver while both slots are issued again, so the generation matters.
            if (late != null and (case < 2 or r.action != .missing)) {
                try testing.expect(!try s.accept(try late.?.run()));
                late = null;
            }
            for (jobs[0..count]) |job| try testing.expect(try s.accept(try job.run()));
            var fresh = Session.init(gpa);
            defer fresh.deinit();
            try fresh.beginFiles(&files, "main");
            try fresh.generate();
            if (r.action == .missing) {
                try testing.expectError(error.MissingSymbol, s.finish());
                try testing.expectError(error.MissingSymbol, fresh.finish());
                continue;
            }
            const code = [_]u8{ 0xb8, @intCast(step), 0, 0, 0, 0xc3 };
            const obj = try relocatable.link(gpa, &.{.{ .name = "bias", .code = &code, .calls = &.{}, .file = "bias.s", .line = 1 }}, &.{});
            defer gpa.free(obj);
            const inputs = [_]Session.LinkInput{.{ .name = "bias.o", .bytes = obj }};
            const image = try s.finishWithInputs(&inputs, &.{});
            defer gpa.free(image);
            const clean = try fresh.finishWithInputs(&inputs, &.{});
            defer gpa.free(clean);
            try testing.expectEqualSlices(u8, clean, image);
            try testing.expect(std.mem.find(u8, image, &code) != null);
            try testing.expectEqual(3 - count, s.committed.?.reused);
            committed = r;
        }
    }
}
