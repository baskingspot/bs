//! File-scope facts that can be checked before Sema runs. The graph stores
//! source identities, never AST nodes or declaration slots. An ordinary call
//! depends on a prototype; a folded constant depends on its initializer.

const std = @import("std");
const Cache = std.Build.Cache;
const Allocator = std.mem.Allocator;

const Graph = @import("dependency_graph").Graph;
const Ast = @import("frontend").Ast;
const import_path = @import("import_path");
const names = @import("names");

const Files = @import("Files.zig");
const Program = @import("Program.zig");
const Sema = @import("Sema.zig");

const ApplicationGraph = @This();
const Kind = enum { body, prototype, value, literal, namespace };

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
fn prototype(tree: *const Ast, decl: Program.Decl) ?Graph.Digest {
    const node = decl.src_node;
    if (tree.nodeTag(node) != .fn_decl) return null;
    var buf: [1]Ast.Node.Index = undefined;
    const proto = tree.fullFnProto(&buf, node).?;
    const result = proto.ast.return_type.unwrap() orelse return null;
    if (!primitive(tree, result) or tree.tokenTag(tree.firstToken(result) - 1) == .bang or
        proto.ast.align_expr != .none or proto.ast.addrspace_expr != .none or
        proto.ast.callconv_expr != .none or proto.ast.section_expr != .none) return null;
    // Parameter names belong to the body, not the calling convention.
    var h: Cache.HashHelper = .{};
    h.add(decl.is_pub);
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

fn imported(file: *const Files.File, decl: Program.Decl) ?[]const u8 {
    if (decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null or
        decl.linksection_body != null or decl.align_body != null or decl.addrspace_body != null) return null;
    const p = &file.program;
    const body = decl.value_body orelse return null;
    if (body.len != 2 or p.tag(body[0]) != .import or (p.result(body) catch return null) != body[0].toRef()) return null;
    const path = names.read(&p.zir, body[0].toRef(), null, &.{}) catch return null;
    return file.imports.get(path.start.import);
}

pub fn init(arena: Allocator, files: *const Files, saved: []const u8) !ApplicationGraph {
    var app: ApplicationGraph = .{};
    const g = &app.current;
    for (files.by_path.values()[0..files.observed]) |file| {
        if (!import_path.isMain(file.path)) continue;
        const p = &file.program;
        for (file.imports.keys(), file.imports.values()) |literal, path| {
            _ = try g.add(arena, identity(.literal, file, literal), digest(path));
        }
        for (p.decls.keys(), p.decls.values()) |name, decl| {
            if (prototype(&p.tree, decl)) |proto| {
                _ = try g.add(arena, identity(.body, file, name), digest(p.tree.getNodeSource(decl.src_node)));
                if (decl.linkage == .normal and p.inlineBody(decl) == null)
                    _ = try g.add(arena, identity(.prototype, file, name), proto);
            } else if (scalar(file, decl) != null) {
                _ = try g.add(arena, identity(.value, file, name), digest(p.tree.getNodeSource(decl.src_node)));
            } else if (imported(file, decl)) |path| {
                _ = try g.add(arena, identity(.namespace, file, name), digest(path));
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
    if (!import_path.isMain(file.path) or caller.instance.len != 0 or caller.enclosing != null or caller.callback_entry) return null;
    const id = identity(.body, file, file.program.zir.nullTerminatedString(caller.decl.name));
    return if (app.current.index(id) != null) id else null;
}

const Target = struct { file: *const Files.File, name: []const u8 };

/// A selector reads the import binding as well as the selected declaration.
/// Rebinding an alias can leave both old and new files in the source set.
fn resolve(g: *Graph, arena: Allocator, reader: u32, sema: *const Sema, path: names.Path) !?Target {
    if (path.explicit_container) return null;
    const caller = sema.caller.file;
    if (path.fields.len == 0 and path.start == .decl) return .{ .file = caller, .name = path.start.decl };
    if (path.fields.len != 1) return null;
    const dep, const target = switch (path.start) {
        .decl => |name| .{ identity(.namespace, caller, name), imported(caller, caller.program.decls.get(name) orelse return null) orelse return null },
        .import => |literal| .{ identity(.literal, caller, literal), caller.imports.get(literal) orelse return null },
    };
    const file = sema.files.by_path.get(target) orelse return null;
    if (!(file.program.decls.get(path.fields[0]) orelse return null).is_pub) return null;
    try g.depend(arena, reader, g.index(dep) orelse return null);
    return .{ .file = file, .name = path.fields[0] };
}

pub fn record(app: *ApplicationGraph, arena: Allocator, id: Graph.Digest, sema: *const Sema) !bool {
    if (sema.observed_position or sema.files.reads_output_mode or sema.queries.items.len != 0 or
        sema.evaluation.queries.items.len != 0 or sema.evaluations.items.len != 0 or
        sema.imports.items.len != 0 or sema.reads.items.len != 0) return false;
    const g = &app.current;
    const reader = g.index(id).?;
    for (sema.bindings.items) |binding| {
        const dep = &binding.dependency;
        if (dep.kind != .call or dep.inferred_source != null or dep.scope != .lexical or
            binding.decl.enclosing != null or binding.decl.instance.len != 0) return false;
        const target = try resolve(g, arena, reader, sema, dep.target orelse return false) orelse return false;
        if (binding.decl.file != target.file or !std.mem.eql(u8, target.name, target.file.program.zir.nullTerminatedString(binding.decl.decl.name))) return false;
        const fact = g.index(identity(.prototype, target.file, target.name)) orelse return false;
        try g.depend(arena, reader, fact);
    }
    for (sema.scalars.items) |obs| {
        if (obs.read.source != .constant) return false;
        const target = try resolve(g, arena, reader, sema, obs.read.target) orelse return false;
        const file = target.file;
        var name = target.name;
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
