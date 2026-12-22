//! Private scalar floats travel as integer bit patterns, including across calls.
const std = @import("std");
const ir = @import("ir");
const Writer = std.Io.Writer;

const unary = [_]ir.FloatUnary{ .sin, .cos, .exp, .log, .sqrt, .trunc, .floor, .ceil };
const widths = [_]ir.Width{ .dword, .qword };

pub fn isLibcall(name: []const u8) bool {
    for (unary) |op| for (widths) |width| {
        if (std.mem.eql(u8, name, op.libcall(width) orelse continue)) return true;
    };
    return false;
}

pub fn declarations(w: *Writer) !void {
    for (unary) |op| for (widths) |width| {
        try w.print("declare {0s} @llvm.{1s}.f{2d}({0s})\n", .{ try scalar(width), @tagName(op), @backingInt(width) });
    };
}

fn scalar(width: ir.Width) ![]const u8 {
    return switch (width) {
        .dword => "float",
        .qword => "double",
        else => error.UnsupportedFloatWidth,
    };
}

pub fn emit(f: ir.Function, i: usize, w: *Writer) !void {
    const v = f.values[i];
    const bits = @backingInt(v.width);
    switch (v.kind) {
        .float_unary => |u| {
            if (std.mem.findScalar(ir.FloatUnary, &unary, u.op) == null) return error.UnsupportedFloatOperation;
            const ty = try scalar(v.width);
            try w.print(
                \\  %arg{0d} = bitcast i{1d} %v{2d} to {3s}
                \\  %fp{0d} = call {3s} @llvm.{4s}.f{1d}({3s} %arg{0d})
                \\  %v{0d} = bitcast {3s} %fp{0d} to i{1d}
                \\
            , .{ i, bits, u.operand, ty, @tagName(u.op) });
        },
        .float_cast => |ref| {
            const from = f.values[ref].width;
            try w.print(
                \\  %arg{0d} = bitcast i{1d} %v{2d} to {3s}
                \\  %fp{0d} = {4s} {3s} %arg{0d} to {5s}
                \\  %v{0d} = bitcast {5s} %fp{0d} to i{6d}
                \\
            , .{ i, @backingInt(from), ref, try scalar(from), if (from == .dword) "fpext" else "fptrunc", try scalar(v.width), bits });
        },
        inline .float_binary, .float_compare => |b, tag| {
            const width = f.values[b.lhs].width;
            const ty = try scalar(width);
            try w.print(
                \\  %fl{0d} = bitcast i{1d} %v{2d} to {4s}
                \\  %fr{0d} = bitcast i{1d} %v{3d} to {4s}
                \\
            , .{ i, @backingInt(width), b.lhs, b.rhs, ty });
            if (tag == .float_compare) {
                const pred: []const u8 = switch (b.op) {
                    .eq => "oeq",
                    .neq => "une",
                    .lt => "olt",
                    .lte => "ole",
                    .gt => "ogt",
                    .gte => "oge",
                };
                try w.print("  %fc{0d} = fcmp {1s} {2s} %fl{0d}, %fr{0d}\n  %v{0d} = zext i1 %fc{0d} to i8\n", .{ i, pred, ty });
            } else switch (b.op) {
                .add, .sub, .mul, .div => try w.print("  %fp{0d} = f{1s} {2s} %fl{0d}, %fr{0d}\n  %v{0d} = bitcast {2s} %fp{0d} to i{3d}\n", .{ i, @tagName(b.op), ty, bits }),
                // Match ir.keepFloatLeft at runtime: ties keep the left bits,
                // including signed zero. Two NaNs keep the right payload.
                .min, .max => try w.print(
                    \\  %ordered{0d} = fcmp ord {1s} %fl{0d}, %fl{0d}
                    \\  %wins{0d} = fcmp {2s} {1s} %fl{0d}, %fr{0d}
                    \\  %left{0d} = and i1 %ordered{0d}, %wins{0d}
                    \\  %v{0d} = select i1 %left{0d}, i{3d} %v{4d}, i{3d} %v{5d}
                    \\
                , .{ i, ty, if (b.op == .min) "ule" else "uge", bits, b.lhs, b.rhs }),
                else => return error.UnsupportedFloatOperation,
            }
        },
        .float_from_int => |c| {
            const ty = try scalar(v.width);
            try w.print("  %fp{0d} = {1s}itofp i{2d} %v{3d} to {4s}\n  %v{0d} = bitcast {4s} %fp{0d} to i{5d}\n", .{ i, if (c.sign == .signed) "s" else "u", @backingInt(f.values[c.operand].width), c.operand, ty, bits });
        },
        .int_from_float => |c| {
            const from = f.values[c.operand].width;
            if (from == .dword) {
                try w.print("  %single{0d} = bitcast i32 %v{1d} to float\n  %fp{0d} = fpext float %single{0d} to double\n", .{ i, c.operand });
            } else try w.print("  %fp{d} = bitcast i64 %v{d} to double\n", .{ i, c.operand });
            // Check the truncated value before LLVM can produce poison.
            // Widening f32 is exact. Only i64.min - 1 rounds back to min.
            const signed = c.sign == .signed;
            const inclusive = signed and bits == 64;
            const limit = v.width.floatLimit(c.sign);
            const lower = if (inclusive) -limit else if (signed) -limit - 1 else -1;
            try w.print(
                \\  %nan{0d} = fcmp uno double %fp{0d}, %fp{0d}
                \\  %low{0d} = fcmp {1s} double %fp{0d}, 0x{2X:0>16}
                \\  %high{0d} = fcmp {3s} double %fp{0d}, 0x{4X:0>16}
                \\  %bad{0d} = or i1 %low{0d}, %high{0d}
                \\  br i1 %bad{0d}, label %trap, label %ok{0d}
                \\ok{0d}:
                \\
            , .{ i, if (inclusive) "olt" else "ole", @as(u64, @bitCast(lower)), if (c.reject_nan) "uge" else "oge", @as(u64, @bitCast(limit)) });
            // Zig's x86 runtime admits NaN and truncates CVTT's indefinite
            // integer. Select a safe operand before the LLVM conversion.
            const indefinite: u64 = if (bits == 64) 1 << 63 else if (bits == 32 and signed) 1 << 31 else 0;
            try w.print(
                \\  %safe{0d} = select i1 %nan{0d}, double 0.0, double %fp{0d}
                \\  %cast{0d} = fpto{1s}i double %safe{0d} to i{2d}
                \\  %v{0d} = select i1 %nan{0d}, i{2d} {3d}, i{2d} %cast{0d}
                \\
            , .{ i, if (signed) "s" else "u", bits, indefinite });
        },
        else => unreachable,
    }
}
