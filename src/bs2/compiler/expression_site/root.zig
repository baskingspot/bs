//! Resolve failure sites against the current revision only. A missing site
//! leaves the declaration fallback intact.

const testing = @import("std").testing;

const frontend = @import("frontend");
const Ast = frontend.Ast;
const Zir = frontend.Zir;
const Inst = Zir.Inst;

pub const Cast = @import("Cast.zig");

test {
    _ = Cast;
}

pub fn instruction(zir: Zir, baseline: Ast.Node.Index, ref: Inst.Ref) ?Ast.Node.Index {
    const i = ref.toIndex() orelse return null;
    const inst = zir.instructions.get(@backingInt(i));
    const offset = switch (Inst.Tag.data_tags[@backingInt(inst.tag)]) {
        .un_node => inst.data.un_node.src_node,
        .pl_node => inst.data.pl_node.src_node,
        .node => inst.data.node,
        .extended => switch (inst.data.extended.opcode) {
            .ptr_cast_full => zir.extraData(Inst.BinNode, inst.data.extended.operand).data.node,
            else => return null,
        },
        else => return null,
    };
    return if (offset == .zero) null else offset.toAbsolute(baseline);
}

/// A struct initializer coerces at the field's `=`, unlike a store to an
/// existing field, which coerces at the right-hand expression.
pub fn coercionSpan(tree: Ast, node: Ast.Node.Index) Ast.Span {
    const first = tree.firstToken(node);
    if (tree.isTokenPrecededByTags(first, &.{ .l_brace, .period, .identifier, .equal }) or
        tree.isTokenPrecededByTags(first, &.{ .comma, .period, .identifier, .equal }))
        return tree.tokensToSpan(first - 3, tree.lastToken(node), first - 1);
    return tree.nodeToSpan(node);
}

/// AstGen also lowers individual arms of a conditional as exits. Only the
/// operand of an explicit return gets a note at the function prototype.
pub fn returnType(tree: Ast, baseline: Ast.Node.Index, expr: Ast.Node.Index) ?Ast.Node.Index {
    if (!tree.isTokenPrecededByTags(tree.firstToken(expr), &.{.keyword_return})) return null;
    var buf: [1]Ast.Node.Index = undefined;
    const proto = tree.fullFnProto(&buf, baseline) orelse return null;
    return proto.ast.return_type.unwrap();
}

pub const ComptimeArgument = struct {
    argument: Ast.Span,
    parameter: Ast.Span,

    pub fn resolve(caller: Ast, call_node: Ast.Node.Index, callee: Ast, decl: Ast.Node.Index, index: usize, skip: u8) ?ComptimeArgument {
        var proto_buf: [1]Ast.Node.Index = undefined;
        const proto = callee.fullFnProto(&proto_buf, decl) orelse return null;
        var it = proto.iterate(&callee);
        for (0..index) |_| _ = it.next() orelse return null;
        const param = it.next() orelse return null;
        const token = param.comptime_noalias orelse return null;
        if (callee.tokenTag(token) != .keyword_comptime) return null;

        var call_buf: [1]Ast.Node.Index = undefined;
        const call = caller.fullCall(&call_buf, call_node) orelse return null;
        // A bound receiver has no argument node. Zig points at the method access.
        const arg = if (index < skip) call.ast.fn_expr else call.ast.params[index - skip];
        return .{ .argument = caller.nodeToSpan(arg), .parameter = callee.tokenToSpan(token) };
    }
};

test "bound comptime arguments count the receiver only in the declaration" {
    var tree = try Ast.parse(testing.allocator,
        \\fn take(comptime self: A, noalias ptr: *u8, comptime n: anytype) void {}
        \\const result = obj.take(p, x);
    , .{ .language = .zig_0_17 });
    defer tree.deinit(testing.allocator);
    try testing.expectEqual(0, tree.errors.len);
    const decl, const result = tree.rootDecls()[0..2].*;
    const call = Scalar.initializer.node(tree, result).?;
    const receiver = ComptimeArgument.resolve(tree, call, tree, decl, 0, 1).?;
    try testing.expectEqual('.', tree.source[receiver.argument.main]);
    try testing.expect(ComptimeArgument.resolve(tree, call, tree, decl, 1, 1) == null);
    const last = ComptimeArgument.resolve(tree, call, tree, decl, 2, 1).?;
    try testing.expectEqualStrings("x", tree.source[last.argument.start..last.argument.end]);
    try testing.expectEqualStrings("comptime n", tree.source[last.parameter.main..][0..10]);
}

pub const Scalar = enum {
    declaration,
    annotation,
    initializer,

    pub fn node(part: Scalar, tree: Ast, decl: Ast.Node.Index) ?Ast.Node.Index {
        const v = tree.fullVarDecl(decl) orelse return null;
        return switch (part) {
            .declaration => null,
            .annotation => v.ast.type_node.unwrap(),
            .initializer => v.ast.init_node.unwrap(),
        };
    }
};

test "a missing scalar site never borrows another part of the declaration" {
    var tree = try Ast.parse(testing.allocator,
        \\pub const a: ?u8 = make(1);
        \\const b = 2;
        \\extern var c: u8;
        \\fn make(n: u8) u8 { return n; }
    , .{ .language = .zig_0_17 });
    defer tree.deinit(testing.allocator);
    try testing.expectEqual(0, tree.errors.len);
    const decls = tree.rootDecls();
    for ([_]Scalar{ .annotation, .initializer }, [_][]const u8{ "?u8", "make(1)" }) |part, expected| {
        const span = tree.nodeToSpan(part.node(tree, decls[0]).?);
        try testing.expectEqualStrings(expected, tree.source[span.start..span.end]);
    }
    try testing.expect(Scalar.declaration.node(tree, decls[0]) == null);
    try testing.expect(Scalar.annotation.node(tree, decls[1]) == null);
    try testing.expect(Scalar.initializer.node(tree, decls[2]) == null);
    try testing.expect(Scalar.initializer.node(tree, decls[3]) == null);
}
