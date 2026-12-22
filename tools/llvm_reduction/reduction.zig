//! Express a proven reduction as LLVM IR. The compiler's `reduction` module
//! recognizes the loop and bounds it. This file only chooses types and flags.
//! Experimental x86_64 Linux leaf ABI: two readable spans of n bytes (which
//! may alias), a u16 or usize length and a u64 result. No LLVM library dependency.
//! The caller supplies that ABI: sealed qword parameters alone do not
//! distinguish valid pointers from integers. Emit one function per module.
const std = @import("std");
const ir = @import("ir");
const reduction = @import("reduction");

/// Borrow the values for as long as the input remains immutable.
pub fn recognize(f: ir.Function) !Loop {
    const unsupported = error.UnsupportedReduction;
    if (f.values.len > reduction.max_values or f.blocks.len != 4 or f.arguments.len != 4) return unsupported;
    try f.validate();
    const abi = f.floats orelse return unsupported;
    if (!std.meta.eql(abi, ir.FloatAbi.empty) or f.trace != null or f.result_extension != null) return unsupported;
    const leaf = reduction.recognize(f) orelse return unsupported;
    if (leaf.values[2].width != .word and leaf.values[2].width != .qword) return unsupported;
    return .{ .leaf = leaf };
}

pub const Mode = enum { checked, unchecked, flags, proved };

// Both `flags` and `proved` require a u32 bound, so they differ only in width.
const carrier: ir.Width = .dword;

pub const Loop = struct {
    leaf: reduction.Leaf,

    /// Checked retains arithmetic traps. Unchecked is a benchmark control
    /// for inputs with no overflow. Flags isolates nuw from narrowing.
    pub fn emit(loop: *const Loop, w: *std.Io.Writer, mode: Mode) !void {
        const proven = mode == .flags or mode == .proved;
        const dynamic = loop.leaf.values[2].width == .qword;
        const bound = if (proven and dynamic) loop.leaf.maxTerm(carrier) orelse return error.Unproven else 0;
        if (proven and !dynamic and loop.leaf.maxSum(carrier) == null) return error.Unproven;
        try w.writeAll("target triple = \"x86_64-pc-linux-gnu\"\n");
        if (bound == 0) return loop.emitBody(w, mode, "define i64 @kernel");

        const limit = loop.leaf.maxLength(if (mode == .proved) carrier else .qword).?;
        try w.print(
            \\define i64 @kernel(ptr %a0, ptr %a1, i64 %n) {{
            \\  %fits = icmp ule i64 %n, {d}
            \\  br i1 %fits, label %fast, label %slow
            \\fast:
            \\  %a = call i64 @bounded(ptr %a0, ptr %a1, i64 %n)
            \\  ret i64 %a
            \\slow:
            \\  %b = call i64 @checked(ptr %a0, ptr %a1, i64 %n)
            \\  ret i64 %b
            \\}}
            \\
        , .{limit});
        try loop.emitBody(w, mode, "define internal i64 @bounded");
        try loop.emitBody(w, .checked, "define internal i64 @checked");
    }

    fn emitBody(loop: *const Loop, w: *std.Io.Writer, mode: Mode, signature: []const u8) !void {
        const dynamic = loop.leaf.values[2].width == .qword;
        try w.print("{s}(ptr %a0, ptr %a1, {s} %n) {{\n", .{ signature, if (dynamic) "i64" else "i16 zeroext" });
        try w.writeAll("entry:\n");
        try loop.emitLoop(w, mode);
    }

    /// After a scalar function header with arguments %v0, %v1, %v2. Leave
    /// the writer untouched on a miss so the caller can lower ordinary IR.
    pub fn emitBounded(loop: *const Loop, w: *std.Io.Writer, mode: Mode) !bool {
        if (mode == .checked or loop.leaf.values[2].width != .word) return false;
        _ = loop.leaf.maxSum(carrier) orelse return false;
        try w.writeAll(
            \\entry:
            \\  %a0 = inttoptr i64 %v0 to ptr
            \\  %a1 = inttoptr i64 %v1 to ptr
            \\  %n = add i16 %v2, 0
            \\
        );
        try loop.emitLoop(w, mode);
        return true;
    }

    fn emitLoop(loop: *const Loop, w: *std.Io.Writer, mode: Mode) !void {
        const proven = mode == .flags or mode == .proved;
        const ty: []const u8 = if (mode == .proved) "i32" else "i64";
        const dynamic = loop.leaf.values[2].width == .qword;
        const index_ty: []const u8 = if (dynamic) "i64" else "i16";
        try w.writeAll(
            \\  br label %header
            \\header:
            \\
        );
        try w.print("  %i = phi {s} [ 0, %entry ], [ %next, %latch ]\n", .{index_ty});
        try w.print("  %sum = phi {s} [ 0, %entry ], [ %v{d}, %latch ]\n", .{ ty, loop.leaf.total });
        try w.print("  %more = icmp ult {s} %i, %n\n", .{index_ty});
        try w.writeAll("  br i1 %more, label %body, label %exit\nbody:\n");
        if (!dynamic) try w.writeAll("  %offset = zext i16 %i to i64\n");
        for (loop.leaf.values, 0..) |v, i| {
            switch (loop.leaf.roles[i]) {
                .byte => {
                    const base = loop.leaf.values[v.kind.load.ptr].kind.binary.lhs;
                    try w.print("  %p{d} = getelementptr i8, ptr %a{d}, i64 %{s}\n  %v{d} = load i8, ptr %p{d}, align 1\n", .{ i, base, if (dynamic) "i" else "offset", i, i });
                },
                .pixel => try w.print("  %v{d} = zext i8 %v{d} to i32\n", .{ i, v.kind.widen }),
                .difference => try w.print("  %v{d} = sub nsw i32 %v{d}, %v{d}\n", .{ i, v.kind.binary.lhs, v.kind.binary.rhs }),
                .signed_difference => if (mode != .proved) try w.print("  %v{d} = sext i32 %v{d} to i64\n", .{ i, v.kind.widen_signed }),
                else => {},
            }
            if (loop.leaf.roles[i] != .term and i != loop.leaf.total) continue;
            switch (v.kind) {
                .constant => |n| try w.print("  %v{d} = add {s} 0, {d}\n", .{ i, ty, n }),
                .widen => |src| try w.print("  %v{d} = zext i8 %v{d} to {s}\n", .{ i, src, ty }),
                .nonnegative => |square| {
                    // The difference is in [-255, 255], so even i32 cannot
                    // overflow and the checked unsigned cast cannot fail.
                    const wide = loop.leaf.values[square].kind.binary.lhs;
                    const diff = if (mode == .proved) loop.leaf.values[wide].kind.widen_signed else wide;
                    try w.print("  %v{d} = mul nsw {s} %v{d}, %v{d}\n", .{ i, ty, diff, diff });
                },
                .binary => |b| {
                    const op = @tagName(b.op);
                    if (mode == .checked) {
                        try w.print("  %pair{d} = call {{i64, i1}} @llvm.u{s}.with.overflow.i64(i64 ", .{ i, op });
                    } else {
                        try w.print("  %v{d} = {s} {s}{s} ", .{ i, op, if (proven) "nuw " else "", ty });
                    }
                    if (i == loop.leaf.total) try w.writeAll("%sum") else try w.print("%v{d}", .{b.lhs});
                    if (mode == .checked) {
                        try w.print(", i64 %v{d})\n", .{b.rhs});
                        try w.print(
                            \\  %v{0d} = extractvalue {{i64, i1}} %pair{0d}, 0
                            \\  %ov{0d} = extractvalue {{i64, i1}} %pair{0d}, 1
                            \\  br i1 %ov{0d}, label %trap, label %ok{0d}
                            \\ok{0d}:
                            \\
                        , .{i});
                    } else try w.print(", %v{d}\n", .{b.rhs});
                },
                else => unreachable,
            }
        }
        try w.print(
            \\  br label %latch
            \\latch:
            \\  %next = add {s} %i, 1
            \\  br label %header
            \\exit:
            \\
        , .{index_ty});
        if (mode == .proved) {
            try w.writeAll("  %result = zext i32 %sum to i64\n  ret i64 %result\n");
        } else try w.writeAll("  ret i64 %sum\n");
        if (mode == .checked) {
            try w.writeAll(
                \\trap:
                \\  call void @llvm.trap()
                \\  unreachable
                \\}
                \\declare void @llvm.trap()
                \\declare {i64, i1} @llvm.uadd.with.overflow.i64(i64, i64)
                \\declare {i64, i1} @llvm.umul.with.overflow.i64(i64, i64)
                \\
            );
        } else try w.writeAll("}\n");
    }
};
