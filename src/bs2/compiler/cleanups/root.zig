//! Match deferred statements to AstGen's exit paths. All slices borrow the
//! caller's AST, ZIR or statement stack. Discard the cursor on failure.

const std = @import("std");
const testing = std.testing;

const frontend = @import("frontend");
const Ast = frontend.Ast;
const Zir = frontend.Zir;
const Inst = Zir.Inst;

/// A guard may compute operands before the first cleanup. Stop at the
/// first intervening instruction, even if another cleanup follows it.
pub fn firstRun(zir: Zir, body: []const Inst.Index) []const Inst.Index {
    const tags = zir.instructions.items(.tag);
    for (body, 0..) |inst, first| {
        if (tags[@backingInt(inst)] != .@"defer") continue;
        var end = first + 1;
        while (end < body.len and tags[@backingInt(body[end])] == .@"defer") end += 1;
        return body[first..end];
    }
    return &.{};
}

pub const Action = struct { node: Ast.Node.Index, body: []const Inst.Index };

pub const Actions = struct {
    pending: []const Ast.Node.Index,
    emitted: []const Inst.Index,
    failure: bool,

    // Statements register in source order, but ZIR emits bodies in exit order.
    pub fn next(a: *Actions, tree: Ast, zir: Zir) error{UnsupportedBody}!?Action {
        while (a.pending.len != 0) {
            const stmt = a.pending[a.pending.len - 1];
            a.pending = a.pending[0 .. a.pending.len - 1];
            if (!a.failure and tree.nodeTag(stmt) == .@"errdefer") continue;
            if (a.emitted.len == 0) return error.UnsupportedBody;
            const d = zir.instructions.items(.data)[@backingInt(a.emitted[0])].@"defer";
            a.emitted = a.emitted[1..];
            const body = zir.bodySlice(d.index, d.len);
            const last = zir.instructions.get(@backingInt(body[body.len - 1]));
            if (last.tag != .break_inline or last.data.@"break".operand != .void_value) return error.UnsupportedBody;
            return .{ .node = tree.nodeData(stmt).node, .body = body };
        }
        if (a.emitted.len != 0) return error.UnsupportedBody;
        return null;
    }
};

pub const Return = struct { inst: Inst.Index, success: []const Inst.Index, failure: []const Inst.Index };

/// Both arms must return the tested operand. Only the cleanup differs.
pub fn conditionalReturn(zir: Zir, inst: Inst.Index) error{UnsupportedBody}!Return {
    const tags = zir.instructions.items(.tag);
    const data = zir.instructions.items(.data);
    const cond = zir.extraData(Inst.CondBr, data[@backingInt(inst)].pl_node.payload_index);
    const test_inst = cond.data.condition.toIndex() orelse return error.UnsupportedBody;
    if (tags[@backingInt(test_inst)] != .ret_is_non_err) return error.UnsupportedBody;
    const yes = zir.bodySlice(cond.end, cond.data.then_body_len);
    const no = zir.bodySlice(cond.end + cond.data.then_body_len, cond.data.else_body_len);
    if (yes.len < 3 or no.len < 3 or tags[@backingInt(yes[yes.len - 3])] != .restore_err_ret_index_unconditional) return error.UnsupportedBody;
    const kind = tags[@backingInt(yes[yes.len - 1])];
    const tested = data[@backingInt(test_inst)].un_node.operand;
    // A result location tests the loaded value but returns through the pointer.
    const operand = switch (kind) {
        .ret_node => tested,
        .ret_load => blk: {
            const load = tested.toIndex() orelse return error.UnsupportedBody;
            if (tags[@backingInt(load)] != .load) return error.UnsupportedBody;
            break :blk data[@backingInt(load)].un_node.operand;
        },
        else => return error.UnsupportedBody,
    };
    for ([_][]const Inst.Index{ yes, no }) |arm| {
        const last = arm[arm.len - 1];
        if (tags[@backingInt(arm[arm.len - 2])] != .dbg_stmt or tags[@backingInt(last)] != kind or
            data[@backingInt(last)].un_node.operand != operand) return error.UnsupportedBody;
    }
    const success = yes[0 .. yes.len - 3];
    const failure = no[0 .. no.len - 2];
    for (success) |d| if (tags[@backingInt(d)] != .@"defer") return error.UnsupportedBody;
    for (failure) |d| if (tags[@backingInt(d)] != .@"defer") return error.UnsupportedBody;
    return .{ .inst = yes[yes.len - 1], .success = success, .failure = failure };
}

test "a fallible return unwinds in reverse order and only failure runs errdefer" {
    var tree = try Ast.parse(testing.allocator,
        \\fn f() !u8 { defer mark(1); errdefer mark(2); defer mark(3); return run(); }
        \\fn mark(_: u8) void {}
        \\fn run() !u8 { return 1; }
    , .{ .language = .zig_0_17 });
    defer tree.deinit(testing.allocator);
    try testing.expectEqual(0, tree.errors.len);
    var zir = try frontend.AstGen.generate(testing.allocator, tree);
    defer zir.deinit(testing.allocator);
    try testing.expect(!zir.hasCompileErrors());
    const tags = zir.instructions.items(.tag);
    const branch: Inst.Index = @fromBackingInt(@intCast(std.mem.findScalar(Inst.Tag, tags, .condbr).?));
    const ret = try conditionalReturn(zir, branch);
    var buf: [2]Ast.Node.Index = undefined;
    const proto, const block = tree.nodeData(tree.rootDecls()[0]).node_and_node;
    const stmts = tree.blockStatements(&buf, block).?;
    for ([_]bool{ false, true }) |failure| {
        const emitted = if (failure) ret.failure else ret.success;
        var actions: Actions = .{ .pending = stmts[0..3], .emitted = emitted, .failure = failure };
        const order: []const usize = if (failure) &.{ 2, 1, 0 } else &.{ 2, 0 };
        for (order) |index| {
            const action = (try actions.next(tree, zir)).?;
            try testing.expectEqual(tree.nodeData(stmts[index]).node, action.node);
            for (action.body) |i| {
                if (tags[@backingInt(i)] != .call) continue;
                const call = zir.instructions.items(.data)[@backingInt(i)].pl_node;
                try testing.expectEqual(action.node, call.src_node.toAbsolute(proto));
                break;
            } else return error.MissingCall;
        }
        try testing.expect(try actions.next(tree, zir) == null);
    }
    var missing: Actions = .{ .pending = stmts[0..3], .emitted = ret.success, .failure = true };
    _ = try missing.next(tree, zir);
    _ = try missing.next(tree, zir);
    try testing.expectError(error.UnsupportedBody, missing.next(tree, zir));
    var extra: Actions = .{ .pending = &.{}, .emitted = ret.failure, .failure = false };
    try testing.expectError(error.UnsupportedBody, extra.next(tree, zir));
    try testing.expectEqualSlices(Inst.Index, ret.success, firstRun(zir, &.{ branch, ret.success[0], ret.success[1], ret.inst, ret.failure[0] }));
}
