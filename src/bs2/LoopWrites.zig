//! Summarize a loop before its header exists. Only writes to bindings live
//! on entry matter. Scalars travel on the edge in first-write order; slice
//! cursors live in memory but can pass a local view to the next iteration.

const std = @import("std");

const aggregate = @import("aggregate");
const cleanups = @import("cleanups");
const Ast = @import("frontend").Ast;
const Inst = @import("frontend").Zir.Inst;
const max = @import("ir").max_loop_values;
const iteration = @import("iteration");

const Program = @import("Program.zig");

const LoopWrites = @This();

scalars: Keys,
discarded: Keys = .{},
scratch: Keys,
nested_scratch: Keys = .{},
cursors: Keys,
locals: usize,
has_return: bool,
arm_return: bool,
has_continue: bool,
local_break: bool,
outer_break: bool,
copy_input: bool,
/// A block in the loop's own condition stores to a live binding.
condition: bool = false,

const empty: LoopWrites = .{
    .scalars = .{},
    .scratch = .{},
    .cursors = .{},
    .locals = 0,
    .has_return = false,
    .arm_return = false,
    .has_continue = false,
    .local_break = false,
    .outer_break = false,
    .copy_input = false,
};

const Keys = struct {
    refs: [max]Inst.Ref = undefined,
    len: u8 = 0,

    pub fn slice(keys: *const Keys) []const Inst.Ref {
        return keys.refs[0..keys.len];
    }

    fn add(keys: *Keys, ref: Inst.Ref) !void {
        if (std.mem.findScalar(Inst.Ref, keys.slice(), ref) != null) return;
        if (keys.len == max) return error.TooManyLoopValues;
        keys.refs[keys.len] = ref;
        keys.len += 1;
    }
};

pub const Target = enum { scalar, discarded, scratch, cursor, input, ignore };

fn record(w: *LoopWrites, ref: Inst.Ref, target: Target) !void {
    const keys = switch (target) {
        .input => {
            w.copy_input = true;
            return;
        },
        .ignore => return,
        .scalar, .discarded => &w.scalars,
        .scratch => &w.scratch,
        .cursor => &w.cursors,
    };
    if (target == .discarded) try w.discarded.add(ref);
    try keys.add(ref);
    if (w.scalars.len + w.cursors.len > max) return error.TooManyLoopValues;
}

pub fn forUpdates(block: Inst.Index, each: iteration.Loop) Program.LoopUpdates {
    return .{
        .block = block,
        .continue_block = each.continue_block,
        .parts = .{ each.body, &.{} },
        .ends_break = each.ends_break,
        .outer_target = each.outer_target,
        .condition_ref = .none,
        .produces_value = each.fallback != null,
        .fallback = each.fallback,
        .exhaustion = each.exhaustion,
        .poll = null,
    };
}

pub const Input = struct {
    program: *const Program,
    baseline: Ast.Node.Index,
    snapshot: Inst.Ref,
    outer_block: ?Inst.Index,
    value_label: bool = false,
};

pub fn analyze(input: Input, updates: Program.LoopUpdates, bindings: anytype) !LoopWrites {
    var writes = try summarize(input, .loop(updates), bindings, 0);
    if (updates.condition_ref != .none and input.program.tag(updates.block) == .loop) {
        const test_block = input.program.blockBody(updates.block)[0];
        const cond = try writes.walkCondition(&input, .loop(updates), input.program.blockBody(test_block), bindings, 0);
        writes.condition = cond.stores;
        writes.local_break = writes.local_break or cond.breaks;
    }
    // A later write in either arm can invalidate an earlier scalar store.
    // Keep these bindings out of the header's unconditional SSA copies.
    for (writes.discarded.slice()) |key| {
        const index = std.mem.findScalar(Inst.Ref, writes.scalars.slice(), key).?;
        writes.scalars.len -= 1;
        writes.scalars.refs[index] = writes.scalars.refs[writes.scalars.len];
    }
    return writes;
}

pub fn dispatch(input: Input, block: Inst.Index, bindings: anytype) !LoopWrites {
    return summarize(input, .{ .block = block, .continue_block = block, .parts = .{ &.{block}, &.{} }, .ends_break = false }, bindings, 0);
}

const Body = struct {
    block: Inst.Index,
    continue_block: Inst.Index,
    root: ?Inst.Index = null,
    enclosing_block: ?Inst.Index = null,
    parts: [2][]const Inst.Index,
    ends_break: bool,

    fn loop(u: Program.LoopUpdates) Body {
        return .{ .block = u.block, .continue_block = u.continue_block, .parts = u.parts, .ends_break = u.ends_break };
    }
};

fn summarize(input: Input, updates: Body, bindings: anytype, depth: u32) !LoopWrites {
    var writes: LoopWrites = .empty;
    const local = try writes.walk(&input, updates, bindings, depth);
    writes.local_break = local or writes.local_break;
    return writes;
}

// Nested literals validate inside out. A return slot carries no state to
// the next iteration; a borrowed field carries its state in memory.
fn memorySlot(input: *const Input, dest: Inst.Ref, bindings: anytype) !bool {
    const p = input.program;
    var ref = dest;
    while (ref.toIndex()) |i| {
        if (p.tag(i) == .ret_ptr) return true;
        if (p.tag(i) == .alloc_mut or p.tag(i) == .resolve_inferred_alloc) return input.snapshot == .none and try bindings.loopMemoryLocal(ref);
        if (p.tag(i) == .field_ptr) return input.snapshot == .none and bindings.loopBorrowedField(ref);
        if (p.tag(i) != .struct_init_field_ptr) return false;
        const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
        const base = field.lhs.toIndex() orelse return false;
        if (p.tag(base) != .opt_eu_base_ptr_init) return false;
        ref = p.data(base).un_node.operand;
    }
    return false;
}

// Only a braced block can store from a condition: alone, in a switch prong,
// in an arm of an `if` or as the fallback of a catch or an orelse. A prong
// can also return, or leave or continue the loop being summarized. Other
// breaks supply the condition's value.
fn walkCondition(w: *LoopWrites, input: *const Input, updates: Body, body: []const Inst.Index, bindings: anytype, depth: u32) anyerror!struct { stores: bool, breaks: bool } {
    if (depth >= 64) return error.ExpressionTooDeep;
    const p = input.program;
    var stores = false;
    var breaks = false;
    for (body) |inst| switch (p.tag(inst)) {
        .bool_br_and, .bool_br_or => {
            const rhs = p.zir.extraData(Inst.BoolBr, p.data(inst).pl_node.payload_index);
            const operand = p.zir.bodySlice(rhs.end, rhs.data.body_len);
            if (returnsFromArm(p, operand)) w.has_return = true;
            const nested = try w.walkCondition(input, updates, operand, bindings, depth + 1);
            stores = stores or nested.stores;
            breaks = breaks or nested.breaks;
        },
        .@"try", .try_ptr => w.has_return = true,
        .block, .switch_block, .switch_block_ref, .switch_block_err_union => {
            var inner = updates;
            inner.ends_break = false;
            inner.parts = .{ &.{inst}, &.{} };
            var writes: LoopWrites = .empty;
            if (try writes.walk(input, inner, bindings, depth + 1)) breaks = true;
            inline for (.{ "has_return", "arm_return", "has_continue", "local_break", "outer_break", "copy_input" }) |flag| {
                if (@field(writes, flag)) @field(w, flag) = true;
            }
            w.locals += writes.locals;
            for (writes.scalars.slice()) |key| {
                const discarded = std.mem.findScalar(Inst.Ref, writes.discarded.slice(), key) != null;
                try w.record(key, if (discarded) .discarded else .scalar);
            }
            for (writes.scratch.slice()) |key| try w.record(key, .scratch);
            for (writes.nested_scratch.slice()) |key| try w.nested_scratch.add(key);
            for (writes.cursors.slice()) |key| try w.record(key, .cursor);
            if (writes.scalars.len + writes.scratch.len != 0) stores = true;
        },
        else => {},
    };
    return .{ .stores = stores, .breaks = breaks };
}

// A nested loop contributes writes and returns, but consumes its own breaks.
fn walk(w: *LoopWrites, input: *const Input, updates: Body, bindings: anytype, depth: u32) anyerror!bool {
    if (depth >= 64) return error.ExpressionTooDeep;
    const p = input.program;
    var has_break = updates.ends_break;
    // Walk definitions: an unbraced else-if feeds a break, a statement
    // feeds ensure_result_used, and a scope feeds neither.
    for (updates.parts) |part| for (part, 0..) |inst, pos| switch (p.tag(inst)) {
        .dbg_var_ptr, .alloc_comptime_mut => w.locals += 1,
        .@"try", .try_ptr, .ret_node, .ret_load, .ret_err_value, .condbr => w.has_return = true,
        .@"break" => {
            const target = try p.breakTarget(inst);
            if (target == input.outer_block) w.outer_break = true;
            if (target == updates.root) w.local_break = true;
            if (target == updates.block) has_break = true;
            if (target == updates.continue_block) w.has_continue = true;
        },
        .call, .field_call => {
            const call = p.callBodies(inst).?;
            if (call.count == 0) continue;
            if (call.receiver) |ref| bindings.loopReceiver(ref, call.start, call.count);
            // Argument bodies are contiguous after their end offsets. A
            // fallback inside one still transfers to the enclosing loop.
            const end = p.zir.extra[call.start + call.count - 1];
            var args = updates;
            args.ends_break = false;
            args.parts = .{ p.zir.bodySlice(call.start + call.count, end - call.count), &.{} };
            if (try w.walk(input, args, bindings, depth + 1)) has_break = true;
        },
        .store_node => {
            const store = p.storeOperands(inst);
            // A packed field assignment replaces the SSA carrier. Its name
            // may depend on an inline capture that is not bound yet.
            if (try bindings.loopPackedRoot(store.lhs)) |root| {
                try w.record(root, .scalar);
                continue;
            }
            const target = try bindings.loopStore(input.snapshot, store);
            try w.record(store.lhs, target);
            if (depth != 0 and target == .scratch) try w.nested_scratch.add(store.lhs);
        },
        .bool_br_and, .bool_br_or => {
            const cond = try w.walkCondition(input, updates, &.{inst}, bindings, depth + 1);
            if (cond.breaks) has_break = true;
        },
        .@"defer" => {
            // A scoped assignment can be the only write to a loop input.
            const action = p.data(inst).@"defer";
            for (p.zir.bodySlice(action.index, action.len)) |i| {
                if (p.tag(i) == .block or p.tag(i) == .loop or p.tag(i) == .dbg_var_ptr) {
                    var nested = updates;
                    nested.ends_break = false;
                    nested.parts = .{ &.{i}, &.{} };
                    _ = try w.walk(input, nested, bindings, depth + 1);
                    continue;
                }
                if (p.tag(i) != .store_node) continue;
                const store = p.storeOperands(i);
                switch (p.tag(store.lhs.toIndex() orelse continue)) {
                    .alloc_mut, .resolve_inferred_alloc => {},
                    else => continue,
                }
                const target = try bindings.loopStore(input.snapshot, store);
                if (target != .scratch) {
                    try w.record(store.lhs, target);
                    continue;
                }
                // The cleanup can initialize the next iteration, even if
                // a direct store classified this local as scratch first.
                try bindings.seedLoopVariable(store.lhs);
                if (std.mem.findScalar(Inst.Ref, w.scratch.slice(), store.lhs)) |index| {
                    w.scratch.len -= 1;
                    w.scratch.refs[index] = w.scratch.refs[w.scratch.len];
                }
                try w.record(store.lhs, .scalar);
            }
        },
        // The literal's own stores only name its components.
        .validate_ptr_array_init => if (bindings.loopWritesInput(aggregate.Stores.destination(&p.zir, inst), input.snapshot)) {
            w.copy_input = true;
        },
        .validate_ptr_struct_init => {
            const dest = aggregate.Stores.destination(&p.zir, inst);
            if (try memorySlot(input, dest, bindings)) continue;
            const tag = p.tag(dest.toIndex() orelse return error.UnsupportedBody);
            // A debug binding distinguishes a fresh var from replacement of
            // an outer slot. Field expressions still contribute their writes.
            if (tag == .alloc or tag == .ret_ptr) continue;
            if (tag == .alloc_mut and pos + 1 < part.len and p.tag(part[pos + 1]) == .dbg_var_ptr and
                p.data(part[pos + 1]).str_op.operand == dest) continue;
            // The outer struct validation checks aliases below. Array validation
            // has no such check, so keep rejecting a possible snapshot write.
            if (tag == .array_init_elem_ptr and input.snapshot != .none) return error.UnsupportedBody;
            if (aggregate.Stores.isComponent(tag)) continue;
            if (input.snapshot == .none and tag == .ref_deref) continue;
            const target = bindings.elementTarget(dest) orelse return error.UnsupportedBody;
            if (target.lhs == input.snapshot) return error.UnsupportedBody;
        },
        .loop, .block_inline => {
            const stmt = p.data(inst).pl_node.src_node.toAbsolute(input.baseline);
            var buf: [2]Ast.Node.Index = undefined;
            const loop = if (p.tree.fullFor(stmt)) |syntax| nested: {
                const each = try iteration.decode(p.tree, p.zir, syntax, input.baseline, inst, &buf, null);
                break :nested forUpdates(inst, each);
            } else if (p.tree.fullWhile(stmt) != null) nested: {
                const assigned = pos + 1 < part.len and p.tag(part[pos + 1]) == .store_node and
                    p.storeOperands(part[pos + 1]).rhs == inst.toRef();
                break :nested try p.loopUpdates(inst, stmt, input.baseline, assigned);
            } else continue;
            if (loop.outer_target == updates.block) has_break = true;
            if (loop.outer_target == updates.continue_block) w.has_continue = true;
            var nested = input.*;
            // The enclosing value loop owns a labeled result even when a
            // nested loop supplies the payload through a guarded break.
            if (!input.value_label) nested.outer_block = null;
            var child = Body.loop(loop);
            child.root = updates.root orelse updates.block;
            // Only a continue to the loop being summarized prevents
            // lowering its terminal return as a single guard.
            child.continue_block = updates.continue_block;
            _ = try w.walk(&nested, child, bindings, depth + 1);
            if (loop.condition_ref != .none and p.tag(inst) == .loop)
                _ = try w.walkCondition(&nested, child, p.blockBody(p.blockBody(inst)[0]), bindings, depth + 1);
            if (loop.exhaustion.len != 0) {
                var handler = child;
                handler.parts = .{ loop.exhaustion, &.{} };
                _ = try w.walk(&nested, handler, bindings, depth + 1);
            }
        },
        .switch_block, .switch_block_ref, .switch_block_err_union => {
            if (p.tag(inst) == .switch_block_err_union) w.has_return = true;
            // switchBlocks joins up to two words (slice pointer and length)
            // in the variable table that owns the loop's carried references.
            w.locals += 2;
            var arms = updates;
            arms.ends_break = false;
            const sw = p.zir.getSwitchBlock(inst);
            // A redispatch loop forwards even a guarded return through its
            // exit. The enclosing loop needs slots for that return only if
            // it comes from this switch, not from an earlier statement.
            const prior_return = w.has_return;
            if (sw.has_continue) w.has_return = false;
            var offset = sw.end;
            var cases = sw.iterateCases();
            while (cases.next()) |case| {
                const body = p.zir.bodySlice(offset, case.prong_info.body_len);
                offset += case.prong_info.body_len;
                for (case.item_infos) |item| offset += item.bodyLen() orelse 0;
                for (case.range_infos) |pair| {
                    offset += pair[0].bodyLen() orelse 0;
                    offset += pair[1].bodyLen() orelse 0;
                }
                arms.parts = .{ body, &.{} };
                if (returnsFromArm(p, body)) w.arm_return = true;
                if (try w.walk(input, arms, bindings, depth + 1)) has_break = true;
            }
            // A fused error switch stores its success body separately from
            // both the named error cases and the default error arm.
            inline for (.{ sw.non_err_case, sw.else_case }) |extra| if (extra) |arm| {
                arms.parts = .{ arm.body, &.{} };
                if (returnsFromArm(p, arm.body)) w.arm_return = true;
                if (try w.walk(input, arms, bindings, depth + 1)) has_break = true;
            };
            if (sw.has_continue and w.has_return) w.arm_return = true;
            w.has_return = w.has_return or prior_return;
        },
        .block => {
            // A label or a catch can join its value and its error status in
            // the variable table too.
            w.locals += 2;
            if (bindings.returnGuard(inst.toRef()) != null) w.has_return = true;
            const node = p.data(inst).pl_node.src_node.toAbsolute(input.baseline);
            var buf: [2]Ast.Node.Index = undefined;
            var arms = updates;
            arms.ends_break = false;
            // A condition can leave the loop before either arm runs.
            if (p.tree.fullIf(node) != null) for (p.blockBody(inst), 0..) |step, i| switch (p.tag(step)) {
                .@"try", .try_ptr => w.has_return = true,
                .switch_block => {
                    arms.parts = .{ p.blockBody(inst)[i..][0..1], &.{} };
                    if (try w.walk(input, arms, bindings, depth + 1)) has_break = true;
                },
                else => {},
            };
            if (p.tree.fullIf(node) != null) {
                const cond = try w.walkCondition(input, updates, p.blockBody(inst), bindings, depth + 1);
                if (cond.breaks) has_break = true;
            }
            if (p.tree.blockStatements(&buf, node) != null) {
                arms.enclosing_block = inst;
                arms.parts = .{ p.blockBody(inst), &.{} };
            } else if (iteration.fallbackTag(p.tree, node) == .@"break") {
                // The operand can store before its fallback leaves the loop.
                const operand = p.blockBody(inst);
                arms.parts = .{ operand[0 .. operand.len - 1], &.{} };
                if (try w.walk(input, arms, bindings, depth + 1)) has_break = true;
                const fallback = (try p.conditional(inst)).no;
                const exit = fallback[fallback.len - 1];
                if (p.tag(exit) == .@"break") {
                    const target = try p.breakTarget(exit);
                    if (target == updates.enclosing_block) continue;
                    if (target == input.outer_block) {
                        w.outer_break = true;
                        continue;
                    }
                    if (target == updates.root) w.local_break = true;
                }
                has_break = true;
                continue;
            } else if (p.tree.nodeTag(node) == .@"catch" or p.tree.nodeTag(node) == .@"orelse") {
                const body = p.blockBody(inst);
                const failure = (try p.conditional(inst)).no;
                arms.parts = .{ body[0 .. body.len - 1], failure };
            } else if (p.tree.fullIf(node) == null) {
                continue;
            } else if (iteration.guardedExit(p.tree, node)) {
                const guard = try p.ifBlock(inst);
                const action = guard.action;
                // The operand can store on its way out of the loop.
                for (guard.yes, 0..) |step, i| switch (p.tag(step)) {
                    .block, .switch_block, .switch_block_ref, .switch_block_err_union, .bool_br_and, .bool_br_or => {
                        arms.parts = .{ guard.yes[i..][0..1], &.{} };
                        if (try w.walk(input, arms, bindings, depth + 1)) has_break = true;
                    },
                    else => {},
                };
                if (p.tag(action) == .break_inline or p.tag(action) == .switch_continue) continue;
                const target = try p.breakTarget(action);
                // A guarded break can yield a local initializer without exiting the loop.
                if (target == updates.enclosing_block) continue;
                if (target == input.outer_block) {
                    w.outer_break = true;
                    continue;
                }
                // Only the destination loop needs a break flag. Sema checks
                // nonlocal targets against the live stack of loop headers.
                if (target == updates.root) w.local_break = true;
                if (target == updates.block) has_break = true else if (target == updates.continue_block) w.has_continue = true;
                continue;
            } else {
                const cond = try p.conditional(inst);
                arms.parts = .{ cond.yes, cond.no };
                if (!iteration.simpleIf(p.tree, node, false) and (returnsFromArm(p, cond.yes) or returnsFromArm(p, cond.no))) w.arm_return = true;
            }
            if (try w.walk(input, arms, bindings, depth + 1)) has_break = true;
        },
        else => {},
    };
    return has_break;
}

// With errdefer, AstGen can split a single return into success and error
// cleanups. Both paths leave the function through the loop's saved result.
fn returnsFromArm(p: *const Program, body: []const Inst.Index) bool {
    if (body.len == 0) return false;
    const last = body[body.len - 1];
    switch (p.tag(last)) {
        .ret_node, .ret_load, .ret_err_value => return true,
        .condbr => {
            _ = cleanups.conditionalReturn(p.zir, last) catch return false;
            return true;
        },
        else => return false,
    }
}
