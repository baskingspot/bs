//! Recover a witness only after a layout consumer failed. Reading field ZIR
//! must not resolve another declaration, request an import or compute a layout.

const std = @import("std");

const Diagnostic = @import("diagnostic").Diagnostic;
const expression_site = @import("expression_site");
const frontend = @import("frontend");
const Ast = frontend.Ast;
const Inst = frontend.Zir.Inst;
const namespace = @import("local_namespace");

const File = @import("Files.zig").File;
const Program = @import("Program.zig");
const Sema = @import("Sema.zig");

const LayoutLoop = @This();

path: [64]Edge = undefined,
remaining: usize = 1024,

const Edge = struct {
    owner: Inst.Index,
    name: []const u8,
    site: Ast.Node.Index,
    why: []const u8,
};

pub fn candidate(err: anyerror) bool {
    return switch (err) {
        error.UnsupportedSignature, error.UnsupportedDeclaration, error.UnsupportedExpression, error.ExpressionTooDeep, error.ExpectedName => true,
        else => false,
    };
}

fn identifier(tree: Ast, node: Ast.Node.Index) ?[]const u8 {
    if (tree.nodeTag(node) != .identifier) return null;
    return tree.tokenSlice(tree.nodeMainToken(node));
}

pub fn root(p: *const Program, node: Ast.Node.Index) ?[]const u8 {
    const tree = p.tree;
    var buf: [2]Ast.Node.Index = undefined;
    if (tree.builtinCallParams(&buf, node)) |args| {
        const op = tree.tokenSlice(tree.nodeMainToken(node));
        if (args.len == 1 and (std.mem.eql(u8, op, "@sizeOf") or std.mem.eql(u8, op, "@alignOf") or std.mem.eql(u8, op, "@bitSizeOf"))) return identifier(tree, args[0]);
    }
    if (tree.fullStructInit(&buf, node)) |init| return identifier(tree, init.ast.type_expr.unwrap() orelse return null);
    if (tree.nodeTag(node) == .field_access) {
        var base = tree.nodeData(node).node_and_token[0];
        while (tree.nodeTag(base) == .field_access) base = tree.nodeData(base).node_and_token[0];
        if (tree.builtinCallParams(&buf, base)) |args| {
            if (args.len == 1 and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(base)), "@typeInfo")) return identifier(tree, args[0]);
        }
        const object = identifier(tree, base) orelse return null;
        const decl = p.decls.get(object) orelse return null;
        const variable = tree.fullVarDecl(decl.src_node) orelse return null;
        return identifier(tree, variable.ast.type_node.unwrap() orelse return null);
    }
    return null;
}

fn visit(w: *LayoutLoop, p: *const Program, name: []const u8, depth: usize) ?[]const Edge {
    const decl = p.decls.get(name) orelse return null;
    const owner = namespace.container(&p.zir, decl) orelse return null;
    for (w.path[0..depth], 0..) |edge, i| {
        if (edge.owner == owner) return w.path[i..depth];
    }
    if (depth == w.path.len) return null;
    return switch (p.data(owner).extended.opcode) {
        .struct_decl => w.fields(p, name, owner, depth, p.zir.getStructDecl(owner)),
        .union_decl => w.fields(p, name, owner, depth, p.zir.getUnionDecl(owner)),
        else => null,
    };
}

fn fields(w: *LayoutLoop, p: *const Program, name: []const u8, owner: Inst.Index, depth: usize, decl: anytype) ?[]const Edge {
    var buf: [2]Ast.Node.Index = undefined;
    const container = p.tree.fullContainerDecl(&buf, decl.src_node) orelse return null;
    var it = decl.iterateFields();
    for (container.ast.members) |member| {
        if (w.remaining == 0) return null;
        w.remaining -= 1;
        const field = p.tree.fullContainerField(member) orelse continue;
        const raw = it.next() orelse return null;
        const maybe_body: ?[]const Inst.Index = raw.type_body;
        var body = maybe_body orelse continue;
        var ty = p.result(body) catch continue;
        if (ty.toIndex()) |i| if (p.tag(i) == .block or p.tag(i) == .block_inline) {
            body = p.blockBody(i);
            ty = p.result(body) catch continue;
        };
        if (body.len > w.remaining) return null;
        w.remaining -= body.len;
        // A pointer breaks a storage dependency, but its type can still
        // require a size query, e.g. *[@sizeOf(S)]u8.
        for (body) |inst| {
            const why = switch (p.tag(inst)) {
                .size_of => "size query",
                .type_info => "type information query",
                .align_of => "alignment query",
                .has_field => "field query",
                else => continue,
            };
            const node = expression_site.instruction(p.zir, decl.fields_baseline_src_node, inst.toRef()) orelse continue;
            var args_buf: [2]Ast.Node.Index = undefined;
            const args = p.tree.builtinCallParams(&args_buf, node) orelse continue;
            if (args.len == 0) continue;
            const target = identifier(p.tree, args[0]) orelse continue;
            const site = if (p.tag(inst) == .type_info) node else args[0];
            w.path[depth] = .{ .owner = owner, .name = name, .site = site, .why = why };
            if (w.visit(p, target, depth + 1)) |loop| return loop;
        }
        while (ty.toIndex()) |i| {
            if (p.tag(i) != .optional_type) break;
            ty = p.data(i).un_node.operand;
        }
        const target = p.declName(ty) catch continue;
        w.path[depth] = .{ .owner = owner, .name = name, .site = field.ast.type_expr.unwrap() orelse continue, .why = "field declared" };
        if (w.visit(p, target, depth + 1)) |loop| return loop;
    }
    return null;
}

pub fn diagnose(arena: std.mem.Allocator, file: *const File, name: []const u8) !?Diagnostic {
    var walk: LayoutLoop = .{};
    const loop = walk.visit(&file.program, name, 0) orelse return null;
    const prefix = try file.typePrefix(arena);
    const tree = file.program.tree;
    if (loop.len == 1) {
        const edge = loop[0];
        const message = try arena.print("type '{s}.{s}' depends on itself for {s} here", .{ prefix, edge.name, edge.why });
        return Sema.sourceDiagnostic(file, tree.nodeToSpan(edge.site), .{ .lowering = message });
    }
    var d = Diagnostic.forFile(file.path, .{ .lowering = try arena.print("dependency loop with length {d}", .{loop.len}) });
    const notes = try arena.alloc(Diagnostic.Note, loop.len + 1);
    for (loop, 0..) |edge, i| {
        const next = loop[(i + 1) % loop.len];
        const message = try arena.print("type '{s}.{s}' depends on type '{s}.{s}' for {s} here", .{ prefix, edge.name, prefix, next.name, edge.why });
        notes[i] = Sema.sourceNote(&d, file, tree.nodeToSpan(edge.site), message);
    }
    notes[loop.len] = .{ .file = null, .location = d.location, .span = d.span, .message = "eliminate any one of these dependencies to break the loop" };
    d.notes = notes;
    return d;
}

test "layout loop trims the incoming path and stops at pointers and the work bound" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var failure: ?Diagnostic = null;
    var p = try Program.parse(testing.allocator, arena.allocator(), "root.zig",
        \\const Head = struct { first: Leaf, second: Leaf, last: A };
        \\const Leaf = struct { back: ?*Head };
        \\const A = struct { next: ?B };
        \\const B = union { previous: A };
    , .{ .first = &failure });
    defer p.deinit();
    var walk: LayoutLoop = .{};
    try testing.expect(walk.visit(&p, "Leaf", 0) == null);
    const loop = walk.visit(&p, "Head", 0).?;
    try testing.expectEqual(2, loop.len);
    try testing.expectEqualStrings("A", loop[0].name);
    try testing.expectEqualStrings("B", loop[1].name);
    walk.remaining = 1;
    try testing.expect(walk.visit(&p, "Head", 0) == null);
}
