//! Scalar enum declarations in successful AstGen output. All refs and
//! names borrow the current ZIR; the caller resolves types and values.

const std = @import("std");
const testing = std.testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;
const Inst = Zir.Inst;

pub const Declaration = struct {
    node: frontend.Ast.Node.Index,
    nonexhaustive: bool,
    has_checks: bool,
    tag_body: ?[]const Inst.Index,
    fields: Zir.UnwrappedEnumDecl.FieldIterator,

    pub fn fieldSpan(decl: Declaration, tree: *const frontend.Ast, index: usize) frontend.Ast.Span {
        var buf: [2]frontend.Ast.Node.Index = undefined;
        var n: usize = 0;
        for (tree.fullContainerDecl(&buf, decl.node).?.ast.members) |member| {
            const field = tree.fullContainerField(member) orelse continue;
            if (n == index) return tree.nodeToSpan(field.ast.value_expr.unwrap() orelse member);
            n += 1;
        }
        unreachable;
    }
};

pub fn read(zir: *const Zir, owner: Inst.Index) !Declaration {
    const decl = zir.getEnumDecl(owner);
    if (decl.field_names.len == 0 and !decl.nonexhaustive and decl.tag_type_body != null) return error.UnsupportedEnum;
    var has_checks = false;
    for (decl.decls) |i| {
        const member = zir.getDeclaration(i);
        if (member.linkage != .normal) return error.UnsupportedEnum;
        switch (member.kind) {
            .@"const", .unnamed_test, .@"test", .decltest => {},
            .@"comptime" => has_checks = true,
            else => return error.UnsupportedEnum,
        }
    }
    return .{
        .node = decl.src_node,
        .has_checks = has_checks,
        .nonexhaustive = decl.nonexhaustive,
        .tag_body = decl.tag_type_body,
        .fields = decl.iterateFields(),
    };
}

/// Never skip an effect or control flow to reach a literal.
pub fn result(zir: *const Zir, body: []const Inst.Index) !Inst.Ref {
    for (body[0 .. body.len - 1]) |i| switch (zir.instructions.items(.tag)[@backingInt(i)]) {
        .int, .negate, .int_type, .dbg_stmt => {},
        else => return error.UnsupportedEnum,
    };
    const last = zir.instructions.get(@backingInt(body[body.len - 1]));
    if (last.tag != .break_inline) return error.UnsupportedEnum;
    return last.data.@"break".operand;
}

test "explicit and implicit fields stay in source order" {
    const gpa = testing.allocator;
    var tree = try frontend.Ast.parse(gpa, "const E = enum(i8) { a = -1, b, c = 1 };", .{ .language = .zig_0_17 });
    defer tree.deinit(gpa);
    var zir = try frontend.AstGen.generate(gpa, tree);
    defer zir.deinit(gpa);
    try testing.expect(!zir.hasCompileErrors());
    const body = zir.getDeclaration(zir.getStructDecl(.main_struct_inst).decls[0]).value_body.?;
    const owner = zir.instructions.get(@backingInt(body[body.len - 1])).data.@"break".operand.toIndex().?;
    var decl = try read(&zir, owner);
    try testing.expectEqual(.i8_type, try result(&zir, decl.tag_body.?));
    for ([_]?Inst.Ref{ .negative_one, null, .one }) |expected| {
        const field = decl.fields.next().?;
        try testing.expectEqual(expected, if (field.value_body) |b| try result(&zir, b) else null);
    }
    try testing.expectEqual(null, decl.fields.next());
}
