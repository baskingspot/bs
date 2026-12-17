//! One writer, one committed generation. No caller source or scratch borrow
//! escapes begin. Jobs and completions are values, so cancellation needs no
//! worker drain. Only finish can replace the last successful generation.

const std = @import("std");
const assert = std.debug.assert;

const Atom = @import("atom").Atom;
const Rel32 = @import("atom").Rel32;
const elf = @import("elf");
const ir = @import("ir");
const scheduler = @import("scheduler");

const Files = @import("Files.zig");
const Program = @import("Program.zig");
const x86 = @import("x86.zig");

const Session = @This();
const Scheduler = scheduler.Scheduler(ir.Function, x86.Code);
const Allocator = std.mem.Allocator;
pub const Source = Files.Source;

gpa: Allocator,
jobs: Scheduler,
committed: ?Snapshot,
state: union(enum) { idle, relink, building: Snapshot },
diagnostic: ?Program.Diagnostic,

pub fn init(gpa: Allocator) Session {
    return .{ .gpa = gpa, .jobs = .empty, .committed = null, .state = .idle, .diagnostic = null };
}

const Unit = struct {
    file: []const u8,
    source: []const u8,
    reads: []const Program.Read,
    line: u32,
    decl_line: u32,
    call: ?struct { target: Program.Target, width: ir.Width },
    relocation: ?Rel32,
    state: Scheduler.State,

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
            var reuse = old != null and std.mem.eql(u8, old.?.file, work.file.path) and old.?.valid(p, source);
            var analysis: Program.Analysis = undefined;
            var target: ?Program.Target = null;
            if (reuse) {
                if (old.?.call) |call| target = call.target;
            } else {
                analysis = try p.analyze(scratch, name);
                if (analysis.expr == .call) target = analysis.expr.call.target;
            }
            var operand: ?ir.Width = null;
            var relocation: ?Rel32 = null;
            if (target) |*call| {
                const callee = try s.files.bind(work.file, call);
                operand = (try callee.file.program.function(call.name)).result;
                if (reuse and old.?.call.?.width != operand.?) {
                    analysis = try p.analyze(scratch, name);
                    reuse = false;
                }
                relocation = .{ .target = callee.symbol(), .offset = if (reuse) old.?.relocation.?.offset else undefined };
                try queue.put(scratch, callee.symbol(), callee);
            }
            var unit: Unit = undefined;
            if (reuse) {
                unit = old.?;
                unit.source = source;
                unit.file = work.file.path;
                // Lines are metadata, not part of the machine code.
                unit.line = decl.src_line + (unit.line - unit.decl_line);
                unit.decl_line = decl.src_line;
                s.reused += 1;
            } else {
                const input = analysis.lower(operand) catch |err| {
                    session.diagnostic = .{
                        .file = try session.gpa.dupe(u8, work.file.path),
                        .line = analysis.line,
                        .column = analysis.column,
                        .value = switch (analysis.expr) {
                            .literal => |n| n,
                            .call => |c| if (err == error.NarrowingReturn) @backingInt(operand.?) else c.arithmetic.?.rhs,
                        },
                    };
                    return err;
                };
                unit = .{
                    .file = work.file.path,
                    .source = source,
                    .line = analysis.line,
                    .decl_line = decl.src_line,
                    .reads = analysis.reads.items,
                    .call = null,
                    .relocation = null,
                    .state = .{ .ready = input },
                };
            }
            const reads = try a.dupe(Program.Read, unit.reads);
            for (reads) |*read| {
                read.owner = try a.dupe(u8, read.owner);
                read.name = try a.dupe(u8, read.name);
            }
            unit.reads = reads;
            unit.call = if (target) |t| .{ .target = t, .width = operand.? } else null;
            unit.relocation = relocation;
            try s.units.put(a, key, unit);
        }
    }
};

const Ticket = scheduler.Ticket;
pub const Completion = struct { ticket: Ticket, code: x86.Code };
pub const Job = struct {
    ticket: Ticket,
    input: ir.Function,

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
    try s.jobs.begin();
}

pub fn cancel(s: *Session) void {
    s.jobs.cancel();
    if (s.state == .building) s.state.building.release(if (s.committed) |*prev| &prev.files else &.empty);
    s.state = .idle;
}

pub fn next(s: *Session) ?Job {
    if (s.state != .building) return null;
    const job = s.jobs.next(s.state.building.units.values()) orelse return null;
    return .{ .ticket = job.ticket, .input = job.input };
}

pub fn accept(s: *Session, result: Completion) bool {
    if (s.state != .building) return false;
    const units = s.state.building.units.values();
    if (!s.jobs.accept(units, result.ticket, result.code)) return false;
    if (units[result.ticket.index].relocation) |*r| r.offset = result.code.rel32.?;
    return true;
}

/// Caller owns the linked bytes, independently of the session.
pub fn finish(s: *Session) ![]u8 {
    const attempt = switch (s.state) {
        .idle => return error.Idle,
        .relink => &s.committed.?,
        .building => |*a| a,
    };
    if (s.state == .building) try s.jobs.finish(attempt.units.values());
    errdefer s.cancel();
    const atoms = try s.gpa.alloc(Atom, attempt.units.count());
    defer s.gpa.free(atoms);
    for (atoms, attempt.units.keys(), attempt.units.values()) |*atom, name, *u| {
        const code = &u.state.done;
        atom.* = .{
            .name = name,
            .file = u.file,
            .calls = if (u.relocation) |*r| r[0..1] else &.{},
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
