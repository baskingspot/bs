//! Storage decisions for pointer borrows in Zig 0.17.1 ZIR.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Zir = @import("frontend").Zir;
const Inst = Zir.Inst;
const ir = @import("ir");
const Int = @import("types").Int;

pub const Passing = enum {
    value,
    slice,
    slice_z,
    mutable_slice,
    mutable_slice_z,
    many,
    many_z,
    mutable_many,
    const_array,
    mutable_array,
    array_value,
    read_only,
    writable,

    pub fn isArray(self: Passing) bool {
        return self == .const_array or self == .mutable_array or self == .array_value;
    }

    pub fn isWritableSequence(self: Passing) bool {
        return self.isMutableSlice() or self == .mutable_array;
    }

    pub fn isSlice(self: Passing) bool {
        return self == .slice or self == .slice_z or self.isMutableSlice();
    }

    pub fn isMutableSlice(self: Passing) bool {
        return self == .mutable_slice or self == .mutable_slice_z;
    }

    pub fn terminated(self: Passing) bool {
        return self == .slice_z or self == .mutable_slice_z or self == .many_z;
    }

    pub fn isMany(self: Passing) bool {
        return self == .many or self == .many_z or self == .mutable_many;
    }
};

/// Only the address crosses a call. Zig cannot store or return it. Foreign
/// callees must respect the borrow and cannot retain it after returning.
pub const Pointer = struct {
    ptr: ir.Ref,
    ty: Int,
    writable: bool,

    pub fn coerceTo(self: Pointer, ty: Int, writable: bool) !Pointer {
        if (self.ty != ty or (writable and !self.writable)) return error.TypeMismatch;
        return .{ .ptr = self.ptr, .ty = ty, .writable = writable };
    }
};

pub const Type = struct { passing: Passing, elem: Inst.Ref };

pub fn decode(zir: *const Zir, ref: Inst.Ref) !?Type {
    return decodeParameter(zir, ref, false);
}

pub fn decodeParameter(zir: *const Zir, ref: Inst.Ref, external: bool) !?Type {
    if (ref == .slice_const_u8_type) return .{ .passing = .slice, .elem = .u8_type };
    if (ref == .slice_const_u8_sentinel_0_type) return .{ .passing = .slice_z, .elem = .u8_type };
    if (ref == .manyptr_const_u8_type) return .{ .passing = .many, .elem = .u8_type };
    if (ref == .manyptr_const_u8_sentinel_0_type) return .{ .passing = .many_z, .elem = .u8_type };
    if (ref == .manyptr_u8_type) return .{ .passing = .mutable_many, .elem = .u8_type };
    const i = @backingInt(ref.toIndexAllowNone() orelse return null);
    if (zir.instructions.items(.tag)[i] != .ptr_type) return null;
    const ptr = zir.instructions.items(.data)[i].ptr_type;
    var flags = ptr.flags;
    flags.is_mutable = false;
    flags.has_sentinel = false;
    if (@as(u8, @bitCast(flags)) != 0) return error.UnsupportedSignature;
    // An extern call can pass a single borrow to a C pointer parameter.
    // This does not introduce nullable or indexable pointers in Zig bodies.
    if (ptr.size == .c and !external) return error.UnsupportedSignature;
    const info = zir.extraData(Inst.PtrType, ptr.payload_index);
    if (ptr.flags.has_sentinel) {
        const sentinel: Inst.Ref = @fromBackingInt(zir.extra[info.end]);
        if (info.data.elem_type != .u8_type or sentinel != .zero_u8) return error.UnsupportedSignature;
        if (ptr.size == .slice) return .{ .passing = if (ptr.flags.is_mutable) .mutable_slice_z else .slice_z, .elem = .u8_type };
        if (ptr.size != .many or ptr.flags.is_mutable) return error.UnsupportedSignature;
        return .{ .passing = .many_z, .elem = .u8_type };
    }
    const passing: Passing = switch (ptr.size) {
        .one, .c => if (ptr.flags.is_mutable) .writable else .read_only,
        .many => if (ptr.flags.is_mutable) .mutable_many else .many,
        .slice => if (ptr.flags.is_mutable) .mutable_slice else .slice,
    };
    return .{ .passing = passing, .elem = info.data.elem_type };
}

pub const Addresses = std.AutoHashMapUnmanaged(Inst.Ref, void);

/// AstGen uses the allocation itself for `&x`. Index its uses as a value
/// once per file so storage starts at the first definite initialization,
/// even when the first borrow occurs inside a branch or loop. Unborrowed
/// scalars stay in SSA.
pub fn addresses(arena: Allocator, zir: *const Zir) !Addresses {
    var result: Addresses = .empty;
    const tags = zir.instructions.items(.tag);
    const data = zir.instructions.items(.data);
    for (tags, 0..) |tag, i| {
        const refs: []const Inst.Ref = switch (tag) {
            .ref => {
                // Repeated &x on a const binding must name one object too.
                try result.put(arena, data[i].un_tok.operand, {});
                continue;
            },
            // @call passes addresses in a tuple, without argument breaks.
            .array_init_anon => blk: {
                const header = zir.extraData(Inst.MultiOp, data[i].pl_node.payload_index);
                break :blk zir.refSlice(header.end, header.data.operands_len);
            },
            .break_inline, .@"break" => &.{data[i].@"break".operand},
            .dbg_var_val => &.{data[i].str_op.operand},
            .ref_deref, .deref, .int_from_ptr => &.{data[i].un_node.operand},
            .as_node => &.{zir.extraData(Inst.As, data[i].pl_node.payload_index).data.operand},
            else => continue,
        };
        for (refs) |ref| {
            const alloc = ref.toIndexAllowNone() orelse continue;
            switch (tags[@backingInt(alloc)]) {
                .alloc_mut, .resolve_inferred_alloc => try result.put(arena, ref, {}),
                else => {},
            }
        }
    }
    return result;
}
