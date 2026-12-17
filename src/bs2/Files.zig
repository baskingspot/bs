//! The import closure of root.zig, in discovery order. A file arena can be
//! shared by the committed revision and its one in-flight successor.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Program = @import("Program.zig");

const Files = @This();

pub const Source = struct { path: []const u8, bytes: [:0]const u8 };
pub const Inputs = std.StringHashMapUnmanaged([:0]const u8);
pub const root = "root.zig";

by_path: std.array_hash_map.String(*File),
parsed: usize,

pub const empty: Files = .{ .by_path = .empty, .parsed = 0 };

pub const File = struct {
    arena: std.heap.ArenaAllocator,
    path: []const u8,
    program: Program,
    symbols: []const []const u8,

    fn parse(gpa: Allocator, path: []const u8, source: [:0]const u8) !*File {
        var arena = std.heap.ArenaAllocator.init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const file = try a.create(File);
        file.path = try a.dupe(u8, path);
        file.program = try Program.parse(gpa, a, try a.dupeSentinel(u8, source, 0));
        errdefer file.program.deinit(gpa);
        const decls = &file.program.decls;
        const symbols = try a.alloc([]const u8, decls.count());
        for (symbols, decls.keys(), decls.values()) |*symbol, name, decl| {
            symbol.* = if (decl.linkage == .@"export") name else try a.print("{s}:{s}", .{ path, name });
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
};

/// Resolve again on a hit: an edit outside the caller can redirect its
/// import or hide a previously public declaration. Rebase both names onto
/// the current files before the previous snapshot is released.
pub fn bind(files: *const Files, caller: *const File, call: *Program.Target) !Decl {
    const file = if (call.owner) |owner| imported: {
        const path = try caller.program.importPath(owner);
        call.owner = caller.program.decls.getEntry(owner).?.key_ptr.*;
        break :imported files.by_path.get(path) orelse return error.MissingFile;
    } else caller;
    const decls = &file.program.decls;
    const index = decls.getIndex(call.name) orelse return error.UnknownFunction;
    if (file != caller and !decls.values()[index].is_pub) return error.PrivateFunction;
    _ = try file.program.function(call.name);
    call.name = decls.keys()[index];
    return .{ .file = file, .index = index };
}

pub fn matches(files: *const Files, inputs: Inputs) bool {
    for (files.by_path.values()) |file| {
        const source = inputs.get(file.path) orelse return false;
        if (!std.mem.eql(u8, source, file.program.tree.source)) return false;
    }
    return true;
}

pub fn discover(files: *Files, gpa: Allocator, arena: Allocator, scratch: Allocator, inputs: Inputs, previous: *const Files) !void {
    var queue: std.array_hash_map.String(void) = .empty;
    try queue.put(scratch, root, {});
    var i: usize = 0;
    while (i < queue.count()) : (i += 1) {
        const path = queue.keys()[i];
        if (std.mem.findAny(u8, path, "/\\:\x00") != null or !std.mem.endsWith(u8, path, ".zig")) return error.UnsupportedImport;
        const source = inputs.get(path) orelse return error.MissingFile;
        try files.by_path.ensureUnusedCapacity(arena, 1);
        const file = reuse: {
            if (previous.by_path.get(path)) |prev| {
                if (std.mem.eql(u8, source, prev.program.tree.source)) break :reuse prev;
            }
            files.parsed += 1;
            break :reuse try File.parse(gpa, path, source);
        };
        files.by_path.putAssumeCapacity(file.path, file);
        for (file.program.imports) |dep| try queue.put(scratch, dep, {});
    }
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
