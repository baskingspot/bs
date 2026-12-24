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
/// - `int_pair`: a 16-byte integer, in two GPRs;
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
    return .{ .agg = ebs };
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
    if (is_ret) {
        if (bytes == 24 and v.len == 3) return .{ .qwords3 = if (float) .sse else .int };
        if (bytes == 32 or bytes == 64) return .{ .xwords = @intCast(bytes / 16) };
    }
    return .memory;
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

/// Merges the classes of the bytes `ty` covers at offset `off` into
/// `ebs`; false if they reach past the second eightbyte or take MEMORY.
/// `top` is whether `ty` is the value itself rather than a field of it.
fn classifyInto(ip: *const InternPool, ebs: *[2]Eb, ty: Index, off: u64, top: bool) bool {
    const size = Type.abiSize(ip, ty);
    if (size == 0) return true;
    switch (Type.class(ip, ty)) {
        .float => return switch (Type.floatBits(ip, ty)) {
            // As upstream: an f16 field puts its aggregate in memory.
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
