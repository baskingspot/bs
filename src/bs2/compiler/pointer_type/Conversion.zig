//! Explain rejected conversions. An absent explanation never grants a conversion.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Kind = @import("Peers.zig").Kind;
const Peer = @import("Peers.zig").Peer;

const Conversion = @This();

pub const Type = struct {
    ptr: Peer,
    elem: []const u8,
    natural: usize,
    space: enum { generic, fs, gs } = .generic,
    child_allows_zero: ?bool = null,

    fn alignment(t: Type) usize {
        return if (t.ptr.alignment) |a| a.toByteUnits() else t.natural;
    }

    pub fn child(t: Type, arena: Allocator) ![]const u8 {
        if (t.ptr.kind != .array) return t.elem;
        return arena.print("[{d}{s}]{s}", .{ t.ptr.len.?, try t.sentinel(arena), t.elem });
    }

    fn sentinel(t: Type, arena: Allocator) ![]const u8 {
        return if (t.ptr.sentinel) |n| try arena.print(":{d}", .{n}) else "";
    }

    pub fn addressError(t: Type, arena: Allocator, zero: bool) ![]const u8 {
        return arena.print("pointer type '{s}' {s}", .{ try t.name(arena), if (zero) "does not allow address zero" else "requires aligned address" });
    }

    pub fn name(t: Type, arena: Allocator) ![]const u8 {
        const p = t.ptr;
        const prefix: []const u8 = switch (p.kind) {
            .array, .single => "*",
            .many, .slice => try arena.print("[{s}{s}]", .{ if (p.kind == .many) "*" else "", try t.sentinel(arena) }),
            .c => "[*c]",
        };
        const align_text = if (t.alignment() == t.natural) "" else try arena.print("align({d}) ", .{t.alignment()});
        const space = if (t.space == .generic) "" else try arena.print("addrspace(.{t}) ", .{t.space});
        return arena.print("{s}{s}{s}{s}{s}{s}{s}{s}", .{ if (p.optional) "?" else "", prefix, align_text, if (p.allow_zero and p.kind != .c) "allowzero " else "", space, if (p.writable) "" else "const ", if (p.is_volatile) "volatile " else "", try t.child(arena) });
    }
};

from: Type,
to: Type,

pub const Cast = struct { alignment: bool = false, constant: bool = false, volatile_: bool = false };
pub const Issue = enum { alignment, constant, volatile_, zero, space, child, length, sentinel, unbounded };

pub fn issue(c: Conversion, cast: ?Cast) ?Issue {
    const src = c.from.ptr;
    const dst = c.to.ptr;
    const stronger = c.from.alignment() < c.to.alignment();
    if (cast) |flags| {
        if (stronger and !flags.alignment) return .alignment;
        if (dst.writable and !src.writable and !flags.constant) return .constant;
        if (src.is_volatile and !dst.is_volatile and !flags.volatile_) return .volatile_;
        // @ptrCast checks the address instead of requiring a nonzero type.
        return null;
    }
    // With no storage to mutate, a missing endpoint is the failure, not
    // constness. An ordinary slice also hides an existing endpoint.
    const empty = src.kind == .array and src.len == 0 and switch (dst.kind) {
        .slice => src.sentinel == null or dst.sentinel == null,
        .many, .c => src.sentinel == null,
        .array, .single => false,
    };
    if (dst.writable and !src.writable and !empty) return .constant;
    if (src.is_volatile and !dst.is_volatile) return .volatile_;
    if (c.from.space != c.to.space) return .space;
    if (src.allow_zero and !dst.allow_zero and dst.kind != .c) return .zero;
    if (dst.kind == .array and src.kind == .array and src.len != dst.len) return .length;
    if (!std.mem.eql(u8, c.from.elem, c.to.elem)) {
        // A checked C-to-Zig conversion can remove null only when the
        // children agree. Otherwise Zig reports the in-memory mismatch.
        if (src.kind == .c and dst.kind != .c and !dst.allow_zero and !dst.optional) return .zero;
        return .child;
    }
    if (dst.kind == .array and src.kind == .single and dst.len != 1) return .child;
    if (dst.sentinel != null and dst.sentinel != src.sentinel) return .sentinel;
    if (stronger and !empty) return .alignment;
    if (dst.kind == .slice and src.kind != .slice and src.kind != .array) return .unbounded;
    return null;
}

pub const Message = struct {
    text: []const u8,
    note: ?[]const u8 = null,
    operand_note: ?[]const u8 = null,
    hint: ?[]const u8 = null,
};

pub fn explain(c: Conversion, arena: Allocator, cast: ?Cast) !?Message {
    const problem = c.issue(cast) orelse return null;
    const src = try c.from.name(arena);
    const dst = try c.to.name(arena);
    if (cast != null) return switch (problem) {
        .alignment => .{
            .text = "@ptrCast increases pointer alignment",
            .operand_note = try arena.print("'{s}' has alignment '{d}'", .{ src, c.from.alignment() }),
            .note = try arena.print("'{s}' has alignment '{d}'", .{ dst, c.to.alignment() }),
            .hint = "use @alignCast to assert pointer alignment",
        },
        .constant => .{ .text = "@ptrCast discards const qualifier", .note = "use @constCast to discard const qualifier" },
        .volatile_ => .{ .text = "@ptrCast discards volatile qualifier", .note = "use @volatileCast to discard volatile qualifier" },
        .zero, .space, .child, .length, .sentinel, .unbounded => unreachable,
    };
    const arrays = c.from.ptr.kind == .array and c.to.ptr.kind == .array;
    const decay = c.from.ptr.kind == .array and c.to.ptr.kind != .array and c.to.ptr.kind != .single;
    const detail = if (arrays) try c.arrayDetail(arena, problem) else if (problem == .child and c.to.ptr.writable and c.from.child_allows_zero == false and c.to.child_allows_zero == true)
        try arena.print("mutable '{s}' would allow illegal null values stored to type '{s}'", .{ c.to.elem, c.from.elem })
    else
        null;
    return .{
        .text = try arena.print("expected type '{s}', found '{s}'", .{ dst, src }),
        .note = switch (if (detail != null) Issue.child else problem) {
            .constant => "cast discards const qualifier",
            .volatile_ => "cast discards volatile qualifier",
            .space => try arena.print("address space '{t}' cannot cast into address space '{t}'", .{ c.from.space, c.to.space }),
            .zero => try arena.print("'{s}' could have null values which are illegal in type '{s}'", .{ src, dst }),
            .alignment => try arena.print("pointer alignment '{d}' cannot cast into pointer alignment '{d}'", .{ c.from.alignment(), c.to.alignment() }),
            .child => try arena.print("pointer type child '{s}' cannot cast into pointer type child '{s}'", .{ if (decay) c.from.elem else try c.from.child(arena), if (c.from.ptr.kind == .slice) c.to.elem else try c.to.child(arena) }),
            .length => unreachable,
            .unbounded => null,
            .sentinel => try c.sentinelNote(arena, "pointer"),
        },
        .hint = detail,
    };
}

pub fn arrayMismatch(c: Conversion, arena: Allocator) !?Message {
    const problem = c.issue(null) orelse return null;
    const detail = try c.arrayDetail(arena, problem);
    if (detail == null and problem != .child) return null;
    return .{
        .text = try arena.print("expected type '{s}', found '{s}'", .{ try c.to.child(arena), try c.from.child(arena) }),
        .note = detail,
    };
}

fn arrayDetail(c: Conversion, arena: Allocator, problem: Issue) !?[]const u8 {
    return switch (problem) {
        .length => try arena.print("array of length {d} cannot cast into an array of length {d}", .{ c.from.ptr.len.?, c.to.ptr.len.? }),
        .sentinel => try c.sentinelNote(arena, "array"),
        else => null,
    };
}

fn sentinelNote(c: Conversion, arena: Allocator, kind: []const u8) ![]const u8 {
    if (c.from.ptr.sentinel) |n| return arena.print("{s} sentinel '{d}' cannot cast into {s} sentinel '{d}'", .{ kind, n, kind, c.to.ptr.sentinel.? });
    return arena.print("destination {s} requires '{d}' sentinel", .{ kind, c.to.ptr.sentinel.? });
}

pub const Erasure = enum { double, slice, optional };

pub fn implicitErasure(kind: Kind, pointer_element: bool) ?Erasure {
    if (kind != .array and pointer_element) return .double;
    return if (kind == .slice) .slice else null;
}

pub fn erasure(c: Conversion) ?Erasure {
    if (c.from.ptr.optional and !c.to.ptr.optional) return .optional;
    return implicitErasure(c.from.ptr.kind, c.from.child_allows_zero != null);
}

pub fn explainErasure(c: Conversion, arena: Allocator) !?Message {
    const problem = c.erasure() orelse return null;
    const src = try c.from.name(arena);
    const dst = try c.to.name(arena);
    return .{
        .text = try arena.print("expected type '{s}', found '{s}'", .{ dst, src }),
        .note = if (problem == .optional) "cannot convert optional to payload type" else try arena.print("cannot implicitly cast {s} '{s}' to anyopaque pointer '{s}'", .{ if (problem == .slice) "slice" else "double pointer", src, dst }),
        .hint = switch (problem) {
            .slice => "consider using '.ptr'",
            .optional => "consider using '.?', 'orelse', or 'if'",
            .double => null,
        },
    };
}

pub const Stored = enum { representation, nullable, sentinel, child, constant, volatile_, alignment };

// For pointers of the same shape and child type, a read may weaken the
// guarantees. A writable slot must also allow the reverse conversion.
pub fn storedQualifier(c: Conversion, writable: bool) ?Stored {
    const src = c.from.ptr;
    const dst = c.to.ptr;
    if (src.writable != dst.writable and (writable or dst.writable)) return .constant;
    if (src.is_volatile != dst.is_volatile and (writable or src.is_volatile)) return .volatile_;
    const src_zero = src.optional or src.allow_zero or src.kind == .c;
    const dst_zero = dst.optional or dst.allow_zero or dst.kind == .c;
    if (src_zero != dst_zero and (writable or src_zero)) return .nullable;
    if (c.from.alignment() != c.to.alignment() and (writable or c.from.alignment() < c.to.alignment())) return .alignment;
    return null;
}

pub fn stored(c: Conversion, writable: bool) ?Stored {
    const src = c.from.ptr;
    const dst = c.to.ptr;
    if ((src.kind == .slice) != (dst.kind == .slice)) return .representation;
    if (src.kind != dst.kind) {
        if (writable and dst.optional and !src.optional and !src.allow_zero and src.kind != .c) return .nullable;
        return null;
    }
    if (writable and src.kind == .array and src.len == dst.len and src.sentinel != null and dst.sentinel == null) return .sentinel;
    if (c.issue(null) == .child) return .child;
    return c.storedQualifier(writable);
}

pub fn qualifierNote(c: Conversion, arena: Allocator, reason: Stored) !?[]const u8 {
    // The enclosing pointer already explains a write of a possible null.
    if (reason == .nullable and !c.from.ptr.optional and !c.from.ptr.allow_zero and c.from.ptr.kind != .c) return null;
    return switch (reason) {
        .alignment => try arena.print("pointer alignment '{d}' cannot cast into pointer alignment '{d}'", .{ c.from.alignment(), c.to.alignment() }),
        .constant, .volatile_ => if (reason == .constant and !c.from.ptr.writable)
            "cast discards const qualifier"
        else if (reason == .volatile_ and c.from.ptr.is_volatile)
            "cast discards volatile qualifier"
        else
            try arena.print("mutable '{s}' would allow illegal {s} pointers stored to type '{s}'", .{ try c.to.name(arena), if (reason == .constant) "const" else "volatile", try c.from.name(arena) }),
        .nullable => try arena.print("'{s}' could have null values which are illegal in type '{s}'", .{ try c.from.name(arena), try c.to.name(arena) }),
        .representation, .sentinel, .child => unreachable,
    };
}

test "stored qualifiers permit weakening on reads only" {
    const base: Type = .{ .elem = "u32", .natural = 4, .ptr = .{ .kind = .single, .writable = true } };
    for ([_]Stored{ .constant, .volatile_, .nullable, .alignment }) |reason| {
        var weak = base;
        switch (reason) {
            .constant => weak.ptr.writable = false,
            .volatile_ => weak.ptr.is_volatile = true,
            .nullable => weak.ptr.allow_zero = true,
            .alignment => weak.ptr.alignment = .@"2",
            else => unreachable,
        }
        const forward: Conversion = .{ .from = base, .to = weak };
        const reverse: Conversion = .{ .from = weak, .to = base };
        const same: Conversion = .{ .from = weak, .to = weak };
        try std.testing.expectEqual(null, forward.stored(false));
        try std.testing.expectEqual(reason, forward.stored(true).?);
        try std.testing.expectEqual(reason, reverse.stored(false).?);
        try std.testing.expectEqual(reason, reverse.stored(true).?);
        try std.testing.expectEqual(null, same.stored(true));
    }
}

test "erasure checks the immediate child, stored pointers preserve writable invariants" {
    var c: Conversion = .{
        .from = .{ .elem = "u8", .natural = 1, .ptr = .{ .kind = .many, .writable = true } },
        .to = .{ .elem = "anyopaque", .natural = 1, .ptr = .{ .kind = .single, .writable = true } },
    };
    try std.testing.expectEqual(null, c.erasure());
    c.from.ptr.kind = .slice;
    try std.testing.expectEqual(Erasure.slice, c.erasure().?);
    c.from.child_allows_zero = true;
    try std.testing.expectEqual(Erasure.double, c.erasure().?);
    c.from.ptr.kind = .array;
    try std.testing.expectEqual(null, c.erasure());
    c.from.ptr.sentinel = 42;
    c.from.ptr.len = 1;
    c.to = c.from;
    c.to.ptr.sentinel = null;
    try std.testing.expectEqual(null, c.stored(false));
    try std.testing.expectEqual(Stored.sentinel, c.stored(true).?);
    c.to = c.from;
    c.to.ptr.optional = true;
    try std.testing.expectEqual(null, c.stored(false));
    try std.testing.expectEqual(Stored.nullable, c.stored(true).?);
}

test "implicit and explicit pointer conversions blame different qualifiers first" {
    const expect = std.testing.expectEqual;
    var c: Conversion = .{
        .from = .{ .elem = "u32", .natural = 4, .ptr = .{ .kind = .single, .writable = false, .alignment = .@"1", .allow_zero = true } },
        .to = .{ .elem = "u32", .natural = 4, .ptr = .{ .kind = .single, .writable = true } },
    };
    try expect(Issue.constant, c.issue(null).?);
    try expect(Issue.alignment, c.issue(.{}).?);
    try expect(Issue.constant, c.issue(.{ .alignment = true }).?);
    try expect(null, c.issue(.{ .alignment = true, .constant = true }));
    c.to.ptr.writable = false;
    try expect(Issue.zero, c.issue(null).?);
    c.to.ptr.allow_zero = true;
    try expect(Issue.alignment, c.issue(null).?);
    c.to.ptr.alignment = .@"1";
    try expect(null, c.issue(null));
    c.from.ptr.is_volatile = true;
    try expect(Issue.volatile_, c.issue(null).?);
    try expect(null, c.issue(.{ .volatile_ = true }));
    c.from.space = .fs;
    try expect(Issue.volatile_, c.issue(null).?);
    c.to.ptr.is_volatile = true;
    c.to.ptr.allow_zero = false;
    try expect(Issue.space, c.issue(null).?);
    c.to.space = .fs;
    try expect(Issue.zero, c.issue(null).?);
    c.from.ptr.allow_zero = false;
    try expect(null, c.issue(null));
}

test "only slices and pointers to arrays supply an implicit slice bound" {
    const dst: Type = .{ .elem = "u16", .natural = 2, .ptr = .{ .kind = .slice, .writable = false } };
    for (std.enums.values(Kind)) |kind| {
        var c: Conversion = .{ .from = dst, .to = dst };
        c.from.ptr.kind = kind;
        if (kind == .array) c.from.ptr.len = 3;
        const bounded = kind == .slice or kind == .array;
        try std.testing.expectEqual(bounded, c.issue(null) == null);
        c.to.ptr.writable = true;
        try std.testing.expectEqual(Issue.constant, c.issue(null).?);
    }
}

test "array conversions distinguish the stored endpoint from an empty view" {
    const expect = std.testing.expectEqual;
    var c: Conversion = .{
        .from = .{ .elem = "u8", .natural = 1, .ptr = .{ .kind = .array, .len = 0, .writable = false, .sentinel = 7 } },
        .to = .{ .elem = "u8", .natural = 1, .ptr = .{ .kind = .slice, .writable = true } },
    };
    try expect(null, c.issue(null));
    c.to.ptr.kind = .many;
    try expect(Issue.constant, c.issue(null).?);
    c.from.ptr.sentinel = null;
    try expect(null, c.issue(null));
    c.to.ptr.sentinel = 0;
    try expect(Issue.sentinel, c.issue(null).?);
    c.from.ptr.len = 2;
    c.to.ptr = .{ .kind = .array, .len = 1, .sentinel = 7, .writable = true };
    try expect(Issue.constant, c.issue(null).?);
    c.to.ptr.writable = false;
    try expect(Issue.length, c.issue(null).?);
    c.to.ptr.len = 2;
    try expect(Issue.sentinel, c.issue(null).?);
    c.from.ptr.sentinel = 7;
    try expect(null, c.issue(null));
    c.to.ptr.sentinel = null;
    try expect(null, c.issue(null));
}
