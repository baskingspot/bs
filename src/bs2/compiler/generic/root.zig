//! Read signatures from successful Zig 0.17 AstGen output. Sema checks
//! that a parameter used as a type actually supplies a comptime type.

const std = @import("std");
const testing = std.testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;
const Inst = Zir.Inst;

/// Indices count source parameters, including comptime arguments.
pub const Type = union(enum) {
    ref: Inst.Ref,
    options: Inst.Index,
    any_type,
    parameter: usize,
    slice: struct { parameter: ?usize, writable: bool }, // null denotes u8
    const_array: Array,
    pointer: struct { parameter: usize, writable: bool },
    type_of: usize,
    prototype: Prototype,
    peers: Peers,
};

pub const Array = struct {
    params: []const Inst.Index,
    len: Inst.Ref,
    elem: Inst.Ref,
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

    pub fn parameter(proto: Prototype, zir: Zir, param: Inst.Index) Error!Type {
        const inst = zir.instructions.get(@backingInt(param));
        if (inst.tag != .param) return error.UnsupportedSignature;
        const p = zir.extraData(Inst.Param, inst.data.pl_tok.payload_index);
        return typeBody(zir, param, zir.bodySlice(p.end, p.data.type.body_len), proto.outer);
    }

    pub fn result(proto: Prototype, zir: Zir) Error!Type {
        return direct(zir.getFnInfo(proto.func).ret_ty_ref, proto.outer);
    }
};

pub const Parameter = struct {
    inst: Inst.Index,
    is_comptime: bool,
    ty: Type,

    pub fn isTypeArgument(param: Parameter) bool {
        return param.is_comptime and param.ty == .ref and param.ty.ref == .type_type;
    }

    pub fn isStringArgument(param: Parameter) bool {
        return param.is_comptime and param.ty == .slice and param.ty.slice.parameter == null and !param.ty.slice.writable;
    }
};

pub const Signature = struct {
    params: []const Parameter,
    result: Type,
    wrapper: enum { plain, fallible, optional },
    error_set: Inst.Ref,
};

pub const Error = error{UnsupportedSignature};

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

/// For regular functions the optional noalias mask follows the return type.
pub fn noaliasBits(zir: Zir, func: Inst.Index, info: Zir.FnInfo) u32 {
    const inst = zir.instructions.get(@backingInt(func));
    if (inst.tag != .func_fancy) return 0;
    const extra = zir.extraData(Inst.FuncFancy, inst.data.pl_node.payload_index);
    if (!extra.data.bits.has_any_noalias) return 0;
    const ret_len = if (extra.data.bits.has_ret_ty_body) 1 + info.ret_ty_body.len else @intFromBool(extra.data.bits.has_ret_ty_ref);
    return zir.extra[extra.end + ret_len];
}

/// AstGen spells `inline fn` as a two-instruction calling convention
/// body. Never discard an explicit convention or other fancy attributes.
pub fn isInline(zir: Zir, func: Inst.Index) bool {
    const inst = zir.instructions.get(@backingInt(func));
    if (inst.tag != .func_fancy) return false;
    const extra = zir.extraData(Inst.FuncFancy, inst.data.pl_node.payload_index);
    const bits = extra.data.bits;
    if (!bits.has_cc_body or bits.is_var_args or bits.is_noinline or bits.has_any_noalias) return false;
    if (zir.extra[extra.end] != 2) return false;
    const body = zir.bodySlice(extra.end + 1, 2);
    const value = zir.instructions.get(@backingInt(body[0]));
    if (value.tag != .extended or value.data.extended.opcode != .std_lang_value or
        value.data.extended.small != @backingInt(Inst.StdLangValue.calling_convention_inline)) return false;
    return (operand(zir, func, body[1]) catch return false) == body[0].toRef();
}

pub const Site = union(enum) { declaration, parameter: usize, result };

/// Pass a function declaration's value instruction. Parameters borrow buf
/// (unspecified on failure); instruction references belong to zir.
pub fn decodeAt(zir: Zir, func: Inst.Index, buf: []Parameter, site: *Site) Error!Signature {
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
        const ty: Type = switch (inst.tag) {
            .param_anytype, .param_anytype_comptime => .any_type,
            .param, .param_comptime => blk: {
                const p = zir.extraData(Inst.Param, inst.data.pl_tok.payload_index);
                const body = zir.bodySlice(p.end, p.data.type.body_len);
                if (inst.tag == .param_comptime and body.len == 2 and tags[@backingInt(body[0])] == .extended and
                    zir.instructions.items(.data)[@backingInt(body[0])].extended.opcode == .struct_decl and
                    try operand(zir, param, body[1]) == body[0].toRef()) break :blk .{ .options = body[0] };
                break :blk try typeBody(zir, param, body, params[0..i]);
            },
            else => return error.UnsupportedSignature,
        };
        if (noalias_bits & 1 != 0) switch (ty) {
            .pointer, .slice, .const_array => {},
            else => return error.UnsupportedSignature,
        };
        noalias_bits >>= 1;
        buf[i] = .{
            .inst = param,
            .is_comptime = inst.tag == .param_comptime or inst.tag == .param_anytype_comptime,
            .ty = ty,
        };
    }
    errdefer site.* = .result;
    const body = info.ret_ty_body;
    // Account for all work before the wrapper, including @TypeOf's block.
    if (!info.inferred_error_set and body.len >= 2) wrapped: {
        const index = body[body.len - 2];
        const inst = zir.instructions.get(@backingInt(index));
        if (inst.tag != .optional_type and inst.tag != .error_union_type) break :wrapped;
        if (try operand(zir, func, body[body.len - 1]) != index.toRef()) return error.UnsupportedSignature;
        var payload = body[0 .. body.len - 2];
        if (inst.tag == .optional_type) return .{
            .params = buf[0..params.len],
            .result = try typeExpr(zir, payload, inst.data.un_node.operand, params),
            .wrapper = .optional,
            .error_set = .none,
        };
        const bin = zir.extraData(Inst.Bin, inst.data.pl_node.payload_index).data;
        if (bin.lhs != .anyerror_type) {
            if (payload.len == 0 or bin.lhs != payload[0].toRef()) return error.UnsupportedSignature;
            const tag = tags[@backingInt(payload[0])];
            if (tag != .decl_val and tag != .error_set_decl) return error.UnsupportedSignature;
            payload = payload[1..];
        }
        return .{
            .params = buf[0..params.len],
            .result = try typeExpr(zir, payload, bin.rhs, params),
            .wrapper = .fallible,
            .error_set = bin.lhs,
        };
    }
    const result = if (body.len == 0) try direct(info.ret_ty_ref, params) else try typeBody(zir, func, body, params);
    if (result == .pointer or result == .const_array) return error.UnsupportedSignature;
    return .{
        .params = buf[0..params.len],
        .result = result,
        .wrapper = if (info.inferred_error_set) .fallible else .plain,
        .error_set = .none,
    };
}

fn direct(ref: Inst.Ref, params: []const Inst.Index) Error!Type {
    if (ref == .slice_const_u8_type) return .{ .slice = .{ .parameter = null, .writable = false } };
    const index = ref.toIndex() orelse return .{ .ref = ref };
    return .{ .parameter = std.mem.findScalar(Inst.Index, params, index) orelse return error.UnsupportedSignature };
}

fn typeBody(zir: Zir, owner: Inst.Index, body: []const Inst.Index, params: []const Inst.Index) Error!Type {
    return typeExpr(zir, body[0 .. body.len - 1], try operand(zir, owner, body[body.len - 1]), params);
}

pub fn arrayPointer(zir: Zir, body: []const Inst.Index, result: Inst.Ref, params: []const Inst.Index) Error!?Array {
    if (body.len < 2) return null;
    const last = body[body.len - 1];
    const inst = zir.instructions.get(@backingInt(last));
    if (inst.tag != .ptr_type or result != last.toRef()) return null;
    const ptr = inst.data.ptr_type;
    if (ptr.size != .one or @as(u8, @bitCast(ptr.flags)) != 0) return null;
    const child = body[body.len - 2];
    const array = zir.instructions.get(@backingInt(child));
    if (array.tag != .array_type or zir.extraData(Inst.PtrType, ptr.payload_index).data.elem_type != child.toRef()) return null;
    for (body[0 .. body.len - 2]) |i| switch (zir.instructions.items(.tag)[@backingInt(i)]) {
        .int, .int_type, .type_info, .ref, .field_ptr, .field_ptr_load, .div_exact, .size_of, .bit_size_of => {},
        else => return error.UnsupportedSignature,
    };
    const bin = zir.extraData(Inst.Bin, array.data.pl_node.payload_index).data;
    return .{ .params = params, .len = bin.lhs, .elem = bin.rhs };
}

fn typeExpr(zir: Zir, body: []const Inst.Index, result: Inst.Ref, params: []const Inst.Index) Error!Type {
    if (body.len == 0) return direct(result, params);
    if (try arrayPointer(zir, body, result, params)) |array| return .{ .const_array = array };
    if (body.len != 1 or result != body[0].toRef()) return error.UnsupportedSignature;
    const inst = zir.instructions.get(@backingInt(body[0]));
    switch (inst.tag) {
        .int_type, .decl_val => return .{ .ref = body[0].toRef() },
        .block_inline => {
            const block = zir.extraData(Inst.Block, inst.data.pl_node.payload_index);
            const inner = zir.bodySlice(block.end, block.data.body_len);
            const func = (try operand(zir, body[0], inner[inner.len - 1])).toIndex() orelse return error.UnsupportedSignature;
            if (zir.instructions.items(.tag)[@backingInt(func)] != .func) return error.UnsupportedSignature;
            const info = zir.getFnInfo(func);
            if (inner.len != info.total_params_len + 2 or inner[inner.len - 2] != func) return error.UnsupportedSignature;
            return .{ .prototype = .{ .func = func, .outer = params } };
        },
        .ptr_type => {
            const ptr = inst.data.ptr_type;
            const elem = zir.extraData(Inst.PtrType, ptr.payload_index).data.elem_type;
            var flags = ptr.flags;
            flags.is_mutable = false;
            if (@as(u8, @bitCast(flags)) != 0) return error.UnsupportedSignature;
            if (ptr.size == .one) {
                const child = try direct(elem, params);
                if (child != .parameter) return error.UnsupportedSignature;
                return .{ .pointer = .{ .parameter = child.parameter, .writable = ptr.flags.is_mutable } };
            }
            if (ptr.size != .slice) return error.UnsupportedSignature;
            const parameter = if (elem == .u8_type) null else switch (try direct(elem, params)) {
                .parameter => |i| i,
                else => return error.UnsupportedSignature,
            };
            return .{ .slice = .{ .parameter = parameter, .writable = ptr.flags.is_mutable } };
        },
        .typeof_builtin => {
            // @TypeOf evaluates a separate block. Only a bare parameter
            // exits it without any computation before the break.
            const block = zir.extraData(Inst.Block, inst.data.pl_node.payload_index);
            if (block.data.body_len != 1) return error.UnsupportedSignature;
            const ref = try operand(zir, body[0], zir.bodySlice(block.end, 1)[0]);
            return switch (try direct(ref, params)) {
                .parameter => |i| .{ .type_of = i },
                else => error.UnsupportedSignature,
            };
        },
        .extended => {
            const ext = inst.data.extended;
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
    return child == .slice and child.slice.parameter == null and !child.slice.writable;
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
    if (body.len == 1) return inner;
    const last = body[body.len - 2];
    if (inner != last.toRef()) return error.UnsupportedSignature;
    const tags = zir.instructions.items(.tag);
    switch (tags[@backingInt(last)]) {
        .typeof_builtin, .extended, .decl_val, .int_type => if (body.len != 2) return error.UnsupportedSignature,
        .vector_type => for (body[0 .. body.len - 2]) |i| switch (tags[@backingInt(i)]) {
            .int, .int_type, .decl_val, .add, .sub, .mul => {},
            else => return error.UnsupportedSignature,
        },
        .call, .field_call, .reify_int => {
            for (body[0 .. body.len - 2]) |item| {
                const arg = zir.instructions.get(@backingInt(item));
                switch (arg.tag) {
                    .decl_val, .decl_ref, .field_ptr, .dbg_stmt, .decl_literal, .int, .int_type => {},
                    .extended => if (arg.data.extended.opcode != .std_lang_value) return error.UnsupportedSignature,
                    else => return error.UnsupportedSignature,
                }
            }
        },
        else => return error.UnsupportedSignature,
    }
    return inner;
}

fn operand(zir: Zir, owner: Inst.Index, end: Inst.Index) Error!Inst.Ref {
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
    return decodeAt(zir, func, buf, &site);
}

fn function(zir: Zir) Inst.Index {
    for (zir.instructions.items(.tag), 0..) |tag, i| switch (tag) {
        .func, .func_inferred, .func_fancy => return @fromBackingInt(@intCast(i)),
        else => {},
    };
    unreachable;
}

test "type argument supplies both parameter and return type" {
    var zir = try lower("fn id(comptime T: type, x: T) T { return x; }");
    defer zir.deinit(testing.allocator);
    var buf: [2]Parameter = undefined;
    const func = function(zir);
    try testing.expectError(error.UnsupportedSignature, decode(zir, func, buf[0..1]));
    const sig = try decode(zir, func, &buf);
    try testing.expectEqual(2, sig.params.len);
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
    try testing.expect(sig.params[1].is_comptime and sig.params[1].ty == .options);
    try testing.expectEqual(2, zir.getStructDecl(sig.params[1].ty.options).field_names.len);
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
        "fn f(x: anytype, _: @TypeOf(x + 1)) void {}",
        "fn f(x: anytype) @TypeOf(x, x + 1) { return x; }",
        "fn f(x: anytype) @TypeOf(x, 1) { return x; }",
        "fn f(x: anytype) @TypeOf(1) { return x; }",
        "fn f(x: anytype) anyerror!@TypeOf(x + 1) { return x; }",
        "fn f(comptime T: type) makeSet()!T { unreachable; } fn makeSet() type { return error{Bad}; }",
        "fn f(comptime T: type) *T { unreachable; }",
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
