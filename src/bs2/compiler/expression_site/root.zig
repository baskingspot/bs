//! Resolve failure sites against the current revision only. A missing site
//! leaves the declaration fallback intact.

const testing = @import("std").testing;

const frontend = @import("frontend");
const Ast = frontend.Ast;
const Zir = frontend.Zir;
const Inst = Zir.Inst;

pub fn instruction(zir: Zir, baseline: Ast.Node.Index, ref: Inst.Ref) ?Ast.Node.Index {
    const i = ref.toIndex() orelse return null;
    const inst = zir.instructions.get(@backingInt(i));
    const offset = switch (Inst.Tag.data_tags[@backingInt(inst.tag)]) {
        .un_node => inst.data.un_node.src_node,
        .pl_node => inst.data.pl_node.src_node,
        .node => inst.data.node,
        else => return null,
    };
    return if (offset == .zero) null else offset.toAbsolute(baseline);
}

/// AstGen also lowers individual arms of a conditional as exits. Only the
/// operand of an explicit return gets a note at the function prototype.
pub fn returnType(tree: Ast, baseline: Ast.Node.Index, expr: Ast.Node.Index) ?Ast.Node.Index {
    if (!tree.isTokenPrecededByTags(tree.firstToken(expr), &.{.keyword_return})) return null;
    var buf: [1]Ast.Node.Index = undefined;
    const proto = tree.fullFnProto(&buf, baseline) orelse return null;
    return proto.ast.return_type.unwrap();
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
