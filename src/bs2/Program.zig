//! One immutable source file. Only reached function bodies are analyzed. This slice
//! supports unsigned functions with up to one argument and namespaces of integer constants.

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

fn tag(p: *const Program, i: Inst.Index) Inst.Tag {
    return p.zir.instructions.items(.tag)[@backingInt(i)];
}

fn data(p: *const Program, i: Inst.Index) Inst.Data {
    return p.zir.instructions.items(.data)[@backingInt(i)];
}

fn result(p: *const Program, body: []const Inst.Index) !Inst.Ref {
    const last = body[body.len - 1];
    return switch (p.tag(last)) {
        .break_inline, .@"break" => p.data(last).@"break".operand,
        else => error.UnsupportedExpression,
    };
}

fn width(ref: Inst.Ref) !ir.Width {
    return switch (ref) {
        .u8_type => .byte,
        .u16_type => .word,
        .u32_type => .dword,
        else => error.UnsupportedSignature,
    };
}

pub const Signature = struct { parameter: ?ir.Width, result: ir.Width };

pub fn function(p: *const Program, name: []const u8) !struct { signature: Signature, body: []const Inst.Index } {
    const decl = p.decls.get(name) orelse return error.UnknownFunction;
    if (p.tree.nodeTag(decl.src_node) != .fn_decl) return error.ExpectedFunction;
    const i = (try p.result(decl.value_body.?)).toIndex() orelse return error.ExpectedFunction;
    if (p.tag(i) != .func) return error.UnsupportedSignature;
    const info = p.zir.getFnInfo(i);
    if (info.total_params_len > 1) return error.UnsupportedSignature;
    var parameter: ?ir.Width = null;
    if (info.total_params_len == 1) {
        const param = info.param_body[0];
        if (p.tag(param) != .param) return error.UnsupportedSignature;
        const ty = p.zir.extraData(Inst.Param, p.data(param).pl_tok.payload_index);
        parameter = try width(try p.result(p.zir.bodySlice(ty.end, ty.data.type.body_len)));
    }
    return .{ .body = info.body, .signature = .{ .parameter = parameter, .result = try width(info.ret_ty_ref) } };
}

fn member(p: *const Program, owner: []const u8, name: []const u8) !?Inst.Declaration.Unwrapped {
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

pub const Read = struct {
    owner: []const u8,
    name: []const u8,
    fact: union(enum) { present: bool, value: u64 },

    pub fn valid(r: Read, p: *const Program) bool {
        const decl = p.member(r.owner, r.name) catch return false;
        return switch (r.fact) {
            .present => |old| old == (decl != null and decl.?.is_pub),
            .value => |old| decl != null and old == (p.value(decl.?) catch return false),
        };
    }
};

fn value(p: *const Program, decl: Inst.Declaration.Unwrapped) !u64 {
    const n = try p.integer(try p.result(decl.value_body orelse return error.UnsupportedExpression));
    if (decl.type_body) |ty| if (!(try width(try p.result(ty))).integer().fits(n)) return error.OutOfRange;
    return n;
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

pub const Expr = union(enum) {
    literal: u64,
    parameter: ?ir.Arithmetic,
    call: struct { target: Target, argument: ?u64, arithmetic: ?ir.Arithmetic = null },
};

pub const Analysis = struct {
    reads: std.ArrayList(Read),
    expr: Expr,
    signature: Signature,
    location: Location,

    pub fn lower(a: Analysis, callee: ?Signature) !ir.Function {
        const f: ir.Function = .{ .result = a.signature.result, .body = switch (a.expr) {
            .literal => |n| .{ .literal = std.math.cast(u32, n) orelse return error.OutOfRange },
            .parameter => |op| .{ .runtime = .{ .source = .parameter, .operand = a.signature.parameter.?, .arithmetic = op } },
            .call => |c| call: {
                const param = callee.?.parameter;
                if ((c.argument == null) != (param == null)) return error.ArgumentCount;
                if (c.argument) |n| if (!param.?.integer().fits(n)) return error.ArgumentOutOfRange;
                break :call .{ .runtime = .{
                    .source = .{ .call = if (c.argument) |n| @intCast(n) else null },
                    .operand = callee.?.result,
                    .arithmetic = c.arithmetic,
                } };
            },
        } };
        try f.validate();
        return f;
    }
};

pub fn analyze(p: *const Program, arena: Allocator, name: []const u8) !Analysis {
    const info = try p.function(name);
    const decl = p.decls.get(name).?;
    const node = decl.src_node;
    var buf: [2]Ast.Node.Index = undefined;
    const statements = p.tree.blockStatements(&buf, p.tree.nodeData(node).node_and_node[1]) orelse return error.UnsupportedBody;
    if (statements.len != 1 or p.tree.nodeTag(statements[0]) != .@"return") return error.UnsupportedBody;
    const operand = p.tree.nodeData(statements[0]).opt_node.unwrap() orelse return error.UnsupportedBody;
    const location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(operand))).?;
    const last = info.body[info.body.len - 1];
    if (p.tag(last) != .ret_node) return error.UnsupportedBody;
    var reads: std.ArrayList(Read) = .empty;
    const expr = try p.expression(arena, p.data(last).un_node.operand, &reads, 0, info.signature.result);
    return .{ .reads = reads, .expr = expr, .signature = info.signature, .location = location };
}

fn declName(p: *const Program, ref: Inst.Ref) ![]const u8 {
    const i = ref.toIndex() orelse return error.ExpectedName;
    return switch (p.tag(i)) {
        .decl_val, .decl_ref => p.data(i).str_tok.get(p.zir),
        else => error.ExpectedName,
    };
}

fn condition(p: *const Program, arena: Allocator, ref: Inst.Ref, reads: *std.ArrayList(Read)) !bool {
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

fn argument(p: *const Program, start: usize, count: u32) !?u64 {
    if (count == 0) return null;
    if (count != 1) return error.UnsupportedSignature;
    // The sole argument body follows its end offset, relative to start.
    const body = p.zir.bodySlice(start + 1, p.zir.extra[start] - 1);
    const n = try p.integer(try p.result(body));
    return n;
}

fn expression(p: *const Program, arena: Allocator, ref: Inst.Ref, reads: *std.ArrayList(Read), depth: u32, expected: ir.Width) !Expr {
    if (depth >= 64) return error.ExpressionTooDeep;
    if (ref == .zero or ref == .one) return .{ .literal = try p.integer(ref) };
    const i = ref.toIndex() orelse return error.UnsupportedExpression;
    const d = p.data(i);
    switch (p.tag(i)) {
        .int => return .{ .literal = d.int },
        .param => return .{ .parameter = null },
        .call => {
            const call = p.zir.extraData(Inst.Call, d.pl_node.payload_index);
            return .{ .call = .{
                .target = .{ .owner = null, .name = try p.declName(call.data.callee) },
                .argument = try p.argument(call.end, call.data.flags.args_len),
            } };
        },
        .field_call => {
            const call = p.zir.extraData(Inst.FieldCall, d.pl_node.payload_index);
            return .{ .call = .{
                .target = .{
                    .owner = try p.declName(call.data.obj_ptr),
                    .name = p.zir.nullTerminatedString(call.data.field_name_start),
                },
                .argument = try p.argument(call.end, call.data.flags.args_len),
            } };
        },
        .add, .sub => {
            const bin = p.zir.extraData(Inst.Bin, d.pl_node.payload_index).data;
            const left = bin.lhs.toIndex() orelse return error.UnsupportedExpression;
            if (p.tag(left) != .call and p.tag(left) != .field_call and p.tag(left) != .param) return error.UnsupportedExpression;
            var lhs = try p.expression(arena, bin.lhs, reads, depth + 1, expected);
            const arithmetic: ir.Arithmetic = .{
                .op = if (p.tag(i) == .add) .add else .sub,
                .rhs = std.math.cast(u32, try p.integer(bin.rhs)) orelse return error.OutOfRange,
            };
            if (lhs == .parameter) lhs.parameter = arithmetic else lhs.call.arithmetic = arithmetic;
            return lhs;
        },
        .field_ptr_load => {
            const field = p.zir.extraData(Inst.Field, d.pl_node.payload_index).data;
            const owner = try p.declName(field.lhs);
            const name = p.zir.nullTerminatedString(field.field_name_start);
            const n = try p.value(try p.member(owner, name) orelse return error.MissingMember);
            try reads.append(arena, .{ .owner = owner, .name = name, .fact = .{ .value = n } });
            return .{ .literal = n };
        },
        .as_node => {
            const cast = p.zir.extraData(Inst.As, d.pl_node.payload_index).data;
            if (try width(cast.dest_type) != expected) return error.UnsupportedType;
            return p.expression(arena, cast.operand, reads, depth + 1, expected);
        },
        .block => {
            const block = p.zir.extraData(Inst.Block, d.pl_node.payload_index);
            const branch = p.zir.bodySlice(block.end, block.data.body_len)[block.data.body_len - 1];
            if (p.tag(branch) != .condbr) return error.UnsupportedExpression;
            const cond = p.zir.extraData(Inst.CondBr, p.data(branch).pl_node.payload_index);
            const b = cond.data;
            const body = if (try p.condition(arena, b.condition, reads)) p.zir.bodySlice(cond.end, b.then_body_len) else p.zir.bodySlice(cond.end + b.then_body_len, b.else_body_len);
            return p.expression(arena, try p.result(body), reads, depth + 1, expected);
        },
        else => return error.UnsupportedExpression,
    }
}
