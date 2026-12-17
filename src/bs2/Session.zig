//! One writer, one committed generation. No caller source or scratch borrow
//! escapes begin. Jobs and completions live in worker arenas, so cancellation needs no
//! worker drain. Only finish can replace the last successful generation.

const std = @import("std");
const assert = std.debug.assert;
const Io = std.Io;

const Atom = @import("atom").Atom;
const Rel32 = @import("atom").Rel32;
const Diagnostic = @import("diagnostic").Diagnostic;
const elf = @import("elf");
const elf_relocatable = @import("elf_relocatable");
const ir = @import("ir");
const objects = @import("objects");
const scheduler = @import("scheduler");
const runner = @import("test_runner");

const Files = @import("Files.zig");
const Program = @import("Program.zig");
const Sema = @import("Sema.zig");
const test_start = @import("test_start.zig");
const x86 = @import("x86.zig");

const Session = @This();
const Scheduler = scheduler.Scheduler(*const ir.Function, []const u8);
const Allocator = std.mem.Allocator;
pub const Source = Files.Source;

gpa: Allocator,
jobs: Scheduler,
committed: ?Snapshot,
state: union(enum) {
    idle,
    discovering: struct { snapshot: Snapshot, paths: std.array_hash_map.String(void), filters: ?[]const []const u8 = null },
    relink,
    building: Snapshot,
},
/// Owned until the next request, explicit cancel or deinit.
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
    bindings: []const Sema.Dependency,
    relocations: []Rel32,
    state: Scheduler.State,

    fn valid(u: Unit, p: *const Program, source: []const u8) bool {
        if (!std.mem.eql(u8, u.source, source)) return false;
        for (u.reads) |read| if (!read.valid(p)) return false;
        return true;
    }
};

const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    pending: std.heap.ArenaAllocator,
    files: Files = .empty,
    units: std.array_hash_map.String(Unit) = .empty,
    entry: ?[]const u8,
    tests: ?[]const runner.Test = null,
    test_symbols: []const []const u8 = &.{},
    reused: usize = 0,

    fn release(s: *const Snapshot, keep: *const Files) void {
        s.files.releaseExcept(keep);
        s.pending.deinit();
        s.arena.deinit();
    }

    fn prepare(s: *Snapshot, session: *Session, scratch: Allocator) !void {
        const a = s.arena.allocator();
        const Work = union(enum) { function: Files.Decl, test_root: runner.Test };
        var queue: std.array_hash_map.String(Work) = .empty;
        for (s.files.by_path.values()) |file| {
            for (file.program.decls.keys(), file.program.decls.values(), 0..) |name, decl, index| {
                if (decl.linkage != .@"export") continue;
                if (queue.contains(name)) return error.DuplicateSymbol;
                try queue.put(scratch, name, .{ .function = .{ .file = file, .index = index } });
            }
        }
        if (s.tests) |tests| {
            const symbols = try a.alloc([]const u8, tests.len);
            for (tests, symbols, 0..) |t, *symbol, index| {
                symbol.* = try a.print(":test:{d}", .{index});
                try queue.put(scratch, symbol.*, .{ .test_root = t });
            }
            s.test_symbols = symbols;
        } else if (s.entry) |name| {
            const entry = queue.get(name) orelse return error.MissingEntry;
            const signature = (try entry.function.file.program.function(name)).signature;
            if (signature.count != 0 or signature.result == .boolean) return error.UnsupportedEntry;
        }
        try s.units.ensureTotalCapacity(a, queue.count());
        var i: usize = 0;
        while (i < queue.count()) : (i += 1) {
            const key = queue.keys()[i];
            const work = queue.values()[i];
            const file = if (work == .function) work.function.file else s.files.by_path.values()[0];
            const p = &file.program;
            const decl = switch (work) {
                .function => |f| p.decls.values()[f.index],
                .test_root => |t| p.zir.getDeclaration(t.decl),
            };
            const source = p.tree.getNodeSource(decl.src_node);
            const old = if (session.committed) |prev| prev.units.get(key) else null;
            var sema = Sema.init(scratch, &s.files, file);
            const reuse = old != null and std.mem.eql(u8, old.?.file, file.path) and old.?.valid(p, source) and try sema.replay(old.?.bindings);
            var state: Scheduler.State = undefined;
            var line: u32 = undefined;
            if (reuse) {
                state = .{ .done = try a.dupe(u8, old.?.state.done) };
                // Lines are metadata, not part of the machine code.
                line = decl.src_line + (old.?.line - old.?.decl_line);
                s.reused += 1;
            } else {
                const input = try s.pending.allocator().create(ir.Function);
                input.* = (switch (work) {
                    .function => |f| sema.analyze(p.decls.keys()[f.index]),
                    .test_root => sema.analyzeTest(decl),
                }) catch |err| {
                    if (err == error.UnsupportedTest) sema.reason = .unsupported_test;
                    if (sema.reason) |reason| {
                        const path = try session.gpa.dupe(u8, file.path);
                        session.diagnostic = .{ .file = path, .location = sema.location, .reason = reason };
                    }
                    return err;
                };
                input.* = try copyInput(s.pending.allocator(), input.*);
                state = .{ .ready = input };
                line = sema.location.line;
            }
            const bindings = try a.alloc(Sema.Dependency, sema.bindings.items.len);
            const relocations = try a.alloc(Rel32, bindings.len);
            for (sema.bindings.items, relocations, 0..) |binding, *relocation, index| {
                bindings[index] = binding.dependency;
                const symbol = binding.decl.symbol();
                relocation.* = .{ .target = symbol, .kind = .call, .offset = if (reuse) old.?.relocations[index].offset else undefined };
                if (!binding.decl.isExtern()) try queue.put(scratch, symbol, .{ .function = binding.decl });
            }
            const reads = try a.dupe(Program.Read, if (reuse) old.?.reads else sema.reads.items);
            for (reads) |*read| {
                if (read.fact == .record) {
                    read.* = .layout(p.records.get(read.owner).?);
                    continue;
                }
                read.owner = try a.dupe(u8, read.owner);
                read.name = try a.dupe(u8, read.name);
            }
            try s.units.put(a, key, .{
                .file = file.path,
                .source = source,
                .line = line,
                .decl_line = decl.src_line,
                .reads = reads,
                .bindings = bindings,
                .relocations = relocations,
                .state = state,
            });
        }
    }
};

const Ticket = scheduler.Ticket;
pub const Completion = struct { ticket: Ticket, code: x86.Code };
pub const Job = struct {
    ticket: Ticket,
    input: ir.Function,
    arena: Allocator,

    pub fn run(job: Job) !Completion {
        return .{ .ticket = job.ticket, .code = try x86.emit(job.arena, job.input) };
    }
};

pub fn deinit(s: *Session) void {
    s.cancel();
    if (s.committed) |*prev| prev.release(&.empty);
    s.* = undefined;
}

pub fn begin(s: *Session, source: [:0]const u8, entry: []const u8) !void {
    return s.beginFiles(&.{.{ .path = Files.root, .bytes = source }}, entry);
}

pub fn beginFiles(s: *Session, sources: []const Source, entry: []const u8) !void {
    var requested: ?[]const u8 = try s.request(Files.root, entry);
    errdefer s.rollback();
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
/// A null entry requests a relocatable object rooted at all exports.
pub fn request(s: *Session, root: []const u8, entry: ?[]const u8) ![]const u8 {
    if (s.state != .idle) return error.Busy;
    s.clearDiagnostic();
    try Files.checkPath(root);
    s.state = .{ .discovering = .{ .snapshot = .{ .arena = .init(s.gpa), .pending = .init(s.gpa), .entry = entry }, .paths = .empty } };
    errdefer s.cancel();
    const d = &s.state.discovering;
    const arena = d.snapshot.arena.allocator();
    if (entry) |name| d.snapshot.entry = try arena.dupe(u8, name);
    const first = try arena.dupe(u8, root);
    try d.paths.put(arena, first, {});
    return first;
}

pub fn requestTests(s: *Session, root: []const u8, filters: []const []const u8) ![]const u8 {
    const path = try s.request(root, ":tests");
    errdefer s.cancel();
    const d = &s.state.discovering;
    const arena = d.snapshot.pending.allocator();
    const owned = try arena.alloc([]const u8, filters.len);
    for (owned, filters) |*dest, filter| dest.* = try arena.dupe(u8, filter);
    d.filters = owned;
    return path;
}

/// Null means discovery is complete and lowering can start.
pub fn supply(s: *Session, bytes: [:0]const u8) !?[]const u8 {
    if (s.state != .discovering) return error.NotRequested;
    errdefer s.rollback();
    const d = &s.state.discovering;
    const arena = d.snapshot.arena.allocator();
    const files = &d.snapshot.files;
    const path = d.paths.keys()[files.by_path.count()];
    const previous = if (s.committed) |*prev| &prev.files else &Files.empty;
    const imports = try files.observe(s.gpa, arena, path, bytes, previous, &s.diagnostic);
    for (imports) |dep| try d.paths.put(arena, dep, {});
    if (files.by_path.count() < d.paths.count()) return d.paths.keys()[files.by_path.count()];
    if (d.filters) |filters| {
        const root = files.by_path.values()[0];
        d.snapshot.tests = try runner.discover(arena, &root.program.zir, Io.Dir.path.stem(root.path), filters);
    } else if (files.parsed == 0 and s.committed.?.tests == null and std.mem.eql(u8, d.paths.keys()[0], previous.by_path.keys()[0]) and
        sameEntry(d.snapshot.entry, s.committed.?.entry))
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

fn sameEntry(a: ?[]const u8, b: ?[]const u8) bool {
    if (a == null or b == null) return a == null and b == null;
    return std.mem.eql(u8, a.?, b.?);
}

pub fn cancel(s: *Session) void {
    s.clearDiagnostic();
    s.rollback();
}

fn clearDiagnostic(s: *Session) void {
    const d = s.diagnostic orelse return;
    s.gpa.free(d.file);
    switch (d.reason) {
        .syntax, .lowering => |message| s.gpa.free(message),
        else => {},
    }
    s.diagnostic = null;
}

fn rollback(s: *Session) void {
    s.jobs.cancel();
    const keep = if (s.committed) |*prev| &prev.files else &Files.empty;
    switch (s.state) {
        .discovering => |*d| d.snapshot.release(keep),
        .building => |*a| a.release(keep),
        .idle, .relink => {},
    }
    s.state = .idle;
}

fn copyInput(arena: Allocator, input: ir.Function) !ir.Function {
    return .{
        .values = try arena.dupe(ir.Value, input.values),
        .arguments = try arena.dupe(ir.Ref, input.arguments),
        .blocks = try arena.dupe(ir.Block, input.blocks),
        .result = input.result,
    };
}

/// Worker storage can be reset after accept, even on cancellation or rejection.
pub fn next(s: *Session, worker: Allocator) !?Job {
    if (s.state != .building) return null;
    const job = s.jobs.next(s.state.building.units.values()) orelse return null;
    errdefer s.cancel();
    return .{ .ticket = job.ticket, .input = try copyInput(worker, job.input.*), .arena = worker };
}

pub fn accept(s: *Session, result: Completion) !bool {
    if (s.state != .building) return false;
    const units = s.state.building.units.values();
    if (!s.jobs.accept(units, result.ticket, result.code.bytes)) return false;
    errdefer s.cancel();
    const unit = &units[result.ticket.index];
    unit.state.done = try s.state.building.arena.allocator().dupe(u8, result.code.bytes);
    for (unit.relocations, result.code.rel32) |*r, offset| r.offset = offset;
    return true;
}

pub fn generate(s: *Session) !void {
    errdefer s.cancel();
    var worker = std.heap.ArenaAllocator.init(s.gpa);
    defer worker.deinit();
    while (try s.next(worker.allocator())) |job| {
        assert(try s.accept(try job.run()));
        _ = worker.reset(.retain_capacity);
    }
}

/// Caller owns the linked bytes, independently of the session.
pub fn finish(s: *Session) ![]u8 {
    return s.finishWithInputs(&.{}, &.{});
}

pub const LinkInput = objects.Input;

/// Borrow the current link inputs only for this call, even on a Zig cache hit.
pub fn finishWithInputs(s: *Session, direct: []const LinkInput, archives: []const LinkInput) ![]u8 {
    const attempt = switch (s.state) {
        .idle => return error.Idle,
        .discovering => return error.Pending,
        .relink => &s.committed.?,
        .building => |*a| a,
    };
    if (s.state == .building) {
        try s.jobs.finish(attempt.units.values());
        _ = attempt.pending.reset(.free_all);
    }
    errdefer s.cancel();
    const count = attempt.units.count();
    const atoms = try s.gpa.alloc(Atom, count + @as(usize, @intFromBool(attempt.tests != null)));
    defer s.gpa.free(atoms);
    if (attempt.tests != null) atoms[count] = try test_start.make(attempt.arena.allocator(), attempt.files.by_path.keys()[0], attempt.test_symbols);
    for (atoms[0..count], attempt.units.keys(), attempt.units.values()) |*atom, name, *u| {
        atom.* = .{
            .name = name,
            .file = u.file,
            .calls = u.relocations,
            .line = u.line,
            .code = u.state.done,
        };
    }
    const image = if (direct.len != 0 or archives.len != 0) linked: {
        const entry = attempt.entry orelse return error.UnsupportedLinkInput;
        var resolved = try objects.resolve(s.gpa, atoms, direct, archives, entry);
        defer resolved.deinit();
        break :linked try elf.linkWithData(s.gpa, resolved.atoms, resolved.data, entry);
    } else if (attempt.entry) |entry|
        try elf.link(s.gpa, atoms, entry)
    else
        try elf_relocatable.link(s.gpa, atoms, &.{});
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
    try s.generate();
    return s.finish();
}

test {
    _ = @import("import_tests.zig");
    _ = @import("revision_tests.zig");
    _ = @import("tests.zig");
}
