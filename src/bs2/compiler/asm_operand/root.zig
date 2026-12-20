//! Language checks precede target-specific constraint and template decoding.
//! Operands borrow AstGen's ZIR. The caller resolves named storage and types.

const std = @import("std");

const frontend = @import("frontend");
const Ast = frontend.Ast;
const Zir = frontend.Zir;
const Inst = Zir.Inst;

pub const Output = union(enum) {
    constant: ?Inst.Ref,
    named: Inst.Ref,
    typed: Inst.Ref,
    unknown,
};

pub fn output(zir: *const Zir, ref: Inst.Ref, is_type: bool) Output {
    if (is_type) return .{ .typed = ref };
    const i = ref.toIndex() orelse return .unknown;
    const inst = zir.instructions.get(@backingInt(i));
    return switch (inst.tag) {
        .ref, .make_ptr_const => blk: {
            // Zig checks the output type before rejecting const storage.
            const base = if (inst.tag == .ref) inst.data.un_tok.operand else inst.data.un_node.operand;
            const index = base.toIndex() orelse break :blk .{ .constant = null };
            const value = zir.instructions.get(@backingInt(index));
            break :blk .{ .constant = switch (value.tag) {
                .as_node => zir.extraData(Inst.As, value.data.pl_node.payload_index).data.dest_type,
                .alloc => value.data.un_node.operand,
                else => null,
            } };
        },
        .decl_ref => .{ .named = ref },
        .alloc_mut => .{ .typed = inst.data.un_node.operand },
        else => .unknown,
    };
}

pub fn outputSpan(tree: Ast, node: Ast.Node.Index) Ast.Span {
    const ty, const end = tree.nodeData(node).opt_node_and_token;
    return if (ty.unwrap()) |t| tree.nodeToSpan(t) else tree.tokenToSpan(end - 1);
}

/// A load from a comptime variable is a value, not an escaping address.
pub fn comptimePointer(zir: *const Zir, ref: Inst.Ref) ?Ast.Node.Offset {
    const i = ref.toIndex() orelse return null;
    const inst = zir.instructions.get(@backingInt(i));
    return if (inst.tag == .alloc_comptime_mut) inst.data.un_node.src_node else null;
}

test "asm distinguishes a comptime value from its address and a result from storage" {
    const gpa = std.testing.allocator;
    var tree = try Ast.parse(gpa,
        \\fn f() void {
        \\    comptime var x: u32 = 1;
        \\    const y: u32 = 2;
        \\    var z: u32 = 3;
        \\    asm volatile ("" : [a] "=r" (y), [b] "=r" (z) : [c] "r" (x), [d] "r" (&x));
        \\}
    , .{ .language = .zig_0_17 });
    defer tree.deinit(gpa);
    var zir = try frontend.AstGen.generate(gpa, tree);
    defer zir.deinit(gpa);
    try std.testing.expect(!zir.hasCompileErrors());
    for (zir.instructions.items(.tag), zir.instructions.items(.data)) |tag, data| {
        if (tag != .extended or data.extended.opcode != .@"asm") continue;
        const extra = zir.extraData(Inst.Asm, data.extended.operand);
        const a = zir.extraData(Inst.Asm.Output, extra.end);
        const b = zir.extraData(Inst.Asm.Output, a.end);
        const c = zir.extraData(Inst.Asm.Input, b.end);
        const d = zir.extraData(Inst.Asm.Input, c.end);
        try std.testing.expect(output(&zir, a.data.operand, false) == .constant);
        try std.testing.expectEqual(Inst.Ref.u32_type, output(&zir, b.data.operand, false).typed);
        try std.testing.expectEqual(Inst.Ref.u16_type, output(&zir, .u16_type, true).typed);
        try std.testing.expect(comptimePointer(&zir, c.data.operand) == null);
        try std.testing.expect(comptimePointer(&zir, d.data.operand) != null);
        return;
    }
    return error.MissingAssembly;
}
