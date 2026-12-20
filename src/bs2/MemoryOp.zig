//! Check memory operations without loading either operand. In particular, a
//! many pointer's backing allocation is a bound, not a transfer length.
const std = @import("std");
const frontend = @import("frontend");
const Inst = frontend.Zir.Inst;
const Node = frontend.Ast.Node.Index;
const subscript = @import("subscript");

const pointer = @import("pointer.zig");
const Program = @import("Program.zig");

const Operand = @This();
kind: enum { single, array_value, array, slice, many, c },
elem: Program.Element,
writable: bool,
len: ?u64 = null,
// Only allocations whose addresses Zig knows at comptime have an identity.
base: ?Node = null,
start: u64 = 0,

pub const Issue = enum { invalid_dest, invalid_src, immutable, no_length, element, length, alias };

fn indexable(op: Operand) bool {
    return op.kind != .single and op.kind != .array_value;
}

fn unbounded(op: Operand) bool {
    return op.kind == .many or op.kind == .c;
}

pub fn check(dest: Operand, tag: Inst.Tag, source: ?Operand) ?Issue {
    if (!dest.indexable()) return .invalid_dest;
    if (tag != .memset) if (source) |src| {
        if (!src.indexable()) return .invalid_src;
    };
    if (!dest.writable) return .immutable;
    if (tag == .memset) return if (dest.unbounded()) .no_length else null;
    const src = source orelse return null;
    if (dest.unbounded() and src.unbounded()) return .no_length;
    if (!dest.elem.same(src.elem)) {
        // Distinct integer names (e.g. usize and u64) may share a representation.
        if (dest.elem != .scalar or src.elem != .scalar or dest.elem.scalar != .integer or src.elem.scalar != .integer) return .element;
        const to = dest.elem.scalar.integer;
        const from = src.elem.scalar.integer;
        if (to.bits() != from.bits() or to.signedness() != from.signedness()) return .element;
    }
    if (dest.len != null and src.len != null and dest.len != src.len) return .length;
    if (tag != .memcpy or dest.base == null or dest.base != src.base) return null;
    if (dest.elem == .scalar and dest.elem.scalar.zeroBit()) return null;
    const len = dest.len orelse src.len orelse return null;
    const distance = @max(dest.start, src.start) - @min(dest.start, src.start);
    return if (distance < len) .alias else null;
}

fn element(p: *const Program, ref: Inst.Ref) ?Program.Element {
    if (ref == .type_type) return .type_value;
    return .{ .scalar = p.typeValue(ref).scalar() catch return null };
}

fn count(p: *const Program, ref: Inst.Ref) ?u64 {
    return std.math.cast(u64, p.integer(p.typeOperand(ref) catch return null) catch return null);
}

fn array(p: *const Program, ty: Inst.Ref, writable: bool, base: ?Node) ?Operand {
    const a = p.arrayType(ty) catch return null;
    return .{ .kind = .array, .elem = element(p, a.elem_type) orelse return null, .writable = writable, .len = count(p, a.len), .base = base };
}

fn declared(p: *const Program, ref: Inst.Ref) ?Operand {
    const ty = p.typeOperand(ref) catch return null;
    if (array(p, ty, false, null)) |a| {
        var value = a;
        value.kind = .array_value;
        return value;
    }
    const ptr = (pointer.decode(&p.zir, ty) catch blk: {
        const i = ty.toIndex() orelse return null;
        if (p.tag(i) != .ptr_type) return null;
        const aligned = pointer.aligned(&p.zir, p.data(i).ptr_type) catch return null;
        break :blk pointer.Type{ .passing = aligned.passing(), .elem = aligned.child };
    }) orelse return null;
    const mode = ptr.passing;
    const writable = mode.writableAddress() or mode.isMutableSlice();
    if (mode.isSingle()) if (array(p, ptr.elem, writable, null)) |a| return a;
    return .{
        .kind = if (mode.isSingle()) .single else if (mode.isC()) .c else if (mode.isMany()) .many else .slice,
        .elem = element(p, ptr.elem) orelse return null,
        .writable = writable,
    };
}

/// Read explicit ZIR types even if the backend cannot represent a binding.
/// Unknown types and dynamic bounds stay with ordinary expression lowering.
pub fn read(p: *const Program, ref: Inst.Ref, baseline: Node, in_comptime: bool, depth: u32) ?Operand {
    if (depth >= 16) return null;
    const i = ref.toIndex() orelse return null;
    switch (p.tag(i)) {
        .as_node => return declared(p, p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data.dest_type),
        .load, .make_ptr_const => {
            var alloc = p.data(i).un_node.operand.toIndex() orelse return null;
            if (p.tag(alloc) == .make_ptr_const) alloc = p.data(alloc).un_node.operand.toIndex() orelse return null;
            if (p.tag(alloc) != .alloc and p.tag(alloc) != .alloc_mut) return null;
            const ty = p.data(alloc).un_node.operand;
            if (p.tag(i) == .load) return declared(p, ty);
            return array(p, p.typeOperand(ty) catch return null, false, null);
        },
        .alloc_mut, .alloc_comptime_mut => {
            const data = p.data(i).un_node;
            const base = if (in_comptime or p.tag(i) == .alloc_comptime_mut) data.src_node.toAbsolute(baseline) else null;
            return array(p, p.typeOperand(data.operand) catch return null, true, base);
        },
        .decl_ref, .decl_val => {
            const decl = p.decls.get(p.declName(ref) catch return null) orelse return null;
            const ty = p.result(decl.type_body orelse return null) catch return null;
            if (p.tag(i) == .decl_val) return declared(p, ty);
            return array(p, ty, decl.kind == .@"var", decl.src_node);
        },
        .field_ptr_load => {
            const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
            if (!std.mem.eql(u8, p.zir.nullTerminatedString(field.field_name_start), "ptr")) return null;
            const addr = field.lhs.toIndex() orelse return null;
            if (p.tag(addr) != .ref) return null;
            const slice = read(p, p.data(addr).un_tok.operand, baseline, in_comptime, depth + 1) orelse return null;
            if (slice.kind != .slice) return null;
            return .{ .kind = .many, .elem = slice.elem, .writable = slice.writable };
        },
        .slice_start, .slice_end => {
            const op = subscript.read(&p.zir, i).?;
            const base, const start, const end = switch (op) {
                .slice_start => |r| .{ r.lhs, r.start, Inst.Ref.none },
                .slice_end => |r| .{ r.lhs, r.start, r.end },
                else => unreachable,
            };
            var a = read(p, base, baseline, in_comptime, depth + 1) orelse return null;
            if (a.kind != .array) return null;
            const lo = count(p, start) orelse return null;
            const limit = a.len orelse return null;
            const hi = if (end == .none) limit else count(p, end) orelse return null;
            if (lo > hi or hi > limit) return null;
            a.start += lo;
            a.len = hi - lo;
            return a;
        },
        else => return null,
    }
}
