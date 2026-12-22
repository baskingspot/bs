//! File-level comptime declarations and explicit comptime expressions in
//! successful Zig 0.17 AstGen output.
//! Sema owns name resolution, argument evaluation, execution and result types.

const std = @import("std");
const testing = std.testing;

const aggregate = @import("aggregate");
const frontend = @import("frontend");
const Ast = frontend.Ast;
const Zir = frontend.Zir;
const Inst = Zir.Inst;

pub const Action = enum { ordinary, expand, evaluate, keep_frame, tail };

/// bs2 emits non-suspending, non-tail calls. A comptime call has no
/// machine frame, so only the positive guarantees become vacuous there.
pub fn action(mode: std.lang.CallModifier, evaluating: bool) error{UnsupportedExpression}!Action {
    return switch (mode) {
        .auto, .no_suspend => .ordinary,
        .always_inline => if (evaluating) .ordinary else .expand,
        .compile_time => if (evaluating) .ordinary else .evaluate,
        .always_tail => if (evaluating) .ordinary else .tail,
        .never_tail => if (evaluating) error.UnsupportedExpression else .ordinary,
        .never_inline => if (evaluating) error.UnsupportedExpression else .keep_frame,
    };
}

pub fn requiresKnown(mode: std.lang.CallModifier) bool {
    return mode == .always_inline or mode == .compile_time;
}

pub const Arguments = struct {
    refs: []const Inst.Ref = &.{},
    nodes: []const Ast.Node.Index = &.{},
    tuple: ?Inst.Ref = null,
};

/// Only an unfrozen anonymous @call literal supplies individual operands.
/// A saved tuple has one diagnostic site and must not replay its initializer.
/// Refs borrow ZIR; nodes borrow the tree or the caller's small literal buffer.
pub fn arguments(tree: Ast, zir: Zir, node: Ast.Node.Index, ref: Inst.Ref, frozen: bool, limit: usize, buf: *[2]Ast.Node.Index) !Arguments {
    if (ref == .empty_tuple) return .{};
    // @call has three parameters, so its parameter slice always belongs to the tree.
    var scratch: [2]Ast.Node.Index = undefined;
    const params = tree.builtinCallParams(&scratch, node).?;
    if (tree.fullArrayInit(buf, params[2])) |tuple| {
        const inst = ref.toIndex() orelse return error.TypeMismatch;
        if (zir.instructions.items(.tag)[@backingInt(inst)] == .array_init_anon and !frozen) {
            if (tuple.ast.elements.len > limit) return error.UnsupportedSignature;
            return .{ .nodes = tuple.ast.elements, .refs = (try aggregate.arrayInit(&zir, inst)).operands };
        }
    }
    return .{ .tuple = ref, .nodes = params[2..3] };
}

test "@call pairs literal operands with their sites but keeps frozen and named tuples whole" {
    const source =
        \\fn f() void {}
        \\test {
        \\    const saved = .{true, false};
        \\    @call(.auto, f, .{true, false});
        \\    @call(.auto, f, saved);
        \\    @call(.auto, f, .{});
        \\}
    ;
    var tree = try Ast.parse(testing.allocator, source, .{ .language = .zig_0_17 });
    defer tree.deinit(testing.allocator);
    try testing.expectEqual(0, tree.errors.len);
    var zir = try frontend.AstGen.generate(testing.allocator, tree);
    defer zir.deinit(testing.allocator);
    try testing.expect(!zir.hasCompileErrors());

    var buf: [2]Ast.Node.Index = undefined;
    const nodes = tree.blockStatements(&buf, tree.nodeData(tree.rootDecls()[1]).opt_token_and_node[1]).?[1..];
    var refs: [3]Inst.Ref = undefined;
    var count: usize = 0;
    for (zir.instructions.items(.tag), zir.instructions.items(.data)) |tag, data| {
        if (tag != .builtin_call) continue;
        refs[count] = zir.extraData(Inst.BuiltinCall, data.pl_node.payload_index).data.args;
        count += 1;
    }
    try testing.expectEqual(3, count);
    const literal = try arguments(tree, zir, nodes[0], refs[0], false, 2, &buf);
    try testing.expectEqual(null, literal.tuple);
    try testing.expectEqualSlices(Inst.Ref, &.{ .bool_true, .bool_false }, literal.refs);
    try testing.expect(literal.nodes.ptr == &buf);
    try testing.expectEqualStrings("true", tree.getNodeSource(literal.nodes[0]));
    try testing.expectEqualStrings("false", tree.getNodeSource(literal.nodes[1]));
    try testing.expectError(error.UnsupportedSignature, arguments(tree, zir, nodes[0], refs[0], false, 1, &buf));
    for ([_][]const u8{ ".{true, false}", "saved" }, 0..) |site, i| {
        const plan = try arguments(tree, zir, nodes[i], refs[i], i == 0, 2, &buf);
        try testing.expectEqual(refs[i], plan.tuple);
        try testing.expectEqual(0, plan.refs.len);
        try testing.expectEqual(1, plan.nodes.len);
        try testing.expectEqualStrings(site, tree.getNodeSource(plan.nodes[0]));
    }
    const empty = try arguments(tree, zir, nodes[2], refs[2], false, 0, &buf);
    try testing.expectEqual(null, empty.tuple);
    try testing.expectEqual(0, empty.refs.len);
    try testing.expectEqual(0, empty.nodes.len);
}

pub const Declaration = struct {
    baseline: Ast.Node.Index,
    statements: []const Ast.Node.Index,
    body: []const Inst.Index,
};

/// Pass an index from the main struct's decls. Statements borrow the tree
/// or buf; body borrows ZIR and excludes only the declaration's void exit.
/// Sema must account for every statement, including unsupported effects.
pub fn decodeDeclaration(tree: Ast, zir: Zir, i: Inst.Index, buf: *[2]Ast.Node.Index) error{UnsupportedBody}!Declaration {
    if (tree.language != .zig_0_17 or zir.instructions.items(.tag)[@backingInt(i)] != .declaration) return error.UnsupportedBody;
    const decl = zir.getDeclaration(i);
    const node = decl.src_node;
    if (decl.kind != .@"comptime" or tree.nodeTag(node) != .@"comptime") return error.UnsupportedBody;
    const statements = tree.blockStatements(buf, tree.nodeData(node).node) orelse return error.UnsupportedBody;

    // AstGen.comptimeDecl lowers the block directly, relative to the
    // comptime keyword. There is no block_comptime instruction to unwrap.
    const body = decl.value_body orelse return error.UnsupportedBody;
    if (body.len == 0) return error.UnsupportedBody;
    const end = zir.instructions.get(@backingInt(body[body.len - 1]));
    if (end.tag != .break_inline or end.data.@"break".operand != .void_value or
        zir.extraData(Inst.Break, end.data.@"break".payload_index).data.block_inst != i) return error.UnsupportedBody;
    return .{ .baseline = node, .statements = statements, .body = body[0 .. body.len - 1] };
}

pub const Call = struct {
    /// The original call, field_call or builtin_call in this ZIR.
    call: Inst.Index,
    /// `try comptime` propagates from the caller; `comptime try` includes
    /// the unwrap in the comptime region. Do not interchange them.
    propagation: enum { none, outside, inside },
    defers: []const Inst.Index,
    unwrap: ?Ast.Node.Index,
};

/// Pass the statement expression or const initializer and the corresponding
/// ensure_result_used or dbg_var_val operand. Do not peel coercions first.
pub fn decode(tree: Ast, zir: Zir, expr: Ast.Node.Index, result: Inst.Index) error{UnsupportedBody}!Call {
    if (tree.language != .zig_0_17) return error.UnsupportedBody;
    const outside = tree.nodeTag(expr) == .@"try";
    const wrapper = if (outside) tree.nodeData(expr).node else expr;
    if (tree.nodeTag(wrapper) != .@"comptime") return error.UnsupportedBody;
    const inner = tree.nodeData(wrapper).node;
    const inside = tree.nodeTag(inner) == .@"try";
    const unwrap = tree.nodeTag(inner) == .unwrap_optional;
    if (outside and (inside or unwrap)) return error.UnsupportedBody;
    var buf: [1]Ast.Node.Index = undefined;
    const callee = if (inside) tree.nodeData(inner).node else if (unwrap) tree.nodeData(inner).node_and_token[0] else inner;
    var builtin_buf: [2]Ast.Node.Index = undefined;
    const builtin = tree.builtinCallParams(&builtin_buf, callee) != null;
    if (!builtin and tree.fullCall(&buf, callee) == null) return error.UnsupportedBody;

    var defers: []const Inst.Index = &.{};
    const block = if (outside) try tryOperand(zir, result, true, &defers) else result;
    const inst = zir.instructions.get(@backingInt(block));
    if (inst.tag != .block_comptime) return error.UnsupportedBody;
    const extra = zir.extraData(Inst.BlockComptime, inst.data.pl_node.payload_index);
    const body = zir.bodySlice(extra.end, extra.data.body_len);
    const tail: usize = if (inside or unwrap) 3 else 2;
    if (extra.data.reason != .comptime_keyword or body.len < tail) return error.UnsupportedBody;
    const end = zir.instructions.get(@backingInt(body[body.len - 1]));
    if (end.tag != .break_inline or end.data.@"break".operand != body[body.len - 2].toRef() or
        zir.extraData(Inst.Break, end.data.@"break".payload_index).data.block_inst != block) return error.UnsupportedBody;
    const call = body[body.len - tail];
    if (inside and try tryOperand(zir, body[body.len - 2], false, &defers) != call) return error.UnsupportedBody;
    if (unwrap) {
        const payload = zir.instructions.get(@backingInt(body[body.len - 2]));
        if (payload.tag != .optional_payload_safe or payload.data.un_node.operand != call.toRef()) return error.UnsupportedBody;
    }
    const tags = zir.instructions.items(.tag);
    if (builtin) {
        if (tags[@backingInt(call)] != .builtin_call) return error.UnsupportedBody;
        try checkOperands(zir, body[0 .. body.len - tail], .builtin_call);
    } else {
        if (tags[@backingInt(call)] != .call and tags[@backingInt(call)] != .field_call) return error.UnsupportedBody;
        // A local alias can have no lookup here at all. Only allow name path
        // instructions before the call, never another call, store or branch.
        for (body[0 .. body.len - tail]) |i| switch (tags[@backingInt(i)]) {
            .dbg_stmt, .decl_val, .decl_ref, .import, .ref, .field_ptr, .field_ptr_load, .decl_literal_no_coerce => {},
            // AstGen supplies the destination field's type for an in-place initializer.
            .typeof, .elem_type => {},
            .extended => if (zir.instructions.get(@backingInt(i)).data.extended.opcode != .closure_get) return error.UnsupportedBody,
            else => return error.UnsupportedBody,
        };
    }
    return .{
        .call = call,
        .propagation = if (outside) .outside else if (inside) .inside else .none,
        .defers = defers,
        .unwrap = if (unwrap) inner else null,
    };
}

/// Scalar operands, array literals and shuffle masks form one expression tree. Reject statement effects
/// that walking the result alone would leave unevaluated.
pub fn scalarExpression(tree: Ast, zir: Zir, node: Ast.Node.Index, block: Inst.Index) error{UnsupportedBody}!?Inst.Index {
    const inst = zir.instructions.get(@backingInt(block));
    const extra = zir.extraData(Inst.BlockComptime, inst.data.pl_node.payload_index);
    const body = zir.bodySlice(extra.end, extra.data.body_len);
    const mask = extra.data.reason == .operand_shuffle_mask;
    if (mask and body.len == 1) {
        const end = zir.instructions.get(@backingInt(body[0]));
        if (end.tag != .break_inline or zir.extraData(Inst.Break, end.data.@"break".payload_index).data.block_inst != block) return error.UnsupportedBody;
        return end.data.@"break".operand.toIndex();
    }
    if ((!mask and extra.data.reason != .comptime_keyword) or body.len < 2) return null;
    const root = body[body.len - 2];
    const tags = zir.instructions.items(.tag);
    if (!mask) switch (tags[@backingInt(root)]) {
        // A comptime variable's initializer has no explicit keyword wrapper.
        .call, .field_call => if (tree.nodeTag(node) == .@"comptime") return null,
        .block => conditional: {
            // A comptime variable points at its initializer, without an
            // explicit keyword node. Never skip statements inside an arm.
            const inner = if (tree.nodeTag(node) == .@"comptime") tree.nodeData(node).node else node;
            if (tree.fullIf(inner)) |branch| {
                if (branch.payload_token != null or branch.error_token != null) return null;
                for ([_]Ast.Node.Index{ branch.ast.cond_expr, branch.ast.then_expr, branch.ast.else_expr.unwrap() orelse return null }) |part| switch (tree.nodeTag(part)) {
                    .identifier, .number_literal => {},
                    else => return null,
                };
                break :conditional;
            }
            if (inner == node) return null;
            if (tree.nodeTag(inner) != .@"catch" and tree.nodeTag(inner) != .@"orelse") return null;
            const lhs, const rhs = tree.nodeData(inner).node_and_node;
            var buf: [1]Ast.Node.Index = undefined;
            if (tree.fullCall(&buf, lhs) == null) return null;
            if (tree.nodeTag(inner) == .@"catch") {
                if (tree.tokenTag(tree.nodeMainToken(inner) + 1) == .pipe or tree.nodeTag(rhs) != .unreachable_literal) return null;
            } else if (tree.nodeTag(rhs) != .number_literal and tree.nodeTag(rhs) != .unreachable_literal and
                !std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(rhs)), "@compileError")) return null;
        },
        .decl_val, .field_ptr_load, .switch_block_err_union, .array_init, .struct_init, .has_field, .has_decl => {},
        .as_node, .int_cast, .builtin_call, .switch_block, .bool_not, .bool_br_and, .bool_br_or, .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte, .int_from_ptr, .elem_ptr_load => {},
        .bit_not, .shl, .shr, .shl_sat, .shl_exact, .shr_exact => {},
        .int, .int_big, .abs, .negate, .add, .sub, .mul, .mul_add, .div, .div_exact, .div_ceil, .div_floor, .div_trunc, .mod_rem, .mod, .rem, .min, .max, .sqrt, .floor, .ceil, .trunc, .round => {},
        .extended => switch (zir.instructions.items(.data)[@backingInt(root)].extended.opcode) {
            .round_op, .ret_addr, .min_multi, .max_multi => {},
            else => return null,
        },
        else => return null,
    };
    const end = zir.instructions.get(@backingInt(body[body.len - 1]));
    if (end.tag != .break_inline or end.data.@"break".operand != root.toRef() or
        zir.extraData(Inst.Break, end.data.@"break".payload_index).data.block_inst != block) return error.UnsupportedBody;
    const array = mask or tags[@backingInt(root)] == .array_init;
    const operands = if (array) body[0 .. body.len - 1] else body[0 .. body.len - 2];
    try checkOperands(zir, operands, if (array) .array else switch (tags[@backingInt(root)]) {
        .builtin_call => .builtin_call,
        .struct_init => .structure,
        else => .scalar,
    });
    return root;
}

fn checkOperands(zir: Zir, operands: []const Inst.Index, kind: enum { array, structure, builtin_call, scalar }) error{UnsupportedBody}!void {
    const tags = zir.instructions.items(.tag);
    for (operands) |i| switch (tags[@backingInt(i)]) {
        .typeof_builtin, .type_info, .has_field, .has_decl, .str, .tag_name => if (kind != .scalar) return error.UnsupportedBody,
        .typeof, .elem_type, .elem_ptr_node, .elem_ptr_load, .int_from_ptr, .ptr_from_int, .ptr_type, .optional_type => {},
        .validate_struct_init_ty, .struct_init_empty, .struct_init_field_type, .struct_init => {},
        .optional_payload_safe => if (kind != .structure) return error.UnsupportedBody,
        .optional_payload_safe_ptr => if (kind != .scalar) return error.UnsupportedBody,
        .validate_struct_init_result_ty, .validate_array_init_ty, .array_init_elem_type, .array_init => if (kind == .scalar) return error.UnsupportedBody,
        .vector_type, .splat_op_result_ty, .splat, .int_cast, .load, .block => if (kind == .builtin_call) return error.UnsupportedBody,
        .array_type, .array_cat => if (kind != .array) return error.UnsupportedBody,
        .bit_not => if (kind != .array and kind != .scalar) return error.UnsupportedBody,
        .dbg_stmt, .decl_val, .decl_ref, .import, .ref, .field_ptr, .field_ptr_load => {},
        .decl_literal, .array_init_anon, .enum_literal, .error_value, .bool_not, .bool_br_and, .bool_br_or, .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte => {},
        .int, .int_big, .float, .float128, .abs, .negate, .add, .sub, .mul, .div, .div_exact, .div_ceil, .div_floor, .div_trunc, .mod_rem, .mod, .rem, .min, .max => {},
        .int_type, .as_node, .bitcast, .float_cast, .float_from_int, .bit_size_of => {},
        .shl, .shr, .shl_sat, .shl_exact, .shr_exact, .typeof_log2_int_type, .as_shift_operand => {},
        .sqrt, .floor, .ceil, .trunc, .round, .mul_add => {},
        .extended => switch (zir.instructions.items(.data)[@backingInt(i)].extended.opcode) {
            .std_lang_value => if (zir.instructions.items(.data)[@backingInt(i)].extended.small != @backingInt(Inst.StdLangValue.call_modifier)) return error.UnsupportedBody,
            .closure_get, .float_op_result_ty, .round_op_ty, .round_op, .ret_addr, .min_multi, .max_multi => {},
            else => return error.UnsupportedBody,
        },
        inline .call, .field_call, .builtin_call => |tag| {
            const payload = zir.instructions.items(.data)[@backingInt(i)].pl_node.payload_index;
            const Extra = switch (tag) {
                .call => Inst.Call,
                .field_call => Inst.FieldCall,
                .builtin_call => Inst.BuiltinCall,
                else => unreachable,
            };
            if (zir.extraData(Extra, payload).data.flags.ensure_result_used) return error.UnsupportedBody;
        },
        else => return error.UnsupportedBody,
    };
}

/// A labeled break can carry the enclosing call's result location.
/// The caller coerces the evaluated argument, outside this block.
pub fn breakOperand(zir: Zir, body: []const Inst.Index) Inst.Ref {
    const operand = zir.instructions.items(.data)[@backingInt(body[body.len - 1])].@"break".operand;
    const root = operand.toIndex() orelse return operand;
    const tags = zir.instructions.items(.tag);
    if (tags[@backingInt(root)] == .as_node) {
        const cast = zir.extraData(Inst.As, zir.instructions.items(.data)[@backingInt(root)].pl_node.payload_index).data;
        if (cast.dest_type.toIndex()) |dest| {
            const tag = tags[@backingInt(dest)];
            if ((tag == .call or tag == .field_call) and std.mem.findScalar(Inst.Index, body, dest) == null)
                return cast.operand;
        }
    }
    return operand;
}

pub const ValueBlock = struct {
    statements: []const Ast.Node.Index,
    body: []const Inst.Index,
    fallback: Inst.Ref,
};

/// AstGen uses the labeled block itself as the comptime scope. Only an
/// explicit final break consumes a source statement; fallthrough adds void.
pub fn valueBlock(tree: Ast, zir: Zir, node: Ast.Node.Index, block: Inst.Index, buf: *[2]Ast.Node.Index) error{UnsupportedBody}!ValueBlock {
    const nodes = tree.blockStatements(buf, node) orelse return error.UnsupportedBody;
    if (nodes.len == 0 or !tree.isTokenPrecededByTags(tree.nodeMainToken(node), &.{ .identifier, .colon })) return error.UnsupportedBody;
    const explicit = tree.nodeTag(nodes[nodes.len - 1]) == .@"break";
    const body = try checkedBody(tree, zir, node, block, tree.nodeMainToken(node) - 2, null);
    const fallback = breakOperand(zir, body);
    if (!explicit and fallback != .void_value) {
        // AstGen coerces implicit void to the enclosing result type. Leave
        // the coercion for the wrapper only if execution reaches fallthrough.
        const cast = zir.instructions.get(@backingInt(fallback.toIndex() orelse return error.UnsupportedBody));
        if (cast.tag != .as_node or zir.extraData(Inst.As, cast.data.pl_node.payload_index).data.operand != .void_value) return error.UnsupportedBody;
    }
    return .{ .statements = nodes[0 .. nodes.len - @intFromBool(explicit)], .body = body[0 .. body.len - 1], .fallback = fallback };
}

/// An unbraced comptime if or catch yields the conditional directly instead of
/// wrapping it in ensure_result_used like a statement inside braces.
pub fn ifStatement(tree: Ast, zir: Zir, node: Ast.Node.Index, block: Inst.Index) !Inst.Index {
    const body = try checkedBody(tree, zir, node, block, null, null);
    const result = breakOperand(zir, body).toIndex() orelse return error.UnsupportedBody;
    if (body.len < 2 or result != body[body.len - 2]) return error.UnsupportedBody;
    const tags = zir.instructions.items(.tag);
    if (body.len == 2 and tags[@backingInt(result)] == .block) return result;
    // AstGen fuses a catch switching on its capture into the error test.
    if (tags[@backingInt(result)] != .switch_block_err_union) return error.UnsupportedBody;
    const operand = zir.getSwitchBlock(result).main_operand;
    for (body[0 .. body.len - 2]) |step| switch (tags[@backingInt(step)]) {
        .decl_val, .dbg_stmt => {},
        .call => if (step.toRef() != operand) return error.UnsupportedBody,
        else => return error.UnsupportedBody,
    };
    return result;
}

pub fn blockBody(tree: Ast, zir: Zir, node: Ast.Node.Index, block: Inst.Index, returns: ?*bool) error{UnsupportedBody}![]const Inst.Index {
    const body = try checkedBody(tree, zir, node, block, null, returns);
    if (zir.instructions.items(.tag)[@backingInt(body[body.len - 1])] == .ret_node) return body;
    if (zir.instructions.items(.data)[@backingInt(body[body.len - 1])].@"break".operand != .void_value) return error.UnsupportedBody;
    return body[0 .. body.len - 1];
}

fn checkedBody(tree: Ast, zir: Zir, node: Ast.Node.Index, block: Inst.Index, label: ?Ast.TokenIndex, returns: ?*bool) error{UnsupportedBody}![]const Inst.Index {
    const inst = zir.instructions.get(@backingInt(block));
    if (tree.language != .zig_0_17 or inst.tag != .block_comptime) return error.UnsupportedBody;
    const extra = zir.extraData(Inst.BlockComptime, inst.data.pl_node.payload_index);
    const body = zir.bodySlice(extra.end, extra.data.body_len);
    if (extra.data.reason != .comptime_keyword or body.len == 0) return error.UnsupportedBody;
    const end = zir.instructions.get(@backingInt(body[body.len - 1]));
    // A bare `comptime return` exits directly, without a trailing break.
    if (end.tag == .ret_node) {
        if (returns == null or tree.nodeTag(node) != .@"comptime" or tree.nodeTag(tree.nodeData(node).node) != .@"return") return error.UnsupportedBody;
    } else if (end.tag != .break_inline or
        zir.extraData(Inst.Break, end.data.@"break".payload_index).data.block_inst != block) return error.UnsupportedBody;
    // Only a statement wrapper with a return destination may select a
    // function exit. Sema checks which exits survive comptime branches.
    var nested_break = false;
    for (tree.firstToken(node)..tree.lastToken(node)) |token| switch (tree.tokenTag(@intCast(token))) {
        .keyword_break => {
            const name = label orelse return error.UnsupportedBody;
            const colon: Ast.TokenIndex = @intCast(token + 1);
            if (tree.tokenTag(colon) != .colon or
                !std.mem.eql(u8, tree.tokenSlice(colon + 1), tree.tokenSlice(name))) nested_break = true;
        },
        .keyword_try => if (label != null) {
            // The final break's operand uses nestedTry, which traps on error.
            // Statement tries instead need an enclosing return destination.
            var buf: [2]Ast.Node.Index = undefined;
            const statements = tree.blockStatements(&buf, node).?;
            const last = statements[statements.len - 1];
            if (tree.nodeTag(last) != .@"break") return error.UnsupportedBody;
            const value = tree.nodeData(last).opt_token_and_opt_node[1].unwrap() orelse return error.UnsupportedBody;
            if (tree.nodeMainToken(value) != token) return error.UnsupportedBody;
        },
        // Loop continues break to a synthetic block; only switch continues
        // have a dedicated tag. Check the targets of both below.
        .keyword_continue => nested_break = true,
        .keyword_return, .keyword_defer, .keyword_errdefer => {
            // A local method has its own control flow, outside the wrapper.
            for (tree.nodes.items(.tag), 0..) |tag, index| {
                if (tag != .fn_decl) continue;
                const method = tree.nodeData(@fromBackingInt(@intCast(index))).node_and_node[1];
                const first = tree.firstToken(method);
                if (first > tree.firstToken(node) and first < token and token < tree.lastToken(method)) break;
            } else {
                if (tree.tokenTag(@intCast(token)) != .keyword_return) return error.UnsupportedBody;
                (returns orelse return error.UnsupportedBody).* = true;
            }
        },
        else => {},
    };
    // AstGen reserves the wrapper before its contents. A nested break can
    // target the wrapper or a block inside it, never an enclosing label.
    if (nested_break) {
        const first = @backingInt(block) + 1;
        const last = @backingInt(body[body.len - 1]);
        const tags = zir.instructions.items(.tag);
        for (tags[first..last], first..) |tag, i| {
            if (tag != .switch_continue and tag != .@"break" and tag != .break_inline) continue;
            const br = zir.instructions.items(.data)[i].@"break";
            const target = @backingInt(zir.extraData(Inst.Break, br.payload_index).data.block_inst);
            if (target < @backingInt(block) or target >= last) return error.UnsupportedBody;
            // A local function's parameter and return type bodies precede
            // the instructions that own them.
            if (target >= i) switch (tags[target]) {
                .param, .param_comptime, .func, .func_inferred, .func_fancy => if (tag != .break_inline) return error.UnsupportedBody,
                else => return error.UnsupportedBody,
            };
            if (tag == .switch_continue and tags[target] != .switch_block) return error.UnsupportedBody;
        }
    }
    return body;
}

pub fn tryCall(tree: Ast, zir: Zir, stmt: Ast.Node.Index, i: Inst.Index) error{UnsupportedBody}!Inst.Index {
    var buf: [1]Ast.Node.Index = undefined;
    if (tree.nodeTag(stmt) != .@"try" or tree.fullCall(&buf, tree.nodeData(stmt).node) == null) return error.UnsupportedBody;
    const call = try tryOperand(zir, i, false, null);
    return switch (zir.instructions.items(.tag)[@backingInt(call)]) {
        .call, .field_call => call,
        else => error.UnsupportedBody,
    };
}

fn tryOperand(zir: Zir, i: Inst.Index, runtime: bool, defers: ?*[]const Inst.Index) error{UnsupportedBody}!Inst.Index {
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .@"try") return error.UnsupportedBody;
    const unwrap = zir.extraData(Inst.Try, inst.data.pl_node.payload_index);
    const body = zir.bodySlice(unwrap.end, unwrap.data.body_len);
    // AstGen omits the return's debug statement inside comptime.
    const tail: usize = if (runtime) 2 else 1;
    if (body.len <= tail) return error.UnsupportedBody;
    const actions = body[1 .. body.len - tail];
    for (actions) |d| if (zir.instructions.items(.tag)[@backingInt(d)] != .@"defer") return error.UnsupportedBody;
    if (defers) |out| out.* = actions else if (actions.len != 0) return error.UnsupportedBody;
    const code = zir.instructions.get(@backingInt(body[0]));
    const ret = zir.instructions.get(@backingInt(body[body.len - 1]));
    if (code.tag != .err_union_code or code.data.un_node.operand != unwrap.data.operand or
        (runtime and zir.instructions.items(.tag)[@backingInt(body[body.len - 2])] != .dbg_stmt) or
        ret.tag != .ret_node or ret.data.un_node.operand != body[0].toRef()) return error.UnsupportedBody;
    return unwrap.data.operand.toIndex() orelse error.UnsupportedBody;
}

fn read(source: [:0]const u8, binding: bool) !struct { Inst.Tag, @FieldType(Call, "propagation"), usize } {
    var tree = try Ast.parse(testing.allocator, source, .{ .language = .zig_0_17 });
    defer tree.deinit(testing.allocator);
    try testing.expectEqual(0, tree.errors.len);
    var zir = try frontend.AstGen.generate(testing.allocator, tree);
    defer zir.deinit(testing.allocator);
    try testing.expect(!zir.hasCompileErrors());

    const decl = tree.rootDecls()[tree.rootDecls().len - 1];
    var buf: [2]Ast.Node.Index = undefined;
    const stmts = tree.blockStatements(&buf, tree.nodeData(decl).opt_token_and_node[1]).?;
    const expr = if (binding) tree.simpleVarDecl(stmts[0]).ast.init_node.unwrap().? else stmts[stmts.len - 1];
    var result: Inst.Ref = .none;
    for (zir.instructions.items(.tag), zir.instructions.items(.data)) |tag, data| {
        if (binding and tag == .dbg_var_val) result = data.str_op.operand;
        if (!binding and tag == .ensure_result_used) result = data.un_node.operand;
    }
    const decoded = try decode(tree, zir, expr, result.toIndex().?);
    return .{ zir.instructions.items(.tag)[@backingInt(decoded.call)], decoded.propagation, decoded.defers.len };
}

test "try stays on its own side of comptime for aliases and local helpers" {
    const outer = try read("fn f() !void {} const alias = f; test { try comptime alias(); }", false);
    try testing.expectEqual(.call, outer[0]);
    try testing.expectEqual(.outside, outer[1]);
    const builtin = try read("fn f(_: u8) !void {} test { const T = @Tuple(&.{u8}); try comptime @call(.always_inline, f, T{3}); }", false);
    try testing.expectEqual(.builtin_call, builtin[0]);
    try testing.expectEqual(.outside, builtin[1]);
    const inner = try read("test { const S = struct { fn run(_: u8) !void {} }; comptime try S.run(3); }", false);
    try testing.expectEqual(.field_call, inner[0]);
    try testing.expectEqual(.inside, inner[1]);
    const plain = try read("fn f() void {} test { const local = f; comptime local(); }", false);
    try testing.expectEqual(.call, plain[0]);
    try testing.expectEqual(.none, plain[1]);
}

test "const bindings must point directly to the wrapper" {
    const prefix = "fn n() u8 { return 3; } fn m() !u8 { return 4; } test { const x";
    const suffix = "; _ = x; }";
    try testing.expectEqual(.none, (try read(prefix ++ " = comptime n()" ++ suffix, true))[1]);
    try testing.expectEqual(.outside, (try read(prefix ++ " = try comptime m()" ++ suffix, true))[1]);
    try testing.expectEqual(.inside, (try read(prefix ++ " = comptime try m()" ++ suffix, true))[1]);
    try testing.expectError(error.UnsupportedBody, read(prefix ++ ": u8 = comptime n()" ++ suffix, true));
}

test "never skip wrapper effects or replay a saved result" {
    inline for (.{ "defer g(); try comptime f();", "errdefer g(); comptime try f();" }) |stmt| {
        const decoded = try read("fn f() !void {} fn g() void {} test { " ++ stmt ++ " }", false);
        try testing.expectEqual(1, decoded[2]);
    }
    inline for (.{
        "comptime { g(); g(); }",
        "comptime get()();",
        "const saved = comptime f(); try saved;",
    }) |stmt| {
        try testing.expectError(error.UnsupportedBody, read("fn f() !void {} fn g() void {} fn get() fn () void { return g; } test { " ++ stmt ++ " }", false));
    }
}

test "file comptime declarations retain source statements and ZIR effects in order" {
    const source =
        \\fn g() u8 { return 3; }
        \\comptime {}
        \\fn f(_: u8) void {}
        \\comptime { f(g()); f(2); }
        \\comptime { f(1); f(2); @compileError("boom"); }
    ;
    var tree = try Ast.parse(testing.allocator, source, .{ .language = .zig_0_17 });
    defer tree.deinit(testing.allocator);
    try testing.expectEqual(0, tree.errors.len);
    var zir = try frontend.AstGen.generate(testing.allocator, tree);
    defer zir.deinit(testing.allocator);
    try testing.expect(!zir.hasCompileErrors());

    const decls = zir.getStructDecl(.main_struct_inst).decls;
    var buf: [2]Ast.Node.Index = undefined;
    try testing.expectError(error.UnsupportedBody, decodeDeclaration(tree, zir, decls[0], &buf));
    const empty = try decodeDeclaration(tree, zir, decls[1], &buf);
    try testing.expectEqual(tree.rootDecls()[1], empty.baseline);
    try testing.expectEqual(0, empty.statements.len);
    try testing.expectEqual(0, empty.body.len);

    const calls = try decodeDeclaration(tree, zir, decls[3], &buf);
    try testing.expectEqual(2, calls.statements.len);
    try testing.expectEqualStrings("f(g())", tree.getNodeSource(calls.statements[0]));
    try testing.expectEqualStrings("f(2)", tree.getNodeSource(calls.statements[1]));
    var count: usize = 0;
    for (calls.body) |i| {
        const inst = zir.instructions.get(@backingInt(i));
        if (inst.tag != .call) continue;
        try testing.expectEqual(calls.statements[count], inst.data.pl_node.src_node.toAbsolute(calls.baseline));
        count += 1;
    }
    try testing.expectEqual(2, count);

    const failure = try decodeDeclaration(tree, zir, decls[4], &buf);
    try testing.expectEqual(3, failure.statements.len);
    const last = zir.instructions.get(@backingInt(failure.body[failure.body.len - 1]));
    try testing.expectEqual(.compile_error, last.tag);
    try testing.expectEqual(failure.statements[2], last.data.un_node.src_node.toAbsolute(failure.baseline));
}

test "a nested break must stay inside the comptime wrapper" {
    inline for (.{ "inner", "outside", "loop" }) |target| {
        const expr = comptime if (std.mem.eql(u8, target, "loop"))
            "for (0..5) |i| { if (i == 1) break i + 1; } else unreachable"
        else
            "inner: { if (true) break :" ++ target ++ " 7; break :inner 9; }";
        const source = "fn f() u8 { return outside: { const n = comptime wrapper: {" ++
            "const x = " ++ expr ++ ";" ++
            "break :wrapper x; }; break :outside n; }; }";
        var tree = try Ast.parse(testing.allocator, source, .{ .language = .zig_0_17 });
        defer tree.deinit(testing.allocator);
        try testing.expectEqual(0, tree.errors.len);
        var zir = try frontend.AstGen.generate(testing.allocator, tree);
        defer zir.deinit(testing.allocator);
        try testing.expect(!zir.hasCompileErrors());
        const keyword = std.mem.findScalar(Ast.Node.Tag, tree.nodes.items(.tag), .@"comptime").?;
        const node = tree.nodeData(@fromBackingInt(@intCast(keyword))).node;
        const block = std.mem.findScalar(Inst.Tag, zir.instructions.items(.tag), .block_comptime).?;
        var buf: [2]Ast.Node.Index = undefined;
        const plan = valueBlock(tree, zir, node, @fromBackingInt(@intCast(block)), &buf);
        if (!std.mem.eql(u8, target, "outside")) {
            try testing.expectEqual(1, (try plan).statements.len);
        } else try testing.expectError(error.UnsupportedBody, plan);
    }
}

test "non-block comptime calls are not file declarations in Zig 0.17" {
    var tree = try Ast.parse(testing.allocator, "comptime f();", .{ .language = .zig_0_17 });
    defer tree.deinit(testing.allocator);
    try testing.expect(tree.errors.len != 0);
}
