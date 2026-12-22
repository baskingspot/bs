//! A successful executable fixes a reachable set. Changes to observed values
//! can keep that set only if the affected bodies reproduce their outgoing
//! demands. The ordinary discovery queue handles every other edit.

const std = @import("std");
const Cache = std.Build.Cache;
const Digest = Cache.BinDigest;
const Allocator = std.mem.Allocator;

const Atom = @import("atom").Atom;
const Data = @import("atom").Data;
const TextReloc = @import("atom").TextReloc;
const atom_cache = @import("atom_cache");
const Diagnostic = @import("diagnostic").Diagnostic;
const Startup = @import("elf").Startup;
const import_path = @import("import_path");

const Comptime = @import("Comptime.zig");
const Locator = @import("DeclLocator.zig");
const Files = @import("Files.zig");
const LibraryClosure = @import("LibraryClosure.zig");
const LibraryInput = @import("LibraryInput.zig");
const Runtime = @import("math_symbols.zig").Runtime;
const Program = @import("Program.zig");
const Sema = @import("Sema.zig");
const ValueInputs = @import("ValueInputs.zig");
const x86 = @import("x86.zig");

const Inputs = struct {
    shape: Digest,
    values: []const Digest,

    // Slots are revision-local. The structural digest binds their order,
    // the complete module graph and all source bytes outside the slots.
    fn scan(arena: Allocator, files: *Files, entry: ?[]const u8, track: bool) !Inputs {
        var h: Cache.HashHelper = .{};
        h.addOptionalBytes(entry);
        h.addBytes(files.root_module);
        h.addListOfBytes(files.modules.keys());
        for (files.modules.values()) |module| {
            h.addBytes(module.root);
            h.addOptionalBytes(module.directory);
            h.addOptional(module.single_threaded);
            h.addListOfBytes(module.deps.keys());
            h.addListOfBytes(module.deps.values());
        }
        var values: std.ArrayList(Digest) = .empty;
        errdefer detach(files);
        for (files.by_path.values()[0..files.observed]) |file| {
            if (!import_path.isMain(file.path)) return error.UnsupportedInput;
            const p = &file.program;
            const input = try ValueInputs.scan(arena, p);
            h.addBytes(file.path);
            h.add(input.shape);
            h.add(input.facts.len);
            if (input.facts.len == 0) continue;
            if (input.facts.len > 64 - values.items.len) return error.TooManyInputs;
            if (track) {
                const slots = try arena.alloc(u8, p.tags.len);
                @memset(slots, 255);
                for (input.facts, values.items.len..) |fact, i| slots[fact.instruction] = @intCast(i);
                p.value_reads = .{ .bits = &files.observations.values, .slots = slots };
            }
            for (input.facts) |fact| {
                h.add(fact.instruction);
                try values.append(arena, fact.value);
            }
        }
        return .{ .shape = h.peekBin(), .values = values.items };
    }

    fn changes(old: Inputs, new: Inputs) !u64 {
        if (!std.meta.eql(old.shape, new.shape) or old.values.len != new.values.len) return error.InputChanged;
        var bits: u64 = 0;
        for (old.values, new.values, 0..) |a, b, i| {
            if (!std.meta.eql(a, b)) bits |= @as(u64, 1) << @intCast(i);
        }
        return bits;
    }
};

pub fn detach(files: *Files) void {
    for (files.by_path.values()[0..files.observed]) |file| file.program.value_reads = null;
}

const Reader = struct {
    values: u64,
    atom: usize,
    file: usize,
    decl: usize,
    before: usize,
    quota: u32,
    effects: Digest,
};

const Record = struct {
    inputs: Inputs,
    blocked: u64,
    readers: []const Reader,
    later: []const atom_cache.Input,
    entry: []const u8,
    startup: Startup,
    math: Runtime,
    data_exports: bool,
    image: atom_cache.Image,
    syntax_masks: []const u64,
};

pub const Recorder = struct {
    inputs: Inputs,
    eager: usize,
    readers: std.ArrayList(Reader) = .empty,
    visits: std.ArrayList(u64) = .empty,
    blocked: u64 = 0,
    pending: u64 = 0,
    before: ?usize = null,

    pub fn start(arena: Allocator, files: *Files, entry: ?[]const u8) !?Recorder {
        if (files.overlap != null or files.zon.count() != 0) return null;
        const inputs = try Inputs.scan(arena, files, entry, true);
        if (inputs.values.len == 0) return null;
        return .{ .inputs = inputs, .eager = files.observed };
    }

    // Namespace checks and global initializers have no independently
    // replaceable atom. An edit to one of their inputs must rediscover them.
    pub fn guard(r: *Recorder, files: *Files) void {
        r.blocked |= files.observations.values;
        files.observations.values = 0;
    }

    pub fn begin(r: *Recorder, files: *Files) void {
        r.guard(files);
        if (r.before == null) r.before = files.observed;
    }

    pub fn suspendBody(r: *Recorder, files: *Files) void {
        r.pending |= files.observations.values;
        files.observations.values = 0;
    }

    pub fn finishBody(r: *Recorder, arena: Allocator, sema: *const Sema, atom: usize, quota: u32, special_entry: bool) void {
        const files = sema.files;
        r.suspendBody(files);
        defer r.pending = 0;
        defer r.before = null;
        if (r.pending == 0) return;
        if (special_entry or !r.save(arena, sema, atom, quota)) r.blocked |= r.pending;
    }

    pub fn retryWriter(r: *Recorder, files: *Files, atom: usize) void {
        r.guard(files);
        if (r.readers.getLastOrNull()) |last| if (last.atom == atom) {
            r.blocked |= r.readers.pop().?.values;
        };
    }

    pub fn write(r: *const Recorder, out: *std.Io.Writer.Allocating, limit: usize, files: *const Files, entry: []const u8, startup: Startup, math: Runtime, data_exports: bool, image: atom_cache.Image) !void {
        if (files.embeds.count() != 0 or files.zon.count() != 0) return;
        var later: std.ArrayList(atom_cache.Input) = .empty;
        var blocked = r.blocked;
        var skip: usize = 0;
        var readers: std.ArrayList(Reader) = .empty;
        var cursor = r.eager;
        for (r.readers.items) |original| {
            if (original.atom >= image.atoms.len) {
                blocked |= original.values;
                continue;
            }
            var reader = original;
            for (files.by_path.keys()[cursor..original.before]) |path| if (generated(path)) {
                skip += 1;
            };
            reader.before -= r.eager + skip;
            cursor = original.before;
            try readers.append(out.allocator, reader);
        }
        if (readers.items.len == 0) return;
        var remaining: usize = LibraryClosure.source_limit;
        var masks: std.ArrayList(u64) = .empty;
        for (files.by_path.values()[r.eager..files.observed], r.eager..) |file, i| {
            if (generated(file.path)) continue;
            const bytes = file.program.tree.source;
            if (bytes.len > remaining) return;
            remaining -= bytes.len;
            try later.append(out.allocator, .{ .path = file.path, .len = @intCast(bytes.len), .digest = LibraryClosure.digest(bytes) });
            try masks.append(out.allocator, if (i < r.visits.items.len) r.visits.items[i] else 0);
        }
        try atom_cache.writeRecord(&out.writer, limit - out.written().len, Record{
            .inputs = r.inputs,
            .blocked = blocked,
            .readers = readers.items,
            .later = later.items,
            .syntax_masks = masks.items,
            .entry = entry,
            .startup = startup,
            .math = math,
            .data_exports = data_exports,
            .image = image,
        });
    }

    fn save(r: *Recorder, arena: Allocator, sema: *const Sema, atom: usize, quota: u32) bool {
        // A body that introduced a file could stop demanding it after an
        // edit. Do not issue that request until discovery confirms it.
        if (r.before.? != sema.files.observed) return false;
        const caller = sema.caller;
        const file = caller.file;
        const index = sema.files.by_path.getIndex(file.path) orelse return false;
        if (index >= r.eager or caller.enclosing != null or caller.instance.len != 0) return false;
        const slot = file.program.decls.getIndex(file.program.zir.nullTerminatedString(caller.decl.name)) orelse return false;
        const current = file.declaration(slot);
        if (!std.mem.eql(u8, current.symbol, caller.symbol) or !std.meta.eql(current.decl, caller.decl)) return false;
        r.visits.appendNTimes(arena, 0, sema.files.observed - r.visits.items.len) catch return false;
        r.readers.append(arena, .{
            .values = r.pending,
            .atom = atom,
            .file = index,
            .decl = slot,
            .before = r.before.?,
            .quota = quota,
            .effects = effects(sema, r) catch return false,
        }) catch return false;
        return true;
    }
};

fn generated(path: []const u8) bool {
    return std.mem.eql(u8, path, import_path.process_start) or std.mem.eql(u8, path, import_path.builtin);
}

// A call reads the callee's identity and specialization, not its code.
// Reconstructible argument encodings protect values hidden by a symbol.
fn demand(h: *Cache.HashHelper, sema: *const Sema, decl: Files.Decl, quota: u32) !void {
    h.addBytes(decl.file.path);
    h.addBytes(decl.symbol);
    h.add(quota);
    if (LibraryInput.key(sema.files, decl, sema.arena)) |key| {
        h.add(true);
        h.add(key);
        return;
    }
    h.add(false);
    const t = Locator.Target.capture(sema.arena, sema.files, decl) orelse return error.OpenInstance;
    h.add(t.locator.root);
    h.add(t.locator.member != null);
    if (t.locator.member) |member| {
        h.add(member.owner);
        h.add(member.slot);
        h.add(member.has_parent);
        h.add(member.has_file);
    }
    h.addBytes(t.arguments);
}

fn effects(sema: *const Sema, recorder: ?*Recorder) !Digest {
    const eval = sema.evaluation;
    if (sema.export_aliases.count() != 0 or eval.log.first != null or eval.templates.items.len != 0) return error.UnownedEffect;
    if (eval.reads_error_codes or sema.files.observations.error_codes) return error.ErrorCodeOrder;
    if (sema.output_facts.require_wait != null or sema.output_facts.joined != null) return error.OutputProof;
    var h: Cache.HashHelper = .{};
    h.add(@as(u3, @bitCast(sema.panic_use)));
    std.hash.autoHashStrat(&h.hasher, sema.output_facts, .Deep);
    var targets: std.ArrayList(Sema.Target) = .empty;
    try sema.orderedTargets(&targets);
    for (targets.items) |target| for (target) |ns| {
        if (ns.test_scope != null) return error.LocalScope;
        if (recorder) |r| r.visits.items[ns.file] |= r.pending;
        h.add(@as(u8, 1));
        h.addBytes(sema.files.by_path.keys()[ns.file]);
        h.add(@backingInt(ns.container));
        h.addOptionalBytes(ns.name);
    };
    h.add(@as(u8, 0));
    for (sema.reads.items) |read| {
        if (read.fact != .record) continue;
        const record = read.fact.record;
        if (!record.fileOwned() or record.inst == .main_struct_inst) continue;
        h.add(@as(u8, 1));
        h.addBytes(record.file);
        h.add(@backingInt(record.inst));
        h.addBytes(record.name);
    }
    h.add(@as(u8, 0));
    h.add(eval.queries.items.len);
    for (eval.queries.items) |decl| try demand(&h, sema, decl, 0);
    for ([_][]const Sema.Binding{ sema.bindings.items, sema.queries.items }, 0..) |bindings, kind| {
        h.add(bindings.len);
        for (bindings) |*binding| {
            const dep = &binding.dependency;
            if (dep.export_name != null or dep.require_outputs.len != 0) return error.OutputProof;
            h.add(std.meta.activeTag(dep.kind));
            h.add(dep.is_tls);
            h.add(dep.function_address);
            if (dep.kind == .call) {
                try demand(&h, sema, binding.decl, dep.instance_quota);
            } else if (kind == 0) switch (dep.kind) {
                .string => |str| {
                    if (str != .literal) return error.Embedded;
                    h.addOptionalBytes(if (dep.target != null) binding.decl.symbol else null);
                    // An unnamed literal can share another atom's address.
                    if (dep.target == null) h.addBytes(str.literal);
                },
                .literal_aggregate => |table| {
                    if (table.public != null or table.slots.len != 0) return error.UnownedData;
                    const name = if (dep.target != null) binding.decl.symbol else table.symbol;
                    h.addOptionalBytes(name);
                    if (name != null) h.addBytes(table.bytes);
                    h.add(table.alignment);
                    h.add(table.bytes.len);
                },
                .error_base, .error_strings => {},
                .math, .error_name => |name| h.addBytes(name),
                else => return error.UnownedData,
            };
        }
    }
    return h.peekBin();
}

/// Recheck readers at the point where they originally ran. A reader must
/// reproduce all its demands before the driver can observe the next input.
/// No tentative body, data or diagnostic is visible to ordinary discovery.
pub const Probe = struct {
    record: Record,
    changed: u64,
    atoms: []Atom,
    cells: []Data,
    buffered: Files.Inputs = .empty,
    syntax: std.StringHashMapUnmanaged(Program.Syntax) = .empty,
    remaining: usize = LibraryClosure.source_limit,
    cursor: usize = 0,
    reader: usize = 0,
    rebuilt: usize = 0,

    pub fn open(arena: Allocator, scratch: Allocator, files: *Files, entry: ?[]const u8, seed: LibraryClosure.Seed) !?Probe {
        if (files.overlap != null or files.zon.count() != 0 or seed.reached.len == 0) return null;
        const current = try Inputs.scan(scratch, files, entry, false);
        if (!std.mem.startsWith(u8, seed.reached, &current.shape)) return null;
        const record = try atom_cache.readRecord(Record, arena, seed.reached);
        const changed = try record.inputs.changes(current);
        if (changed & record.blocked != 0) return null;
        if (record.syntax_masks.len != record.later.len) return null;
        var covered: u64 = 0;
        for (record.readers, 0..) |r, i| {
            if (r.before > record.later.len) return null;
            if (i != 0) {
                const previous = record.readers[i - 1];
                if (r.before < previous.before or r.atom <= previous.atom) return null;
            }
            if (r.atom >= record.image.atoms.len or r.file >= files.observed) return null;
            if (r.decl >= files.by_path.values()[r.file].program.decls.count()) return null;
            covered |= r.values;
        }
        if (changed & ~covered != 0) return null;
        const tail: atom_cache.Image = if (seed.record.len == 0) .{ .atoms = &.{}, .data = &.{} } else blk: {
            if (seed.record.len < 2 * @sizeOf(Digest)) return null;
            break :blk (try atom_cache.Group.read(arena, seed.record[2 * @sizeOf(Digest) ..])).image;
        };
        return .{
            .record = record,
            .changed = changed,
            .atoms = try std.mem.concat(arena, Atom, &.{ record.image.atoms, tail.atoms }),
            .cells = try std.mem.concat(arena, Data, &.{ record.image.data, tail.data }),
        };
    }

    pub fn next(p: *const Probe) []const u8 {
        return p.record.later[p.cursor].path;
    }

    // A namespace visit predicts which syntax to fetch. Every file still
    // needs validation, and an unexpected import can parse its saved bytes.
    pub fn wantsSyntax(p: *const Probe) bool {
        return p.record.syntax_masks[p.cursor] & p.changed != 0;
    }

    pub fn observe(p: *Probe, scratch: Allocator, input: Files.Input, retained: ?Digest) !bool {
        const expected = p.record.later[p.cursor];
        const bytes = switch (input) {
            .bytes => |b| b,
            .syntax => |parsed| parsed.tree.source,
        };
        if (bytes.len != expected.len or bytes.len > p.remaining or !std.meta.eql(retained orelse LibraryClosure.digest(bytes), expected.digest)) return false;
        // The syntax columns outlive the session, but the wrapper can be
        // on the caller's stack. A plain byte supply lasts only this call.
        const source = if (input == .syntax) blk: {
            if (p.wantsSyntax()) try p.syntax.put(scratch, expected.path, input.syntax.*);
            break :blk bytes;
        } else if (retained != null) bytes else try scratch.dupeSentinel(u8, bytes, 0);
        try p.buffered.put(scratch, expected.path, source);
        p.remaining -= bytes.len;
        p.cursor += 1;
        return true;
    }

    pub fn advance(p: *Probe, gpa: Allocator, arena: Allocator, base: *const Files, builtin_source: [:0]const u8) !?[]const u8 {
        while (p.reader < p.record.readers.len) : (p.reader += 1) {
            const r = p.record.readers[p.reader];
            if (r.before > p.cursor) break;
            if (r.values & p.changed == 0) continue;
            try p.recheck(gpa, arena, base, builtin_source, r);
            p.rebuilt += 1;
        }
        if (p.cursor < p.record.later.len) return p.next();
        return null;
    }

    pub fn hit(p: *const Probe, seed: LibraryClosure.Seed) LibraryClosure.Hit {
        return .{
            .record = seed.record,
            .recent = seed.recent,
            .math = p.record.math,
            .group = .{
                .membership = null,
                .inputs = p.record.later,
                .literals = &.{},
                .runtime = @backingInt(p.record.math),
                .auxv = p.record.startup.auxv,
                .image = .{ .atoms = p.atoms, .data = p.cells },
            },
        };
    }

    fn supplied(p: *const Probe, path: []const u8) ?Files.Input {
        if (p.syntax.getPtr(path)) |parsed| return .{ .syntax = parsed };
        return .{ .bytes = p.buffered.get(path) orelse return null };
    }

    fn recheck(p: *Probe, gpa: Allocator, arena: Allocator, base: *const Files, builtin_source: [:0]const u8, r: Reader) !void {
        var storage = std.heap.ArenaAllocator.init(gpa);
        defer storage.deinit();
        const scratch = storage.allocator();
        var files = base.*;
        files.by_path = try base.by_path.clone(scratch);
        files.owners = try base.owners.clone(scratch);
        files.discovery = .{ .arena = scratch };
        files.retry = null;
        defer files.releaseExcept(gpa, base);
        const decl = files.by_path.values()[r.file].declaration(r.decl);
        const atom = &p.atoms[r.atom];
        if (!std.mem.eql(u8, decl.symbol, atom.name) or !std.mem.eql(u8, decl.file.path, atom.file)) return error.DeclarationChanged;
        var temporary = std.heap.ArenaAllocator.init(gpa);
        defer temporary.deinit();
        while (true) {
            defer _ = temporary.reset(.retain_capacity);
            const work = temporary.allocator();
            var batch: Files.Candidates = .{};
            // Spend the bounded batch on this reader's previous imports.
            // A new demand can still take the ordinary MissingFile path.
            for (p.record.later[0..p.cursor], 0..) |input, i| {
                if (p.record.syntax_masks[i] & r.values == 0) continue;
                if (files.by_path.contains(input.path)) continue;
                batch.items[batch.len] = .{ .path = input.path, .input = p.supplied(input.path).? };
                batch.len += 1;
                if (batch.len == batch.items.len) break;
            }
            files.candidates = .{ .batch = &batch, .gpa = gpa, .arena = scratch };
            var evaluation = Comptime.init(gpa, work, scratch);
            evaluation.budget.branches.raise(r.quota);
            var sema = Sema.init(work, scratch, &files, decl, &evaluation);
            const lowered = sema.analyze(null) catch |err| {
                if (err != error.MissingFile) return err;
                const need = files.missing.?;
                if (need.kind != .source or files.by_path.contains(need.path)) return error.DemandChanged;
                const input: Files.Input = if (std.mem.eql(u8, need.path, import_path.builtin))
                    .{ .bytes = builtin_source }
                else
                    p.supplied(need.path) orelse return error.DemandChanged;
                var diagnostic: ?Diagnostic = null;
                defer if (diagnostic) |d| d.deinit(gpa);
                try files.enqueue(scratch, need.path);
                try files.observe(gpa, scratch, input, &Files.empty, .{ .first = &diagnostic });
                if (diagnostic != null or files.zon.count() != 0) return error.DemandChanged;
                continue;
            };
            if (!std.meta.eql(r.effects, try effects(&sema, null))) return error.EffectsChanged;
            const code = try x86.emit(work, lowered);
            if (code.rel32.len != atom.calls.len or atom.calls.len != sema.bindings.items.len) return error.EffectsChanged;
            const calls = try arena.dupe(TextReloc, atom.calls);
            for (calls, code.rel32, sema.bindings.items) |*call, offset, binding| {
                call.offset = offset;
                const dep = binding.dependency;
                const bytes = switch (dep.kind) {
                    .string => |s| if (dep.target != null) blk: {
                        const text = try s.terminated(work);
                        break :blk text[0 .. text.len + 1];
                    } else continue,
                    .literal_aggregate => |t| if (dep.target == null and t.symbol == null) t.bytes else continue,
                    else => continue,
                };
                for (p.cells) |*cell| {
                    if (!std.mem.eql(u8, call.target, cell.name)) continue;
                    if (call.target_offset != 0 or cell.pointers.len != 0 or cell.kind != .rodata or cell.bytes.len != bytes.len) return error.StorageChanged;
                    if (!std.mem.eql(u8, cell.bytes, bytes)) cell.bytes = try arena.dupe(u8, bytes);
                    break;
                } else return error.StorageChanged;
            }
            atom.calls = calls;
            atom.code = try arena.dupe(u8, code.bytes);
            atom.rows = try arena.dupe(Atom.Row, code.rows);
            atom.undefined_rip = code.undefined_rip;
            try atom.validate();
            return;
        }
    }
};
