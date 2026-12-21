//! Experimental x86_64 Linux leaf ABI: two readable spans of n bytes (which
//! may alias), a u16 length and a u64 result. No LLVM library dependency.
//! The caller supplies that ABI: sealed qword parameters alone do not
//! distinguish valid pointers from integers. Emit one function per module.
//! Accept only `sum += term` for i in 0..n. Terms are widened byte loads
//! at i, u64 literals and checked unsigned additions and multiplications.
const std = @import("std");
const ir = @import("ir");

const max_values = 64;
const unsupported = error.UnsupportedReduction;
const Kind = enum { other, index, address, byte, term, advance, reduce };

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
    for (v[0..3], [_]ir.Width{ .qword, .qword, .word }) |arg, width| {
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
    for (v[header.end..], header.end..) |value, i| {
        const k = &loop.kinds[i];
        switch (value.kind) {
            .constant => if (value.width == .qword) {
                k.* = .term;
            },
            .widen => |src| {
                if (value.width != .qword) return unsupported;
                k.* = if (src == index) .index else if (loop.kinds[src] == .byte) .term else return unsupported;
            },
            .load => |load| {
                if (load.is_volatile or load.offset != 0 or value.width != .byte or loop.kinds[load.ptr] != .address) return unsupported;
                k.* = .byte;
            },
            .binary => |op| {
                if (op.bits != 0 or (op.op != .add and op.op != .mul)) return unsupported;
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
                } else if (lhs == .term and rhs == .term) {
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
    pub fn maxSum(loop: *const Loop) !u32 {
        var upper: [max_values]u32 = undefined;
        for (loop.values, 0..) |v, i| {
            if (loop.kinds[i] != .term) continue;
            upper[i] = switch (v.kind) {
                .constant => |n| std.math.cast(u32, n) orelse return error.OutOfRange,
                .widen => std.math.maxInt(u8),
                .binary => |b| if (b.op == .mul)
                    try std.math.mul(u32, upper[b.lhs], upper[b.rhs])
                else
                    try std.math.add(u32, upper[b.lhs], upper[b.rhs]),
                else => unreachable,
            };
        }
        return std.math.mul(u32, upper[loop.values[loop.total].kind.binary.rhs], std.math.maxInt(u16));
    }

    /// Checked retains arithmetic traps. Unchecked is a benchmark control
    /// for inputs with no overflow. Flags isolates nuw from narrowing.
    pub fn emit(loop: *const Loop, w: *std.Io.Writer, mode: Mode) !void {
        const proven = mode == .flags or mode == .proved;
        if (proven) _ = try loop.maxSum();
        const ty: []const u8 = if (mode == .proved) "i32" else "i64";
        try w.writeAll(
            \\target triple = "x86_64-pc-linux-gnu"
            \\define i64 @kernel(ptr %a0, ptr %a1, i16 zeroext %n) {
            \\entry:
            \\  br label %header
            \\header:
            \\  %i = phi i16 [ 0, %entry ], [ %next, %latch ]
            \\
        );
        try w.print("  %sum = phi {s} [ 0, %entry ], [ %v{d}, %latch ]\n", .{ ty, loop.total });
        try w.writeAll(
            \\  %more = icmp ult i16 %i, %n
            \\  br i1 %more, label %body, label %exit
            \\body:
            \\  %offset = zext i16 %i to i64
            \\
        );
        for (loop.values, 0..) |v, i| {
            if (loop.kinds[i] == .byte) {
                const base = loop.values[v.kind.load.ptr].kind.binary.lhs;
                try w.print("  %p{d} = getelementptr i8, ptr %a{d}, i64 %offset\n  %v{d} = load i8, ptr %p{d}, align 1\n", .{ i, base, i, i });
                continue;
            }
            if (loop.kinds[i] != .term and i != loop.total) continue;
            switch (v.kind) {
                .constant => |n| try w.print("  %v{d} = add {s} 0, {d}\n", .{ i, ty, n }),
                .widen => |src| try w.print("  %v{d} = zext i8 %v{d} to {s}\n", .{ i, src, ty }),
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
        try w.writeAll(
            \\  br label %latch
            \\latch:
            \\  %next = add i16 %i, 1
            \\  br label %header
            \\exit:
            \\
        );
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
