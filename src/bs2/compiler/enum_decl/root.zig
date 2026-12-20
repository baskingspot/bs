//! Scalar enum declarations in successful AstGen output. All refs and
//! names borrow the current ZIR; the caller resolves types and values.

const std = @import("std");
const testing = std.testing;

const frontend = @import("frontend");
const Ast = frontend.Ast;
const Zir = frontend.Zir;
const Inst = Zir.Inst;

pub const Backing = enum { integer, noreturn_type, other };
pub const Problem = enum { expected_integer, empty, nonempty };

pub fn checkBacking(empty: bool, backing: Backing) ?Problem {
    return switch (backing) {
        .integer => if (empty) .empty else null,
        .noreturn_type => if (empty) null else .nonempty,
        .other => .expected_integer,
    };
}

test "only empty exhaustive enums can use noreturn" {
    try testing.expectEqual(null, checkBacking(true, .noreturn_type));
    try testing.expectEqual(null, checkBacking(false, .integer));
    try testing.expectEqual(Problem.empty, checkBacking(true, .integer).?);
    try testing.expectEqual(Problem.nonempty, checkBacking(false, .noreturn_type).?);
    try testing.expectEqual(Problem.expected_integer, checkBacking(false, .other).?);
}

/// Generated union tags share the container syntax of standalone enums.
pub fn fieldSpan(tree: *const Ast, node: Ast.Node.Index, index: usize, part: enum { name, value }) Ast.Span {
    var buf: [2]Ast.Node.Index = undefined;
    // @Enum and @Union take whole lists, possibly computed elsewhere.
    if (tree.builtinCallParams(&buf, node)) |args| return tree.nodeToSpan(args[if (part == .name) 2 else 3]);
    var n: usize = 0;
    for (tree.fullContainerDecl(&buf, node).?.ast.members) |member| {
        const field = tree.fullContainerField(member) orelse continue;
        if (n == index) {
            if (part == .value) if (field.ast.value_expr.unwrap()) |value| return tree.nodeToSpan(value);
            return tree.tokenToSpan(field.ast.main_token);
        }
        n += 1;
    }
    unreachable;
}

pub const Declaration = struct {
    node: Ast.Node.Index,
    nonexhaustive: bool,
    has_checks: bool,
    tag_body: ?[]const Inst.Index,
    fields: Zir.UnwrappedEnumDecl.FieldIterator,
};

pub fn read(zir: *const Zir, owner: Inst.Index) !Declaration {
    const decl = zir.getEnumDecl(owner);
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
    var tree = try Ast.parse(gpa, "const E = enum(i8) { a = -1, b, c = 1 };", .{ .language = .zig_0_17 });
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
