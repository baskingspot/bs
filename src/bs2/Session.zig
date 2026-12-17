//! One writer, one committed generation. No source, ZIR or scratch borrow
//! escapes begin. Jobs and completions are values, so cancellation needs no
//! worker drain. Only finish can replace the last successful generation.

const std = @import("std");
const assert = std.debug.assert;

const elf = @import("elf.zig");
const Program = @import("Program.zig");
const x86 = @import("x86.zig");

const Session = @This();
const Allocator = std.mem.Allocator;

gpa: Allocator,
generation: u64,
committed: ?Snapshot,
state: union(enum) { idle, relink, building: Snapshot },
diagnostic: ?Program.Diagnostic,

pub fn init(gpa: Allocator) Session {
    return .{ .gpa = gpa, .generation = 0, .committed = null, .state = .idle, .diagnostic = null };
}

const Unit = struct {
    source: []const u8,
    reads: []const Program.Read,
    line: u32,
    decl_line: u32,
    target: ?[]const u8,
    state: union(enum) { ready: x86.Input, issued, done: x86.Code },

    fn valid(u: Unit, p: *const Program, source: []const u8) bool {
        if (!std.mem.eql(u8, u.source, source)) return false;
        for (u.reads) |read| if (!read.valid(p)) return false;
        // All accepted signatures in this slice are fn () u8.
        if (u.target) |target| _ = p.function(target) catch return false;
        return true;
    }
};

const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    source: [:0]const u8,
    units: std.array_hash_map.String(Unit) = .empty,
    entry: []const u8,
    cursor: usize = 0,
    reused: usize = 0,

    fn prepare(s: *Snapshot, session: *Session, p: *const Program, scratch: Allocator) !void {
        const a = s.arena.allocator();
        var queue: std.array_hash_map.String(void) = .empty;
        for (p.decls.keys(), p.decls.values()) |name, decl| {
            if (decl.linkage == .@"export") try queue.put(scratch, name, {});
        }
        if (!queue.contains(s.entry)) return error.MissingEntry;
        var i: usize = 0;
        while (i < queue.count()) : (i += 1) {
            const name = queue.keys()[i];
            const decl = p.decls.get(name) orelse return error.UnknownFunction;
            const source = p.tree.getNodeSource(decl.src_node);
            const old = if (session.committed) |prev| prev.units.get(name) else null;
            var unit: Unit = undefined;
            if (old != null and old.?.valid(p, source)) {
                unit = old.?;
                // Lines are metadata, not part of the machine code.
                unit.line = decl.src_line + (unit.line - unit.decl_line);
                unit.decl_line = decl.src_line;
                s.reused += 1;
            } else {
                const analysis = try p.analyze(scratch, name, &session.diagnostic);
                unit = .{
                    .source = source,
                    .line = analysis.line,
                    .decl_line = decl.src_line,
                    .reads = analysis.reads.items,
                    .target = if (analysis.expr == .call) analysis.expr.call.target else null,
                    .state = .{ .ready = switch (analysis.expr) {
                        .literal => |n| .{ .literal = n },
                        .call => |call| .{ .call = call.add },
                    } },
                };
            }
            // Even on a hit, take the slice from this generation's source.
            unit.source = source;
            const reads = try a.dupe(Program.Read, unit.reads);
            for (reads) |*read| {
                read.owner = try a.dupe(u8, read.owner);
                read.name = try a.dupe(u8, read.name);
            }
            unit.reads = reads;
            if (unit.target) |target| {
                unit.target = try a.dupe(u8, target);
                try queue.put(scratch, target, {});
            }
            try s.units.put(a, try a.dupe(u8, name), unit);
        }
    }
};

const Ticket = struct { generation: u64, index: usize };
pub const Completion = struct { ticket: Ticket, code: x86.Code };
pub const Job = struct {
    ticket: Ticket,
    input: x86.Input,

    pub fn run(job: Job) Completion {
        return .{ .ticket = job.ticket, .code = x86.emit(job.input) };
    }
};

pub fn deinit(s: *Session) void {
    s.cancel();
    if (s.committed) |prev| prev.arena.deinit();
    s.* = undefined;
}

pub fn begin(s: *Session, source: [:0]const u8, entry: []const u8) !void {
    if (s.state != .idle) return error.Busy;
    s.generation = std.math.add(u64, s.generation, 1) catch return error.GenerationExhausted;
    s.diagnostic = null;
    // The complete request in this single-file compiler is source + entry.
    if (s.committed) |*prev| {
        if (std.mem.eql(u8, entry, prev.entry) and std.mem.eql(u8, source, prev.source)) {
            s.state = .relink;
            return;
        }
    }
    var scratch = std.heap.ArenaAllocator.init(s.gpa);
    defer scratch.deinit();
    s.state = .{ .building = .{ .arena = .init(s.gpa), .entry = entry, .source = source } };
    errdefer s.cancel();
    const attempt = &s.state.building;
    attempt.source = try attempt.arena.allocator().dupeSentinel(u8, source, 0);
    attempt.entry = try attempt.arena.allocator().dupe(u8, entry);
    const p = try Program.parse(scratch.allocator(), attempt.source);
    try attempt.prepare(s, &p, scratch.allocator());
}

pub fn cancel(s: *Session) void {
    if (s.state == .building) s.state.building.arena.deinit();
    s.state = .idle;
}

pub fn next(s: *Session) ?Job {
    if (s.state != .building) return null;
    const attempt = &s.state.building;
    while (attempt.cursor < attempt.units.count()) {
        const i = attempt.cursor;
        attempt.cursor += 1;
        const u = &attempt.units.values()[i];
        if (u.state != .ready) continue;
        const input = u.state.ready;
        u.state = .issued;
        return .{ .ticket = .{ .generation = s.generation, .index = i }, .input = input };
    }
    return null;
}

pub fn accept(s: *Session, result: Completion) bool {
    if (s.state != .building) return false;
    const attempt = &s.state.building;
    const t = result.ticket;
    if (t.generation != s.generation or t.index >= attempt.units.count()) return false;
    const u = &attempt.units.values()[t.index];
    if (u.state != .issued) return false;
    u.state = .{ .done = result.code };
    return true;
}

/// Caller owns the linked bytes, independently of the session.
pub fn finish(s: *Session) ![]u8 {
    const attempt = switch (s.state) {
        .idle => return error.Idle,
        .relink => &s.committed.?,
        .building => |*a| a,
    };
    for (attempt.units.values()) |u| if (u.state != .done) return error.Pending;
    errdefer s.cancel();
    const atoms = try s.gpa.alloc(elf.Atom, attempt.units.count());
    defer s.gpa.free(atoms);
    for (atoms, attempt.units.keys(), attempt.units.values()) |*atom, name, *u| {
        const code = &u.state.done;
        atom.* = .{
            .name = name,
            .call = if (u.target) |target| .{ .target = target, .offset = code.rel32.? } else null,
            .line = u.line,
            .code = code.bytes[0..code.len],
        };
    }
    const image = try elf.link(s.gpa, atoms, attempt.entry);
    if (s.state == .building) {
        if (s.committed) |prev| prev.arena.deinit();
        s.committed = attempt.*;
    } else {
        attempt.reused = attempt.units.count();
    }
    s.state = .idle;
    return image;
}

pub fn compile(s: *Session, source: [:0]const u8, entry: []const u8) ![]u8 {
    try s.begin(source, entry);
    while (s.next()) |job| assert(s.accept(job.run()));
    return s.finish();
}

test {
    _ = @import("tests.zig");
}
