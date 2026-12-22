//! Integer operations outside the whole-program emitter's proved fast paths.
const std = @import("std");
const ir = @import("ir");
const Writer = std.Io.Writer;

pub fn declarations(w: *Writer) !void {
    try w.writeAll("declare i128 @__udivmodti4(i128, i128, ptr)\n");
    for ([_]u8{ 8, 16, 32, 64 }) |bits| {
        if (bits != 8) try w.print("declare i{0d} @llvm.bswap.i{0d}(i{0d})\n", .{bits});
        for ([_][]const u8{ "bitreverse", "ctpop" }) |op|
            try w.print("declare i{0d} @llvm.{1s}.i{0d}(i{0d})\n", .{ bits, op });
        for ([_][]const u8{ "ctlz", "cttz" }) |op|
            try w.print("declare i{0d} @llvm.{1s}.i{0d}(i{0d}, i1 immarg)\n", .{ bits, op });
        for ([_][]const u8{ "ushl", "sshl" }) |op|
            try w.print("declare i{0d} @llvm.{1s}.sat.i{0d}(i{0d}, i{0d})\n", .{ bits, op });
    }
}

fn trapIf(w: *Writer, i: usize) !void {
    try w.print("  br i1 %bad{0d}, label %trap, label %ok{0d}\nok{0d}:\n", .{i});
}

pub fn emit(f: ir.Function, i: usize, w: *Writer) !void {
    const v = f.values[i];
    const bits = @backingInt(v.width);
    switch (v.kind) {
        .unary => |u| {
            if (bits == 8 and u.op == .byte_swap) return w.print("  %v{d} = add i8 0, %v{d}\n", .{ i, u.operand });
            try w.print("  %v{0d} = call i{1d} @llvm.{2s}.i{1d}(i{1d} %v{3d})\n", .{ i, bits, if (u.op == .byte_swap) "bswap" else "bitreverse", u.operand });
        },
        .bit_count => |c| {
            const from = @backingInt(f.values[c.operand].width);
            const op: []const u8 = switch (c.op) {
                .clz => "ctlz",
                .ctz => "cttz",
                .pop_count => "ctpop",
            };
            // A sentinel above the logical field bounds ctz even on zero.
            if (c.op == .ctz and c.bits < from) {
                try w.print("  %field{d} = or i{d} %v{d}, {d}\n", .{ i, from, c.operand, @as(u64, 1) << @intCast(c.bits) });
            } else try w.print("  %field{d} = and i{d} %v{d}, {d}\n", .{ i, from, c.operand, ir.lowMask(c.bits) });
            try w.print("  %count{0d} = call i{1d} @llvm.{2s}.i{1d}(i{1d} %field{0d}{3s})\n", .{ i, from, op, if (c.op == .pop_count) "" else ", i1 false" });
            try w.print("  %logical{0d} = sub i{1d} %count{0d}, {2d}\n", .{ i, from, if (c.op == .clz) from - c.bits else 0 });
            if (from == 8) return w.print("  %v{0d} = add i8 0, %logical{0d}\n", .{i});
            try w.print("  %v{0d} = trunc i{1d} %logical{0d} to i8\n", .{ i, from });
        },
        .narrow_signed => |n| {
            const from = @backingInt(f.values[n.operand].width);
            try w.print(
                \\  %low{0d} = trunc i{1d} %v{2d} to i{3d}
                \\  %back{0d} = sext i{3d} %low{0d} to i{1d}
                \\  %bad{0d} = icmp ne i{1d} %back{0d}, %v{2d}
                \\
            , .{ i, from, n.operand, n.bits });
            try trapIf(w, i);
            if (bits == n.bits) return w.print("  %v{0d} = add i{1d} 0, %low{0d}\n", .{ i, bits });
            try w.print("  %v{0d} = sext i{1d} %low{0d} to i{2d}\n", .{ i, n.bits, bits });
        },
        .check_overflow, .check_exact => |ref| {
            try w.print("  %bad{d} = icmp ne i64 %v{d}, 0\n", .{ i, ref });
            try trapIf(w, i);
            try w.print("  %v{d} = add i64 0, 0\n", .{i});
        },
        inline .divmod, .extended_unary, .extended_binary => |op, tag| {
            const args = if (tag == .divmod) op else op.args;
            for (0..args.len / 2) |k| try w.print(
                \\  %lo{0d}_{1d} = zext i64 %v{2d} to i128
                \\  %hi{0d}_{1d} = zext i64 %v{3d} to i128
                \\  %upper{0d}_{1d} = shl i128 %hi{0d}_{1d}, 64
                \\  %wide{0d}_{1d} = or i128 %upper{0d}_{1d}, %lo{0d}_{1d}
                \\
            , .{ i, k, args[2 * k], args[2 * k + 1] });
            if (tag == .divmod) {
                try w.print("  %bad{0d} = icmp eq i128 %wide{0d}_1, 0\n", .{i});
                try trapIf(w, i);
                try w.print(
                    \\  %remptr{0d} = inttoptr i64 %v{1d} to ptr
                    \\  %pair{0d} = call i128 @__udivmodti4(i128 %wide{0d}_0, i128 %wide{0d}_1, ptr %remptr{0d})
                    \\
                , .{ i, args[4] });
            } else {
                // math_runtime's C ABI takes the raw bits, including x87 padding.
                try w.print("  %pair{0d} = call i128 @{1s}(i128 %wide{0d}_0", .{ i, op.libcall() });
                if (tag == .extended_binary) try w.print(", i128 %wide{d}_1", .{i});
                try w.writeAll(")\n");
            }
            try w.print("  %v{0d} = trunc i128 %pair{0d} to i64\n", .{i});
        },
        .pair_high => try w.print("  %high{0d} = lshr i128 %pair{1d}, 64\n  %v{0d} = trunc i128 %high{0d} to i64\n", .{ i, i - 1 }),
        .shift => |s| try shift(w, i, bits, s, @backingInt(f.values[s.count].width)),
        .binary => |b| try binary(w, i, bits, b),
        else => return error.UnsupportedInstruction,
    }
}

fn binary(w: *Writer, i: usize, bits: u8, b: anytype) !void {
    if (b.pointer_check != .none) {
        if (b.pointer_check != .distance or b.op != .sub_wrap or bits != 64) return error.UnsupportedPointerArithmetic;
        return w.print("  %v{d} = sub i64 %v{d}, %v{d}\n", .{ i, b.lhs, b.rhs });
    }
    const mask = ir.lowMask(if (b.bits == 0) bits else b.bits);
    const op: []const u8 = switch (b.op) {
        .add, .add_wrap, .add_sat => "add",
        .sub, .sub_wrap, .sub_sat => "sub",
        .mul, .mul_wrap, .mul_sat, .mul_high => "mul",
        .div_exact => {
            try w.print(
                \\  %zero{0d} = icmp eq i{1d} %v{3d}, 0
                \\  br i1 %zero{0d}, label %trap, label %divide{0d}
                \\divide{0d}:
                \\  %rem{0d} = urem i{1d} %v{2d}, %v{3d}
                \\  %bad{0d} = icmp ne i{1d} %rem{0d}, 0
                \\
            , .{ i, bits, b.lhs, b.rhs });
            try trapIf(w, i);
            return w.print("  %v{d} = udiv i{d} %v{d}, %v{d}\n", .{ i, bits, b.lhs, b.rhs });
        },
        .mod_signed, .rem_signed => {
            try w.print(
                \\  %zero{0d} = icmp eq i{1d} %v{3d}, 0
                \\  %min{0d} = icmp eq i{1d} %v{2d}, {4d}
                \\  %negone{0d} = icmp eq i{1d} %v{3d}, -1
                \\  %ov{0d} = and i1 %min{0d}, %negone{0d}
                \\  %bad{0d} = or i1 %zero{0d}, %ov{0d}
                \\
            , .{ i, bits, b.lhs, b.rhs, (mask >> 1) + 1 });
            try trapIf(w, i);
            if (b.op == .rem_signed) return w.print("  %v{d} = srem i{d} %v{d}, %v{d}\n", .{ i, bits, b.lhs, b.rhs });
            return w.print(
                \\  %rem{0d} = srem i{1d} %v{2d}, %v{3d}
                \\  %signs{0d} = xor i{1d} %rem{0d}, %v{3d}
                \\  %opposite{0d} = icmp slt i{1d} %signs{0d}, 0
                \\  %nonzero{0d} = icmp ne i{1d} %rem{0d}, 0
                \\  %adjust{0d} = and i1 %opposite{0d}, %nonzero{0d}
                \\  %sum{0d} = add i{1d} %rem{0d}, %v{3d}
                \\  %v{0d} = select i1 %adjust{0d}, i{1d} %sum{0d}, i{1d} %rem{0d}
                \\
            , .{ i, bits, b.lhs, b.rhs });
        },
        else => return error.UnsupportedBinaryOperation,
    };
    if (b.op == .add_wrap or b.op == .sub_wrap or b.op == .mul_wrap) {
        try w.print("  %raw{d} = {s} i{d} %v{d}, %v{d}\n", .{ i, op, bits, b.lhs, b.rhs });
        return w.print("  %v{0d} = and i{1d} %raw{0d}, {2d}\n", .{ i, bits, mask });
    }
    // A double-width product is exact. Unsigned subtraction underflow
    // wraps above the logical mask, so the same comparison catches it.
    const wide = 2 * bits;
    try w.print(
        \\  %lhs{0d} = zext i{1d} %v{2d} to i{4d}
        \\  %rhs{0d} = zext i{1d} %v{3d} to i{4d}
        \\  %raw{0d} = {5s} i{4d} %lhs{0d}, %rhs{0d}
        \\
    , .{ i, bits, b.lhs, b.rhs, wide, op });
    if (b.op == .mul_high) return w.print("  %upper{0d} = lshr i{1d} %raw{0d}, {2d}\n  %v{0d} = trunc i{1d} %upper{0d} to i{2d}\n", .{ i, wide, bits });
    try w.print("  %bad{0d} = icmp ugt i{1d} %raw{0d}, {2d}\n", .{ i, wide, mask });
    if (b.op == .add_sat or b.op == .mul_sat or b.op == .sub_sat) {
        try w.print("  %bounded{0d} = select i1 %bad{0d}, i{1d} {2d}, i{1d} %raw{0d}\n", .{ i, wide, if (b.op == .sub_sat) 0 else mask });
        return w.print("  %v{0d} = trunc i{1d} %bounded{0d} to i{2d}\n", .{ i, wide, bits });
    }
    try trapIf(w, i);
    try w.print("  %v{0d} = trunc i{1d} %raw{0d} to i{2d}\n", .{ i, wide, bits });
}

fn shift(w: *Writer, i: usize, bits: u8, s: anytype, from: u8) !void {
    const sat = s.op.saturating();
    // Compare before narrowing: saturating shifts accept even a u64 count.
    try w.print("  %large{d} = icmp uge i{d} %v{d}, {d}\n", .{ i, from, s.count, bits });
    if (!sat) try w.print("  br i1 %large{0d}, label %trap, label %shift{0d}\nshift{0d}:\n", .{i});
    if (from == bits) {
        try w.print("  %amount{d} = add i{d} 0, %v{d}\n", .{ i, bits, s.count });
    } else try w.print("  %amount{d} = {s} i{d} %v{d} to i{d}\n", .{ i, if (from < bits) "zext" else "trunc", from, s.count, bits });
    if (sat) {
        // A shift by the width saturates every nonzero operand. Split it
        // into two legal shifts so zero stays zero without producing poison.
        return w.print(
            \\  %count{0d} = select i1 %large{0d}, i{1d} {2d}, i{1d} %amount{0d}
            \\  %part{0d} = call i{1d} @llvm.{3c}shl.sat.i{1d}(i{1d} %v{4d}, i{1d} %count{0d})
            \\  %full{0d} = call i{1d} @llvm.{3c}shl.sat.i{1d}(i{1d} %part{0d}, i{1d} 1)
            \\  %v{0d} = select i1 %large{0d}, i{1d} %full{0d}, i{1d} %part{0d}
            \\
        , .{ i, bits, bits - 1, @as(u8, if (s.op == .left_sat_signed) 's' else 'u'), s.operand });
    }
    const left = s.op == .left_exact or s.op == .left_exact_signed;
    const right: []const u8 = switch (s.op) {
        .left_exact, .right_exact => "lshr",
        .left_exact_signed, .right_exact_signed => "ashr",
        else => return error.UnsupportedShift,
    };
    try w.print(
        \\  %v{0d} = {1s} i{2d} %v{3d}, %amount{0d}
        \\  %back{0d} = {4s} i{2d} %v{0d}, %amount{0d}
        \\  %bad{0d} = icmp ne i{2d} %back{0d}, %v{3d}
        \\
    , .{ i, if (left) "shl" else right, bits, s.operand, if (left) right else "shl" });
    try trapIf(w, i);
}

test "exact division guards the remainder and checks it before returning a quotient" {
    const f: ir.Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .div_exact, .lhs = 0, .rhs = 1 } } },
        },
        .arguments = &.{},
        .blocks = &.{.{ .end = 3, .exit = .{ .ret = 2 } }},
        .result = .qword,
    };
    try f.validate();
    var out = Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    try emit(f, 2, &out.writer);
    const text = out.written();
    const first = std.mem.find(u8, text, "label %trap") orelse return error.MissingZeroCheck;
    const rem = std.mem.find(u8, text, "urem i64 %v0, %v1") orelse return error.MissingRemainder;
    const last = std.mem.findLast(u8, text, "label %trap") orelse return error.MissingExactCheck;
    const div = std.mem.find(u8, text, "udiv i64 %v0, %v1") orelse return error.MissingQuotient;
    try std.testing.expect(first < rem and rem < last and last < div);
}

test "checked u7 multiply tests the full product against the logical mask" {
    const f: ir.Function = .{
        .values = &.{
            .{ .width = .byte, .kind = .{ .parameter = 0 } },
            .{ .width = .byte, .kind = .{ .binary = .{ .op = .mul, .lhs = 0, .rhs = 0, .bits = 7 } } },
        },
        .arguments = &.{},
        .blocks = &.{.{ .end = 2, .exit = .{ .ret = 1 } }},
        .result = .byte,
    };
    try f.validate();
    var out = Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    try emit(f, 1, &out.writer);
    try std.testing.expect(std.mem.find(u8, out.written(), "icmp ugt i16 %raw1, 127") != null);
    try std.testing.expect(std.mem.find(u8, out.written(), "br i1 %bad1, label %trap") != null);
}
