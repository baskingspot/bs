//! Queries on interned types, shared by Sema and CodeGen.
//!
//! Layout follows upstream's ABI for the two supported targets, which are
//! both 64-bit (`usize` is 64 bits, pointers are 8 bytes). Struct fields are
//! laid out in declaration order; auto-layout field order is not observable
//! by the subset bs compiles yet.

const std = @import("std");
const assert = std.debug.assert;

const InternPool = @import("InternPool.zig");
const Index = InternPool.Index;

pub const ptr_bits = 64;

pub const Class = enum {
    type,
    void,
    bool,
    noreturn,
    int,
    comptime_int,
    float,
    comptime_float,
    pointer,
    array,
    vector,
    @"struct",
    @"enum",
    @"union",
    tuple,
    optional,
    error_union,
    error_set,
    @"fn",
    enum_literal,
    null,
    undefined,
    @"opaque",
    @"anyframe",
    /// bs-modeled `std.lang` types.
    special,
};

/// The classes of the static items that are types: half the types asked
/// about, answered without reading their items.
const static_classes: [InternPool.static_len]?Class = blk: {
    @setEvalBranchQuota(10_000);
    var classes: [InternPool.static_len]?Class = undefined;
    for (&classes, InternPool.static_keys) |*c, key| c.* = switch (key) {
        .simple_type => |t| simpleClass(t),
        else => keyClass(key),
    };
    break :blk classes;
};

/// The class of a type with a key of tag `tag`, null for a value's. Every
/// simple type is static.
fn keyClass(tag: InternPool.KeyTag) ?Class {
    return switch (tag) {
        .int_type => .int,
        .ptr_type => .pointer,
        .array_type => .array,
        .vector_type => .vector,
        .opt_type => .optional,
        .anyframe_type => .@"anyframe",
        .error_union_type => .error_union,
        .error_set_type, .inferred_error_set_type => .error_set,
        .struct_type => .@"struct",
        .enum_type => .@"enum",
        .union_type => .@"union",
        .opaque_type => .@"opaque",
        .tuple_type => .tuple,
        .func_type => .@"fn",
        else => null,
    };
}

fn simpleClass(t: InternPool.SimpleType) Class {
    return switch (t) {
        .f16, .f32, .f64, .f80, .f128, .c_longdouble => .float,
        .usize, .isize, .c_char, .c_short, .c_ushort, .c_int, .c_uint, .c_long, .c_ulong, .c_longlong, .c_ulonglong => .int,
        .anyopaque => .@"opaque",
        .bool => .bool,
        .void => .void,
        .type => .type,
        .anyerror, .adhoc_inferred_error_set => .error_set,
        .comptime_int => .comptime_int,
        .comptime_float => .comptime_float,
        .noreturn => .noreturn,
        .null => .null,
        .undefined => .undefined,
        .enum_literal => .enum_literal,
        .generic_poison, .calling_convention, .clobbers => .special,
    };
}

pub fn class(ip: *const InternPool, ty: Index) Class {
    // Hot: reads a table or the item tag, not the whole key.
    const i = @backingInt(ty);
    if (i < InternPool.static_len) return static_classes[i].?;
    return keyClass(ip.keyTag(ty)).?;
}

pub fn isInt(ip: *const InternPool, ty: Index) bool {
    return class(ip, ty) == .int;
}

pub const IntInfo = std.lang.Type.Int;

pub fn intInfo(ip: *const InternPool, ty: Index) IntInfo {
    if (ip.intType(ty)) |t| return t;
    return switch (ip.keyTag(ty)) {
        .simple_type => switch (ip.simpleType(ty)) {
            .usize => .{ .signedness = .unsigned, .bits = ptr_bits },
            .isize => .{ .signedness = .signed, .bits = ptr_bits },
            // `char` is unsigned in Linux's AAPCS64, signed on Apple's.
            .c_char => .{ .signedness = if (ip.target == .aarch64_linux) .unsigned else .signed, .bits = 8 },
            .c_short => .{ .signedness = .signed, .bits = 16 },
            .c_ushort => .{ .signedness = .unsigned, .bits = 16 },
            .c_int => .{ .signedness = .signed, .bits = 32 },
            .c_uint => .{ .signedness = .unsigned, .bits = 32 },
            .c_long, .c_longlong => .{ .signedness = .signed, .bits = 64 },
            .c_ulong, .c_ulonglong => .{ .signedness = .unsigned, .bits = 64 },
            // Error codes are `u16`, like upstream's default.
            .anyerror, .adhoc_inferred_error_set => .{ .signedness = .unsigned, .bits = 16 },
            // The tag of an enum without fields may be `noreturn`.
            .noreturn => .{ .signedness = .unsigned, .bits = 0 },
            else => unreachable,
        },
        .error_set_type, .inferred_error_set_type => .{ .signedness = .unsigned, .bits = 16 },
        // An enum is represented by its integer tag.
        .enum_type => intInfo(ip, ip.structInfo(ty).tag_type),
        else => unreachable,
    };
}

pub fn floatBits(ip: *const InternPool, ty: Index) u16 {
    return switch (ip.simpleType(ty)) {
        .f16 => 16,
        .f32 => 32,
        .f64 => 64,
        .f80 => 80,
        // `long double` is `double` on aarch64-macos and IEEE quad
        // precision on aarch64-linux.
        .c_longdouble => switch (ip.target) {
            .x86_64_linux => 80,
            .aarch64_macos => 64,
            .aarch64_linux => 128,
        },
        .f128, .comptime_float => 128,
        else => unreachable,
    };
}

/// Bits of precision, counting the implicit leading bit.
pub fn floatSignificandBits(ip: *const InternPool, ty: Index) u16 {
    return switch (floatBits(ip, ty)) {
        16 => 11,
        32 => 24,
        64 => 53,
        80 => 64,
        128 => 113,
        else => unreachable,
    };
}

/// The float type of `bits` bits (`c_longdouble` becomes its bits' type).
pub fn floatOfBits(bits: u16) Index {
    return switch (bits) {
        16 => .f16_type,
        32 => .f32_type,
        64 => .f64_type,
        80 => .f80_type,
        128 => .f128_type,
        else => unreachable,
    };
}

pub fn ptrInfo(ip: *const InternPool, ty: Index) InternPool.PtrType {
    return ip.keyPayload(.ptr_type, ty);
}

pub fn isSlice(ip: *const InternPool, ty: Index) bool {
    const p = ip.keyAs(.ptr_type, ty) orelse return false;
    return p.flags.size == .slice;
}

/// The child of a pointer, optional, or array type.
pub fn childType(ip: *const InternPool, ty: Index) Index {
    return switch (ip.keyTag(ty)) {
        .ptr_type => ip.keyPayload(.ptr_type, ty).child,
        .opt_type => ip.keyPayload(.opt_type, ty),
        .array_type => ip.keyPayload(.array_type, ty).child,
        .vector_type => ip.keyPayload(.vector_type, ty).child,
        else => unreachable,
    };
}

/// The element type of a vector type; any other type itself.
pub fn scalarType(ip: *const InternPool, ty: Index) Index {
    const v = ip.keyAs(.vector_type, ty) orelse return ty;
    return v.child;
}

/// Whether `?ty` is represented as `ty` with 0 meaning null.
pub fn optionalReprIsPtr(ip: *const InternPool, child: Index) bool {
    const p = ip.keyAs(.ptr_type, child) orelse return false;
    return p.flags.size != .c and p.flags.size != .slice and !p.flags.is_allowzero;
}

/// Whether `?ty` is represented as `ty` with a zero first word meaning
/// null, as upstream's optionalReprIsPayload: single and many pointers,
/// slices (null `ptr`), and error sets (error code 0).
pub fn optionalReprIsPayload(ip: *const InternPool, child: Index) bool {
    return switch (ip.keyTag(child)) {
        .ptr_type => {
            const p = ip.keyPayload(.ptr_type, child);
            return p.flags.size != .c and !p.flags.is_allowzero;
        },
        .error_set_type, .inferred_error_set_type => true,
        .simple_type => ip.simpleType(child) == .anyerror,
        else => false,
    };
}

/// Whether no value of `ty` can exist, as upstream's `classify` returns
/// `no_possible_value`: `noreturn` and opaque types; an array or vector
/// with elements (or a sentinel) of such a type; a struct or tuple with a
/// runtime field of such a type; an auto or extern union whose fields all
/// are (one without fields too); an enum whose tag type is (`noreturn`,
/// which an exhaustive enum without fields has). Asserts that the layouts
/// of `ty` and the types it holds by value are resolved.
pub fn hasNoPossibleValue(ip: *const InternPool, ty: Index) bool {
    return switch (class(ip, ty)) {
        .noreturn, .@"opaque" => true,
        .array => {
            const a = ip.keyPayload(.array_type, ty);
            return (a.len != 0 or a.sentinel != .none) and hasNoPossibleValue(ip, a.child);
        },
        .vector => {
            const v = ip.keyPayload(.vector_type, ty);
            return v.len != 0 and hasNoPossibleValue(ip, v.child);
        },
        .tuple => {
            const t = ip.keyPayload(.tuple_type, ty);
            for (t.types, t.values) |ft, fv| if (fv == .none and hasNoPossibleValue(ip, ft)) return true;
            return false;
        },
        .@"struct" => {
            const info = ip.structInfo(ty);
            if (info.layout == .@"packed") return false;
            for (info.field_types, 0..) |ft, i| if (!info.fieldIsComptime(i) and hasNoPossibleValue(ip, ft)) return true;
            return false;
        },
        .@"union" => {
            const info = ip.structInfo(ty);
            if (info.layout == .@"packed") return false;
            for (info.field_types) |ft| if (!hasNoPossibleValue(ip, ft)) return false;
            return true;
        },
        .@"enum" => hasNoPossibleValue(ip, ip.structInfo(ty).tag_type),
        else => false,
    };
}

/// Whether values of this type exist only at compile time. As upstream's
/// Type.classify, a pointer is a runtime type whatever it points to, so
/// the answer depends only on the types `ty` contains by value: exactly
/// the layouts Sema's resolveLayout resolves and records as dependencies.
/// A struct's or union's answer is fixed when its layout is.
pub fn isComptimeOnly(ip: *const InternPool, ty: Index) bool {
    var hit_cycle = false;
    return comptimeOnly(ip, ty, &hit_cycle);
}

/// Whether a call to a function of type `f` instantiates it: a parameter
/// is declared `comptime`, is of a generic type or a comptime-only one, or
/// the return type is generic. Reads the parameter types' fields, which
/// must be resolved: a declaration's are (`Sema.funcCommon`), a function
/// type's only where Sema resolves them before asking.
pub fn fnIsGeneric(ip: *const InternPool, f: InternPool.FuncType) bool {
    if (f.comptime_bits != 0 or f.return_type == .generic_poison_type) return true;
    for (f.param_types) |p| if (p == .generic_poison_type or isComptimeOnly(ip, p)) return true;
    return false;
}

/// Whether referring to a function of type `fn_ty` compiles its body, as
/// upstream's `fnHasRuntimeBits`: a generic function has no body of its own
/// until a call instantiates it, one with a comptime-only parameter or
/// result (`fn (anytype) type`, `fn (T: type) type`) runs only at comptime,
/// and an inline one is analyzed at each call, with that call's arguments.
pub fn fnHasRuntimeBits(ip: *const InternPool, fn_ty: Index) bool {
    const f = ip.keyPayload(.func_type, fn_ty);
    return f.cc != .@"inline" and !fnIsGeneric(ip, f) and !isComptimeOnly(ip, f.return_type);
}

/// Set on CodeGen worker threads (see `Emit.Pool`), which read types while
/// the Sema thread analyzes: `comptimeOnly` there neither writes the
/// per-type cache nor trusts its in-progress mark.
pub threadlocal var codegen_worker: bool = false;

/// Sets `hit_cycle` when the answer assumed that a struct already being
/// examined is not comptime-only; such answers are not cached.
fn comptimeOnly(ip: *const InternPool, ty: Index, hit_cycle: *bool) bool {
    return switch (class(ip, ty)) {
        .type, .comptime_int, .comptime_float, .enum_literal, .null, .undefined, .@"fn", .special => true,
        // Without elements, one possible value, whatever the element type.
        .array => ip.keyPayload(.array_type, ty).lenIncludingSentinel() != 0 and comptimeOnly(ip, childType(ip, ty), hit_cycle),
        .vector => ip.keyPayload(.vector_type, ty).len != 0 and comptimeOnly(ip, childType(ip, ty), hit_cycle),
        .optional => comptimeOnly(ip, childType(ip, ty), hit_cycle),
        .error_union => comptimeOnly(ip, ip.keyPayload(.error_union_type, ty).payload_type, hit_cycle),
        .tuple => {
            const t = ip.keyPayload(.tuple_type, ty);
            for (t.types, t.values) |ft, fv| if (fv == .none and comptimeOnly(ip, ft, hit_cycle)) return true;
            return false;
        },
        .@"struct", .@"union" => {
            const info = ip.structInfo(ty);
            switch (info.comptime_only) {
                .yes => return true,
                .no => return false,
                // Another thread's mark on a CodeGen worker: answered below.
                .computing => if (!codegen_worker) {
                    hit_cycle.* = true;
                    return false;
                },
                .unknown => {},
            }
            // A CodeGen worker reads only types whose layout is resolved,
            // which contain no cycle, and leaves the cache to the Sema
            // thread, whose in-progress marks it must not see or make.
            if (codegen_worker) return for (info.field_types, 0..) |ft, i| {
                if (!info.fieldIsComptime(i) and comptimeOnly(ip, ft, hit_cycle)) break true;
            } else false;
            info.comptime_only = .computing;
            var inner_cycle = false;
            const result = for (info.field_types, 0..) |ft, i| {
                if (!info.fieldIsComptime(i) and comptimeOnly(ip, ft, &inner_cycle)) break true;
            } else false;
            const complete = switch (info.status) {
                .have_field_types, .layout_wip, .have_layout => true,
                else => false,
            };
            info.comptime_only = if (result) .yes else if (inner_cycle or !complete) .unknown else .no;
            // An answer that assumed a type without known fields is not
            // final for the types containing it either.
            if (inner_cycle or !complete) hit_cycle.* = true;
            return result;
        },
        else => false,
    };
}

/// Whether values of this type occupy memory at runtime.
/// As upstream, a partially comptime aggregate (a struct with a `u32` and
/// a `type` field) has runtime bits: its comptime-only fields take no
/// space, and a pointer to it may reach runtime code.
pub fn hasRuntimeBits(ip: *const InternPool, ty: Index) bool {
    return switch (class(ip, ty)) {
        .void, .noreturn, .@"opaque" => false,
        .int, .@"enum" => intInfo(ip, ty).bits != 0,
        .array => ip.keyPayload(.array_type, ty).lenIncludingSentinel() != 0 and hasRuntimeBits(ip, childType(ip, ty)),
        .@"struct", .tuple, .@"union" => abiSize(ip, ty) != 0,
        .optional => !isComptimeOnly(ip, ty) and abiSize(ip, ty) != 0,
        else => !isComptimeOnly(ip, ty),
    };
}

/// The size of `ty`, or null if it has no runtime bits. The layouts below
/// ask for a child's size once, through this: `hasRuntimeBits` computes the
/// size too, so asking both made nested tuples, optionals and error unions
/// cost a power of their depth.
fn runtimeSize(ip: *const InternPool, ty: Index) ?u64 {
    switch (class(ip, ty)) {
        .array => {
            const len = ip.keyPayload(.array_type, ty).lenIncludingSentinel();
            if (len == 0) return null;
            return len *| (runtimeSize(ip, childType(ip, ty)) orelse return null);
        },
        .optional, .@"struct", .@"union", .tuple => |c| {
            if (c == .optional and isComptimeOnly(ip, ty)) return null;
            const size = abiSize(ip, ty);
            return if (size == 0) null else size;
        },
        else => return if (hasRuntimeBits(ip, ty)) abiSize(ip, ty) else null,
    }
}

/// `size` rounded up to `alignment`. A type may be larger than the address
/// space (`[1 << 63]u32`, behind a pointer): sizes stop at the largest
/// multiple.
pub fn alignSize(size: u64, alignment: u64) u64 {
    return std.mem.alignBackward(u64, size +| (alignment - 1), alignment);
}

pub fn intAbiSize(bits: u16) u64 {
    if (bits == 0) return 0;
    const bytes: u64 = (@as(u64, bits) + 7) / 8;
    return alignSize(bytes, intAbiAlignment(bits));
}

pub fn intAbiAlignment(bits: u16) u64 {
    if (bits == 0) return 1;
    const bytes: u64 = (@as(u64, bits) + 7) / 8;
    return @min(std.math.ceilPowerOfTwoAssert(u64, bytes), 16);
}

pub fn abiSize(ip: *const InternPool, ty: Index) u64 {
    return switch (class(ip, ty)) {
        .void, .noreturn, .type, .comptime_int, .comptime_float, .enum_literal, .null, .undefined, .@"fn", .special, .@"opaque" => 0,
        .bool => 1,
        .int, .error_set, .@"enum" => intAbiSize(intInfo(ip, ty).bits),
        .float => switch (ip.keyPayload(.simple_type, ty)) {
            .f16 => 2,
            .f32 => 4,
            .f64 => 8,
            .f80 => 16,
            .c_longdouble => if (ip.target == .aarch64_macos) 8 else 16,
            .f128 => 16,
            else => unreachable,
        },
        .pointer => if (isSlice(ip, ty)) 16 else 8,
        .@"anyframe" => 8,
        .array => blk: {
            const a = ip.keyPayload(.array_type, ty);
            // A pointer may point to one larger than the address space.
            break :blk a.lenIncludingSentinel() *| abiSize(ip, a.child);
        },
        .vector => blk: {
            const v = ip.keyPayload(.vector_type, ty);
            var bytes = laneBytes(ip, ty);
            // As LLVM on aarch64, a vector rounds up to a power of two
            // bytes, except one of soft floats (`softFloat`).
            if (ip.target.arch() == .aarch64 and bytes != 0 and !softFloat(ip, v.child))
                bytes = std.math.ceilPowerOfTwoAssert(u64, bytes);
            break :blk alignSize(bytes, abiAlignment(ip, ty));
        },
        .optional => blk: {
            const child = childType(ip, ty);
            if (optionalReprIsPayload(ip, child)) break :blk abiSize(ip, child);
            // As upstream, `?T` of a `T` with no possible value is always
            // null: it has one possible value.
            if (hasNoPossibleValue(ip, child)) break :blk 0;
            const size = runtimeSize(ip, child) orelse break :blk 1;
            break :blk alignSize(size +| 1, abiAlignment(ip, child));
        },
        .error_union => blk: {
            const layout = errorUnionLayout(ip, ty);
            break :blk layout.size;
        },
        .@"struct", .@"union" => blk: {
            const info = ip.structInfo(ty);
            assert(info.status == .have_layout);
            break :blk info.size;
        },
        .tuple => tupleOffset(ip, ty, null),
    };
}

/// Whether LLVM lays `ty` out as a soft float on aarch64: f80 on both
/// targets, and f128 on aarch64-macos (`long double` is IEEE quad on
/// aarch64-linux).
fn softFloat(ip: *const InternPool, ty: Index) bool {
    return switch (ip.target) {
        .x86_64_linux => false,
        .aarch64_macos => ty == .f80_type or ty == .f128_type,
        .aarch64_linux => ty == .f80_type,
    };
}

pub fn abiAlignment(ip: *const InternPool, ty: Index) u64 {
    return switch (class(ip, ty)) {
        .void, .noreturn, .type, .comptime_int, .comptime_float, .enum_literal, .null, .undefined, .special, .@"opaque" => 1,
        // The target's minimum function alignment, as upstream.
        .@"fn" => if (ip.target.arch() == .aarch64) 4 else 1,
        .bool => 1,
        .int, .error_set, .@"enum" => intAbiAlignment(intInfo(ip, ty).bits),
        // Soft floats are 8-byte aligned on aarch64, as LLVM lays them
        // out; f128 is not one on aarch64-linux, where it is `long double`.
        .float => if (softFloat(ip, ty)) 8 else @min(abiSize(ip, ty), 16),
        .pointer, .@"anyframe" => 8,
        .array => abiAlignment(ip, childType(ip, ty)),
        .vector => blk: {
            const v = ip.keyPayload(.vector_type, ty);
            if (v.len == 0) break :blk 1;
            if (ip.target.arch() == .aarch64) {
                // LLVM's, as upstream's builds: the vector's bits in bytes,
                // rounded up to a power of two and capped at the stack
                // alignment; a vector of soft floats is aligned
                // as its elements.
                if (softFloat(ip, v.child)) break :blk abiAlignment(ip, v.child);
                const elem_bits: u64 = switch (class(ip, v.child)) {
                    .bool => 1,
                    .int, .@"enum" => intInfo(ip, v.child).bits,
                    .float => floatBits(ip, v.child),
                    else => abiSize(ip, v.child) * 8,
                };
                if (elem_bits == 0) break :blk 1;
                const bytes = (elem_bits * v.len + 7) / 8;
                break :blk std.math.ceilPowerOfTwoAssert(u64, @min(bytes, 16));
            }
            // Upstream's stage2_x86_64 rule for a CPU without AVX.
            if (v.child == .bool_type) break :blk if (v.len > 64) 16 else std.math.ceilPowerOfTwoAssert(u64, (v.len + 7) / 8);
            break :blk if (abiSize(ip, v.child) == 0) 1 else 16;
        },
        .optional => abiAlignment(ip, childType(ip, ty)),
        .error_union => @max(2, abiAlignment(ip, ip.keyPayload(.error_union_type, ty).payload_type)),
        .@"struct", .@"union" => blk: {
            const info = ip.structInfo(ty);
            assert(info.status == .have_layout);
            break :blk info.alignment;
        },
        .tuple => tupleAlignment(ip, ty),
    };
}

/// Byte offset of the "is non-null" flag of a non-pointer-like optional.
pub fn optionalFlagOffset(ip: *const InternPool, opt_ty: Index) u64 {
    return abiSize(ip, childType(ip, opt_ty));
}

pub const ErrorUnionLayout = struct {
    err_offset: u64,
    payload_offset: u64,
    size: u64,
    alignment: u64,
};

/// The error code (`u16`) comes first, then the payload.
pub fn errorUnionLayout(ip: *const InternPool, ty: Index) ErrorUnionLayout {
    const payload = ip.keyPayload(.error_union_type, ty).payload_type;
    // As upstream, a payload without bits still aligns the error union
    // (`E!S` of a `struct { x: u64, n: noreturn }` is 8 bytes).
    const payload_size = runtimeSize(ip, payload) orelse {
        const alignment = @max(2, abiAlignment(ip, payload));
        return .{ .err_offset = 0, .payload_offset = 0, .size = alignment, .alignment = alignment };
    };
    const pa = abiAlignment(ip, payload);
    const alignment = @max(pa, 2);
    const payload_offset = std.mem.alignForward(u64, 2, pa);
    return .{
        .err_offset = 0,
        .payload_offset = payload_offset,
        .size = alignSize(payload_offset +| payload_size, alignment),
        .alignment = alignment,
    };
}

pub const UnionLayout = struct {
    tag_offset: u64,
    payload_offset: u64,
    /// 0 if the union has no runtime tag.
    tag_size: u64,
};

/// Where a union's tag and payload are, as its layout (Sema's
/// `type_layout`) placed them.
pub fn unionLayout(ip: *const InternPool, ty: Index) UnionLayout {
    const info = ip.structInfo(ty);
    if (!info.has_runtime_tag) return .{ .tag_offset = 0, .payload_offset = 0, .tag_size = 0 };
    return .{ .tag_offset = info.field_offsets[0], .payload_offset = info.field_offsets[1], .tag_size = abiSize(ip, info.tag_type) };
}

/// The tag's and the payload's offsets in a union with a runtime tag, for
/// its layout to record: as upstream's `getUnionLayout`, the tag goes
/// first unless the fields that can be active are more aligned than it.
/// (The union's own size and alignment count every field.)
pub fn unionTagPayloadOffsets(ip: *const InternPool, info: *const InternPool.ContainerInfo) [2]u64 {
    var payload_size: u64 = 0;
    var payload_align: u64 = 1;
    for (info.field_types, 0..) |ft, i| {
        if (hasNoPossibleValue(ip, ft)) continue;
        if (hasRuntimeBits(ip, ft)) payload_size = @max(payload_size, abiSize(ip, ft));
        payload_align = @max(payload_align, unionFieldAlign(ip, info, @intCast(i)));
    }
    if (abiAlignment(ip, info.tag_type) < payload_align) return .{ payload_size, 0 };
    return .{ 0, abiSize(ip, info.tag_type) };
}

/// The alignment of union field `i`: its explicit `align(n)`, else its
/// type's.
pub fn unionFieldAlign(ip: *const InternPool, info: *const InternPool.ContainerInfo, i: u32) u64 {
    if (info.field_aligns.len != 0 and info.field_aligns[i] != 0) return info.field_aligns[i];
    return abiAlignment(ip, info.field_types[i]);
}

/// The runtime tag value of union field `field`: its enum tag, or for a
/// hidden safety tag the field index.
pub fn unionFieldTag(ip: *const InternPool, ty: Index, field: u32) u64 {
    const info = ip.structInfo(ty);
    if (ip.keyTag(info.tag_type) != .enum_type) return field;
    const tag_info = ip.structInfo(info.tag_type);
    const i = tag_info.fieldIndex(ip, ip.stringSlice(info.field_names[field])).?;
    const v = tag_info.field_defaults[i];
    return ip.intValue(u64, v) orelse @bitCast(ip.intValue(i64, v).?);
}

pub fn tupleAlignment(ip: *const InternPool, ty: Index) u64 {
    const t = ip.keyPayload(.tuple_type, ty);
    var alignment: u64 = 1;
    for (t.types, t.values) |ft, fv| if (fv == .none) {
        alignment = @max(alignment, abiAlignment(ip, ft));
    };
    return alignment;
}

/// The offset of field `field` of a tuple (0 for one that takes no space),
/// or the tuple's size for null. Fields are in order, but an anonymous
/// struct's are in descending alignment, as those of upstream's, an auto
/// layout struct (`Sema.structLayout`). Upstream's sort may put fields of
/// the same alignment in another order beyond 24 fields.
pub fn tupleOffset(ip: *const InternPool, ty: Index, field: ?usize) u64 {
    const t = ip.keyPayload(.tuple_type, ty);
    const field_align: u64 = if (field) |f| blk: {
        if (t.values[f] != .none or !hasRuntimeBits(ip, t.types[f])) return 0;
        break :blk abiAlignment(ip, t.types[f]);
    } else 0;
    var max_align: u64 = 1;
    var offset: u64 = 0;
    for (t.types, t.values, 0..) |ft, fv, i| {
        if (fv != .none) continue;
        // A field without bits counts for the alignment, but not here.
        const size = runtimeSize(ip, ft) orelse continue;
        const a = abiAlignment(ip, ft);
        max_align = @max(max_align, a);
        if (t.names.len == 0) {
            offset = alignSize(offset, a);
            if (field == i) return offset;
        } else if (field) |f| {
            if (a < field_align or a == field_align and i >= f) continue;
        }
        // Sizes are multiples of alignments, so in descending alignment
        // no field needs padding before it.
        offset +|= size;
    }
    if (field != null) return offset;
    return alignSize(offset, max_align);
}

/// Whether `ty` is a tuple, not the anonymous struct (a tuple type with
/// field names) of a literal such as `.{ .a = 1 }`.
pub fn isTuple(ip: *const InternPool, ty: Index) bool {
    return ip.keyTag(ty) == .tuple_type and ip.keyPayload(.tuple_type, ty).names.len == 0;
}

/// The value of field `i` of struct or tuple `ty` if it is a `comptime`
/// field, else `.none`.
pub fn comptimeFieldValue(ip: *const InternPool, ty: Index, i: usize) Index {
    return switch (ip.keyTag(ty)) {
        .tuple_type => ip.keyPayload(.tuple_type, ty).values[i],
        .struct_type => if (ip.structInfo(ty).fieldIsComptime(i)) ip.structInfo(ty).field_defaults[i] else .none,
        else => .none,
    };
}

pub fn fieldCount(ip: *const InternPool, ty: Index) usize {
    return switch (ip.keyTag(ty)) {
        .struct_type, .union_type => ip.structInfo(ty).field_types.len,
        .tuple_type => ip.keyPayload(.tuple_type, ty).types.len,
        .array_type => ip.keyPayload(.array_type, ty).len,
        else => unreachable,
    };
}

pub fn fieldType(ip: *const InternPool, ty: Index, i: usize) Index {
    return switch (ip.keyTag(ty)) {
        .struct_type, .union_type => ip.structInfo(ty).field_types[i],
        .tuple_type => ip.keyPayload(.tuple_type, ty).types[i],
        .array_type => ip.keyPayload(.array_type, ty).child,
        else => unreachable,
    };
}

/// The byte offset of field `i`. A packed struct's fields live in its
/// backing integer at offset 0 (see `packedFieldBitOffset`).
pub fn fieldOffset(ip: *const InternPool, ty: Index, i: usize) u64 {
    return switch (ip.keyTag(ty)) {
        .struct_type => if (isPackedStruct(ip, ty)) 0 else ip.structInfo(ty).field_offsets[i],
        .union_type => unionLayout(ip, ty).payload_offset,
        .tuple_type => tupleOffset(ip, ty, i),
        .array_type => i *| abiSize(ip, ip.keyPayload(.array_type, ty).child),
        // A slice's `ptr` and `len`.
        .ptr_type => i * 8,
        else => unreachable,
    };
}

/// The integer type `@Int(.unsigned, log2(bits))` used for shift amounts.
pub fn log2IntBits(bits: u16) u16 {
    if (bits <= 1) return 0;
    return std.math.log2_int_ceil(u16, bits);
}

/// The bytes the elements of vector type `ty` take, to which `abiSize`
/// adds padding. Upstream's stage2_x86_64 layout: bools are bits, other
/// elements are laid out like an array.
pub fn laneBytes(ip: *const InternPool, ty: Index) u64 {
    const v = ip.keyPayload(.vector_type, ty);
    return if (v.child == .bool_type) (v.len + 7) / 8 else v.len *| abiSize(ip, v.child);
}

/// Whether `@bitSizeOf` accepts `ty`: upstream's `hasBitRepresentation`,
/// plus every enum and error set, which upstream allows for now.
pub fn hasBitSize(ip: *const InternPool, ty: Index) bool {
    return switch (class(ip, ty)) {
        .void, .bool, .int, .float, .@"enum", .error_set => true,
        .pointer => ptrInfo(ip, ty).flags.size != .slice,
        .optional => optionalReprIsPtr(ip, childType(ip, ty)),
        .@"struct", .@"union" => isPacked(ip, ty),
        .array, .vector => hasBitSize(ip, childType(ip, ty)),
        else => false,
    };
}

pub fn isPackedStruct(ip: *const InternPool, ty: Index) bool {
    return ip.keyTag(ty) == .struct_type and ip.structInfo(ty).layout == .@"packed";
}

/// A packed struct or packed union: a value of its backing integer type.
pub fn isPacked(ip: *const InternPool, ty: Index) bool {
    return switch (ip.keyTag(ty)) {
        .struct_type, .union_type => ip.structInfo(ty).layout == .@"packed",
        else => false,
    };
}

/// Extends the static bytes `out` of a value of packed type `ty` past its
/// bits as those of its backing integer are, whatever the sign of its fields.
pub fn extendPacked(ip: *const InternPool, ty: Index, out: []u8) void {
    const int = intInfo(ip, ip.structInfo(ty).tag_type);
    if (int.bits == 0) return;
    const last = (int.bits - 1) / 8;
    const unused: u3 = @intCast(7 - (int.bits - 1) % 8);
    const negative = int.signedness == .signed and (out[last] << unused) & 0x80 != 0;
    const above = @as(u8, 0xff) << (7 - unused) << 1;
    if (negative) out[last] |= above else out[last] &= ~above;
    @memset(out[last + 1 ..], if (negative) 0xff else 0);
}

/// The bit offset of field `i` of packed struct `ty` in its backing
/// integer.
pub fn packedFieldBitOffset(ip: *const InternPool, ty: Index, i: usize) u16 {
    return @intCast(ip.structInfo(ty).field_offsets[i]);
}

/// The number of bits `ty` occupies in a packed struct, or null if it
/// cannot be a packed struct field (bs does not support pointers there).
pub fn packedBits(ip: *const InternPool, ty: Index) ?u16 {
    if (ty == .bool_type) return 1;
    return switch (class(ip, ty)) {
        .void => 0,
        .int, .@"enum" => intInfo(ip, ty).bits,
        .float => floatBits(ip, ty),
        .@"struct", .@"union" => if (isPacked(ip, ty)) intInfo(ip, ip.structInfo(ty).tag_type).bits else null,
        else => null,
    };
}
