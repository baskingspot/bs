//! Read transfer facts and diagnostic types without loading either operand.

const std = @import("std");

const frontend = @import("frontend");
const Node = frontend.Ast.Node.Index;
const Inst = frontend.Zir.Inst;
const subscript = @import("subscript");
const Transfer = @import("types").Transfer;

const pointer = @import("pointer.zig");
const Program = @import("Program.zig");

const Self = @This();
facts: Transfer,
elem: Program.Element,

fn elements(to: Program.Element, from: Program.Element) Transfer.Elements {
    if (to.same(from)) return if (to == .scalar and to.scalar.zeroBit()) .zero_bit else .same;
    if (to == .scalar and from == .scalar and to.scalar == .integer and from.scalar == .integer)
        return .{ .integers = .{ .to = to.scalar.integer, .from = from.scalar.integer } };
    return .distinct;
}

pub fn check(dest: Self, tag: Inst.Tag, source: ?Self) ?Transfer.Issue {
    const op: Transfer.Op = switch (tag) {
        .memset => .memset,
        .memcpy => .memcpy,
        .memmove => .memmove,
        else => unreachable,
    };
    const src = source orelse return dest.facts.check(op, null, .same);
    return dest.facts.check(op, src.facts, elements(dest.elem, src.elem));
}

fn element(p: *const Program, ref: Inst.Ref) ?Program.Element {
    if (ref == .type_type) return .type_value;
    return .{ .scalar = p.typeValue(ref).scalar() catch return null };
}

fn count(p: *const Program, ref: Inst.Ref) ?u64 {
    return std.math.cast(u64, p.integer(p.typeOperand(ref) catch return null) catch return null);
}

fn array(p: *const Program, ty: Inst.Ref, writable: bool, base: ?Node) ?Self {
    const a = p.arrayType(ty) catch return null;
    return .{
        .elem = element(p, a.elem_type) orelse return null,
        .facts = .{
            .kind = .array,
            .writable = writable,
            .len = count(p, a.len),
            .base = if (base) |node| @backingInt(node) else null,
        },
    };
}

fn declared(p: *const Program, ref: Inst.Ref) ?Self {
    const ty = p.typeOperand(ref) catch return null;
    if (array(p, ty, false, null)) |a| {
        var value = a;
        value.facts.kind = .array_value;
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
        .elem = element(p, ptr.elem) orelse return null,
        .facts = .{
            .kind = if (mode.isSingle()) .single else if (mode.isC()) .c else if (mode.isMany()) .many else .slice,
            .writable = writable,
        },
    };
}

/// Read explicit ZIR types even if the backend cannot represent a binding.
/// Unknown types and dynamic bounds stay with ordinary expression lowering.
pub fn read(p: *const Program, ref: Inst.Ref, baseline: Node, in_comptime: bool, depth: u32) ?Self {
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
            if (slice.facts.kind != .slice) return null;
            return .{ .elem = slice.elem, .facts = .{ .kind = .many, .writable = slice.facts.writable } };
        },
        .slice_start, .slice_end => {
            const op = subscript.read(&p.zir, i).?;
            const base, const start, const end = switch (op) {
                .slice_start => |r| .{ r.lhs, r.start, Inst.Ref.none },
                .slice_end => |r| .{ r.lhs, r.start, r.end },
                else => unreachable,
            };
            var a = read(p, base, baseline, in_comptime, depth + 1) orelse return null;
            if (a.facts.kind != .array) return null;
            const lo = count(p, start) orelse return null;
            const limit = a.facts.len orelse return null;
            const hi = if (end == .none) limit else count(p, end) orelse return null;
            if (lo > hi or hi > limit) return null;
            a.facts.start += lo;
            a.facts.len = hi - lo;
            return a;
        },
        else => return null,
    }
}
