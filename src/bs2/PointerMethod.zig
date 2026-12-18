//! Evaluate inline methods on Type.Pointer and Type.Array. A metadata pointer
//! never escapes this frame: only optional scalar bits cross the file boundary.

const std = @import("std");

const Inst = @import("frontend").Zir.Inst;
const names = @import("names");

const Program = @import("Program.zig");

pub const Receiver = struct { kind: enum { Pointer, Array }, child: ?Program.Scalar, sentinel: ?u64 };

const PointerMethod = @This();
const Value = enum { receiver, address, child, optional_child, const_ptr, sentinel_ptr, present, opaque_ptr, typed_ptr, loaded, returned };
p: *const Program,
info: Receiver,
values: [32]struct { ref: Inst.Ref, value: Value },
count: usize,
result: ?u64,

fn get(f: *const PointerMethod, ref: Inst.Ref) ?Value {
    for (f.values[0..f.count]) |entry| if (entry.ref == ref) return entry.value;
    return null;
}

fn run(f: *PointerMethod, body: []const Inst.Index, owner: Inst.Index, depth: usize) error{ UnsupportedSignature, OutOfRange }!Value {
    if (depth > 8) return error.UnsupportedSignature;
    const p = f.p;
    for (body) |i| {
        const d = p.data(i);
        const value: Value = switch (p.tag(i)) {
            .dbg_stmt, .dbg_var_val, .restore_err_ret_index_fn_entry, .restore_err_ret_index_unconditional, .validate_const, .int => continue,
            .ref => if (f.get(d.un_tok.operand) == .receiver) .address else return error.UnsupportedSignature,
            .field_ptr_load => blk: {
                const field = p.zir.extraData(Inst.Field, d.pl_node.payload_index).data;
                if (f.get(field.lhs) != .address) return error.UnsupportedSignature;
                const name = p.zir.nullTerminatedString(field.field_name_start);
                if (std.mem.eql(u8, name, "child")) break :blk .child;
                if (std.mem.eql(u8, name, "sentinel_ptr")) break :blk .sentinel_ptr;
                return error.UnsupportedSignature;
            },
            .optional_type => if (f.get(d.un_node.operand) == .child) .optional_child else return error.UnsupportedSignature,
            .ret_type => .optional_child,
            .ptr_type => blk: {
                const ptr = d.ptr_type;
                if (ptr.size != .one or @as(u8, @bitCast(ptr.flags)) != 0) return error.UnsupportedSignature;
                const elem = p.zir.extraData(Inst.PtrType, ptr.payload_index).data.elem_type;
                if (f.get(elem) != .child) return error.UnsupportedSignature;
                break :blk .const_ptr;
            },
            .block_comptime => blk: {
                const block = p.zir.extraData(Inst.BlockComptime, d.pl_node.payload_index);
                break :blk try f.run(p.zir.bodySlice(block.end, block.data.body_len), i, depth + 1);
            },
            .block => try f.run(p.blockBody(i), i, depth + 1),
            .break_inline, .@"break" => {
                if ((p.exitTarget(i, p.tag(i)) catch return error.UnsupportedSignature) != owner) return error.UnsupportedSignature;
                return f.get(d.@"break".operand) orelse error.UnsupportedSignature;
            },
            .is_non_null => if (f.get(d.un_node.operand) == .sentinel_ptr) .present else return error.UnsupportedSignature,
            .condbr => {
                const branch = p.zir.extraData(Inst.CondBr, d.pl_node.payload_index);
                if (f.get(branch.data.condition) != .present) return error.UnsupportedSignature;
                const selected = if (f.info.sentinel != null) p.zir.bodySlice(branch.end, branch.data.then_body_len) else p.zir.bodySlice(branch.end + branch.data.then_body_len, branch.data.else_body_len);
                return f.run(selected, owner, depth + 1);
            },
            .optional_payload_unsafe => if (f.info.sentinel != null and f.get(d.un_node.operand) == .sentinel_ptr) .opaque_ptr else return error.UnsupportedSignature,
            .extended => blk: {
                const flags: Inst.FullPtrCastFlags = .{ .ptr_cast = true, .align_cast = true };
                if (d.extended.opcode != .ptr_cast_full or d.extended.small != @as(u5, @bitCast(flags))) return error.UnsupportedSignature;
                const cast = p.zir.extraData(Inst.BinNode, d.extended.operand).data;
                if (f.get(cast.lhs) != .const_ptr or f.get(cast.rhs) != .opaque_ptr) return error.UnsupportedSignature;
                break :blk .typed_ptr;
            },
            .as_node => blk: {
                const cast = p.zir.extraData(Inst.As, d.pl_node.payload_index).data;
                if (f.get(cast.dest_type) != .const_ptr or f.get(cast.operand) != .typed_ptr) return error.UnsupportedSignature;
                break :blk .typed_ptr;
            },
            .deref => if (f.get(d.un_node.operand) == .typed_ptr) .loaded else return error.UnsupportedSignature,
            .ret_node => {
                const ref = d.un_node.operand;
                if (ref == .null_value) return .returned;
                if (f.get(ref) == .loaded) {
                    f.result = f.info.sentinel.?;
                    return .returned;
                }
                const n = p.integer(ref) catch return error.UnsupportedSignature;
                const child = f.info.child orelse return error.UnsupportedSignature;
                if (child != .integer) return error.UnsupportedSignature;
                if (!child.integer.fits(n)) return error.OutOfRange;
                f.result = @truncate(@as(u128, @bitCast(n)));
                return .returned;
            },
            else => return error.UnsupportedSignature,
        };
        if (value == .returned) return value;
        if (f.count == f.values.len) return error.UnsupportedSignature;
        f.values[f.count] = .{ .ref = i.toRef(), .value = value };
        f.count += 1;
    }
    return error.UnsupportedSignature;
}

fn publicValue(p: *const Program, decl: Program.Decl) !Inst.Index {
    try p.checkDecl(decl);
    if (!decl.is_pub) return error.PrivateFunction;
    if (decl.kind != .@"const" or decl.type_body != null or decl.linkage != .normal) return error.UnsupportedDeclaration;
    const body = decl.value_body orelse return error.UnsupportedDeclaration;
    if (body.len != 2 or try p.result(body) != body[0].toRef()) return error.UnsupportedDeclaration;
    return body[0];
}

pub fn call(p: *const Program, decl: Program.Decl, member: []const u8, receiver: Receiver) !?u64 {
    const ty = try publicValue(p, decl);
    if (p.tag(ty) != .extended or p.data(ty).extended.opcode != .union_decl) return error.ExpectedNamespace;
    const nested = try names.findMember(&p.zir, .local, p.zir.getUnionDecl(ty).decls, @tagName(receiver.kind)) orelse return error.MissingMember;
    const owner = try publicValue(p, p.zir.getDeclaration(nested));
    if (p.tag(owner) != .extended or p.data(owner).extended.opcode != .struct_decl) return error.ExpectedNamespace;
    const idx = try names.findMember(&p.zir, .local, p.zir.getStructDecl(owner).decls, member) orelse return error.UnknownFunction;
    const method = p.zir.getDeclaration(idx);
    try p.checkDecl(method);
    if (!method.is_pub) return error.PrivateFunction;
    if (method.linkage != .normal or method.kind != .@"const" or method.type_body != null) return error.ExpectedFunction;
    const definition = method.value_body orelse return error.ExpectedFunction;
    if (definition.len != 3 or try p.result(definition) != definition[1].toRef()) return error.UnsupportedSignature;
    const func = definition[1];
    if (!Program.generic.isInline(p.zir, func)) return error.UnsupportedSignature;
    const info = p.zir.getFnInfo(func);
    if (info.total_params_len != 1) return error.UnsupportedSignature;
    const param = info.param_body[0];
    if (param != definition[0] or p.tag(param) != .param_comptime) return error.UnsupportedSignature;
    const arg = p.zir.extraData(Inst.Param, p.data(param).pl_tok.payload_index);
    const body = p.zir.bodySlice(arg.end, arg.data.type.body_len);
    if (body.len != 2 or !std.mem.eql(u8, try p.declName(try p.result(body)), @tagName(receiver.kind))) return error.UnsupportedSignature;
    var f: PointerMethod = .{ .p = p, .info = receiver, .values = undefined, .count = 1, .result = null };
    f.values[0] = .{ .ref = param.toRef(), .value = .receiver };
    if (try f.run(info.ret_ty_body, func, 0) != .optional_child) return error.UnsupportedSignature;
    if (try f.run(info.body, func, 0) != .returned) return error.UnsupportedSignature;
    return f.result;
}
