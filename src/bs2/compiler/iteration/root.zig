//! Recover loop captures and control flow from AstGen. Sema resolves
//! types and evaluates the expressions on each edge.

const std = @import("std");
const print = std.debug.print;
const testing = std.testing;

const Stores = @import("aggregate").Stores;
const cleanups = @import("cleanups");
const frontend = @import("frontend");
const Ast = frontend.Ast;
const Node = Ast.Node.Index;
const Zir = frontend.Zir;
const Inst = Zir.Inst;

/// A counted loop can stop at its limit. Other loops must suppress the
/// next poll, and any observable exhaustion needs a distinct break edge.
pub const Flow = struct {
    kind: enum { counter, poll, transfer },
    form: enum { plain, statements, value, terminating },

    pub const Edge = enum {
        advance,
        stop,
        clear,
        leave_label,
        save,

        pub fn clearsActive(e: Edge) bool {
            return e == .clear or e == .save;
        }
    };
    pub const Exit = enum { fallthrough, @"continue", @"break" };

    pub fn edge(f: Flow, exit: Exit) Edge {
        switch (exit) {
            .@"continue" => return .advance,
            // A labeled exit follows the last ordinary statement. A
            // continue earlier in the body bypasses that transfer.
            .fallthrough => if (f.kind != .transfer) return .advance,
            .@"break" => {},
        }
        return switch (f.form) {
            .value, .terminating => .save,
            .statements => .clear,
            .plain => if (f.kind == .counter) .stop else .clear,
        };
    }

    pub const Exhaustion = enum { done, select, guard, fallback };

    /// Local breaks and breaks to a shared label bypass the handler. A terminating else
    /// must keep the break path even for a statically empty input: it
    /// has no value of its own to bind to the loop result.
    pub fn exhaustion(f: Flow, has_break: bool) Exhaustion {
        return switch (f.form) {
            .plain => .done,
            .value => .fallback,
            .terminating => .guard,
            .statements => if (has_break) .guard else .select,
        };
    }
};

/// Open counters and many pointers supply no bound. Keep the first
/// constant as the witness even if runtime bounds precede it.
pub const Bounds = struct {
    index: ?usize = null,
    length: ?u64 = null,

    pub fn include(b: *Bounds, index: usize, length: ?u64) error{Mismatch}!void {
        if (b.length) |known| {
            if (length != null and length.? != known) return error.Mismatch;
        } else if (b.index == null or length != null) {
            b.* = .{ .index = index, .length = length };
        }
    }
};

test "runtime bounds never obscure conflicting constant lengths" {
    var bounds: Bounds = .{};
    try bounds.include(0, null);
    try testing.expectEqual(0, bounds.index.?);
    try bounds.include(2, 0);
    try bounds.include(3, null);
    try bounds.include(4, 0);
    try testing.expectError(error.Mismatch, bounds.include(5, 1));
    try testing.expectEqual(2, bounds.index.?);
    try testing.expectEqual(0, bounds.length.?);
}

pub const Input = struct {
    /// A discard still contributes a length, but has no capture instruction.
    capture: Inst.Ref,
    source: union(enum) {
        range: struct { start: Inst.Ref, end: Inst.Ref },
        element: struct { iterable: Inst.Ref, by_ref: bool, token: Ast.TokenIndex },
    },
};

pub const Loop = struct {
    continue_block: Inst.Index,
    ends_break: bool,
    outer_target: ?Inst.Index,
    /// A call on the exhaustion edge may return void. Keep the entire
    /// arm until Sema knows whether the loop is used as an expression.
    fallback: ?Inst.Ref,
    exhaustion: []const Inst.Index,
    body: []const Inst.Index,
    /// Excludes the terminal break or continue checked by decode.
    statements: []const Node,
};

/// Pass the statement and its corresponding ZIR instruction. The slices
/// borrow the frontend data and, for short bodies, the caller's buffer.
/// Write analysis only needs the body and passes null for the inputs.
pub fn decode(tree: Ast, zir: Zir, syntax: Ast.full.For, baseline: Node, loop: Inst.Index, buf: *[2]Node, out: ?[]Input) error{UnsupportedBody}!Loop {
    if (tree.language != .zig_0_17) return error.UnsupportedBody;
    const inputs = syntax.ast.inputs;
    const unroll = syntax.inline_token != null;

    const z: Reader = .{ .zir = zir };
    const loop_tag: Inst.Tag = if (unroll) .block_inline else .loop;
    const block_tag: Inst.Tag = if (unroll) .block_inline else .block;
    const repeat_tag: Inst.Tag = if (unroll) .repeat_inline else .repeat;
    const branch_tag: Inst.Tag = if (unroll) .condbr_inline else .condbr;
    if (z.tag(loop) != loop_tag) return error.UnsupportedBody;
    const steps = z.block(loop);
    if (steps.len == 0 or z.tag(steps[0]) != .load) return error.UnsupportedBody;
    const index = steps[0].toRef();
    // A zero-based counter is bound directly to the header load, so
    // taking its address inserts a ref here rather than beside the name.
    const rest = steps[z.afterRef(steps, 1, index)..];
    if (rest.len != 4 or z.tag(rest[0]) != block_tag or z.tag(rest[1]) != .add_unsafe or z.tag(rest[2]) != .store_node or z.tag(rest[3]) != repeat_tag) return error.UnsupportedBody;
    const step = rest[0];
    const inc = z.bin(rest[1]);
    const store = z.bin(rest[2]);
    if (inc.lhs != index or inc.rhs != .one_usize or store.lhs != z.data(steps[0]).un_node.operand or store.rhs != rest[1].toRef()) return error.UnsupportedBody;

    const check = z.block(step);
    if (check.len != 2 or z.tag(check[0]) != .cmp_lt or z.tag(check[1]) != branch_tag) return error.UnsupportedBody;
    const cmp = z.bin(check[0]);
    const len = cmp.rhs.toIndex() orelse return error.UnsupportedBody;
    if (cmp.lhs != index or z.tag(len) != .for_len) return error.UnsupportedBody;
    const lengths = zir.extraData(Inst.MultiOp, z.data(len).pl_node.payload_index);
    if (lengths.data.operands_len != 2 * inputs.len) return error.UnsupportedBody;
    const refs = zir.refSlice(lengths.end, lengths.data.operands_len);

    const branch = zir.extraData(Inst.CondBr, z.data(check[1]).pl_node.payload_index);
    if (branch.data.condition != check[0].toRef() or branch.data.else_body_len == 0) return error.UnsupportedBody;
    const yes = zir.bodySlice(branch.end, branch.data.then_body_len);
    const no = zir.bodySlice(branch.end + yes.len, branch.data.else_body_len);
    const exit = no[no.len - 1];
    if (yes.len == 0 or !z.voidBreak(yes[yes.len - 1], step)) return error.UnsupportedBody;
    var fallback: ?Inst.Ref = null;
    var exhaustion: []const Inst.Index = &.{};
    if (syntax.ast.else_expr.unwrap()) |other| {
        fallback = valueFallback(tree, zir, other, loop, exit);
        if (unroll and fallback == null and !z.voidBreak(exit, loop) and !returnsOnExhaustion(tree, other) and !continuesOuter(tree, other) and z.tag(exit) != .compile_error) return error.UnsupportedBody;
        exhaustion = no;
    } else if (no.len != 1 or !z.voidBreak(exit, loop)) return error.UnsupportedBody;
    // Comptime scopes have neither a trace restore nor debug bindings.
    const restore = yes.len >= 2 and z.tag(yes[yes.len - 2]) == .restore_err_ret_index_unconditional;
    const end = yes.len - 1 - @as(usize, @intFromBool(restore));
    var prefix: usize = 0;
    var token = syntax.payload_token;
    for (inputs, 0..) |node, n| {
        const by_ref = tree.tokenTag(token) == .asterisk;
        const name = token + @intFromBool(by_ref);
        const first = refs[2 * n];
        const last = refs[2 * n + 1];
        const range = tree.nodeTag(node) == .for_range;
        var input: Input = if (range) blk: {
            if (by_ref or (first == .none) != (last == .none)) return error.UnsupportedBody;
            break :blk .{ .capture = .none, .source = .{ .range = .{ .start = first, .end = last } } };
        } else blk: {
            if (first == .none or last != .none) return error.UnsupportedBody;
            break :blk .{ .capture = .none, .source = .{ .element = .{ .iterable = first, .by_ref = by_ref, .token = token } } };
        };
        token = name + 2;
        if (!std.mem.eql(u8, tree.tokenSlice(name), "_")) {
            // Zero starts share the index itself. For an open range the
            // add is the only instruction retaining a nonzero start.
            if (range and (prefix == end or z.tag(yes[prefix]) != .add or z.data(yes[prefix]).pl_node.src_node.toAbsolute(baseline) != node)) {
                input.capture = index;
            } else {
                const tag: Inst.Tag = if (range) .add else if (by_ref) .elem_ptr else .elem_val;
                if (prefix == end or z.tag(yes[prefix]) != tag) return error.UnsupportedBody;
                const op = z.bin(yes[prefix]);
                if (op.rhs != index or (first != .none and op.lhs != first)) return error.UnsupportedBody;
                if (range) input.source.range.start = op.lhs;
                input.capture = yes[prefix].toRef();
                prefix += 1;
            }
            prefix = if (restore) try z.afterCapture(yes[0..end], prefix, input.capture) else z.afterRef(yes[0..end], prefix, input.capture);
        }
        if (out) |dest| dest[n] = input;
    }

    // A braced body can end with a debug marker after the explicit exit.
    var body = yes[prefix..end];
    if (body.len >= 2 and z.tag(body[body.len - 2]) == .dbg_stmt and z.tag(body[body.len - 1]) == .extended and z.data(body[body.len - 1]).extended.opcode == .dbg_empty_stmt) body = body[0 .. body.len - 2];
    const expr = syntax.ast.then_expr;
    // A labeled body owns a break target and remains one block in ZIR.
    const statements = if (scopeStatement(tree, expr, &.{expr})) tree.blockStatements(buf, expr).? else blk: {
        buf[0] = expr;
        break :blk buf[0..1];
    };
    // A terminal inline break can supply the only value, without an else.
    const tail = try terminalExit(tree, zir, statements, body, loop, step, unroll or syntax.ast.else_expr != .none);
    return .{
        .continue_block = step,
        .ends_break = tail.ends_break,
        .outer_target = tail.outer_target,
        .fallback = fallback,
        .exhaustion = exhaustion,
        .body = body,
        .statements = tail.statements,
    };
}

pub const Tail = struct {
    statements: []const Node,
    ends_break: bool,
    outer_target: ?Inst.Index,
};

/// In discard position AstGen checks the operand separately, then restores
/// the error trace (if needed) and breaks with void.
pub fn discardedExit(zir: Zir, body: []const Inst.Index) ?Inst.Index {
    const z: Reader = .{ .zir = zir };
    if (body.len < 2) return null;
    const last = body[body.len - 1];
    if (z.tag(last) != .@"break" or z.data(last).@"break".operand != .void_value) return null;
    var i = body.len - 2;
    const inst = body[i];
    if (i != 0 and (z.tag(inst) == .restore_err_ret_index_unconditional or
        (z.tag(inst) == .extended and z.data(inst).extended.opcode == .restore_err_ret_index))) i -= 1;
    return if (z.tag(body[i]) == .ensure_result_non_error) body[i] else null;
}

/// AstGen encodes both transfers as breaks. Only the destination loop
/// knows whether the target enters its step or skips it.
pub fn terminalExit(tree: Ast, zir: Zir, statements: []const Node, body: []const Inst.Index, loop: Inst.Index, step: Inst.Index, value: bool) !Tail {
    const none: Tail = .{ .statements = statements, .ends_break = false, .outer_target = null };
    if (statements.len == 0) return none;
    const last = ungroup(tree, statements[statements.len - 1]);
    const local = switch (tree.nodeTag(last)) {
        .@"break" => loop,
        .@"continue" => step,
        else => return none,
    };
    if (body.len == 0) return error.UnsupportedBody;
    const action = body[body.len - 1];
    const z: Reader = .{ .zir = zir };
    const prefix = statements[0 .. statements.len - 1];
    if (z.breakOperand(action, local)) |operand| {
        if (operand != .void_value and (local != loop or (!value and z.tag(loop) != .loop))) return error.UnsupportedBody;
        return .{ .statements = prefix, .ends_break = local == loop, .outer_target = null };
    }
    if (z.tag(loop) == .block_inline or tree.nodeData(last).opt_token_and_opt_node[0] == .none or z.tag(action) != .@"break") return error.UnsupportedBody;
    // Sema resolves the destination, including a block receiving the loop's value.
    return .{ .statements = prefix, .ends_break = false, .outer_target = z.breakTarget(action) };
}

/// A labeled break takes its peer from the target, not the innermost
/// loop. A `while (true)` has no exhaustion edge to contribute void.
pub fn voidPeer(tree: Ast, zir: Zir, baseline: Node, action: Inst.Index) ?struct { loop: Node, operand: Node } {
    const z: Reader = .{ .zir = zir };
    if (z.tag(action) != .@"break") return null;
    const br = zir.extraData(Inst.Break, z.data(action).@"break".payload_index).data;
    if (z.tag(br.block_inst) != .loop) return null;
    const node = z.data(br.block_inst).pl_node.src_node.toAbsolute(baseline);
    if (tree.fullFor(node)) |loop| {
        if (loop.ast.else_expr != .none) return null;
    } else if (tree.fullWhile(node)) |loop| {
        if (loop.ast.else_expr != .none) return null;
        const cond = Branch.read(zir, z.block(br.block_inst)[0]) catch return null;
        if (cond.condition == .bool_true) return null;
    } else return null;
    return .{ .loop = node, .operand = (br.operand_src_node.unwrap() orelse return null).toAbsolute(baseline) };
}

/// A missing arm may store void into the initializer's result pointer
/// instead of returning an as_node operand to the conditional.
pub fn missingResult(zir: Zir, branch: Branch, target: Inst.Index) ?Inst.Index {
    const z: Reader = .{ .zir = zir };
    const no = branch.no;
    if (no.len == 2 and z.tag(no[0]) == .store_node and z.voidBreak(no[1], target) and voidDestination(zir, no[0]) != null) return no[0];
    return z.voidCast(no, target);
}

pub fn voidDestination(zir: Zir, inst: Inst.Index) ?Inst.Ref {
    const z: Reader = .{ .zir = zir };
    switch (z.tag(inst)) {
        .store_node => {
            const store = z.bin(inst);
            if (store.rhs != .void_value) return null;
            const ptr = store.lhs.toIndex() orelse return null;
            if (z.tag(ptr) != .alloc_mut and z.tag(ptr) != .alloc) return null;
            return z.data(ptr).un_node.operand;
        },
        .as_node => {
            const as = zir.extraData(Inst.As, z.data(inst).pl_node.payload_index).data;
            return if (as.operand == .void_value) as.dest_type else null;
        },
        else => return null,
    }
}

/// AstGen emits an explicit coercion even when a bare break carries no
/// operand. Check the body before exhaustion, as a break has its own site.
pub fn voidResult(zir: Zir, target: Inst.Index) ?Inst.Index {
    const z: Reader = .{ .zir = zir };
    const body = z.block(target);
    if (z.tag(target) == .block) return z.voidCast(body, target);
    for (body) |step| {
        if (z.tag(step) != .block) continue;
        const branch = Branch.read(zir, step) catch return null;
        const counted = z.tag(body[0]) == .load;
        if (!counted and branch.condition != .bool_true and branch.condition != .bool_false and !runtimeTest(zir, branch.condition)) return null;
        if (branch.condition != .bool_false) {
            const yes = if (z.tag(branch.yes[0]) == .block) z.block(branch.yes[0]) else branch.yes;
            if (z.voidCast(yes, target)) |cast| return cast;
        }
        return if (branch.condition == .bool_true) null else z.voidCast(branch.no, target);
    }
    return null;
}

/// Only a return at the end of the enclosing value block is bypassed
/// by a break to that block. Named errors carry a token, not a node.
pub fn exhaustionReturn(tree: Ast, zir: Zir, baseline: Node, target: Inst.Index, last: Inst.Index) ?Node {
    const z: Reader = .{ .zir = zir };
    if (z.tag(target) != .block) return null;
    const body = z.block(target);
    if (body.len == 0 or body[body.len - 1] != last) return null;
    return switch (z.tag(last)) {
        .ret_node, .ret_load => z.data(last).un_node.src_node.toAbsolute(baseline),
        .ret_err_value => blk: {
            var buf: [2]Node = undefined;
            const statements = tree.blockStatements(&buf, z.data(target).pl_node.src_node.toAbsolute(baseline)) orelse return null;
            if (statements.len == 0) return null;
            break :blk ungroup(tree, statements[statements.len - 1]);
        },
        else => null,
    };
}

/// Follow the value's dependencies only on exhaustion. A statement block
/// with other effects must instead keep its entire body, including defers.
pub fn valueFallback(tree: Ast, zir: Zir, other: Node, loop: Inst.Index, exit: Inst.Index) ?Inst.Ref {
    const z: Reader = .{ .zir = zir };
    if (singleAction(tree, other) == null) {
        const operand = z.breakOperand(exit, loop) orelse return null;
        const block = operand.toIndex() orelse return null;
        if (z.tag(block) != .block or !tree.isTokenPrecededByTags(tree.nodeMainToken(ungroup(tree, other)), &.{ .identifier, .colon })) return null;
        return operand;
    }
    if (z.tag(exit) == .@"unreachable") return .unreachable_value;
    if (z.tag(exit) == .panic) {
        const message = z.data(exit).un_node.operand.toIndex() orelse return null;
        return if (z.tag(message) == .str) .unreachable_value else null;
    }
    const operand = z.breakOperand(exit, loop) orelse return null;
    return if (operand == .void_value) null else operand;
}

pub const Scope = union(enum) { runtime_body: Node, inline_body: Node, step };

pub const ErrorLoop = struct {
    call: Inst.Index,
    payload: Inst.Ref,
    code: Inst.Ref,
};

pub fn exitsFunction(tag: Inst.Tag) bool {
    return switch (tag) {
        .ret_node, .ret_load, .ret_err_value, .@"unreachable", .panic => true,
        else => false,
    };
}

/// A mutable slot can prove a decision runtime even if lowering its
/// undefined value failed. Other inputs need Sema's evaluated edge.
pub fn runtimeTest(zir: Zir, ref: Inst.Ref) bool {
    const z: Reader = .{ .zir = zir };
    const i = ref.toIndex() orelse return false;
    return switch (z.tag(i)) {
        .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte => blk: {
            const bin = z.bin(i);
            break :blk z.runtimeLoad(bin.lhs) or z.runtimeLoad(bin.rhs);
        },
        .is_non_null, .is_non_err, .bool_not => z.runtimeLoad(z.data(i).un_node.operand),
        else => z.runtimeLoad(ref),
    };
}

pub fn checkedContinue(zir: Zir, body: []const Inst.Index, baseline: Node, step: Inst.Index) ?Node {
    const z: Reader = .{ .zir = zir };
    for (body) |inst| {
        if (z.tag(inst) != .check_comptime_control_flow) continue;
        const check = z.data(inst).un_node;
        if (check.operand.toIndex() == step) return check.src_node.toAbsolute(baseline);
    }
    return null;
}

pub const WhileContinue = struct { condition: Inst.Ref, action: Node };

/// A transfer to an enclosing inline step isn't a runtime carried edge.
pub fn whileContinue(zir: Zir, loop: Inst.Index, baseline: Node, step: Inst.Index) ?WhileContinue {
    const z: Reader = .{ .zir = zir };
    const parts = z.block(loop);
    if (parts.len == 0 or z.tag(parts[0]) != .block) return null;
    const branch = Branch.read(zir, parts[0]) catch return null;
    for (branch.yes) |part| {
        if (z.tag(part) != .block) continue;
        const action = checkedContinue(zir, z.block(part), baseline, step) orelse continue;
        return .{ .condition = branch.condition, .action = action };
    }
    return null;
}

pub const Branch = struct {
    condition: Inst.Ref,
    yes: []const Inst.Index,
    no: []const Inst.Index,

    pub const Targets = struct {
        value_block: bool = false,
        inline_loop: bool = false,
        step: ?Inst.Index = null,
        loop_value: ?Inst.Index = null,
        label: ?Inst.Index = null,
    };

    pub const Order = enum { then_first, else_first, invalid_value };

    fn terminatesArm(z: Reader, last: Inst.Index) bool {
        const tag = z.tag(last);
        if (tag != .condbr) return exitsFunction(tag) or tag == .switch_continue;
        // An errdefer can split a single return into two cleanup paths.
        _ = cleanups.conditionalReturn(z.zir, last) catch return false;
        return true;
    }

    /// Isolate a terminating arm so the live arm can bind the enclosing value.
    /// A possible exit can change emission order but cannot prove termination.
    pub fn statementOrder(b: Branch, tree: Ast, zir: Zir, block: Inst.Index, fallback: ?Node, targets: Targets) Order {
        const z: Reader = .{ .zir = zir };
        const first = b.yes[b.yes.len - 1];
        const last = b.no[b.no.len - 1];
        if (z.tag(first) != .@"break") {
            if (targets.value_block and !targets.inline_loop and !terminatesArm(z, first)) return .invalid_value;
            return .then_first;
        }
        if (fallback != null and terminatesArm(z, last)) return .else_first;

        const yes = z.breakTarget(first);
        const no = if (z.tag(last) == .@"break") z.breakTarget(last) else null;
        if (targets.value_block and !targets.inline_loop and yes != targets.step and yes != targets.loop_value) {
            if (yes != block or no == null or (no != block and no != targets.loop_value)) return .invalid_value;
        }
        // Prefer a definite then exit over an else-if that may terminate
        // after comptime selection despite AstGen's trailing void break.
        const other = fallback orelse return .then_first;
        if (yes != block) return .then_first;
        if (tree.fullIf(other) != null) return .else_first;
        if (no != null and no != block and (targets.step != null or no == targets.label)) return .else_first;
        if (targets.inline_loop and z.tag(last) == .break_inline) return .else_first;
        return .then_first;
    }

    pub fn read(zir: Zir, block: Inst.Index) !Branch {
        const z: Reader = .{ .zir = zir };
        const body = z.block(block);
        if (body.len == 0) return error.UnsupportedExpression;
        const branch = body[body.len - 1];
        const expected: Inst.Tag = if (z.tag(block) == .block_inline) .condbr_inline else .condbr;
        if (z.tag(branch) != expected) return error.UnsupportedExpression;
        const cond = zir.extraData(Inst.CondBr, z.data(branch).pl_node.payload_index);
        if (cond.data.then_body_len == 0 or cond.data.else_body_len == 0) return error.UnsupportedExpression;
        return .{
            .condition = cond.data.condition,
            .yes = zir.bodySlice(cond.end, cond.data.then_body_len),
            .no = zir.bodySlice(cond.end + cond.data.then_body_len, cond.data.else_body_len),
        };
    }

    /// Consume only projections of this poll. The remaining arms start
    /// at the continue block and the exhaustion expression respectively.
    pub fn whileCaptures(b: *Branch, tree: Ast, zir: Zir, loop: Ast.full.While, checks: []const Inst.Index) !?ErrorLoop {
        const z: Reader = .{ .zir = zir };
        const check_void = loop.payload_token == null and loop.error_token != null;
        if (checks.len != @intFromBool(check_void)) return error.UnsupportedBody;
        if (loop.payload_token == null and !check_void) return null;
        const check = b.condition.toIndex() orelse return error.UnsupportedBody;
        const fallible = loop.error_token != null;
        const expected: Inst.Tag = if (fallible) .is_non_err else .is_non_null;
        if (z.tag(check) != expected) return error.UnsupportedBody;
        const source = z.data(check).un_node.operand;
        // AstGen puts the implicit void check before repeat, outside the success arm.
        if (check_void and (z.tag(checks[0]) != .ensure_err_union_payload_void or z.data(checks[0]).un_node.operand != source)) return error.UnsupportedBody;
        const payload: Inst.Ref = if (loop.payload_token) |name| try z.projection(&b.yes, source, if (fallible) .err_union_payload_unsafe else .optional_payload_unsafe, tree.tokenSlice(name)) else .none;
        const err = loop.error_token orelse return null;
        const code = try z.projection(&b.no, source, .err_union_code, tree.tokenSlice(err));
        return .{ .call = source.toIndex() orelse return error.UnsupportedBody, .payload = payload, .code = code };
    }
};

/// Identify the local polled by `while (it.method(...)) |value|` before
/// its initializer is lowered. The capture still has to match in whileCaptures.
pub fn pollReceiver(zir: Zir, loop: Inst.Index) ?Inst.Ref {
    const z: Reader = .{ .zir = zir };
    if (z.tag(loop) != .loop) return null;
    const body = z.block(loop);
    if (body.len != 2 or z.tag(body[0]) != .block) return null;
    const branch = Branch.read(zir, body[0]) catch return null;
    const check = branch.condition.toIndex() orelse return null;
    if (z.tag(check) != .is_non_null) return null;
    const call = z.data(check).un_node.operand.toIndex() orelse return null;
    if (z.tag(call) != .field_call) return null;
    return zir.extraData(Inst.FieldCall, z.data(call).pl_node.payload_index).data.obj_ptr;
}

pub fn isCounter(zir: Zir, store: Inst.Bin) bool {
    const z: Reader = .{ .zir = zir };
    const alloc = store.lhs.toIndex() orelse return false;
    return store.rhs == .zero_usize and (z.tag(alloc) == .alloc or z.tag(alloc) == .alloc_comptime_mut) and z.data(alloc).un_node.operand == .usize_type;
}

// A for expression initializes its private index before the store that
// consumes the assignment. A user's comptime usize can also start at zero.
pub fn assignmentCounter(tree: Ast, zir: Zir, baseline: Node, stmt: Node, inst: Inst.Index) bool {
    if (!assignment(tree, stmt)) return false;
    const z: Reader = .{ .zir = zir };
    const source = z.data(inst).pl_node.src_node.toAbsolute(baseline);
    return source == ungroup(tree, tree.nodeData(stmt).node_and_node[1]) and tree.fullFor(source) != null and isCounter(zir, z.bin(inst));
}

/// AstGen folds a statement's ensure_result_used into the call flags.
pub fn callStatement(zir: Zir, inst: Inst.Index) bool {
    const z: Reader = .{ .zir = zir };
    const payload = z.data(inst).pl_node.payload_index;
    return switch (z.tag(inst)) {
        .call => zir.extraData(Inst.Call, payload).data.flags.ensure_result_used,
        .field_call => zir.extraData(Inst.FieldCall, payload).data.flags.ensure_result_used,
        .builtin_call => zir.extraData(Inst.BuiltinCall, payload).data.flags.ensure_result_used,
        else => unreachable,
    };
}

/// AstGen emits the inner expression without an instruction for grouping.
pub fn ungroup(tree: Ast, expr: Node) Node {
    var node = expr;
    while (tree.nodeTag(node) == .grouped_expression) node = tree.nodeData(node).node_and_token[0];
    return node;
}

/// AstGen emits no ensure_result_used for an unlabeled statement block.
/// Other blocks, such as a value nested in an initializer, consume no slot.
pub fn scopeStatement(tree: Ast, node: Node, remaining: []const Node) bool {
    if (remaining.len == 0 or remaining[0] != node) return false;
    var buf: [2]Node = undefined;
    return tree.blockStatements(&buf, node) != null and !tree.isTokenPrecededByTags(tree.nodeMainToken(node), &.{ .identifier, .colon });
}

pub fn destructureBlock(tree: Ast, node: Node, remaining: []const Node) bool {
    if (remaining.len == 0 or tree.nodeTag(remaining[0]) != .assign_destructure) return false;
    return node == ungroup(tree, tree.assignDestructure(remaining[0]).ast.value_expr);
}

pub fn discardRhs(tree: Ast, stmt: Node) ?Node {
    if (tree.nodeTag(stmt) != .assign) return null;
    const lhs, const rhs = tree.nodeData(stmt).node_and_node;
    if (tree.nodeTag(lhs) != .identifier or !std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(lhs)), "_")) return null;
    return ungroup(tree, rhs);
}

// The success arm checks the discarded payload, so there is no trailing
// ensure_result_non_error for the assignment itself.
pub fn discardedFallback(tree: Ast, node: Node, remaining: []const Node) bool {
    return (tree.nodeTag(node) == .@"orelse" or tree.nodeTag(node) == .@"catch") and remaining.len != 0 and discardRhs(tree, remaining[0]) == node;
}

// With a result pointer the switch arms contain the stores.
pub fn assignedSwitch(tree: Ast, zir: Zir, baseline: Node, body: []const Inst.Index, remaining: []const Node) bool {
    const z: Reader = .{ .zir = zir };
    if (remaining.len == 0 or tree.nodeTag(remaining[0]) != .assign or discardRhs(tree, remaining[0]) != null) return false;
    if (z.tag(body[0]) != .switch_block or z.data(body[0]).pl_node.src_node.toAbsolute(baseline) != tree.nodeData(remaining[0]).node_and_node[1]) return false;
    return body.len == 1 or z.tag(body[1]) != .store_node or z.bin(body[1]).rhs != body[0].toRef();
}

/// A labeled block assigned to an existing destination. Returns how many
/// instructions carry the assignment: its breaks can store by themselves.
pub fn assignedBlock(tree: Ast, zir: Zir, baseline: Node, body: []const Inst.Index, remaining: []const Node) ?usize {
    const z: Reader = .{ .zir = zir };
    if (remaining.len == 0 or tree.nodeTag(remaining[0]) != .assign or discardRhs(tree, remaining[0]) != null or z.tag(body[0]) != .block) return null;
    const node = ungroup(tree, tree.nodeData(remaining[0]).node_and_node[1]);
    var buf: [2]Node = undefined;
    if (z.data(body[0]).pl_node.src_node.toAbsolute(baseline) != node or tree.blockStatements(&buf, node) == null) return null;
    return if (body.len > 1 and z.tag(body[1]) == .store_node and z.bin(body[1]).rhs == body[0].toRef()) 2 else 1;
}

// AstGen pushes the discard into each prong, leaving no check after the switch.
pub fn discardedSwitch(tree: Ast, zir: Zir, inst: Inst.Index, baseline: Node, remaining: []const Node) ?Node {
    if (remaining.len == 0) return null;
    const rhs = discardRhs(tree, remaining[0]) orelse return null;
    const z: Reader = .{ .zir = zir };
    const node = if (z.tag(inst) == .switch_block_err_union)
        zir.getSwitchBlock(inst).catch_or_if_src_node_offset.unwrap() orelse return null
    else
        z.data(inst).pl_node.src_node;
    return if (node.toAbsolute(baseline) == rhs) rhs else null;
}

// AstGen omits dbg_var_val in comptime scopes. Bind the read at its
// declaration so a later store cannot change the captured value.
pub fn indexedConst(tree: Ast, zir: Zir, baseline: Node, body: []const Inst.Index, remaining: []const Node) bool {
    if (remaining.len == 0 or tree.nodeTag(remaining[0]) != .simple_var_decl) return false;
    const z: Reader = .{ .zir = zir };
    const local = tree.simpleVarDecl(remaining[0]);
    if (tree.tokenTag(local.ast.mut_token) != .keyword_const or local.ast.type_node != .none or
        local.ast.init_node.unwrap() != z.data(body[0]).pl_node.src_node.toAbsolute(baseline)) return false;
    for (body[1..]) |inst| if (z.tag(inst) == .dbg_var_val) return false;
    return true;
}

pub fn aggregateConst(tree: Ast, zir: Zir, baseline: Node, body: []const Inst.Index, statements: []const Node) ?usize {
    const z: Reader = .{ .zir = zir };
    if (statements.len == 0 or tree.nodeTag(statements[0]) != .simple_var_decl or body.len < 3) return null;
    const decl = tree.simpleVarDecl(statements[0]);
    if (decl.comptime_token != null or decl.ast.type_node == .none or tree.tokenTag(decl.ast.mut_token) != .keyword_const) return null;
    if (z.tag(body[0]) != .switch_block and z.tag(body[0]) != .block) return null;
    if (z.data(body[0]).pl_node.src_node.toAbsolute(baseline) != decl.ast.init_node.unwrap()) return null;
    const ptr: usize = if (z.tag(body[1]) == .save_err_ret_index) 2 else 1;
    if (body.len <= ptr + 1 or z.tag(body[ptr]) != .make_ptr_const or z.tag(body[ptr + 1]) != .dbg_var_ptr or z.data(body[ptr + 1]).str_op.operand != body[ptr].toRef()) return null;
    const alloc = z.data(body[ptr]).un_node.operand.toIndex() orelse return null;
    if (z.tag(alloc) != .alloc or z.data(alloc).un_node.src_node.toAbsolute(baseline) != statements[0]) return null;
    return ptr;
}

// In a comptime scope AstGen omits the debug binding after validate_const.
pub fn constBinding(tree: Ast, zir: Zir, body: []const Inst.Index, pos: usize, stmt: Node, baseline: Node) bool {
    const z: Reader = .{ .zir = zir };
    if (pos + 1 < body.len and z.tag(body[pos + 1]) == .dbg_var_val) return false;
    const local = tree.fullVarDecl(stmt) orelse return false;
    return tree.tokenTag(local.ast.mut_token) == .keyword_const and local.ast.init_node.unwrap() == z.data(body[pos]).un_node.src_node.toAbsolute(baseline);
}

pub fn validateStatements(tree: Ast, zir: Zir, body: []const Inst.Index, statements: []const Node, scope: Scope) error{UnsupportedBody}!void {
    const z: Reader = .{ .zir = zir };
    var counter = false;
    var n: usize = 0;
    var pos: usize = 0;
    while (pos < body.len) : (pos += 1) {
        if (scope != .step) {
            // Registration has no instruction. Sema checks the action in its scope.
            while (n < statements.len and (tree.nodeTag(statements[n]) == .@"defer" or tree.nodeTag(statements[n]) == .@"errdefer")) n += 1;
        }
        const inst = body[pos];
        const tag = z.tag(inst);
        switch (tag) {
            .validate_const => {
                if (scope != .step and n < statements.len) {
                    const baseline = if (scope == .inline_body) scope.inline_body else scope.runtime_body;
                    if (constBinding(tree, zir, body, pos, statements[n], baseline)) n += 1;
                }
                continue;
            },
            .loop => {
                if (scope != .runtime_body or !counter or n == statements.len or tree.nodeTag(statements[n]) != .assign_destructure) continue;
                const ds = tree.assignDestructure(statements[n]);
                if (ds.comptime_token != null or z.data(inst).pl_node.src_node.toAbsolute(scope.runtime_body) != ungroup(tree, ds.ast.value_expr)) return error.UnsupportedBody;
                for (ds.ast.variables) |variable| {
                    const decl = tree.fullVarDecl(variable) orelse return error.UnsupportedBody;
                    if (decl.ast.type_node != .none or decl.comptime_token != null or tree.tokenTag(decl.ast.mut_token) != .keyword_const) return error.UnsupportedBody;
                    if (body.len - pos <= 2 or z.tag(body[pos + 1]) != .resolve_inferred_alloc or z.tag(body[pos + 2]) != .dbg_var_ptr) return error.UnsupportedBody;
                    pos += 2;
                }
                counter = false;
                n += 1;
                continue;
            },
            .elem_ptr_load => {
                if (scope == .runtime_body and indexedConst(tree, zir, scope.runtime_body, body[pos..], statements[n..])) n += 1;
                continue;
            },
            .block, .switch_block, .switch_block_err_union => {
                if (scope == .step) continue;
                const baseline = if (scope == .runtime_body) scope.runtime_body else scope.inline_body;
                if (assignedSwitch(tree, zir, baseline, body[pos..], statements[n..])) {
                    n += 1;
                    continue;
                }
                if (assignedBlock(tree, zir, baseline, body[pos..], statements[n..])) |len| {
                    pos += len - 1;
                    n += 1;
                    continue;
                }
                if (tag != .block and scope == .inline_body) continue;
                const node = z.data(inst).pl_node.src_node.toAbsolute(baseline);
                if (tag == .block and scopeStatement(tree, node, statements[n..])) {
                    n += 1;
                    continue;
                }
                if (aggregateConst(tree, zir, baseline, body[pos..], statements[n..])) |ptr| {
                    pos += ptr + 1;
                    n += 1;
                    continue;
                }
                if (scope == .inline_body) continue;
                if (tag != .switch_block_err_union and destructureBlock(tree, node, statements[n..])) {
                    // Each exit stores directly to the destinations. Sema
                    // checks those stores against the bindings below.
                    const ds = tree.assignDestructure(statements[n]);
                    if (ds.comptime_token != null) return error.UnsupportedBody;
                    for (ds.ast.variables) |variable| {
                        const decl = tree.fullVarDecl(variable) orelse return error.UnsupportedBody;
                        if (decl.comptime_token != null) return error.UnsupportedBody;
                        const inferred = decl.ast.type_node == .none;
                        const constant = tree.tokenTag(decl.ast.mut_token) == .keyword_const;
                        if (tag == .block and !constant) return error.UnsupportedBody;
                        if (inferred or constant) {
                            const resolve: Inst.Tag = if (inferred) .resolve_inferred_alloc else .make_ptr_const;
                            pos += 1;
                            if (pos >= body.len or z.tag(body[pos]) != resolve) return error.UnsupportedBody;
                        }
                        pos += 1;
                        if (pos >= body.len or z.tag(body[pos]) != .dbg_var_ptr) return error.UnsupportedBody;
                    }
                    n += 1;
                } else if (tag == .block) {
                    if (discardedFallback(tree, node, statements[n..])) n += 1;
                } else if (discardedSwitch(tree, zir, inst, baseline, statements[n..]) != null) n += 1;
                continue;
            },
            .compile_error => {
                if (scope == .step or n + 1 != statements.len) return error.UnsupportedBody;
                const tail = body[pos + 1 ..];
                if (tail.len != 0 and !(tail.len == 1 and z.tag(tail[0]) == .extended and z.data(tail[0]).extended.opcode == .dbg_empty_stmt)) return error.UnsupportedBody;
                const baseline = if (scope == .runtime_body) scope.runtime_body else scope.inline_body;
                if (z.data(inst).un_node.src_node.toAbsolute(baseline) != statements[n]) return error.UnsupportedBody;
                n += 1;
                continue;
            },
            .ret_node, .ret_err_value, .condbr => {
                if (scope == .step or pos + 1 != body.len or n + 1 != statements.len or tree.nodeTag(ungroup(tree, statements[n])) != .@"return") return error.UnsupportedBody;
                n += 1;
                continue;
            },
            .call, .field_call, .builtin_call => if (!callStatement(zir, inst)) continue,
            .extended => {
                const ext = z.data(inst).extended;
                if (ext.opcode == .branch_hint) {
                    if (scope == .step or n != 0 or statements.len == 0) return error.UnsupportedBody;
                    const baseline = if (scope == .runtime_body) scope.runtime_body else scope.inline_body;
                    const hint = zir.extraData(Inst.UnNode, ext.operand).data;
                    if (hint.node.toAbsolute(baseline) != statements[0]) return error.UnsupportedBody;
                    n += 1;
                    continue;
                }
                if (ext.opcode != .prefetch) continue;
                const data = zir.extraData(Inst.BinNode, ext.operand).data;
                if (scope != .runtime_body or n == statements.len or data.node.toAbsolute(scope.runtime_body) != statements[n]) return error.UnsupportedBody;
                n += 1;
                continue;
            },
            .set_eval_branch_quota => {
                if (scope == .step or n == statements.len) return error.UnsupportedBody;
                const baseline = if (scope == .runtime_body) scope.runtime_body else scope.inline_body;
                if (z.data(inst).un_node.src_node.toAbsolute(baseline) != statements[n]) return error.UnsupportedBody;
                n += 1;
                continue;
            },
            .memset, .memcpy, .memmove, .atomic_store => {
                if (scope == .step or n == statements.len) return error.UnsupportedBody;
                const baseline = if (scope == .runtime_body) scope.runtime_body else scope.inline_body;
                if (z.data(inst).pl_node.src_node.toAbsolute(baseline) != statements[n]) return error.UnsupportedBody;
                n += 1;
                continue;
            },
            .store_node => if (scope != .step) {
                const ptr = z.bin(inst).lhs.toIndex() orelse return error.UnsupportedBody;
                if (Stores.isComponent(z.tag(ptr))) continue;
            },
            .validate_ptr_array_init, .validate_ptr_struct_init => {
                if (scope == .step or n == statements.len) return error.UnsupportedBody;
                const dest = Stores.destination(&zir, inst).toIndex() orelse return error.UnsupportedBody;
                if (Stores.isComponent(z.tag(dest))) continue;
                if (tree.nodeTag(statements[n]) == .simple_var_decl) {
                    const local = tree.simpleVarDecl(statements[n]);
                    if (local.comptime_token != null) return error.UnsupportedBody;
                    var binding = dest;
                    if (tree.tokenTag(local.ast.mut_token) == .keyword_const) {
                        pos += 1;
                        if (pos == body.len or z.tag(body[pos]) != .make_ptr_const) return error.UnsupportedBody;
                        binding = body[pos];
                    } else if (scope != .runtime_body or z.tag(dest) != .alloc_mut) return error.UnsupportedBody;
                    pos += 1;
                    if (pos == body.len or z.tag(body[pos]) != .dbg_var_ptr or z.data(body[pos]).str_op.operand != binding.toRef()) return error.UnsupportedBody;
                } else if (tree.nodeTag(statements[n]) != .assign) return error.UnsupportedBody;
                n += 1;
                continue;
            },
            .validate_destructure => {
                if (scope == .step or n == statements.len or tree.nodeTag(statements[n]) != .assign_destructure) return error.UnsupportedBody;
                const baseline = if (scope == .runtime_body) scope.runtime_body else scope.inline_body;
                const check = zir.extraData(Inst.ValidateDestructure, z.data(inst).pl_node.payload_index).data;
                const ds = tree.assignDestructure(statements[n]);
                if (check.destructure_node.toAbsolute(baseline) != statements[n] or check.expect_len != ds.ast.variables.len or ds.comptime_token != null) return error.UnsupportedBody;
                // Only declarations add resolution and debug info after
                // the projection/store pairs. Sema checks their operands.
                for (ds.ast.variables) |node| {
                    if (tree.nodeTag(node) == .identifier) {
                        if (std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "_")) continue;
                        if (body.len - pos <= 2) return error.UnsupportedBody;
                        pos += 2;
                        continue;
                    }
                    const decl = tree.fullVarDecl(node) orelse return error.UnsupportedBody;
                    if (decl.ast.type_node != .none and (scope == .runtime_body or tree.tokenTag(decl.ast.mut_token) != .keyword_const)) return error.UnsupportedBody;
                    if (decl.comptime_token != null or body.len - pos <= 4) return error.UnsupportedBody;
                    pos += 4;
                }
                n += 1;
                continue;
            },
            .store_to_inferred_ptr, .dbg_var_val, .ensure_result_used, .ensure_result_non_error => {},
            .dbg_var_ptr => return error.UnsupportedBody,
            else => continue,
        }
        if (n == statements.len) {
            if (scope == .runtime_body and tag == .ensure_result_non_error and discardedExit(zir, body) == inst) continue;
            return error.UnsupportedBody;
        }
        const stmt = ungroup(tree, statements[n]);
        var block_buf: [2]Node = undefined;
        if (tag == .store_node and scope == .runtime_body and assignmentCounter(tree, zir, scope.runtime_body, stmt, inst)) continue;
        if (tag == .store_to_inferred_ptr) {
            if (scope == .step or tree.nodeTag(stmt) != .simple_var_decl or pos + 1 >= body.len) return error.UnsupportedBody;
            const ptr = z.bin(inst).lhs.toIndex() orelse return error.UnsupportedBody;
            const resolved = body[pos + 1];
            if (z.tag(resolved) != .resolve_inferred_alloc or z.data(resolved).un_node.operand != ptr.toRef()) return error.UnsupportedBody;
            const local = tree.simpleVarDecl(stmt);
            // Implicit comptime declarations end at resolution, without dbg_var_ptr.
            if (scope == .runtime_body and local.comptime_token == null and z.tag(ptr) == .alloc_inferred_comptime_mut and
                z.data(resolved).un_node.src_node.toAbsolute(scope.runtime_body) == stmt)
            {
                pos += 1;
                n += 1;
                continue;
            }
            if (pos + 2 >= body.len) return error.UnsupportedBody;
            const binding = body[pos + 2];
            const expected: Inst.Tag = if (local.comptime_token != null) .alloc_inferred_comptime_mut else .alloc_inferred_mut;
            if (z.tag(ptr) != expected or z.tag(binding) != .dbg_var_ptr or z.data(binding).str_op.operand != resolved.toRef()) return error.UnsupportedBody;
            pos += 2;
        } else if (tag == .store_node and scope == .runtime_body and tree.nodeTag(stmt) == .local_var_decl) {
            const ptr = z.bin(inst).lhs.toIndex() orelse return error.UnsupportedBody;
            if (z.tag(ptr) != .extended or z.data(ptr).extended.opcode != .alloc) return error.UnsupportedBody;
            const alloc = zir.extraData(Inst.AllocExtended, z.data(ptr).extended.operand).data;
            if (alloc.src_node.toAbsolute(scope.runtime_body) != stmt) return error.UnsupportedBody;
            pos += 1;
            if (pos == body.len or z.tag(body[pos]) != .dbg_var_ptr or z.data(body[pos]).str_op.operand != ptr.toRef()) return error.UnsupportedBody;
        } else if (tag == .store_node and scope != .step and tree.nodeTag(stmt) == .simple_var_decl) {
            const local = tree.simpleVarDecl(stmt);
            if (scope == .runtime_body and tree.fullFor(local.ast.init_node.unwrap() orelse return error.UnsupportedBody) != null) {
                if (counter or !isCounter(zir, z.bin(inst))) return error.UnsupportedBody;
                counter = true;
                continue;
            }
            const ptr = z.bin(inst).lhs.toIndex() orelse return error.UnsupportedBody;
            if (tree.tokenTag(local.ast.mut_token) == .keyword_const) {
                const binding = try Stores.constantBinding(&zir, inst, body[pos + 1 ..]);
                const baseline = if (scope == .runtime_body) scope.runtime_body else scope.inline_body;
                if (z.data(ptr).un_node.src_node.toAbsolute(baseline) != stmt) return error.UnsupportedBody;
                pos += 1;
                if (pos + 1 < body.len and z.tag(body[pos + 1]) == .dbg_var_ptr) {
                    pos += 1;
                    if (z.data(body[pos]).str_op.operand != binding.ref) return error.UnsupportedBody;
                }
                n += 1;
                continue;
            }
            // In a comptime scope AstGen omits the debug binding. The
            // store itself completes the declaration.
            if (scope == .runtime_body and local.comptime_token == null and z.tag(ptr) == .alloc_comptime_mut and
                z.data(ptr).un_node.src_node.toAbsolute(scope.runtime_body) == stmt)
            {
                n += 1;
                continue;
            }
            const expected: Inst.Tag = if (local.comptime_token == null) .alloc_mut else .alloc_comptime_mut;
            pos += 1;
            if (z.tag(ptr) != expected or pos == body.len or z.tag(body[pos]) != .dbg_var_ptr or z.data(body[pos]).str_op.operand != ptr.toRef()) return error.UnsupportedBody;
        } else if (tag == .dbg_var_val and counter) {
            const inner = z.data(inst).str_op.operand.toIndex() orelse return error.UnsupportedBody;
            if (tree.nodeTag(stmt) != .simple_var_decl) return error.UnsupportedBody;
            const initializer = tree.simpleVarDecl(stmt).ast.init_node.unwrap() orelse return error.UnsupportedBody;
            const loop = tree.fullFor(initializer) orelse return error.UnsupportedBody;
            const expected: Inst.Tag = if (loop.inline_token == null) .loop else .block_inline;
            if (z.tag(inner) != expected or z.data(inner).pl_node.src_node.toAbsolute(scope.runtime_body) != initializer) return error.UnsupportedBody;
            counter = false;
        } else if (tag == .store_node and scope != .step and (tree.fullFor(stmt) != null or
            (scope == .runtime_body and tree.nodeTag(stmt) == .assign_destructure and tree.fullFor(ungroup(tree, tree.assignDestructure(stmt).ast.value_expr)) != null)))
        {
            // AstGen initializes the private index before evaluating the inputs.
            if (counter or !isCounter(zir, z.bin(inst))) return error.UnsupportedBody;
            counter = true;
            continue;
        } else if (tag == .ensure_result_used and scope != .step and (counter or tree.fullWhile(stmt) != null or tree.fullSwitch(stmt) != null)) {
            const inner = z.data(inst).un_node.operand.toIndex() orelse return error.UnsupportedBody;
            if (!counter and tree.fullSwitch(stmt) != null) {
                if (z.tag(inner) != .switch_block and !(scope == .runtime_body and z.tag(inner) == .switch_block_ref)) return error.UnsupportedBody;
            } else {
                const token = if (counter) (tree.fullFor(stmt) orelse return error.UnsupportedBody).inline_token else tree.fullWhile(stmt).?.inline_token;
                const expected: Inst.Tag = if (token == null) .loop else .block_inline;
                if (z.tag(inner) != expected) return error.UnsupportedBody;
            }
            const baseline = if (scope == .runtime_body) scope.runtime_body else scope.inline_body;
            if (z.data(inner).pl_node.src_node.toAbsolute(baseline) != stmt) return error.UnsupportedBody;
            counter = false;
        } else if (scope != .step and tag == .ensure_result_used and tree.blockStatements(&block_buf, stmt) != null) {
            const inner = z.data(inst).un_node.operand.toIndex() orelse return error.UnsupportedBody;
            const baseline = if (scope == .runtime_body) scope.runtime_body else scope.inline_body;
            if (z.tag(inner) != .block or z.data(inner).pl_node.src_node.toAbsolute(baseline) != stmt) return error.UnsupportedBody;
        } else if (scope == .runtime_body and tag == .ensure_result_used and tree.nodeTag(stmt) == .@"comptime") {
            const inner = z.data(inst).un_node.operand.toIndex() orelse return error.UnsupportedBody;
            if (z.tag(inner) != .block_comptime or z.data(inner).pl_node.src_node.toAbsolute(scope.runtime_body) != stmt) return error.UnsupportedBody;
        } else if (scope == .inline_body and tag == .ensure_result_used and tree.nodeTag(stmt) == .@"comptime") {
            const expr = singleAction(tree, tree.nodeData(stmt).node) orelse return error.UnsupportedBody;
            var buf: [1]Node = undefined;
            if (!loopControl(tree, expr) and tree.fullCall(&buf, expr) == null and !(simpleIf(tree, expr, true) and guardedExit(tree, expr))) return error.UnsupportedBody;
        } else if (scope != .step and tag == .ensure_result_used and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(stmt)), "@compileLog")) {
            const inner = z.data(inst).un_node.operand.toIndex() orelse return error.UnsupportedBody;
            if (z.tag(inner) != .extended or z.data(inner).extended.opcode != .compile_log) return error.UnsupportedBody;
        } else if (scope == .runtime_body and tag == .ensure_result_used and (tree.nodeTag(stmt) == .number_literal or tree.nodeTag(stmt) == .identifier)) {
            if (ungroup(tree, z.data(inst).un_node.src_node.toAbsolute(scope.runtime_body)) != stmt) return error.UnsupportedBody;
        } else if (!matches(tree, stmt, tag, scope != .step)) return error.UnsupportedBody;
        n += 1;
    }
    if (n != statements.len) return error.UnsupportedBody;
}

pub fn loopExit(tree: Ast, statements: []const Node) ?Ast.Node.Tag {
    if (statements.len == 0) return null;
    const node = ungroup(tree, statements[statements.len - 1]);
    return if (loopControl(tree, node)) tree.nodeTag(node) else null;
}

fn loopControl(tree: Ast, node: Node) bool {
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

pub fn singleAction(tree: Ast, expr: Node) ?Node {
    const node = ungroup(tree, expr);
    var buf: [2]Node = undefined;
    const body = tree.blockStatements(&buf, node) orelse return node;
    if (body.len != 1 or tree.isTokenPrecededByTags(tree.nodeMainToken(node), &.{ .identifier, .colon })) return null;
    return ungroup(tree, body[0]);
}

pub fn fallbackTag(tree: Ast, node: Node) ?Ast.Node.Tag {
    if (tree.nodeTag(node) != .@"orelse" and tree.nodeTag(node) != .@"catch") return null;
    const action = singleAction(tree, tree.nodeData(node).node_and_node[1]) orelse return null;
    return tree.nodeTag(action);
}

pub fn returnsOnExhaustion(tree: Ast, other: Node) bool {
    const action = singleAction(tree, other) orelse return false;
    return tree.nodeTag(action) == .@"return";
}

/// Runtime loops lower the entire else block, including work before
/// the transfer. Unrolled loops require a single action instead.
fn finalAction(tree: Ast, other: Node) ?Node {
    const node = ungroup(tree, other);
    var buf: [2]Node = undefined;
    const body = tree.blockStatements(&buf, node) orelse return node;
    if (body.len == 0 or tree.isTokenPrecededByTags(tree.nodeMainToken(node), &.{ .identifier, .colon })) return null;
    return ungroup(tree, body[body.len - 1]);
}

pub fn endsInReturn(tree: Ast, other: Node) bool {
    return tree.nodeTag(finalAction(tree, other) orelse return false) == .@"return";
}

pub fn endsInContinue(tree: Ast, other: Node) bool {
    const action = finalAction(tree, other) orelse return false;
    return tree.nodeTag(action) == .@"continue" and tree.nodeData(action).opt_token_and_opt_node[1] == .none;
}

pub fn continuesOuter(tree: Ast, other: Node) bool {
    const action = singleAction(tree, other) orelse return false;
    // The exhausted loop is out of scope. A label can select any enclosing
    // loop; Sema resolves the target from the break instruction.
    return tree.nodeTag(action) == .@"continue" and tree.nodeData(action).opt_token_and_opt_node[1] == .none;
}

pub fn guardedExit(tree: Ast, node: Node) bool {
    if (tree.nodeTag(node) != .if_simple) return false;
    const action = singleAction(tree, tree.ifSimple(node).ast.then_expr) orelse return false;
    return tree.nodeTag(action) == .@"break" or tree.nodeTag(action) == .@"continue";
}

/// A single guard can join its two arms directly. Nested or successive
/// guards must carry their exits until the label's final break.
pub fn needsBreakJoin(tree: Ast, statements: []const Node) bool {
    var seen_break = false;
    for (statements) |stmt| {
        const branch = tree.fullIf(stmt) orelse continue;
        if (branch.ast.else_expr.unwrap()) |fallback| if (tree.fullIf(fallback) == null) continue;
        const arm = branch.ast.then_expr;
        // A labeled arm owns its own exits and can still fall through.
        if (tree.isTokenPrecededByTags(tree.nodeMainToken(arm), &.{ .identifier, .colon })) continue;
        var buf: [2]Node = undefined;
        const inner = tree.blockStatements(&buf, arm) orelse &.{arm};
        if (inner.len == 1 and tree.nodeTag(inner[0]) == .@"break") {
            if (seen_break or branch.ast.else_expr != .none) return true;
            seen_break = true;
            continue;
        }
        if (nestedGuardExit(tree, inner, 0)) return true;
    }
    return false;
}

fn nestedGuardExit(tree: Ast, statements: []const Node, depth: u32) bool {
    if (depth >= 64) return false;
    for (statements) |node| {
        if (tree.fullVarDecl(node)) |decl| if (decl.ast.init_node.unwrap()) |value| {
            if (tree.nodeTag(value) == .@"catch" and labeledBreak(tree, tree.nodeData(value).node_and_node[1])) return true;
        };
        if (labeledExit(tree, node, depth)) return true;
        if (tree.fullIf(node)) |nested| if (nested.ast.else_expr.unwrap()) |other| {
            if (tree.nodeTag(other) == .@"break") return true;
        };
        if (tree.nodeTag(node) != .if_simple) continue;
        const arm = tree.ifSimple(node).ast.then_expr;
        if (tree.isTokenPrecededByTags(tree.nodeMainToken(arm), &.{ .identifier, .colon })) continue;
        if (guardedExit(tree, node)) return true;
        var buf: [2]Node = undefined;
        const body = tree.blockStatements(&buf, arm) orelse &.{arm};
        if (body.len != 0 and tree.nodeTag(body[body.len - 1]) == .@"break") return true;
        if (nestedGuardExit(tree, body, depth + 1)) return true;
    }
    return false;
}

fn labeledBreak(tree: Ast, node: Node) bool {
    return tree.nodeTag(node) == .@"break" and tree.nodeData(node).opt_token_and_opt_node[0] != .none;
}

/// Whether either arm of a conditional ends in a labeled break, at any depth.
fn labeledExit(tree: Ast, node: Node, depth: u32) bool {
    if (depth >= 64) return false;
    const branch = tree.fullIf(node) orelse return false;
    for ([_]?Node{ branch.ast.then_expr, branch.ast.else_expr.unwrap() }) |other| {
        const arm = other orelse continue;
        if (tree.isTokenPrecededByTags(tree.nodeMainToken(arm), &.{ .identifier, .colon })) continue;
        var buf: [2]Node = undefined;
        for (tree.blockStatements(&buf, arm) orelse &.{arm}) |stmt| {
            if (labeledBreak(tree, stmt) or labeledExit(tree, stmt, depth + 1)) return true;
        }
    }
    return false;
}

// A leading guard can join its two arms directly. A later capture must
// preserve earlier bindings and skip the statements before the final break.
pub fn capturedExit(tree: Ast, zir: Zir, baseline: Node, label: Inst.Index, statements: []const Node) bool {
    if (statements.len < 4 or tree.nodeTag(statements[statements.len - 1]) != .@"break") return false;
    const z: Reader = .{ .zir = zir };
    for (statements[1 .. statements.len - 2]) |stmt| {
        if (!guardedExit(tree, stmt) or tree.ifSimple(stmt).payload_token == null) continue;
        for (z.block(label)) |inst| {
            if (z.tag(inst) != .block or z.data(inst).pl_node.src_node.toAbsolute(baseline) != stmt) continue;
            const cond = Branch.read(zir, inst) catch continue;
            if (z.breakOperand(cond.yes[cond.yes.len - 1], label) != null) return true;
        }
    }
    return false;
}

/// Whether a guarded break precedes a statement that can return, as in
/// `if (done) break :blk false; try step(); break :blk true;`.
pub fn guardedReturn(tree: Ast, statements: []const Node) bool {
    if (statements.len < 3 or tree.nodeTag(statements[statements.len - 1]) != .@"break") return false;
    for (statements[0 .. statements.len - 2], 1..) |stmt, next| {
        if (!guardedExit(tree, stmt)) continue;
        const action = singleAction(tree, tree.ifSimple(stmt).ast.then_expr) orelse continue;
        if (tree.nodeTag(action) != .@"break") continue;
        for (tree.firstToken(statements[next])..tree.firstToken(statements[statements.len - 1])) |token| switch (tree.tokenTag(@intCast(token))) {
            .keyword_try, .keyword_return => return true,
            else => {},
        };
        return false;
    }
    return false;
}

/// Whether a block ends in an `if` chain where every arm leaves the block and
/// some arm can return before its final break.
pub fn exitChain(tree: Ast, statements: []const Node) bool {
    if (statements.len == 0) return false;
    var node = statements[statements.len - 1];
    var guarded = false;
    while (tree.nodeTag(node) == .@"if") {
        const branch = tree.ifFull(node);
        if (branch.error_token != null) return false;
        guarded = (exitArm(tree, branch.ast.then_expr) orelse return false) or guarded;
        node = branch.ast.else_expr.unwrap() orelse return false;
    }
    return node != statements[statements.len - 1] and ((exitArm(tree, node) orelse return false) or guarded);
}

fn exitArm(tree: Ast, arm: Node) ?bool {
    var buf: [2]Node = undefined;
    const statements = tree.blockStatements(&buf, arm) orelse return null;
    if (statements.len == 0) return null;
    const last = tree.nodeTag(statements[statements.len - 1]);
    if (last != .@"break" and last != .@"return") return null;
    for (statements[0 .. statements.len - 1]) |stmt| {
        if (tree.nodeTag(stmt) != .if_simple) continue;
        const action = singleAction(tree, tree.ifSimple(stmt).ast.then_expr) orelse continue;
        if (tree.nodeTag(action) == .@"return" and last == .@"break") return true;
    }
    return false;
}

// A declaration's `orelse` block runs statements of its own before breaking
// to the enclosing value label, so the break crosses the declaration.
pub fn fallbackExit(tree: Ast, statements: []const Node) bool {
    if (statements.len < 2) return false;
    for (statements[0 .. statements.len - 1]) |stmt| {
        if (tree.nodeTag(stmt) != .simple_var_decl) continue;
        const init = tree.simpleVarDecl(stmt).ast.init_node.unwrap() orelse continue;
        if (tree.nodeTag(init) != .@"orelse") continue;
        var buf: [2]Node = undefined;
        const arm = tree.blockStatements(&buf, tree.nodeData(init).node_and_node[1]) orelse continue;
        if (arm.len >= 2 and tree.nodeTag(arm[arm.len - 1]) == .@"break") return true;
    }
    return false;
}

// A break inside an expression skips a store to a variable that outlives the
// label. The exits must join that variable along with the label's value.
pub fn storedExit(tree: Ast, zir: Zir, baseline: Node, label: Inst.Index, statements: []const Node) bool {
    if (statements.len == 0) return false;
    const z: Reader = .{ .zir = zir };
    const last = statements[statements.len - 1];
    var fallback = false;
    for (z.block(label)) |inst| {
        if (fallback and z.tag(inst) == .store_node) return true;
        if (z.tag(inst) != .block) continue;
        const node = z.data(inst).pl_node.src_node.toAbsolute(baseline);
        if (tree.nodeTag(node) != .@"orelse") continue;
        const branch = Branch.read(zir, inst) catch continue;
        if (z.breakOperand(branch.no[branch.no.len - 1], label) == null) continue;
        // The final break's own operand can leave through its fallback too.
        if (tree.nodeTag(last) == .@"break" and tree.nodeMainToken(node) > tree.nodeMainToken(last)) return true;
        fallback = true;
    }
    return false;
}

// An `if` arm of one of the block's statements holds another `if` whose arm
// breaks to the label while its sibling falls through both joins.
pub fn innerExit(tree: Ast, node: Node, statements: []const Node) bool {
    const label = blockLabel(tree, node) orelse return false;
    if (statements.len < 2) return false;
    for (statements[0 .. statements.len - 1]) |stmt| {
        const outer = tree.fullIf(stmt) orelse continue;
        for ([2]?Node{ outer.ast.then_expr, outer.ast.else_expr.unwrap() }) |arm| {
            var buf: [2]Node = undefined;
            for (tree.blockStatements(&buf, arm orelse continue) orelse continue) |inner| {
                const branch = tree.fullIf(inner) orelse continue;
                const other = branch.ast.else_expr.unwrap() orelse continue;
                if (endsInLabel(tree, branch.ast.then_expr, label) != endsInLabel(tree, other, label)) return true;
            }
        }
    }
    return false;
}

// The direct joins combine exits that are alone in their arms. These blocks
// carry more: a null exit that stores, or that a store, a defer or another
// value's exit follows, a slice leaving a loop, or a prong that breaks past
// its defer.
pub fn joinedExit(tree: Ast, node: Node, statements: []const Node) bool {
    const label = blockLabel(tree, node) orelse return false;
    if (statements.len < 2) return false;
    const final = labelBreak(tree, statements[statements.len - 1], label) orelse return false;
    if (isNull(tree, final)) return false;
    var null_exit = false;
    for (statements[0 .. statements.len - 1]) |stmt| {
        const value = guardValue(tree, stmt, label);
        if (null_exit and (assignment(tree, stmt) or tree.nodeTag(stmt) == .@"defer" or (value != null and !isNull(tree, value.?)))) return true;
        if (value) |operand| if (isNull(tree, operand)) {
            // A final switch joins its own prongs with the null.
            if (guardStores(tree, stmt) and tree.fullSwitch(final) == null) return true;
            null_exit = true;
        };
        if (sliceLeavesLoop(tree, stmt, label) or deferredProng(tree, stmt, label)) return true;
    }
    return false;
}

/// Whether a guard gives an optional record's payload, runs statements before
/// its break, or leaves the final break to a call or a conditional.
pub fn presentExit(tree: Ast, statements: []const Node) bool {
    if (statements.len < 2) return false;
    for (statements[0 .. statements.len - 1]) |stmt| {
        if (tree.nodeTag(stmt) != .if_simple) return false;
        const branch = tree.ifSimple(stmt);
        if (branch.payload_token != null) return false;
        const action = singleAction(tree, branch.ast.then_expr) orelse return true;
        if (!isNull(tree, breakOperand(tree, action) orelse return false)) return true;
    }
    const final = breakOperand(tree, statements[statements.len - 1]) orelse return false;
    var buf: [2]Node = undefined;
    return !isNull(tree, final) and tree.fullStructInit(&buf, final) == null;
}

pub fn breakOperand(tree: Ast, node: Node) ?Node {
    if (tree.nodeTag(node) != .@"break") return null;
    return ungroup(tree, tree.nodeData(node).opt_token_and_opt_node[1].unwrap() orelse return null);
}

fn isNull(tree: Ast, node: Node) bool {
    return tree.nodeTag(node) == .identifier and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "null");
}

fn labelBreak(tree: Ast, node: Node, label: []const u8) ?Node {
    if (tree.nodeTag(node) != .@"break") return null;
    const token, const operand = tree.nodeData(node).opt_token_and_opt_node;
    if (!std.mem.eql(u8, tree.tokenSlice(token.unwrap() orelse return null), label)) return null;
    return operand.unwrap();
}

// The operand an arm breaks to the label with, once its statements have run.
fn armValue(tree: Ast, arm: Node, label: []const u8) ?Node {
    var buf: [2]Node = undefined;
    const statements = tree.blockStatements(&buf, arm) orelse return labelBreak(tree, arm, label);
    return if (statements.len == 0) null else labelBreak(tree, statements[statements.len - 1], label);
}

fn guardValue(tree: Ast, stmt: Node, label: []const u8) ?Node {
    if (tree.fullIf(stmt)) |branch| return if (branch.ast.else_expr == .none) armValue(tree, branch.ast.then_expr, label) else null;
    if (tree.nodeTag(stmt) != .simple_var_decl) return null;
    const init = tree.simpleVarDecl(stmt).ast.init_node.unwrap() orelse return null;
    if (tree.nodeTag(init) != .@"orelse") return null;
    return armValue(tree, tree.nodeData(init).node_and_node[1], label);
}

fn guardStores(tree: Ast, stmt: Node) bool {
    const branch = tree.fullIf(stmt) orelse return false;
    var buf: [2]Node = undefined;
    const statements = tree.blockStatements(&buf, branch.ast.then_expr) orelse return false;
    return statements.len > 1;
}

fn sliceLeavesLoop(tree: Ast, stmt: Node, label: []const u8) bool {
    const body = if (tree.fullFor(stmt)) |loop| loop.ast.then_expr else if (tree.fullWhile(stmt)) |loop| loop.ast.then_expr else return false;
    var buf: [2]Node = undefined;
    for (tree.blockStatements(&buf, body) orelse &.{body}) |inner| {
        const operand = guardValue(tree, inner, label) orelse labelBreak(tree, inner, label) orelse continue;
        if (tree.fullSlice(operand) != null) return true;
    }
    return false;
}

fn deferredProng(tree: Ast, stmt: Node, label: []const u8) bool {
    const sw = tree.fullSwitch(stmt) orelse return false;
    for (sw.ast.cases) |case| {
        const target = tree.fullSwitchCase(case).?.ast.target_expr;
        if (armValue(tree, target, label) == null) continue;
        var buf: [2]Node = undefined;
        for (tree.blockStatements(&buf, target) orelse continue) |inner| if (tree.nodeTag(inner) == .@"defer") return true;
    }
    return false;
}

fn endsInLabel(tree: Ast, node: Node, label: []const u8) bool {
    var buf: [2]Node = undefined;
    const statements = tree.blockStatements(&buf, node) orelse return false;
    if (statements.len == 0) return false;
    const last = statements[statements.len - 1];
    if (tree.nodeTag(last) != .@"break") return false;
    const token = tree.nodeData(last).opt_token_and_opt_node[0].unwrap() orelse return false;
    return std.mem.eql(u8, tree.tokenSlice(token), label);
}

fn blockLabel(tree: Ast, node: Node) ?[]const u8 {
    const open = tree.nodeMainToken(node);
    if (tree.tokenTag(open) != .l_brace or open < 2 or tree.tokenTag(open - 1) != .colon) return null;
    return tree.tokenSlice(open - 2);
}

pub fn guardedComptimeBreak(tree: Ast, node: Node) ?Node {
    if (tree.nodeTag(node) != .if_simple) return null;
    const branch = tree.ifSimple(node);
    if (branch.payload_token != null) return null;
    const action = singleAction(tree, branch.ast.then_expr) orelse return null;
    if (tree.nodeTag(action) != .@"comptime" or tree.nodeTag(tree.nodeData(action).node) != .@"break") return null;
    return action;
}

pub fn simpleIf(tree: Ast, node: Node, loop_body: bool) bool {
    if (tree.nodeTag(node) != .if_simple) return false;
    const branch = tree.ifSimple(node);
    if (branch.payload_token != null) return false;
    const action = singleAction(tree, branch.ast.then_expr) orelse return false;
    return switch (tree.nodeTag(action)) {
        .@"return", .unreachable_literal => true,
        .@"break", .@"continue" => loop_body and loopControl(tree, action),
        .assign => blk: {
            // A result pointer can split this assignment into field stores.
            var buf: [2]Node = undefined;
            if (tree.fullStructInit(&buf, tree.nodeData(action).node_and_node[1]) != null) break :blk false;
            break :blk !std.mem.eql(u8, tree.tokenSlice(tree.firstToken(action)), "_");
        },
        else => assignment(tree, action),
    };
}

fn matches(tree: Ast, node: Node, tag: Inst.Tag, loop_body: bool) bool {
    switch (tag) {
        .call, .field_call => {
            var buf: [1]Node = undefined;
            return tree.fullCall(&buf, node) != null;
        },
        .builtin_call => return std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "@call"),
        .store_node => return assignment(tree, node),
        .ensure_result_non_error => return loop_body and tree.nodeTag(node) == .assign,
        .ensure_result_used => return if (loop_body) tree.nodeTag(node) == .@"try" or tree.nodeTag(node) == .@"catch" or tree.nodeTag(node) == .@"orelse" or tree.fullIf(node) != null else simpleIf(tree, node, false),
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

    fn runtimeLoad(z: Reader, ref: Inst.Ref) bool {
        const load = ref.toIndex() orelse return false;
        if (z.tag(load) != .load) return false;
        const ptr = z.data(load).un_node.operand.toIndex() orelse return false;
        return z.tag(ptr) == .alloc_mut or z.tag(ptr) == .alloc_inferred_mut;
    }

    fn afterRef(z: Reader, body: []const Inst.Index, n: usize, ref: Inst.Ref) usize {
        if (n < body.len and z.tag(body[n]) == .ref and z.data(body[n]).un_tok.operand == ref) return n + 1;
        return n;
    }

    fn projection(z: Reader, arm: *[]const Inst.Index, source: Inst.Ref, expected: Inst.Tag, name: []const u8) !Inst.Ref {
        if (arm.len < 2) return error.UnsupportedBody;
        const inst = arm.*[0];
        if (z.tag(inst) != expected or z.data(inst).un_node.operand != source) return error.UnsupportedBody;
        // A comptime scope omits the debug binding, even for named captures.
        var start = z.afterRef(arm.*, 1, inst.toRef());
        if (start < arm.len and z.tag(arm.*[start]) != .block and !std.mem.eql(u8, name, "_")) {
            start = try z.afterCapture(arm.*, 1, inst.toRef());
        }
        if (start == arm.len) return error.UnsupportedBody;
        arm.* = arm.*[start..];
        return inst.toRef();
    }

    fn afterCapture(z: Reader, body: []const Inst.Index, start: usize, ref: Inst.Ref) !usize {
        const n = z.afterRef(body, start, ref);
        if (n >= body.len or z.tag(body[n]) != .dbg_var_val or z.data(body[n]).str_op.operand != ref) return error.UnsupportedBody;
        return n + 1;
    }

    fn voidCast(z: Reader, body: []const Inst.Index, target: Inst.Index) ?Inst.Index {
        var cast: ?Inst.Index = null;
        for (body) |i| switch (z.tag(i)) {
            .dbg_stmt, .restore_err_ret_index_unconditional, .ensure_result_used => {},
            .block => {
                const guard = Branch.read(z.zir, i) catch return null;
                const live = switch (guard.condition) {
                    .bool_false => guard.no,
                    .bool_true => guard.yes,
                    else => return null,
                };
                if (live.len != 1 or !z.voidBreak(live[0], i)) return null;
            },
            .as_node => {
                if (voidDestination(z.zir, i) == null) return null;
                cast = i;
            },
            .@"break" => return if (z.breakTarget(i) == target) cast else null,
            else => return null,
        };
        return null;
    }

    fn voidBreak(z: Reader, i: Inst.Index, target: Inst.Index) bool {
        return z.breakOperand(i, target) == .void_value;
    }

    fn breakTarget(z: Reader, i: Inst.Index) Inst.Index {
        return z.zir.extraData(Inst.Break, z.data(i).@"break".payload_index).data.block_inst;
    }

    fn breakOperand(z: Reader, i: Inst.Index, target: Inst.Index) ?Inst.Ref {
        const expected: Inst.Tag = if (z.tag(target) == .block_inline) .break_inline else .@"break";
        if (z.tag(i) != expected or z.breakTarget(i) != target) return null;
        return z.data(i).@"break".operand;
    }
};

const Fixture = struct {
    tree: Ast,
    zir: Zir,
    buf: [2]Node = undefined,
    inputs: [5]Input = undefined,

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
        const baseline = for (f.tree.rootDecls()) |decl| {
            if (f.tree.nodeTag(decl) == .fn_decl) break f.tree.nodeData(decl).node_and_node[0];
        } else return error.MissingFunction;
        for (f.tree.nodes.items(.tag), 0..) |tag, n| {
            if (tag != .for_simple and tag != .@"for") continue;
            for (f.zir.instructions.items(.tag), 0..) |op, i| {
                if (op != .loop and op != .block_inline) continue;
                const syntax = f.tree.fullFor(@fromBackingInt(@intCast(n))).?;
                const loop = try decode(f.tree, f.zir, syntax, baseline, @fromBackingInt(@intCast(i)), &f.buf, &f.inputs);
                try validateStatements(f.tree, f.zir, loop.body, loop.statements, .{ .runtime_body = baseline });
                return loop;
            }
        }
        return error.MissingLoop;
    }
};

test "a while guard controls only the checked inline step" {
    var f = try Fixture.init(
        \\fn run() void {
        \\    var n: usize = undefined;
        \\    _ = &n;
        \\    outer: inline for (0..2) |_| {
        \\        while (11 == n) continue :outer;
        \\    }
        \\}
    );
    defer f.deinit();
    const baseline = f.tree.nodeData(f.tree.rootDecls()[0]).node_and_node[0];
    const tags = f.zir.instructions.items(.tag);
    const loop: Inst.Index = @fromBackingInt(@intCast(std.mem.findScalar(Inst.Tag, tags, .loop).?));
    const i = std.mem.findScalar(Inst.Tag, tags, .check_comptime_control_flow).?;
    const step = f.zir.instructions.items(.data)[i].un_node.operand.toIndex().?;
    const check = whileContinue(f.zir, loop, baseline, step).?;
    try testing.expectEqual(Ast.Node.Tag.@"continue", f.tree.nodeTag(check.action));
    try testing.expect(runtimeTest(f.zir, check.condition));
    try testing.expect(!runtimeTest(f.zir, .bool_true));
    try testing.expect(whileContinue(f.zir, loop, baseline, loop) == null);
}

test "only a void cast or store to this conditional supplies a missing result" {
    inline for (.{ "const x: u16 = if (b) 3; _ = x;", "var x: u16 = if (b) 3; _ = &x;", "const x = if (b) 3; _ = x;", "const x: u16 = if (b) 3 else 7; _ = x;" }, 0..) |stmt, n| {
        var f = try Fixture.init("fn run(b: bool) void { " ++ stmt ++ " }");
        defer f.deinit();
        const tags = f.zir.instructions.items(.tag);
        const block: Inst.Index = @fromBackingInt(@intCast(std.mem.findScalar(Inst.Tag, tags, .block).?));
        const cond = try Branch.read(f.zir, block);
        const result = missingResult(f.zir, cond, block);
        try testing.expectEqual(n < 2, result != null);
        if (result) |inst| try testing.expect(voidDestination(f.zir, inst) != null);
        try testing.expect(missingResult(f.zir, cond, .main_struct_inst) == null);
    }
}

test "a captured break must target this value block" {
    inline for (.{ "pick", "outer" }) |name| {
        var f = try Fixture.init("fn run(x: ?u8) u8 { return outer: { const n = pick: { const y = x; if (y) |v| break :" ++ name ++ " v; const z: u8 = 3; break :pick z; }; break :outer n; }; }");
        defer f.deinit();
        const baseline = f.tree.nodeData(f.tree.rootDecls()[0]).node_and_node[0];
        const z: Reader = .{ .zir = f.zir };
        for (f.zir.instructions.items(.tag), 0..) |tag, i| {
            if (tag != .block) continue;
            const label: Inst.Index = @fromBackingInt(@intCast(i));
            const node = z.data(label).pl_node.src_node.toAbsolute(baseline);
            const stmts = f.tree.blockStatements(&f.buf, node) orelse continue;
            if (stmts.len != 4) continue;
            try testing.expectEqual(std.mem.eql(u8, name, "pick"), capturedExit(f.tree, f.zir, baseline, label, stmts));
            break;
        } else return error.MissingBlock;
    }
}

test "a label exit changes arm order but cannot supply a surrounding value" {
    var f = try Fixture.init("fn run(x: bool) void { out: { if (x) {} else break :out; } }");
    defer f.deinit();
    const tags = f.zir.instructions.items(.tag);
    const outer = std.mem.findScalar(Inst.Tag, tags, .block).?;
    const label: Inst.Index = @fromBackingInt(@intCast(outer));
    const block: Inst.Index = @fromBackingInt(@intCast(std.mem.findScalarPos(Inst.Tag, tags, outer + 1, .block).?));
    const node = std.mem.findScalar(Ast.Node.Tag, f.tree.nodes.items(.tag), .@"if").?;
    const fallback = f.tree.fullIf(@fromBackingInt(@intCast(node))).?.ast.else_expr.unwrap().?;
    const branch = try Branch.read(f.zir, block);
    const Row = struct { Branch.Targets, Branch.Order };
    for ([_]Row{
        .{ .{}, .then_first },
        .{ .{ .label = block }, .then_first },
        .{ .{ .label = label }, .else_first },
        .{ .{ .step = label }, .else_first },
        .{ .{ .label = label, .value_block = true }, .invalid_value },
        .{ .{ .step = label, .value_block = true }, .invalid_value },
        .{ .{ .step = .main_struct_inst, .loop_value = label, .value_block = true }, .else_first },
    }) |row| try testing.expectEqual(row[1], branch.statementOrder(f.tree, f.zir, block, fallback, row[0]));

    // With the arms reversed a continue closes the first arm. It does
    // not have to produce the value that the live arm will bind.
    const reversed: Branch = .{ .condition = branch.condition, .yes = branch.no, .no = branch.yes };
    try testing.expectEqual(.then_first, reversed.statementOrder(f.tree, f.zir, block, fallback, .{ .step = label, .value_block = true }));
    try testing.expectEqual(.invalid_value, reversed.statementOrder(f.tree, f.zir, block, fallback, .{ .label = label, .value_block = true }));
}

test "while projections must share the condition operand even for discarded captures" {
    for ([_][:0]const u8{
        "fn run(x: ?u8) u8 { return while (x) |_| { break 1; } else 2; }",
        "fn run(x: anyerror!u8) u8 { return while (x) |v| { break v; } else |_| 2; }",
        "fn run(x: anyerror!void) u8 { return while (x) { break 1; } else |_| 2; }",
    }) |source| {
        var f = try Fixture.init(source);
        defer f.deinit();
        const z: Reader = .{ .zir = f.zir };
        const node = std.mem.findScalar(Ast.Node.Tag, f.tree.nodes.items(.tag), .@"while").?;
        const loop = f.tree.whileFull(@fromBackingInt(@intCast(node)));
        const index = std.mem.findScalar(Inst.Tag, f.zir.instructions.items(.tag), .loop).?;
        const body = z.block(@fromBackingInt(@intCast(index)));
        const checks = body[1 .. body.len - 1];
        const raw = try Branch.read(f.zir, body[0]);
        var branch = raw;
        const poll = try branch.whileCaptures(f.tree, f.zir, loop, checks);
        try testing.expectEqual(loop.error_token != null, poll != null);
        try testing.expectEqual(.block, z.tag(branch.yes[0]));
        try testing.expectEqual(.@"break", z.tag(branch.no[branch.no.len - 1]));
        // A projection from another operand must never trigger a second poll.
        const projections = [_]Inst.Index{ if (checks.len == 0) raw.yes[0] else checks[0], raw.no[0] };
        for (projections[0..if (poll != null) @as(usize, 2) else 1]) |inst| {
            const operand = &f.zir.instructions.items(.data)[@backingInt(inst)].un_node.operand;
            const original = operand.*;
            defer operand.* = original;
            operand.* = .zero;
            branch = raw;
            try testing.expectError(error.UnsupportedBody, branch.whileCaptures(f.tree, f.zir, loop, checks));
        }
    }
}

test "body edges and exhaustion for each loop form" {
    const Row = struct { Flow, Flow.Edge, Flow.Edge, Flow.Exhaustion, Flow.Exhaustion };
    // Form, tail, break, exhaustion alone, exhaustion joined with a break.
    for ([_]Row{
        .{ .{ .kind = .counter, .form = .plain }, .advance, .stop, .done, .done },
        .{ .{ .kind = .poll, .form = .plain }, .advance, .clear, .done, .done },
        .{ .{ .kind = .counter, .form = .statements }, .advance, .clear, .select, .guard },
        .{ .{ .kind = .poll, .form = .statements }, .advance, .clear, .select, .guard },
        .{ .{ .kind = .counter, .form = .value }, .advance, .save, .fallback, .fallback },
        .{ .{ .kind = .poll, .form = .value }, .advance, .save, .fallback, .fallback },
        .{ .{ .kind = .counter, .form = .terminating }, .advance, .save, .guard, .guard },
        .{ .{ .kind = .poll, .form = .terminating }, .advance, .save, .guard, .guard },
        .{ .{ .kind = .transfer, .form = .plain }, .clear, .clear, .done, .done },
        .{ .{ .kind = .transfer, .form = .statements }, .clear, .clear, .select, .guard },
    }) |row| {
        const flow, const tail, const stop, const alone, const joined = row;
        try testing.expectEqual(Flow.Edge.advance, flow.edge(.@"continue"));
        try testing.expectEqual(tail, flow.edge(.fallthrough));
        try testing.expectEqual(stop, flow.edge(.@"break"));
        try testing.expectEqual(alone, flow.exhaustion(false));
        try testing.expectEqual(joined, flow.exhaustion(true));
    }
}

test "single assignment uses the captured array element" {
    var f = try Fixture.init("fn sum(xs: [3]u8) u8 { var s: u8 = 0; for (xs) |x| s = x; return s; }");
    defer f.deinit();
    const loop = try f.read();
    const z: Reader = .{ .zir = f.zir };
    try testing.expectEqual(.param, z.tag(f.inputs[0].source.element.iterable.toIndex().?));
    try testing.expectEqual(1, loop.statements.len);
    try testing.expectEqual(.assign, f.tree.nodeTag(loop.statements[0]));
    for (loop.body) |i| if (z.tag(i) == .store_node) {
        try testing.expectEqual(f.inputs[0].capture, z.bin(i).rhs);
        return;
    };
    return error.MissingStore;
}

test "inline tuple capture and open counter have distinct bindings" {
    var f = try Fixture.init("fn sum() usize { var s: usize = 0; inline for (.{ 3, 5 }, 7..) |x, i| s += x + i; return s; }");
    defer f.deinit();
    _ = try f.read();
    const z: Reader = .{ .zir = f.zir };
    try testing.expectEqual(.array_init_anon, z.tag(f.inputs[0].source.element.iterable.toIndex().?));
    const element = f.inputs[0].capture.toIndex().?;
    try testing.expectEqual(.elem_val, z.tag(element));
    const offset = z.bin(f.inputs[1].capture.toIndex().?);
    try testing.expectEqual(f.inputs[1].source.range.start, offset.lhs);
    try testing.expectEqual(z.bin(element).rhs, offset.rhs);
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
    try testing.expectEqual(f.inputs[1].capture, z.bin(f.inputs[0].capture.toIndex().?).rhs);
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

test "only a discarded orelse consumes its loop statement at the block" {
    var f = try Fixture.init(
        \\fn last(xs: []const ?u8) u8 {
        \\    var n: u8 = 0;
        \\    for (xs) |x| {
        \\        _ = (x orelse break);
        \\        n = x orelse continue;
        \\    }
        \\    return n;
        \\}
    );
    defer f.deinit();
    const loop = try f.read();
    for (loop.statements, 0..) |stmt, i| {
        const rhs = ungroup(f.tree, f.tree.nodeData(stmt).node_and_node[1]);
        try testing.expectEqual(i == 0, discardedFallback(f.tree, rhs, loop.statements[i..]));
    }
}

test "discarded element leaves only the offset counter binding" {
    var f = try Fixture.init("fn sum(xs: []const u8, start: usize) usize { var s: usize = 0; for (xs, start..) |_, i| s += i; return s; }");
    defer f.deinit();
    _ = try f.read();
    const z: Reader = .{ .zir = f.zir };
    try testing.expectEqual(.none, f.inputs[0].capture);
    const add = f.inputs[1].capture.toIndex().?;
    try testing.expectEqual(.add, z.tag(add));
    try testing.expectEqual(f.inputs[1].source.range.start, z.bin(add).lhs);
    try testing.expectEqual(.load, z.tag(z.bin(add).rhs.toIndex().?));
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
        try testing.expect(f.inputs[0].source.range.end != .none);
    }
}

test "only a standalone call consumes a statement" {
    var f = try Fixture.init(
        \\fn sum(xs: [3]usize) usize {
        \\    var s: usize = 0;
        \\    for (xs) |x| { touch(x); s += value(x); }
        \\    return s;
        \\}
        \\fn touch(_: usize) void {}
        \\fn value(x: usize) usize { return x; }
    );
    defer f.deinit();
    const loop = try f.read();
    try testing.expectEqual(2, loop.statements.len);
}

test "a pointer capture and its index use the same counter" {
    var f = try Fixture.init("fn set(xs: []usize) void { for (xs, 0..) |*x, i| { if (x.* == 0) x.* = i; } }");
    defer f.deinit();
    _ = try f.read();
    const z: Reader = .{ .zir = f.zir };
    try testing.expect(f.inputs[0].source.element.by_ref);
    try testing.expectEqual(f.inputs[1].capture, z.bin(f.inputs[0].capture.toIndex().?).rhs);
}

test "an inferred variable consumes one statement including its resolved allocation" {
    var f = try Fixture.init("fn sum(xs: [3]usize) usize { var s: usize = xs[0]; for (xs) |x| { var t = x; t += 1; s += t; } return s; }");
    defer f.deinit();
    try testing.expectEqual(3, (try f.read()).statements.len);
}

test "deferred calls register without consuming the next statement's instruction" {
    var f = try Fixture.init("fn sum(xs: [3]usize) usize { var s: usize = xs[0]; for (xs) |x| { defer touch(x); s += x; } return s; } fn touch(_: usize) void {}");
    defer f.deinit();
    try testing.expectEqual(2, (try f.read()).statements.len);
}

test "mixed captures share one index and preserve each length and mode" {
    var f = try Fixture.init("fn copy(xs: []const usize, ys: []usize) void { for (0..3, xs, 4..7, ys, 8..) |i, x, _, *y, j| y.* = x + i + j; }");
    defer f.deinit();
    _ = try f.read();
    const z: Reader = .{ .zir = f.zir };
    const index = f.inputs[0].capture;
    try testing.expectEqual(.load, z.tag(index.toIndex().?));
    try testing.expect(!f.inputs[1].source.element.by_ref);
    try testing.expectEqual(.none, f.inputs[2].capture);
    try testing.expect(f.inputs[2].source.range.end != .none);
    try testing.expect(f.inputs[3].source.element.by_ref);
    try testing.expectEqual(.none, f.inputs[4].source.range.end);
    for ([_]usize{ 1, 3, 4 }) |n| try testing.expectEqual(index, z.bin(f.inputs[n].capture.toIndex().?).rhs);
}

test "additional inputs and independent captures" {
    inline for (.{
        "inline for (xs, xs) |x, y| s += x + y;",
        "inline for (&xs) |*x| s += x.*;",
        "for (0..3, 0..) |i, j| s += i + j;",
        "for (xs, 0..) |x, i| s += (&x).* + (&i).*;",
        "for (xs, xs) |x, *y| s += x + y.*;",
        "for (xs, xs) |*x, y| s += x.* + y;",
        "for (xs, 0..3) |x, i| s += x + i;",
        "for (xs, xs, 0..3) |x, y, i| s += x + y + i;",
        "for (xs, xs, xs) |x, y, z| s += x + y + z;",
    }) |stmt| {
        errdefer print("failed fixture: {s}\n", .{stmt});
        var f = try Fixture.init("fn sum(xs: [3]usize) usize { var s: usize = xs[0]; " ++ stmt ++ " return s; }");
        defer f.deinit();
        _ = try f.read();
    }
}

test "inline exhaustion retains the statement arm" {
    var f = try Fixture.init("fn sum(xs: [3]usize) usize { var s: usize = 0; inline for (xs) |x| { s += x; } else { s += 1; } return s; }");
    defer f.deinit();
    const loop = try f.read();
    try testing.expect(loop.fallback == null);
    try testing.expect(loop.exhaustion.len > 1);
}
