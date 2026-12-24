//! How the x86_64 System V C convention passes a value, by its type
//! (psABI 3.2.3). bs's own backend and the LLVM emitter both follow it.

const std = @import("std");

const InternPool = @import("../../InternPool.zig");
const Index = InternPool.Index;
const Type = @import("../../Type.zig");

/// The SysV class of one eightbyte of a value (the psABI's INTEGER, SSE,
/// SSEUP, X87, X87UP, NO_CLASS, and MEMORY).
pub const Eb = enum { none, int, sse, sseup, x87, x87up, memory };

/// How the C convention passes a value of a type:
/// - `int`: in one GPR, a 1-, 2-, 4-, or 8-byte value of class INTEGER,
///   extended like a load;
/// - `int_pair`: a 16-byte integer, or an aggregate of one, in two GPRs or
///   in memory, never one eightbyte in each;
/// - `sse`: a float, or a 16-byte SSE/SSEUP value, in one XMM register;
/// - `agg`: any other value of one or two eightbytes in registers, each
///   `.int` (the next GPR) or `.sse` (the next XMM register), read from and
///   written to the value's memory; the second may be `.none`;
/// - `x87`: an `f80` (or a struct of one), in memory as an argument and in
///   st0 as a result;
/// - `memory`: in the outgoing area as an argument, through a pointer in
///   rdi as a result;
/// - results only, vectors over 16 bytes as Clang returns
///   them without AVX: `xwords`, in xmm0 and on, 16 bytes each;
///   `qwords3`, three 8-byte elements in rax, rdx, and rcx (`.int`) or in
///   xmm0, xmm1, and st0 (`.sse`);
/// - arguments only, a bool vector of 65 to 128 elements as Clang passes
///   it: `elems`, one element (0 or 1) per GPR while GPRs are left, the
///   rest in 8-byte slots of the outgoing area.
pub const Class = union(enum) { none, int, int_pair, sse, agg: [2]Eb, x87, memory, xwords: u8, qwords3: Eb, elems: u8 };

/// The class of an argument, or of a result, of type `ty` on a CPU without
/// AVX. The LLVM emitter asks it only about vectors of up to 16 bytes.
pub fn classify(ip: *const InternPool, ty: Index, is_ret: bool) Class {
    if (!Type.hasRuntimeBits(ip, ty)) return .none;
    switch (Type.class(ip, ty)) {
        .float => return if (Type.floatBits(ip, ty) == 80) .x87 else .sse,
        .vector => return vectorClass(ip, ty, is_ret),
        .@"struct", .@"union", .array, .tuple => {},
        else => {
            if (fitsRegister(ip, ty)) return .int;
            if (Type.isInt(ip, ty) and Type.abiSize(ip, ty) == 16) return .int_pair;
            return .memory;
        },
    }
    // Aggregates and vectors: each eightbyte gets the class of the fields
    // in it (psABI 3.2.3), as upstream's `classifySystemV`. bs's target
    // has no AVX, so anything over two eightbytes is in memory.
    const size = Type.abiSize(ip, ty);
    if (size > 16) return .memory;
    var ebs: [2]Eb = .{ .none, .none };
    if (!classifyInto(ip, &ebs, ty, 0, true)) return .memory;
    for (ebs, 0..) |eb, i| switch (eb) {
        .memory => return .memory,
        .x87up => if (i == 0 or ebs[i - 1] != .x87) return .memory,
        else => {},
    };
    if (ebs[0] == .x87) return .x87;
    if (ebs[0] == .sse and ebs[1] == .sseup) return .sse;
    // SSEUP not preceded by SSE is SSE.
    if (ebs[1] == .sseup) ebs[1] = .sse;
    if (ebs[0] == .sseup) ebs[0] = .sse;
    if (ebs[0] == .int and ebs[1] == .none and fitsRegister(ip, ty)) return .int;
    // Clang hands LLVM an `i128`, not two eightbytes.
    if (ebs[0] == .int and ebs[1] == .int) if (scalarAt(ip, ty, 0)) |scalar| {
        if (Type.class(ip, scalar) != .float and Type.abiSize(ip, scalar) == 16) return .int_pair;
    };
    return .{ .agg = ebs };
}

/// The bytes of integer word `offset` of aggregate or vector `ty` that Clang
/// hands LLVM: those of its first field if the rest is padding. The
/// preserve_none convention has other registers for 4 bytes than for 8.
pub fn intWordBytes(ip: *const InternPool, ty: Index, offset: u64) u64 {
    if (scalarAt(ip, ty, offset)) |scalar| if (Type.class(ip, scalar) != .float and Type.class(ip, scalar) != .vector) {
        const size = Type.abiSize(ip, scalar);
        if (size >= 8 or !hasData(ip, ty, offset + size, offset + 8)) return @min(8, size);
    };
    return @min(8, Type.abiSize(ip, ty) - offset);
}

/// The scalar at `offset` of `ty` in the type LLVM gets from Clang, which has
/// one member of a union: the most aligned one, then the largest.
fn scalarAt(ip: *const InternPool, ty: Index, offset: u64) ?Index {
    if (offset >= Type.abiSize(ip, ty)) return null;
    if (!Type.isPacked(ip, ty)) switch (Type.class(ip, ty)) {
        .@"struct", .tuple => {
            for (0..Type.fieldCount(ip, ty)) |i| {
                const field = Type.fieldType(ip, ty, i);
                const at = Type.fieldOffset(ip, ty, i);
                if (offset >= at and offset - at < Type.abiSize(ip, field)) return scalarAt(ip, field, offset - at);
            }
            return null;
        },
        .@"union" => {
            var member = Type.fieldType(ip, ty, 0);
            for (1..Type.fieldCount(ip, ty)) |i| {
                const field = Type.fieldType(ip, ty, i);
                const order = std.math.order(scalarAlignment(ip, field), scalarAlignment(ip, member));
                if (order == .gt or order == .eq and Type.abiSize(ip, field) > Type.abiSize(ip, member)) member = field;
            }
            return scalarAt(ip, member, offset);
        },
        .array => {
            const child = Type.childType(ip, ty);
            return scalarAt(ip, child, offset % Type.abiSize(ip, child));
        },
        else => {},
    };
    return if (offset == 0) ty else null;
}

/// The alignment of the most aligned scalar in `ty`, whatever its fields ask.
fn scalarAlignment(ip: *const InternPool, ty: Index) u64 {
    if (!Type.hasRuntimeBits(ip, ty)) return 1;
    if (!Type.isPacked(ip, ty)) switch (Type.class(ip, ty)) {
        .@"struct", .tuple, .@"union" => {
            var most: u64 = 1;
            for (0..Type.fieldCount(ip, ty)) |i| most = @max(most, scalarAlignment(ip, Type.fieldType(ip, ty, i)));
            return most;
        },
        .array => return scalarAlignment(ip, Type.childType(ip, ty)),
        else => {},
    };
    return Type.abiAlignment(ip, ty);
}

/// Whether bytes `from..to` of `ty` hold more than padding.
fn hasData(ip: *const InternPool, ty: Index, from: u64, to: u64) bool {
    if (from >= Type.abiSize(ip, ty) or to == 0) return false;
    if (!Type.isPacked(ip, ty)) switch (Type.class(ip, ty)) {
        .@"struct", .tuple, .@"union" => {
            for (0..Type.fieldCount(ip, ty)) |i| {
                const at = Type.fieldOffset(ip, ty, i);
                if (hasData(ip, Type.fieldType(ip, ty, i), from -| at, to -| at)) return true;
            }
            return false;
        },
        .array => {
            const child = Type.childType(ip, ty);
            const size = Type.abiSize(ip, child);
            for (0..Type.abiSize(ip, ty) / size) |i| if (hasData(ip, child, from -| size * i, to -| size * i)) return true;
            return false;
        },
        else => {},
    };
    return true;
}

/// A vector's class, as upstream's `classifySystemV` (which follows
/// Clang) on a CPU without AVX: by the bytes of its elements, not its
/// 16-byte aligned size.
fn vectorClass(ip: *const InternPool, ty: Index, is_ret: bool) Class {
    const v = ip.keyPayload(.vector_type, ty);
    const one_int: Class = if (fitsRegister(ip, ty)) .int else .{ .agg = .{ .int, .none } };
    if (v.child == .bool_type) {
        if (v.len <= 32) return one_int;
        if (v.len <= 64) return .{ .agg = .{ .sse, .none } };
        if (v.len <= 128 and !is_ret) return .{ .elems = @intCast(v.len) };
        return .memory;
    }
    const float = Type.class(ip, v.child) == .float;
    if (float and Type.floatBits(ip, v.child) == 80) return if (v.len == 1) .x87 else .memory;
    const bytes = Type.abiSize(ip, v.child) * v.len;
    if (bytes <= 4) return one_int;
    // GCC passes <1 x double> in memory.
    if (bytes == 8 and v.len == 1 and float and !is_ret) return .memory;
    if (bytes <= 8) return .{ .agg = .{ .sse, .none } };
    if (bytes <= 16) return .sse;
    // LLVM returns integers of 128 bits in general registers, and those of
    // two do not fit.
    if (is_ret and (float or Type.abiSize(ip, v.child) != 16)) {
        if (bytes == 24 and v.len == 3) return .{ .qwords3 = if (float) .sse else .int };
        // LLVM returns no more than two f128.
        if (bytes == 32 or bytes == 64 and !isF128Vector(ip, ty)) return .{ .xwords = @intCast(bytes / 16) };
    }
    return .memory;
}

pub fn isX87(ip: *const InternPool, ty: Index) bool {
    return Type.class(ip, ty) == .float and Type.floatBits(ip, ty) == 80;
}

/// Whether `ty` is a vector of f128.
pub fn isF128Vector(ip: *const InternPool, ty: Index) bool {
    const v = ip.keyAs(.vector_type, ty) orelse return false;
    return Type.class(ip, v.child) == .float and Type.floatBits(ip, v.child) == 128;
}

/// Whether vector `ty` has over 16 bytes, as elements or as one bit each.
pub fn isWideVector(ip: *const InternPool, ty: Index) bool {
    if (Type.class(ip, ty) != .vector) return false;
    const v = ip.keyPayload(.vector_type, ty);
    return if (v.child == .bool_type) v.len > 128 else Type.abiSize(ip, v.child) * v.len > 16;
}

/// Whether the C convention passes wide vector `ty` in the YMM or ZMM
/// registers of `cpu` rather than in memory, as Clang does. It counts a
/// vector of bools so too, and leaves to LLVM where its elements go.
pub fn inWideRegister(ip: *const InternPool, cpu: *const std.Target.Cpu, ty: Index) bool {
    const register: u64 = if (cpu.has(.x86, .avx512f)) 64 else if (cpu.has(.x86, .avx)) 32 else return false;
    const v = ip.keyPayload(.vector_type, ty);
    if (v.child == .bool_type) return v.len <= 8 * register;
    if (Type.class(ip, v.child) == .float and Type.floatBits(ip, v.child) == 80) return false;
    const size = Type.abiSize(ip, v.child);
    // Those of 128-bit integers are in memory, as GCC has them; upstream's
    // are not.
    if (size == 16 and Type.isInt(ip, v.child)) return false;
    return size * v.len <= register;
}

/// Whether Clang passes aggregate `ty`, of over 16 bytes, in one YMM or ZMM
/// register of `cpu`: a union with an f128 whose larger members are arrays,
/// which its classification of the eightbytes leaves out.
pub fn isWideUnion(ip: *const InternPool, cpu: *const std.Target.Cpu, ty: Index) bool {
    const register: u64 = if (cpu.has(.x86, .avx512f)) 64 else if (cpu.has(.x86, .avx)) 32 else return false;
    switch (Type.class(ip, ty)) {
        .@"struct", .@"union", .tuple => {},
        else => return false,
    }
    const size = Type.abiSize(ip, ty);
    if (size <= 16 or size > register) return false;
    var ebs: [2]Eb = .{ .none, .none };
    return classifyWide(ip, &ebs, ty) and ebs[0] == .sse and ebs[1] == .sseup;
}

/// `classifyInto` for `ty` at the start of a value of over 16 bytes.
fn classifyWide(ip: *const InternPool, ebs: *[2]Eb, ty: Index) bool {
    if (Type.abiSize(ip, ty) <= 16) return classifyInto(ip, ebs, ty, 0, false);
    switch (Type.class(ip, ty)) {
        .@"struct", .@"union", .tuple => |class| {
            for (0..Type.fieldCount(ip, ty)) |i| {
                const field = Type.fieldType(ip, ty, i);
                if (class != .@"union" and Type.abiSize(ip, field) != Type.abiSize(ip, ty)) return false;
                if (!classifyWide(ip, ebs, field)) return false;
            }
            return true;
        },
        .array => {
            const child = Type.childType(ip, ty);
            return Type.abiSize(ip, child) != Type.abiSize(ip, ty) or classifyWide(ip, ebs, child);
        },
        else => return false,
    }
}

/// Why bs cannot pass or return vector `ty` as Clang does, or null.
/// `variadic`: an argument without a parameter.
pub fn unsupportedVector(ip: *const InternPool, ty: Index, variadic: bool) ?[]const u8 {
    if (Type.class(ip, ty) != .vector) return null;
    const v = ip.keyPayload(.vector_type, ty);
    const float_bits: u16 = if (Type.class(ip, v.child) == .float) Type.floatBits(ip, v.child) else 0;
    // In C, an array of 10-byte elements.
    if (float_bits == 80 and v.len > 1) return "of f80";
    if (v.child == .bool_type and v.len > 64) {
        // Clang's `sizeof` is a power of two, and its arrays and stack
        // arguments have fewer bytes.
        const bytes = std.mem.alignForward(u64, (v.len + 7) / 8, 16);
        if (!std.math.isPowerOfTwo(bytes)) return "of this many bools";
    }
    // Clang's `va_arg` reads them from where its calls do not put them.
    if (variadic and (v.child == .bool_type and v.len > 64 or float_bits == 80 or float_bits == 128 and v.len > 1)) return "as a variadic argument";
    return null;
}

/// Why bs's own backend cannot pass or return vector `ty` as Clang does in
/// the Windows convention, or null. Clang leaves these to LLVM, which has a
/// bool in each lane of an XMM register, and 16 bytes in each position.
pub fn unsupportedWinVector(ip: *const InternPool, ty: Index, variadic: bool) ?[]const u8 {
    if (Type.class(ip, ty) != .vector) return null;
    const v = ip.keyPayload(.vector_type, ty);
    // Clang's `va_arg` reads them from where its calls do not put them.
    if (variadic) return "as a variadic argument";
    if (v.child == .bool_type and v.len > 1) return "of bools in the Windows calling convention";
    if (v.len > 1 and Type.abiSize(ip, v.child) * v.len > 16) return "of over 16 bytes in the Windows calling convention";
    // LLVM passes the elements of these one by one.
    if (!std.math.isPowerOfTwo(v.len) and Type.abiSize(ip, v.child) != 4) return "of this many elements in the Windows calling convention";
    return null;
}

/// The bytes and alignment of a `ty` in the argument area. Zig gives a
/// vector its own; C has it as large, and as aligned, as its elements
/// rounded up to a power of two.
pub fn stackLayout(ip: *const InternPool, ty: Index) struct { size: u32, alignment: u32 } {
    const v = ip.keyAs(.vector_type, ty) orelse return .{ .size = @intCast(Type.abiSize(ip, ty)), .alignment = @intCast(@max(8, Type.abiAlignment(ip, ty))) };
    const bytes = if (v.child == .bool_type) (v.len + 7) / 8 else Type.abiSize(ip, v.child) * v.len;
    const size: u32 = @intCast(std.math.ceilPowerOfTwoAssert(u64, bytes));
    return .{ .size = size, .alignment = @max(8, size) };
}

/// The registers Clang counts as left when it decides how to hand LLVM an
/// argument. LLVM then assigns the registers, and may have used others: it
/// has the elements of a bool vector in general registers where Clang
/// counts one vector register, and its own pointer to a vector result.
pub const Free = struct {
    int: u8,
    sse: u8,
    /// The general registers LLVM has left with preserve_none, the first in
    /// the lowest bit: r12 to r15, the six of the C convention, r11, rax.
    none: u12,
    /// LLVM may have taken one of `none` for a pointer to a vector result.
    none_unsure: bool,

    /// Before the arguments of a function that returns `ret_ty`.
    pub fn init(ip: *const InternPool, ret_ty: Index) Free {
        const in_memory = classify(ip, ret_ty, true) == .memory;
        const pointer = in_memory and Type.class(ip, ret_ty) != .vector;
        var free: Free = .{ .int = if (pointer) 5 else 6, .sse = 8, .none = 0xfff, .none_unsure = in_memory and !pointer };
        if (pointer) free.takeNone(64);
        return free;
    }

    /// Takes the preserve_none registers of an integer of `bits`. One that
    /// LLVM extends to 32 bits goes as in the C convention.
    pub fn takeNone(free: *Free, bits: u16) void {
        for (0..if (bits > 64) 2 else 1) |_| {
            const usable = if (bits <= 16) free.none & 0b11_1111_0000 else free.none;
            free.none ^= usable & (0 -% usable);
        }
    }

    /// Whether the next argument, of type `ty` and class `class`, goes as
    /// its class says, in memory, or as one integer of its size, which
    /// Clang makes of a small one in memory once it counts no registers.
    pub fn next(free: *Free, ip: *const InternPool, ty: Index, class: Class) enum { as_class, memory, integer } {
        const is_vector = Type.class(ip, ty) == .vector;
        const aggregate = switch (Type.class(ip, ty)) {
            .@"struct", .@"union", .array, .tuple => true,
            // LLVM gets other vectors as they are.
            .vector => stackLayout(ip, ty).size <= 8 or isInt128Vector(ip, ty),
            else => false,
        };
        const int: u8, const sse: u8 = switch (class) {
            .none => return .as_class,
            .int => .{ 1, 0 },
            .int_pair => .{ 2, 0 },
            .sse => .{ 0, 1 },
            .elems => .{ 0, 1 },
            .x87 => .{ 0, @intFromBool(is_vector) },
            .agg => |ebs| .{
                @as(u8, @intFromBool(ebs[0] == .int)) + @intFromBool(ebs[1] == .int),
                @as(u8, @intFromBool(ebs[0] == .sse)) + @intFromBool(ebs[1] == .sse),
            },
            .memory, .xwords, .qwords3 => .{ 0, 0 },
        };
        if (int <= free.int and sse <= free.sse) {
            free.int -= int;
            free.sse -= sse;
            if (class != .memory) return .as_class;
        } else if (!aggregate) return .as_class;
        const layout = stackLayout(ip, ty);
        return if (free.int == 0 and layout.size <= 8 and layout.alignment == 8) .integer else .memory;
    }
};

fn isInt128Vector(ip: *const InternPool, ty: Index) bool {
    const v = ip.keyAs(.vector_type, ty) orelse return false;
    return Type.isInt(ip, v.child) and Type.abiSize(ip, v.child) == 16;
}

/// Where an eightbyte is: a register, by its number among those that pass
/// arguments, or an offset in the argument area.
pub const Place = union(enum) { none, gp: u8, sse: u8, stack: u32 };

/// Where an argument is: in registers from these on (an `agg` takes them in
/// eightbyte order), at an offset in the argument area, or an eightbyte in
/// each. An `elems` vector is in the general registers from `gp` on, and
/// what does not fit them is in the argument area.
pub const Location = union(enum) { none, regs: struct { gp: u8, sse: u8 }, stack: u32, split: [2]Place, elems: struct { gp: u8, stack: u32 } };

/// Places the arguments of a function, in order, as LLVM does what Clang
/// hands it. `gp` and `sse` are the registers used, `stack` the size of the
/// argument area.
pub const Places = struct {
    free: Free,
    gp: u8,
    sse: u8,
    stack: u32,

    pub fn init(ip: *const InternPool, ret_ty: Index) Places {
        return .{ .free = .init(ip, ret_ty), .gp = @intFromBool(classify(ip, ret_ty, true) == .memory), .sse = 0, .stack = 0 };
    }

    pub fn next(p: *Places, ip: *const InternPool, ty: Index) Location {
        const class = classify(ip, ty, false);
        if (class == .none) return .none;
        const how = p.free.next(ip, ty, class);
        // LLVM may have a register where Clang counts none.
        if (how == .integer and p.gp < 6) {
            defer p.gp += 1;
            return .{ .split = .{ .{ .gp = p.gp }, .none } };
        }
        if (how == .as_class) switch (class) {
            .none => unreachable,
            .elems => |len| {
                p.stack = std.mem.alignForward(u32, p.stack, 8);
                defer {
                    const regs = @min(len, 6 - p.gp);
                    p.gp += regs;
                    p.stack += 8 * @as(u32, len - regs);
                }
                return .{ .elems = .{ .gp = p.gp, .stack = p.stack } };
            },
            .int, .int_pair, .sse => {
                const gp: u8, const sse: u8 = switch (class) {
                    .int => .{ 1, 0 },
                    .int_pair => .{ 2, 0 },
                    else => .{ 0, 1 },
                };
                if (p.gp + gp <= 6 and p.sse + sse <= 8) {
                    defer {
                        p.gp += gp;
                        p.sse += sse;
                    }
                    return .{ .regs = .{ .gp = p.gp, .sse = p.sse } };
                }
            },
            .agg => |ebs| {
                const first = p.*;
                var places: [2]Place = .{ .none, .none };
                for (ebs, &places) |eb, *place| if (eb == .int and p.gp < 6) {
                    place.* = .{ .gp = p.gp };
                    p.gp += 1;
                } else if (eb == .sse and p.sse < 8) {
                    place.* = .{ .sse = p.sse };
                    p.sse += 1;
                } else if (eb != .none) {
                    p.stack = std.mem.alignForward(u32, p.stack, 8);
                    place.* = .{ .stack = p.stack };
                    p.stack += 8;
                };
                const low = places[0] == .stack;
                const high = places[1] == .stack;
                if (low and (high or places[1] == .none)) return .{ .stack = places[0].stack };
                if (low or high) return .{ .split = places };
                return .{ .regs = .{ .gp = first.gp, .sse = first.sse } };
            },
            .x87, .memory, .xwords, .qwords3 => {},
        };
        const layout = stackLayout(ip, ty);
        const at = std.mem.alignForward(u32, p.stack, layout.alignment);
        p.stack = at + std.mem.alignForward(u32, layout.size, 8);
        return .{ .stack = at };
    }
};

/// Merges the classes of the bytes `ty` covers at offset `off` into
/// `ebs`; false if they reach past the second eightbyte or take MEMORY, as
/// an unaligned field does.
/// `top` is whether `ty` is the value itself rather than a field of it.
fn classifyInto(ip: *const InternPool, ebs: *[2]Eb, ty: Index, off: u64, top: bool) bool {
    const size = Type.abiSize(ip, ty);
    if (size == 0) return true;
    if (off % Type.abiAlignment(ip, ty) != 0) return false;
    switch (Type.class(ip, ty)) {
        .float => return switch (Type.floatBits(ip, ty)) {
            // An f16 field puts its aggregate in memory, as upstream has it,
            // and Clang for a `__fp16`. Clang has a `_Float16` in SSE.
            16 => if (top) mergeEb(ebs, off, 2, .sse) else false,
            32, 64 => mergeEb(ebs, off, size, .sse),
            80 => mergeEb(ebs, off, 8, .x87) and mergeEb(ebs, off + 8, 8, .x87up),
            128 => mergeEb(ebs, off, 8, .sse) and mergeEb(ebs, off + 8, 8, .sseup),
            else => unreachable,
        },
        .@"struct", .@"union" => {
            // A packed container is its backing integer.
            if (Type.isPacked(ip, ty)) return mergeEb(ebs, off, size, .int);
            for (0..Type.fieldCount(ip, ty)) |i| {
                const f = Type.fieldType(ip, ty, i);
                if (Type.comptimeFieldValue(ip, ty, i) != .none) continue;
                if (!classifyInto(ip, ebs, f, off + Type.fieldOffset(ip, ty, i), false)) return false;
            }
            return true;
        },
        .tuple => {
            for (0..Type.fieldCount(ip, ty)) |i| {
                if (Type.comptimeFieldValue(ip, ty, i) != .none) continue;
                if (!classifyInto(ip, ebs, Type.fieldType(ip, ty, i), off + Type.fieldOffset(ip, ty, i), false)) return false;
            }
            return true;
        },
        .array => {
            const a = ip.keyPayload(.array_type, ty);
            const elem_size = Type.abiSize(ip, a.child);
            const n = a.len + @intFromBool(a.sentinel != .none);
            for (0..n) |i| if (!classifyInto(ip, ebs, a.child, off + i * elem_size, false)) return false;
            return true;
        },
        .vector => {
            // As upstream: bool vectors are bit masks; a vector of up to 4
            // bytes is INTEGER; else SSE, SSEUP for its second eightbyte.
            const v = ip.keyPayload(.vector_type, ty);
            if (v.child == .bool_type) return if (v.len <= 32) mergeEb(ebs, off, 4, .int) else if (v.len <= 64) mergeEb(ebs, off, 8, .sse) else false;
            if (Type.class(ip, v.child) == .float and Type.floatBits(ip, v.child) == 80) return false;
            const bytes = Type.abiSize(ip, v.child) * v.len;
            if (bytes <= 4) return mergeEb(ebs, off, size, .int);
            if (bytes <= 8) return mergeEb(ebs, off, 8, .sse);
            return mergeEb(ebs, off, 8, .sse) and mergeEb(ebs, off + 8, 8, .sseup);
        },
        .optional => {
            if (!Type.optionalReprIsPayload(ip, Type.childType(ip, ty))) return false;
            return mergeEb(ebs, off, size, .int);
        },
        else => return mergeEb(ebs, off, size, .int),
    }
}

/// Merges class `c` into the eightbytes that bytes `off..off + size`
/// touch, as the psABI's merge: equal classes stay, NO_CLASS yields,
/// MEMORY wins, then INTEGER, then X87 classes (MEMORY), else SSE.
fn mergeEb(ebs: *[2]Eb, off: u64, size: u64, c: Eb) bool {
    if (off + size > 16) return false;
    var i = off / 8;
    while (i * 8 < off + size) : (i += 1) {
        const cur = ebs[i];
        ebs[i] = if (cur == c or c == .none) cur else if (cur == .none) c else if (cur == .memory or c == .memory) .memory else if (cur == .int or c == .int) .int else if (cur == .x87 or cur == .x87up or c == .x87 or c == .x87up) .memory else .sse;
    }
    return true;
}

fn fitsRegister(ip: *const InternPool, ty: Index) bool {
    return switch (Type.abiSize(ip, ty)) {
        1, 2, 4, 8 => true,
        else => false,
    };
}
