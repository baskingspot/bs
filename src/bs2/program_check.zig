//! In-memory counterpart to program_cases.zig's upstream Debug batch.

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const Allocator = std.mem.Allocator;

const diagnostic = @import("diagnostic");
const ir = @import("ir");
const memory = @import("memory");

const ProgramFamily = @import("ProgramFamily.zig");
const Session = @import("Session.zig");
const tests = @import("tests.zig");

pub const Mismatch = union(enum) {
    compile_error: struct { err: anyerror, reason: ?std.meta.Tag(diagnostic.Reason) },
    trap: anyerror,
    wrong: struct { expected: u8, actual: u64 },
};

// A sweep needs comparable errors for reduction. A replay keeps the original
// Zig error trace so a compiler rejection points straight at its source.
pub fn run(allocator: Allocator, program: ProgramFamily.Program, errors: enum { collect, propagate }) !?Mismatch {
    var s = Session.init(allocator);
    defer s.deinit();
    var next: ?[]const u8 = try s.requestMain("root.zig");
    while (next) |path| {
        const bytes = for (program.files) |file| {
            if (std.mem.eql(u8, file.path, path)) break file.bytes;
        } else return error.MissingInput;
        next = s.supply(bytes) catch |err| {
            if (errors == .propagate or err == error.OutOfMemory) return err;
            return .{ .compile_error = .{ .err = err, .reason = if (s.diagnostic) |d| d.reason else null } };
        };
    }
    var frames: [8]ir.Frame = undefined;
    var scratch: [512]u64 = undefined;
    var cells: [4096]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, s.state.building.entry.?, &mem);
    const actual = graph.execute(&.{}, &frames, &scratch, .{ .blocks = 256 }, &mem) catch |err| switch (err) {
        error.BudgetExceeded, error.DepthExceeded, error.NoSpaceLeft, error.Exhausted, error.OutOfMemory => return err,
        else => return .{ .trap = err },
    };
    if (actual != program.expected) return .{ .wrong = .{ .expected = program.expected, .actual = actual } };
    return null;
}

const Outcome = anyerror!?Mismatch;

// Only the runner schedules work. Each lane owns disjoint masks and gives
// every program a fresh session. Reduce and report in mask order after joining.
fn checkLane(programs: []const ProgramFamily.Program, outcomes: []Outcome, lane: usize, lanes: usize) void {
    var mask = lane;
    while (mask < programs.len) : (mask += lanes) {
        outcomes[mask] = run(std.heap.smp_allocator, programs[mask], .collect);
    }
}

// Every proper subset was already checked, including cases that require
// removing two features together. Prefer fewer features, then a lower mask.
fn reduce(results: []const Outcome, mask: usize) usize {
    var best = mask;
    for (results[0..mask], 0..) |earlier, sub| {
        if (sub & mask != sub or @popCount(sub) >= @popCount(best)) continue;
        if (std.meta.eql(earlier, results[mask])) best = sub;
    }
    return best;
}

pub fn main(init: std.process.Init) !u8 {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    const json = try Io.Dir.cwd().readFileAlloc(init.io, args[1], a, .limited(16 << 20));
    const families = try std.json.parseFromSliceLeaky([]const ProgramFamily, a, json, .{});
    const start = Io.Timestamp.now(init.io, .awake);
    const replay = args.len > 2;
    const lanes = if (replay) 1 else @min(4, std.Thread.getCpuCount() catch 1);
    var total: usize = 0;
    var failed: usize = 0;
    var reduced: usize = 0;
    for (families) |family| {
        const results = try a.alloc(Outcome, family.programs.len);
        if (replay) {
            @memset(results, null);
            for (family.programs, 0..) |program, mask| {
                const name = try a.print("{s}-{d}", .{ family.name, mask });
                if (!std.mem.eql(u8, args[2], name)) continue;
                for (program.files) |file| print("// {s}\n{s}", .{ file.path, file.bytes });
                results[mask] = try run(std.heap.smp_allocator, program, .propagate);
                total += 1;
                break;
            } else continue;
        } else {
            var group: Io.Group = .init;
            for (1..lanes) |lane| group.async(init.io, checkLane, .{ family.programs, results, lane, lanes });
            checkLane(family.programs, results, 0, lanes);
            try group.await(init.io);
            total += family.programs.len;
        }
        const counts = try a.alloc(usize, family.programs.len);
        @memset(counts, 0);
        for (results, 0..) |result, mask| {
            const mismatch = result catch |err| {
                print("{s}-{d}: could not check program: {t}\n", .{ family.name, mask, err });
                return err;
            };
            if (mismatch != null) {
                failed += 1;
                counts[reduce(results, mask)] += 1;
            }
        }
        for (counts, 0..) |count, mask| {
            if (count == 0) continue;
            reduced += 1;
            print("{s}-{d} ({d} case{s}): {any}\n", .{ family.name, mask, count, if (count == 1) "" else "s", (try results[mask]).? });
            if (!replay) for (family.programs[mask].files) |file| print("// {s}\n{s}", .{ file.path, file.bytes });
        }
    }
    if (total == 0) return error.UnknownCase;
    print("{d}/{d} programs matched in {d} µs (bs2 Debug, fresh sessions)\n", .{ total - failed, total, @divTrunc(start.durationTo(Io.Timestamp.now(init.io, .awake)).nanoseconds, std.time.ns_per_us) });
    if (failed != 0) {
        print("{d} mismatch{s} reduced to {d} case{s}; replay with -Dcase=<name>\n", .{ failed, if (failed == 1) "" else "es", reduced, if (reduced == 1) "" else "s" });
        return 1;
    }
    return 0;
}
