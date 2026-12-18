//! Plain Zig 0.17.1 subscripts. Sema resolves the base type, result type
//! and bounds. AstGen requests a reference to the base in all cases.

const testing = @import("std").testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;
const Inst = Zir.Inst;

/// Borrow AstGen's operand layout: `lhs` is the base, `rhs` the index.
/// `elem_ptr_load` reads a value; `elem_ptr_node` produces an address.
/// `slice_length` fuses `a[start..][0..len]` into one instruction.
pub const Operands = union(enum) {
    elem_ptr_load: Inst.Bin,
    elem_ptr_node: Inst.Bin,
    slice_start: Inst.SliceStart,
    slice_end: Inst.SliceEnd,
    slice_sentinel: Inst.SliceSentinel,
    slice_length: Inst.SliceLength,
};

/// Read one valid ZIR instruction without following refs or coercions.
/// Returns null for other instructions, including fused sentinel slices
/// and the element operations used by `for`.
pub fn read(zir: *const Zir, inst: Inst.Index) ?Operands {
    const i = @backingInt(inst);
    const data = zir.instructions.items(.data);
    return switch (zir.instructions.items(.tag)[i]) {
        .elem_ptr_load => .{ .elem_ptr_load = zir.extraData(Inst.Bin, data[i].pl_node.payload_index).data },
        .elem_ptr_node => .{ .elem_ptr_node = zir.extraData(Inst.Bin, data[i].pl_node.payload_index).data },
        .slice_start => .{ .slice_start = zir.extraData(Inst.SliceStart, data[i].pl_node.payload_index).data },
        .slice_end => .{ .slice_end = zir.extraData(Inst.SliceEnd, data[i].pl_node.payload_index).data },
        .slice_sentinel => .{ .slice_sentinel = zir.extraData(Inst.SliceSentinel, data[i].pl_node.payload_index).data },
        .slice_length => blk: {
            const slice = zir.extraData(Inst.SliceLength, data[i].pl_node.payload_index).data;
            if (slice.sentinel != .none) return null;
            break :blk .{ .slice_length = slice };
        },
        else => null,
    };
}

fn expectName(zir: *const Zir, ref: Inst.Ref, tag: Inst.Tag, name: []const u8) !void {
    const i = @backingInt(ref.toIndex().?);
    try testing.expectEqual(tag, zir.instructions.items(.tag)[i]);
    try testing.expectEqualStrings(name, zir.instructions.items(.data)[i].str_tok.get(zir.*));
}

test "Zig 0.17.1 AstGen preserves base, index and slice bounds" {
    const source =
        \\var a: [8]u8 = undefined;
        \\var slice: []u8 = undefined;
        \\const i = 2;
        \\const start = 3;
        \\const end = 7;
        \\const n = 5;
        \\const av = a[i];
        \\const ar = &a[i];
        \\const sv = slice[i];
        \\const sr = &slice[i];
        \\const range = a[start..end];
        \\const tail = a[start..];
        \\const prefix = slice[0..n];
    ;
    var zir = try lower(source);
    defer zir.deinit(testing.allocator);
    const decls = zir.getStructDecl(.main_struct_inst).decls;
    for (decls[6..10], 0..) |decl, i| {
        const operands = read(&zir, initializer(&zir, decl)).?;
        const bin = if (i % 2 == 0) operands.elem_ptr_load else operands.elem_ptr_node;
        try expectName(&zir, bin.lhs, .decl_ref, if (i < 2) "a" else "slice");
        try expectName(&zir, bin.rhs, .decl_val, "i");
    }
    const range = read(&zir, initializer(&zir, decls[10])).?.slice_end;
    try expectName(&zir, range.lhs, .decl_ref, "a");
    try expectName(&zir, range.start, .decl_val, "start");
    try expectName(&zir, range.end, .decl_val, "end");
    const tail = read(&zir, initializer(&zir, decls[11])).?.slice_start;
    try expectName(&zir, tail.lhs, .decl_ref, "a");
    try expectName(&zir, tail.start, .decl_val, "start");
    const prefix = read(&zir, initializer(&zir, decls[12])).?.slice_end;
    try expectName(&zir, prefix.lhs, .decl_ref, "slice");
    try testing.expectEqual(Inst.Ref.zero, prefix.start);
    try expectName(&zir, prefix.end, .decl_val, "n");
}

test "explicit sentinel operands survive decoding; fused sentinel slices remain unsupported" {
    var zir = try lower(
        \\var a: [8]u8 = undefined;
        \\const sentinel = a[1..4 :0];
        \\const fused = a[2..][0..3 :0];
        \\const len = a.len;
        \\const address = &a[1..4];
    );
    defer zir.deinit(testing.allocator);
    const decls = zir.getStructDecl(.main_struct_inst).decls;
    const range = read(&zir, initializer(&zir, decls[1])).?.slice_sentinel;
    try testing.expectEqual(Inst.Ref.one, range.start);
    try testing.expectEqual(Inst.Ref.zero, range.sentinel);
    for (decls[2..], [_]Inst.Tag{ .slice_length, .field_ptr_load, .ref }) |decl, tag| {
        const inst = initializer(&zir, decl);
        try testing.expectEqual(tag, zir.instructions.items(.tag)[@backingInt(inst)]);
        try testing.expect(read(&zir, inst) == null);
    }
}

fn lower(source: [:0]const u8) !Zir {
    const gpa = testing.allocator;
    var tree = try frontend.Ast.parse(gpa, source, .{ .language = .zig_0_17 });
    defer tree.deinit(gpa);
    try testing.expectEqual(0, tree.errors.len);
    var zir = try frontend.AstGen.generate(gpa, tree);
    errdefer zir.deinit(gpa);
    try testing.expect(!zir.hasCompileErrors());
    return zir;
}

fn initializer(zir: *const Zir, decl: Inst.Index) Inst.Index {
    const body = zir.getDeclaration(decl).value_body.?;
    return zir.instructions.items(.data)[@backingInt(body[body.len - 1])].@"break".operand.toIndex().?;
}
