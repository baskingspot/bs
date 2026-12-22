//! Keep the wide scan out of callers so LLVM can still inline comparisons.
const Prefix = @This();
const Writer = @import("std").Io.Writer;
const ir = @import("ir");
const byte_loop = @import("byte_loop");

scan: bool = false,
order: bool = false,

// Return whether the header needs an extra incoming index. A complete
// ordering branches to the original return blocks instead.
pub fn call(self: *Prefix, w: *Writer, f: ir.Function, p: byte_loop.Prefix, h: ir.Ref) !bool {
    const exits = p.order(f, h);
    self.scan = true;
    // Never load a descriptor on a zero-trip loop.
    try w.print(
        \\  %long{0d} = icmp uge i64 %v{1d}, {2d}
        \\  br i1 %long{0d}, label %fast{0d}, label %b{0d}
        \\fast{0d}:
        \\
    , .{ h, p.len, @as(u8, if (exits != null) 1 else 16) });
    if (p.indirect) {
        for ([_]ir.Ref{ p.rhs, p.limit }) |ref| {
            const l = f.values[ref].kind.load;
            try w.print(
                \\  %desc{0d} = inttoptr i64 %v{1d} to ptr
                \\  %member{0d} = getelementptr i8, ptr %desc{0d}, i64 {2d}
                \\  %operand{0d} = load i64, ptr %member{0d}, align 1
                \\
            , .{ ref, l.ptr, l.offset });
        }
    }
    const rhs: []const u8 = if (p.indirect) "operand" else "v";
    try w.print("  %common{0d} = call i64 @llvm.umin.i64(i64 %v{1d}, i64 %{2s}{3d})\n", .{ h, p.len, rhs, p.limit });
    if (exits) |e| {
        self.order = true;
        try w.print(
            \\  %order{0d} = call i32 @"bs2:order"(i64 %v{1d}, i64 %{2s}{3d}, i64 %common{0d}, i64 %v{4d})
            \\  %less{0d} = icmp slt i32 %order{0d}, 0
            \\  br i1 %less{0d}, label %b{5d}, label %rest{0d}
            \\rest{0d}:
            \\  %greater{0d} = icmp sgt i32 %order{0d}, 0
            \\  br i1 %greater{0d}, label %b{6d}, label %b{7d}
            \\
        , .{ h, p.lhs, rhs, p.rhs, p.len, e.less, e.greater, e.equal });
        return false;
    }
    try w.print(
        \\  %skip{0d} = call i64 @"bs2:prefix"(i64 %v{1d}, i64 %{2s}{3d}, i64 %common{0d})
        \\  br label %b{0d}
        \\
    , .{ h, p.lhs, rhs, p.rhs });
    return true;
}

// Don't speculate past either initial page, even on an early mismatch.
const page_span =
    \\  %loA = and i64 %a, 4095
    \\  %loB = and i64 %b, 4095
    \\  %roomA = sub i64 4096, %loA
    \\  %roomB = sub i64 4096, %loB
    \\  %room = call i64 @llvm.umin.i64(i64 %roomA, i64 %roomB)
    \\  %span = call i64 @llvm.umin.i64(i64 %room, i64 %common)
    \\  %pa = inttoptr i64 %a to ptr
    \\  %pb = inttoptr i64 %b to ptr
    \\
;

pub fn emit(self: Prefix, w: *Writer) !void {
    if (!self.scan) return;
    try w.writeAll("define private i64 @\"bs2:prefix\"(i64 %a, i64 %b, i64 %common) {\nentry:\n" ++ page_span ++
        \\  br label %scan
        \\scan:
        \\  %pos = phi i64 [ 0, %entry ], [ %next, %chunk ]
        \\  %next = add nuw i64 %pos, 16
        \\  %full = icmp ule i64 %next, %span
        \\  br i1 %full, label %chunk, label %tail
        \\chunk:
        \\  %atA = getelementptr i8, ptr %pa, i64 %pos
        \\  %atB = getelementptr i8, ptr %pb, i64 %pos
        \\  %bytesA = load <16 x i8>, ptr %atA, align 1
        \\  %bytesB = load <16 x i8>, ptr %atB, align 1
        \\  %diff = icmp ne <16 x i8> %bytesA, %bytesB
        \\  %lanes = freeze <16 x i1> %diff
        \\  %bits = bitcast <16 x i1> %lanes to i16
        \\  %same = icmp eq i16 %bits, 0
        \\  br i1 %same, label %scan, label %unequal
        \\unequal:
        \\  %lane = call i16 @llvm.cttz.i16(i16 %bits, i1 true)
        \\  %extra = zext i16 %lane to i64
        \\  %stop = add nuw i64 %pos, %extra
        \\  ret i64 %stop
        \\tail:
        \\  ret i64 %pos
        \\}
        \\
    );
    if (!self.order) return;
    // The first and last words cover 4..8 bytes. Compare the last only
    // when the first matches, so overlap cannot affect the answer.
    try w.writeAll("define private i32 @\"bs2:order\"(i64 %a, i64 %b, i64 %common, i64 %len) noinline {\nentry:\n" ++ page_span ++
        \\  %covers = icmp eq i64 %span, %len
        \\  %offset = sub i64 %len, 4
        \\  %short = icmp ule i64 %offset, 4
        \\  %words = and i1 %covers, %short
        \\  br i1 %words, label %small, label %large
        \\small:
        \\  %la = getelementptr i8, ptr %pa, i64 %offset
        \\  %lb = getelementptr i8, ptr %pb, i64 %offset
        \\  %va = load <4 x i8>, ptr %pa, align 1
        \\  %vb = load <4 x i8>, ptr %pb, align 1
        \\  %wa = load <4 x i8>, ptr %la, align 1
        \\  %wb = load <4 x i8>, ptr %lb, align 1
        \\  %fa = freeze <4 x i8> %va
        \\  %fb = freeze <4 x i8> %vb
        \\  %ga = freeze <4 x i8> %wa
        \\  %gb = freeze <4 x i8> %wb
        \\  %a0 = bitcast <4 x i8> %fa to i32
        \\  %b0 = bitcast <4 x i8> %fb to i32
        \\  %a1 = bitcast <4 x i8> %ga to i32
        \\  %b1 = bitcast <4 x i8> %gb to i32
        \\  %same = icmp eq i32 %a0, %b0
        \\  %left = select i1 %same, i32 %a1, i32 %a0
        \\  %right = select i1 %same, i32 %b1, i32 %b0
        \\  %ar = call i32 @llvm.bswap.i32(i32 %left)
        \\  %br = call i32 @llvm.bswap.i32(i32 %right)
        \\  %lt = icmp ult i32 %ar, %br
        \\  %gt = icmp ugt i32 %ar, %br
        \\  %li = zext i1 %lt to i32
        \\  %gi = zext i1 %gt to i32
        \\  %d = sub i32 %gi, %li
        \\  ret i32 %d
        \\large:
        \\  %skip = call i64 @"bs2:prefix"(i64 %a, i64 %b, i64 %common)
        \\  %invA = xor i64 %a, -1
        \\  %invB = xor i64 %b, -1
        \\  %last = call i64 @llvm.umin.i64(i64 %invA, i64 %invB)
        \\  %cap = call i64 @llvm.uadd.sat.i64(i64 %last, i64 1)
        \\  %bound = call i64 @llvm.umin.i64(i64 %common, i64 %cap)
        \\  br label %tail
        \\tail:
        \\  %i = phi i64 [ %skip, %large ], [ %next, %read ]
        \\  %done = icmp eq i64 %i, %bound
        \\  br i1 %done, label %end, label %read
        \\read:
        \\  %p = getelementptr i8, ptr %pa, i64 %i
        \\  %q = getelementptr i8, ptr %pb, i64 %i
        \\  %x = load i8, ptr %p
        \\  %y = load i8, ptr %q
        \\  %eq = icmp eq i8 %x, %y
        \\  %next = add nuw i64 %i, 1
        \\  br i1 %eq, label %tail, label %result
        \\result:
        \\  %l = zext i8 %x to i32
        \\  %r = zext i8 %y to i32
        \\  %diff = sub i32 %l, %r
        \\  ret i32 %diff
        \\end:
        \\  %ok = icmp eq i64 %len, %bound
        \\  br i1 %ok, label %equal, label %trap
        \\equal:
        \\  ret i32 0
        \\trap:
        \\  call void @llvm.trap()
        \\  unreachable
        \\}
        \\
    );
}
