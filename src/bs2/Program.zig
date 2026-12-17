//! One immutable source file. Only reached function bodies are analyzed. This slice
//! supports unsigned functions with register arguments and namespaces of integer constants.

const std = @import("std");
const Allocator = std.mem.Allocator;

const frontend = @import("frontend");
const Ast = frontend.Ast;
const Zir = frontend.Zir;
const Inst = Zir.Inst;
const ir = @import("ir");
const LineIndex = @import("source").LineIndex;
const Location = @import("source").Location;

const Program = @This();

tree: Ast,
lines: LineIndex,
zir: Zir,
decls: std.array_hash_map.String(Inst.Declaration.Unwrapped),
imports: []const []const u8,

/// Let the frontend free temporary buffers as it goes. Only the declaration
/// and import indexes live in the same arena as the source.
pub fn parse(gpa: Allocator, arena: Allocator, source: [:0]const u8, failure: *Location) !Program {
    const lines = try LineIndex.init(arena, source);
    var tree = try Ast.parse(gpa, source, .{ .language = .newest });
    errdefer tree.deinit(gpa);
    if (tree.errors.len != 0) {
        const first = tree.errors[0];
        failure.* = lines.location(tree.tokenStart(first.token) + tree.errorOffset(first)).?;
        return error.Syntax;
    }
    var zir = try frontend.AstGen.generate(gpa, tree);
    errdefer zir.deinit(gpa);
    if (zir.hasCompileErrors()) {
        const errors = zir.extraData(Inst.CompileErrors, zir.extra[@backingInt(Zir.ExtraIndex.compile_errors)]);
        const first = zir.extraData(Inst.CompileErrors.Item, errors.end).data;
        const token = if (first.node.unwrap()) |node| tree.nodeMainToken(node) else first.token.unwrap().?;
        failure.* = lines.location(tree.tokenStart(token) + first.byte_offset).?;
        return error.Lowering;
    }
    var p: Program = .{ .tree = tree, .lines = lines, .zir = zir, .decls = .empty, .imports = &.{} };
    const index = zir.extra[@backingInt(Zir.ExtraIndex.imports)];
    if (index != 0) {
        const header = zir.extraData(Inst.Imports, index);
        const imports = try arena.alloc([]const u8, header.data.imports_len);
        var cursor = header.end;
        for (imports) |*path| {
            const item = zir.extraData(Inst.Imports.Item, cursor);
            path.* = zir.nullTerminatedString(item.data.name);
            cursor = item.end;
        }
        p.imports = imports;
    }
    const decls = zir.getStructDecl(.main_struct_inst).decls;
    try p.decls.ensureTotalCapacity(arena, decls.len);
    for (decls) |i| {
        const decl = zir.getDeclaration(i);
        switch (decl.kind) {
            .unnamed_test, .@"test", .decltest => continue,
            else => {},
        }
        if (decl.kind != .@"const" or decl.name == .empty or decl.linkage == .@"extern" or
            decl.align_body != null or decl.addrspace_body != null or decl.linksection_body != null) return error.UnsupportedDeclaration;
        const name = zir.nullTerminatedString(decl.name);
        if (std.mem.findScalar(u8, name, ':') != null) return error.UnsupportedName;
        const slot = p.decls.getOrPutAssumeCapacity(name);
        if (slot.found_existing) return error.DuplicateName;
        slot.value_ptr.* = decl;
        // AstGen anchors a function declaration at its prototype. Include
        // the definition in source comparisons or body edits look unchanged.
        if (decl.value_body) |body| {
            if ((p.result(body) catch continue).toIndex()) |v| {
                if (p.tag(v) == .func) slot.value_ptr.src_node = p.data(v).pl_node.src_node.toAbsolute(decl.src_node);
            }
        }
    }
    return p;
}

pub fn deinit(p: *Program, gpa: Allocator) void {
    p.zir.deinit(gpa);
    p.tree.deinit(gpa);
    p.* = undefined;
}

pub fn tag(p: *const Program, i: Inst.Index) Inst.Tag {
    return p.zir.instructions.items(.tag)[@backingInt(i)];
}

pub fn data(p: *const Program, i: Inst.Index) Inst.Data {
    return p.zir.instructions.items(.data)[@backingInt(i)];
}

pub fn result(p: *const Program, body: []const Inst.Index) !Inst.Ref {
    const last = body[body.len - 1];
    return switch (p.tag(last)) {
        .break_inline, .@"break" => p.data(last).@"break".operand,
        else => error.UnsupportedExpression,
    };
}

pub fn width(ref: Inst.Ref) !ir.Width {
    return switch (ref) {
        .u8_type => .byte,
        .u16_type => .word,
        .u32_type => .dword,
        .u64_type, .usize_type => .qword,
        else => error.UnsupportedSignature,
    };
}

pub const Scalar = union(enum) {
    boolean,
    integer: ir.Width,

    fn fromRef(ref: Inst.Ref) !Scalar {
        return if (ref == .bool_type) .boolean else .{ .integer = try width(ref) };
    }

    pub fn storage(ty: Scalar) ir.Width {
        return if (ty == .boolean) .byte else ty.integer;
    }
};

pub const Signature = struct {
    parameters: [ir.max_arguments]Scalar,
    count: u8,
    result: Scalar,
};

pub fn function(p: *const Program, name: []const u8) !struct { signature: Signature, params: []const Inst.Index, body: []const Inst.Index } {
    const decl = p.decls.get(name) orelse return error.UnknownFunction;
    if (p.tree.nodeTag(decl.src_node) != .fn_decl) return error.ExpectedFunction;
    const i = (try p.result(decl.value_body.?)).toIndex() orelse return error.ExpectedFunction;
    if (p.tag(i) != .func) return error.UnsupportedSignature;
    const info = p.zir.getFnInfo(i);
    if (info.total_params_len > ir.max_arguments) return error.UnsupportedSignature;
    const params = info.param_body[0..info.total_params_len];
    var sig: Signature = .{ .parameters = @splat(.boolean), .count = @intCast(info.total_params_len), .result = try Scalar.fromRef(info.ret_ty_ref) };
    for (params, 0..) |param, index| {
        if (p.tag(param) != .param) return error.UnsupportedSignature;
        const ty = p.zir.extraData(Inst.Param, p.data(param).pl_tok.payload_index);
        sig.parameters[index] = try Scalar.fromRef(try p.result(p.zir.bodySlice(ty.end, ty.data.type.body_len)));
    }
    return .{ .body = info.body, .params = params, .signature = sig };
}

pub fn member(p: *const Program, owner: []const u8, name: []const u8) !?Inst.Declaration.Unwrapped {
    const ns = p.decls.get(owner) orelse return error.UnknownNamespace;
    const i = (try p.result(ns.value_body orelse return error.ExpectedNamespace)).toIndex() orelse return error.ExpectedNamespace;
    if (p.tag(i) != .extended or p.data(i).extended.opcode != .struct_decl) return error.ExpectedNamespace;
    const container = p.zir.getStructDecl(i);
    if (container.field_names.len != 0) return error.UnsupportedDeclaration;
    var found: ?Inst.Declaration.Unwrapped = null;
    for (container.decls) |idx| {
        const decl = p.zir.getDeclaration(idx);
        if (decl.kind != .@"const" or decl.linkage != .normal) return error.UnsupportedDeclaration;
        if (!std.mem.eql(u8, p.zir.nullTerminatedString(decl.name), name)) continue;
        if (found != null) return error.DuplicateName;
        found = decl;
    }
    return found;
}

fn integer(p: *const Program, ref: Inst.Ref) !u64 {
    switch (ref) {
        .zero => return 0,
        .one => return 1,
        else => {},
    }
    const i = ref.toIndex() orelse return error.UnsupportedExpression;
    if (p.tag(i) != .int) return error.UnsupportedExpression;
    return p.data(i).int;
}

pub const Constant = struct { number: u64, ty: ?ir.Width };

pub const Read = struct {
    owner: []const u8,
    name: []const u8,
    fact: union(enum) { present: bool, value: Constant },

    pub fn valid(r: Read, p: *const Program) bool {
        const decl = p.member(r.owner, r.name) catch return false;
        return switch (r.fact) {
            .present => |old| old == (decl != null and decl.?.is_pub),
            .value => |old| decl != null and std.meta.eql(old, p.value(decl.?) catch return false),
        };
    }
};

pub fn value(p: *const Program, decl: Inst.Declaration.Unwrapped) !Constant {
    const n = try p.integer(try p.result(decl.value_body orelse return error.UnsupportedExpression));
    const ty = if (decl.type_body) |body| try width(try p.result(body)) else null;
    if (ty) |w| if (!w.integer().fits(n)) return error.OutOfRange;
    return .{ .number = n, .ty = ty };
}

/// A direct call reads the callee's signature, never its body. Its symbol
/// also names the body that must be demanded even on a cache hit.
pub const Target = struct { owner: ?[]const u8, name: []const u8 };

pub fn importPath(p: *const Program, owner: []const u8) ![]const u8 {
    const decl = p.decls.get(owner) orelse return error.UnknownNamespace;
    const ref = try p.result(decl.value_body orelse return error.ExpectedNamespace);
    const i = ref.toIndex() orelse return error.ExpectedNamespace;
    if (p.tag(i) != .import or decl.type_body != null) return error.ExpectedNamespace;
    const imp = p.zir.extraData(Inst.Import, p.data(i).pl_tok.payload_index).data;
    return p.zir.nullTerminatedString(imp.path);
}

pub fn declName(p: *const Program, ref: Inst.Ref) ![]const u8 {
    const i = ref.toIndex() orelse return error.ExpectedName;
    return switch (p.tag(i)) {
        .decl_val, .decl_ref => p.data(i).str_tok.get(p.zir),
        else => error.ExpectedName,
    };
}

fn blockBody(p: *const Program, i: Inst.Index) []const Inst.Index {
    const block = p.zir.extraData(Inst.Block, p.data(i).pl_node.payload_index);
    return p.zir.bodySlice(block.end, block.data.body_len);
}

pub fn assignment(p: *const Program, node: Ast.Node.Index) bool {
    return switch (p.tree.nodeTag(node)) {
        .assign, .assign_add, .assign_sub, .assign_mul, .assign_add_wrap, .assign_sub_wrap, .assign_mul_wrap, .assign_add_sat, .assign_sub_sat, .assign_mul_sat, .assign_div, .assign_mod, .assign_bit_and, .assign_bit_or, .assign_bit_xor => true,
        else => false,
    };
}

pub fn storeOperands(p: *const Program, inst: Inst.Index) Inst.Bin {
    return p.zir.extraData(Inst.Bin, p.data(inst).pl_node.payload_index).data;
}

pub fn returnGuard(p: *const Program, stmt: Ast.Node.Index) bool {
    if (p.tree.nodeTag(stmt) != .if_simple) return false;
    const guard = p.tree.ifSimple(stmt);
    if (guard.payload_token != null) return false;
    return switch (p.tree.nodeTag(guard.ast.then_expr)) {
        .@"return", .unreachable_literal => true,
        else => false,
    };
}

pub fn loopUpdates(p: *const Program, i: Inst.Index, stmt: Ast.Node.Index) !struct { condition_ref: Inst.Ref, parts: [2][]const Inst.Index } {
    const loop = p.tree.fullWhile(stmt) orelse return error.UnsupportedBody;
    if (loop.inline_token != null or loop.payload_token != null or loop.ast.else_expr != .none) return error.UnsupportedBody;
    var buf: [2]Ast.Node.Index = undefined;
    const expr = loop.ast.then_expr;
    const cont = loop.ast.cont_expr.unwrap();
    const stmts = p.tree.blockStatements(&buf, expr) orelse &.{expr};
    const body = p.blockBody(i);
    if (body.len != 2 or p.tag(body[0]) != .block or p.tag(body[1]) != .repeat) return error.UnsupportedBody;
    const cond = try p.conditional(body[0]);
    if (cond.yes.len == 0 or p.tag(cond.yes[0]) != .block or cond.no.len != 1 or try p.result(cond.no) != .void_value) return error.UnsupportedBody;
    // The continue expression appears before the body in source order,
    // but its instructions follow the body block on the true edge.
    const parts = [2][]const Inst.Index{ p.blockBody(cond.yes[0]), cond.yes[1..] };
    const nodes = [2][]const Ast.Node.Index{ stmts, if (cont) |step| &.{step} else &.{} };
    for (parts, nodes) |instructions, statements| {
        var n: usize = 0;
        for (instructions) |inst| {
            if (p.tag(inst) != .store_node and p.tag(inst) != .dbg_var_val and p.tag(inst) != .ensure_result_used) continue;
            if (n == statements.len) return error.UnsupportedBody;
            const node = statements[n];
            if (p.tag(inst) == .store_node) {
                if (!p.assignment(node)) return error.UnsupportedBody;
            } else if (p.tag(inst) == .ensure_result_used) {
                if (!p.returnGuard(node)) return error.UnsupportedBody;
            } else {
                if (p.tree.nodeTag(node) != .simple_var_decl) return error.UnsupportedBody;
                const local = p.tree.simpleVarDecl(node);
                if (p.tree.tokenTag(local.ast.mut_token) != .keyword_const or local.comptime_token != null) return error.UnsupportedBody;
            }
            n += 1;
        }
        if (n != statements.len) return error.UnsupportedBody;
    }
    return .{ .condition_ref = cond.condition, .parts = parts };
}

pub fn conditional(p: *const Program, i: Inst.Index) !struct { condition: Inst.Ref, yes: []const Inst.Index, no: []const Inst.Index } {
    const body = p.blockBody(i);
    if (body.len == 0) return error.UnsupportedExpression;
    const branch = body[body.len - 1];
    if (p.tag(branch) != .condbr) return error.UnsupportedExpression;
    const cond = p.zir.extraData(Inst.CondBr, p.data(branch).pl_node.payload_index);
    return .{
        .condition = cond.data.condition,
        .yes = p.zir.bodySlice(cond.end, cond.data.then_body_len),
        .no = p.zir.bodySlice(cond.end + cond.data.then_body_len, cond.data.else_body_len),
    };
}

pub fn condition(p: *const Program, arena: Allocator, ref: Inst.Ref, reads: *std.ArrayList(Read)) !bool {
    const i = ref.toIndex() orelse return error.UnsupportedCondition;
    if (p.tag(i) != .has_decl) return error.UnsupportedCondition;
    const bin = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data;
    const lhs = bin.lhs.toIndex() orelse return error.ExpectedNamespace;
    const rhs = bin.rhs.toIndex() orelse return error.ExpectedName;
    if (p.tag(lhs) != .block_comptime or p.tag(rhs) != .str) return error.UnsupportedCondition;
    const block = p.zir.extraData(Inst.BlockComptime, p.data(lhs).pl_node.payload_index);
    const owner = try p.declName(try p.result(p.zir.bodySlice(block.end, block.data.body_len)));
    const name = p.data(rhs).str.get(p.zir);
    const decl = try p.member(owner, name);
    const present = decl != null and decl.?.is_pub;
    try reads.append(arena, .{ .owner = owner, .name = name, .fact = .{ .present = present } });
    return present;
}

pub fn arguments(p: *const Program, start: usize, count: u32, buf: *[ir.max_arguments]Inst.Ref) ![]const Inst.Ref {
    if (count > buf.len) return error.UnsupportedSignature;
    var offset = count;
    for (p.zir.extra[start..][0..count], 0..) |end, i| {
        buf[i] = try p.result(p.zir.bodySlice(start + offset, end - offset));
        offset = end;
    }
    return buf[0..count];
}
