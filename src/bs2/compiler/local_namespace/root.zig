//! Local container namespaces in successful AstGen output. All slices borrow
//! the ZIR. Instruction identities are local to one lowering of one file.

const std = @import("std");
const testing = std.testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;
const Inst = Zir.Inst;

pub const Namespace = struct {
    name: []const u8,
    owner: Inst.Index,
    decls: []const Inst.Index,
    captures: []const Inst.Capture,
};

pub fn structIndex(zir: *const Zir, ref: Inst.Ref) ?Inst.Index {
    const i = ref.toIndex() orelse return null;
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .extended or inst.data.extended.opcode != .struct_decl) return null;
    return i;
}

pub fn ownerIndex(zir: *const Zir, ref: Inst.Ref) ?Inst.Index {
    const i = containerIndex(zir, ref) orelse return null;
    return switch (zir.instructions.items(.data)[@backingInt(i)].extended.opcode) {
        .struct_decl, .union_decl => i,
        else => null,
    };
}

/// Reflection accepts every namespace, including types with no layout.
pub fn containerIndex(zir: *const Zir, ref: Inst.Ref) ?Inst.Index {
    const i = ref.toIndex() orelse return null;
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .extended) return null;
    return switch (inst.data.extended.opcode) {
        .struct_decl, .union_decl, .enum_decl, .opaque_decl => i,
        else => null,
    };
}

pub fn captures(zir: *const Zir, owner: Inst.Index) []const Inst.Capture {
    return switch (zir.instructions.items(.data)[@backingInt(owner)].extended.opcode) {
        .enum_decl => zir.getEnumDecl(owner).captures,
        .union_decl => zir.getUnionDecl(owner).captures,
        .struct_decl => zir.getStructDecl(owner).captures,
        else => unreachable,
    };
}

/// Scan the enclosing body, not the instruction table. An alias can give
/// the same owner another name. Track the enclosing source even without
/// captures: AstGen substitutes trivial refs such as .zero directly.
pub fn binding(zir: *const Zir, i: Inst.Index) ?Namespace {
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .dbg_var_val) return null;
    const local = inst.data.str_op;
    const owner = ownerIndex(zir, local.operand) orelse return null;
    return .{ .name = local.getStr(zir.*), .owner = owner, .decls = zir.typeDecls(owner), .captures = captures(zir, owner) };
}

/// FieldCall.obj_ptr for S.foo() refers to a .ref of the initializer,
/// not a .decl_ref of S. Match this owner and the call's field name.
pub fn callOwner(zir: *const Zir, obj_ptr: Inst.Ref) ?Inst.Index {
    const i = obj_ptr.toIndex() orelse return null;
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .ref) return null;
    return structIndex(zir, inst.data.un_tok.operand);
}

pub const Method = struct {
    name: []const u8,
    function: Inst.Index,
    decl: Inst.Declaration.Unwrapped,
};

/// Given an entry in Namespace.decls, return the function definition, if
/// any. Anchor comparisons at the full definition, including the body.
pub fn method(zir: *const Zir, i: Inst.Index) ?Method {
    var decl = zir.getDeclaration(i);
    if (decl.kind != .@"const" or decl.linkage == .@"extern") return null;
    const body = decl.value_body.?;
    const last = zir.instructions.get(@backingInt(body[body.len - 1]));
    if (last.tag != .break_inline) return null;
    const function = last.data.@"break".operand.toIndex() orelse return null;
    const inst = zir.instructions.get(@backingInt(function));
    switch (inst.tag) {
        .func, .func_inferred, .func_fancy => {},
        else => return null,
    }
    if (zir.getFnInfo(function).body.len == 0) return null;
    decl.src_node = inst.data.pl_node.src_node.toAbsolute(decl.src_node);
    return .{ .name = zir.nullTerminatedString(decl.name), .function = function, .decl = decl };
}

fn lower(source: [:0]const u8) !Zir {
    const gpa = testing.allocator;
    var tree = try frontend.Ast.parse(gpa, source, .{ .language = .zig_0_17 });
    defer tree.deinit(gpa);
    try testing.expectEqual(0, tree.errors.len);
    var zir = try frontend.AstGen.generate(gpa, tree);
    errdefer zir.deinit(gpa);
    try testing.expect(!zir.hasCompileErrors());
    return zir;
}

fn testBody(zir: *const Zir) []const Inst.Index {
    const decl = zir.getStructDecl(.main_struct_inst).decls[0];
    const body = zir.getDeclaration(decl).value_body.?;
    const last = zir.instructions.get(@backingInt(body[body.len - 1]));
    return zir.getFnInfo(last.data.@"break".operand.toIndex().?).body;
}

test "same member spelling, distinct owners, alias and non-namespace calls" {
    var zir = try lower(
        \\test "calls" {
        \\    const S = struct { const n = 1; fn foo() !void {} };
        \\    const T = struct { pub fn foo() u8 { return 2; } };
        \\    const Alias = S;
        \\    _ = T.foo();
        \\    try Alias.foo();
        \\    try S.foo();
        \\    Global.foo();
        \\}
        \\const Global = struct { fn foo() void {} };
    );
    defer zir.deinit(testing.allocator);
    var spaces: [3]Namespace = undefined;
    var count: usize = 0;
    var calls: usize = 0;
    for (testBody(&zir)) |i| {
        if (binding(&zir, i)) |ns| {
            spaces[count] = ns;
            count += 1;
        }
        const inst = zir.instructions.get(@backingInt(i));
        if (inst.tag != .field_call) continue;
        try testing.expectEqual(3, count);
        const call = zir.extraData(Inst.FieldCall, inst.data.pl_node.payload_index).data;
        try testing.expectEqualStrings("foo", zir.nullTerminatedString(call.field_name_start));
        const expected: ?Inst.Index = switch (calls) {
            0 => spaces[1].owner,
            1, 2 => spaces[0].owner,
            else => null,
        };
        try testing.expectEqual(expected, callOwner(&zir, call.obj_ptr));
        calls += 1;
    }
    try testing.expectEqual(4, calls);
    try testing.expectEqualStrings("S", spaces[0].name);
    try testing.expectEqualStrings("Alias", spaces[2].name);
    try testing.expectEqual(spaces[0].owner, spaces[2].owner);
    try testing.expect(spaces[0].owner != spaces[1].owner);
    try testing.expectEqual(0, spaces[0].captures.len);
    try testing.expect(method(&zir, spaces[0].decls[0]) == null);
    const a = method(&zir, spaces[0].decls[1]).?;
    const b = method(&zir, spaces[1].decls[0]).?;
    try testing.expectEqualStrings("foo", a.name);
    try testing.expectEqualStrings(a.name, b.name);
    try testing.expect(a.function != b.function);
    try testing.expect(zir.getFnInfo(a.function).inferred_error_set);
    try testing.expect(b.decl.is_pub);
    try testing.expectEqual(Inst.Ref.u8_type, zir.getFnInfo(b.function).ret_ty_ref);
}

test "body edit changes the nested declaration hash but not the prototype" {
    const prefix = "test { const S = struct { fn foo() u8 { return ";
    const suffix = "; } }; _ = S.foo(); }";
    var before = try lower(prefix ++ "1" ++ suffix);
    defer before.deinit(testing.allocator);
    var after = try lower(prefix ++ "2" ++ suffix);
    defer after.deinit(testing.allocator);
    const a = firstNamespace(&before).decls[0];
    const b = firstNamespace(&after).decls[0];
    const foo = method(&before, a).?;
    try testing.expect(foo.decl.src_node != before.getDeclaration(a).src_node);
    try testing.expectEqual(before.getAssociatedSrcHash(foo.function), after.getAssociatedSrcHash(method(&after, b).?.function));
    try testing.expect(!std.mem.eql(u8, &before.getAssociatedSrcHash(a).?, &after.getAssociatedSrcHash(b).?));
}

fn firstNamespace(zir: *const Zir) Namespace {
    for (testBody(zir)) |i| if (binding(zir, i)) |ns| return ns;
    unreachable;
}

test "capture references the enclosing initializer, not a file declaration" {
    var zir = try lower(
        \\test {
        \\    const n = 42;
        \\    const S = struct { fn foo() u8 { return n; } };
        \\    _ = S.foo();
        \\}
    );
    defer zir.deinit(testing.allocator);
    const ns = firstNamespace(&zir);
    try testing.expectEqual(1, ns.captures.len);
    const foo = method(&zir, ns.decls[0]).?;
    const body = zir.getFnInfo(foo.function).body;
    const ret = zir.instructions.get(@backingInt(body[body.len - 1]));
    try testing.expectEqual(Inst.Tag.ret_node, ret.tag);
    const value = zir.instructions.get(@backingInt(ret.data.un_node.operand.toIndex().?));
    try testing.expectEqual(Inst.Tag.extended, value.tag);
    try testing.expectEqual(Inst.Extended.closure_get, value.data.extended.opcode);
    for (testBody(&zir)) |i| {
        const inst = zir.instructions.get(@backingInt(i));
        if (inst.tag != .dbg_var_val) continue;
        try testing.expectEqualStrings("n", inst.data.str_op.getStr(zir));
        const capture = ns.captures[value.data.extended.small].unwrap();
        try testing.expectEqual(inst.data.str_op.operand, capture.instruction.toRef());
        return;
    }
    return error.MissingLocal;
}

test "outer constant edit changes the method result even without a closure slot" {
    const suffix = "; const S = struct { fn foo() u8 { return n; } }; _ = S.foo(); }";
    var before = try lower("test { const n = 0" ++ suffix);
    defer before.deinit(testing.allocator);
    var after = try lower("test { const n = 1" ++ suffix);
    defer after.deinit(testing.allocator);
    const a = firstNamespace(&before);
    const b = firstNamespace(&after);
    try testing.expectEqual(before.getAssociatedSrcHash(a.decls[0]), after.getAssociatedSrcHash(b.decls[0]));
    for ([_]*const Zir{ &before, &after }, [_]Namespace{ a, b }, [_]Inst.Ref{ .zero, .one }) |zir, ns, expected| {
        try testing.expectEqual(0, ns.captures.len);
        const foo = method(zir, ns.decls[0]).?;
        const body = zir.getFnInfo(foo.function).body;
        const ret = zir.instructions.get(@backingInt(body[body.len - 1]));
        try testing.expectEqual(Inst.Tag.ret_node, ret.tag);
        try testing.expectEqual(expected, ret.data.un_node.operand);
    }
}
