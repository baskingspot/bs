//! Storage decisions for pointer borrows in Zig 0.17.1 ZIR.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Zir = @import("frontend").Zir;
const Inst = Zir.Inst;
const packed_value = @import("packed_value");
const metadata = @import("pointer_type");
const declaredAlignment = @import("types").declaredAlignment;
const Int = @import("types").Int;

const Program = @import("Program.zig");

pub const Attributes = metadata.Attributes;
pub const Info = metadata.Info;
pub const Offset = metadata.Offset;
pub const Passing = metadata.Passing;
pub const Size = metadata.Size;

pub const Arithmetic = enum {
    offset,
    distance,
    incompatible_types,
    invalid_operands,
    invalid_offset_operator,
    invalid_distance_operator,
    incompatible_elements,
    zero_stride,
};

/// An array pointer's distance element is the array's child. A many
/// pointer to arrays instead measures distance in whole rows.
pub const Operand = struct {
    size: Size,
    elem: Program.Element,

    pub fn requiresIndex(ptr: Operand) bool {
        return ptr.size == .many or ptr.size == .c;
    }
};

pub fn arithmetic(tag: Inst.Tag, lhs: Operand, rhs: ?Operand) Arithmetic {
    const other = rhs orelse {
        if (!lhs.requiresIndex()) return .incompatible_types;
        return if (tag == .add or tag == .sub) .offset else .invalid_offset_operator;
    };
    if (lhs.size == .slice or other.size == .slice)
        return if (lhs.size == other.size and lhs.elem.same(other.elem)) .invalid_operands else .incompatible_types;
    if (tag != .sub) return .invalid_distance_operator;
    if (!lhs.elem.same(other.elem)) return .incompatible_elements;
    if (lhs.elem != .incomplete and lhs.elem.layout().size == 0) return .zero_stride;
    return .distance;
}

test "pointer operators depend on size and subtraction on element identity" {
    const one: Operand = .{ .size = .one, .elem = .{ .scalar = .{ .integer = try Program.intType(.u16_type) } } };
    const many: Operand = .{ .size = .many, .elem = one.elem };
    const zero: Operand = .{ .size = .c, .elem = .{ .scalar = .void_value } };
    try std.testing.expectEqual(.incompatible_types, arithmetic(.add, one, null));
    try std.testing.expectEqual(.offset, arithmetic(.add, many, null));
    try std.testing.expectEqual(.distance, arithmetic(.sub, one, many));
    try std.testing.expectEqual(.invalid_distance_operator, arithmetic(.add, zero, many));
    try std.testing.expectEqual(.incompatible_elements, arithmetic(.sub, zero, many));
    try std.testing.expectEqual(.zero_stride, arithmetic(.sub, zero, zero));
}

pub fn checkOptionalMany(src: Info, dest: Info) !void {
    if (src.child != dest.child or (src.attrs.is_const and !dest.attrs.is_const) or src.alignment() < dest.alignment()) return error.TypeMismatch;
    if (dest.sentinel != null and src.sentinel != dest.sentinel) return error.TypeMismatch;
}

/// Reflection retains the child type even when there is no runtime passing mode.
pub const Reflection = struct {
    child: Program.TypeValue,
    size: Size,
    attrs: Attributes,
    sentinel: ?u64 = null,
    bit_range: ?packed_value.Range = null,

    pub fn init(child: Program.TypeValue, size: Size, attrs: Attributes, sentinel: ?u64) !Reflection {
        if (child.is(.noreturn_type) or (size != .one and child.is(.anyopaque_type))) return error.TypeMismatch;
        if (sentinel != null and size != .many and size != .slice) return error.InvalidPointerSentinel;
        var resolved = attrs;
        if (size == .c) resolved.allow_zero = true;
        return .{ .child = child, .size = size, .attrs = resolved, .sentinel = sentinel };
    }

    /// Use the runtime representation only when it preserves the entire type.
    pub fn runtimeType(ptr: Reflection) ?Program.TypeValue {
        if (ptr.bit_range != null) return null;
        if (ptr.size == .one) {
            if (ptr.child == .array) {
                if (ptr.attrs.is_volatile) return null;
                return .{ .array_pointer = .{
                    .ty = ptr.child.array.ty,
                    .mode = if (ptr.attrs.is_const) .read_only else .writable,
                    .sentinel = ptr.child.array.sentinel,
                    .alignment = ptr.attrs.alignment,
                    .allow_zero = ptr.attrs.allow_zero,
                } };
            }
            return .{ .single_pointer = .{
                .child = if (ptr.child.is(.empty_tuple_type))
                    .empty_tuple
                else if (ptr.child.is(.type_type))
                    .type_value
                else if (ptr.child.is(.void_type))
                    .{ .scalar = .void_value }
                else if (ptr.child.is(.anyopaque_type))
                    .{ .incomplete = null }
                else if (ptr.child == .pointer)
                    .{ .pointer = ptr.child.pointer }
                else if (ptr.child == .single_pointer)
                    .{ .address = ptr.child.single_pointer.addressElement() catch return null }
                else
                    .{ .scalar = ptr.child.scalar() catch return null },
                .writable = !ptr.attrs.is_const,
                .is_volatile = ptr.attrs.is_volatile,
                .allow_zero = ptr.attrs.allow_zero,
                .optional = false,
                .alignment = ptr.attrs.alignment,
            } };
        }
        const int = ptr.child.integer() catch return null;
        return .{ .pointer = Info.init(int, ptr.size, ptr.attrs, ptr.sentinel) catch return null };
    }
};

pub const Type = struct { passing: Passing, elem: Inst.Ref };

pub fn byteAlignment(n: Int.Literal) !std.mem.Alignment {
    return declaredAlignment(n) catch error.OutOfRange;
}

pub const Aligned = struct {
    child: Inst.Ref,
    size: Size,
    is_const: bool,
    allow_zero: bool,
    alignment: Inst.Ref,

    pub fn passing(ty: Aligned) Passing {
        const mode: Passing = switch (ty.size) {
            .one => .forSingle(!ty.is_const, false),
            .slice => .forSlice(ty.is_const, false),
            .many => .forMany(ty.is_const, false),
            .c => if (ty.is_const) .c else .mutable_c,
        };
        return mode.qualified(ty.allow_zero) catch unreachable;
    }

    pub fn resolve(ty: Aligned, child: Int, alignment: std.mem.Alignment) !Info {
        return Info.init(child, ty.size, .{ .is_const = ty.is_const, .is_volatile = false, .allow_zero = ty.allow_zero, .alignment = alignment }, null);
    }
};

pub fn aligned(zir: *const Zir, ty: @FieldType(Inst.Data, "ptr_type")) !Aligned {
    var flags = ty.flags;
    flags.is_mutable = false;
    flags.has_align = false;
    flags.is_allowzero = false;
    if (!ty.flags.has_align or @as(u8, @bitCast(flags)) != 0) return error.UnsupportedExpression;
    const extra = zir.extraData(Inst.PtrType, ty.payload_index);
    return .{
        .child = extra.data.elem_type,
        .size = ty.size,
        .is_const = !ty.flags.is_mutable,
        .allow_zero = ty.flags.is_allowzero,
        .alignment = zir.refSlice(extra.end, 1)[0],
    };
}

/// A local result location can evaluate the sentinel expression. The
/// signature decoder below only admits integer zero and optional null.
pub const Terminated = struct { elem: Inst.Ref, sentinel: Inst.Ref, alignment: ?Inst.Ref, passing: Passing };

pub fn terminated(zir: *const Zir, ref: Inst.Ref) !?Terminated {
    const i = @backingInt(ref.toIndexAllowNone() orelse return null);
    if (zir.instructions.items(.tag)[i] != .ptr_type) return null;
    const ptr = zir.instructions.items(.data)[i].ptr_type;
    if (!ptr.flags.has_sentinel) return null;
    var flags = ptr.flags;
    flags.is_mutable = false;
    flags.has_sentinel = false;
    if (ptr.size == .many) {
        flags.is_allowzero = false;
        flags.has_align = false;
    }
    if (@as(u8, @bitCast(flags)) != 0) return error.UnsupportedSignature;
    const info = zir.extraData(Inst.PtrType, ptr.payload_index);
    return .{
        .elem = info.data.elem_type,
        .sentinel = @fromBackingInt(zir.extra[info.end]),
        .alignment = if (ptr.flags.has_align) @fromBackingInt(zir.extra[info.end + 1]) else null,
        .passing = switch (ptr.size) {
            .slice => .forSlice(!ptr.flags.is_mutable, true),
            .many => try Passing.forMany(!ptr.flags.is_mutable, true).qualified(ptr.flags.is_allowzero),
            else => return error.UnsupportedSignature,
        },
    };
}

pub fn decode(zir: *const Zir, ref: Inst.Ref) !?Type {
    if (ref == .slice_const_u8_type) return .{ .passing = .slice, .elem = .u8_type };
    if (ref == .slice_const_u8_sentinel_0_type) return .{ .passing = .slice_z, .elem = .u8_type };
    if (ref == .manyptr_const_u8_type) return .{ .passing = .many, .elem = .u8_type };
    if (ref == .manyptr_const_u8_sentinel_0_type) return .{ .passing = .many_z, .elem = .u8_type };
    if (ref == .manyptr_u8_type) return .{ .passing = .mutable_many, .elem = .u8_type };
    const i = @backingInt(ref.toIndexAllowNone() orelse return null);
    if (zir.instructions.items(.tag)[i] != .ptr_type) return null;
    const ptr = zir.instructions.items(.data)[i].ptr_type;
    if (try terminated(zir, ref)) |ty| {
        const optional = if (ty.elem.toIndex()) |el| zir.instructions.items(.tag)[@backingInt(el)] == .optional_type else false;
        if (!optional) _ = try Program.intType(ty.elem);
        // AstGen folds byte and usize coercions, but leaves @as(T, 0)
        // for the other integer widths.
        if (ty.sentinel.toIndex()) |index| {
            const inst = zir.instructions.get(@backingInt(index));
            if (inst.tag != .as_node) return error.UnsupportedSignature;
            const cast = zir.extraData(Inst.As, inst.data.pl_node.payload_index).data;
            const expected: Inst.Ref = if (optional) .null_value else .zero;
            if (cast.dest_type != ty.elem or cast.operand != expected) return error.UnsupportedSignature;
        } else if (!(ty.elem == .u8_type and ty.sentinel == .zero_u8) and !(ty.elem == .usize_type and ty.sentinel == .zero_usize)) return error.UnsupportedSignature;
        return .{ .passing = ty.passing, .elem = ty.elem };
    }
    const elem = try plainChild(zir, ptr);
    if (ptr.flags.is_volatile) _ = try Program.intType(elem);
    const passing: Passing = switch (ptr.size) {
        .one => .forSingle(ptr.flags.is_mutable, ptr.flags.is_volatile),
        .c => if (ptr.flags.is_mutable) .mutable_c else .c,
        .many => .forMany(!ptr.flags.is_mutable, false),
        .slice => .forSlice(!ptr.flags.is_mutable, false),
    };
    return .{ .passing = try passing.qualified(ptr.flags.is_allowzero), .elem = elem };
}

pub fn plainChild(zir: *const Zir, ptr: @FieldType(Inst.Data, "ptr_type")) !Inst.Ref {
    var flags = ptr.flags;
    flags.is_mutable = false;
    if (ptr.size == .one) flags.is_volatile = false;
    flags.is_allowzero = false;
    if (@as(u8, @bitCast(flags)) != 0) return error.UnsupportedSignature;
    return zir.extraData(Inst.PtrType, ptr.payload_index).data.elem_type;
}

pub const AddressUse = enum(u8) { absent, stored, implicit, explicit, whole, field, as_integer };

// One byte per ZIR ref, including the static refs. The syntax cache can
// borrow this column without rebuilding a hash table or walking the ZIR.
pub const Addresses = struct {
    uses: []const AddressUse,

    pub const empty: Addresses = .{ .uses = &.{} };

    pub fn get(a: Addresses, ref: Inst.Ref) ?AddressUse {
        const i = @backingInt(ref);
        if (i >= a.uses.len) return null;
        return switch (a.uses[i]) {
            .absent, .stored => null,
            else => |use| use,
        };
    }

    /// Assigning through a field takes no address that outlives the store,
    /// but a union needs somewhere to keep the payload between branches.
    pub fn storesField(a: Addresses, ref: Inst.Ref) bool {
        const i = @backingInt(ref);
        return i < a.uses.len and a.uses[i] == .stored;
    }

    pub fn contains(a: Addresses, ref: Inst.Ref) bool {
        return a.get(ref) != null;
    }
};

// Keep the strongest use. Borrowing a slice field needs the descriptor's
// address, but borrowing an element only needs the backing array.
fn markRef(uses: []AddressUse, ref: Inst.Ref, use: AddressUse) void {
    const entry = &uses[@backingInt(ref)];
    if (@backingInt(entry.*) < @backingInt(use)) entry.* = use;
}

/// AstGen uses the allocation itself for `&x`. Index its uses as a value
/// once per file so storage starts at the first definite initialization,
/// even when the first borrow occurs inside a branch or loop. Unborrowed
/// scalars stay in SSA.
pub fn addresses(arena: Allocator, zir: *const Zir) !Addresses {
    const tags = zir.instructions.items(.tag);
    const data = zir.instructions.items(.data);
    const uses = try arena.alloc(AddressUse, Inst.Ref.static_len + tags.len);
    @memset(uses, .absent);
    for (tags, 0..) |tag, i| {
        if (tag == .store_node) {
            // A whole assignment replaces the binding instead.
            var target = zir.extraData(Inst.Bin, data[i].pl_node.payload_index).data.lhs;
            var projected = false;
            while (target.toIndex()) |parent| {
                if (tags[@backingInt(parent)] != .field_ptr) {
                    if (projected and (tags[@backingInt(parent)] == .alloc_mut or tags[@backingInt(parent)] == .resolve_inferred_alloc)) markRef(uses, target, .stored);
                    break;
                }
                target = zir.extraData(Inst.Field, data[@backingInt(parent)].pl_node.payload_index).data.lhs;
                projected = true;
            }
        }
        var stride: usize = 1;
        const refs: []const Inst.Ref = switch (tag) {
            .try_ptr => &.{zir.extraData(Inst.Try, data[i].pl_node.payload_index).data.operand},
            .field_call => &.{zir.extraData(Inst.FieldCall, data[i].pl_node.payload_index).data.obj_ptr},
            .atomic_load => &.{zir.extraData(Inst.AtomicLoad, data[i].pl_node.payload_index).data.ptr},
            .atomic_store => &.{zir.extraData(Inst.AtomicStore, data[i].pl_node.payload_index).data.ptr},
            .atomic_rmw => &.{zir.extraData(Inst.AtomicRmw, data[i].pl_node.payload_index).data.ptr},
            .extended => blk: {
                const ext = data[i].extended;
                if (ext.opcode == .ptr_cast_full) break :blk &.{zir.extraData(Inst.BinNode, ext.operand).data.rhs};
                if (ext.opcode == .field_parent_ptr) break :blk &.{zir.extraData(Inst.FieldParentPtr, ext.operand).data.field_ptr};
                if (ext.opcode != .cmpxchg) continue;
                const a = zir.extraData(Inst.Cmpxchg, ext.operand).data;
                break :blk &.{ a.ptr, a.expected_value, a.new_value };
            },
            .switch_block_ref, .switch_block_err_union => {
                const block = zir.getSwitchBlock(@fromBackingInt(@intCast(i)));
                if (tag == .switch_block_err_union and !block.non_err_case.?.operand_is_ref) continue;
                markRef(uses, block.main_operand, .explicit);
                continue;
            },
            .ref => {
                markRef(uses, data[i].un_tok.operand, .implicit);
                continue;
            },
            // AstGen also forms a ref for a plain indexed read. Only a
            // projection that produces an address needs backing storage.
            .elem_ptr_node, .field_ptr => {
                const payload = data[i].pl_node.payload_index;
                const lhs = if (tag == .elem_ptr_node) zir.extraData(Inst.Bin, payload).data.lhs else zir.extraData(Inst.Field, payload).data.lhs;
                const base = lhs.toIndex() orelse continue;
                switch (tags[@backingInt(base)]) {
                    .ref => markRef(uses, data[@backingInt(base)].un_tok.operand, if (tag == .field_ptr) .field else .explicit),
                    .make_ptr_const => uses[@backingInt(lhs)] = .explicit,
                    else => {},
                }
                continue;
            },
            // Array and tuple initializers use addresses directly, without argument breaks.
            .array_init, .array_init_ref, .array_init_anon => blk: {
                const header = zir.extraData(Inst.MultiOp, data[i].pl_node.payload_index);
                break :blk zir.refSlice(header.end, header.data.operands_len);
            },
            .struct_init, .struct_init_ref, .struct_init_anon => blk: {
                // Both named and anonymous items put the initializer after the field ID.
                const header = zir.extraData(Inst.StructInit, data[i].pl_node.payload_index);
                stride = 2;
                break :blk zir.refSlice(header.end, stride * header.data.fields_len);
            },
            .break_inline, .@"break", .switch_continue => &.{data[i].@"break".operand},
            .cmp_eq, .cmp_neq => blk: {
                const bin = zir.extraData(Inst.Bin, data[i].pl_node.payload_index).data;
                break :blk &.{ bin.lhs, bin.rhs };
            },
            .dbg_var_val => &.{data[i].str_op.operand},
            .ret_node, .ref_deref, .deref, .int_from_ptr, .optional_payload_safe_ptr, .optional_payload_unsafe_ptr, .err_union_payload_unsafe_ptr => &.{data[i].un_node.operand},
            .as_node => &.{zir.extraData(Inst.As, data[i].pl_node.payload_index).data.operand},
            .ptr_cast, .store_node, .store_to_inferred_ptr => &.{zir.extraData(Inst.Bin, data[i].pl_node.payload_index).data.rhs},
            else => continue,
        };
        var pos = stride - 1;
        while (pos < refs.len) : (pos += stride) {
            const ref = refs[pos];
            const alloc = ref.toIndexAllowNone() orelse continue;
            switch (tags[@backingInt(alloc)]) {
                .ref => markRef(uses, data[@backingInt(alloc)].un_tok.operand, switch (tag) {
                    .int_from_ptr, .ptr_cast => .as_integer,
                    .extended => if (data[i].extended.opcode == .ptr_cast_full) .as_integer else .explicit,
                    else => .explicit,
                }),
                // Passing &x as a value can replace the whole union, unlike
                // a switch capture or a projection of its active payload.
                .alloc_mut, .resolve_inferred_alloc => markRef(uses, ref, if (tag == .field_call) .explicit else .whole),
                .alloc_comptime_mut, .make_ptr_const => uses[@backingInt(ref)] = .explicit,
                .extended => if (data[@backingInt(alloc)].extended.opcode == .alloc) {
                    uses[@backingInt(ref)] = .explicit;
                },
                .field_ptr => {
                    // A nested field borrows the root allocation too.
                    var parent = alloc;
                    while (tags[@backingInt(parent)] == .field_ptr) {
                        const field = zir.extraData(Inst.Field, data[@backingInt(parent)].pl_node.payload_index).data;
                        const entry = &uses[@backingInt(field.lhs)];
                        if (entry.* == .explicit or entry.* == .whole) break;
                        entry.* = .explicit;
                        parent = field.lhs.toIndex() orelse break;
                    }
                },
                else => {},
            }
        }
    }
    return .{ .uses = uses };
}
