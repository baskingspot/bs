//! Explain an already rejected conversion. Sema supplies slot compatibility
//! because representation-preserving casts need not have identical names.

const std = @import("std");

const Function = @import("names").Function;

pub fn alignmentNote(arena: std.mem.Allocator, actual: usize, wanted: usize) !?[]const u8 {
    if (actual >= wanted) return null;
    const message = try arena.print("pointer alignment '{d}' cannot cast into pointer alignment '{d}'", .{ actual, wanted });
    return message;
}

pub const Comparison = struct {
    wanted: Function,
    actual: Function,
    wanted_generic: bool = false,
    actual_generic: bool = false,
    result_ok: bool = true,
    bad_param: ?usize = null,

    fn convention(f: Function) []const u8 {
        const cc = f.convention orelse return "auto";
        return if (std.mem.eql(u8, cc, "c")) "x86_64_sysv" else cc;
    }

    pub fn note(c: Comparison, arena: std.mem.Allocator) !?[]const u8 {
        const a = c.actual;
        const w = c.wanted;
        if (a.variadic != w.variadic) return if (w.variadic)
            "non-variadic function cannot cast into a variadic function"
        else
            "variadic function cannot cast into a non-variadic function";
        // The caller guarantees the destination alignment. An x86_64 Linux
        // function without an explicit requirement assumes 16 bytes.
        if (!std.mem.eql(u8, convention(a), convention(w)) or (a.incoming_stack_alignment orelse 16) > (w.incoming_stack_alignment orelse 16)) {
            const message = try arena.print("calling convention '{s}' cannot cast into calling convention '{s}'", .{ convention(a), convention(w) });
            return message;
        }
        if (c.wanted_generic != c.actual_generic) return if (c.wanted_generic)
            "non-generic function cannot cast into a generic function"
        else
            "generic function cannot cast into a non-generic function";
        if (!c.result_ok) {
            const message = try arena.print("return type '{s}' cannot cast into return type '{s}'", .{ a.result, w.result });
            return message;
        }
        if (a.params.len != w.params.len) {
            const message = try arena.print("function with {d} parameters cannot cast into a function with {d} parameters", .{ a.params.len, w.params.len });
            return message;
        }
        for (a.params, w.params, 0..) |src, dst, i| {
            if (src.is_noalias != dst.is_noalias) return if (dst.is_noalias)
                try arena.print("regular parameter {d} cannot cast into a noalias parameter", .{i})
            else
                try arena.print("noalias parameter {d} cannot cast into a regular parameter", .{i});
        }
        for (a.params, w.params, 0..) |src, dst, i| {
            if (src.is_comptime != dst.is_comptime) return if (dst.is_comptime)
                try arena.print("non-comptime parameter {d} cannot cast into a comptime parameter", .{i})
            else
                try arena.print("comptime parameter {d} cannot cast into a non-comptime parameter", .{i});
            if (c.bad_param == i) {
                const message = try arena.print("parameter {d} '{s}' cannot cast into '{s}'", .{ i, src.ty, dst.ty });
                return message;
            }
        }
        return null;
    }
};

test "stack requirements may weaken but never exceed the caller guarantee" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const c: Function = .{ .params = &.{}, .result = "void", .variadic = false, .convention = "c" };
    var cmp: Comparison = .{ .wanted = c, .actual = c };
    cmp.wanted.incoming_stack_alignment = 32;
    try std.testing.expect(try cmp.note(arena.allocator()) == null);
    cmp.actual.incoming_stack_alignment = 32;
    try std.testing.expect(try cmp.note(arena.allocator()) == null);
    cmp.wanted = c;
    try std.testing.expect(try cmp.note(arena.allocator()) != null);
}

test "check the return before arity and all noalias bits before parameter types" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const p: Function.Param = .{ .ty = "*u8", .is_comptime = false, .is_noalias = false };
    var c: Comparison = .{
        .wanted = .{ .params = &.{}, .result = "void", .variadic = false, .convention = null },
        .actual = .{ .params = &.{ p, p }, .result = "u8", .variadic = false, .convention = null },
        .result_ok = false,
    };
    try std.testing.expectEqualStrings("return type 'u8' cannot cast into return type 'void'", (try c.note(arena.allocator())).?);
    c.wanted.params = &.{ .{ .ty = "bool", .is_comptime = false, .is_noalias = false }, .{ .ty = "*u8", .is_comptime = false, .is_noalias = true } };
    c.wanted.result = "u8";
    c.result_ok = true;
    c.bad_param = 0;
    try std.testing.expectEqualStrings("regular parameter 1 cannot cast into a noalias parameter", (try c.note(arena.allocator())).?);
}
