//! Packed values and fixed-register stores for x86-64 Linux.
const std = @import("std");
const ir = @import("ir");
const Writer = std.Io.Writer;

pub fn declarations(w: *Writer) !void {
    for ([_][]const u8{ "uadd", "usub", "umul", "sadd", "ssub", "smul" }) |op| {
        try w.print("declare {{<4 x i32>, <4 x i1>}} @llvm.{s}.with.overflow.v4i32(<4 x i32>, <4 x i32>)\n", .{op});
    }
}

fn bytes(w: *Writer, i: usize, side: []const u8, n: u8, vec: ir.ByteVector) !void {
    switch (vec.kind) {
        .address => try w.print(
            \\  %{0s}ptr{1d} = inttoptr i64 %v{2d} to ptr
            \\  %{0s}{1d} = load <{3d} x i8>, ptr %{0s}ptr{1d}, align 1
            \\
        , .{ side, i, vec.ref, n }),
        .splat => try w.print(
            \\  %{0s}lane{1d} = insertelement <{3d} x i8> poison, i8 %v{2d}, i32 0
            \\  %{0s}{1d} = shufflevector <{3d} x i8> %{0s}lane{1d}, <{3d} x i8> poison, <{3d} x i32> zeroinitializer
            \\
        , .{ side, i, vec.ref, n }),
    }
}

fn pack(w: *Writer, i: usize, side: []const u8, refs: *const [4]ir.Ref) !void {
    try w.print(
        \\  %{0s}0_{1d} = insertelement <4 x i32> poison, i32 %v{2d}, i32 0
        \\  %{0s}1_{1d} = insertelement <4 x i32> %{0s}0_{1d}, i32 %v{3d}, i32 1
        \\  %{0s}2_{1d} = insertelement <4 x i32> %{0s}1_{1d}, i32 %v{4d}, i32 2
        \\  %{0s}{1d} = insertelement <4 x i32> %{0s}2_{1d}, i32 %v{5d}, i32 3
        \\
    , .{ side, i, refs[0], refs[1], refs[2], refs[3] });
}

pub fn emit(f: ir.Function, i: usize, w: *Writer) !void {
    const v = f.values[i];
    switch (v.kind) {
        .and_bytes => |c| {
            const n = @backingInt(c.mask_width);
            try bytes(w, i, "lhs", n, c.lhs);
            try bytes(w, i, "rhs", n, c.rhs);
            try w.print(
                \\  %masked{0d} = and <{1d} x i8> %lhs{0d}, %rhs{0d}
                \\  %dst{0d} = inttoptr i64 %v{2d} to ptr
                \\  store <{1d} x i8> %masked{0d}, ptr %dst{0d}, align 1
                \\  %v{0d} = add i64 0, %v{2d}
                \\
            , .{ i, n, c.dst });
        },
        .eq_bytes => |c| {
            const n = @backingInt(v.width);
            try bytes(w, i, "lhs", n, c.lhs);
            try bytes(w, i, "rhs", n, c.rhs);
            // On little-endian x86 lane zero becomes the low bit.
            try w.print(
                \\  %eq{0d} = icmp eq <{1d} x i8> %lhs{0d}, %rhs{0d}
                \\  %v{0d} = bitcast <{1d} x i1> %eq{0d} to i{1d}
                \\
            , .{ i, n });
        },
        .reduce_mask => |r| {
            const width = f.values[r.mask].width;
            try w.print("  %test{d} = icmp {s} i{d} %v{d}, {d}\n", .{ i, if (r.op == .And) "eq" else "ne", @backingInt(width), r.mask, if (r.op == .And) width.mask() else 0 });
            try w.print("  %v{0d} = zext i1 %test{0d} to i8\n", .{i});
        },
        .scan_mask => |r| {
            // Use the shared i16 count intrinsics for both mask widths.
            const narrow = f.values[r.mask].width == .byte;
            if (narrow) try w.print("  %mask{d} = zext i8 %v{d} to i16\n", .{ i, r.mask });
            try w.print(
                \\  %count{0d} = call i16 @llvm.{1s}.i16(i16 %{2s}{3d}, i1 false)
                \\  %empty{0d} = icmp eq i16 %count{0d}, 16
                \\
            , .{ i, if (r.reverse) "ctlz" else "cttz", if (narrow) "mask" else "v", if (narrow) i else r.mask });
            if (r.reverse) try w.print("  %last{0d} = sub i16 15, %count{0d}\n", .{i});
            try w.print(
                \\  %lane{0d} = trunc i16 %{1s}{0d} to i8
                \\  %v{0d} = select i1 %empty{0d}, i8 {2d}, i8 %lane{0d}
                \\
            , .{ i, if (r.reverse) "last" else "count", r.empty });
        },
        .binary_dwords => |r| {
            const refs = f.arguments[r.start..][0..8];
            try pack(w, i, "lhs", refs[0..4]);
            try pack(w, i, "rhs", refs[4..8]);
            const op: []const u8 = switch (r.op) {
                .add, .add_signed, .add_wrap => "add",
                .sub, .sub_signed, .sub_wrap => "sub",
                .mul, .mul_signed, .mul_wrap => "mul",
                else => return error.UnsupportedInstruction,
            };
            switch (r.op) {
                .add_wrap, .sub_wrap, .mul_wrap => try w.print("  %vec{0d} = {1s} <4 x i32> %lhs{0d}, %rhs{0d}\n", .{ i, op }),
                else => {
                    const signed = r.op == .add_signed or r.op == .sub_signed or r.op == .mul_signed;
                    try w.print(
                        \\  %pair{0d} = call {{<4 x i32>, <4 x i1>}} @llvm.{1s}{2s}.with.overflow.v4i32(<4 x i32> %lhs{0d}, <4 x i32> %rhs{0d})
                        \\  %vec{0d} = extractvalue {{<4 x i32>, <4 x i1>}} %pair{0d}, 0
                        \\  %flags{0d} = extractvalue {{<4 x i32>, <4 x i1>}} %pair{0d}, 1
                        \\  %overflow{0d} = bitcast <4 x i1> %flags{0d} to i4
                        \\  %bad{0d} = icmp ne i4 %overflow{0d}, 0
                        \\  br i1 %bad{0d}, label %trap, label %ok{0d}
                        \\ok{0d}:
                        \\
                    , .{ i, if (signed) "s" else "u", op });
                },
            }
            try w.print(
                \\  %dst{0d} = inttoptr i64 %v{1d} to ptr
                \\  store <4 x i32> %vec{0d}, ptr %dst{0d}, align 1
                \\  %v{0d} = add i64 0, %v{1d}
                \\
            , .{ i, r.dst });
        },
        .register_stores => |s| {
            const regs = [_][]const u8{ "rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi", "r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15" };
            // One asm keeps the snapshot contiguous. The output accounts for
            // the RAX scratch used to capture RIP, without an input move.
            try w.print("  %v{d} = call i64 asm sideeffect \"", .{i});
            for (s.ops) |inst| switch (inst.op) {
                .storeq => |m| try w.print("movq %{s}, {d}(%{s});", .{ regs[m.reg], m.address.displacement, regs[s.base] }),
                .lea_rip => try w.writeAll("leaq (%rip), %rax;"),
                else => return error.UnsupportedInstruction,
            };
            try w.print("\", \"={{rax}},{{{s}}},~{{memory}}\"(i64 %v{d})\n", .{ regs[s.base], s.ptr });
        },
        else => return error.UnsupportedInstruction,
    }
}
