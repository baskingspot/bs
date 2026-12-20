//! Recover a failed type requirement without evaluating another declaration.
//! Only direct ZIR values and file bindings with known types are evidence.

const std = @import("std");

const aggregate = @import("aggregate");
const Diagnostic = @import("diagnostic").Diagnostic;
const frontend = @import("frontend");
const Ast = frontend.Ast;
const Inst = frontend.Zir.Inst;
const namespace = @import("local_namespace");
const names = @import("names");

const File = @import("Files.zig").File;
const Program = @import("Program.zig");
const Sema = @import("Sema.zig");

const TypeFailure = @This();
file: *const File,
arena: std.mem.Allocator,

fn primitive(ref: Inst.Ref) ?[]const u8 {
    if (@backingInt(ref) > @backingInt(Inst.Ref.noreturn_type)) return null;
    return std.mem.cutSuffix(u8, @tagName(ref), "_type");
}

fn functionIndex(p: *const Program, decl: Program.Decl) ?Inst.Index {
    const func = (p.result(decl.value_body orelse return null) catch return null).toIndexAllowNone() orelse return null;
    return switch (p.tag(func)) {
        .func, .func_inferred, .func_fancy => func,
        else => null,
    };
}

pub fn result(t: TypeFailure, decl: Program.Decl, node: Ast.Node.Index, scope: ?names.Container) !?Diagnostic {
    const p = &t.file.program;
    const info = p.zir.getFnInfo(functionIndex(p, decl) orelse return null);
    const ref = if (info.ret_ty_body.len == 0) info.ret_ty_ref else p.result(info.ret_ty_body) catch return null;
    return t.expression(node, ref, scope);
}

fn function(t: TypeFailure, decl: Program.Decl) !?[]const u8 {
    const p = &t.file.program;
    const func = functionIndex(p, decl) orelse return null;
    if (decl.linkage != .normal) return null;
    const is_inline = Program.generic.isInline(p.zir, func);
    if (!is_inline and !Program.generic.isRegular(p.zir, func)) return null;
    const info = p.zir.getFnInfo(func);
    if (info.total_params_len > Program.max_parameters) return null;
    const params = try t.arena.alloc(names.Function.Param, info.total_params_len);
    var bits = Program.generic.noaliasBits(p.zir, func, info);
    for (info.param_body[0..params.len], params) |param, *slot| {
        const tag = p.tag(param);
        slot.* = .{
            .ty = switch (tag) {
                .param_anytype, .param_anytype_comptime => "anytype",
                .param, .param_comptime => primitive(p.parameterType(param) catch return null) orelse return null,
                else => return null,
            },
            .is_comptime = tag == .param_comptime or tag == .param_anytype_comptime,
            .is_noalias = bits & 1 != 0,
        };
        bits >>= 1;
    }
    const f: names.Function = .{
        .params = params,
        .variadic = false,
        .convention = if (is_inline) "inline" else null,
        .inferred_from = if (info.inferred_error_set) try t.arena.print("{s}.{s}", .{ try t.file.typePrefix(t.arena), p.zir.nullTerminatedString(decl.name) }) else null,
        .result = if (info.ret_ty_is_generic) "anytype" else primitive(info.ret_ty_ref) orelse return null,
    };
    const name = try f.spell(t.arena);
    return name;
}

fn mismatch(t: TypeFailure, node: Ast.Node.Index, expected: []const u8, found: []const u8) !Diagnostic {
    const message = try t.arena.print("expected type '{s}', found '{s}'", .{ expected, found });
    return Sema.sourceDiagnostic(t.file, t.file.program.tree.nodeToSpan(node), .{ .lowering = message });
}

fn expression(t: TypeFailure, node: Ast.Node.Index, operand: Inst.Ref, scope: ?names.Container) !?Diagnostic {
    const p = &t.file.program;
    if (operand == .none) return null;
    const ref = p.typeOperand(operand) catch return null;
    const found: []const u8 = switch (ref) {
        .undef => return Sema.sourceDiagnostic(t.file, p.tree.nodeToSpan(node), .{ .lowering = "use of undefined value here causes illegal behavior" }),
        .null_value => "@TypeOf(null)",
        .bool_true, .bool_false => "bool",
        .zero, .one, .negative_one => "comptime_int",
        else => blk: {
            const i = ref.toIndexAllowNone() orelse return null;
            switch (p.tag(i)) {
                .int, .int_big => break :blk "comptime_int",
                .as_node => {
                    const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
                    if (primitive(cast.operand) == null) return null;
                    _ = Program.Scalar.fromRef(cast.dest_type) catch return null;
                    var buf: [2]Ast.Node.Index = undefined;
                    const args = p.tree.builtinCallParams(&buf, node) orelse return null;
                    if (args.len != 2) return null;
                    const d = try t.mismatch(args[1], primitive(cast.dest_type) orelse return null, "type");
                    return d;
                },
                .decl_val => {
                    const binding = names.lookup(&p.zir, &p.decls, scope, p.data(i).str_tok.get(p.zir)) catch return null;
                    if (binding != .file) return null;
                    const decl = p.decls.values()[binding.file];
                    if (p.isFunctionDecl(decl)) break :blk try t.function(decl) orelse return null;
                    const ty = p.result(decl.type_body orelse return null) catch return null;
                    if (ty == .type_type) return null;
                    break :blk primitive(ty) orelse return null;
                },
                else => return null,
            }
        },
    };
    const diagnostic = try t.mismatch(node, "type", found);
    return diagnostic;
}

pub fn fields(t: TypeFailure, owner: Inst.Index) !?Diagnostic {
    const p = &t.file.program;
    const decl = p.zir.getStructDecl(owner);
    var buf: [2]Ast.Node.Index = undefined;
    const container = p.tree.fullContainerDecl(&buf, decl.src_node) orelse return null;
    const scope: ?names.Container = if (owner == .main_struct_inst) null else .{ .owner = owner, .scope = .file };
    var it = decl.iterateFields();
    for (container.ast.members) |member| {
        const field = p.tree.fullContainerField(member) orelse continue;
        const raw = it.next() orelse return null;
        const ty = field.ast.type_expr.unwrap() orelse continue;
        if (try t.expression(ty, p.result(raw.type_body) catch continue, scope)) |d| return d;
    }
    return null;
}

pub fn initializer(t: TypeFailure, node: Ast.Node.Index, ref: Inst.Ref, scope: ?names.Container) !?Diagnostic {
    const tree = t.file.program.tree;
    var buf: [2]Ast.Node.Index = undefined;
    const ty = if (tree.fullArrayInit(&buf, node)) |a| a.ast.type_expr else if (tree.fullStructInit(&buf, node)) |s| s.ast.type_expr else return null;
    return t.expression(ty.unwrap() orelse return null, ref, scope);
}

pub fn caughtInitializer(t: TypeFailure, condition: Inst.Ref, baseline: Ast.Node.Index, scope: ?names.Container) !?Diagnostic {
    const p = &t.file.program;
    const i = condition.toIndex() orelse return null;
    if (p.tag(i) != .is_non_err) return null;
    const test_data = p.data(i).un_node;
    const site = test_data.src_node.toAbsolute(baseline);
    if (p.tree.nodeTag(site) != .@"catch") return null;
    const value = try aggregate.typedInitializer(&p.zir, test_data.operand.toIndex() orelse return null) orelse return null;
    return t.initializer(p.tree.nodeData(site).node_and_node[0], value.ty, scope);
}

fn fileDecl(p: *const Program, node: Ast.Node.Index) ?Program.Decl {
    if (p.tree.nodeTag(node) != .identifier) return null;
    return p.decls.get(p.tree.tokenSlice(p.tree.nodeMainToken(node)));
}

pub fn call(t: TypeFailure, decl: Program.Decl) !?Diagnostic {
    const p = &t.file.program;
    const tree = p.tree;
    const variable = tree.fullVarDecl(decl.src_node) orelse return null;
    var buf: [1]Ast.Node.Index = undefined;
    const invocation = tree.fullCall(&buf, variable.ast.init_node.unwrap() orelse return null) orelse return null;
    const callee = fileDecl(p, invocation.ast.fn_expr) orelse return null;
    const info = p.zir.getFnInfo(functionIndex(p, callee) orelse return null);
    if (info.total_params_len != invocation.ast.params.len) return null;
    var proto_buf: [1]Ast.Node.Index = undefined;
    const proto = tree.fullFnProto(&proto_buf, callee.src_node) orelse return null;
    var it = proto.iterate(&tree);
    for (invocation.ast.params, info.param_body[0..info.total_params_len]) |arg, inst| {
        const param = it.next() orelse return null;
        if (p.tag(inst) != .param_comptime or (p.parameterType(inst) catch continue) != .type_type) continue;
        const ty = param.type_expr orelse continue;
        var items: [2]Ast.Node.Index = undefined;
        const init = tree.fullStructInit(&items, arg) orelse continue;
        const record = fileDecl(p, init.ast.type_expr.unwrap() orelse continue) orelse continue;
        const owner = namespace.container(&p.zir, record) orelse continue;
        if (p.data(owner).extended.opcode != .struct_decl) continue;
        const name = try t.arena.print("{s}.{s}", .{ try t.file.typePrefix(t.arena), p.zir.nullTerminatedString(record.name) });
        var d = try t.mismatch(arg, "type", name);
        const notes = try t.arena.alloc(Diagnostic.Note, 2);
        notes[0] = Sema.sourceNote(&d, t.file, tree.nodeToSpan(p.zir.getStructDecl(owner).src_node), "struct declared here");
        notes[1] = Sema.sourceNote(&d, t.file, tree.nodeToSpan(ty), "parameter type declared here");
        d.notes = notes;
        return d;
    }
    return null;
}
