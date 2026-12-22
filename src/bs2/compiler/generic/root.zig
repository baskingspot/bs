//! Read signatures from successful Zig 0.17 AstGen output. Sema checks
//! that a parameter used as a type actually supplies a comptime type.

const std = @import("std");
const testing = std.testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;
const Inst = Zir.Inst;
const names = @import("names");

pub const Callback = @import("Callback.zig");

const Sentinel = union(enum) { zero, parameter: usize };

const ChoiceArm = union(enum) {
    ref: Inst.Ref,
    type_of: usize,

    pub fn resolve(arm: ChoiceArm) Type {
        return switch (arm) {
            .ref => |ref| .{ .ref = ref },
            .type_of => |slot| .{ .type_of = slot },
        };
    }
};

/// Indices count source parameters, including comptime arguments.
pub const Type = union(enum) {
    ref: Inst.Ref,
    struct_decl: Inst.Index,
    enum_decl: Inst.Index,
    any_type,
    parameter: usize,
    anyerror_payload: usize,
    vector_child: usize,
    slice: Slice,
    array: Array,
    reify_int: struct { params: []const Inst.Index, inst: Inst.Index },
    pointer: struct {
        child: union(enum) { parameter: usize, type_of: usize, named: Inst.Index, capture: u16, ref: Inst.Ref, computed: Call },
        writable: bool,
        aligned: ?Inst.Index = null,
        many_sentinel: ?Sentinel = null,
        many: bool = false,
    },
    type_of: usize,
    choice: struct { parameter: usize, type_is: ?Inst.Ref = null, yes: ChoiceArm, no: ChoiceArm },
    type_call: Call,
    tag_member: struct { root: Inst.Ref, parameter: usize, member: []const u8, slice: enum { none, constant, mutable } },
    computed_slice: struct { child: Call, writable: bool },
    prototype: Prototype,
    callback: struct { ptr: Inst.Index, outer: []const Inst.Index },
    peers: Peers,
};

pub const Slice = struct {
    parameter: ?usize,
    sentinel: ?Sentinel = null,
    elem: Inst.Ref,
    writable: bool,
    is_volatile: bool = false,
    aligned: ?Inst.Index = null,

    fn childParameter(child: Type) Error!?usize {
        return switch (child) {
            .parameter => |i| i,
            .ref => null,
            else => error.UnsupportedSignature,
        };
    }

    fn isString(slice: Slice) bool {
        return slice.parameter == null and slice.sentinel == null and slice.elem == .u8_type and !slice.writable and !slice.is_volatile;
    }

    pub fn namedChild(slice: Slice) bool {
        return slice.parameter == null and slice.aligned == null and slice.elem.toIndex() != null;
    }
};

pub const Array = struct {
    pub const Mode = enum { value, read_only, writable };
    mode: Mode,
    params: []const Inst.Index,
    len: Inst.Ref,
    named_len: bool,
    computed: ?Inst.Index = null,
    sentinel: ?u64 = null,
    elem: Inst.Ref,
    elem_call: ?Call = null,
};

/// Both slices borrow ZIR. Preserve operand order, including repeated
/// parameters, without tying the number of peers to the argument limit.
pub const Peers = struct {
    params: []const Inst.Index,
    refs: []const Inst.Ref,

    pub fn next(peers: *Peers) ?usize {
        if (peers.refs.len == 0) return null;
        const ref = peers.refs[0];
        peers.refs = peers.refs[1..];
        return std.mem.findScalar(Inst.Index, peers.params, ref.toIndex().?).?;
    }
};

// A function type's parameter expressions refer to the enclosing
// declaration's parameters, never to the names inside the prototype.
pub const Prototype = struct {
    func: Inst.Index,
    outer: []const Inst.Index,
    is_inline: bool = false,

    pub fn parameter(proto: Prototype, zir: Zir, param: Inst.Index) Error!Type {
        const inst = zir.instructions.get(@backingInt(param));
        if (inst.tag != .param) return error.UnsupportedSignature;
        const p = zir.extraData(Inst.Param, inst.data.pl_tok.payload_index);
        const body = zir.bodySlice(p.end, p.data.type.body_len);
        if (body.len >= 4 and zir.instructions.items(.tag)[@backingInt(body[body.len - 2])] == .field_call)
            return .{ .type_call = try qualifiedCall(zir, body[0 .. body.len - 1], try operand(zir, param, body[body.len - 1]), proto.outer) };
        return typeBody(zir, param, body, proto.outer);
    }

    pub fn result(proto: Prototype, zir: Zir) Error!Type {
        return direct(zir.getFnInfo(proto.func).ret_ty_ref, proto.outer);
    }
};

pub const Parameter = struct {
    inst: Inst.Index,
    is_comptime: bool,
    optional: bool,
    ty: Type,

    pub fn isTypeArgument(param: Parameter) bool {
        return param.ty == .ref and param.ty.ref == .type_type;
    }

    pub fn isEnumLiteralArgument(param: Parameter) bool {
        return param.is_comptime and !param.optional and param.ty == .ref and param.ty.ref == .enum_literal_type;
    }

    pub fn isStringArgument(param: Parameter) bool {
        return param.is_comptime and param.ty == .slice and param.ty.slice.isString();
    }
};

pub const Signature = struct {
    params: []const Parameter,
    result: Type,
    wrapper: enum { plain, fallible, optional },
    error_set: Inst.Ref,
    error_parameter: ?usize = null,
    optional_payload: bool,
};

pub const Error = error{UnsupportedSignature};

pub fn hasGenericParameters(zir: Zir, func: Inst.Index) bool {
    const info = zir.getFnInfo(func);
    for (info.param_body[0..info.total_params_len]) |param| {
        if (zir.instructions.items(.tag)[@backingInt(param)] != .param) return true;
    }
    return false;
}

/// Neither noinline nor noalias changes the default Zig calling convention.
pub fn isRegular(zir: Zir, func: Inst.Index) bool {
    const inst = zir.instructions.get(@backingInt(func));
    if (inst.tag != .func_fancy) return inst.tag == .func or inst.tag == .func_inferred;
    const bits = zir.extraData(Inst.FuncFancy, inst.data.pl_node.payload_index).data.bits;
    return !bits.has_cc_body and !bits.has_cc_ref and !bits.is_var_args;
}

pub fn isNoInline(zir: Zir, func: Inst.Index) bool {
    const inst = zir.instructions.get(@backingInt(func));
    return inst.tag == .func_fancy and zir.extraData(Inst.FuncFancy, inst.data.pl_node.payload_index).data.bits.is_noinline;
}

/// The optional noalias mask follows the calling convention and return type.
pub fn noaliasBits(zir: Zir, func: Inst.Index, info: Zir.FnInfo) u32 {
    const inst = zir.instructions.get(@backingInt(func));
    if (inst.tag != .func_fancy) return 0;
    const extra = zir.extraData(Inst.FuncFancy, inst.data.pl_node.payload_index);
    if (!extra.data.bits.has_any_noalias) return 0;
    const cc_len = if (extra.data.bits.has_cc_body) 1 + zir.extra[extra.end] else @intFromBool(extra.data.bits.has_cc_ref);
    const ret_len = if (extra.data.bits.has_ret_ty_body) 1 + info.ret_ty_body.len else @intFromBool(extra.data.bits.has_ret_ty_ref);
    return zir.extra[extra.end + cc_len + ret_len];
}

/// AstGen spells `inline fn` as a two-instruction calling convention
/// body. Never discard an explicit convention or other fancy attributes.
pub fn isInline(zir: Zir, func: Inst.Index) bool {
    const inst = zir.instructions.get(@backingInt(func));
    if (inst.tag != .func_fancy) return false;
    const extra = zir.extraData(Inst.FuncFancy, inst.data.pl_node.payload_index);
    const bits = extra.data.bits;
    if (!bits.has_cc_body or bits.is_var_args or bits.is_noinline) return false;
    if (zir.extra[extra.end] != 2) return false;
    const body = zir.bodySlice(extra.end + 1, 2);
    const value = zir.instructions.get(@backingInt(body[0]));
    if (value.tag != .extended or value.data.extended.opcode != .std_lang_value or
        value.data.extended.small != @backingInt(Inst.StdLangValue.calling_convention_inline)) return false;
    return (operand(zir, func, body[1]) catch return false) == body[0].toRef();
}

pub const Site = union(enum) { declaration, parameter: usize, result };

pub fn captureSlot(zir: Zir, i: Inst.Index) ?u16 {
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .extended or inst.data.extended.opcode != .closure_get) return null;
    return inst.data.extended.small;
}

pub fn capturedAlignment(zir: Zir, prefix: []const Inst.Index, alignment: Inst.Ref) bool {
    if (prefix.len != 2 or captureSlot(zir, prefix[0]) == null or alignment != prefix[1].toRef()) return false;
    const query = zir.instructions.get(@backingInt(prefix[1]));
    return query.tag == .align_of and query.data.un_node.operand == prefix[0].toRef();
}

/// Named field types add declaration loads before the tuple instruction.
pub fn directTupleResult(zir: Zir, body: []const Inst.Index) bool {
    if (body.len < 2) return false;
    for (body[0 .. body.len - 2]) |i| {
        if (zir.instructions.items(.tag)[@backingInt(i)] != .decl_val) return false;
    }
    return true;
}

/// A fixed field belongs to the tuple type, not to the returned value.
pub fn comptimeTuple(zir: Zir, tuple: Inst.Index) bool {
    const inst = zir.instructions.get(@backingInt(tuple));
    if (inst.tag != .extended or inst.data.extended.opcode != .tuple_decl) return false;
    const ext = inst.data.extended;
    const header = zir.extraData(Inst.TupleDecl, ext.operand);
    const fields = zir.refSlice(header.end, 2 * @as(usize, ext.small));
    for (0..ext.small) |i| {
        const ty = fields[2 * i];
        if (fields[2 * i + 1] == .none and (ty == .comptime_int_type or ty == .type_type)) return true;
    }
    return false;
}

/// Pass a function declaration's value instruction. Parameters borrow buf
/// (unspecified on failure); instruction references belong to zir.
pub fn decodeAt(zir: Zir, func: Inst.Index, buf: []Parameter, site: *Site, captures: []const Inst.Capture) Error!Signature {
    const tags = zir.instructions.items(.tag);
    const regular = isRegular(zir, func);
    if (!regular and !isInline(zir, func)) return error.UnsupportedSignature;
    const info = zir.getFnInfo(func);
    if (info.body.len == 0 or info.total_params_len > buf.len) return error.UnsupportedSignature;
    var noalias_bits = noaliasBits(zir, func, info);
    const params = info.param_body[0..info.total_params_len];
    for (params, 0..) |param, i| {
        errdefer site.* = .{ .parameter = i };
        const inst = zir.instructions.get(@backingInt(param));
        var optional = false;
        const ty: Type = switch (inst.tag) {
            .param_anytype, .param_anytype_comptime => .any_type,
            .param, .param_comptime => blk: {
                const p = zir.extraData(Inst.Param, inst.data.pl_tok.payload_index);
                const body = zir.bodySlice(p.end, p.data.type.body_len);
                if (inst.tag == .param and body.len == 2 and tags[@backingInt(body[0])] == .error_union_type and
                    try operand(zir, param, body[1]) == body[0].toRef())
                {
                    const bin = zir.extraData(Inst.Bin, zir.instructions.items(.data)[@backingInt(body[0])].pl_node.payload_index).data;
                    const payload = try direct(bin.rhs, params[0..i]);
                    if (bin.lhs != .anyerror_type or payload != .parameter) return error.UnsupportedSignature;
                    break :blk .{ .anyerror_payload = payload.parameter };
                }
                if (inst.tag == .param_comptime and body.len == 3 and tags[@backingInt(body[0])] == .error_set_decl and
                    tags[@backingInt(body[1])] == .error_union_type and try operand(zir, param, body[2]) == body[1].toRef())
                {
                    const bin = zir.extraData(Inst.Bin, zir.instructions.items(.data)[@backingInt(body[1])].pl_node.payload_index).data;
                    if (bin.lhs == body[0].toRef() and bin.rhs == .comptime_int_type) break :blk .{ .ref = body[1].toRef() };
                }
                if (body.len == 2 and try operand(zir, param, body[1]) == body[0].toRef()) {
                    if (captureSlot(zir, body[0]) != null) break :blk .{ .ref = body[0].toRef() };
                    if (tags[@backingInt(body[0])] == .optional_type) {
                        const child = zir.instructions.items(.data)[@backingInt(body[0])].un_node.operand;
                        if (inst.tag == .param_comptime and child == .type_type) {
                            optional = true;
                            break :blk .{ .ref = child };
                        }
                        if (child.toIndex()) |idx| if (std.mem.findScalar(Inst.Index, params[0..i], idx)) |slot| {
                            optional = true;
                            break :blk .{ .parameter = slot };
                        };
                        if (inst.tag == .param or (child.toIndex() == null and child != .slice_const_u8_type)) break :blk .{ .ref = body[0].toRef() };
                    }
                }
                if (body.len == 3 and
                    tags[@backingInt(body[1])] == .optional_type and zir.instructions.items(.data)[@backingInt(body[1])].un_node.operand == body[0].toRef() and
                    try operand(zir, param, body[2]) == body[1].toRef())
                {
                    const child = zir.instructions.get(@backingInt(body[0]));
                    const pointer = child.tag == .ptr_type and (child.data.ptr_type.size == .slice or child.data.ptr_type.size == .one);
                    // ?[]const T depends on an earlier type argument.
                    if (inst.tag == .param and child.tag == .ptr_type and child.data.ptr_type.size == .slice) dependent: {
                        const elem = zir.extraData(Inst.PtrType, child.data.ptr_type.payload_index).data.elem_type.toIndex() orelse break :dependent;
                        if (std.mem.findScalar(Inst.Index, params[0..i], elem) == null) break :dependent;
                        const slice = try typeExpr(zir, body[0..1], body[0].toRef(), params[0..i]);
                        if (slice != .slice) return error.UnsupportedSignature;
                        optional = true;
                        break :blk slice;
                    }
                    if (child.tag == .int_type or (inst.tag == .param and (child.tag == .decl_val or pointer)))
                        break :blk .{ .ref = body[1].toRef() };
                }
                const array_payload = body.len >= 3 and tags[@backingInt(body[body.len - 3])] == .array_type;
                const call_payload = body.len >= 3 and tags[@backingInt(body[body.len - 3])] == .call;
                const pointer_payload = body.len >= 4 and tags[@backingInt(body[body.len - 3])] == .ptr_type;
                const qualified_payload = body.len >= 4 and tags[@backingInt(body[body.len - 3])] == .field_ptr_load;
                if ((inst.tag == .param_comptime or array_payload or call_payload or pointer_payload or qualified_payload) and body.len >= 2 and tags[@backingInt(body[body.len - 2])] == .optional_type) {
                    const wrapper = body[body.len - 2];
                    if (try operand(zir, param, body[body.len - 1]) != wrapper.toRef()) return error.UnsupportedSignature;
                    const child = zir.instructions.items(.data)[@backingInt(wrapper)].un_node.operand;
                    // A concrete ?*?*T output slot uses the ordinary parameter
                    // decoder even when another argument is generic.
                    if (inst.tag == .param and pointer_payload and child == body[body.len - 3].toRef() and
                        try optionalPointerSlot(zir, body[0 .. body.len - 2])) break :blk .{ .ref = wrapper.toRef() };
                    var ty = try typeExpr(zir, body[0 .. body.len - 2], child, params[0..i]);
                    if (inst.tag == .param) {
                        if (qualified_payload and ty == .ref) break :blk .{ .ref = wrapper.toRef() };
                        if (ty == .pointer and ty.pointer.child == .named) {
                            const call = ty.pointer.child.named;
                            const expr = body[0 .. body.len - 3];
                            ty.pointer.child = .{ .computed = switch (tags[@backingInt(call)]) {
                                .field_call => try qualifiedCall(zir, expr, call.toRef(), params[0..i]),
                                .call => try directCall(zir, expr, call.toRef(), params[0..i]),
                                else => break :blk .{ .ref = wrapper.toRef() },
                            } };
                        }
                        if (ty != .pointer and ty != .type_call and (ty != .array or ty.array.mode != .value)) return error.UnsupportedSignature;
                    } else if (ty != .prototype and ty != .callback and ty != .parameter and !(ty == .slice and ty.slice.isString())) {
                        if (ty != .ref) return error.UnsupportedSignature;
                        const tag = tags[@backingInt(child.toIndex() orelse return error.UnsupportedSignature)];
                        if (tag != .decl_val and tag != .field_ptr_load) return error.UnsupportedSignature;
                    }
                    optional = true;
                    break :blk ty;
                }
                if (try computedSlice(zir, param, body, params[0..i], captures)) |slice| break :blk slice;
                if (body.len >= 4) {
                    const expr = body[0 .. body.len - 1];
                    const last = expr[expr.len - 1];
                    const result = try operand(zir, param, body[body.len - 1]);
                    const child = if (tags[@backingInt(last)] == .ptr_type) expr[expr.len - 2] else last;
                    if (tags[@backingInt(child)] == .array_type or tags[@backingInt(child)] == .array_type_sentinel)
                        if (try arrayExpr(zir, expr, result, params[0..i], .parameter)) |array| break :blk .{ .array = array };
                    if (inst.tag == .param and result == last.toRef()) if (try tagMember(zir, expr, buf[0..i])) |member| break :blk member;
                    const wrapper = zir.instructions.get(@backingInt(last));
                    const wrapped = wrapper.tag == .optional_type or (wrapper.tag == .ptr_type and wrapper.data.ptr_type.size == .slice and
                        zir.extraData(Inst.PtrType, wrapper.data.ptr_type.payload_index).data.elem_type == expr[expr.len - 2].toRef());
                    const method = if (wrapped) expr[expr.len - 2] else last;
                    const end = expr.len - @as(usize, @intFromBool(wrapped));
                    if (end >= 3 and tags[@backingInt(method)] == .field_call and result == last.toRef() and tags[@backingInt(expr[end - 2])] == .dbg_stmt) {
                        const call = zir.extraData(Inst.FieldCall, zir.instructions.items(.data)[@backingInt(method)].pl_node.payload_index);
                        const receiver = expr[0 .. end - 2];
                        var query: ?usize = null;
                        const addr = receiver[receiver.len - 1];
                        if (tags[@backingInt(addr)] == .ref) {
                            if (call.data.obj_ptr != addr.toRef()) return error.UnsupportedSignature;
                            const ref = zir.instructions.items(.data)[@backingInt(addr)].un_tok.operand;
                            switch (try typeExpr(zir, receiver[0 .. receiver.len - 1], ref, params[0..i])) {
                                .parameter => {}, // T is already bound in the callee.
                                .type_of => |slot| query = slot,
                                else => return error.UnsupportedSignature,
                            }
                        } else for (receiver) |step| switch (tags[@backingInt(step)]) {
                            .decl_ref, .field_ptr => {},
                            else => return error.UnsupportedSignature,
                        };
                        const computed: Call = .{ .name = zir.nullTerminatedString(call.data.field_name_start), .inst = method, .start = call.end, .count = call.data.flags.args_len, .params = params[0..i], .receiver_type_of = query };
                        if (wrapper.tag == .ptr_type) {
                            const ptr = wrapper.data.ptr_type;
                            var flags = ptr.flags;
                            flags.is_mutable = false;
                            if (@as(u8, @bitCast(flags)) != 0) return error.UnsupportedSignature;
                            break :blk .{ .computed_slice = .{ .child = computed, .writable = ptr.flags.is_mutable } };
                        }
                        if (wrapper.tag == .optional_type) {
                            if (wrapper.data.un_node.operand != method.toRef()) return error.UnsupportedSignature;
                            optional = true;
                        }
                        break :blk .{ .type_call = computed };
                    }
                }
                if (body.len == 2 or body.len == 3) {
                    const last = body[body.len - 2];
                    if (tags[@backingInt(last)] == .ptr_type) {
                        const ptr = zir.instructions.items(.data)[@backingInt(last)].ptr_type;
                        if (ptr.flags.has_align and (ptr.size == .many or ptr.size == .slice)) {
                            const extra = zir.extraData(Inst.PtrType, ptr.payload_index);
                            if (try operand(zir, param, body[body.len - 1]) != last.toRef() or
                                (body.len == 3 and zir.refSlice(extra.end, 1)[0] != body[0].toRef())) return error.UnsupportedSignature;
                            const child = try direct(extra.data.elem_type, params[0..i]);
                            if (child != .ref and child != .parameter) return error.UnsupportedSignature;
                            break :blk .{ .slice = .{ .parameter = if (child == .parameter) child.parameter else null, .elem = extra.data.elem_type, .writable = ptr.flags.is_mutable, .aligned = last } };
                        }
                    }
                }
                var ty = try typeBody(zir, param, body, params[0..i]);
                if (ty == .pointer and ty.pointer.child == .named and i != 0) {
                    const child = ty.pointer.child.named;
                    const expr = body[0 .. body.len - 2];
                    const call = switch (tags[@backingInt(child)]) {
                        .call => try directCall(zir, expr, child.toRef(), params[0..i]),
                        .field_call => qualifiedCall(zir, expr, child.toRef(), params[0..i]) catch break :blk ty,
                        else => break :blk ty,
                    };
                    // A dependent pointer needs the earlier parameter bindings.
                    // Leave independent and recursive pointees lazy.
                    for (0..call.count) |index| {
                        const arg = call.argument(zir, index);
                        var ref = try operand(zir, child, arg[arg.len - 1]);
                        if (ref.toIndex()) |opt| if (tags[@backingInt(opt)] == .optional_type) {
                            ref = zir.instructions.items(.data)[@backingInt(opt)].un_node.operand;
                        };
                        if (ref.toIndex()) |ptr| if (tags[@backingInt(ptr)] == .ptr_type) {
                            ref = zir.extraData(Inst.PtrType, zir.instructions.items(.data)[@backingInt(ptr)].ptr_type.payload_index).data.elem_type;
                        };
                        const source = ref.toIndex() orelse continue;
                        const slot = std.mem.findScalar(Inst.Index, params[0..i], source) orelse continue;
                        if (!buf[slot].is_comptime) continue;
                        ty.pointer.child = .{ .computed = call };
                        break;
                    }
                }
                break :blk ty;
            },
            else => return error.UnsupportedSignature,
        };
        if (noalias_bits & 1 != 0) switch (ty) {
            .pointer, .slice, .computed_slice => {},
            .array => |array| if (array.mode == .value) return error.UnsupportedSignature,
            else => return error.UnsupportedSignature,
        };
        noalias_bits >>= 1;
        buf[i] = .{
            .inst = param,
            .optional = optional,
            .is_comptime = inst.tag == .param_comptime or inst.tag == .param_anytype_comptime,
            .ty = ty,
        };
        if (ty == .ref and comptimeOnly(zir, ty.ref)) buf[i].is_comptime = true;
        if (ty == .slice and ty.slice.elem == .type_type and !ty.slice.writable) buf[i].is_comptime = true;
    }
    errdefer site.* = .result;
    const body = info.ret_ty_body;
    // Account for all work before the wrapper, including @TypeOf's block.
    if (body.len >= 2) wrapped: {
        const index = body[body.len - 2];
        const inst = zir.instructions.get(@backingInt(index));
        if (inst.tag != .optional_type and inst.tag != .error_union_type) break :wrapped;
        if (try operand(zir, func, body[body.len - 1]) != index.toRef()) return error.UnsupportedSignature;
        if (info.inferred_error_set) return fallibleResult(zir, body[0 .. body.len - 1], index.toRef(), .none, params, buf[0..params.len]);
        var payload = body[0 .. body.len - 2];
        if (inst.tag == .optional_type) return .{
            .params = buf[0..params.len],
            .result = result: {
                const child = inst.data.un_node.operand;
                if (payload.len == 1 and captureSlot(zir, payload[0]) != null and child == payload[0].toRef()) break :result .{ .ref = child };
                if (payload.len != 0 and child == payload[payload.len - 1].toRef()) {
                    const tuple = zir.instructions.get(@backingInt(payload[payload.len - 1]));
                    if (tuple.tag == .extended and tuple.data.extended.opcode == .tuple_decl) {
                        for (payload[0 .. payload.len - 1]) |step| if (tags[@backingInt(step)] != .ptr_type) return error.UnsupportedSignature;
                        break :result .{ .ref = child };
                    }
                }
                break :result try typeExpr(zir, payload, child, params);
            },
            .wrapper = .optional,
            .error_set = .none,
            .optional_payload = false,
        };
        const bin = zir.extraData(Inst.Bin, inst.data.pl_node.payload_index).data;
        // AstGen hoists the address of a method receiver before the error set.
        if (payload.len != 0 and tags[@backingInt(payload[0])] == .ref) {
            const receiver = zir.instructions.items(.data)[@backingInt(payload[0])].un_tok.operand;
            if (receiver.toIndex()) |i| if (std.mem.findScalar(Inst.Index, params, i) != null) {
                payload = payload[1..];
            };
        }
        // A type parameter is already bound and emits no return-type prefix.
        var set_param = if (bin.lhs.toIndex()) |i| std.mem.findScalar(Inst.Index, params, i) else null;
        if (set_param) |slot| {
            if (!buf[slot].isTypeArgument()) return error.UnsupportedSignature;
        } else if (payload.len >= 3 and tags[@backingInt(payload[0])] == .typeof_builtin and
            tags[@backingInt(payload[1])] == .ref and tags[@backingInt(payload[2])] == .field_ptr_load and payload[2].toRef() == bin.lhs)
        {
            // @TypeOf(p.*).E depends on the specialized pointee, not p's value.
            const data = zir.instructions.items(.data);
            const field = zir.extraData(Inst.Field, data[@backingInt(payload[2])].pl_node.payload_index).data;
            if (field.lhs != payload[1].toRef() or data[@backingInt(payload[1])].un_tok.operand != payload[0].toRef()) return error.UnsupportedSignature;
            const block = zir.extraData(Inst.Block, data[@backingInt(payload[0])].pl_node.payload_index);
            const steps = zir.bodySlice(block.end, block.data.body_len);
            if (steps.len != 2 or tags[@backingInt(steps[0])] != .deref or try operand(zir, payload[0], steps[1]) != steps[0].toRef()) return error.UnsupportedSignature;
            const ptr = data[@backingInt(steps[0])].un_node.operand.toIndex() orelse return error.UnsupportedSignature;
            set_param = std.mem.findScalar(Inst.Index, params, ptr) orelse return error.UnsupportedSignature;
            payload = payload[3..];
        } else if (payload.len >= 2 and tags[@backingInt(payload[0])] == .dbg_stmt and
            tags[@backingInt(payload[1])] == .switch_block and payload[1].toRef() == bin.lhs)
        {
            const key = zir.getSwitchBlock(payload[1]).main_operand.toIndex() orelse return error.UnsupportedSignature;
            const slot = std.mem.findScalar(Inst.Index, params, key) orelse return error.UnsupportedSignature;
            if (!buf[slot].is_comptime or buf[slot].ty != .ref) return error.UnsupportedSignature;
            set_param = slot;
            payload = payload[2..];
        } else payload = try names.setPrefix(&zir, payload, bin.lhs);
        var result = try fallibleResult(zir, payload, bin.rhs, bin.lhs, params, buf[0..params.len]);
        result.error_parameter = set_param;
        return result;
    }
    var result: Type = result: {
        if (body.len == 0) break :result try direct(info.ret_ty_ref, params);
        if (try computedSlice(zir, func, body, params, captures)) |slice| break :result slice;
        // Resolve the reflected result after binding the callback in the callee.
        if (body.len == 7 and tags[@backingInt(body[0])] == .typeof_builtin and tags[@backingInt(body[5])] == .optional_payload_safe) {
            if (typeInfoMember(zir, body[4], "fn", "return_type") != body[0].toRef() or
                zir.instructions.items(.data)[@backingInt(body[5])].un_node.operand != body[4].toRef() or
                try operand(zir, func, body[6]) != body[5].toRef()) return error.UnsupportedSignature;
            _ = try typeOfParameter(zir, body[0], params);
            break :result .{ .ref = body[5].toRef() };
        }
        if (body.len == 4 and tags[@backingInt(body[0])] == .type_info and tags[@backingInt(body[1])] == .dbg_stmt and tags[@backingInt(body[2])] == .switch_block) {
            const source = zir.instructions.items(.data)[@backingInt(body[0])].un_node.operand;
            if (try direct(source, params) != .parameter or zir.getSwitchBlock(body[2]).main_operand != body[0].toRef() or
                try operand(zir, func, body[3]) != body[2].toRef()) return error.UnsupportedSignature;
            break :result .{ .ref = body[2].toRef() };
        }
        // Leave declaration identity and the selected result to the callee's scope.
        if (body.len == 4 and tags[@backingInt(body[0])] == .decl_val and tags[@backingInt(body[1])] == .dbg_stmt and
            tags[@backingInt(body[2])] == .switch_block and !info.inferred_error_set and
            zir.getSwitchBlock(body[2]).main_operand == body[0].toRef() and try operand(zir, func, body[3]) == body[2].toRef())
            break :result .{ .ref = body[2].toRef() };
        // AstGen spells []const [:0]const u8 with two pointer instructions.
        if (body.len == 3 and tags[@backingInt(body[0])] == .ptr_type and tags[@backingInt(body[1])] == .ptr_type) {
            const inner = zir.instructions.items(.data)[@backingInt(body[0])].ptr_type;
            const outer = zir.instructions.items(.data)[@backingInt(body[1])].ptr_type;
            const child = zir.extraData(Inst.PtrType, inner.payload_index);
            var flags = inner.flags;
            flags.has_sentinel = false;
            if (inner.size == .slice and inner.flags.has_sentinel and @as(u8, @bitCast(flags)) == 0 and
                child.data.elem_type == .u8_type and zir.extra[child.end] == @backingInt(Inst.Ref.zero_u8) and
                outer.size == .slice and @as(u8, @bitCast(outer.flags)) == 0 and
                zir.extraData(Inst.PtrType, outer.payload_index).data.elem_type == body[0].toRef() and
                try operand(zir, func, body[2]) == body[1].toRef())
                break :result .{ .slice = .{ .parameter = null, .elem = .slice_const_u8_sentinel_0_type, .writable = false } };
        }
        if (body.len == 2 and captureSlot(zir, body[0]) != null and
            try operand(zir, func, body[1]) == body[0].toRef()) break :result .{ .ref = body[0].toRef() };
        // Leave projections and calls to ordinary @TypeOf inference.
        // AstGen can hoist the address of a parameter out of the query.
        if (body.len >= 2) {
            const query = body[body.len - 2];
            if (try computedTypeQuery(zir, query)) {
                for (body[0 .. body.len - 2]) |i| {
                    if (tags[@backingInt(i)] != .ref or try direct(zir.instructions.items(.data)[@backingInt(i)].un_tok.operand, params) != .parameter)
                        return error.UnsupportedSignature;
                }
                if (try operand(zir, func, body[body.len - 1]) != query.toRef()) return error.UnsupportedSignature;
                break :result .{ .ref = query.toRef() };
            }
        }
        if (body.len >= 2 and tags[@backingInt(body[body.len - 2])] == .extended) {
            const tuple = body[body.len - 2];
            const ext = zir.instructions.items(.data)[@backingInt(tuple)].extended;
            if (ext.opcode == .reify_tuple) {
                if (try operand(zir, func, body[body.len - 1]) != tuple.toRef()) return error.UnsupportedSignature;
                for (body[0 .. body.len - 2]) |i| switch (tags[@backingInt(i)]) {
                    .validate_ref_ty, .validate_array_init_ref_ty, .array_init_elem_type, .array_init_ref, .struct_init_empty_ref_result, .int_type => {},
                    else => return error.UnsupportedSignature,
                };
                break :result .{ .ref = tuple.toRef() };
            }
            if (ext.opcode == .tuple_decl and (directTupleResult(zir, body) or isInline(zir, func) or comptimeTuple(zir, tuple) or
                captureSlot(zir, body[0]) != null))
            {
                if (try operand(zir, func, body[body.len - 1]) != tuple.toRef()) return error.UnsupportedSignature;
                const header = zir.extraData(Inst.TupleDecl, ext.operand);
                const fields = zir.refSlice(header.end, 2 * @as(usize, ext.small));
                for (body[0 .. body.len - 2]) |i| switch (tags[@backingInt(i)]) {
                    .decl_val, .dbg_stmt, .int_type => {},
                    .extended => if (captureSlot(zir, i) == null or std.mem.findScalar(Inst.Ref, fields, i.toRef()) == null) return error.UnsupportedSignature,
                    .call => if (std.mem.findScalar(Inst.Ref, fields, i.toRef()) == null) return error.UnsupportedSignature,
                    else => return error.UnsupportedSignature,
                };
                break :result .{ .ref = tuple.toRef() };
            }
        }
        const array_vector = body.len >= 4 and tags[@backingInt(body[body.len - 2])] == .array_type and
            tags[@backingInt(body[body.len - 3])] == .vector_type and for (body) |i|
        {
            if (tags[@backingInt(i)] == .call or tags[@backingInt(i)] == .field_call) break true;
        } else false;
        if (array_vector or (body.len >= 2 and tags[@backingInt(body[body.len - 2])] == .vector_type)) {
            const pos = body.len - 2 - @as(usize, @intFromBool(array_vector));
            const vector = body[pos];
            const ref = try operand(zir, func, body[body.len - 1]);
            if (ref != body[body.len - 2].toRef()) return error.UnsupportedSignature;
            const args = zir.extraData(Inst.Bin, zir.instructions.items(.data)[@backingInt(vector)].pl_node.payload_index).data;
            const lengths: Inst.Bin = if (args.lhs.toIndex()) |len| switch (tags[@backingInt(len)]) {
                .add, .sub, .mul, .div => zir.extraData(Inst.Bin, zir.instructions.items(.data)[@backingInt(len)].pl_node.payload_index).data,
                else => args,
            } else args;
            for (body[0..pos]) |i| switch (tags[@backingInt(i)]) {
                .decl_ref, .decl_val, .typeof_builtin, .type_info, .ref, .field_ptr, .field_ptr_load, .dbg_stmt, .int, .int_type => {},
                .add, .sub, .mul, .div => if (i.toRef() != args.lhs) return error.UnsupportedSignature,
                .call, .field_call => if (i.toRef() != args.rhs and i.toRef() != lengths.lhs and i.toRef() != lengths.rhs) return error.UnsupportedSignature,
                else => return error.UnsupportedSignature,
            };
            if (array_vector) {
                const bin = zir.extraData(Inst.Bin, zir.instructions.items(.data)[@backingInt(body[pos + 1])].pl_node.payload_index).data;
                if (bin.rhs != vector.toRef()) return error.UnsupportedSignature;
            }
            break :result .{ .ref = ref };
        }
        if (body.len >= 3 and tags[@backingInt(body[body.len - 2])] == .field_call and info.inferred_error_set)
            break :result .{ .type_call = try qualifiedCall(zir, body[0 .. body.len - 1], try operand(zir, func, body[body.len - 1]), params) };
        if (body.len >= 3 and !info.inferred_error_set) {
            const ref = try operand(zir, func, body[body.len - 1]);
            if (try arrayExpr(zir, body[0 .. body.len - 1], ref, params, .result)) |array| break :result .{ .array = array };
            const last = body[body.len - 2];
            if (tags[@backingInt(last)] == .field_call) break :result .{ .type_call = try qualifiedCall(zir, body[0 .. body.len - 1], ref, params) };
            // A call through a returned function has no direct name. Keep the
            // expression until Sema has checked the instantiation's arguments.
            if (tags[@backingInt(last)] == .call and last.toRef() == ref) {
                const call = zir.extraData(Inst.Call, zir.instructions.items(.data)[@backingInt(last)].pl_node.payload_index);
                if (call.data.callee.toIndex()) |producer| if (tags[@backingInt(producer)] == .call) break :result .{ .ref = ref };
            }
        }
        break :result try typeBody(zir, func, body, params);
    };
    if (result == .pointer) {
        const child = result.pointer.child;
        if (result.pointer.many or (result.pointer.aligned != null and !info.inferred_error_set)) return error.UnsupportedSignature;
        if (!info.inferred_error_set and child == .named and tags[@backingInt(child.named)] == .call) {
            result.pointer.child = .{ .computed = try directCall(zir, body[0 .. body.len - 2], child.named.toRef(), params) };
        } else if (child != .parameter and !(info.inferred_error_set and child == .named)) {
            if (result.pointer.writable or info.inferred_error_set) return error.UnsupportedSignature;
            if (child != .type_of and !(child == .ref and child.ref == .slice_const_u8_type)) return error.UnsupportedSignature;
        }
    }
    return .{
        .params = buf[0..params.len],
        .result = result,
        .wrapper = if (info.inferred_error_set) .fallible else .plain,
        .error_set = .none,
        .optional_payload = false,
    };
}

fn fallibleResult(zir: Zir, payload: []const Inst.Index, result_ref: Inst.Ref, set: Inst.Ref, params: []const Inst.Index, args: []const Parameter) Error!Signature {
    const optional = payload.len != 0 and zir.instructions.items(.tag)[@backingInt(payload[payload.len - 1])] == .optional_type;
    const body = payload[0 .. payload.len - @intFromBool(optional)];
    const ref = if (optional) blk: {
        const last = payload[body.len];
        if (result_ref != last.toRef()) return error.UnsupportedSignature;
        break :blk zir.instructions.items(.data)[@backingInt(last)].un_node.operand;
    } else result_ref;
    if (!optional and body.len == 1 and body[0].toRef() == ref and captureSlot(zir, body[0]) != null)
        return .{ .params = args, .result = .{ .ref = ref }, .wrapper = .fallible, .error_set = set, .optional_payload = false };
    if (body.len >= 2 and body[body.len - 1].toRef() == ref) {
        const last = body[body.len - 1];
        const inst = zir.instructions.get(@backingInt(last));
        if (!optional and inst.tag == .extended and inst.data.extended.opcode == .tuple_decl) {
            for (body[0 .. body.len - 1]) |step| switch (zir.instructions.items(.tag)[@backingInt(step)]) {
                .dbg_stmt, .decl_val => {},
                .field_call => {
                    const field = zir.extraData(Inst.FieldCall, zir.instructions.items(.data)[@backingInt(step)].pl_node.payload_index).data;
                    const receiver = zir.instructions.get(@backingInt(field.obj_ptr.toIndex() orelse return error.UnsupportedSignature));
                    if (receiver.tag != .ref or field.flags.args_len != 0) return error.UnsupportedSignature;
                    const slot = try direct(receiver.data.un_tok.operand, params);
                    if (slot != .parameter or !args[slot.parameter].is_comptime) return error.UnsupportedSignature;
                },
                else => return error.UnsupportedSignature,
            };
            return .{ .params = args, .result = .{ .ref = ref }, .wrapper = .fallible, .error_set = set, .optional_payload = false };
        }
        if (inst.tag == .ptr_type and inst.data.ptr_type.flags.has_align and inst.data.ptr_type.size != .one) {
            const ptr = inst.data.ptr_type;
            var flags = ptr.flags;
            flags.has_align = false;
            flags.is_mutable = false;
            if (@as(u8, @bitCast(flags)) != 0 or (ptr.size != .slice and (optional or ptr.size != .many))) return error.UnsupportedSignature;
            const extra = zir.extraData(Inst.PtrType, ptr.payload_index);
            if (zir.refSlice(extra.end, 1)[0] != body[body.len - 2].toRef()) return error.UnsupportedSignature;
            if (zir.instructions.items(.tag)[@backingInt(body[body.len - 2])] == .field_ptr_load) {
                _ = try typeExpr(zir, body[0 .. body.len - 1], body[body.len - 2].toRef(), params);
            } else for (body[0 .. body.len - 2]) |step| switch (zir.instructions.items(.tag)[@backingInt(step)]) {
                .ref, .dbg_stmt => {},
                else => return error.UnsupportedSignature,
            };
            const child = try direct(extra.data.elem_type, params);
            const slice: Slice = .{ .parameter = if (child == .parameter) child.parameter else null, .elem = extra.data.elem_type, .writable = ptr.flags.is_mutable, .aligned = last };
            return .{ .params = args, .result = .{ .slice = slice }, .wrapper = .fallible, .error_set = set, .optional_payload = optional };
        }
    }
    if (!optional and body.len == 1 and body[0].toRef() == ref and zir.instructions.items(.tag)[@backingInt(body[0])] == .block) {
        const block = zir.extraData(Inst.Block, zir.instructions.items(.data)[@backingInt(body[0])].pl_node.payload_index);
        if (block.data.body_len == 2 and zir.instructions.items(.tag)[@backingInt(zir.bodySlice(block.end, 2)[0])] == .is_non_null)
            return .{ .params = args, .result = .{ .ref = ref }, .wrapper = .fallible, .error_set = set, .optional_payload = false };
    }
    const result = try typeExpr(zir, body, ref, params);
    const named_pointer = result == .pointer and result.pointer.child == .named and !result.pointer.many;
    if (optional and result != .slice and result != .parameter and result != .ref and !named_pointer) return error.UnsupportedSignature;
    return .{ .params = args, .result = result, .wrapper = .fallible, .error_set = set, .optional_payload = optional };
}

pub const Call = struct {
    name: []const u8,
    inst: Inst.Index,
    start: usize,
    count: usize,
    params: []const Inst.Index,
    receiver_type_of: ?usize = null,

    pub fn argument(call: Call, zir: Zir, i: usize) []const Inst.Index {
        const begin = if (i == 0) call.count else zir.extra[call.start + i - 1];
        return zir.bodySlice(call.start + begin, zir.extra[call.start + i] - begin);
    }

    pub fn forwards(call: Call, zir: Zir, i: usize, param: Inst.Index) Error!bool {
        const body = call.argument(zir, i);
        return body.len == 1 and try operand(zir, call.inst, body[0]) == param.toRef();
    }

    pub fn typeArgument(call: Call, zir: Zir, i: usize) Error!Type {
        return typeBody(zir, call.inst, call.argument(zir, i), call.params);
    }
};

/// The receiver of @import(...).F(...) is a reference to the imported namespace.
pub fn importedCall(zir: Zir, body: []const Inst.Index) Error!Call {
    const tags = zir.instructions.items(.tag);
    const data = zir.instructions.items(.data);
    if (body.len != 4 or tags[@backingInt(body[0])] != .import or tags[@backingInt(body[1])] != .ref or
        data[@backingInt(body[1])].un_tok.operand != body[0].toRef() or tags[@backingInt(body[2])] != .dbg_stmt or
        tags[@backingInt(body[3])] != .field_call) return error.UnsupportedSignature;
    const call = zir.extraData(Inst.FieldCall, data[@backingInt(body[3])].pl_node.payload_index);
    if (call.data.obj_ptr != body[1].toRef()) return error.UnsupportedSignature;
    return .{ .name = zir.nullTerminatedString(call.data.field_name_start), .inst = body[3], .start = call.end, .count = call.data.flags.args_len, .params = &.{} };
}

pub fn directCall(zir: Zir, body: []const Inst.Index, result: Inst.Ref, params: []const Inst.Index) Error!Call {
    return namedCall(zir, body, result, params, &.{});
}

pub fn factoryCall(zir: Zir, body: []const Inst.Index, result: Inst.Ref) Error!Call {
    if (body.len != 0 and zir.instructions.items(.tag)[@backingInt(body[body.len - 1])] == .field_call)
        return qualifiedCall(zir, body, result, &.{});
    return directCall(zir, body, result, &.{});
}

// Sema evaluates the call, so its receiver must account for every
// preceding instruction other than field and call debug locations.
fn qualifiedCall(zir: Zir, body: []const Inst.Index, result: Inst.Ref, params: []const Inst.Index) Error!Call {
    const tags = zir.instructions.items(.tag);
    const data = zir.instructions.items(.data);
    const last = body[body.len - 1];
    if (body.len < 3 or result != last.toRef() or tags[@backingInt(body[body.len - 2])] != .dbg_stmt or tags[@backingInt(body[0])] != .decl_ref) return error.UnsupportedSignature;
    var receiver = body[0].toRef();
    for (body[1 .. body.len - 2]) |step| {
        if (tags[@backingInt(step)] == .dbg_stmt) continue;
        if (tags[@backingInt(step)] != .field_ptr or zir.extraData(Inst.Field, data[@backingInt(step)].pl_node.payload_index).data.lhs != receiver) return error.UnsupportedSignature;
        receiver = step.toRef();
    }
    const call = zir.extraData(Inst.FieldCall, data[@backingInt(last)].pl_node.payload_index);
    if (call.data.obj_ptr != receiver) return error.UnsupportedSignature;
    return .{ .name = zir.nullTerminatedString(call.data.field_name_start), .inst = last, .start = call.end, .count = call.data.flags.args_len, .params = params };
}

// @field(root, @tagName(parameter)).Member, optionally behind a slice.
fn tagMember(zir: Zir, expr: []const Inst.Index, params: []const Parameter) Error!?Type {
    const tags = zir.instructions.items(.tag);
    const data = zir.instructions.items(.data);
    const last = expr[expr.len - 1];
    const slice = tags[@backingInt(last)] == .ptr_type;
    const body = expr[0 .. expr.len - @intFromBool(slice)];
    if (body.len < 4) return null;
    const load = body[body.len - 1];
    const named = body[body.len - 2];
    const tag = body[body.len - 3];
    if (tags[@backingInt(load)] != .field_ptr_load or tags[@backingInt(named)] != .field_ptr_named or tags[@backingInt(tag)] != .tag_name) return null;
    const field = zir.extraData(Inst.Field, data[@backingInt(load)].pl_node.payload_index).data;
    const select = zir.extraData(Inst.FieldNamed, data[@backingInt(named)].pl_node.payload_index).data;
    if (field.lhs != named.toRef() or select.field_name != tag.toRef()) return error.UnsupportedSignature;
    for (body[0 .. body.len - 3]) |step| switch (tags[@backingInt(step)]) {
        .decl_ref, .import, .ref, .field_ptr => {},
        else => return error.UnsupportedSignature,
    };
    const source = data[@backingInt(tag)].un_node.operand;
    const slot = for (params, 0..) |param, i| {
        if (param.is_comptime and param.inst.toRef() == source) break i;
    } else return error.UnsupportedSignature;
    var ty: Type = .{ .tag_member = .{ .root = select.lhs, .parameter = slot, .member = zir.nullTerminatedString(field.field_name_start), .slice = .none } };
    if (slice) {
        const ptr = data[@backingInt(last)].ptr_type;
        var flags = ptr.flags;
        flags.is_mutable = false;
        if (ptr.size != .slice or @as(u8, @bitCast(flags)) != 0 or zir.extraData(Inst.PtrType, ptr.payload_index).data.elem_type != load.toRef()) return error.UnsupportedSignature;
        ty.tag_member.slice = if (ptr.flags.is_mutable) .mutable else .constant;
    }
    return ty;
}

fn computedSlice(zir: Zir, owner: Inst.Index, body: []const Inst.Index, params: []const Inst.Index, captures: []const Inst.Capture) Error!?Type {
    const tags = zir.instructions.items(.tag);
    if (body.len != 5 or tags[@backingInt(body[2])] != .call or tags[@backingInt(body[3])] != .ptr_type) return null;
    const ptr = zir.instructions.items(.data)[@backingInt(body[3])].ptr_type;
    if (ptr.size != .slice) return null;
    var flags = ptr.flags;
    flags.is_mutable = false;
    if (@as(u8, @bitCast(flags)) != 0 or try operand(zir, owner, body[4]) != body[3].toRef()) return error.UnsupportedSignature;
    const elem = zir.extraData(Inst.PtrType, ptr.payload_index).data.elem_type;
    return .{ .computed_slice = .{ .child = try namedCall(zir, body[0..3], elem, params, captures), .writable = ptr.flags.is_mutable } };
}

fn namedCall(zir: Zir, body: []const Inst.Index, result: Inst.Ref, params: []const Inst.Index, captures: []const Inst.Capture) Error!Call {
    const tags = zir.instructions.items(.tag);
    const data = zir.instructions.items(.data);
    if (body.len != 3 or tags[@backingInt(body[1])] != .dbg_stmt or
        tags[@backingInt(body[2])] != .call or result != body[2].toRef()) return error.UnsupportedSignature;
    const call = zir.extraData(Inst.Call, data[@backingInt(body[2])].pl_node.payload_index);
    if (call.data.callee != body[0].toRef()) return error.UnsupportedSignature;
    const name = if (tags[@backingInt(body[0])] == .decl_val) data[@backingInt(body[0])].str_tok.get(zir) else capturedName(zir, captures, body[0]) orelse return error.UnsupportedSignature;
    return .{ .name = name, .inst = body[2], .start = call.end, .count = call.data.flags.args_len, .params = params };
}

pub fn capturedName(zir: Zir, captures: []const Inst.Capture, inst: Inst.Index) ?[]const u8 {
    const slot = captureSlot(zir, inst) orelse return null;
    if (slot >= captures.len) return null;
    const capture = captures[slot].unwrap();
    return if (capture == .decl_val) zir.nullTerminatedString(capture.decl_val) else null;
}

pub fn comptimeParameters(zir: Zir, func: Inst.Index, buf: []Parameter) Error!void {
    const sig = try decode(zir, func, buf);
    if (sig.params.len != buf.len or sig.wrapper != .plain or sig.result != .ref or sig.result.ref != .type_type)
        return error.UnsupportedSignature;
    for (sig.params) |param| if (!param.is_comptime) return error.UnsupportedSignature;
}

pub fn typeParameters(zir: Zir, func: Inst.Index, buf: []Parameter) Error!void {
    try comptimeParameters(zir, func, buf);
    for (buf) |param| if (!param.isTypeArgument()) return error.UnsupportedSignature;
}

/// Account for the entire body so no comptime work is skipped.
pub fn typeFunction(zir: Zir, func: Inst.Index, buf: []Parameter) Error!Type {
    try typeParameters(zir, func, buf);
    const info = zir.getFnInfo(func);
    const params = info.param_body[0..info.total_params_len];
    const body = info.body;
    const tags = zir.instructions.items(.tag);
    if (body.len < 3 or tags[@backingInt(body[body.len - 3])] != .dbg_stmt or
        tags[@backingInt(body[body.len - 2])] != .restore_err_ret_index_fn_entry or tags[@backingInt(body[body.len - 1])] != .ret_node)
        return error.UnsupportedSignature;
    const result = zir.instructions.items(.data)[@backingInt(body[body.len - 1])].un_node.operand;
    if (body.len == 3) return direct(result, params);
    if (tags[@backingInt(body[0])] != .dbg_stmt) return error.UnsupportedSignature;
    return .{ .type_call = try directCall(zir, body[1 .. body.len - 3], result, params) };
}

pub fn comptimeOnly(zir: Zir, ref: Inst.Ref) bool {
    return switch (ref) {
        .type_type, .comptime_int_type, .comptime_float_type, .enum_literal_type, .null_type, .undefined_type => true,
        else => singletonType(zir, ref.toIndex() orelse return false) != null,
    };
}

pub fn singletonType(zir: Zir, query: Inst.Index) ?Inst.Ref {
    const inst = zir.instructions.get(@backingInt(query));
    if (inst.tag != .typeof_builtin) return null;
    const block = zir.extraData(Inst.Block, inst.data.pl_node.payload_index);
    if (block.data.body_len != 1) return null;
    return switch (operand(zir, query, zir.bodySlice(block.end, 1)[0]) catch return null) {
        .null_value => .null_type,
        .undef => .undefined_type,
        else => null,
    };
}

fn direct(ref: Inst.Ref, params: []const Inst.Index) Error!Type {
    if (ref == .slice_const_u8_type) return .{ .slice = .{ .parameter = null, .elem = .u8_type, .writable = false } };
    const index = ref.toIndex() orelse return .{ .ref = ref };
    return .{ .parameter = std.mem.findScalar(Inst.Index, params, index) orelse return error.UnsupportedSignature };
}

fn typeBody(zir: Zir, owner: Inst.Index, body: []const Inst.Index, params: []const Inst.Index) Error!Type {
    return typeExpr(zir, body[0 .. body.len - 1], try operand(zir, owner, body[body.len - 1]), params);
}

fn computedTypeQuery(zir: Zir, query: Inst.Index) Error!bool {
    const inst = zir.instructions.get(@backingInt(query));
    if (inst.tag == .extended and inst.data.extended.opcode == .typeof_peer) {
        const peer = zir.extraData(Inst.TypeOfPeer, inst.data.extended.operand);
        // Bare parameters retain the signature's direct peer resolution.
        if (peer.data.body_len <= 1) return false;
        const steps = zir.bodySlice(peer.data.body_index, peer.data.body_len);
        if (try operand(zir, query, steps[steps.len - 1]) != .void_value) return error.UnsupportedSignature;
        for (steps[0 .. steps.len - 1]) |step| switch (zir.instructions.items(.tag)[@backingInt(step)]) {
            .dbg_stmt, .ref, .field_ptr, .field_ptr_load => {},
            else => return error.UnsupportedSignature,
        };
        return true;
    }
    if (inst.tag != .typeof_builtin) return false;
    const block = zir.extraData(Inst.Block, inst.data.pl_node.payload_index);
    if (block.data.body_len <= 1) return false;
    const steps = zir.bodySlice(block.end, block.data.body_len);
    const projection = (try operand(zir, query, steps[steps.len - 1])).toIndex() orelse return error.UnsupportedSignature;
    return switch (zir.instructions.items(.tag)[@backingInt(projection)]) {
        .elem_ptr_load, .field_ptr_load, .call, .field_call => true,
        else => error.UnsupportedSignature,
    };
}

pub fn typeOfParameter(zir: Zir, query: Inst.Index, params: []const Inst.Index) Error!usize {
    const block = zir.extraData(Inst.Block, zir.instructions.items(.data)[@backingInt(query)].pl_node.payload_index);
    if (block.data.body_len != 1) return error.UnsupportedSignature;
    const ref = try operand(zir, query, zir.bodySlice(block.end, 1)[0]);
    return switch (try direct(ref, params)) {
        .parameter => |i| i,
        else => error.UnsupportedSignature,
    };
}

pub fn fixedArray(zir: Zir, body: []const Inst.Index, result: Inst.Ref, params: []const Inst.Index) Error!?Array {
    return arrayExpr(zir, body, result, params, .fixed);
}

// A non-generic function has no parameter substitutions, but can still
// compute its array length by calling a function in its declaration scope.
pub fn signatureArray(zir: Zir, body: []const Inst.Index, result: Inst.Ref) Error!?Array {
    return arrayExpr(zir, body, result, &.{}, .parameter);
}

fn arrayExpr(zir: Zir, body: []const Inst.Index, result: Inst.Ref, params: []const Inst.Index, context: enum { fixed, parameter, result }) Error!?Array {
    if (body.len == 0) return null;
    const last = body[body.len - 1];
    if (result != last.toRef()) return null;
    const inst = zir.instructions.get(@backingInt(last));
    var index = body.len - 1;
    if (inst.tag == .ptr_type) {
        const ptr = inst.data.ptr_type;
        var flags = ptr.flags;
        flags.is_mutable = false;
        if (index == 0 or ptr.size != .one or @as(u8, @bitCast(flags)) != 0) return null;
        index -= 1;
        if (zir.extraData(Inst.PtrType, ptr.payload_index).data.elem_type != body[index].toRef()) return null;
    }
    const array = zir.instructions.get(@backingInt(body[index]));
    const mode: Array.Mode = if (inst.tag != .ptr_type) .value else if (inst.data.ptr_type.flags.is_mutable) .writable else .read_only;
    const root = body[index];
    var elem_call: ?Call = null;
    // AstGen emits the element after the length. Peel off its declaration
    // or call before looking for the last instruction of the length.
    if (context == .result and mode == .value and array.tag == .array_type and index != 0) {
        const bin = zir.extraData(Inst.Bin, array.data.pl_node.payload_index).data;
        if (bin.rhs == body[index - 1].toRef()) switch (zir.instructions.items(.tag)[@backingInt(body[index - 1])]) {
            .decl_val => index -= 1,
            .call => if (index >= 3) {
                elem_call = try directCall(zir, body[index - 3 .. index], bin.rhs, params);
                index -= 3;
            },
            else => {},
        };
    }
    if (context != .fixed and index != 0 and (array.tag == .array_type or array.tag == .array_type_sentinel)) {
        const ty = if (array.tag == .array_type_sentinel) zir.extraData(Inst.ArrayTypeSentinel, array.data.pl_node.payload_index).data else blk: {
            const bin = zir.extraData(Inst.Bin, array.data.pl_node.payload_index).data;
            break :blk Inst.ArrayTypeSentinel{ .len = bin.lhs, .elem_type = bin.rhs, .sentinel = .none };
        };
        const last_step = body[index - 1];
        const tag = zir.instructions.items(.tag)[@backingInt(last_step)];
        const call_field = if (tag == .field_ptr_load and index >= 3) blk: {
            const field = zir.extraData(Inst.Field, zir.instructions.items(.data)[@backingInt(last_step)].pl_node.payload_index).data;
            const base = zir.instructions.get(@backingInt(body[index - 2]));
            break :blk field.lhs == body[index - 2].toRef() and base.tag == .ref and
                base.data.un_tok.operand == body[index - 3].toRef() and zir.instructions.items(.tag)[@backingInt(body[index - 3])] == .call;
        } else false;
        if (ty.len == last_step.toRef() and (tag == .call or tag == .field_call or tag == .block or call_field or (ty.sentinel != .none and tag == .mul))) {
            for (body[0 .. index - 1]) |step| switch (zir.instructions.items(.tag)[@backingInt(step)]) {
                .call => if (!call_field or step != body[index - 3]) return error.UnsupportedSignature,
                .decl_val, .dbg_stmt, .decl_ref, .ref, .field_ptr_load, .int => {},
                else => return error.UnsupportedSignature,
            };
            if (ty.sentinel != .none and (mode == .value or ty.sentinel != .zero)) return error.UnsupportedSignature;
            return .{ .mode = mode, .params = params, .len = ty.len, .named_len = false, .computed = root, .elem = ty.elem_type, .elem_call = elem_call, .sentinel = if (ty.sentinel == .none) null else 0 };
        }
    }
    if (array.tag != .array_type) return null;
    const bin = zir.extraData(Inst.Bin, array.data.pl_node.payload_index).data;
    var named_len = false;
    var computed_field = false;
    var in_length = false;
    var child = bin.rhs;
    var it = std.mem.reverseIterator(body[0..index]);
    while (it.next()) |i| {
        // AstGen emits the length before the element type. A name can be
        // an operand of the length rather than its final instruction.
        if (i.toRef() == bin.lhs) in_length = true;
        switch (zir.instructions.items(.tag)[@backingInt(i)]) {
            .optional_type => if (i.toRef() != bin.rhs) return error.UnsupportedSignature,
            .ptr_type => {
                const ptr = zir.instructions.items(.data)[@backingInt(i)].ptr_type;
                if (i.toRef() != bin.rhs) return error.UnsupportedSignature;
                if (ptr.size != .slice and (mode != .value or (ptr.size != .many and ptr.size != .one))) return error.UnsupportedSignature;
            },
            .array_type, .vector_type => {
                if (i.toRef() != child) return error.UnsupportedSignature;
                child = zir.extraData(Inst.Bin, zir.instructions.items(.data)[@backingInt(i)].pl_node.payload_index).data.rhs;
            },
            .decl_val, .decl_ref, .import, .extended => |tag| {
                if (tag == .extended and captureSlot(zir, i) == null) return error.UnsupportedSignature;
                if (in_length) named_len = true;
            },
            .shl, .typeof_log2_int_type, .as_shift_operand => {},
            .field_ptr_named, .field_ptr_named_load => {
                if (!in_length or context != .result) return error.UnsupportedSignature;
                computed_field = true;
            },
            .int, .int_type, .typeof_builtin, .type_info, .ref, .field_ptr, .field_ptr_load, .div, .div_exact, .div_ceil, .add, .sub, .mul, .size_of, .bit_size_of => {},
            else => return error.UnsupportedSignature,
        }
    }
    return .{
        .mode = mode,
        .params = params,
        .len = bin.lhs,
        .named_len = named_len,
        .computed = if (computed_field) root else null,
        .elem = bin.rhs,
        .elem_call = elem_call,
    };
}

// AstGen emits @Int operands inline in a signature and in separate
// comptime blocks inside a runtime body. Reject effects in either form.
fn intOperands(zir: Zir, body: []const Inst.Index) Error!void {
    for (body) |i| {
        const item = zir.instructions.get(@backingInt(i));
        switch (item.tag) {
            .int, .int_type, .decl_literal, .typeof_builtin, .type_info, .ref, .field_ptr, .field_ptr_load, .add, .sub, .mul, .min, .max, .bit_size_of => {},
            .decl_ref, .decl_val, .import, .enum_literal, .cmp_eq, .cmp_neq, .int_from_bool, .as_node, .block, .dbg_stmt, .switch_block => {},
            .extended => if (item.data.extended.opcode != .std_lang_value and item.data.extended.opcode != .closure_get) return error.UnsupportedSignature,
            else => return error.UnsupportedSignature,
        }
    }
}

pub fn typeInfoOperand(zir: Zir, field: Inst.Field) ?Inst.Ref {
    const ptr = field.lhs.toIndex() orelse return null;
    const ref = zir.instructions.get(@backingInt(ptr));
    if (ref.tag != .ref) return null;
    const info = zir.instructions.get(@backingInt(ref.data.un_tok.operand.toIndex() orelse return null));
    if (info.tag != .type_info) return null;
    return info.data.un_node.operand;
}

fn optionalPointerSlot(zir: Zir, body: []const Inst.Index) !bool {
    if (body.len < 4) return false;
    const outer = zir.instructions.get(@backingInt(body[body.len - 1])).data.ptr_type;
    const opt = body[body.len - 2];
    const inner = body[body.len - 3];
    if (outer.size != .one or zir.extraData(Inst.PtrType, outer.payload_index).data.elem_type != opt.toRef()) return false;
    const slot = zir.instructions.get(@backingInt(opt));
    if (slot.tag != .optional_type or slot.data.un_node.operand != inner.toRef()) return false;
    const ptr = zir.instructions.get(@backingInt(inner));
    if (ptr.tag != .ptr_type or ptr.data.ptr_type.size != .one) return false;
    const leaf = zir.extraData(Inst.PtrType, ptr.data.ptr_type.payload_index).data.elem_type;
    return (try names.setPrefix(&zir, body, leaf)).len == 3;
}

pub fn pointerChildBlock(zir: Zir, body: []const Inst.Index, result: Inst.Ref) bool {
    const tags = zir.instructions.items(.tag);
    if (body.len != 6 and !(body.len == 7 and tags[@backingInt(body[0])] == .str)) return false;
    const source = body[body.len - 6];
    const member = body[body.len - 2];
    const tag = tags[@backingInt(source)];
    return member.toRef() == result and (tag == .typeof_builtin or tag == .field_type_ref) and
        typeInfoMember(zir, member, "pointer", "child") == source.toRef();
}

pub fn typeInfoMember(zir: Zir, i: Inst.Index, kind: []const u8, name: []const u8) ?Inst.Ref {
    const load = zir.instructions.get(@backingInt(i));
    if (load.tag != .field_ptr_load) return null;
    const member = zir.extraData(Inst.Field, load.data.pl_node.payload_index).data;
    return typeInfoField(zir, member, kind, name);
}

pub fn typeInfoField(zir: Zir, member: Inst.Field, kind: []const u8, name: []const u8) ?Inst.Ref {
    const owner = zir.instructions.get(@backingInt(member.lhs.toIndex() orelse return null));
    if (owner.tag != .field_ptr or !std.mem.eql(u8, zir.nullTerminatedString(member.field_name_start), name)) return null;
    const field = zir.extraData(Inst.Field, owner.data.pl_node.payload_index).data;
    if (!std.mem.eql(u8, zir.nullTerminatedString(field.field_name_start), kind)) return null;
    return typeInfoOperand(zir, field);
}

// AstGen shares a single ref for both uses of &x in a type body. Only
// that identity is known here: distinct comptime parameters can alias.
fn addressChoice(zir: Zir, addr: Inst.Index, block: Inst.Index, params: []const Inst.Index) Error!Type {
    const tags = zir.instructions.items(.tag);
    const data = zir.instructions.items(.data);
    if (tags[@backingInt(addr)] != .ref) return error.UnsupportedSignature;
    const param = data[@backingInt(addr)].un_tok.operand.toIndex() orelse return error.UnsupportedSignature;
    switch (tags[@backingInt(param)]) {
        .param_comptime, .param_anytype_comptime => {},
        else => return error.UnsupportedSignature,
    }
    if (std.mem.findScalar(Inst.Index, params, param) == null) return error.UnsupportedSignature;

    const info = zir.extraData(Inst.Block, data[@backingInt(block)].pl_node.payload_index);
    if (info.data.body_len != 2) return error.UnsupportedSignature;
    const steps = zir.bodySlice(info.end, 2);
    const equal = switch (tags[@backingInt(steps[0])]) {
        .cmp_eq => true,
        .cmp_neq => false,
        else => return error.UnsupportedSignature,
    };
    const bin = zir.extraData(Inst.Bin, data[@backingInt(steps[0])].pl_node.payload_index).data;
    if (bin.lhs != addr.toRef() or bin.rhs != addr.toRef() or tags[@backingInt(steps[1])] != .condbr) return error.UnsupportedSignature;
    const branch = zir.extraData(Inst.CondBr, data[@backingInt(steps[1])].pl_node.payload_index);
    if (branch.data.condition != steps[0].toRef()) return error.UnsupportedSignature;
    const arm = if (equal)
        zir.bodySlice(branch.end, branch.data.then_body_len)
    else
        zir.bodySlice(branch.end + branch.data.then_body_len, branch.data.else_body_len);
    return direct(try choiceArm(zir, block, arm), params);
}

fn choiceArm(zir: Zir, block: Inst.Index, arm: []const Inst.Index) Error!Inst.Ref {
    if (arm.len != 1) return error.UnsupportedSignature;
    const end = zir.instructions.get(@backingInt(arm[0]));
    if (end.tag != .@"break") return error.UnsupportedSignature;
    const br = end.data.@"break";
    if (zir.extraData(Inst.Break, br.payload_index).data.block_inst != block) return error.UnsupportedSignature;
    return br.operand;
}

fn choiceType(zir: Zir, block: Inst.Index, arm: []const Inst.Index, params: []const Inst.Index) Error!ChoiceArm {
    if (arm.len == 1) return .{ .ref = try choiceArm(zir, block, arm) };
    if (arm.len != 3 or zir.instructions.items(.tag)[@backingInt(arm[0])] != .typeof_builtin) return error.UnsupportedSignature;
    const cast = zir.instructions.get(@backingInt(arm[1]));
    if (cast.tag != .as_node or try choiceArm(zir, block, arm[2..]) != arm[1].toRef()) return error.UnsupportedSignature;
    const as = zir.extraData(Inst.As, cast.data.pl_node.payload_index).data;
    if (as.dest_type != .type_type or as.operand != arm[0].toRef()) return error.UnsupportedSignature;
    return .{ .type_of = try typeOfParameter(zir, arm[0], params) };
}

fn typeExpr(zir: Zir, body: []const Inst.Index, result: Inst.Ref, params: []const Inst.Index) Error!Type {
    if (body.len == 0) return direct(result, params);
    if (try fixedArray(zir, body, result, params)) |array| return .{ .array = array };
    const last = body[body.len - 1];
    if (body.len == 4 and result == last.toRef()) {
        if (typeInfoMember(zir, last, "vector", "child")) |operand_ref| {
            const ty = try direct(operand_ref, params);
            if (ty == .parameter) return .{ .vector_child = ty.parameter };
        }
    }
    if (result == last.toRef() and zir.instructions.items(.tag)[@backingInt(last)] == .vector_type) {
        const args = zir.extraData(Inst.Bin, zir.instructions.items(.data)[@backingInt(last)].pl_node.payload_index).data;
        for (body[0 .. body.len - 1]) |step| switch (zir.instructions.items(.tag)[@backingInt(step)]) {
            .int => {},
            .decl_val => if (step.toRef() != args.lhs) return error.UnsupportedSignature,
            else => return error.UnsupportedSignature,
        };
        return .{ .ref = result };
    }
    if (zir.instructions.items(.tag)[@backingInt(last)] == .field_call)
        return .{ .type_call = try qualifiedCall(zir, body, result, params) };
    if (zir.instructions.items(.tag)[@backingInt(last)] == .call) {
        // AstGen hoists parameter addresses out of @TypeOf in call arguments.
        var start: usize = 0;
        while (zir.instructions.items(.tag)[@backingInt(body[start])] == .ref) : (start += 1) {
            if (try direct(zir.instructions.items(.data)[@backingInt(body[start])].un_tok.operand, params) != .parameter)
                return error.UnsupportedSignature;
        }
        return .{ .type_call = try directCall(zir, body[start..], result, params) };
    }
    // Leave qualified names to the declaring file's resolver.
    if (result == last.toRef() and zir.instructions.items(.tag)[@backingInt(last)] == .field_ptr_load) {
        for (body[0 .. body.len - 1]) |step| switch (zir.instructions.items(.tag)[@backingInt(step)]) {
            .decl_ref, .import, .ref, .field_ptr => {},
            else => return error.UnsupportedSignature,
        };
        return .{ .ref = result };
    }
    if (result == last.toRef() and zir.instructions.items(.tag)[@backingInt(last)] == .reify_int) {
        try intOperands(zir, body[0 .. body.len - 1]);
        return .{ .reify_int = .{ .params = params, .inst = last } };
    }
    if (result != last.toRef()) return error.UnsupportedSignature;
    const inst = zir.instructions.get(@backingInt(last));
    if (inst.tag == .field_type_ref) {
        for (body[0 .. body.len - 1]) |step| switch (zir.instructions.items(.tag)[@backingInt(step)]) {
            .decl_val, .decl_ref, .import, .ref, .field_ptr, .field_ptr_load, .str => {},
            else => return error.UnsupportedSignature,
        };
        return .{ .ref = result };
    }
    if (body.len == 2 and inst.tag == .block) return addressChoice(zir, body[0], last, params);
    if (inst.tag == .optional_payload_safe and body.len >= 4 and captureSlot(zir, body[0]) != null) {
        const load = body[body.len - 2];
        const tags = zir.instructions.items(.tag);
        if (tags[@backingInt(load)] != .elem_ptr_load or inst.data.un_node.operand != load.toRef()) return error.UnsupportedSignature;
        for (body[1 .. body.len - 2]) |step| switch (tags[@backingInt(step)]) {
            .ref, .field_ptr, .add, .int => {},
            else => return error.UnsupportedSignature,
        };
        return .{ .ref = result };
    }
    if (body.len != 1 and inst.tag != .ptr_type) return error.UnsupportedSignature;
    if (inst.tag == .ptr_type and inst.data.ptr_type.flags.has_sentinel and (inst.data.ptr_type.size == .many or inst.data.ptr_type.size == .slice)) {
        const ptr = inst.data.ptr_type;
        var flags = ptr.flags;
        flags.has_sentinel = false;
        if (ptr.size == .slice) flags.is_mutable = false;
        if (@as(u8, @bitCast(flags)) != 0) return error.UnsupportedSignature;
        const info = zir.extraData(Inst.PtrType, ptr.payload_index);
        // AstGen folds the coercion to u8, leaving no as_node.
        if (body.len == 1 and ptr.size == .slice and info.data.elem_type == .u8_type and zir.extra[info.end] == @backingInt(Inst.Ref.zero_u8))
            return .{ .slice = .{ .parameter = null, .sentinel = .zero, .elem = .u8_type, .writable = ptr.flags.is_mutable } };
        const captured = body.len == 3 and ptr.size == .slice and info.data.elem_type == body[0].toRef() and captureSlot(zir, body[0]) != null;
        if (!captured and body.len != 2) return error.UnsupportedSignature;
        const coercion = body[body.len - 2];
        const first = zir.instructions.get(@backingInt(coercion));
        if (first.tag != .as_node or zir.extra[info.end] != @backingInt(coercion.toRef())) return error.UnsupportedSignature;
        const cast = zir.extraData(Inst.As, first.data.pl_node.payload_index).data;
        const child: Type = if (captured) .{ .ref = info.data.elem_type } else try direct(info.data.elem_type, params);
        const sentinel = try direct(cast.operand, params);
        if (cast.dest_type != info.data.elem_type) return error.UnsupportedSignature;
        if (ptr.size == .many) {
            if (child != .parameter) return error.UnsupportedSignature;
            return .{ .pointer = .{
                .child = .{ .parameter = child.parameter },
                .writable = false,
                .many = true,
                .many_sentinel = if (cast.operand == .zero) .zero else if (sentinel == .parameter) .{ .parameter = sentinel.parameter } else return error.UnsupportedSignature,
            } };
        }
        if (sentinel != .parameter) return error.UnsupportedSignature;
        return .{ .slice = .{
            .parameter = try Slice.childParameter(child),
            .sentinel = .{ .parameter = sentinel.parameter },
            .elem = info.data.elem_type,
            .writable = ptr.flags.is_mutable,
        } };
    }
    switch (inst.tag) {
        .int_type, .decl_val, .error_set_decl => return .{ .ref = body[0].toRef() },
        .block => {
            const block = zir.extraData(Inst.Block, inst.data.pl_node.payload_index);
            const steps = zir.bodySlice(block.end, block.data.body_len);
            // A computed condition needs the callee's bindings. Keep the
            // entire block so evaluation checks only the selected arm.
            if (steps.len == 2) {
                const tags = zir.instructions.items(.tag);
                if (tags[@backingInt(steps[0])] == .cmp_eq and tags[@backingInt(steps[1])] == .condbr) return .{ .ref = result };
            }
            if (steps.len != 1 and steps.len != 3) return error.UnsupportedSignature;
            const step = zir.instructions.get(@backingInt(steps[steps.len - 1]));
            if (step.tag != .condbr) return error.UnsupportedSignature;
            const branch = zir.extraData(Inst.CondBr, step.data.pl_node.payload_index);
            const yes = try choiceType(zir, last, zir.bodySlice(branch.end, branch.data.then_body_len), params);
            const no = try choiceType(zir, last, zir.bodySlice(branch.end + branch.data.then_body_len, branch.data.else_body_len), params);
            if (steps.len == 3) {
                const cmp = zir.instructions.get(@backingInt(steps[1]));
                if (zir.instructions.items(.tag)[@backingInt(steps[0])] != .typeof_builtin or branch.data.condition != steps[1].toRef()) return error.UnsupportedSignature;
                if (cmp.tag != .cmp_eq and cmp.tag != .cmp_neq) return error.UnsupportedSignature;
                const bin = zir.extraData(Inst.Bin, cmp.data.pl_node.payload_index).data;
                const ty = if (bin.lhs == steps[0].toRef()) bin.rhs else if (bin.rhs == steps[0].toRef()) bin.lhs else return error.UnsupportedSignature;
                if (@backingInt(ty) > @backingInt(Inst.Ref.enum_literal_type)) return error.UnsupportedSignature;
                return .{ .choice = .{
                    .parameter = try typeOfParameter(zir, steps[0], params),
                    .type_is = ty,
                    .yes = if (cmp.tag == .cmp_eq) yes else no,
                    .no = if (cmp.tag == .cmp_eq) no else yes,
                } };
            }
            const condition = try direct(branch.data.condition, params);
            if (condition != .parameter) return error.UnsupportedSignature;
            return .{ .choice = .{ .parameter = condition.parameter, .yes = yes, .no = no } };
        },
        .block_inline => {
            const block = zir.extraData(Inst.Block, inst.data.pl_node.payload_index);
            const inner = zir.bodySlice(block.end, block.data.body_len);
            const func = (try operand(zir, body[0], inner[inner.len - 1])).toIndex() orelse return error.UnsupportedSignature;
            const tag = zir.instructions.items(.tag)[@backingInt(func)];
            if (tag != .func and tag != .func_fancy) return error.UnsupportedSignature;
            const info = zir.getFnInfo(func);
            if (info.param_body_inst != body[0] or info.body.len != 0 or inner[inner.len - 2] != func) return error.UnsupportedSignature;
            // Prototype return types are evaluated in the enclosing block.
            const start = Callback.resultStart(zir, func, inner, info.total_params_len) catch return error.UnsupportedSignature;
            const result_body = inner[start.index .. inner.len - 2];
            if (result_body.len == 1 and zir.instructions.items(.tag)[@backingInt(result_body[0])] == .block) {
                if (try typeExpr(zir, result_body, info.ret_ty_ref, params) != .ref) return error.UnsupportedSignature;
            } else if (result_body.len != 0) _ = try Callback.checkType(zir, result_body, info.ret_ty_ref, &.{});
            return .{ .prototype = .{ .func = func, .outer = params, .is_inline = start.is_inline } };
        },
        .ptr_type => {
            const ptr = inst.data.ptr_type;
            const extra = zir.extraData(Inst.PtrType, ptr.payload_index);
            const elem = extra.data.elem_type;
            var flags = ptr.flags;
            flags.is_mutable = false;
            flags.has_align = false;
            if (ptr.size == .slice and body.len == 1 and !ptr.flags.has_align) flags.is_volatile = false;
            if (@as(u8, @bitCast(flags)) != 0) return error.UnsupportedSignature;
            const alignment = if (ptr.flags.has_align) zir.refSlice(extra.end, 1)[0] else null;
            if (alignment) |a| {
                if (ptr.size == .c) return error.UnsupportedSignature;
                if (ptr.size == .many) {
                    if (!capturedAlignment(zir, body[0 .. body.len - 1], a)) return error.UnsupportedSignature;
                } else if (a.toIndex()) |i| {
                    if (body.len < 2 or body[body.len - 2] != i) return error.UnsupportedSignature;
                    if (ptr.size == .slice and zir.instructions.items(.tag)[@backingInt(i)] == .field_ptr_load) {
                        _ = try typeExpr(zir, body[0 .. body.len - 1], a, params);
                    } else if (body.len > 2) {
                        if (zir.instructions.items(.tag)[@backingInt(i)] != .field_call) return error.UnsupportedSignature;
                        for (body[0 .. body.len - 2]) |step| switch (zir.instructions.items(.tag)[@backingInt(step)]) {
                            .ref, .dbg_stmt => {},
                            else => return error.UnsupportedSignature,
                        };
                    }
                } else if (body.len != 1) return error.UnsupportedSignature;
            } else if (body.len != 1) {
                const child_expr = body[0 .. body.len - 1];
                const end = child_expr[child_expr.len - 1];
                if (elem != end.toRef()) return error.UnsupportedSignature;
                const tag = zir.instructions.items(.tag)[@backingInt(end)];
                if (ptr.size == .slice and tag == .call) {
                    const call = try directCall(zir, child_expr, elem, params);
                    return .{ .computed_slice = .{ .child = call, .writable = ptr.flags.is_mutable } };
                }
                if (ptr.size == .slice and tag == .ptr_type and body.len >= 3) {
                    const inner = try typeExpr(zir, child_expr, elem, params);
                    if (inner == .slice) {
                        if (ptr.flags.is_mutable) return error.UnsupportedSignature;
                    } else if (inner != .pointer or inner.pointer.child != .named) return error.UnsupportedSignature;
                    return .{ .slice = .{ .parameter = null, .elem = elem, .writable = ptr.flags.is_mutable } };
                }
                if (ptr.size == .slice and tag == .field_ptr_load) {
                    _ = try typeExpr(zir, child_expr, elem, params);
                    return .{ .slice = .{ .parameter = null, .elem = elem, .writable = ptr.flags.is_mutable } };
                }
                if (ptr.size == .slice and body.len == 2) {
                    const child = zir.instructions.get(@backingInt(end));
                    const union_child = child.tag == .extended and child.data.extended.opcode == .union_decl;
                    if (!union_child and child.tag != .decl_val and captureSlot(zir, end) == null and !(child.tag == .ptr_type and child.data.ptr_type.size == .slice)) return error.UnsupportedSignature;
                    return .{ .slice = .{ .parameter = null, .elem = elem, .writable = ptr.flags.is_mutable } };
                }
                if (ptr.size != .one) return error.UnsupportedSignature;
                if (tag == .field_call) {
                    // Keep the lazy one-argument factory path for recursive pointers.
                    const data = zir.instructions.items(.data)[@backingInt(end)].pl_node;
                    if (zir.extraData(Inst.FieldCall, data.payload_index).data.flags.args_len > 1) {
                        const call = try qualifiedCall(zir, child_expr, elem, params);
                        return .{ .pointer = .{ .child = .{ .computed = call }, .writable = ptr.flags.is_mutable } };
                    }
                }
                const field = tag == .field_ptr_load;
                if (field or try Callback.factoryPointer(&zir, body, result)) {
                    if (field) _ = try typeExpr(zir, child_expr, elem, params);
                    return .{ .pointer = .{ .child = .{ .named = end }, .writable = ptr.flags.is_mutable } };
                }
                if (tag == .ptr_type and body.len > 2) {
                    const inner = try typeExpr(zir, child_expr, elem, params);
                    if (inner == .pointer and inner.pointer.child == .named) return .{ .ref = result };
                    if (inner == .slice and inner.slice.parameter == null) return .{ .pointer = .{ .child = .{ .ref = elem }, .writable = ptr.flags.is_mutable } };
                }
                if (body.len != 2) return error.UnsupportedSignature;
                const child = zir.instructions.get(@backingInt(body[0]));
                if (child.tag == .optional_type and child.data.un_node.operand == .anyerror_type)
                    return .{ .pointer = .{ .child = .{ .ref = elem }, .writable = ptr.flags.is_mutable } };
                if (child.tag == .ptr_type) {
                    const inner = try typeExpr(zir, child_expr, elem, params);
                    if (inner == .slice and inner.slice.isString()) return .{ .pointer = .{ .child = .{ .ref = .slice_const_u8_type }, .writable = ptr.flags.is_mutable } };
                }
                if (child.tag == .block_inline and !ptr.flags.is_mutable)
                    return .{ .callback = .{ .ptr = last, .outer = params } };
                if (child.tag == .typeof_builtin) {
                    const ty = try typeExpr(zir, body[0..1], elem, params);
                    if (ty != .type_of) return error.UnsupportedSignature;
                    return .{ .pointer = .{ .child = .{ .type_of = ty.type_of }, .writable = ptr.flags.is_mutable } };
                }
                if (captureSlot(zir, body[0])) |slot|
                    return .{ .pointer = .{ .child = .{ .capture = slot }, .writable = ptr.flags.is_mutable } };
                if (child.tag != .decl_val and !(child.tag == .extended and child.data.extended.opcode == .this)) return error.UnsupportedSignature;
                return .{ .pointer = .{ .child = .{ .named = body[0] }, .writable = ptr.flags.is_mutable } };
            }
            if (ptr.size == .one or ptr.size == .many) {
                if (ptr.size == .one and elem == .slice_const_u8_type) return .{ .pointer = .{ .child = .{ .ref = elem }, .writable = ptr.flags.is_mutable } };
                const child = try direct(elem, params);
                const aligned = if (alignment != null) last else null;
                if (child == .ref) return .{ .pointer = .{ .child = .{ .ref = elem }, .writable = ptr.flags.is_mutable, .aligned = aligned, .many = ptr.size == .many } };
                if (child != .parameter) return error.UnsupportedSignature;
                return .{ .pointer = .{ .child = .{ .parameter = child.parameter }, .writable = ptr.flags.is_mutable, .aligned = aligned, .many = ptr.size == .many } };
            }
            if (ptr.size != .slice) return error.UnsupportedSignature;
            const parameter = try Slice.childParameter(try direct(elem, params));
            return .{ .slice = .{ .parameter = parameter, .elem = elem, .writable = ptr.flags.is_mutable, .is_volatile = ptr.flags.is_volatile, .aligned = if (alignment != null) last else null } };
        },
        .typeof_builtin => {
            // A bare parameter or singleton literal needs no computation.
            if (singletonType(zir, last)) |ty| return .{ .ref = ty };
            return .{ .type_of = try typeOfParameter(zir, last, params) };
        },
        .extended => {
            const ext = inst.data.extended;
            // Sema resolves an enclosing factory's argument like a named type.
            if (ext.opcode == .this or ext.opcode == .closure_get) return .{ .ref = result };
            if (ext.opcode == .enum_decl) return .{ .enum_decl = last };
            if (ext.opcode == .struct_decl) return .{ .struct_decl = last };
            if (ext.opcode != .typeof_peer) return error.UnsupportedSignature;
            const peer = zir.extraData(Inst.TypeOfPeer, ext.operand);
            if (peer.data.body_len != 1 or try operand(zir, body[0], zir.bodySlice(peer.data.body_index, 1)[0]) != .void_value)
                return error.UnsupportedSignature;
            const refs = zir.refSlice(peer.end, ext.small);
            for (refs) |ref| if (try direct(ref, params) != .parameter) return error.UnsupportedSignature;
            return .{ .peers = .{ .params = params, .refs = refs } };
        },
        else => return error.UnsupportedSignature,
    }
}

pub fn optionalBytes(zir: Zir, body: []const Inst.Index, ref: Inst.Ref) bool {
    if (body.len < 2) return false;
    const i = body[body.len - 2];
    const inst = zir.instructions.get(@backingInt(i));
    if (ref != i.toRef() or inst.tag != .optional_type) return false;
    const child = typeExpr(zir, body[0 .. body.len - 2], inst.data.un_node.operand, &.{}) catch return false;
    return child == .slice and child.slice.isString();
}

fn checkTryCall(zir: Zir, body: []const Inst.Index, n: usize) Error!void {
    if (n == 0) return error.UnsupportedSignature;
    const call = body[n - 1];
    const unwrap = zir.extraData(Inst.Try, zir.instructions.items(.data)[@backingInt(body[n])].pl_node.payload_index).data;
    if (unwrap.operand != call.toRef()) return error.UnsupportedSignature;
    switch (zir.instructions.items(.tag)[@backingInt(call)]) {
        .call, .field_call => {},
        else => return error.UnsupportedSignature,
    }
}

/// AstGen wraps cast targets in a comptime block. Never skip effects
/// before the final type expression.
pub fn castTarget(zir: Zir, ref: Inst.Ref) Error!Inst.Ref {
    const index = ref.toIndex() orelse return ref;
    const inst = zir.instructions.get(@backingInt(index));
    if (inst.tag != .block_comptime) return ref;
    const block = zir.extraData(Inst.BlockComptime, inst.data.pl_node.payload_index);
    const body = zir.bodySlice(block.end, block.data.body_len);
    const inner = try operand(zir, index, body[body.len - 1]);
    if (body.len == 1 or pointerChildBlock(zir, body, inner)) return inner;
    const last = body[body.len - 2];
    if (inner != last.toRef()) return error.UnsupportedSignature;
    const tags = zir.instructions.items(.tag);
    switch (tags[@backingInt(last)]) {
        .@"try" => {
            try checkTryCall(zir, body, body.len - 2);
            try intOperands(zir, body[0 .. body.len - 3]);
        },
        .block, .typeof_builtin, .extended, .decl_val, .load, .deref, .ptr_type, .int_type, .int_cast => if (body.len != 2) return error.UnsupportedSignature,
        .field_type_ref => {
            // Every call in the prefix must supply the container of a projection.
            var owner = inner;
            var n = body.len - 1;
            while (n != 0) {
                n -= 1;
                const step = body[n];
                const item = zir.instructions.get(@backingInt(step));
                switch (item.tag) {
                    .decl_val, .str, .dbg_stmt => {},
                    .field_type_ref => {
                        if (step.toRef() != owner) return error.UnsupportedSignature;
                        owner = zir.extraData(Inst.FieldTypeRef, item.data.pl_node.payload_index).data.container_type;
                    },
                    .call, .field_call => {
                        if (step.toRef() != owner) return error.UnsupportedSignature;
                        owner = .none;
                    },
                    else => return error.UnsupportedSignature,
                }
            }
        },
        .elem_ptr_load => for (body[0 .. body.len - 2]) |i| switch (tags[@backingInt(i)]) {
            .decl_val, .type_info, .ref, .field_ptr, .int => {},
            else => return error.UnsupportedSignature,
        },
        .bit_size_of => if (body.len != 2) {
            const data = zir.instructions.items(.data);
            const tag = tags[@backingInt(body[0])];
            if (body.len != 3 or (tag != .decl_val and tag != .typeof_builtin and captureSlot(zir, body[0]) == null) or
                data[@backingInt(last)].un_node.operand != body[0].toRef()) return error.UnsupportedSignature;
        },
        .optional_payload_safe => {
            const prefix = body[0 .. body.len - 2];
            for (prefix, 0..) |i, n| {
                if (tags[@backingInt(i)] == .elem_ptr_load and zir.instructions.items(.data)[@backingInt(last)].un_node.operand == i.toRef()) continue;
                if (tags[@backingInt(i)] == .field_call or tags[@backingInt(i)] == .call) {
                    if (n + 1 >= prefix.len or tags[@backingInt(prefix[n + 1])] != .type_info or
                        zir.instructions.items(.data)[@backingInt(prefix[n + 1])].un_node.operand != i.toRef()) return error.UnsupportedSignature;
                } else try intOperands(zir, prefix[n..][0..1]);
            }
        },
        .field_ptr_load, .add, .sub, .mul, .div, .switch_block, .as_node => try intOperands(zir, body[0 .. body.len - 2]),
        .vector_type, .min, .max => for (body[0 .. body.len - 2], 0..) |i, n| switch (tags[@backingInt(i)]) {
            .int, .int_type, .decl_val, .add, .sub, .mul, .dbg_stmt => {},
            .block, .@"try" => {
                if (tags[@backingInt(last)] == .vector_type) return error.UnsupportedSignature;
                if (tags[@backingInt(i)] == .@"try") try checkTryCall(zir, body, n);
                const bin = zir.extraData(Inst.Bin, zir.instructions.items(.data)[@backingInt(last)].pl_node.payload_index).data;
                if (bin.lhs != i.toRef() and bin.rhs != i.toRef()) return error.UnsupportedSignature;
            },
            .ptr_type, .optional_type => if (tags[@backingInt(last)] != .vector_type) return error.UnsupportedSignature,
            .type_info, .ref, .field_ptr, .field_ptr_load, .bit_size_of => {},
            .call, .field_call => {
                const bin = zir.extraData(Inst.Bin, zir.instructions.items(.data)[@backingInt(last)].pl_node.payload_index).data;
                if (tags[@backingInt(last)] == .vector_type) {
                    if (bin.rhs != i.toRef()) return error.UnsupportedSignature;
                    continue;
                }
                // A following try validates both its call and its use by the extremum.
                if (tags[@backingInt(body[n + 1])] == .@"try") continue;
                if (bin.lhs != i.toRef() and bin.rhs != i.toRef()) return error.UnsupportedSignature;
            },
            else => return error.UnsupportedSignature,
        },
        .call, .field_call, .reify_int => {
            if (tags[@backingInt(last)] == .field_call and tags[@backingInt(body[0])] == .import) {
                _ = try importedCall(zir, body[0 .. body.len - 1]);
                return inner;
            }
            for (body[0 .. body.len - 2]) |item| {
                const arg = zir.instructions.get(@backingInt(item));
                switch (arg.tag) {
                    .decl_val, .decl_ref, .field_ptr, .dbg_stmt, .decl_literal, .int, .int_type => {},
                    .typeof_builtin, .type_info, .ref => if (tags[@backingInt(last)] != .reify_int) return error.UnsupportedSignature,
                    .field_ptr_load, .bit_size_of, .add, .sub_sat, .extended, .min, .max, .call, .field_call => {
                        if (arg.tag == .extended) {
                            if (arg.data.extended.opcode == .std_lang_value) continue;
                            if (captureSlot(zir, item) == null) return error.UnsupportedSignature;
                        }
                        if (tags[@backingInt(last)] != .reify_int) return error.UnsupportedSignature;
                        const ty = zir.instructions.items(.data)[@backingInt(last)].pl_node;
                        const args = zir.extraData(Inst.Bin, ty.payload_index).data;
                        if (args.lhs == item.toRef() and arg.tag == .field_ptr_load) continue;
                        const width = args.rhs;
                        if (width == item.toRef()) continue;
                        const sum = zir.instructions.get(@backingInt(width.toIndex() orelse return error.UnsupportedSignature));
                        if (sum.tag == .min or sum.tag == .max) {
                            const refs = zir.refSlice(sum.data.pl_node.payload_index, 2);
                            if (refs[0] == item.toRef() or refs[1] == item.toRef()) continue;
                        }
                        if (sum.tag != .add and sum.tag != .sub_sat) return error.UnsupportedSignature;
                        if (arg.tag != .bit_size_of and arg.tag != .field_ptr_load) return error.UnsupportedSignature;
                        const operands = zir.extraData(Inst.Bin, sum.data.pl_node.payload_index).data;
                        if (operands.lhs != item.toRef() and operands.rhs != item.toRef()) return error.UnsupportedSignature;
                    },
                    else => return error.UnsupportedSignature,
                }
            }
        },
        else => return error.UnsupportedSignature,
    }
    return inner;
}

pub fn operand(zir: Zir, owner: Inst.Index, end: Inst.Index) Error!Inst.Ref {
    const inst = zir.instructions.get(@backingInt(end));
    if (inst.tag != .break_inline) return error.UnsupportedSignature;
    const br = inst.data.@"break";
    if (zir.extraData(Inst.Break, br.payload_index).data.block_inst != owner) return error.UnsupportedSignature;
    return br.operand;
}

fn lower(source: [:0]const u8) !Zir {
    var tree = try frontend.Ast.parse(testing.allocator, source, .{ .language = .zig_0_17 });
    defer tree.deinit(testing.allocator);
    try testing.expectEqual(0, tree.errors.len);
    var zir = try frontend.AstGen.generate(testing.allocator, tree);
    errdefer zir.deinit(testing.allocator);
    try testing.expect(!zir.hasCompileErrors());
    return zir;
}

fn decode(zir: Zir, func: Inst.Index, buf: []Parameter) Error!Signature {
    var site: Site = .declaration;
    return decodeAt(zir, func, buf, &site, &.{});
}

test "callback fields preserve the receiver, both slice layers and the explicit error union" {
    var zir = try lower(
        \\drain: *const fn (w: *Writer, data: []const []const u8, splat: usize) Error!usize,
        \\readVec: *const fn (r: *Reader, data: [][]u8) Error!usize = defaultReadVec,
        \\const Writer = @This(); const Reader = @This(); const Error = error{Failed};
        \\const defaultReadVec = undefined;
    );
    defer zir.deinit(testing.allocator);
    var fields = zir.getStructDecl(.main_struct_inst).iterateFields();
    var buf: [3]Callback.Parameter = undefined;
    for ([_][]const u8{ "Writer", "Reader" }, 0..) |name, i| {
        const body = fields.next().?.type_body;
        try testing.expectError(error.NoSpaceLeft, Callback.decode(zir, body, buf[0..1]));
        const cb = (try Callback.decode(zir, body, &buf)).?;
        try testing.expectEqual(3 - i, cb.params.len);
        if (i == 0) try testing.expectEqual(.usize_type, cb.params[2].ref);
        const data = zir.instructions.items(.data);
        const receiver = data[@backingInt(cb.params[0].ref.toIndex().?)].ptr_type;
        const owner = zir.extraData(Inst.PtrType, receiver.payload_index).data.elem_type;
        try testing.expectEqualStrings(name, data[@backingInt(owner.toIndex().?)].str_tok.get(zir));
        var elem = cb.params[1].ref;
        for (0..2) |_| {
            const ptr = data[@backingInt(elem.toIndex().?)].ptr_type;
            try testing.expectEqual(.slice, ptr.size);
            try testing.expectEqual(i == 1, ptr.flags.is_mutable);
            elem = zir.extraData(Inst.PtrType, ptr.payload_index).data.elem_type;
        }
        try testing.expectEqual(.u8_type, elem);
        const result = zir.instructions.get(@backingInt(cb.result.toIndex().?));
        try testing.expectEqual(.error_union_type, result.tag);
        const bin = zir.extraData(Inst.Bin, result.data.pl_node.payload_index).data;
        try testing.expectEqualStrings("Error", data[@backingInt(bin.lhs.toIndex().?)].str_tok.get(zir));
        try testing.expectEqual(.usize_type, bin.rhs);
    }
}

test "callback parameter preserves noalias positions and a direct result" {
    var zir = try lower("fn use(_: *const fn (u8, noalias *u32) bool) void {}");
    defer zir.deinit(testing.allocator);
    const decl = zir.getDeclaration(zir.getStructDecl(.main_struct_inst).decls[0]);
    const param = decl.value_body.?[0];
    const p = zir.extraData(Inst.Param, zir.instructions.items(.data)[@backingInt(param)].pl_tok.payload_index);
    var buf: [2]Callback.Parameter = undefined;
    const cb = (try Callback.decode(zir, zir.bodySlice(p.end, p.data.type.body_len), &buf)).?;
    try testing.expectEqual(2, cb.noalias_bits);
    try testing.expectEqual(.u8_type, cb.params[0].ref);
    try testing.expectEqual(.bool_type, cb.result);
}

test "callback decoding distinguishes unsupported features from ordinary fields" {
    var zir = try lower(
        \\plain: *const u8,
        \\empty: *const fn () void,
        \\variadic: *const fn (u8, ...) callconv(.c) void,
        \\aligned: *align(8) const fn () void,
        \\foreign: *const fn () callconv(.c) void,
        \\other: *const fn () callconv(.@"inline") void,
        \\mutable: *fn () void,
        \\generic: *const fn (anytype) void,
        \\constant: *const fn (comptime u8) void,
        \\computed: *const fn () make(),
        \\fn make() type { return void; }
    );
    defer zir.deinit(testing.allocator);
    var fields = zir.getStructDecl(.main_struct_inst).iterateFields();
    var buf: [1]Callback.Parameter = undefined;
    try testing.expect(try Callback.decode(zir, fields.next().?.type_body, &buf) == null);
    const empty = (try Callback.decode(zir, fields.next().?.type_body, &buf)).?;
    try testing.expectEqual(0, empty.params.len);
    try testing.expectEqual(.void_type, empty.result);
    try testing.expectError(error.UnsupportedVarArgs, Callback.decode(zir, fields.next().?.type_body, &buf));
    const aligned = (try Callback.decode(zir, fields.next().?.type_body, &buf)).?;
    try testing.expectEqual(8, zir.instructions.items(.data)[@backingInt(aligned.alignment.?.toIndex().?)].int);
    try testing.expect((try Callback.decode(zir, fields.next().?.type_body, &buf)).?.c_convention);
    try testing.expectError(error.UnsupportedCallConv, Callback.decode(zir, fields.next().?.type_body, &buf));
    for (0..4) |_| try testing.expectError(error.UnsupportedSignature, Callback.decode(zir, fields.next().?.type_body, &buf));
}

fn function(zir: Zir) Inst.Index {
    for (zir.instructions.items(.tag), 0..) |tag, i| switch (tag) {
        .func, .func_inferred, .func_fancy => return @fromBackingInt(@intCast(i)),
        else => {},
    };
    unreachable;
}

test "a comptime slice retains its anonymous union declaration" {
    var zir = try lower("fn read(comptime xs: []const union(enum) { n: u8, flag: bool }) []const u8 { _ = xs; unreachable; }");
    defer zir.deinit(testing.allocator);
    var buf: [1]Parameter = undefined;
    const sig = try decode(zir, function(zir), &buf);
    const param = sig.params[0];
    try testing.expect(param.is_comptime and !param.ty.slice.writable);
    const child = zir.instructions.get(@backingInt(param.ty.slice.elem.toIndex().?));
    try testing.expectEqual(.union_decl, child.data.extended.opcode);
    try testing.expectEqual(.u8_type, sig.result.slice.elem);
}

test "a qualified result call preserves its arguments and rejects a computed receiver" {
    var buf: [1]Parameter = undefined;
    var zir = try lower("fn f(comptime T: type) ns.inner.Make(u8, T) { unreachable; } const ns = struct {};");
    defer zir.deinit(testing.allocator);
    const call = (try decode(zir, function(zir), &buf)).result.type_call;
    try testing.expectEqualStrings("Make", call.name);
    try testing.expectEqual(.field_call, zir.instructions.items(.tag)[@backingInt(call.inst)]);
    try testing.expectEqual(.u8_type, (try call.typeArgument(zir, 0)).ref);
    try testing.expectEqual(0, (try call.typeArgument(zir, 1)).parameter);
    var computed = try lower("fn f(comptime T: type) get().Make(u8, T) { unreachable; } fn get() type { unreachable; }");
    defer computed.deinit(testing.allocator);
    try testing.expectError(error.UnsupportedSignature, decode(computed, function(computed), &buf));
}

test "a forwarding helper retains the original argument slots and rejects extra work" {
    var buf: [2]Parameter = undefined;
    const proto = "fn forward(comptime A: type, comptime B: type) type { ";
    const result = "return pick(B, u32, A); } fn pick(comptime _: type, comptime _: type, comptime T: type) type { return T; }";
    var zir = try lower(proto ++ result);
    defer zir.deinit(testing.allocator);
    const call = (try typeFunction(zir, function(zir), &buf)).type_call;
    try testing.expectEqualStrings("pick", call.name);
    try testing.expectEqual(3, call.count);
    try testing.expectEqual(1, (try call.typeArgument(zir, 0)).parameter);
    try testing.expectEqual(.u32_type, (try call.typeArgument(zir, 1)).ref);
    try testing.expectEqual(0, (try call.typeArgument(zir, 2)).parameter);
    var extra = try lower(proto ++ "if (A == B) @compileError(\"stop\"); " ++ result);
    defer extra.deinit(testing.allocator);
    try testing.expectError(error.UnsupportedSignature, typeFunction(extra, function(extra), &buf));
}

test "type argument supplies both parameter and return type" {
    var zir = try lower("fn id(T: type, x: T) T { return x; }");
    defer zir.deinit(testing.allocator);
    var buf: [2]Parameter = undefined;
    const func = function(zir);
    try testing.expectError(error.UnsupportedSignature, decode(zir, func, buf[0..1]));
    const sig = try decode(zir, func, &buf);
    try testing.expectEqual(2, sig.params.len);
    try testing.expectEqual(.param, zir.instructions.items(.tag)[@backingInt(sig.params[0].inst)]);
    try testing.expect(sig.params[0].is_comptime);
    try testing.expect(sig.params[0].isTypeArgument());
    try testing.expectEqual(.type_type, sig.params[0].ty.ref);
    try testing.expect(!sig.params[1].is_comptime);
    try testing.expectEqual(0, sig.params[1].ty.parameter);
    try testing.expectEqual(0, sig.result.parameter);
    try testing.expectEqual(.plain, sig.wrapper);
}

test "comptime struct parameters retain their declaration beside an inferred callback" {
    var zir = try lower(
        \\const Mode = enum { normal, strict };
        \\fn make(comptime op: anytype, comptime opts: struct {
        \\    label: ?[]const u8 = null,
        \\    mode: Mode = .normal,
        \\}) type { return struct { const f = op; const config = opts; }; }
    );
    defer zir.deinit(testing.allocator);
    var buf: [2]Parameter = undefined;
    const sig = try decode(zir, function(zir), &buf);
    try testing.expect(sig.params[0].is_comptime and sig.params[0].ty == .any_type);
    try testing.expect(sig.params[1].is_comptime and sig.params[1].ty == .struct_decl);
    try testing.expectEqual(2, zir.getStructDecl(sig.params[1].ty.struct_decl).field_names.len);
    try testing.expectEqual(.type_type, sig.result.ref);
}

test "anytype and TypeOf bind by source position" {
    var zir = try lower("fn add(comptime _: anytype, x: anytype, y: @TypeOf(x)) !@TypeOf(y) { return x + y; }");
    defer zir.deinit(testing.allocator);
    var buf: [3]Parameter = undefined;
    const sig = try decode(zir, function(zir), &buf);
    try testing.expect(sig.params[0].is_comptime and sig.params[0].ty == .any_type);
    try testing.expect(!sig.params[1].is_comptime and sig.params[1].ty == .any_type);
    try testing.expectEqual(1, sig.params[2].ty.type_of);
    try testing.expectEqual(2, sig.result.type_of);
    try testing.expectEqual(.fallible, sig.wrapper);
}

test "peer queries preserve source positions in parameter and result types" {
    var zir = try lower("fn f(x: anytype, y: anytype, z: @TypeOf(y, x)) !@TypeOf(z, x, z) { return y; }");
    defer zir.deinit(testing.allocator);
    var buf: [3]Parameter = undefined;
    const sig = try decode(zir, function(zir), &buf);
    var input = sig.params[2].ty.peers;
    try testing.expectEqual(1, input.next());
    try testing.expectEqual(0, input.next());
    try testing.expectEqual(null, input.next());
    var result = sig.result.peers;
    try testing.expectEqual(2, result.next());
    try testing.expectEqual(0, result.next());
    try testing.expectEqual(2, result.next());
    try testing.expectEqual(null, result.next());
    try testing.expectEqual(.fallible, sig.wrapper);
}

test "explicit anyerror preserves the payload's type query" {
    var zir = try lower("inline fn id(x: anytype) anyerror!@TypeOf(x) { return x; }");
    defer zir.deinit(testing.allocator);
    var buf: [1]Parameter = undefined;
    const sig = try decode(zir, function(zir), &buf);
    try testing.expectEqual(.fallible, sig.wrapper);
    try testing.expectEqual(0, sig.result.type_of);
}

test "explicit sets keep a generic payload bound to the type parameter" {
    inline for (.{ "E", "error{Bad}" }, .{ Inst.Tag.decl_val, Inst.Tag.error_set_decl }) |set, tag| {
        var zir = try lower("const E = error{Bad}; fn f(comptime T: type) " ++ set ++ "!T { unreachable; }");
        defer zir.deinit(testing.allocator);
        var buf: [1]Parameter = undefined;
        const sig = try decode(zir, function(zir), &buf);
        try testing.expectEqual(.fallible, sig.wrapper);
        try testing.expectEqual(tag, zir.instructions.items(.tag)[@backingInt(sig.error_set.toIndex().?)]);
        try testing.expectEqual(0, sig.result.parameter);
    }
}

test "concrete references survive alongside comptime values" {
    var zir = try lower("const A = u7; fn f(comptime _: u8, _: A, _: u7) A { return 1; }");
    defer zir.deinit(testing.allocator);
    var buf: [3]Parameter = undefined;
    const sig = try decode(zir, function(zir), &buf);
    try testing.expect(sig.params[0].is_comptime);
    try testing.expect(!sig.params[0].isTypeArgument());
    try testing.expectEqual(.u8_type, sig.params[0].ty.ref);
    const tags = zir.instructions.items(.tag);
    try testing.expectEqual(.decl_val, tags[@backingInt(sig.params[1].ty.ref.toIndex().?)]);
    try testing.expectEqual(.int_type, tags[@backingInt(sig.params[2].ty.ref.toIndex().?)]);
    try testing.expectEqual(.decl_val, tags[@backingInt(sig.result.ref.toIndex().?)]);
}

test "do not erase work in type bodies or calling conventions" {
    for ([_][:0]const u8{
        "fn f(x: u8, _: if (&x == &x) u8 else u16) void {}",
        "fn f(comptime x: u8, comptime y: u8) if (&x == &y) u8 else u16 { unreachable; }",
        "fn f(comptime x: u8) if (&x != &x) u8 else unreachable { unreachable; }",
        "fn f(comptime x: u8) if (&x == &x) get() else u16 { unreachable; } fn get() type { return u8; }",
        "fn f(x: anytype, _: @TypeOf(x + 1)) void {}",
        "fn f(x: anytype) @TypeOf(x, x + 1) { return x; }",
        "fn f(x: anytype) @TypeOf(x, 1) { return x; }",
        "fn f(x: anytype) @TypeOf(1) { return x; }",
        "fn f(x: anytype) anyerror!@TypeOf(x + 1) { return x; }",
        "fn f(comptime T: type) makeSet()!T { unreachable; } fn makeSet() type { return error{Bad}; }",
        "fn f(comptime T: type) *align(1) T { unreachable; }",
        "fn f(comptime T: type) [*]T { unreachable; }",
        "fn f(_: anytype) callconv(.c) void {}",
        "noinline fn f(_: anytype) callconv(.c) void {}",
        "noinline fn f(_: u8, ...) void {}",
    }) |source| {
        var zir = try lower(source);
        defer zir.deinit(testing.allocator);
        var buf: [2]Parameter = undefined;
        try testing.expectError(error.UnsupportedSignature, decode(zir, function(zir), &buf));
    }
}
