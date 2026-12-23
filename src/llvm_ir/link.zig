//! Links LLVM's objects into a static executable with bs's own ELF linker.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const Emit = @import("../Emit.zig");
const Atom = @import("../link/Atom.zig");
const SymbolKey = Atom.SymbolKey;
const Elf = @import("../link/Elf.zig");
const ElfInput = @import("../link/ElfInput.zig");

pub const Input = struct { name: []const u8, bytes: []const u8, archive: bool };

pub const Options = struct {
    /// The program's own object first, in link order.
    inputs: []const Input,
    /// compiler_rt's object, one section per function: only what the
    /// others reach is linked.
    compiler_rt: Input,
    entry: []const u8,
    /// What relative paths in debug info are relative to.
    comp_dir: []const u8,
};

pub const Result = union(enum) {
    /// Owned by `gpa`.
    image: []u8,
    /// Why the link failed, in `arena`.
    errors: []const []const u8,
};

/// Nothing but the inputs defines a name.
const Resolver = struct {
    pub fn zigExport(_: Resolver, _: []const u8) !?SymbolKey {
        return null;
    }

    pub fn rtExport(_: Resolver, name: []const u8) !?SymbolKey {
        return Emit.arrayBound(name);
    }

    pub fn importSym(_: Resolver, _: []const u8, _: bool) !?SymbolKey {
        return null;
    }

    pub fn weakImport(_: Resolver, _: []const u8) !?SymbolKey {
        return null;
    }

    pub fn copySym(_: Resolver, _: []const u8) !?SymbolKey {
        return null;
    }
};

pub fn link(gpa: Allocator, arena: Allocator, io: Io, options: Options) !Result {
    var in: ElfInput = .{ .arena = arena, .objects = .empty, .archives = .empty, .defs = .empty, .visibility = .empty, .commons = .empty, .groups = .empty, .undefs = .empty, .errors = .empty, .shared = false, .dynamic = false, .shared_libs = &.{}, .lld = false, .arch = .x86_64 };
    for (options.inputs) |i| if (i.archive) try in.addArchive(i.name, i.bytes, false) else try in.addObject(i.name, i.bytes);
    _ = try in.pull(&.{options.entry}, Resolver{});
    // After the archives, whose definitions come first.
    try in.addObject(options.compiler_rt.name, options.compiler_rt.bytes);
    const converted = try in.convert(Resolver{});
    if (in.errors.items.len != 0) return .{ .errors = in.errors.items };
    const entry = try in.lookup(options.entry) orelse
        return .{ .errors = try arena.dupe([]const u8, &.{try arena.print("the program does not export its entry point '{s}'", .{options.entry})}) };
    const entry_key: SymbolKey = .fromName("bs2.entry");

    const runtime = converted.object_starts[in.objects.items.len - 1];
    const atoms, const kept = try reachable(arena, converted.atoms, runtime);
    var symbols: std.ArrayList(Elf.LocalSymbol) = .empty;
    for (converted.symbols) |s| if (kept.contains(s.atom)) try symbols.append(arena, s);
    var diag: Elf.Diagnostic = .{};
    const image = Elf.emit(gpa, io, atoms, .{
        .entry = entry_key,
        .aliases = &.{.{ .key = entry_key, .target = entry.key, .addend = @intCast(entry.offset) }},
        .values = converted.values,
        .diag = &diag,
        .comp_dir = options.comp_dir,
        .local_symbols = symbols.items,
        .input_sections = converted.sections,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .errors = try arena.dupe([]const u8, &.{try arena.print("cannot link '{s}': {t}", .{ diag.atom, err })}) },
    };
    return .{ .image = image };
}

/// The atoms before `runtime`, and those after it that they reach, in order.
fn reachable(arena: Allocator, atoms: []const Atom, runtime: usize) !struct { []const Atom, std.AutoHashMapUnmanaged(SymbolKey, void) } {
    var defined: std.AutoHashMapUnmanaged(SymbolKey, usize) = .empty;
    for (atoms[runtime..], runtime..) |a, i| try defined.put(arena, a.key, i);
    var kept: std.AutoHashMapUnmanaged(SymbolKey, void) = .empty;
    var work: std.ArrayList(usize) = .empty;
    for (atoms[0..runtime], 0..) |a, i| {
        try kept.put(arena, a.key, {});
        try work.append(arena, i);
    }
    while (work.pop()) |i| for (atoms[i].targets) |t| {
        const at = defined.get(t) orelse continue;
        if (!(try kept.getOrPut(arena, t)).found_existing) try work.append(arena, at);
    };
    var out: std.ArrayList(Atom) = .empty;
    for (atoms) |a| if (kept.contains(a.key)) try out.append(arena, a);
    return .{ out.items, kept };
}
