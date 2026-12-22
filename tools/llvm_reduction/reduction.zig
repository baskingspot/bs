//! Experimental x86_64 Linux leaf ABI: two readable spans of n bytes (which
//! may alias), a u16 or usize length and a u64 result. No LLVM library dependency.
//! The caller supplies that ABI: sealed qword parameters alone do not
//! distinguish valid pointers from integers. Emit one function per module.
//! Accept only `sum += term` for i in 0..n. Terms are widened byte loads
//! at i, squared byte differences, u64 literals and checked unsigned arithmetic.
const std = @import("std");
const ir = @import("ir");

const max_values = 64;
const unsupported = error.UnsupportedReduction;
const Kind = enum { other, index, address, byte, pixel, difference, signed_difference, square, term, advance, reduce };

fn literal(v: ir.Value, n: u64) bool {
    return v.kind == .constant and v.kind.constant == n;
}

/// Borrow the validated values for as long as the input remains immutable.
/// Recognize a single straight-line reduction, including every operation
/// that will disappear when the index and byte addresses are canonicalized.
pub fn recognize(f: ir.Function) !Loop {
    if (f.values.len > max_values or f.blocks.len != 4 or f.arguments.len != 4) return unsupported;
    try f.validate();
    const abi = f.floats orelse return unsupported;
    if (!std.meta.eql(abi, ir.FloatAbi.empty) or f.trace != null or f.result_extension != null or f.result != .qword) return unsupported;
    const entry, const header, const body, const done = f.blocks[0..4].*;
    if (entry.exit != .enter or header.exit != .branch or body.exit != .repeat or done.exit != .ret) return unsupported;
    // Three parameters and two zero seeds, then just two loop parameters.
    // Neither the header nor the exit may hide other work.
    if (entry.end != 5 or header.end != 7 or body.end != done.end) return unsupported;
    const v = f.values;
    if (v[2].width != .word and v[2].width != .qword) return unsupported;
    for (v[0..3], [_]ir.Width{ .qword, .qword, v[2].width }) |arg, width| {
        if (arg.kind != .parameter or arg.width != width) return unsupported;
    }
    if (!literal(v[3], 0) or !literal(v[4], 0)) return unsupported;
    const guard = header.exit.branch;
    const index = guard.lhs;
    const sum = done.exit.ret;
    if (guard.signed or guard.op != .lt or guard.rhs != 2 or guard.yes != 2 or guard.no != 3) return unsupported;
    if (index < entry.end or index >= header.end or sum < entry.end or sum >= header.end or index == sum) return unsupported;
    const start = entry.exit.enter;
    const back = body.exit.repeat;
    if (start.len != 2 or back.len != 2 or start.exits or back.exits or back.target != 1) return unsupported;
    for (f.arguments[start.start..][0..2]) |seed| if (!literal(v[seed], 0)) return unsupported;
    const carried = f.arguments[back.start..][0..2];
    const next = carried[index - entry.end];
    const total = carried[sum - entry.end];
    if (next < header.end or total < header.end) return unsupported;

    var loop: Loop = .{ .values = v, .total = total };
    if (v[index].width == .qword) loop.kinds[index] = .index;
    for (v[header.end..], header.end..) |value, i| {
        const k = &loop.kinds[i];
        switch (value.kind) {
            .constant => if (value.width == .qword) {
                k.* = .term;
            },
            .widen => |src| {
                if (src == index and value.width == .qword) {
                    k.* = .index;
                } else if (loop.kinds[src] == .byte) {
                    k.* = switch (value.width) {
                        .dword => .pixel,
                        .qword => .term,
                        else => return unsupported,
                    };
                } else return unsupported;
            },
            .widen_signed => |src| {
                if (value.width != .qword or loop.kinds[src] != .difference) return unsupported;
                k.* = .signed_difference;
            },
            .nonnegative => |src| {
                if (loop.kinds[src] != .square) return unsupported;
                k.* = .term;
            },
            .load => |load| {
                if (load.is_volatile or load.offset != 0 or value.width != .byte or loop.kinds[load.ptr] != .address) return unsupported;
                k.* = .byte;
            },
            .binary => |op| {
                if (op.bits != 0) return unsupported;
                const lhs = loop.kinds[op.lhs];
                const rhs = loop.kinds[op.rhs];
                if (op.pointer_check == .offset) {
                    if (op.op != .add or op.lhs >= 2 or rhs != .index) return unsupported;
                    k.* = .address;
                } else if (op.pointer_check != .none) {
                    return unsupported;
                } else if (i == next) {
                    if (op.op != .add or op.lhs != index or !literal(v[op.rhs], 1)) return unsupported;
                    k.* = .advance;
                } else if (i == total) {
                    if (op.op != .add or op.lhs != sum or rhs != .term) return unsupported;
                    k.* = .reduce;
                } else if (op.op == .mul and lhs == .index and literal(v[op.rhs], 1)) {
                    k.* = .index;
                } else if (op.op == .sub_signed and lhs == .pixel and rhs == .pixel) {
                    k.* = .difference;
                } else if (op.op == .mul_signed and lhs == .signed_difference and op.lhs == op.rhs) {
                    // Two different signed differences could have opposite signs.
                    k.* = .square;
                } else if ((op.op == .add or op.op == .mul) and lhs == .term and rhs == .term) {
                    k.* = .term;
                } else return unsupported;
            },
            else => return unsupported,
        }
    }
    if (loop.kinds[next] != .advance or loop.kinds[total] != .reduce) return unsupported;
    return loop;
}

pub const Mode = enum { checked, unchecked, flags, proved };

pub const Loop = struct {
    values: []const ir.Value,
    total: ir.Ref,
    kinds: [max_values]Kind = @splat(.other),

    /// Unsigned addition and multiplication are monotone. Check intermediates
    /// too: even a term multiplied by zero could have trapped beforehand.
    fn maxTerm(loop: *const Loop) !u32 {
        var upper: [max_values]u32 = undefined;
        for (loop.values, 0..) |v, i| {
            if (loop.kinds[i] != .term) continue;
            upper[i] = switch (v.kind) {
                .constant => |n| std.math.cast(u32, n) orelse return error.OutOfRange,
                .widen => std.math.maxInt(u8),
                .nonnegative => std.math.maxInt(u8) * std.math.maxInt(u8),
                .binary => |b| if (b.op == .mul)
                    try std.math.mul(u32, upper[b.lhs], upper[b.rhs])
                else
                    try std.math.add(u32, upper[b.lhs], upper[b.rhs]),
                else => unreachable,
            };
        }
        return upper[loop.values[loop.total].kind.binary.rhs];
    }

    pub fn maxSum(loop: *const Loop) !u32 {
        const term = try loop.maxTerm();
        if (term == 0) return 0;
        if (loop.values[2].width == .qword) return error.Overflow;
        return std.math.mul(u32, term, std.math.maxInt(u16));
    }

    /// Checked retains arithmetic traps. Unchecked is a benchmark control
    /// for inputs with no overflow. Flags isolates nuw from narrowing.
    pub fn emit(loop: *const Loop, w: *std.Io.Writer, mode: Mode) !void {
        const proven = mode == .flags or mode == .proved;
        const dynamic = loop.values[2].width == .qword;
        const bound = if (proven and dynamic) try loop.maxTerm() else 0;
        if (proven and !dynamic) _ = try loop.maxSum();
        try w.writeAll("target triple = \"x86_64-pc-linux-gnu\"\n");
        if (bound == 0) return loop.emitBody(w, mode, "define i64 @kernel");

        // Every prefix of a nonnegative sum fits when n * bound fits. Compare
        // by division at emission time so the guard itself cannot overflow.
        const limit: u64 = if (mode == .proved) std.math.maxInt(u32) else std.math.maxInt(u64);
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
        , .{limit / bound});
        try loop.emitBody(w, mode, "define internal i64 @bounded");
        try loop.emitBody(w, .checked, "define internal i64 @checked");
    }

    fn emitBody(loop: *const Loop, w: *std.Io.Writer, mode: Mode, signature: []const u8) !void {
        const dynamic = loop.values[2].width == .qword;
        try w.print("{s}(ptr %a0, ptr %a1, {s} %n) {{\n", .{ signature, if (dynamic) "i64" else "i16 zeroext" });
        try w.writeAll("entry:\n");
        try loop.emitLoop(w, mode);
    }

    /// After a scalar function header with arguments %v0, %v1, %v2. Leave
    /// the writer untouched on a miss so the caller can lower ordinary IR.
    pub fn emitBounded(loop: *const Loop, w: *std.Io.Writer, mode: Mode) !bool {
        if (mode == .checked or loop.values[2].width != .word) return false;
        _ = loop.maxSum() catch return false;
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
        const dynamic = loop.values[2].width == .qword;
        const index_ty: []const u8 = if (dynamic) "i64" else "i16";
        try w.writeAll(
            \\  br label %header
            \\header:
            \\
        );
        try w.print("  %i = phi {s} [ 0, %entry ], [ %next, %latch ]\n", .{index_ty});
        try w.print("  %sum = phi {s} [ 0, %entry ], [ %v{d}, %latch ]\n", .{ ty, loop.total });
        try w.print("  %more = icmp ult {s} %i, %n\n", .{index_ty});
        try w.writeAll("  br i1 %more, label %body, label %exit\nbody:\n");
        if (!dynamic) try w.writeAll("  %offset = zext i16 %i to i64\n");
        for (loop.values, 0..) |v, i| {
            switch (loop.kinds[i]) {
                .byte => {
                    const base = loop.values[v.kind.load.ptr].kind.binary.lhs;
                    try w.print("  %p{d} = getelementptr i8, ptr %a{d}, i64 %{s}\n  %v{d} = load i8, ptr %p{d}, align 1\n", .{ i, base, if (dynamic) "i" else "offset", i, i });
                },
                .pixel => try w.print("  %v{d} = zext i8 %v{d} to i32\n", .{ i, v.kind.widen }),
                .difference => try w.print("  %v{d} = sub nsw i32 %v{d}, %v{d}\n", .{ i, v.kind.binary.lhs, v.kind.binary.rhs }),
                .signed_difference => if (mode != .proved) try w.print("  %v{d} = sext i32 %v{d} to i64\n", .{ i, v.kind.widen_signed }),
                else => {},
            }
            if (loop.kinds[i] != .term and i != loop.total) continue;
            switch (v.kind) {
                .constant => |n| try w.print("  %v{d} = add {s} 0, {d}\n", .{ i, ty, n }),
                .widen => |src| try w.print("  %v{d} = zext i8 %v{d} to {s}\n", .{ i, src, ty }),
                .nonnegative => |square| {
                    // The difference is in [-255, 255], so even i32 cannot
                    // overflow and the checked unsigned cast cannot fail.
                    const wide = loop.values[square].kind.binary.lhs;
                    const diff = if (mode == .proved) loop.values[wide].kind.widen_signed else wide;
                    try w.print("  %v{d} = mul nsw {s} %v{d}, %v{d}\n", .{ i, ty, diff, diff });
                },
                .binary => |b| {
                    const op = @tagName(b.op);
                    if (mode == .checked) {
                        try w.print("  %pair{d} = call {{i64, i1}} @llvm.u{s}.with.overflow.i64(i64 ", .{ i, op });
                    } else {
                        try w.print("  %v{d} = {s} {s}{s} ", .{ i, op, if (proven) "nuw " else "", ty });
                    }
                    if (i == loop.total) try w.writeAll("%sum") else try w.print("%v{d}", .{b.lhs});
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
