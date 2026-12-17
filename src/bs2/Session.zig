//! One writer, one committed generation. No caller source or scratch borrow
//! escapes begin. Jobs and completions are values, so cancellation needs no
//! worker drain. Only finish can replace the last successful generation.

const std = @import("std");
const assert = std.debug.assert;

const elf = @import("elf.zig");
const Files = @import("Files.zig");
const Program = @import("Program.zig");
const x86 = @import("x86.zig");

const Session = @This();
const Allocator = std.mem.Allocator;
pub const Source = Files.Source;

gpa: Allocator,
generation: u64,
committed: ?Snapshot,
state: union(enum) { idle, relink, building: Snapshot },
diagnostic: ?Program.Diagnostic,

pub fn init(gpa: Allocator) Session {
    return .{ .gpa = gpa, .generation = 0, .committed = null, .state = .idle, .diagnostic = null };
}

const Unit = struct {
    file: []const u8,
    source: []const u8,
    reads: []const Program.Read,
    line: u32,
    decl_line: u32,
    call: ?Program.Target,
    symbol: ?[]const u8,
    state: union(enum) { ready: x86.Input, issued, done: x86.Code },

    fn valid(u: Unit, p: *const Program, source: []const u8) bool {
        if (!std.mem.eql(u8, u.source, source)) return false;
        for (u.reads) |read| if (!read.valid(p)) return false;
        return true;
    }
};

const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    files: Files = .empty,
    units: std.array_hash_map.String(Unit) = .empty,
    entry: []const u8,
    cursor: usize = 0,
    reused: usize = 0,

    fn release(s: *const Snapshot, keep: *const Files) void {
        s.files.releaseExcept(keep);
        s.arena.deinit();
    }

    fn prepare(s: *Snapshot, session: *Session, scratch: Allocator) !void {
        const a = s.arena.allocator();
        var queue: std.array_hash_map.String(Files.Decl) = .empty;
        for (s.files.by_path.values()) |file| {
            for (file.program.decls.keys(), file.program.decls.values(), 0..) |name, decl, index| {
                if (decl.linkage != .@"export") continue;
                if (queue.contains(name)) return error.DuplicateSymbol;
                try queue.put(scratch, name, .{ .file = file, .index = index });
            }
        }
        if (!queue.contains(s.entry)) return error.MissingEntry;
        try s.units.ensureTotalCapacity(a, queue.count());
        var i: usize = 0;
        while (i < queue.count()) : (i += 1) {
            const key = queue.keys()[i];
            const work = queue.values()[i];
            const p = &work.file.program;
            const name = p.decls.keys()[work.index];
            const decl = p.decls.values()[work.index];
            const source = p.tree.getNodeSource(decl.src_node);
            const old = if (session.committed) |prev| prev.units.get(key) else null;
            var unit: Unit = undefined;
            if (old != null and std.mem.eql(u8, old.?.file, work.file.path) and old.?.valid(p, source)) {
                unit = old.?;
                unit.source = source;
                unit.file = work.file.path;
                // Lines are metadata, not part of the machine code.
                unit.line = decl.src_line + (unit.line - unit.decl_line);
                unit.decl_line = decl.src_line;
                s.reused += 1;
            } else {
                const analysis = p.analyze(scratch, name, &session.diagnostic) catch |err| {
                    if (session.diagnostic) |*d| d.file = try session.gpa.dupe(u8, work.file.path);
                    return err;
                };
                unit = .{
                    .file = work.file.path,
                    .source = source,
                    .line = analysis.line,
                    .decl_line = decl.src_line,
                    .reads = analysis.reads.items,
                    .call = if (analysis.expr == .call) analysis.expr.call.target else null,
                    .symbol = null,
                    .state = .{ .ready = switch (analysis.expr) {
                        .literal => |n| .{ .literal = n },
                        .call => |call| .{ .call = call.add },
                    } },
                };
            }
            const reads = try a.dupe(Program.Read, unit.reads);
            for (reads) |*read| {
                read.owner = try a.dupe(u8, read.owner);
                read.name = try a.dupe(u8, read.name);
            }
            unit.reads = reads;
            if (unit.call) |*call| {
                const callee = try s.files.bind(work.file, call);
                unit.symbol = callee.symbol();
                try queue.put(scratch, callee.symbol(), callee);
            }
            try s.units.put(a, key, unit);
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
    if (s.diagnostic) |d| s.gpa.free(d.file);
    if (s.committed) |*prev| prev.release(&.empty);
    s.* = undefined;
}

pub fn begin(s: *Session, source: [:0]const u8, entry: []const u8) !void {
    return s.beginFiles(&.{.{ .path = Files.root, .bytes = source }}, entry);
}

pub fn beginFiles(s: *Session, sources: []const Source, entry: []const u8) !void {
    if (s.state != .idle) return error.Busy;
    s.generation = std.math.add(u64, s.generation, 1) catch return error.GenerationExhausted;
    if (s.diagnostic) |d| s.gpa.free(d.file);
    s.diagnostic = null;
    var scratch = std.heap.ArenaAllocator.init(s.gpa);
    defer scratch.deinit();
    var inputs: Files.Inputs = .empty;
    for (sources) |src| {
        const slot = try inputs.getOrPut(scratch.allocator(), src.path);
        if (slot.found_existing) return error.DuplicateFile;
        slot.value_ptr.* = src.bytes;
    }
    if (s.committed) |*prev| {
        if (std.mem.eql(u8, entry, prev.entry) and prev.files.matches(inputs)) {
            s.state = .relink;
            return;
        }
    }
    s.state = .{ .building = .{ .arena = .init(s.gpa), .entry = entry } };
    errdefer s.cancel();
    const attempt = &s.state.building;
    attempt.entry = try attempt.arena.allocator().dupe(u8, entry);
    try attempt.files.discover(s.gpa, attempt.arena.allocator(), scratch.allocator(), inputs, if (s.committed) |*prev| &prev.files else &.empty);
    try attempt.prepare(s, scratch.allocator());
}

pub fn cancel(s: *Session) void {
    if (s.state == .building) s.state.building.release(if (s.committed) |*prev| &prev.files else &.empty);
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
            .file = u.file,
            .call = if (u.symbol) |target| .{ .target = target, .offset = code.rel32.? } else null,
            .line = u.line,
            .code = code.bytes[0..code.len],
        };
    }
    const image = try elf.link(s.gpa, atoms, attempt.entry);
    if (s.state == .building) {
        if (s.committed) |*prev| prev.release(&attempt.files);
        s.committed = attempt.*;
    } else {
        attempt.files.parsed = 0;
        attempt.reused = attempt.units.count();
    }
    s.state = .idle;
    return image;
}

pub fn compile(s: *Session, source: [:0]const u8, entry: []const u8) ![]u8 {
    return s.compileFiles(&.{.{ .path = Files.root, .bytes = source }}, entry);
}

pub fn compileFiles(s: *Session, sources: []const Source, entry: []const u8) ![]u8 {
    try s.beginFiles(sources, entry);
    while (s.next()) |job| assert(s.accept(job.run()));
    return s.finish();
}

test {
    _ = @import("tests.zig");
}
