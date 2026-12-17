//! One writer, one committed generation. No caller source or scratch borrow
//! escapes begin. Jobs and completions are values, so cancellation needs no
//! worker drain. Only finish can replace the last successful generation.

const std = @import("std");
const assert = std.debug.assert;

const Atom = @import("atom").Atom;
const Rel32 = @import("atom").Rel32;
const Diagnostic = @import("diagnostic").Diagnostic;
const elf = @import("elf");
const ir = @import("ir");
const scheduler = @import("scheduler");
const Location = @import("source").Location;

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
state: union(enum) {
    idle,
    discovering: struct { snapshot: Snapshot, paths: std.array_hash_map.String(void) },
    relink,
    building: Snapshot,
},
diagnostic: ?Diagnostic,

pub fn init(gpa: Allocator) Session {
    return .{ .gpa = gpa, .jobs = .empty, .committed = null, .state = .idle, .diagnostic = null };
}

const Unit = struct {
    file: []const u8,
    source: []const u8,
    reads: []const Program.Read,
    line: u32,
    decl_line: u32,
    call: ?struct { target: Program.Target, signature: Program.Signature },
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
        const entry = queue.get(s.entry) orelse return error.MissingEntry;
        if ((try entry.file.program.function(s.entry)).signature.parameter != null) return error.UnsupportedEntry;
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
            var signature: ?Program.Signature = null;
            var relocation: ?Rel32 = null;
            if (target) |*call| {
                const callee = try s.files.bind(work.file, call);
                signature = (try callee.file.program.function(call.name)).signature;
                if (reuse and !std.meta.eql(old.?.call.?.signature, signature.?)) {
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
                const input = analysis.lower(signature) catch |err| {
                    const operand = if (signature) |sig| sig.result else analysis.signature.parameter;
                    session.diagnostic = .{
                        .file = try session.gpa.dupe(u8, work.file.path),
                        .location = analysis.location,
                        .reason = switch (err) {
                            error.ArgumentCount => .{ .argument_count = signature.?.parameter != null },
                            error.ArgumentOutOfRange => .{ .out_of_range = .{ .value = analysis.expr.call.argument.?, .bits = @backingInt(signature.?.parameter.?) } },
                            error.NarrowingReturn => .{ .narrowing = .{ .from = @backingInt(operand.?), .to = @backingInt(analysis.signature.result) } },
                            error.OutOfRange => .{ .out_of_range = .{
                                .value = switch (analysis.expr) {
                                    .literal => |n| n,
                                    .parameter => |op| op.?.rhs,
                                    .call => |c| c.arithmetic.?.rhs,
                                },
                                .bits = @backingInt(if (analysis.expr == .literal) analysis.signature.result else operand.?),
                            } },
                        },
                    };
                    return err;
                };
                unit = .{
                    .file = work.file.path,
                    .source = source,
                    .line = analysis.location.line,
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
            unit.call = if (target) |t| .{ .target = t, .signature = signature.? } else null;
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
    var requested: ?[]const u8 = try s.request(Files.root, entry);
    errdefer s.cancel();
    var scratch = std.heap.ArenaAllocator.init(s.gpa);
    defer scratch.deinit();
    var inputs: Files.Inputs = .empty;
    for (sources) |src| {
        const slot = try inputs.getOrPut(scratch.allocator(), src.path);
        if (slot.found_existing) return error.DuplicateFile;
        slot.value_ptr.* = src.bytes;
    }
    while (requested) |path| {
        requested = try s.supply(inputs.get(path) orelse return error.MissingFile);
    }
}

/// One synchronous source request at a time. A path is valid until supply
/// or cancel. The driver can release the bytes as soon as supply returns.
pub fn request(s: *Session, root: []const u8, entry: []const u8) ![]const u8 {
    if (s.state != .idle) return error.Busy;
    if (s.diagnostic) |d| s.gpa.free(d.file);
    s.diagnostic = null;
    try Files.checkPath(root);
    s.state = .{ .discovering = .{ .snapshot = .{ .arena = .init(s.gpa), .entry = entry }, .paths = .empty } };
    errdefer s.cancel();
    const d = &s.state.discovering;
    const arena = d.snapshot.arena.allocator();
    d.snapshot.entry = try arena.dupe(u8, entry);
    const first = try arena.dupe(u8, root);
    try d.paths.put(arena, first, {});
    return first;
}

/// Null means discovery is complete and lowering can start.
pub fn supply(s: *Session, bytes: [:0]const u8) !?[]const u8 {
    if (s.state != .discovering) return error.NotRequested;
    errdefer s.cancel();
    const d = &s.state.discovering;
    const arena = d.snapshot.arena.allocator();
    const files = &d.snapshot.files;
    const path = d.paths.keys()[files.by_path.count()];
    const previous = if (s.committed) |*prev| &prev.files else &Files.empty;
    var failure: Location = undefined;
    const imports = files.observe(s.gpa, arena, path, bytes, previous, &failure) catch |err| {
        if (err == error.Syntax or err == error.Lowering) s.diagnostic = .{
            .file = try s.gpa.dupe(u8, path),
            .location = failure,
            .reason = if (err == error.Syntax) .syntax else .lowering,
        };
        return err;
    };
    for (imports) |dep| try d.paths.put(arena, dep, {});
    if (files.by_path.count() < d.paths.count()) {
        const next_path = d.paths.keys()[files.by_path.count()];
        try Files.checkPath(next_path);
        return next_path;
    }
    if (files.parsed == 0 and std.mem.eql(u8, d.paths.keys()[0], previous.by_path.keys()[0]) and
        std.mem.eql(u8, d.snapshot.entry, s.committed.?.entry))
    {
        d.snapshot.release(previous);
        s.state = .relink;
        return null;
    }
    s.state = .{ .building = d.snapshot };
    var scratch = std.heap.ArenaAllocator.init(s.gpa);
    defer scratch.deinit();
    try s.state.building.prepare(s, scratch.allocator());
    try s.jobs.begin();
    return null;
}

pub fn cancel(s: *Session) void {
    s.jobs.cancel();
    const keep = if (s.committed) |*prev| &prev.files else &Files.empty;
    switch (s.state) {
        .discovering => |*d| d.snapshot.release(keep),
        .building => |*a| a.release(keep),
        .idle, .relink => {},
    }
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
        .discovering => return error.Pending,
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
