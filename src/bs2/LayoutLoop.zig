//! Recover a witness only after a layout consumer failed. Reading field ZIR
//! must not resolve another declaration, request an import or compute a layout.

const std = @import("std");

const Diagnostic = @import("diagnostic").Diagnostic;
const expression_site = @import("expression_site");
const frontend = @import("frontend");
const Ast = frontend.Ast;
const Inst = frontend.Zir.Inst;
const namespace = @import("local_namespace");
const names = @import("names");

const File = @import("Files.zig").File;
const Program = @import("Program.zig");
const Sema = @import("Sema.zig");

const LayoutLoop = @This();

path: [64]Edge = undefined,
remaining: usize = 1024,
members: ?[]const Inst.Index = null,

const Edge = struct {
    kind: enum { layout, value, declared_type } = .layout,
    name: []const u8,
    site: Ast.Node.Index,
    why: ?[]const u8 = null,

    fn label(edge: Edge) []const u8 {
        return switch (edge.kind) {
            .layout => "type",
            .value => "value of declaration",
            .declared_type => "type of declaration",
        };
    }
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

fn lookup(w: *LayoutLoop, p: *const Program, name: []const u8) ?Program.Decl {
    const members = w.members orelse return p.decls.get(name);
    if (members.len > w.remaining) return null;
    w.remaining -= members.len;
    const i = (names.findMember(&p.zir, .checked, members, name) catch return null) orelse return null;
    return p.zir.getDeclaration(i);
}

fn value(w: *LayoutLoop, p: *const Program, name: []const u8, depth: usize) ?[]const Edge {
    for (w.path[0..depth], 0..) |edge, i| {
        if (edge.kind == .value and std.mem.eql(u8, edge.name, name)) return w.path[i..depth];
    }
    if (depth == w.path.len) return null;
    const decl = w.lookup(p, name) orelse return null;
    if (decl.kind != .@"const") return null;
    const tree = p.tree;
    const variable = tree.fullVarDecl(decl.src_node) orelse return null;
    const init = variable.ast.init_node.unwrap() orelse return null;
    var buf: [2]Ast.Node.Index = undefined;
    if (variable.ast.type_node.unwrap()) |ty| {
        if (depth + 2 > w.path.len) return null;
        const args = tree.builtinCallParams(&buf, ty) orelse return null;
        if (args.len != 1 or !std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(ty)), "@TypeOf")) return null;
        w.path[depth] = .{ .kind = .value, .name = name, .site = init };
        w.path[depth + 1] = .{ .kind = .declared_type, .name = name, .site = args[0] };
        return w.value(p, identifier(tree, args[0]) orelse return null, depth + 2);
    }
    var params: [1]Ast.Node.Index = undefined;
    if (tree.fullFnProto(&params, init)) |proto| {
        var node = proto.ast.return_type.unwrap() orelse return null;
        while (w.remaining > 0) : (w.remaining -= 1) {
            if (tree.nodeTag(node) == .optional_type) {
                node = tree.nodeData(node).node;
            } else if (tree.fullPtrType(node)) |ptr| {
                node = ptr.ast.child_type;
            } else break;
        }
        w.path[depth] = .{ .kind = .value, .name = name, .site = node };
        return w.value(p, identifier(tree, node) orelse return null, depth + 1);
    }
    // Only unconditional queries in the initializer require layout. A
    // pointer to an ordinary container needs its identity, not its fields.
    const body = decl.value_body orelse return null;
    return w.queries(p, name, depth, decl.src_node, body, .value);
}

fn visit(w: *LayoutLoop, p: *const Program, name: []const u8, depth: usize) ?[]const Edge {
    const decl = w.lookup(p, name) orelse return null;
    const owner = namespace.container(&p.zir, decl) orelse return null;
    for (w.path[0..depth], 0..) |edge, i| {
        if (edge.kind == .layout and std.mem.eql(u8, edge.name, name)) return w.path[i..depth];
    }
    if (depth == w.path.len) return null;
    return switch (p.data(owner).extended.opcode) {
        .struct_decl => w.fields(p, name, depth, p.zir.getStructDecl(owner)),
        .union_decl => w.fields(p, name, depth, p.zir.getUnionDecl(owner)),
        else => null,
    };
}

fn queries(w: *LayoutLoop, p: *const Program, name: []const u8, depth: usize, baseline: Ast.Node.Index, body: []const Inst.Index, kind: @FieldType(Edge, "kind")) ?[]const Edge {
    if (body.len > w.remaining) {
        w.remaining = 0;
        return null;
    }
    w.remaining -= body.len;
    for (body) |inst| {
        const why = switch (p.tag(inst)) {
            .size_of => "size query",
            .type_info => "type information query",
            .align_of => "alignment query",
            .has_field => "field query",
            else => continue,
        };
        const node = expression_site.instruction(p.zir, baseline, inst.toRef()) orelse continue;
        var args_buf: [2]Ast.Node.Index = undefined;
        const args = p.tree.builtinCallParams(&args_buf, node) orelse continue;
        if (args.len == 0) continue;
        const target = identifier(p.tree, args[0]) orelse continue;
        const site = if (p.tag(inst) == .type_info) node else args[0];
        w.path[depth] = .{ .kind = kind, .name = name, .site = site, .why = why };
        if (w.visit(p, target, depth + 1)) |loop| return loop;
    }
    return null;
}

fn fields(w: *LayoutLoop, p: *const Program, name: []const u8, depth: usize, decl: anytype) ?[]const Edge {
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
            // A conditional has no single result, but its condition still runs.
            ty = p.result(body) catch .none;
        };
        // A pointer breaks a storage dependency, but its type can still
        // require a size query, e.g. *[@sizeOf(S)]u8.
        if (w.queries(p, name, depth, decl.fields_baseline_src_node, body, .layout)) |loop| return loop;
        if (w.remaining == 0) return null;
        while (ty.toIndex()) |i| {
            if (p.tag(i) != .optional_type) break;
            ty = p.data(i).un_node.operand;
        }
        const site = field.ast.type_expr.unwrap() orelse continue;
        if (p.tree.fullPtrType(site)) |ptr| {
            const target = identifier(p.tree, ptr.ast.child_type) orelse continue;
            w.path[depth] = .{ .name = name, .site = ptr.ast.child_type };
            if (w.value(p, target, depth + 1)) |loop| return loop;
            continue;
        }
        const target = p.declName(ty) catch continue;
        w.path[depth] = .{ .name = name, .site = site, .why = "field declared" };
        if (w.visit(p, target, depth + 1)) |loop| return loop;
    }
    return null;
}

const EnumLoop = union(enum) {
    field: Ast.Span,
    member: struct { name: []const u8, use: Ast.Span, init: Ast.Span, query: Ast.Span },
};

// Only follow the first unconditional read in the failing field. A namespace
// declaration, unlike a tag (even a missing one), needs no field resolution.
fn enumLoop(p: *const Program, owner: Inst.Index, name: []const u8, body: []const Inst.Index, budget: usize) ?EnumLoop {
    const root_decl = p.decls.get(name) orelse return null;
    if (namespace.container(&p.zir, root_decl) != owner) return null;
    const decl = p.zir.getEnumDecl(owner);
    if (decl.decls.len > budget or body.len < 2) return null;
    const base = p.declName(body[0].toRef()) catch return null;
    const tree = p.tree;
    if (p.tag(body[1]) == .field_ptr_load) {
        if (!std.mem.eql(u8, base, name)) return null;
        const field = p.zir.extraData(Inst.Field, p.data(body[1]).pl_node.payload_index).data;
        if (field.lhs != body[0].toRef()) return null;
        const member = p.zir.nullTerminatedString(field.field_name_start);
        if ((names.findMember(&p.zir, .checked, decl.decls, member) catch return null) != null) return null;
        const node = expression_site.instruction(p.zir, decl.fields_baseline_src_node, body[1].toRef()) orelse return null;
        return .{ .field = tree.nodeToSpan(node) };
    }
    if (p.tag(body[0]) != .decl_val) return null;
    const index = (names.findMember(&p.zir, .checked, decl.decls, base) catch return null) orelse return null;
    const variable = tree.fullVarDecl(p.zir.getDeclaration(index).src_node) orelse return null;
    var query = variable.ast.type_node.unwrap() orelse return null;
    var remaining = budget - decl.decls.len;
    while (tree.nodeTag(query) == .field_access) {
        if (remaining == 0) return null;
        remaining -= 1;
        query = tree.nodeData(query).node_and_token[0];
    }
    var buf: [2]Ast.Node.Index = undefined;
    const args = tree.builtinCallParams(&buf, query) orelse return null;
    if (args.len != 1 or !std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(query)), "@typeInfo")) return null;
    if (!std.mem.eql(u8, identifier(tree, args[0]) orelse return null, name)) return null;
    return .{ .member = .{
        .name = base,
        .use = tree.tokenToSpan(p.data(body[0]).str_tok.src_tok.toAbsolute(tree.firstToken(decl.fields_baseline_src_node))),
        .init = tree.nodeToSpan(variable.ast.init_node.unwrap() orelse return null),
        .query = tree.nodeToSpan(query),
    } };
}

pub fn diagnoseEnum(arena: std.mem.Allocator, file: *const File, owner: Inst.Index, name: []const u8, body: []const Inst.Index) !?Diagnostic {
    const loop = enumLoop(&file.program, owner, name, body, 1024) orelse return null;
    const ty = try arena.print("{s}.{s}", .{ try file.typePrefix(arena), name });
    if (loop == .field) return Sema.sourceDiagnostic(file, loop.field, .{ .lowering = try arena.print("type '{s}' depends on itself for field usage here", .{ty}) });
    const m = loop.member;
    const member = try arena.print("{s}.{s}", .{ ty, m.name });
    var d = Diagnostic.forFile(file.path, .{ .lowering = "dependency loop with length 3" });
    d.notes = try arena.dupe(Diagnostic.Note, &.{
        Sema.sourceNote(&d, file, m.use, try arena.print("type '{s}' uses value of declaration '{s}' here", .{ ty, member })),
        Sema.sourceNote(&d, file, m.init, try arena.print("value of declaration '{s}' uses type of declaration '{s}' here", .{ member, member })),
        Sema.sourceNote(&d, file, m.query, try arena.print("type of declaration '{s}' depends on type '{s}' for type information query here", .{ member, ty })),
        .{ .file = null, .location = d.location, .span = d.span, .message = "eliminate any one of these dependencies to break the loop" },
    });
    return d;
}

pub fn diagnose(arena: std.mem.Allocator, file: *const File, name: []const u8) !?Diagnostic {
    var walk: LayoutLoop = .{};
    const loop = walk.visit(&file.program, name, 0) orelse return null;
    return render(arena, file, try file.typePrefix(arena), loop);
}

pub fn diagnoseValue(arena: std.mem.Allocator, file: *const File, name: []const u8) !?Diagnostic {
    var walk: LayoutLoop = .{};
    const loop = walk.value(&file.program, name, 0) orelse return null;
    return render(arena, file, try file.typePrefix(arena), loop);
}

pub fn diagnoseNested(arena: std.mem.Allocator, file: *const File, parent: Inst.Index, owner: Inst.Index) !?Diagnostic {
    const z = &file.program.zir;
    const members = z.typeDecls(parent);
    const name = namespace.declaringName(z, members, owner) orelse return null;
    var walk: LayoutLoop = .{ .members = members };
    const loop = walk.visit(&file.program, z.nullTerminatedString(name), 0) orelse return null;
    const outer = namespace.declaringName(z, z.typeDecls(.main_struct_inst), parent) orelse return null;
    return render(arena, file, try arena.print("{s}.{s}", .{ try file.typePrefix(arena), z.nullTerminatedString(outer) }), loop);
}

fn render(arena: std.mem.Allocator, file: *const File, prefix: []const u8, loop: []const Edge) !?Diagnostic {
    const tree = file.program.tree;
    if (loop.len == 1) {
        const edge = loop[0];
        const message = if (edge.why) |why|
            try arena.print("type '{s}.{s}' depends on itself for {s} here", .{ prefix, edge.name, why })
        else
            try arena.print("{s} '{s}.{s}' depends on itself here", .{ edge.label(), prefix, edge.name });
        return Sema.sourceDiagnostic(file, tree.nodeToSpan(edge.site), .{ .lowering = message });
    }
    var d = Diagnostic.forFile(file.path, .{ .lowering = try arena.print("dependency loop with length {d}", .{loop.len}) });
    const notes = try arena.alloc(Diagnostic.Note, loop.len + 1);
    for (loop, 0..) |edge, i| {
        const next = loop[(i + 1) % loop.len];
        const message = if (edge.why) |why|
            try arena.print("{s} '{s}.{s}' depends on type '{s}.{s}' for {s} here", .{ edge.label(), prefix, edge.name, prefix, next.name, why })
        else
            try arena.print("{s} '{s}.{s}' uses {s} '{s}.{s}' here", .{ edge.label(), prefix, edge.name, next.label(), prefix, next.name });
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
        \\const Start: @TypeOf(x) = 1;
        \\const x: @TypeOf(y) = 2;
        \\const y: @TypeOf(x) = 3;
        \\const Callback = fn () ?*const Callback;
        \\const Valid = fn () *Leaf;
    , .{ .first = &failure });
    defer p.deinit();
    var walk: LayoutLoop = .{};
    try testing.expect(walk.visit(&p, "Leaf", 0) == null);
    const loop = walk.visit(&p, "Head", 0).?;
    try testing.expectEqual(2, loop.len);
    try testing.expectEqualStrings("A", loop[0].name);
    try testing.expectEqualStrings("B", loop[1].name);
    const cycle = walk.value(&p, "Start", 0).?;
    try testing.expectEqual(4, cycle.len);
    try testing.expectEqualStrings("x", cycle[0].name);
    try testing.expectEqual(.value, cycle[0].kind);
    try testing.expectEqual(.declared_type, cycle[1].kind);
    try testing.expectEqualStrings("y", cycle[2].name);
    try testing.expectEqual(1, walk.value(&p, "Callback", 0).?.len);
    try testing.expect(walk.value(&p, "Valid", 0) == null);
    walk.remaining = 1;
    try testing.expect(walk.visit(&p, "Head", 0) == null);
}

test "enum loop distinguishes namespace reads and stops at the work bound" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var failure: ?Diagnostic = null;
    var p = try Program.parse(testing.allocator, arena.allocator(), "root.zig",
        \\const Kind = enum(u8) {
        \\    const n: @typeInfo(Kind).@"enum".tag_type = 4;
        \\    const k = 5;
        \\    a = Kind.k, b = Kind.missing, c = n,
        \\};
    , .{ .first = &failure });
    defer p.deinit();
    const owner = namespace.container(&p.zir, p.decls.get("Kind").?).?;
    var it = p.zir.getEnumDecl(owner).iterateFields();
    try testing.expect(enumLoop(&p, owner, "Kind", it.next().?.value_body.?, 4) == null);
    const direct = it.next().?.value_body.?;
    try testing.expect(enumLoop(&p, owner, "Kind", direct, 1) == null);
    try testing.expectEqual('.', p.tree.source[enumLoop(&p, owner, "Kind", direct, 2).?.field.main]);
    const indirect = it.next().?.value_body.?;
    try testing.expect(enumLoop(&p, owner, "Kind", indirect, 3) == null);
    const member = enumLoop(&p, owner, "Kind", indirect, 4).?.member;
    try testing.expectEqualStrings("n", p.tree.source[member.use.start..member.use.end]);
    try testing.expectEqualStrings("4", p.tree.source[member.init.start..member.init.end]);
    try testing.expectEqualStrings("@typeInfo(Kind)", p.tree.source[member.query.start..member.query.end]);
}
