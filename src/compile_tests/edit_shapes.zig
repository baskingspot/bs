//! Random edits of one program that uses much of the language, against
//! builds of the same sources without the cache. edit_shapes.txt has the
//! program: files of slots, each with alternative texts of its
//! declarations. An edit takes another alternative, changes a number, moves
//! a slot, deletes or renames a file, changes the options, loses a part of
//! the cache, has a build that is killed or meets a full disk first, or goes
//! back to an earlier state. Many states do not compile,
//! and then the errors must be the same.
//!
//! edit_model.zig says what a build may analyze again; here only what it
//! gives counts, so a shape costs its text and no model.

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const linux = std.os.linux;
const testing = std.testing;

const symbols = @import("edit_model.zig").symbols;
const buildWith = @import("failed_builds.zig").buildWith;
const Faults = @import("Faults.zig");
const Project = @import("Project.zig");

const Slot = struct { file: u8, alternatives: []const []const u8 };

/// Whether a number starts at `line[k]`, not in a name or a string's start.
fn startsNumber(line: []const u8, k: usize) bool {
    return std.ascii.isDigit(line[k]) and (k == 0 or !std.ascii.isAlphanumeric(line[k - 1]) and line[k - 1] != '_' and line[k - 1] != '"');
}

/// How many of the first alternative's numbers an edit can change.
fn numbers(slot: *const Slot) usize {
    const text = slot.alternatives[0];
    var n: usize = 0;
    for (0..text.len) |k| n += @intFromBool(startsNumber(text, k));
    return @min(n, max_number);
}

/// Whether to say what differs: not while a failure is reduced.
var quiet = false;

fn say(comptime fmt: []const u8, args: anytype) void {
    if (!quiet) print(fmt, args);
}

const Shapes = struct {
    files: []const []const u8,
    slots: []const Slot,
    /// See `Generator.nth`.
    n_edits: usize,

    fn parse(arena: Allocator) !Shapes {
        var files: std.ArrayList([]const u8) = .empty;
        var slots: std.ArrayList(Slot) = .empty;
        var parts = std.mem.splitSequence(u8, @embedFile("edit_shapes.txt"), "=== ");
        _ = parts.next();
        while (parts.next()) |part| {
            const name, const body = std.mem.cutScalar(u8, part, '\n').?;
            var texts = std.mem.splitSequence(u8, body, "@@\n");
            _ = texts.next();
            while (texts.next()) |text| {
                var alternatives: std.ArrayList([]const u8) = .empty;
                var it = std.mem.splitSequence(u8, text, "|\n");
                while (it.next()) |a| try alternatives.append(arena, a);
                try slots.append(arena, .{ .file = @intCast(files.items.len), .alternatives = alternatives.items });
            }
            try files.append(arena, name);
        }
        var n_edits: usize = 0;
        for (slots.items) |slot| n_edits += slot.alternatives.len - 1 + numbers(&slot);
        return .{ .files = files.items, .slots = slots.items, .n_edits = n_edits };
    }
};

const max_slots = 224;
const max_number = 3;
const max_files = 17;

/// Command lines.
const variants = [_]Project.Options{
    .{},
    .{ .flags = &.{"-fsingle-threaded"} },
    .{ .cpu = "x86_64_v2" },
    .{ .target = "aarch64-linux" },
    .{ .command = .@"test" },
    .{ .command = .build_obj },
};

// ast-grep-ignore: public-struct-field-default -- record: an edit sets what it is about
const State = struct {
    /// Of each slot.
    alternative: [max_slots]u8 = @splat(0),
    /// Which number of its text is another, from 1.
    number: [max_slots]u8 = @splat(0),
    /// Blank lines before it.
    blank: [max_slots]u8 = @splat(0),
    /// A slot whose place in the file another takes, and that one's.
    swapped: [2]u8 = @splat(0),
    deleted: ?u8 = null,
    /// A file that has another name.
    renamed: ?u8 = null,
    variant: u8 = 0,
    eager: bool = false,
    /// Which cache directory: another has an older build, or none and then
    /// a donor.
    local: u8 = 0,
    schedule: u8 = 0,
    /// What of the cache went before the build.
    evicted: u8 = 0,
    /// A build before this one, and which change to the disk ends or fails
    /// it.
    interrupted: ?struct { kind: Faults.Kind, at: u8 } = null,
};

const locals = [_][]const u8{ "local", "other", "third" };

/// `BS_SCHED_FUZZ`: when workers generate code, and the order of analysis.
const schedules = [_]?[]const u8{ null, "late", "1", "sema:1", "sema:2" };

/// What the cache's maintenance may delete at any time.
const evictions = [_][]const []const u8{
    &.{},
    &.{"global/bs/zir"},
    &.{"global/bs/store"},
    &.{"global/bs/store/donors"},
    &.{ "local/bs/c", "other/bs/c" },
    &.{"global"},
};

/// What a reduced failure does without: slots, and lines of alternatives.
const Dropped = std.AutoHashMapUnmanaged([3]u32, void);

fn renderFile(shapes: *const Shapes, s: *const State, dropped: *const Dropped, file: usize, w: *Io.Writer) !void {
    for (0..shapes.slots.len) |place| {
        const i = if (place == s.swapped[0]) s.swapped[1] else if (place == s.swapped[1]) s.swapped[0] else place;
        const slot = &shapes.slots[i];
        if (slot.file != file) continue;
        try w.splatByteAll('\n', s.blank[i]);
        const a = s.alternative[i];
        var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, slot.alternatives[a], "\n"), '\n');
        var n: u32 = 0;
        var left = s.number[i];
        while (lines.next()) |line| : (n += 1) {
            const drop = dropped.contains(.{ @intCast(i), a, n });
            for (line, 0..) |c, k| {
                const number = startsNumber(line, k);
                if (number) left -|= 1;
                const other = number and left == 0 and s.number[i] != 0;
                if (other) left = 255;
                if (!drop) try w.writeByte(if (!other) c else if (c == '9') '1' else c + 1);
            }
            if (!drop) try w.writeByte('\n');
        }
    }
}

const Generator = struct {
    r: std.Random,
    shapes: *const Shapes,

    /// Takes any alternatives of the slots that print what others give.
    fn probes(g: *Generator, s: *State) void {
        for (g.shapes.slots, s.alternative[0..g.shapes.slots.len]) |*slot, *alternative| {
            if (std.mem.find(u8, slot.alternatives[0], "    p(\"") != null) alternative.* = g.r.uintLessThan(u8, @intCast(slot.alternatives.len));
        }
    }

    /// The `n`th single edit of the program: each other alternative of a slot,
    /// then each of the first numbers in one. They repeat.
    fn nth(g: *const Generator, s: *State, n: u64) void {
        var left = n % g.shapes.n_edits;
        for (g.shapes.slots, s.alternative[0..g.shapes.slots.len], s.number[0..g.shapes.slots.len]) |*slot, *alternative, *number| {
            const others = slot.alternatives.len - 1;
            if (left < others) {
                alternative.* = @intCast(left + 1);
                return;
            }
            left -= others;
            if (left < numbers(slot)) {
                number.* = @intCast(left + 1);
                return;
            }
            left -= numbers(slot);
        }
        unreachable;
    }

    fn edit(g: *Generator, s: *State, earlier: []const State) void {
        const i = g.r.uintLessThan(usize, g.shapes.slots.len);
        switch (g.r.uintLessThan(u8, 30)) {
            0...11 => s.alternative[i] = g.r.uintLessThan(u8, @intCast(g.shapes.slots[i].alternatives.len)),
            12, 13, 14 => s.number[i] = g.r.uintAtMost(u8, max_number),
            15 => s.blank[i] = g.r.uintLessThan(u8, 3),
            16 => {
                const j = g.r.uintLessThan(usize, g.shapes.slots.len);
                s.swapped = if (g.shapes.slots[i].file == g.shapes.slots[j].file) .{ @intCast(i), @intCast(j) } else @splat(0);
            },
            17 => s.deleted = if (s.deleted == null) 1 + g.r.uintLessThan(u8, @intCast(g.shapes.files.len - 1)) else null,
            18 => s.variant = g.r.uintLessThan(u8, variants.len),
            20 => s.renamed = if (s.renamed == null) 1 + g.r.uintLessThan(u8, @intCast(g.shapes.files.len - 1)) else null,
            21 => s.schedule = g.r.uintLessThan(u8, schedules.len),
            22 => s.evicted = 1 + g.r.uintLessThan(u8, evictions.len - 1),
            23, 24 => s.interrupted = .{ .kind = if (g.r.boolean()) .kill else .fail, .at = g.r.uintLessThan(u8, 40) },
            19 => if (g.r.boolean()) {
                s.eager = !s.eager;
            } else {
                s.local = g.r.uintLessThan(u8, locals.len);
            },
            else => {
                const from = &earlier[g.r.uintLessThan(usize, earlier.len)];
                if (g.r.boolean()) s.* = from.* else s.alternative[i] = from.alternative[i];
            },
        }
    }
};

const Outcome = union(enum) {
    errors: []const u8,
    /// Of the output.
    image: []const u8,
};

fn build(p: *Project, options: Project.Options) !Outcome {
    if (try p.build("main.zig", options)) |errors| return .{ .errors = errors };
    return .{ .image = try p.read(options.output) };
}

/// Next build in a sequence: returns whether it compiled.
fn step(p: *Project, shapes: *const Shapes, dropped: *const Dropped, s: *const State, files: [][]const u8, compare: bool) !bool {
    const arena = p.arena;
    for (files, shapes.files, 0..) |*old, name, i| {
        // Its first line is its name.
        var text: []const u8 = "";
        if (s.deleted != @as(u8, @intCast(i))) {
            var w: Io.Writer.Allocating = .init(arena);
            try w.writer.print("{s}{s}\n", .{ if (s.renamed == @as(u8, @intCast(i))) "new_" else "", name });
            try renderFile(shapes, s, dropped, i, &w.writer);
            text = w.written();
            if (s.renamed) |f| {
                const import = try arena.print("(\"{s}\")", .{shapes.files[f]});
                text = try std.mem.replaceOwned(u8, arena, text, import, try arena.print("(\"new_{s}\")", .{shapes.files[f]}));
            }
        }
        if (std.mem.eql(u8, old.*, text)) continue;
        const before = std.mem.cutScalar(u8, old.*, '\n');
        const after = std.mem.cutScalar(u8, text, '\n');
        old.* = text;
        if (before) |b| if (after == null or !std.mem.eql(u8, b[0], after.?[0])) try p.delete(b[0]);
        if (after) |a| try p.write(a[0], a[1]);
    }
    for (evictions[s.evicted]) |path| try p.delete(path);
    var options = variants[s.variant];
    options.verify = false;
    options.eager = s.eager;
    options.local = locals[s.local];
    options.schedule = schedules[s.schedule];
    if (s.interrupted) |i| _ = try buildWith(p, "main.zig", options, .init(i.kind, i.at));
    const got = try build(p, options);
    if (!compare) return got == .image;
    options.output = "clean";
    options.schedule = null;
    p.errors = "";
    p.full("main.zig", options) catch |err| if (err != error.CompileErrors) return err;
    const want: Outcome = if (p.errors.len != 0) .{ .errors = p.errors } else .{ .image = try p.read("clean") };
    if (std.meta.activeTag(got) != std.meta.activeTag(want)) return error.OtherOutcome;
    if (got == .errors) {
        if (std.mem.eql(u8, try withoutTraces(arena, got.errors), try withoutTraces(arena, want.errors))) return false;
        say("edit build:\n{s}clean build:\n{s}", .{ got.errors, want.errors });
        return error.OtherErrors;
    }
    if (std.mem.eql(u8, got.image, want.image)) return true;
    var names: [2]std.StringHashMapUnmanaged(void) = .{ .empty, .empty };
    for (&names, [_]Outcome{ got, want }) |*set, o| {
        var all: std.StringHashMapUnmanaged(void) = .empty;
        try symbols(arena, o.image, &all);
        var it = all.keyIterator();
        // The table of error names keeps those of earlier builds, whose
        // codes stay taken.
        while (it.next()) |name| if (!std.mem.startsWith(u8, name.*, "__anon_")) try set.put(arena, try canonical(arena, name.*), {});
    }
    for (&names, [_]usize{ 1, 0 }, [_][]const u8{ "only the edit build", "only the clean build" }) |*set, other, who| {
        var it = set.keyIterator();
        while (it.next()) |name| if (!names[other].contains(name.*)) {
            say("{s} has {s}\n", .{ who, name.* });
            return error.OtherSymbols;
        };
    }
    if (s.variant == 3 or s.variant == 5) return true;
    var ran: [2]std.process.RunResult = undefined;
    for (&ran, [_][]const u8{ "out", "clean" }) |*r, name| r.* = try std.process.run(arena, p.threaded.io(), .{ .argv = &.{try p.at(name)} });
    if (!std.meta.eql(ran[0].term, ran[1].term) or !std.mem.eql(u8, ran[0].stderr, ran[1].stderr)) {
        say("edit build ({any}):\n{s}\nclean build ({any}):\n{s}\n", .{ ran[0].term, ran[0].stderr, ran[1].term, ran[1].stderr });
        return error.OtherOutput;
    }
    return true;
}

/// Errors without their reference traces, which an edit build knows only as
/// far as it analyzed the referrers again.
fn withoutTraces(arena: Allocator, errors: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, errors, '\n');
    while (lines.next()) |line| if (!std.mem.startsWith(u8, line, "  ref: ")) try out.print(arena, "{s}\n", .{line});
    return out.items;
}

/// A symbol's name without the number of a generic instance, which counts
/// what the build interned before.
fn canonical(arena: Allocator, name: []const u8) ![]const u8 {
    const out = try arena.dupe(u8, name);
    var at: usize = 0;
    while (std.mem.findPos(u8, out, at, "__func_")) |i| {
        at = i + "__func_".len;
        while (at < out.len and std.ascii.isDigit(out[at])) : (at += 1) out[at] = '#';
    }
    return std.mem.replaceOwned(u8, arena, out, "##", "#");
}

/// Compares the edit build's records with a full build's, in a copy of the
/// cache, so that the next build edits this one.
fn verify(p: *Project, s: *const State) !void {
    const io = p.threaded.io();
    const local = locals[s.local];
    try copyTree(p, local, "saved");
    var options = variants[s.variant];
    options.eager = s.eager;
    options.local = local;
    try p.verify("main.zig", options);
    try p.delete(local);
    try p.tmp.dir.rename("saved", p.tmp.dir, local, io);
}

fn copyTree(p: *Project, from: []const u8, to: []const u8) !void {
    const io = p.threaded.io();
    var dir = try p.tmp.dir.openDir(io, from, .{ .iterate = true });
    defer dir.close(io);
    try p.tmp.dir.createDirPath(io, to);
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        const inner = try p.arena.print("{s}/{s}", .{ from, e.name });
        const copy = try p.arena.print("{s}/{s}", .{ to, e.name });
        if (e.kind == .directory) try copyTree(p, inner, copy) else try p.tmp.dir.copyFile(inner, p.tmp.dir, copy, io, .{});
    }
}

const Session = struct {
    pool: std.heap.ArenaAllocator,
    p: Project,
    files: [max_files][]const u8,

    fn init(s: *Session) !void {
        s.pool = .init(std.heap.smp_allocator);
        try s.p.init(s.pool.allocator());
        s.p.quiet = true;
        s.files = @splat("");
    }

    fn deinit(s: *Session) void {
        s.p.deinit();
        s.pool.deinit();
        s.* = undefined;
    }
};

const Failure = struct { err: anyerror, n: usize };

/// Builds `states` in a project of their own and compares the last; what
/// fails, if one does.
fn check(shapes: *const Shapes, states: []const State, dropped: *const Dropped) !?Failure {
    var session: Session = undefined;
    try session.init();
    defer session.deinit();
    for (states, 0..) |*s, n| {
        const last = n == states.len - 1;
        const ok = step(&session.p, shapes, dropped, s, session.files[0..shapes.files.len], last) catch |err| return .{ .err = err, .n = n };
        if (last and ok and session.p.redone != null) verify(&session.p, s) catch |err| return .{ .err = err, .n = n };
    }
    return null;
}

const Reducer = struct {
    shapes: *const Shapes,
    states: []State,
    n: usize,
    dropped: Dropped = .empty,
    err: anyerror,

    fn fails(r: *Reducer, states: []const State) bool {
        const f = check(r.shapes, states, &r.dropped) catch return false;
        return f != null and f.?.err == r.err;
    }

    /// Leaves out builds, then what edits set, then lines, while the rest
    /// fails the same way.
    fn reduce(r: *Reducer, arena: Allocator) !void {
        const try_states = try arena.alloc(State, r.n);
        var i: usize = 0;
        while (i < r.n) {
            @memcpy(try_states[0..i], r.states[0..i]);
            @memcpy(try_states[i .. r.n - 1], r.states[i + 1 .. r.n]);
            if (r.n > 1 and r.fails(try_states[0 .. r.n - 1])) {
                r.n -= 1;
                @memcpy(r.states[0..r.n], try_states[0..r.n]);
            } else i += 1;
        }
        const all = try_states[0..r.n];
        for (0..r.shapes.slots.len) |k| for (0..4) |part| {
            @memcpy(all, r.states[0..r.n]);
            for (all) |*s| switch (part) {
                0 => s.alternative[k] = 0,
                1 => s.number[k] = 0,
                2 => s.blank[k] = 0,
                else => s.alternative[k] = r.states[r.n - 1].alternative[k],
            };
            if (!same(all, r.states[0..r.n]) and r.fails(all)) @memcpy(r.states[0..r.n], all);
        };
        for (0..9) |part| {
            @memcpy(all, r.states[0..r.n]);
            for (all) |*s| switch (part) {
                0 => s.swapped = @splat(0),
                1 => s.deleted = null,
                2 => s.variant = 0,
                3 => s.local = 0,
                4 => s.renamed = null,
                5 => s.schedule = 0,
                6 => s.evicted = 0,
                7 => s.interrupted = null,
                else => s.eager = false,
            };
            if (!same(all, r.states[0..r.n]) and r.fails(all)) @memcpy(r.states[0..r.n], all);
        }
        // Lines, in halves.
        var lines: std.ArrayList([3]u32) = .empty;
        for (r.shapes.slots, 0..) |slot, k| for (slot.alternatives, 0..) |text, a| {
            const used = for (r.states[0..r.n]) |*s| {
                if (s.alternative[k] == a) break true;
            } else false;
            if (used) for (0..std.mem.countScalar(u8, text, '\n') + 1) |l| try lines.append(arena, .{ @intCast(k), @intCast(a), @intCast(l) });
        };
        for (0..2) |_| {
            var size = lines.items.len / 4;
            while (size != 0) : (size /= 2) {
                var from: usize = 0;
                while (from < lines.items.len) : (from += size) {
                    const part = lines.items[from..@min(from + size, lines.items.len)];
                    var added: std.ArrayList([3]u32) = .empty;
                    for (part) |l| if (!(try r.dropped.getOrPut(arena, l)).found_existing) try added.append(arena, l);
                    if (added.items.len == 0 or r.fails(r.states[0..r.n])) continue;
                    for (added.items) |l| _ = r.dropped.remove(l);
                }
            }
        }
    }

    fn same(a: []const State, b: []const State) bool {
        for (a, b) |*x, *y| if (!std.meta.eql(x.*, y.*)) return false;
        return true;
    }
};

fn sequence(arena: Allocator, shapes: *const Shapes, seed: u64, n_builds: usize, replayed: *u32) !void {
    var rng: std.Random.DefaultPrng = .init(seed);
    var g: Generator = .{ .r = rng.random(), .shapes = shapes };
    const states = try arena.alloc(State, n_builds);
    var n: usize = 0;
    const none: Dropped = .empty;
    const failure: Failure = failure: {
        var session: Session = undefined;
        try session.init();
        defer session.deinit();
        var good: State = .{};
        for (states, 0..) |*s, i| {
            n = i + 1;
            s.* = if (i == 0) .{} else states[i - 1];
            s.evicted = 0;
            s.interrupted = null;
            if (i == 0) g.probes(s);
            if (i != 0) {
                // A state that does not compile does not stay for long.
                if (!std.meta.eql(s.*, good) and g.r.uintLessThan(u8, 3) != 0) s.* = good;
                s.evicted = 0;
                s.interrupted = null;
                // One edit alone first, which the seed says, and later one
                // that others can hide.
                if (i == 1) g.nth(s, seed) else for (0..1 + g.r.uintLessThan(usize, 4) / 2) |_| g.edit(s, states[0..i]);
                while (std.meta.eql(s.*, states[i - 1])) g.edit(s, states[0..i]);
            }
            const ok = step(&session.p, shapes, &none, s, session.files[0..shapes.files.len], true) catch |err| break :failure .{ .err = err, .n = i };
            if (!ok) continue;
            good = s.*;
            if (session.p.redone == null) continue;
            replayed.* += 1;
            verify(&session.p, s) catch |err| break :failure .{ .err = err, .n = i };
        }
        return;
    };
    print("seed {d}: {t} after {d} builds\n", .{ seed, failure.err, n });
    var r: Reducer = .{ .shapes = shapes, .states = states, .n = n, .err = failure.err };
    quiet = true;
    try r.reduce(arena);
    quiet = false;
    print("reduced:\n", .{});
    _ = try check(shapes, r.states[0..r.n], &r.dropped);
    for (r.states[0..r.n], 0..) |*s, i| {
        print("// ==== seed {d}, build {d}: variant {d}{s}, in {s}, schedule {?s}, without {any}, interrupted {any}\n", .{ seed, i + 1, s.variant, if (s.eager) ", eager" else "", locals[s.local], schedules[s.schedule], evictions[s.evicted], s.interrupted });
        if (s.renamed) |f| print("// {s} is new_{s}\n", .{ shapes.files[f], shapes.files[f] });
        for (shapes.files, 0..) |name, file| {
            var texts: [2][]const u8 = .{ "", "" };
            for (&texts, [_]usize{ i, i -| 1 }) |*text, k| {
                if (r.states[k].deleted == @as(u8, @intCast(file))) continue;
                var w: Io.Writer.Allocating = .init(arena);
                try renderFile(shapes, &r.states[k], &r.dropped, file, &w.writer);
                text.* = w.written();
            }
            if (s.deleted == @as(u8, @intCast(file))) print("// {s} is deleted\n", .{name}) else if (i == 0 or !std.mem.eql(u8, texts[0], texts[1])) print("// ---- {s}\n{s}", .{ name, texts[0] });
        }
    }
    return failure.err;
}

test "random edits give what a build without the cache does" {
    const first_seed = 0;
    const n_seeds = 4;
    const n_builds = 6;
    var pool: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
    defer pool.deinit();
    const shapes: Shapes = try .parse(pool.allocator());
    var children: [4]i32 = undefined;
    for (&children, 0..) |*child, n| {
        child.* = @intCast(linux.fork());
        if (child.* != 0) continue;
        var replayed: u32 = 0;
        var failed = false;
        var seed: u64 = first_seed + n;
        while (seed < first_seed + n_seeds) : (seed += children.len) {
            var arena: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
            defer arena.deinit();
            sequence(arena.allocator(), &shapes, seed, n_builds, &replayed) catch |err| {
                print("seed {d}: {t}\n", .{ seed, err });
                failed = true;
            };
        }
        linux.exit_group(@intFromBool(failed or replayed == 0));
    }
    var failed = false;
    for (children) |child| {
        var status: i32 = undefined;
        while (linux.errno(linux.wait4(child, &status, 0, null)) == .INTR) {}
        if (status != 0) failed = true;
    }
    try testing.expect(!failed);
}
