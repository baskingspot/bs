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

pub const Statement = enum { empty, addl };

fn literal(tree: Ast, token: Ast.TokenIndex) ![]const u8 {
    if (tree.tokenTag(token) != .string_literal) return error.UnsupportedAssembly;
    const text = tree.tokenSlice(token);
    return text[1 .. text.len - 1];
}

pub fn registerOutput(tree: Ast, node: Ast.full.Asm) bool {
    return node.outputs.len == 1 and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node.outputs[0]) + 2), "\"=r\"");
}

fn named(operand: []const u8, name: []const u8) bool {
    return !std.mem.eql(u8, name, "_") and operand.len == name.len + 3 and
        std.mem.startsWith(u8, operand, "%[") and operand[operand.len - 1] == ']' and
        std.mem.eql(u8, operand[2 .. operand.len - 1], name);
}

/// A single mov to an =r output. Null selects the sole register input.
pub fn move(tree: Ast, node: Ast.full.Asm, bits: u16) !?u64 {
    const suffix: u8 = switch (bits) {
        8 => 'b',
        16 => 'w',
        32 => 'l',
        64 => 'q',
        else => return error.UnsupportedAssembly,
    };
    if (node.ast.clobbers != .none) try checkClobbers(tree, node, &.{});
    const template = try literal(tree, tree.nodeMainToken(node.ast.template));
    const rest = std.mem.cutPrefix(u8, template, "mov") orelse return error.UnsupportedAssembly;
    const args = if (rest.len != 0 and rest[0] == suffix) rest[1..] else rest;
    if (args.len == 0 or args[0] != ' ') return error.UnsupportedAssembly;
    const parts = std.mem.cutScalar(u8, args, ',') orelse return error.UnsupportedAssembly;
    const dst = tree.tokenSlice(tree.nodeMainToken(node.outputs[0]));
    if (!named(std.mem.trim(u8, parts[1], " "), dst)) return error.UnsupportedAssembly;
    const src = std.mem.trim(u8, parts[0], " ");
    if (node.inputs.len == 1) {
        const token = tree.nodeMainToken(node.inputs[0]);
        const name = tree.tokenSlice(token);
        if (!std.mem.eql(u8, try literal(tree, token + 2), "r") or std.mem.eql(u8, name, dst) or !named(src, name)) return error.UnsupportedAssembly;
        return null;
    }
    if (node.inputs.len != 0 or src.len == 0 or src[0] != '$') return error.UnsupportedAssembly;
    const n = std.fmt.parseInt(i128, src[1..], 0) catch return error.UnsupportedAssembly;
    const limit = @as(i128, 1) << @intCast(bits);
    if (n < -@min(limit >> 1, 1 << 31) or n >= limit) return error.UnsupportedAssembly;
    return @intCast(n & (limit - 1));
}

// An empty template cannot define a fresh register. Choose a memory output
// and an input from the same alternative, checking even the unused columns.
fn emptyConstraints(output: ?[]const u8, input: ?[]const u8, register: bool) !void {
    if (output) |out| if (!std.mem.startsWith(u8, out, "=")) return error.UnsupportedAssembly;
    var outs = std.mem.splitScalar(u8, if (output) |out| out[1..] else "", ',');
    var ins = std.mem.splitScalar(u8, input orelse "", ',');
    var feasible = false;
    while (true) {
        const out = if (output != null) outs.next() else null;
        const in = if (input != null) ins.next() else null;
        if (out == null and in == null) break;
        if ((out == null) != (output == null) or (in == null) != (input == null)) return error.UnsupportedAssembly;
        const dst = try memoryClass(out orelse "m");
        const src = try memoryClass(in orelse "m");
        if (dst and (src or register)) feasible = true;
    }
    if (!feasible) return error.UnsupportedAssembly;
}

fn memoryClass(text: []const u8) !bool {
    if (std.mem.eql(u8, text, "m")) return true;
    if (std.mem.eql(u8, text, "r")) return false;
    return error.UnsupportedAssembly;
}

pub fn statement(tree: Ast, node: Ast.full.Asm, register: bool) !Statement {
    if (node.outputs.len > 1 or node.inputs.len > 1) return error.UnsupportedAssembly;
    const template = try literal(tree, tree.nodeMainToken(node.ast.template));
    const out = if (node.outputs.len == 1) tree.nodeMainToken(node.outputs[0]) else null;
    const in = if (node.inputs.len == 1) tree.nodeMainToken(node.inputs[0]) else null;
    if (template.len == 0) {
        if (node.volatile_token == null) return error.UnsupportedAssembly;
        if (node.ast.clobbers != .none) try checkClobbers(tree, node, &.{});
        try emptyConstraints(if (out) |t| try literal(tree, t + 2) else null, if (in) |t| try literal(tree, t + 2) else null, register);
        return .empty;
    }
    if (out == null or in == null or !register or
        !std.mem.eql(u8, try literal(tree, out.? + 2), "+r") or
        !std.mem.eql(u8, try literal(tree, in.? + 2), "r")) return error.UnsupportedAssembly;
    try checkClobbers(tree, node, &.{"flags"});
    const src = tree.tokenSlice(in.?);
    const dst = tree.tokenSlice(out.?);
    if (std.mem.eql(u8, src, dst) or std.mem.eql(u8, src, "_") or std.mem.eql(u8, dst, "_")) return error.UnsupportedAssembly;
    var rest = template;
    for ([_][]const u8{ "addl %[", src, "], %[", dst, "]" }) |part| {
        if (!std.mem.startsWith(u8, rest, part)) return error.UnsupportedAssembly;
        rest = rest[part.len..];
    }
    if (rest.len != 0) return error.UnsupportedAssembly;
    return .addl;
}

fn checkClobbers(tree: Ast, node: Ast.full.Asm, comptime required: []const []const u8) !void {
    // Only accept the literal clobber set. Never discard an expression that
    // would require comptime evaluation of std.lang.assembly.Clobbers.
    var buf: [2]Ast.Node.Index = undefined;
    const clobbers = tree.fullStructInit(&buf, node.ast.clobbers.unwrap() orelse return error.UnsupportedAssembly) orelse return error.UnsupportedAssembly;
    if (clobbers.ast.type_expr != .none or clobbers.ast.fields.len != required.len) return error.UnsupportedAssembly;
    if (required.len == 0) return;
    var seen: [required.len]bool = @splat(false);
    for (clobbers.ast.fields) |field| {
        const token = tree.nodeMainToken(field);
        if (tree.nodeTag(field) != .identifier or !std.mem.eql(u8, tree.tokenSlice(token), "true")) return error.UnsupportedAssembly;
        const index = try slot(required, tree.tokenSlice(token - 2));
        if (seen[index]) return error.UnsupportedAssembly;
        seen[index] = true;
    }
}

test "empty asm requires a common usable alternative" {
    const testing = std.testing;
    // Each bit names a column containing memory, independent of the parser.
    const forms = [_][]const u8{ "=r", "=m", "=r,r", "=m,r", "=r,m", "=m,m" };
    const memory = [_]u2{ 0, 1, 0, 1, 2, 3 };
    for (forms, memory) |out, dst| {
        for (forms, memory) |in, src| {
            for ([_]bool{ false, true }) |register| {
                const expected = out.len == in.len and (if (register) dst else dst & src) != 0;
                const actual = emptyConstraints(out, in[1..], register);
                if (expected) try actual else try testing.expectError(error.UnsupportedAssembly, actual);
            }
        }
    }
    for ([_][]const u8{ "m,r", "=m,", "=m,,r", "=m,x", "=m,=r", "=m\x00r" }) |bad| {
        try testing.expectError(error.UnsupportedAssembly, emptyConstraints(bad, null, true));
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
