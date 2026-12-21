//! File-scope facts that can be checked before Sema runs. The graph stores
//! source identities, never AST nodes or declaration slots. An ordinary call
//! depends on a prototype; a folded constant depends on its initializer.

const std = @import("std");
const Cache = std.Build.Cache;
const Allocator = std.mem.Allocator;

const Graph = @import("dependency_graph").Graph;
const Ast = @import("frontend").Ast;
const import_path = @import("import_path");

const Files = @import("Files.zig");
const Program = @import("Program.zig");
const Sema = @import("Sema.zig");

const ApplicationGraph = @This();
const Kind = enum { body, prototype, value };

current: Graph = .{},
prior: Graph = .{},
recorded: bool = false,

fn identity(kind: Kind, file: *const Files.File, name: []const u8) Graph.Digest {
    var h: Cache.HashHelper = .{};
    h.addBytes("application");
    h.add(kind);
    h.addBytes(file.path);
    h.addBytes(name);
    return h.peekBin();
}

fn digest(bytes: []const u8) Graph.Digest {
    var h: Cache.HashHelper = .{};
    h.addBytes(bytes);
    return h.peekBin();
}

fn primitive(tree: *const Ast, node: Ast.Node.Index) bool {
    return tree.nodeTag(node) == .identifier and std.zig.primitives.isPrimitive(tree.getNodeSource(node));
}

/// Do not infer that a prototype is closed just because a particular call
/// had no type arguments. An error set or a named type can read other code.
fn prototype(tree: *const Ast, node: Ast.Node.Index) ?Graph.Digest {
    if (tree.nodeTag(node) != .fn_decl) return null;
    var buf: [1]Ast.Node.Index = undefined;
    const proto = tree.fullFnProto(&buf, node).?;
    const result = proto.ast.return_type.unwrap() orelse return null;
    if (!primitive(tree, result) or tree.tokenTag(tree.firstToken(result) - 1) == .bang or
        proto.ast.align_expr != .none or proto.ast.addrspace_expr != .none or
        proto.ast.callconv_expr != .none or proto.ast.section_expr != .none) return null;
    // Parameter names belong to the body, not the calling convention.
    var h: Cache.HashHelper = .{};
    h.addBytes(tree.getNodeSource(result));
    var it = proto.iterate(tree);
    while (it.next()) |param| {
        const ty = param.type_expr orelse return null;
        if (param.comptime_noalias != null or !primitive(tree, ty)) return null;
        h.addBytes(tree.getNodeSource(ty));
    }
    return h.peekBin();
}

/// Empty means a terminal value. Other identifiers have their own edges,
/// including aliases that refer to a later declaration.
fn scalar(file: *const Files.File, decl: Program.Decl) ?[]const u8 {
    if (decl.kind != .@"const" or decl.linkage != .normal) return null;
    const p = &file.program;
    const tree = &p.tree;
    const v = (tree.fullVarDecl(decl.src_node) orelse return null).ast;
    if (v.align_node != .none or v.addrspace_node != .none or v.section_node != .none) return null;
    if (v.type_node.unwrap()) |ty| if (!primitive(tree, ty)) return null;
    const value = v.init_node.unwrap() orelse return null;
    return switch (tree.nodeTag(value)) {
        .number_literal, .char_literal => "",
        .identifier => if (primitive(tree, value)) "" else blk: {
            // Quoted spellings can themselves be names of unrelated declarations.
            const ref = p.result(decl.value_body orelse return null) catch return null;
            const name = p.declName(ref) catch return null;
            break :blk if (name.len == 0) null else name;
        },
        else => null,
    };
}

pub fn init(arena: Allocator, files: *const Files, saved: []const u8) !ApplicationGraph {
    var app: ApplicationGraph = .{};
    const g = &app.current;
    for (files.by_path.values()[0..files.observed]) |file| {
        if (!import_path.isMain(file.path)) continue;
        const p = &file.program;
        for (p.decls.keys(), p.decls.values()) |name, decl| {
            if (prototype(&p.tree, decl.src_node)) |proto| {
                _ = try g.add(arena, identity(.body, file, name), digest(p.tree.getNodeSource(decl.src_node)));
                if (decl.linkage == .normal and p.inlineBody(decl) == null)
                    _ = try g.add(arena, identity(.prototype, file, name), proto);
            } else if (scalar(file, decl) != null) {
                _ = try g.add(arena, identity(.value, file, name), digest(p.tree.getNodeSource(decl.src_node)));
            }
        }
        for (p.decls.keys(), p.decls.values()) |name, decl| {
            const alias = scalar(file, decl) orelse continue;
            if (alias.len == 0) continue;
            const fact = g.index(identity(.value, file, alias)) orelse continue;
            try g.depend(arena, g.index(identity(.value, file, name)).?, fact);
        }
    }
    if (saved.len != 0) app.prior = Graph.restore(arena, saved, g) catch .{};
    return app;
}

pub fn key(app: *const ApplicationGraph, caller: Files.Decl) ?Graph.Digest {
    const file = caller.file;
    if (!import_path.isMain(file.path) or caller.instance.len != 0 or caller.enclosing != null) return null;
    const id = identity(.body, file, file.program.zir.nullTerminatedString(caller.decl.name));
    return if (app.current.index(id) != null) id else null;
}

pub fn record(app: *ApplicationGraph, arena: Allocator, id: Graph.Digest, sema: *const Sema) !bool {
    if (sema.observed_position or sema.files.reads_output_mode or sema.queries.items.len != 0 or
        sema.evaluation.queries.items.len != 0 or sema.evaluations.items.len != 0 or
        sema.imports.items.len != 0 or sema.reads.items.len != 0) return false;
    const file = sema.caller.file;
    const g = &app.current;
    const reader = g.index(id).?;
    for (sema.bindings.items) |binding| {
        const dep = &binding.dependency;
        if (dep.kind != .call or dep.inferred_source != null or dep.scope != .lexical or
            binding.decl.file != file or binding.decl.enclosing != null or binding.decl.instance.len != 0) return false;
        const path = dep.target orelse return false;
        if (path.start != .decl or path.fields.len != 0 or path.explicit_container) return false;
        const name = path.start.decl;
        if (!std.mem.eql(u8, name, file.program.zir.nullTerminatedString(binding.decl.decl.name))) return false;
        const fact = g.index(identity(.prototype, file, name)) orelse return false;
        try g.depend(arena, reader, fact);
    }
    for (sema.scalars.items) |obs| {
        const path = obs.read.target;
        if (obs.read.source != .constant or path.start != .decl or path.fields.len != 0 or path.explicit_container) return false;
        var name = path.start.decl;
        const fact = g.index(identity(.value, file, name)) orelse return false;
        for (0..Program.alias_limit) |_| {
            const decl = file.program.decls.get(name) orelse return false;
            name = scalar(file, decl) orelse return false;
            if (name.len == 0) break;
        } else return false;
        try g.depend(arena, reader, fact);
    }
    if (sema.bindings.items.len + sema.scalars.items.len == 0) return false;
    app.recorded = true;
    return true;
}

pub fn finish(app: *ApplicationGraph, scratch: Allocator, arena: Allocator) ![]const u8 {
    if (!app.recorded) return &.{};
    try app.current.inherit(scratch, &app.prior);
    return app.current.encode(arena);
}
