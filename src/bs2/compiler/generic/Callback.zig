//! A direct `*const fn` type in successful Zig 0.17.1 AstGen output.
//! Program resolves the operands in their original file and checks the
//! signature, including the noalias constraints and any error union.

const std = @import("std");

const Zir = @import("frontend").Zir;
const names = @import("names");

const generic = @import("root.zig");

const Callback = @This();
const Inst = Zir.Inst;

params: []const Parameter,
result: Inst.Ref,
noalias_bits: u32,
c_convention: bool,
alignment: ?Inst.Ref,
alignment_body: []const Inst.Index,
outer: []const Binding,

pub const Parameter = union(enum) { ref: Inst.Ref, array: generic.Array, callback: []const Inst.Index };

// A syntax-only caller can check literal conventions. A Program can also
// resolve the selected arm of a target-dependent convention.
fn sourceZir(source: anytype) Zir {
    return if (@TypeOf(source) == Zir) source else source.zir;
}

/// Pass a parameter or field type body, including its final break. Null
/// leaves other types to the caller. params borrows buf (unspecified on
/// error); all refs belong to zir.
pub fn decode(source: anytype, body: []const Inst.Index, buf: []Parameter) !?Callback {
    const zir = sourceZir(source);
    const tags = zir.instructions.items(.tag);
    const data = zir.instructions.items(.data);
    const end = body[body.len - 1];
    if (tags[@backingInt(end)] != .break_inline) return error.UnsupportedSignature;
    const index = data[@backingInt(end)].@"break".operand.toIndex() orelse return null;
    var proto = try decodePointer(source, index, buf, &.{}) orelse return null;
    const ptr = data[@backingInt(index)].ptr_type;
    const elem = zir.extraData(Inst.PtrType, ptr.payload_index).data.elem_type;
    if (body.len < 3 or body[0].toRef() != elem or body[body.len - 2] != index) return error.UnsupportedSignature;
    proto.alignment_body = body[1 .. body.len - 2];
    if (proto.alignment_body.len != 0 and proto.alignment != body[body.len - 3].toRef()) return error.UnsupportedSignature;
    return proto;
}

pub const Binding = struct {
    param: Inst.Index,
    ty: Inst.Ref,

    pub fn substitute(outer: []const Binding, ref: Inst.Ref) Inst.Ref {
        for (outer) |binding| if (binding.param.toRef() == ref) return binding.ty;
        return ref;
    }
};

/// Only direct references to preceding type parameters can be substituted.
pub fn decodePointer(source: anytype, index: Inst.Index, buf: []Parameter, outer: []const Binding) !?Callback {
    const zir = sourceZir(source);
    const tags = zir.instructions.items(.tag);
    const data = zir.instructions.items(.data);
    if (tags[@backingInt(index)] != .ptr_type) return null;
    const ptr = data[@backingInt(index)].ptr_type;
    const pointer = zir.extraData(Inst.PtrType, ptr.payload_index);
    const block = pointer.data.elem_type.toIndex() orelse return null;
    var proto = try decodeFunction(source, block, buf, outer) orelse return null;
    var flags = ptr.flags;
    flags.has_align = false;
    if (ptr.size != .one or @as(u8, @bitCast(flags)) != 0) return error.UnsupportedSignature;
    if (ptr.flags.has_align) proto.alignment = zir.refSlice(pointer.end, 1)[0];
    return proto;
}

/// An explicit convention precedes the prototype's return expression.
pub fn resultStart(source: anytype, func: Inst.Index, inner: []const Inst.Index, n: usize) !struct { index: usize, is_inline: bool = false } {
    const zir = sourceZir(source);
    const tags = zir.instructions.items(.tag);
    const data = zir.instructions.items(.data);
    if (tags[@backingInt(func)] == .func_fancy) {
        const fancy = zir.extraData(Inst.FuncFancy, data[@backingInt(func)].pl_node.payload_index);
        const bits = fancy.data.bits;
        if (bits.is_var_args) return error.UnsupportedVarArgs;
        if (bits.has_cc_body) return error.UnsupportedCallConv;
        if (bits.has_cc_ref) {
            if (inner.len < n + 4 or inner[n + 1].toRef() != zir.refSlice(fancy.end, 1)[0]) return error.UnsupportedCallConv;
            const ty = zir.instructions.get(@backingInt(inner[n]));
            if (ty.tag != .extended or ty.data.extended.opcode != .std_lang_value or ty.data.extended.small != @backingInt(Inst.StdLangValue.calling_convention)) return error.UnsupportedCallConv;
            var cc = inner[n + 1];
            if (@TypeOf(source) != Zir and tags[@backingInt(cc)] == .block) cc = try source.conventionLiteral(cc);
            if (tags[@backingInt(cc)] == .block_comptime) {
                const b = zir.extraData(Inst.BlockComptime, data[@backingInt(cc)].pl_node.payload_index);
                const body = zir.bodySlice(b.end, b.data.body_len);
                if (body.len != 2 or try generic.operand(zir, cc, body[1]) != body[0].toRef()) return error.UnsupportedCallConv;
                cc = body[0];
            }
            if (tags[@backingInt(cc)] != .decl_literal) return error.UnsupportedCallConv;
            const field = zir.extraData(Inst.Field, data[@backingInt(cc)].pl_node.payload_index).data;
            if (field.lhs != inner[n].toRef()) return error.UnsupportedCallConv;
            const name = zir.nullTerminatedString(field.field_name_start);
            if (std.mem.eql(u8, name, "inline")) return .{ .index = n + 2, .is_inline = true };
            if (!std.mem.eql(u8, name, "c")) return error.UnsupportedCallConv;
            return .{ .index = n + 2 };
        }
    }
    return .{ .index = n };
}

pub fn decodeFunction(source: anytype, block: Inst.Index, buf: []Parameter, outer: []const Binding) !?Callback {
    const zir = sourceZir(source);
    const tags = zir.instructions.items(.tag);
    const data = zir.instructions.items(.data);
    if (tags[@backingInt(block)] != .block_inline) return null;
    const extra = zir.extraData(Inst.Block, data[@backingInt(block)].pl_node.payload_index);
    const inner = zir.bodySlice(extra.end, extra.data.body_len);
    const func = (try generic.operand(zir, block, inner[inner.len - 1])).toIndex() orelse return null;
    if (tags[@backingInt(func)] != .func and tags[@backingInt(func)] != .func_fancy) return null;
    const info = zir.getFnInfo(func);
    const n = info.total_params_len;
    const start = try resultStart(source, func, inner, n);
    if (start.is_inline) return error.UnsupportedCallConv;
    const result_start = start.index;
    // fnProtoExprInner emits the return expression between the parameters
    // and the function, rather than in a separate declaration return body.
    if (info.param_body_inst != block or info.body.len != 0 or inner[inner.len - 2] != func) return error.UnsupportedSignature;
    const result = try checkType(zir, inner[result_start .. inner.len - 2], info.ret_ty_ref, outer);
    if (n > buf.len) return error.NoSpaceLeft;
    for (inner[0..n], buf[0..n]) |param, *out| {
        if (tags[@backingInt(param)] != .param) return error.UnsupportedSignature;
        const p = zir.extraData(Inst.Param, data[@backingInt(param)].pl_tok.payload_index);
        const ty = zir.bodySlice(p.end, p.data.type.body_len);
        const ref = try generic.operand(zir, param, ty[ty.len - 1]);
        const body = ty[0 .. ty.len - 1];
        if (try generic.fixedArray(zir, body, ref, &.{})) |array| {
            out.* = .{ .array = array };
        } else if (body.len >= 2 and tags[@backingInt(body[0])] == .block_inline) {
            // Keep the whole type body for decode, including any alignment.
            out.* = .{ .callback = ty };
        } else if (try factoryPointer(&zir, body, ref)) {
            out.* = .{ .ref = ref };
        } else if (body.len == 0 and ref.toIndex() != null and tags[@backingInt(ref.toIndex().?)] == .extended and data[@backingInt(ref.toIndex().?)].extended.opcode == .struct_decl) {
            out.* = .{ .ref = ref };
        } else if (body.len == 1 and body[0].toRef() == ref and (generic.captureSlot(zir, body[0]) != null or names.isThis(&zir, ref))) {
            // Only the enclosing record can identify this parameter.
            out.* = .{ .ref = ref };
        } else {
            out.* = .{ .ref = try checkType(zir, body, ref, outer) };
        }
    }
    return .{ .params = buf[0..n], .result = result, .noalias_bits = generic.noaliasBits(zir, func, info), .c_convention = result_start != n, .alignment = null, .alignment_body = &.{}, .outer = outer };
}

/// Accept only the call forming the pointee. Its argument body is checked
/// when resolving the factory in the parameter's defining file.
pub fn factoryPointer(zir: *const Zir, body: []const Inst.Index, ref: Inst.Ref) !bool {
    const i = ref.toIndex() orelse return false;
    const tags = zir.instructions.items(.tag);
    if (tags[@backingInt(i)] != .ptr_type) return false;
    const ptr = zir.instructions.items(.data)[@backingInt(i)].ptr_type;
    const elem = zir.extraData(Inst.PtrType, ptr.payload_index).data.elem_type;
    const child = elem.toIndex() orelse return false;
    if (tags[@backingInt(child)] != .call and tags[@backingInt(child)] != .field_call) return false;
    const tail = names.setPrefix(zir, body, elem) catch |err| {
        if (tags[@backingInt(child)] != .field_call or body.len < 2 or body[body.len - 1] != i) return err;
        _ = try generic.factoryCall(zir.*, body[0 .. body.len - 1], elem);
        return true;
    };
    if (tail.len != 1 or tail[0] != i) return error.UnsupportedSignature;
    return true;
}

// Do not drop comptime work when handing just the final operand to Program.
pub fn checkType(zir: Zir, body: []const Inst.Index, ref: Inst.Ref, outer: []const Binding) !Inst.Ref {
    if (body.len == 0) {
        const index = ref.toIndex() orelse return ref;
        for (outer) |binding| if (binding.param == index) return binding.ty;
        if (zir.instructions.items(.tag)[@backingInt(index)] == .param_comptime) return ref;
        return error.UnsupportedSignature;
    }
    if (body[body.len - 1].toRef() != ref) return error.UnsupportedSignature;
    const last = zir.instructions.get(@backingInt(body[body.len - 1]));
    if (body.len == 1 and last.tag == .block_comptime) {
        const b = zir.extraData(Inst.BlockComptime, last.data.pl_node.payload_index);
        const inner = zir.bodySlice(b.end, b.data.body_len);
        if (inner.len != 2 or zir.instructions.items(.tag)[@backingInt(inner[0])] != .decl_val or
            try generic.operand(zir, body[0], inner[1]) != inner[0].toRef()) return error.UnsupportedSignature;
        return inner[0].toRef();
    }
    if (last.tag == .error_union_type) {
        const bin = zir.extraData(Inst.Bin, last.data.pl_node.payload_index).data;
        if (bin.rhs.toIndex()) |i| if (zir.instructions.items(.tag)[@backingInt(i)] == .array_type) {
            const payload = try names.setPrefix(&zir, body[0 .. body.len - 1], bin.lhs);
            _ = try generic.fixedArray(zir, payload, bin.rhs, &.{}) orelse return error.UnsupportedSignature;
            return ref;
        };
    }
    for (body) |i| switch (zir.instructions.items(.tag)[@backingInt(i)]) {
        .import, .ref, .decl_val, .decl_ref, .field_ptr, .field_ptr_load, .ptr_type, .int_type, .optional_type, .error_union_type, .error_set_decl, .merge_error_sets => {},
        .extended => if (!names.isThis(&zir, i.toRef()) and generic.captureSlot(zir, i) == null) return error.UnsupportedSignature,
        .block_comptime => {
            if (last.tag != .error_union_type) return error.UnsupportedSignature;
            const bin = zir.extraData(Inst.Bin, last.data.pl_node.payload_index).data;
            if (bin.lhs != i.toRef() and bin.rhs != i.toRef()) return error.UnsupportedSignature;
            const b = zir.extraData(Inst.BlockComptime, zir.instructions.items(.data)[@backingInt(i)].pl_node.payload_index);
            const inner = zir.bodySlice(b.end, b.data.body_len);
            if (inner.len != 1 and (inner.len != 2 or bin.lhs != i.toRef() or zir.instructions.items(.tag)[@backingInt(inner[0])] != .decl_val)) return error.UnsupportedSignature;
            const operand = try generic.operand(zir, i, inner[inner.len - 1]);
            if (inner.len == 2 and operand != inner[0].toRef()) return error.UnsupportedSignature;
        },
        else => return error.UnsupportedSignature,
    };
    return ref;
}
