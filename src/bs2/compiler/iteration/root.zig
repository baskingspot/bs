//! Recover a for statement from AstGen's counter loop. Sema
//! resolves the iterable's type and evaluates the expressions in the body.

const std = @import("std");
const print = std.debug.print;
const testing = std.testing;

const frontend = @import("frontend");
const Ast = frontend.Ast;
const Node = Ast.Node.Index;
const Zir = frontend.Zir;
const Inst = Zir.Inst;

pub const Loop = struct {
    /// For a bounded range the iterable is the start, and element binds
    /// the (possibly offset) counter rather than an element load.
    iterable: Inst.Ref,
    range_end: ?Inst.Ref,
    element: Inst.Ref,
    index: ?Inst.Ref,
    continue_block: Inst.Index,
    ends_break: bool,
    body: []const Inst.Index,
    statements: []const Node,
};

/// Pass the statement and its corresponding ZIR instruction. The slices
/// borrow the frontend data and, for short bodies, the caller's buffer.
pub fn decode(tree: Ast, zir: Zir, stmt: Node, loop: Inst.Index, buf: *[2]Node) error{UnsupportedBody}!Loop {
    const syntax = tree.fullFor(stmt) orelse return error.UnsupportedBody;
    if (tree.language != .zig_0_17 or syntax.inline_token != null or syntax.label_token != null or syntax.ast.else_expr != .none) return error.UnsupportedBody;
    const inputs = syntax.ast.inputs;
    const range = tree.nodeTag(inputs[0]) == .for_range;
    if (inputs.len > 2 or (range and inputs.len != 1)) return error.UnsupportedBody;
    const indexed = inputs.len == 2;
    if (indexed and tree.nodeTag(inputs[1]) != .for_range) return error.UnsupportedBody;

    const z: Reader = .{ .zir = zir };
    if (z.tag(loop) != .loop) return error.UnsupportedBody;
    const steps = z.block(loop);
    if (steps.len != 5 or z.tag(steps[0]) != .load or z.tag(steps[1]) != .block or z.tag(steps[2]) != .add_unsafe or z.tag(steps[3]) != .store_node or z.tag(steps[4]) != .repeat) return error.UnsupportedBody;
    const index = steps[0].toRef();
    const inc = z.bin(steps[2]);
    const store = z.bin(steps[3]);
    if (inc.lhs != index or inc.rhs != .one_usize or store.lhs != z.data(steps[0]).un_node.operand or store.rhs != steps[2].toRef()) return error.UnsupportedBody;

    const check = z.block(steps[1]);
    if (check.len != 2 or z.tag(check[0]) != .cmp_lt or z.tag(check[1]) != .condbr) return error.UnsupportedBody;
    const cmp = z.bin(check[0]);
    const len = cmp.rhs.toIndex() orelse return error.UnsupportedBody;
    if (cmp.lhs != index or z.tag(len) != .for_len) return error.UnsupportedBody;
    const lengths = zir.extraData(Inst.MultiOp, z.data(len).pl_node.payload_index);
    if (lengths.data.operands_len != 2 * inputs.len) return error.UnsupportedBody;
    const refs = zir.refSlice(lengths.end, lengths.data.operands_len);
    if (refs[0] == .none or range != (refs[1] != .none)) return error.UnsupportedBody;
    for (refs[2..]) |ref| if (ref != .none) return error.UnsupportedBody;

    const branch = zir.extraData(Inst.CondBr, z.data(check[1]).pl_node.payload_index);
    if (branch.data.condition != check[0].toRef() or branch.data.else_body_len != 1) return error.UnsupportedBody;
    const yes = zir.bodySlice(branch.end, branch.data.then_body_len);
    const no = zir.bodySlice(branch.end + yes.len, 1);
    if (yes.len == 0 or !z.voidBreak(no[0], loop) or !z.voidBreak(yes[yes.len - 1], steps[1])) return error.UnsupportedBody;
    // Comptime scopes have neither a trace restore nor debug bindings.
    const restore = yes.len >= 2 and z.tag(yes[yes.len - 2]) == .restore_err_ret_index_unconditional;
    const discarded = range and std.mem.eql(u8, tree.tokenSlice(syntax.payload_token), "_");
    if (!restore and !discarded) return error.UnsupportedBody;
    const end = yes.len - 1 - @as(usize, @intFromBool(restore));
    var prefix: usize = 0;
    var element: Inst.Ref = .none;
    if (!discarded) {
        element = index;
        if (!range or z.tag(yes[0]) == .add) {
            if (z.tag(yes[0]) != (if (range) Inst.Tag.add else .elem_val)) return error.UnsupportedBody;
            const elem = z.bin(yes[0]);
            if (elem.lhs != refs[0] or elem.rhs != index) return error.UnsupportedBody;
            element = yes[0].toRef();
            prefix = 1;
        }
        // AstGen inserts a reference next to the value when a field or method
        // takes its address. The capture still binds the value itself.
        if (z.tag(yes[prefix]) == .ref and z.data(yes[prefix]).un_tok.operand == element) prefix += 1;
        if (prefix >= end or !z.capture(yes[prefix], element)) return error.UnsupportedBody;
        prefix += 1;
        if (indexed) {
            // Only a zero-based counter binds the load directly.
            if (prefix >= end or !z.capture(yes[prefix], index)) return error.UnsupportedBody;
            prefix += 1;
        }
    }

    // A braced body can end with a debug marker after the explicit exit.
    var body = yes[prefix..end];
    if (body.len >= 2 and z.tag(body[body.len - 2]) == .dbg_stmt and z.tag(body[body.len - 1]) == .extended and z.data(body[body.len - 1]).extended.opcode == .dbg_empty_stmt) body = body[0 .. body.len - 2];
    const expr = syntax.ast.then_expr;
    const statements = tree.blockStatements(buf, expr) orelse blk: {
        buf[0] = expr;
        break :blk buf[0..1];
    };
    const terminal = statements.len != 0 and loopControl(tree, statements[statements.len - 1]);
    const ends_break = terminal and tree.nodeTag(statements[statements.len - 1]) == .@"break";
    if (terminal and (body.len == 0 or !z.voidBreak(body[body.len - 1], if (ends_break) loop else steps[1]))) return error.UnsupportedBody;
    try validateStatements(tree, zir, body, statements[0 .. statements.len - @intFromBool(terminal)], true);
    return .{
        .iterable = refs[0],
        .range_end = if (range) refs[1] else null,
        .element = element,
        .index = if (indexed) index else null,
        .continue_block = steps[1],
        .ends_break = ends_break,
        .body = body,
        .statements = statements,
    };
}

pub fn validateStatements(tree: Ast, zir: Zir, body: []const Inst.Index, statements: []const Node, loop_body: bool) error{UnsupportedBody}!void {
    const z: Reader = .{ .zir = zir };
    var n: usize = 0;
    for (body) |inst| {
        const tag = z.tag(inst);
        switch (tag) {
            .store_node, .dbg_var_val, .ensure_result_used, .ensure_result_non_error => {},
            .store_to_inferred_ptr, .dbg_var_ptr => return error.UnsupportedBody,
            else => continue,
        }
        if (n == statements.len or !matches(tree, statements[n], tag, loop_body)) return error.UnsupportedBody;
        n += 1;
    }
    if (n != statements.len) return error.UnsupportedBody;
}

pub fn loopControl(tree: Ast, node: Node) bool {
    if (tree.nodeTag(node) != .@"break" and tree.nodeTag(node) != .@"continue") return false;
    const label, const operand = tree.nodeData(node).opt_token_and_opt_node;
    return label == .none and (operand == .none or tree.nodeTag(node) == .@"break");
}

pub fn assignment(tree: Ast, node: Node) bool {
    return switch (tree.nodeTag(node)) {
        .assign_shl, .assign_shl_sat, .assign_shr => true,
        .assign, .assign_add, .assign_sub, .assign_mul, .assign_add_wrap, .assign_sub_wrap, .assign_mul_wrap, .assign_add_sat, .assign_sub_sat, .assign_mul_sat, .assign_div, .assign_mod, .assign_bit_and, .assign_bit_or, .assign_bit_xor => true,
        else => false,
    };
}

pub fn simpleIf(tree: Ast, node: Node, loop_body: bool) bool {
    if (tree.nodeTag(node) != .if_simple) return false;
    const branch = tree.ifSimple(node);
    if (branch.payload_token != null) return false;
    var buf: [2]Node = undefined;
    const action = if (tree.blockStatements(&buf, branch.ast.then_expr)) |stmts| blk: {
        if (stmts.len != 1) return false;
        break :blk stmts[0];
    } else branch.ast.then_expr;
    return switch (tree.nodeTag(action)) {
        .@"return", .unreachable_literal => true,
        .@"break", .@"continue" => loop_body and loopControl(tree, action),
        else => assignment(tree, action),
    };
}

fn matches(tree: Ast, node: Node, tag: Inst.Tag, loop_body: bool) bool {
    switch (tag) {
        .store_node => return assignment(tree, node),
        .ensure_result_non_error => return loop_body and tree.nodeTag(node) == .assign,
        .ensure_result_used => return simpleIf(tree, node, loop_body),
        .dbg_var_val => {
            if (tree.nodeTag(node) != .simple_var_decl) return false;
            const local = tree.simpleVarDecl(node);
            return local.comptime_token == null and tree.tokenTag(local.ast.mut_token) == .keyword_const;
        },
        else => return false,
    }
}

const Reader = struct {
    zir: Zir,

    fn tag(z: Reader, i: Inst.Index) Inst.Tag {
        return z.zir.instructions.items(.tag)[@backingInt(i)];
    }

    fn data(z: Reader, i: Inst.Index) Inst.Data {
        return z.zir.instructions.items(.data)[@backingInt(i)];
    }

    fn block(z: Reader, i: Inst.Index) []const Inst.Index {
        const b = z.zir.extraData(Inst.Block, z.data(i).pl_node.payload_index);
        return z.zir.bodySlice(b.end, b.data.body_len);
    }

    fn bin(z: Reader, i: Inst.Index) Inst.Bin {
        return z.zir.extraData(Inst.Bin, z.data(i).pl_node.payload_index).data;
    }

    fn capture(z: Reader, i: Inst.Index, ref: Inst.Ref) bool {
        return z.tag(i) == .dbg_var_val and z.data(i).str_op.operand == ref;
    }

    fn voidBreak(z: Reader, i: Inst.Index, target: Inst.Index) bool {
        if (z.tag(i) != .@"break") return false;
        const br = z.data(i).@"break";
        return br.operand == .void_value and z.zir.extraData(Inst.Break, br.payload_index).data.block_inst == target;
    }
};

const Fixture = struct {
    tree: Ast,
    zir: Zir,
    buf: [2]Node = undefined,

    fn init(source: [:0]const u8) !Fixture {
        var tree = try Ast.parse(testing.allocator, source, .{ .language = .zig_0_17 });
        errdefer tree.deinit(testing.allocator);
        var zir = try frontend.AstGen.generate(testing.allocator, tree);
        errdefer zir.deinit(testing.allocator);
        try testing.expect(!zir.hasCompileErrors());
        return .{ .tree = tree, .zir = zir };
    }

    fn deinit(f: *Fixture) void {
        f.zir.deinit(testing.allocator);
        f.tree.deinit(testing.allocator);
        f.* = undefined;
    }

    fn read(f: *Fixture) !Loop {
        for (f.tree.nodes.items(.tag), 0..) |tag, n| {
            if (tag != .for_simple and tag != .@"for") continue;
            for (f.zir.instructions.items(.tag), 0..) |op, i| {
                if (op == .loop or op == .block_inline) return decode(f.tree, f.zir, @fromBackingInt(@intCast(n)), @fromBackingInt(@intCast(i)), &f.buf);
            }
        }
        return error.MissingLoop;
    }
};

test "single assignment uses the captured array element" {
    var f = try Fixture.init("fn sum(xs: [3]u8) u8 { var s: u8 = 0; for (xs) |x| s = x; return s; }");
    defer f.deinit();
    const loop = try f.read();
    const z: Reader = .{ .zir = f.zir };
    try testing.expect(loop.index == null);
    try testing.expectEqual(.param, z.tag(loop.iterable.toIndex().?));
    try testing.expectEqual(1, loop.statements.len);
    try testing.expectEqual(.assign, f.tree.nodeTag(loop.statements[0]));
    for (loop.body) |i| if (z.tag(i) == .store_node) {
        try testing.expectEqual(loop.element, z.bin(i).rhs);
        return;
    };
    return error.MissingStore;
}

test "indexed slice keeps binding, guard and update in execution order" {
    var f = try Fixture.init(
        \\fn sum(xs: []const u8) u8 {
        \\    var s: u8 = 0;
        \\    for (xs, 0..) |x, i| {
        \\        const t = x + 1;
        \\        if (i == 2) return t;
        \\        s += t;
        \\    }
        \\    return s;
        \\}
    );
    defer f.deinit();
    const loop = try f.read();
    const z: Reader = .{ .zir = f.zir };
    try testing.expectEqual(loop.index.?, z.bin(loop.element.toIndex().?).rhs);
    const nodes = [_]Ast.Node.Tag{ .simple_var_decl, .if_simple, .assign_add };
    for (nodes, loop.statements) |tag, node| try testing.expectEqual(tag, f.tree.nodeTag(node));
    const markers = [_]Inst.Tag{ .dbg_var_val, .ensure_result_used, .store_node };
    var n: usize = 0;
    for (loop.body) |i| switch (z.tag(i)) {
        .dbg_var_val, .ensure_result_used, .store_node => {
            try testing.expectEqual(markers[n], z.tag(i));
            n += 1;
        },
        else => {},
    };
    try testing.expectEqual(markers.len, n);
}

test "a method call takes a reference to the element before the debug binding" {
    var f = try Fixture.init(
        \\const Point = struct { x: u32, y: u32, fn sum(p: Point) u32 { return p.x + p.y; } };
        \\fn total(xs: []const Point) u32 { var n: u32 = 0; for (xs) |x| n += x.sum(); return n; }
    );
    defer f.deinit();
    const loop = try f.read();
    try testing.expectEqual(1, loop.statements.len);
    try testing.expectEqual(.assign_add, f.tree.nodeTag(loop.statements[0]));
}

test "guarded return without braces" {
    var f = try Fixture.init("fn first(xs: []u8) u8 { for (xs) |x| if (x > 0) return x; return 0; }");
    defer f.deinit();
    const loop = try f.read();
    try testing.expectEqual(1, loop.statements.len);
    try testing.expectEqual(.if_simple, f.tree.nodeTag(loop.statements[0]));
}

test "range captures and terminal loop control" {
    inline for (.{ "for (0..4) |i| { s += i; continue; }", "for (2..4) |i| { s += i; break; }" }, .{ false, true }) |stmt, exits| {
        var f = try Fixture.init("fn sum() usize { var s: usize = 0; " ++ stmt ++ " return s; }");
        defer f.deinit();
        const loop = try f.read();
        try testing.expectEqual(exits, loop.ends_break);
        try testing.expect(loop.range_end != null);
    }
}

test "reject extra inputs, unsupported captures and unaccounted statements" {
    inline for (.{
        "inline for (xs) |x| s += x;",
        "for (xs) |x| { s += x; } else { s += 1; }",
        "for (xs) |*x| s += x.*;",
        "for (0..3, 0..) |i, j| s += i + j;",
        "for (xs, xs) |x, y| s += x + y;",
        "for (xs, 1..) |x, i| s += x + i;",
        "for (xs, 0..3) |x, i| s += x + i;",
        "for (xs, 0..) |_, i| s += i;",
        "for (xs) |x| { defer touch(x); s += x; }",
        "for (xs) |x| { touch(x); s += x; }",
        "for (xs) |x| { var t = x; t += 1; s += t; }",
    }) |stmt| {
        errdefer print("failed fixture: {s}\n", .{stmt});
        var f = try Fixture.init("fn sum(xs: [3]usize) usize { var s: usize = xs[0]; " ++ stmt ++ " return s; } fn touch(_: usize) void {}");
        defer f.deinit();
        try testing.expectError(error.UnsupportedBody, f.read());
    }
}
