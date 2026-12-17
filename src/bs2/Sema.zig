//! Lower one function in evaluation order. The scratch arena owns all
//! intermediate values. Bindings borrow names from this revision's files.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Reason = @import("diagnostic").Reason;
const frontend = @import("frontend");
const Ast = frontend.Ast;
const Inst = frontend.Zir.Inst;
const ir = @import("ir");
const Location = @import("source").Location;

const Files = @import("Files.zig");
const Program = @import("Program.zig");

const Sema = @This();
const Operand = union(enum) { literal: u64, value: ir.Ref };
pub const Dependency = struct { target: Program.Target, signature: Program.Signature };
const Binding = struct { dependency: Dependency, decl: Files.Decl };

arena: Allocator,
files: *const Files,
file: *const Files.File,
values: std.ArrayList(ir.Value),
bindings: std.ArrayList(Binding),
reads: std.ArrayList(Program.Read),
locals: std.AutoHashMapUnmanaged(Inst.Ref, Operand),
location: Location,
reason: ?Reason,

pub fn init(arena: Allocator, files: *const Files, file: *const Files.File) Sema {
    return .{ .arena = arena, .files = files, .file = file, .values = .empty, .bindings = .empty, .reads = .empty, .locals = .empty, .location = undefined, .reason = null };
}

fn bind(s: *Sema, name: Program.Target) !Program.Signature {
    var target = name;
    const decl = try s.files.bind(s.file, &target);
    const sig = (try decl.file.program.function(target.name)).signature;
    try s.bindings.append(s.arena, .{ .dependency = .{ .target = target, .signature = sig }, .decl = decl });
    return sig;
}

pub fn replay(s: *Sema, previous: []const Dependency) !bool {
    try s.bindings.ensureTotalCapacityPrecise(s.arena, previous.len);
    for (previous) |old| {
        const signature = try s.bind(old.target);
        if (!std.meta.eql(old.signature, signature)) {
            s.bindings.clearRetainingCapacity();
            return false;
        }
    }
    return true;
}

pub fn analyze(s: *Sema, name: []const u8) !ir.Function {
    const p = &s.file.program;
    const info = try p.function(name);
    const node = p.decls.get(name).?.src_node;
    var buf: [2]Ast.Node.Index = undefined;
    const statements = p.tree.blockStatements(&buf, p.tree.nodeData(node).node_and_node[1]) orelse return error.UnsupportedBody;
    if (statements.len == 0) return error.UnsupportedBody;
    const ret = statements[statements.len - 1];
    if (p.tree.nodeTag(ret) != .@"return") return error.UnsupportedBody;
    const operand = p.tree.nodeData(ret).opt_node.unwrap() orelse return error.UnsupportedBody;
    const last = info.body[info.body.len - 1];
    if (p.tag(last) != .ret_node) return error.UnsupportedBody;
    if (info.signature.parameter) |width| _ = try s.add(.{ .width = width, .kind = .parameter });

    // A local is evaluated once, even when its last use is in a branch
    // discarded at comptime. Later uses refer to the same ZIR operand.
    var count: usize = 0;
    if (statements.len > 1) for (info.body) |inst| {
        if (p.tag(inst) != .dbg_var_val) continue;
        if (count >= statements.len - 1) return error.UnsupportedBody;
        const stmt = statements[count];
        count += 1;
        if (p.tree.nodeTag(stmt) != .simple_var_decl) return error.UnsupportedBody;
        const local = p.tree.simpleVarDecl(stmt);
        if (p.tree.tokenTag(local.ast.mut_token) != .keyword_const or local.ast.type_node != .none or local.comptime_token != null) return error.UnsupportedBody;
        s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(local.ast.init_node.unwrap().?))).?;
        const ref = p.data(inst).str_op.operand;
        const initializer = try s.expression(ref, 0);
        try s.locals.put(s.arena, ref, initializer);
    };
    if (count != statements.len - 1) return error.UnsupportedBody;
    s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(operand))).?;
    var ref = p.data(last).un_node.operand;
    const branch = try s.returnBranch(&ref, info.signature.result);
    const result = try s.coerce(try s.expression(ref, 0), info.signature.result);
    return s.finish(result, info.signature.result, branch);
}

fn finish(s: *Sema, result: ir.Ref, width: ir.Width, branch: ?ir.Branch) !ir.Function {
    const f: ir.Function = .{ .values = s.values.items, .ret = result, .result = width, .branch = branch };
    try f.validate();
    return f;
}

// The first test ABI returns one status byte. Accept only complete test
// bodies whose effects we can preserve, including the implicit void return.
pub fn analyzeTest(s: *Sema, decl: Inst.Declaration.Unwrapped) !ir.Function {
    const p = &s.file.program;
    s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(decl.src_node))).?;
    const func = (try p.result(decl.value_body.?)).toIndex() orelse return error.UnsupportedTest;
    if (p.tag(func) != .func) return error.UnsupportedTest;
    const all = p.zir.getFnInfo(func).body;
    if (all.len < 2 or p.tag(all[all.len - 1]) != .ret_implicit or p.tag(all[all.len - 2]) != .restore_err_ret_index_unconditional) return error.UnsupportedTest;
    const body = all[0 .. all.len - 2];
    const ok = try s.coerce(.{ .literal = 0 }, .byte);
    if (body.len == 0) return s.finish(ok, .byte, null);
    if (body.len < 2 or p.tag(body[0]) != .dbg_stmt) return error.UnsupportedTest;
    if (body.len == 3 and p.tag(body[1]) == .restore_err_ret_index_unconditional and p.tag(body[2]) == .ret_node and p.data(body[2]).un_node.operand == .void_value) return s.finish(ok, .byte, null);
    if (body.len == 2 and p.tag(body[1]) == .ret_err_value) return s.finish(try s.testError(body[1]), .byte, null);
    if (body.len != 3 or p.tag(body[1]) != .block or p.tag(body[2]) != .ensure_result_used or p.data(body[2]).un_node.operand.toIndex() != body[1]) return error.UnsupportedTest;
    const cond = try p.conditional(body[1]);
    if (cond.yes.len != 2 or p.tag(cond.yes[0]) != .dbg_stmt or p.tag(cond.yes[1]) != .ret_err_value or
        cond.no.len != 1 or try p.result(cond.no) != .void_value) return error.UnsupportedTest;
    const failure = try s.testError(cond.yes[1]);
    switch (try s.comparison(cond.condition)) {
        .known => |yes| return s.finish(if (yes) failure else ok, .byte, null),
        .runtime => |cmp| return s.finish(ok, .byte, try cmp.split(failure, s.values.items.len)),
    }
}

fn testError(s: *Sema, inst: Inst.Index) !ir.Ref {
    const p = &s.file.program;
    const skip = std.mem.eql(u8, p.data(inst).str_tok.get(p.zir), "SkipZigTest");
    return s.coerce(.{ .literal = if (skip) 2 else 1 }, .byte);
}

fn commonWidth(s: *const Sema, lhs: Operand, rhs: Operand) ?ir.Width {
    const left = if (lhs == .value) @backingInt(s.values.items[lhs.value].width) else 0;
    const right = if (rhs == .value) @backingInt(s.values.items[rhs.value].width) else 0;
    return if (left == 0 and right == 0) null else @fromBackingInt(@max(left, right));
}

// Only the outermost return can split control flow. Both arms are checked,
// but each execution reaches just one. Leave the final arm in ref.
fn returnBranch(s: *Sema, ref: *Inst.Ref, result: ir.Width) !?ir.Branch {
    const p = &s.file.program;
    const i = ref.toIndex() orelse return null;
    if (p.tag(i) != .block) return null;
    const cond = try p.conditional(i);
    if (p.tag(cond.condition.toIndex() orelse return error.UnsupportedCondition) == .has_decl) return null;
    switch (try s.comparison(cond.condition)) {
        .known => |yes| {
            ref.* = try p.result(if (yes) cond.yes else cond.no);
            return null;
        },
        .runtime => |cmp| {
            const yes = try s.coerce(try s.expression(try p.result(cond.yes), 1), result);
            ref.* = try p.result(cond.no);
            return try cmp.split(yes, s.values.items.len);
        },
    }
}

const Comparison = union(enum) {
    known: bool,
    runtime: RuntimeComparison,
};

const RuntimeComparison = struct {
    op: std.math.CompareOperator,
    lhs: ir.Ref,
    rhs: ir.Ref,
    start: ir.Ref,

    fn split(c: RuntimeComparison, yes: ir.Ref, end: usize) !ir.Branch {
        return .{ .op = c.op, .lhs = c.lhs, .rhs = c.rhs, .then_start = c.start, .then_ret = yes, .else_start = std.math.cast(ir.Ref, end) orelse return error.FunctionTooLarge };
    }
};

fn comparison(s: *Sema, condition: Inst.Ref) !Comparison {
    const p = &s.file.program;
    const cmp = condition.toIndex() orelse return error.UnsupportedCondition;
    const op: std.math.CompareOperator = switch (p.tag(cmp)) {
        .cmp_eq => .eq,
        .cmp_neq => .neq,
        .cmp_lt => .lt,
        .cmp_lte => .lte,
        .cmp_gt => .gt,
        .cmp_gte => .gte,
        else => return error.UnsupportedCondition,
    };
    const bin = p.zir.extraData(Inst.Bin, p.data(cmp).pl_node.payload_index).data;
    const lhs = try s.expression(bin.lhs, 1);
    const rhs = try s.expression(bin.rhs, 1);
    const width = s.commonWidth(lhs, rhs) orelse return .{ .known = std.math.compare(lhs.literal, op, rhs.literal) };
    const left = try s.coerce(lhs, width);
    const right = try s.coerce(rhs, width);
    const start = std.math.cast(ir.Ref, s.values.items.len) orelse return error.FunctionTooLarge;
    return .{ .runtime = .{ .op = op, .lhs = left, .rhs = right, .start = start } };
}

fn add(s: *Sema, value: ir.Value) !ir.Ref {
    const ref = std.math.cast(ir.Ref, s.values.items.len) orelse return error.FunctionTooLarge;
    try s.values.append(s.arena, value);
    return ref;
}

fn coerce(s: *Sema, operand: Operand, to: ir.Width) !ir.Ref {
    switch (operand) {
        .literal => |n| {
            if (!to.integer().fits(n)) {
                s.reason = .{ .out_of_range = .{ .value = n, .bits = @backingInt(to) } };
                return error.OutOfRange;
            }
            return s.add(.{ .width = to, .kind = .{ .constant = @intCast(n) } });
        },
        .value => |ref| {
            const from = s.values.items[ref].width;
            if (from == to) return ref;
            if (!from.integer().canCoerceTo(to.integer())) {
                s.reason = .{ .narrowing = .{ .from = @backingInt(from), .to = @backingInt(to) } };
                return error.NarrowingReturn;
            }
            return s.add(.{ .width = to, .kind = .{ .widen = ref } });
        },
    }
}

fn expression(s: *Sema, ref: Inst.Ref, depth: u32) anyerror!Operand {
    if (depth >= 64) return error.ExpressionTooDeep;
    if (s.locals.get(ref)) |local| return local;
    if (ref == .zero or ref == .one) return .{ .literal = @intFromBool(ref == .one) };
    if (ref == .zero_u8 or ref == .one_u8) return .{ .value = try s.add(.{ .width = .byte, .kind = .{ .constant = @intFromBool(ref == .one_u8) } }) };
    const p = &s.file.program;
    const i = ref.toIndex() orelse return error.UnsupportedExpression;
    const d = p.data(i);
    switch (p.tag(i)) {
        .int => return .{ .literal = d.int },
        .param => return .{ .value = 0 },
        .call, .field_call => {
            var target: Program.Target = undefined;
            const arg = if (p.tag(i) == .call) direct: {
                const call = p.zir.extraData(Inst.Call, d.pl_node.payload_index);
                target = .{ .owner = null, .name = try p.declName(call.data.callee) };
                break :direct try p.argument(call.end, call.data.flags.args_len);
            } else field: {
                const call = p.zir.extraData(Inst.FieldCall, d.pl_node.payload_index);
                target = .{ .owner = try p.declName(call.data.obj_ptr), .name = p.zir.nullTerminatedString(call.data.field_name_start) };
                break :field try p.argument(call.end, call.data.flags.args_len);
            };
            const input = if (arg) |a| try s.expression(a, depth + 1) else null;
            const sig = try s.bind(target);
            if ((input == null) != (sig.parameter == null)) {
                s.reason = .{ .argument_count = sig.parameter != null };
                return error.ArgumentCount;
            }
            const argument = if (input) |v| s.coerce(v, sig.parameter.?) catch |err| {
                if (err == error.OutOfRange) return error.ArgumentOutOfRange;
                return err;
            } else null;
            return .{ .value = try s.add(.{ .width = sig.result, .kind = .{ .call = argument } }) };
        },
        .add, .sub => {
            const bin = p.zir.extraData(Inst.Bin, d.pl_node.payload_index).data;
            const lhs = try s.expression(bin.lhs, depth + 1);
            const rhs = try s.expression(bin.rhs, depth + 1);
            const op: ir.Op = if (p.tag(i) == .add) .add else .sub;
            const width = s.commonWidth(lhs, rhs) orelse {
                const n = if (op == .add) try std.math.add(u64, lhs.literal, rhs.literal) else try std.math.sub(u64, lhs.literal, rhs.literal);
                return .{ .literal = n };
            };
            const l = try s.coerce(lhs, width);
            const r = try s.coerce(rhs, width);
            return .{ .value = try s.add(.{ .width = width, .kind = .{ .binary = .{ .op = op, .lhs = l, .rhs = r } } }) };
        },
        .field_ptr_load => {
            const field = p.zir.extraData(Inst.Field, d.pl_node.payload_index).data;
            const owner = try p.declName(field.lhs);
            const name = p.zir.nullTerminatedString(field.field_name_start);
            const n = try p.value(try p.member(owner, name) orelse return error.MissingMember);
            try s.reads.append(s.arena, .{ .owner = owner, .name = name, .fact = .{ .value = n } });
            if (n.ty) |ty| return .{ .value = try s.coerce(.{ .literal = n.number }, ty) };
            return .{ .literal = n.number };
        },
        .as_node => {
            const cast = p.zir.extraData(Inst.As, d.pl_node.payload_index).data;
            const value = try s.expression(cast.operand, depth + 1);
            return .{ .value = try s.coerce(value, try Program.width(cast.dest_type)) };
        },
        .block => {
            const cond = try p.conditional(i);
            const body = if (try p.condition(s.arena, cond.condition, &s.reads)) cond.yes else cond.no;
            return s.expression(try p.result(body), depth + 1);
        },
        else => return error.UnsupportedExpression,
    }
}
