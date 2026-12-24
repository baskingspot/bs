//! compiler_rt's functions as LLVM optimizes them, for the programs that bs's
//! own backend compiles. Upstream Zig builds compiler_rt in ReleaseFast for a
//! Debug program too; a program whose time goes to `@exp` or `@sin` shows it.
//!
//! Analysis, CodeGen and the caches do not know: they go on with the code
//! that bs's backend makes of compiler_rt. The link swaps in LLVM's
//! (`Atom.Swaps`), so what resolves to compiler_rt is decided as before, and
//! where LLVM is missing or cannot compile a function, bs's code stays.
//!
//! Each function that a program asks for is compiled once per bs, LLVM, CPU
//! and code options, with everything it calls, to code that has nothing to
//! relocate, and kept in the global cache with the hashes of the files it was
//! compiled from. A build asks while it analyzes, so that LLVM runs beside
//! it, and waits when it links. Each is compiled alone, since LLVM orders
//! functions and blocks by what else its input has: a program must not depend
//! on what others were built before it.

const std = @import("std");
const elf = std.elf;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const Builtin = @import("Builtin.zig");
const cache = @import("cache.zig");
const compilation = @import("compilation.zig");
const exports = @import("compiler_rt_exports.zig").exports;
const Frontend = @import("Frontend.zig");
const Incremental = @import("Incremental.zig");
const Atom = @import("link/Atom.zig");
const Code = Atom.Code;
const ElfInput = @import("link/ElfInput.zig");
const ElfObject = @import("link/ElfObject.zig");
const LlvmTools = @import("LlvmTools.zig");
const options_mod = @import("options.zig");
const Release = @import("Release.zig");
const ToolRecord = @import("ToolRecord.zig");
const Entry = ToolRecord.Entry;
const Zcu = @import("Zcu.zig");

const RtCode = @This();

/// The build's, with an arena of the worker's.
init: std.process.Init,
job: *const compilation.Job,
/// `identity`'s.
id: cache.Hash,
arena: std.heap.ArenaAllocator,
worker: ?Io.Future(void),
mutex: Io.Mutex,
/// Whether `worker` will still look at `queue`.
working: bool,
/// The keys asked for that the worker has not taken.
queue: std.ArrayList([]const u8),
/// `known`'s, once something asked.
by_symbol: std.AutoHashMapUnmanaged(Atom.SymbolKey, []const u8),
/// The keys asked for, for whoever asks.
asked: std.StringHashMapUnmanaged(void),

// The worker's.
start_ns: i96,
/// `Incremental.compilationKey`'s, which names this bs.
seed: ?cache.Hash,
functions: std.StringHashMapUnmanaged(Function),
files: std.StringHashMapUnmanaged(File),

/// `code` is empty if LLVM's cannot stand in for bs's.
const Function = struct { code: Code, sources: []const Source };

/// A file that code was compiled from, and its contents' hash then.
const Source = struct { path: []const u8, hash: cache.Hash };

/// A source as the file system has it now.
const File = struct { stat: Io.File.Stat, hash: ?cache.Hash };

/// Names what makes LLVM's code for `opts` besides compiler_rt's sources, or
/// null if a program with them keeps bs's.
pub fn identity(arena: Allocator, io: Io, environ: *const std.process.Environ.Map, opts: *const options_mod.Options) !?cache.Hash {
    if (opts.bs_target != .x86_64_linux or opts.throughLlvm() or opts.c_only) return null;
    const tools = try LlvmTools.identity(arena, io, environ) orelse return null;
    return cache.hash(0, try std.mem.concat(arena, u8, &.{ std.mem.asBytes(&tools), opts.cpu.model.name, "\x00", std.mem.sliceAsBytes(&opts.cpu.features.ints), try arena.print("{any}", .{opts.code.runtime()}) }));
}

/// `id` is `identity`'s.
pub fn create(init: std.process.Init, job: *const compilation.Job, id: cache.Hash) !*RtCode {
    const r = try init.gpa.create(RtCode);
    r.* = .{ .init = init, .job = job, .id = id, .arena = .init(init.gpa), .worker = null, .mutex = .init, .working = false, .queue = .empty, .by_symbol = .empty, .asked = .empty, .seed = null, .start_ns = Io.Clock.real.now(init.io).toNanoseconds(), .functions = .empty, .files = .empty };
    r.init.arena = &r.arena;
    return r;
}

/// The keys that can be asked for (`Zcu.compilerRtKey`), by symbol: what
/// compiler_rt exports.
pub fn known(r: *RtCode) !*const std.AutoHashMapUnmanaged(Atom.SymbolKey, []const u8) {
    if (r.by_symbol.count() != 0) return &r.by_symbol;
    const arena = r.arena.allocator();
    try r.by_symbol.ensureTotalCapacity(arena, exports.len);
    for (exports) |e| {
        var buf: [128]u8 = undefined;
        const key = Zcu.compilerRtKey(&buf, e[1], e[2]);
        const gop = r.by_symbol.getOrPutAssumeCapacity(.fromName(key));
        if (!gop.found_existing) gop.value_ptr.* = try arena.dupe(u8, key);
    }
    return &r.by_symbol;
}

pub fn destroy(r: *RtCode) void {
    const gpa = r.init.gpa;
    if (r.worker) |*w| w.cancel(r.init.io);
    r.queue.deinit(gpa);
    r.asked.deinit(gpa);
    r.arena.deinit();
    gpa.destroy(r);
}

/// Has the code of those of the compiler_rt functions `keys` that are
/// `known` loaded or compiled in the background.
pub fn ask(r: *RtCode, keys: []const []const u8) !void {
    const gpa = r.init.gpa;
    const io = r.init.io;
    var new: std.ArrayList([]const u8) = .empty;
    defer new.deinit(gpa);
    for (keys) |k| {
        const key = (try r.known()).get(.fromName(k)) orelse continue;
        if ((try r.asked.getOrPut(gpa, key)).found_existing) continue;
        try new.append(gpa, key);
    }
    if (new.items.len == 0) return;
    const start = start: {
        r.mutex.lockUncancelable(io);
        defer r.mutex.unlock(io);
        try r.queue.appendSlice(gpa, new.items);
        defer r.working = true;
        break :start !r.working;
    };
    if (!start) return;
    // One that stopped looking at the queue is done.
    if (r.worker) |*w| w.await(io);
    r.worker = io.concurrent(work, .{r}) catch w: {
        work(r);
        break :w null;
    };
}

/// What a link of `len` atoms swaps: `atoms` are the `known` functions among
/// them, at `indexes`. Waits for their code. The caller adds the debug info
/// that its input wants (`Atom.Swaps.debug`).
pub fn swaps(r: *RtCode, arena: Allocator, len: usize, indexes: []const usize, atoms: []const Atom) !*Atom.Swaps {
    const keys = try arena.alloc([]const u8, atoms.len);
    for (keys, atoms) |*k, a| k.* = (try r.known()).get(a.key).?;
    try r.ask(keys);
    if (r.worker) |*w| w.await(r.init.io);
    const s = try arena.create(Atom.Swaps);
    s.* = try .init(arena, len);
    for (keys, indexes, atoms) |key, i, a| if (r.functions.get(key)) |f| {
        if (f.code.bytes.len != 0) try s.put(arena, i, a, f.code);
    };
    return s;
}

fn work(r: *RtCode) void {
    const io = r.init.io;
    while (true) {
        const keys = keys: {
            r.mutex.lockUncancelable(io);
            defer r.mutex.unlock(io);
            if (r.queue.items.len == 0) {
                r.working = false;
                return;
            }
            defer r.queue.clearRetainingCapacity();
            break :keys r.arena.allocator().dupe([]const u8, r.queue.items) catch &.{};
        };
        r.obtain(keys) catch |err| switch (err) {
            error.Canceled => io.recancel(),
            else => std.log.warn("compiler_rt's functions keep the code of bs's Debug backend: {t}", .{err}),
        };
    }
}

/// What LLVM made of one function.
const Compiled = struct { object: ?Object, sources: []const Source };

/// Its code, and the calls in it of other compiler_rt functions.
const Object = struct { code: []u8, alignment: std.mem.Alignment, calls: []const Call };

/// `value` is what the function's address is added to, less the field's.
const Call = struct { at: u32, addend: i64, key: []const u8 };

/// Fills `functions` for `wanted` and what they call.
fn obtain(r: *RtCode, wanted: []const []const u8) !void {
    const arena = r.arena.allocator();
    var compiled: std.StringHashMapUnmanaged(Compiled) = .empty;
    var keys = wanted;
    while (true) {
        var missing: std.ArrayList([]const u8) = .empty;
        for (keys) |key| {
            if (r.functions.contains(key) or compiled.contains(key)) continue;
            if (try r.load(key)) |f| try r.functions.put(arena, key, f) else {
                try compiled.put(arena, key, undefined);
                try missing.append(arena, key);
            }
        }
        if (missing.items.len == 0) break;
        try r.compile(missing.items, &compiled);
        var called: std.ArrayList([]const u8) = .empty;
        for (missing.items) |key| if (compiled.get(key).?.object) |o| for (o.calls) |c| try called.append(arena, c.key);
        keys = called.items;
    }
    var it = compiled.keyIterator();
    while (it.next()) |key| _ = try r.assemble(key.*, &compiled);
}

fn mergeSources(arena: Allocator, a: []const Source, b: []const Source) ![]const Source {
    var paths: std.StringHashMapUnmanaged(void) = .empty;
    var out: std.ArrayList(Source) = .empty;
    for ([_][]const Source{ a, b }) |list| for (list) |s| {
        if (!(try paths.getOrPut(arena, s.path)).found_existing) try out.append(arena, s);
    };
    return out.items;
}

/// Appends to `key`'s code that of the functions it calls, and keeps the
/// result here and in the cache.
fn assemble(r: *RtCode, key: []const u8, compiled: *const std.StringHashMapUnmanaged(Compiled)) !Function {
    if (r.functions.get(key)) |f| return f;
    const arena = r.arena.allocator();
    const own = compiled.get(key).?;
    var f: Function = .{ .code = .{ .bytes = "", .alignment = .@"1" }, .sources = own.sources };
    // Also what a function gets that calls itself through another.
    try r.functions.put(arena, key, f);
    if (own.object) |o| f.code = code: {
        var bytes: std.ArrayList(u8) = .empty;
        try bytes.appendSlice(arena, o.code);
        var alignment = o.alignment;
        var at: std.StringHashMapUnmanaged(usize) = .empty;
        for (o.calls) |c| {
            const gop = try at.getOrPut(arena, c.key);
            if (!gop.found_existing) {
                const callee = try r.assemble(c.key, compiled);
                f.sources = try mergeSources(arena, f.sources, callee.sources);
                if (callee.code.bytes.len == 0) break :code f.code;
                alignment = alignment.max(callee.code.alignment);
                try bytes.appendNTimes(arena, 0xcc, callee.code.alignment.forward(bytes.items.len) - bytes.items.len);
                gop.value_ptr.* = bytes.items.len;
                try bytes.appendSlice(arena, callee.code.bytes);
            }
            std.mem.writeInt(i32, bytes.items[c.at..][0..4], @intCast(@as(i64, @intCast(gop.value_ptr.*)) + c.addend - c.at), .little);
        }
        break :code .{ .bytes = bytes.items, .alignment = alignment };
    };
    r.save(key, f) catch |err| switch (err) {
        error.Canceled, error.OutOfMemory => |e| return e,
        // The next build compiles it again.
        else => {},
    };
    try r.functions.put(arena, key, f);
    return f;
}

/// Compiles `keys`, each alone and as many at once as there are CPUs.
fn compile(r: *RtCode, keys: []const []const u8, compiled: *std.StringHashMapUnmanaged(Compiled)) !void {
    const arena = r.arena.allocator();
    const io = r.init.io;
    var errors: Io.Writer.Allocating = .init(arena);
    const tools = LlvmTools.find(arena, io, r.init.environ_map, &errors.writer) catch |err| {
        if (err == error.NoLlvm) std.log.warn("{s}", .{std.mem.trimEnd(u8, errors.written(), "\n")});
        return err;
    };
    const root = try Builtin.writeRoot(arena, io, try Io.Dir.path.join(arena, &.{ r.job.cache_dirs.global, "bs" }), "// Nothing: `Core.Options.rt_root` is the root.\n");
    const dir = try arena.print("{s}/bs/tmp", .{r.job.cache_dirs.global});
    try Io.Dir.cwd().createDirPath(io, dir);
    var nonce: [8]u8 = undefined;
    io.random(&nonce);
    var tasks: Tasks = .{ .r = r, .tools = tools, .keys = keys, .root = root, .base = try arena.print("{s}/rt-{x}", .{ dir, &nonce }), .results = try arena.alloc(anyerror!Compiled, keys.len), .next = .init(0) };
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (1..@min(keys.len, std.Thread.getCpuCount() catch 1)) |_| group.concurrent(io, Tasks.run, .{&tasks}) catch break;
    Tasks.run(&tasks);
    try group.await(io);
    for (keys, tasks.results) |key, c| try compiled.put(arena, key, try c);
}

const Tasks = struct {
    r: *RtCode,
    tools: LlvmTools,
    keys: []const []const u8,
    /// The path of the program's root file.
    root: []const u8,
    /// A path that the names of temporary files extend.
    base: []const u8,
    results: []anyerror!Compiled,
    next: std.atomic.Value(usize),

    fn run(t: *Tasks) void {
        while (true) {
            const i = t.next.fetchAdd(1, .monotonic);
            if (i >= t.keys.len) return;
            t.results[i] = t.one(i);
        }
    }

    fn one(t: *Tasks, i: usize) !Compiled {
        const io = t.r.init.io;
        const gpa = t.r.init.gpa;
        const cwd = Io.Dir.cwd();
        const out = t.r.arena.allocator();
        var options = try Release.runtimeOptions(t.r.init, t.r.job, t.root);
        options.rt_root = t.keys[i];
        var host: Release.Host = .{ .arena = out };
        const ir = try Release.emit(t.r.init, t.r.job, &host, options) orelse
            return .{ .object = null, .sources = try t.r.sourcesOf(host.sources.items) };
        defer gpa.free(ir);

        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        const arena = scratch.allocator();
        const source = try arena.print("{s}.{d}.ll", .{ t.base, i });
        const path = try arena.print("{s}.{d}.o", .{ t.base, i });
        try cwd.writeFile(io, .{ .sub_path = source, .data = ir });
        var errors: Io.Writer.Allocating = .init(arena);
        // An LLVM that failed leaves the IR, which its error names.
        t.tools.optimize(arena, io, source, path, .{ .static = false, .sections = true, .small = false }, &errors.writer) catch |err| {
            if (err != error.Canceled) std.log.warn("{s}", .{std.mem.trimEnd(u8, errors.written(), "\n")});
            return err;
        };
        defer cwd.deleteFile(io, path) catch {}; // ziglint-ignore: Z026 -- a leftover file in the cache is harmless
        try cwd.deleteFile(io, source);
        const bytes = try cwd.readFileAlloc(io, path, arena, .limited(1 << 30));
        const o = try parse(arena, bytes, t.keys[i]);
        return .{
            .object = if (o) |obj| .{ .code = try out.dupe(u8, obj.code), .alignment = obj.alignment, .calls = calls: {
                const calls = try out.dupe(Call, obj.calls);
                for (calls) |*c| c.key = try out.dupe(u8, c.key);
                break :calls calls;
            } } else null,
            .sources = try t.r.sourcesOf(host.sources.items),
        };
    }
};

/// The code and constants of an object that LLVM made of function `name`,
/// the function first, or null if they cannot go into one read-only atom:
/// they have variables or absolute addresses, or call something that is not
/// compiler_rt's.
fn parse(arena: Allocator, bytes: []const u8, name: []const u8) !?Object {
    const o = try ElfInput.parseObject(arena, name, bytes);
    const root = for (o.syms[o.first_global..]) |sym| {
        if (sym.st_shndx != elf.SHN_UNDEF and std.mem.eql(u8, o.symName(sym), name)) break sym;
    } else return null;
    if (root.st_shndx >= o.shdrs.len or root.st_value != 0) return null;
    var order: std.ArrayList(usize) = .empty;
    try order.append(arena, root.st_shndx);
    for ([_]bool{ true, false }) |code| for (o.shdrs, 0..) |sh, i| {
        if (i == root.st_shndx or sh.sh_flags & elf.SHF_ALLOC == 0 or sh.sh_size == 0) continue;
        if ((sh.sh_flags & elf.SHF_EXECINSTR != 0) != code) continue;
        if (sh.sh_flags & (elf.SHF_WRITE | elf.SHF_TLS) != 0 or sh.sh_type == elf.SHT_NOBITS) return null;
        try order.append(arena, i);
    };
    const places = try arena.alloc(?usize, o.shdrs.len);
    @memset(places, null);
    var out: std.ArrayList(u8) = .empty;
    var alignment: std.mem.Alignment = .@"1";
    for (order.items) |i| {
        const a: std.mem.Alignment = .fromByteUnits(@max(o.shdrs[i].sh_addralign, 1));
        alignment = alignment.max(a);
        try out.appendNTimes(arena, 0xcc, a.forward(out.items.len) - out.items.len);
        places[i] = out.items.len;
        try out.appendSlice(arena, o.sectionBytes(i));
    }
    var calls: std.ArrayList(Call) = .empty;
    for (order.items) |i| {
        if (o.rela_of[i] == 0) continue;
        for (std.mem.bytesAsSlice(elf.Elf64_Rela, o.sectionBytes(o.rela_of[i]))) |rel| {
            switch (@as(elf.R_X86_64, @fromBackingInt(rel.r_type()))) {
                .PC32, .PLT32 => {},
                else => return null,
            }
            const at = places[i].? + rel.r_offset;
            if (rel.r_sym() >= o.syms.len or at + 4 > out.items.len) return error.InvalidObject;
            const sym = o.syms[rel.r_sym()];
            if (sym.st_shndx == elf.SHN_UNDEF) {
                const e = Zcu.compilerRtExport(o.symName(sym)) orelse return null;
                var buf: [128]u8 = undefined;
                try calls.append(arena, .{ .at = @intCast(at), .addend = rel.r_addend, .key = try arena.dupe(u8, Zcu.compilerRtKey(&buf, e.file, e.decl)) });
                continue;
            }
            const place = if (sym.st_shndx < places.len) places[sym.st_shndx] orelse return null else return null;
            const to: i64 = @intCast(place + sym.st_value);
            std.mem.writeInt(i32, out.items[at..][0..4], @intCast(to + rel.r_addend - @as(i64, @intCast(at))), .little);
        }
    }
    return .{ .code = out.items, .alignment = alignment, .calls = calls.items };
}

// -- The cache ---------------------------------------------------------------

/// `<global cache>/bs/o/<hash>/rt`: this, `n` `Entry`s, their paths, and the
/// code, or none if the function keeps bs's. The cache's trimming takes it
/// for a program that `bs run` built.
const Header = extern struct {
    magic: [8]u8 = "BSRTC001".*,
    code_hash: cache.Hash,
    n: u32,
    paths_len: u32,
    code_len: u32,
    alignment: u32,
};

fn recordPath(r: *RtCode, key: []const u8) ![]const u8 {
    const arena = r.arena.allocator();
    if (r.seed == null) r.seed, _ = try Incremental.compilationKey(arena, r.init.io, &.{}, "", "");
    const name = cache.hash(0, try arena.print("{x}\x00{x}\x00{s}\x00{s}", .{ r.seed.?, r.id, r.job.zig_lib_dir, key }));
    return arena.print("{s}/bs/o/{x:0>32}/rt", .{ r.job.cache_dirs.global, name });
}

/// The function `save` kept, if it did and no file changed since.
fn load(r: *RtCode, key: []const u8) !?Function {
    const arena = r.arena.allocator();
    const io = r.init.io;
    const cwd = Io.Dir.cwd();
    const at = try r.recordPath(key);
    const rec = cwd.readFileAlloc(io, at, arena, .limited(1 << 28)) catch |err| switch (err) {
        error.Canceled, error.OutOfMemory => |e| return e,
        else => return null,
    };
    if (rec.len < @sizeOf(Header)) return null;
    const h = std.mem.bytesToValue(Header, rec[0..@sizeOf(Header)]);
    const paths_at = @sizeOf(Header) + @as(usize, h.n) * @sizeOf(Entry);
    const code_at = paths_at + h.paths_len;
    if (!std.mem.eql(u8, &h.magic, &(Header{ .code_hash = 0, .n = 0, .paths_len = 0, .code_len = 0, .alignment = 0 }).magic) or rec.len != code_at + h.code_len) return null;
    const code = rec[code_at..];
    if (cache.hash(0, code) != h.code_hash) return null;
    const entries = try arena.alloc(Entry, h.n);
    @memcpy(std.mem.sliceAsBytes(entries), rec[@sizeOf(Header)..paths_at]);
    const sources = try arena.alloc(Source, h.n);
    var rest: []const u8 = rec[paths_at..code_at];
    var changed = false;
    for (entries, sources) |*e, *s| {
        if (e.path_len > rest.len) return null;
        s.* = .{ .path = rest[0..e.path_len], .hash = e.hash };
        rest = rest[e.path_len..];
        const file = try r.stat(s.path) orelse return null;
        if (e.matches(file.stat)) continue;
        if (try r.hash(s.path, file) != e.hash) return null;
        e.* = ToolRecord.entry(file.stat, e.hash, e.path_len, r.start_ns);
        changed = true;
    }
    if (changed) {
        cache.writeReplace(io, cwd, at, &.{ rec[0..@sizeOf(Header)], std.mem.sliceAsBytes(entries), rec[paths_at..] }) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
    } else cache.setTimestamps(io, cwd, at, .{ .access_timestamp = .now, .modify_timestamp = .now }) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
    return .{ .code = .{ .bytes = code, .alignment = .fromByteUnits(h.alignment) }, .sources = sources };
}

fn save(r: *RtCode, key: []const u8, f: Function) !void {
    const arena = r.arena.allocator();
    const io = r.init.io;
    const cwd = Io.Dir.cwd();
    var paths: std.ArrayList(u8) = .empty;
    const entries = try arena.alloc(Entry, f.sources.len);
    for (f.sources, entries) |s, *e| {
        // A file that changed under the compiler: the next build compiles
        // again.
        const file = try r.stat(s.path) orelse return;
        if (try r.hash(s.path, file) != s.hash) return;
        e.* = ToolRecord.entry(file.stat, s.hash, s.path.len, r.start_ns);
        try paths.appendSlice(arena, s.path);
    }
    const h: Header = .{ .code_hash = cache.hash(0, f.code.bytes), .n = @intCast(entries.len), .paths_len = @intCast(paths.items.len), .code_len = @intCast(f.code.bytes.len), .alignment = @intCast(f.code.alignment.toByteUnits()) };
    const at = try r.recordPath(key);
    try cwd.createDirPath(io, Io.Dir.path.dirname(at).?);
    try cache.writeReplace(io, cwd, at, &.{ std.mem.asBytes(&h), std.mem.sliceAsBytes(entries), paths.items, f.code.bytes });
}

/// The files the compiler read, unless one has changed since.
fn sourcesOf(r: *RtCode, read: []const Release.Source) ![]const Source {
    const arena = r.arena.allocator();
    const out = try arena.alloc(Source, read.len);
    for (read, out) |f, *s| {
        const bytes = Io.Dir.cwd().readFileAlloc(r.init.io, f.path, r.init.gpa, .unlimited) catch |err| switch (err) {
            error.Canceled, error.OutOfMemory => |e| return e,
            else => "",
        };
        defer r.init.gpa.free(bytes);
        // A hash that no contents have.
        s.* = .{ .path = f.path, .hash = if (std.mem.eql(u8, &Frontend.hashSource(bytes), &f.hash)) cache.hash(0, bytes) else ~cache.hash(0, bytes) };
    }
    return out;
}

fn stat(r: *RtCode, p: []const u8) !?*File {
    const gop = try r.files.getOrPut(r.arena.allocator(), p);
    if (gop.found_existing) return gop.value_ptr;
    gop.value_ptr.* = .{ .stat = Io.Dir.cwd().statFile(r.init.io, p, .{}) catch |err| {
        r.files.removeByPtr(gop.key_ptr);
        return if (err == error.Canceled) error.Canceled else null;
    }, .hash = null };
    return gop.value_ptr;
}

fn hash(r: *RtCode, p: []const u8, file: *File) !cache.Hash {
    if (file.hash) |h| return h;
    const bytes = Io.Dir.cwd().readFileAlloc(r.init.io, p, r.init.gpa, .unlimited) catch |err| switch (err) {
        error.Canceled, error.OutOfMemory => |e| return e,
        else => return 0,
    };
    defer r.init.gpa.free(bytes);
    file.hash = cache.hash(0, bytes);
    return file.hash.?;
}

test "a function's code calls and loads within its blob, and is kept until a source changes" {
    const gpa = testing.allocator;
    const io = testing.io;
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try Io.Dir.path.join(arena, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    var environ: std.process.Environ.Map = .init(arena);
    const init: std.process.Init = .{ .minimal = undefined, .arena = &scratch, .gpa = gpa, .io = io, .environ_map = &environ, .preopens = .empty };
    var job: compilation.Job = undefined;
    job.cache_dirs = .{ .local = root, .global = root };
    job.zig_lib_dir = "lib";

    // call sinf; call sinf; add eax, [k]; ret
    const f: Atom.SymbolKey = .fromName("f");
    const k: Atom.SymbolKey = .fromName("k");
    const callee: Atom.SymbolKey = .fromName("import.sinf");
    const f_code = [_]u8{ 0xe8, 0, 0, 0, 0, 0xe8, 0, 0, 0, 0, 0x03, 0x05, 0, 0, 0, 0, 0xc3 };
    const constant = [_]u8{ 2, 0, 0, 0 };
    const f_atom: Atom = .{ .key = f, .name = "f", .section = .text, .alignment = .@"16", .bytes = &f_code, .targets = &.{ callee, k }, .relocs = &.{ .init(1, .x86_64_pc32, 0, -4), .init(6, .x86_64_pc32, 0, -4), .init(12, .x86_64_pc32, 1, -4) }, .zero_fill = 0, .unwind = .none };
    const k_atom: Atom = .{ .key = k, .name = "k", .section = .rodata, .alignment = .@"4", .bytes = &constant, .targets = &.{}, .relocs = &.{}, .zero_fill = 0, .unwind = .none };
    const symbols: ElfObject.Symbols = .{ .exports = &.{.{ .key = f, .name = "f" }}, .imports = &.{.{ .key = callee, .name = "sinf" }} };
    const object = try ElfObject.emit(arena, io, &.{ f_atom, k_atom }, .{ .entry = null }, symbols);
    const sinf_code = [_]u8{ 0xb8, 40, 0, 0, 0, 0xc3 };
    const f_object = (try parse(arena, object, "f")).?;
    try testing.expectEqual(2, f_object.calls.len);
    const sinf = f_object.calls[0].key;
    try testing.expectEqualStrings("compiler_rt:compiler_rt/sin.zig:sinf", sinf);

    try tmp.dir.writeFile(io, .{ .sub_path = "a.zig", .data = "one" });
    var compiled: std.StringHashMapUnmanaged(Compiled) = .empty;
    try compiled.put(arena, "f", .{ .object = f_object, .sources = &.{} });
    try compiled.put(arena, sinf, .{
        .object = .{ .code = try arena.dupe(u8, &sinf_code), .alignment = .@"32", .calls = &.{} },
        .sources = &.{.{ .path = try Io.Dir.path.join(arena, &.{ root, "a.zig" }), .hash = cache.hash(0, "one") }},
    });
    const first: *RtCode = try .create(init, &job, 1);
    defer first.destroy();
    const blob = (try first.assemble("f", &compiled)).code;
    try testing.expectEqual(.@"32", blob.alignment);
    const lands = struct {
        fn at(bytes: []const u8, field: usize) usize {
            return @intCast(@as(i64, @intCast(field + 4)) + std.mem.readInt(i32, bytes[field..][0..4], .little));
        }
    }.at;
    for ([_]usize{ 1, 6 }) |call| {
        const at = lands(blob.bytes, call);
        try testing.expect(std.mem.isAligned(at, 32));
        try testing.expectEqualStrings(&sinf_code, blob.bytes[at..][0..sinf_code.len]);
    }
    try testing.expectEqualStrings(&constant, blob.bytes[lands(blob.bytes, 12)..][0..4]);

    // Another build finds it, unless LLVM or a source, here the callee's, is
    // another.
    const again: *RtCode = try .create(init, &job, 1);
    defer again.destroy();
    try testing.expectEqualStrings(blob.bytes, (try again.load("f")).?.code.bytes);
    const other: *RtCode = try .create(init, &job, 2);
    defer other.destroy();
    try testing.expectEqual(null, try other.load("f"));
    try tmp.dir.writeFile(io, .{ .sub_path = "a.zig", .data = "two" });
    const edited: *RtCode = try .create(init, &job, 1);
    defer edited.destroy();
    try testing.expectEqual(null, try edited.load("f"));

    // What cannot be one read-only atom.
    var variable = k_atom;
    variable.section = .data;
    try testing.expectEqual(null, try parse(arena, try ElfObject.emit(arena, io, &.{ f_atom, variable }, .{ .entry = null }, symbols), "f"));
    var address = k_atom;
    address.alignment = .@"8";
    address.bytes = &@as([8]u8, @splat(0));
    address.targets = &.{f};
    address.relocs = &.{.init(0, .x86_64_abs64, 0, 0)};
    try testing.expectEqual(null, try parse(arena, try ElfObject.emit(arena, io, &.{ f_atom, address }, .{ .entry = null }, symbols), "f"));
    var foreign = symbols;
    foreign.imports = &.{.{ .key = callee, .name = "printf" }};
    try testing.expectEqual(null, try parse(arena, try ElfObject.emit(arena, io, &.{ f_atom, k_atom }, .{ .entry = null }, foreign), "f"));
}
