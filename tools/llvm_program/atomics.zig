const std = @import("std");
const ir = @import("ir");

pub fn emit(f: ir.Function, i: usize, w: *std.Io.Writer) !void {
    const v = f.values[i];
    const bits = @backingInt(v.width);
    const alignment = bits / 8;
    const ptr = switch (v.kind) {
        .atomic_load => |ref| ref,
        inline .atomic_store, .atomic_rmw, .cmpxchg => |a| a.ptr,
        else => unreachable,
    };
    try w.print("  %ptr{d} = inttoptr i64 %v{d} to ptr\n", .{ i, ptr });
    // IR retains only the store distinction. A non-SC store may be release.
    switch (v.kind) {
        .atomic_load => try w.print("  %v{0d} = load atomic i{1d}, ptr %ptr{0d} seq_cst, align {2d}\n", .{ i, bits, alignment }),
        .atomic_store => |a| {
            const order: []const u8 = if (a.seq_cst) "seq_cst" else "release";
            try w.print("  store atomic i{d} %v{d}, ptr %ptr{d} {s}, align {d}\n", .{ bits, a.value, i, order, alignment });
            try w.print("  %v{d} = add i{d} 0, %v{d}\n", .{ i, bits, a.value });
        },
        .atomic_rmw => |a| {
            const op: []const u8 = switch (a.op) {
                .Xchg => "xchg",
                .Add => "add",
                .Sub => "sub",
                .And => "and",
                .Nand => "nand",
                .Or => "or",
                .Xor => "xor",
                .Min => if (a.signed) "min" else "umin",
                .Max => if (a.signed) "max" else "umax",
                .FAdd, .FSub, .FMin, .FMax => return error.UnsupportedInstruction,
            };
            try w.print("  %v{0d} = atomicrmw {1s} ptr %ptr{0d}, i{2d} %v{3d} seq_cst, align {4d}\n", .{ i, op, bits, a.value, alignment });
        },
        .cmpxchg => |a| {
            // Sema infers success from old == expected, so spurious failure is invalid.
            try w.print("  %cas{0d} = cmpxchg ptr %ptr{0d}, i{1d} %v{2d}, i{1d} %v{3d} seq_cst seq_cst, align {4d}\n", .{ i, bits, a.expected, a.value, alignment });
            try w.print("  %v{0d} = extractvalue {{ i{1d}, i1 }} %cas{0d}, 0\n", .{ i, bits });
        },
        else => unreachable,
    }
}

test "atomic orders and observed values survive lowering" {
    const f: ir.Function = .{ .arguments = &.{}, .blocks = &.{}, .result = .word, .values = &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .word, .kind = .{ .parameter = 1 } },
        .{ .width = .word, .kind = .{ .atomic_load = 0 } },
        .{ .width = .word, .kind = .{ .atomic_store = .{ .ptr = 0, .value = 1, .seq_cst = false } } },
        .{ .width = .word, .kind = .{ .atomic_rmw = .{ .ptr = 0, .value = 2, .op = .Add, .signed = false } } },
        .{ .width = .word, .kind = .{ .cmpxchg = .{ .ptr = 0, .expected = 4, .value = 3 } } },
        .{ .width = .word, .kind = .{ .atomic_store = .{ .ptr = 0, .value = 5, .seq_cst = true } } },
    } };
    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    for (2..f.values.len) |i| try emit(f, i, &out.writer);
    for ([_][]const u8{
        "%v2 = load atomic i16, ptr %ptr2 seq_cst, align 2",
        "store atomic i16 %v1, ptr %ptr3 release, align 2",
        "%v3 = add i16 0, %v1",
        "%v4 = atomicrmw add ptr %ptr4, i16 %v2 seq_cst, align 2",
        "%cas5 = cmpxchg ptr %ptr5, i16 %v4, i16 %v3 seq_cst seq_cst, align 2",
        "%v5 = extractvalue { i16, i1 } %cas5, 0",
        "store atomic i16 %v5, ptr %ptr6 seq_cst, align 2",
    }) |line| try std.testing.expect(std.mem.containsAtLeast(u8, out.written(), 1, line));
}
