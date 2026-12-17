//! The import closure of the requested root, in discovery order. A file arena can be
//! shared by the committed revision and its one in-flight successor.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Diagnostic = @import("diagnostic").Diagnostic;
const import_path = @import("import_path");

const Program = @import("Program.zig");

pub const Source = @import("source").Source;

const Files = @This();
pub const Inputs = std.StringHashMapUnmanaged([:0]const u8);
pub const root = "root.zig";

by_path: std.array_hash_map.String(*File),
parsed: usize,

pub const empty: Files = .{ .by_path = .empty, .parsed = 0 };

pub const File = struct {
    arena: std.heap.ArenaAllocator,
    path: []const u8,
    program: Program,
    // A reused importer can outlive any of its targets. Cache paths, never files.
    imports: std.array_hash_map.String([]const u8),
    symbols: []const []const u8,

    fn parse(gpa: Allocator, path: []const u8, source: [:0]const u8, failure: *?Diagnostic) !*File {
        var arena = std.heap.ArenaAllocator.init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const file = try a.create(File);
        file.path = try a.dupe(u8, path);
        file.program = try Program.parse(gpa, a, path, try a.dupeSentinel(u8, source, 0), failure);
        errdefer file.program.deinit(gpa);
        file.imports = .empty;
        try file.imports.ensureTotalCapacity(a, file.program.imports.len);
        for (file.program.imports) |literal| {
            // The package supplies builtin, but we cannot bind its members yet.
            if (std.mem.eql(u8, literal, "builtin")) continue;
            const resolved = import_path.resolve(a, file.path, literal) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.UnsupportedImport,
            };
            file.imports.putAssumeCapacity(literal, resolved);
        }
        const decls = &file.program.decls;
        const symbols = try a.alloc([]const u8, decls.count());
        for (symbols, decls.keys(), decls.values()) |*symbol, name, decl| {
            symbol.* = if (decl.linkage == .normal) try a.print("{s}:{s}", .{ path, name }) else name;
        }
        file.symbols = symbols;
        file.arena = arena;
        return file;
    }
};

pub const Decl = struct {
    file: *const File,
    index: usize,

    pub fn symbol(d: Decl) []const u8 {
        return d.file.symbols[d.index];
    }

    pub fn isExtern(d: Decl) bool {
        return d.file.program.decls.values()[d.index].linkage == .@"extern";
    }
};

/// Resolve again on a hit: an edit outside the caller can redirect its
/// import or hide a previously public declaration. Rebase both names onto
/// the current files before the previous snapshot is released.
pub fn bind(files: *const Files, caller: *const File, call: *Program.Target) !Decl {
    const file = if (call.owner) |owner| imported: {
        const literal = try caller.program.importPath(owner);
        const path = caller.imports.get(literal) orelse return error.UnsupportedImport;
        call.owner = caller.program.decls.getEntry(owner).?.key_ptr.*;
        break :imported files.by_path.get(path) orelse return error.MissingFile;
    } else caller;
    const decls = &file.program.decls;
    const index = decls.getIndex(call.name) orelse return error.UnknownFunction;
    if (file != caller and !decls.values()[index].is_pub) return error.PrivateFunction;
    call.name = decls.keys()[index];
    return .{ .file = file, .index = index };
}

pub fn checkPath(path: []const u8) !void {
    if (std.mem.findAny(u8, path, "/\\:\x00") != null or !std.mem.endsWith(u8, path, ".zig")) return error.UnsupportedImport;
}

pub fn observe(files: *Files, gpa: Allocator, arena: Allocator, path: []const u8, bytes: [:0]const u8, previous: *const Files, failure: *?Diagnostic) ![]const []const u8 {
    try files.by_path.ensureUnusedCapacity(arena, 1);
    const file = reuse: {
        if (previous.by_path.get(path)) |prev| {
            if (std.mem.eql(u8, bytes, prev.program.tree.source)) break :reuse prev;
        }
        files.parsed += 1;
        break :reuse try File.parse(gpa, path, bytes, failure);
    };
    files.by_path.putAssumeCapacity(file.path, file);
    return file.imports.values();
}

pub fn releaseExcept(files: *const Files, keep: *const Files) void {
    for (files.by_path.values()) |file| {
        if (keep.by_path.get(file.path) != file) {
            const arena = file.arena;
            file.program.deinit(arena.child_allocator);
            arena.deinit();
        }
    }
}
