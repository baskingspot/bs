//! Decode literal x86_64 Linux assembly constraints in successful AstGen
//! input. The caller checks operand types and evaluates inputs in source order.

const std = @import("std");

const Ast = @import("frontend").Ast;

const registers = [_][]const u8{ "\"{rax}\"", "\"{rdi}\"", "\"{rsi}\"", "\"{rdx}\"", "\"{r10}\"", "\"{r8}\"", "\"{r9}\"" };
pub const max_inputs = registers.len;

fn slot(options: []const []const u8, name: []const u8) !usize {
    for (options, 0..) |option, index| if (std.mem.eql(u8, option, name)) return index;
    return error.UnsupportedAssembly;
}

/// Return the register slot for each input. Only the first inputs.len
/// entries are defined. Match whole tokens: ZIR strings can hide a NUL suffix.
pub fn decode(tree: Ast, node: Ast.full.Asm) ![max_inputs]usize {
    if (node.volatile_token == null or node.outputs.len != 1 or
        node.inputs.len == 0 or node.inputs.len > max_inputs or
        !std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node.ast.template)), "\"syscall\"") or
        !std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node.outputs[0]) + 2), "\"={rax}\"")) return error.UnsupportedAssembly;

    try checkClobbers(tree, node, &.{ "rcx", "r11", "memory" });
    var slots: [max_inputs]usize = undefined;
    for (node.inputs, 0..) |item, index| {
        const constraint = tree.tokenSlice(tree.nodeMainToken(item) + 2);
        const reg = try slot(registers[0..node.inputs.len], constraint);
        if (std.mem.findScalar(usize, slots[0..index], reg) != null) return error.UnsupportedAssembly;
        slots[index] = reg;
    }
    return slots;
}

/// The rotations and self-exchange are Valgrind's x86_64 client request ABI.
pub fn clientRequest(tree: Ast, node: Ast.full.Asm) !void {
    if (node.volatile_token == null or node.outputs.len != 1 or node.inputs.len != 2 or
        !std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node.outputs[0]) + 2), "\"={rdx}\"") or
        !std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node.inputs[0]) + 2), registers[0]) or
        !std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node.inputs[1]) + 2), registers[3])) return error.UnsupportedAssembly;

    const template = node.ast.template;
    if (tree.nodeTag(template) != .multiline_string_literal) return error.UnsupportedAssembly;
    const lines = [_][]const u8{
        "rolq  $3,    %%rdi ; rolq $13, %%rdi",
        "rolq  $61,   %%rdi ; rolq $51, %%rdi",
        "xchgq %%rbx, %%rbx",
    };
    const first = tree.firstToken(template);
    if (tree.lastToken(template) - first + 1 != lines.len) return error.UnsupportedAssembly;
    for (lines, first..) |line, token| {
        const text = tree.tokenSlice(@intCast(token))[2..];
        if (!std.mem.eql(u8, std.mem.trim(u8, text, " \t\r\n"), line)) return error.UnsupportedAssembly;
    }
    try checkClobbers(tree, node, &.{"memory"});
}

fn checkClobbers(tree: Ast, node: Ast.full.Asm, comptime required: []const []const u8) !void {
    // Only accept the literal clobber set. Never discard an expression that
    // would require comptime evaluation of std.lang.assembly.Clobbers.
    var buf: [2]Ast.Node.Index = undefined;
    const clobbers = tree.fullStructInit(&buf, node.ast.clobbers.unwrap() orelse return error.UnsupportedAssembly) orelse return error.UnsupportedAssembly;
    if (clobbers.ast.type_expr != .none or clobbers.ast.fields.len != required.len) return error.UnsupportedAssembly;
    var seen: [required.len]bool = @splat(false);
    for (clobbers.ast.fields) |field| {
        const token = tree.nodeMainToken(field);
        if (tree.nodeTag(field) != .identifier or !std.mem.eql(u8, tree.tokenSlice(token), "true")) return error.UnsupportedAssembly;
        const index = try slot(required, tree.tokenSlice(token - 2));
        if (seen[index]) return error.UnsupportedAssembly;
        seen[index] = true;
    }
}

test "fourth argument is r10, not the SysV rcx or another argument" {
    const testing = std.testing;
    inline for (.{ "r10", "rcx", "rdx", "r8", "r10}\\x00{" }, 0..) |reg, i| {
        const source = "fn f() u64 { return asm volatile (\"syscall\" : [o] \"={rax}\" (-> u64) : " ++
            "[a] \"{" ++ reg ++ "}\" (1), [b] \"{rdx}\" (2), [c] \"{rax}\" (3), [d] \"{rdi}\" (4), [e] \"{rsi}\" (5)" ++
            " : .{ .memory = true, .r11 = true, .rcx = true }); }";
        var tree = try Ast.parse(testing.allocator, source, .{ .language = .zig_0_17 });
        defer tree.deinit(testing.allocator);
        try testing.expectEqual(0, tree.errors.len);
        const node = for (0..tree.nodes.len) |n| {
            if (tree.fullAsm(@fromBackingInt(@intCast(n)))) |node| break node;
        } else return error.MissingAssembly;
        if (i == 0) {
            const slots = try decode(tree, node);
            try testing.expectEqualSlices(usize, &.{ 4, 3, 0, 1, 2 }, slots[0..node.inputs.len]);
        } else try testing.expectError(error.UnsupportedAssembly, decode(tree, node));
    }
}
