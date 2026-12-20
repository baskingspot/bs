//! Explain rejected conversions. An absent explanation never grants a conversion.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Peer = @import("Peers.zig").Peer;

const Conversion = @This();

pub const Type = struct {
    ptr: Peer,
    elem: []const u8,
    natural: usize,

    fn alignment(t: Type) usize {
        return if (t.ptr.alignment) |a| a.toByteUnits() else t.natural;
    }

    fn child(t: Type, arena: Allocator) ![]const u8 {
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
        return arena.print("{s}{s}{s}{s}{s}{s}{s}", .{ if (p.optional) "?" else "", prefix, align_text, if (p.allow_zero and p.kind != .c) "allowzero " else "", if (p.writable) "" else "const ", if (p.is_volatile) "volatile " else "", try t.child(arena) });
    }
};

from: Type,
to: Type,

pub const Cast = struct { alignment: bool = false, constant: bool = false, volatile_: bool = false };
pub const Issue = enum { alignment, constant, volatile_, zero, child, sentinel };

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
    if (dst.writable and !src.writable) return .constant;
    if (src.is_volatile and !dst.is_volatile) return .volatile_;
    if (src.allow_zero and !dst.allow_zero and dst.kind != .c) return .zero;
    if (!std.mem.eql(u8, c.from.elem, c.to.elem)) return .child;
    if (dst.kind == .array and (if (src.kind == .single) dst.len != 1 else src.kind == .array and src.len != dst.len)) return .child;
    if (dst.sentinel != null and dst.sentinel != src.sentinel) return .sentinel;
    return if (stronger) .alignment else null;
}

pub const Message = struct {
    text: []const u8,
    note: []const u8,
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
        .zero, .child, .sentinel => unreachable,
    };
    return .{
        .text = try arena.print("expected type '{s}', found '{s}'", .{ dst, src }),
        .note = switch (problem) {
            .constant => "cast discards const qualifier",
            .volatile_ => "cast discards volatile qualifier",
            .zero => try arena.print("'{s}' could have null values which are illegal in type '{s}'", .{ src, dst }),
            .alignment => try arena.print("pointer alignment '{d}' cannot cast into pointer alignment '{d}'", .{ c.from.alignment(), c.to.alignment() }),
            .child => try arena.print("pointer type child '{s}' cannot cast into pointer type child '{s}'", .{ try c.from.child(arena), try c.to.child(arena) }),
            .sentinel => if (c.from.ptr.sentinel) |n|
                try arena.print("pointer sentinel '{d}' cannot cast into pointer sentinel '{d}'", .{ n, c.to.ptr.sentinel.? })
            else
                try arena.print("destination pointer requires '{d}' sentinel", .{c.to.ptr.sentinel.?}),
        },
    };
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
}
