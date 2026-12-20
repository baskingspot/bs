//! Decode literal x86_64 Linux assembly constraints in successful AstGen
//! input. The caller checks operand types and evaluates inputs in source order.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Ast = @import("frontend").Ast;
const Naked = @import("ir").Naked;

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
        const register = try slot(registers[0..node.inputs.len], constraint);
        if (std.mem.findScalar(usize, slots[0..index], register) != null) return error.UnsupportedAssembly;
        slots[index] = register;
    }
    return slots;
}

pub fn cpuid(tree: Ast, node: Ast.full.Asm) !struct { outputs: [4]usize, inputs: [2]usize } {
    if (node.volatile_token == null or node.ast.clobbers != .none or node.outputs.len != 4 or node.inputs.len != 2 or
        !std.mem.eql(u8, try literal(tree, tree.nodeMainToken(node.ast.template)), "cpuid")) return error.UnsupportedAssembly;
    var outputs: [4]usize = undefined;
    for (node.outputs, 0..) |item, i| {
        const index = try slot(&.{ "={eax}", "={ebx}", "={ecx}", "={edx}" }, try literal(tree, tree.nodeMainToken(item) + 2));
        if (std.mem.findScalar(usize, outputs[0..i], index) != null) return error.UnsupportedAssembly;
        outputs[i] = index;
    }
    var inputs: [2]usize = undefined;
    for (node.inputs, &inputs) |item, *index| index.* = try slot(&.{ "{eax}", "{ecx}" }, try literal(tree, tree.nodeMainToken(item) + 2));
    if (inputs[0] == inputs[1]) return error.UnsupportedAssembly;
    return .{ .outputs = outputs, .inputs = inputs };
}

fn immediateEax(line: []const u8) !u32 {
    const args = std.mem.cutPrefix(u8, line, "movl $") orelse return error.UnsupportedAssembly;
    const n = std.mem.cutSuffix(u8, args, ", %%eax") orelse return error.UnsupportedAssembly;
    const hex = std.mem.startsWith(u8, n, "0x");
    if (!hex and n.len > 1 and n[0] == '0') return error.UnsupportedAssembly;
    const digits = if (hex) n[2..] else n;
    for (digits) |c| if (!std.ascii.isHex(c)) return error.UnsupportedAssembly;
    return std.fmt.parseInt(u32, digits, if (hex) 16 else 10) catch error.UnsupportedAssembly;
}

/// Two syscalls in one volatile template. The second inherits RSI and clears RDI.
pub fn pair(tree: Ast, node: Ast.full.Asm) !struct { first: u32, second: u32, slots: [2]usize } {
    const template = node.ast.template;
    if (node.volatile_token == null or node.outputs.len != 0 or node.inputs.len != 2 or
        node.ast.clobbers != .none or tree.nodeTag(template) != .multiline_string_literal) return error.UnsupportedAssembly;
    const first = tree.firstToken(template);
    var lines: [5][]const u8 = undefined;
    if (tree.lastToken(template) - first + 1 != lines.len) return error.UnsupportedAssembly;
    for (&lines, first..) |*line, token| {
        const text = tree.tokenSlice(@intCast(token))[2..];
        const end = std.mem.findScalar(u8, text, '#') orelse text.len;
        line.* = std.mem.trim(u8, text[0..end], " \t\r\n");
    }
    if (!std.mem.eql(u8, lines[1], "syscall") or !std.mem.eql(u8, lines[3], "xor %%rdi, %%rdi") or
        !std.mem.eql(u8, lines[4], "syscall")) return error.UnsupportedAssembly;
    var slots: [2]usize = undefined;
    for (node.inputs, &slots) |item, *index| index.* = try slot(registers[1..3], tree.tokenSlice(tree.nodeMainToken(item) + 2));
    if (slots[0] == slots[1]) return error.UnsupportedAssembly;
    return .{ .first = try immediateEax(lines[0]), .second = try immediateEax(lines[2]), .slots = slots };
}

/// The rotations and self-exchange are Valgrind's x86_64 client request ABI.
pub fn clientRequest(tree: Ast, node: Ast.full.Asm) !void {
    if (node.volatile_token == null or node.outputs.len != 1 or node.inputs.len != 2 or
        !std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node.outputs[0]) + 2), "\"={rdx}\"") or
        !std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node.inputs[0]) + 2), registers[0]) or
        !std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node.inputs[1]) + 2), registers[3])) return error.UnsupportedAssembly;

    try checkLines(tree, node.ast.template, &.{
        "rolq  $3,    %%rdi ; rolq $13, %%rdi",
        "rolq  $61,   %%rdi ; rolq $51, %%rdi",
        "xchgq %%rbx, %%rbx",
    });
    try checkClobbers(tree, node, &.{"memory"});
}

pub fn xcr0(tree: Ast, node: Ast.full.Asm) !void {
    if (node.volatile_token == null or node.outputs.len != 1 or node.inputs.len != 0 or
        !std.mem.eql(u8, try literal(tree, tree.nodeMainToken(node.outputs[0]) + 2), "={eax}")) return error.UnsupportedAssembly;
    try checkLines(tree, node.ast.template, &.{ "xor %%ecx, %%ecx", "xgetbv" });
    try checkClobbers(tree, node, &.{ "ecx", "edx" });
}

fn checkLines(tree: Ast, template: Ast.Node.Index, lines: []const []const u8) !void {
    if (tree.nodeTag(template) != .multiline_string_literal) return error.UnsupportedAssembly;
    const first = tree.firstToken(template);
    if (tree.lastToken(template) - first + 1 != lines.len) return error.UnsupportedAssembly;
    for (lines, first..) |line, token| {
        const text = tree.tokenSlice(@intCast(token))[2..];
        if (!std.mem.eql(u8, std.mem.trim(u8, text, " \t\r\n"), line)) return error.UnsupportedAssembly;
    }
}

pub const Statement = enum { empty, pause, addl };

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

pub const Move = union(enum) { immediate: u64, input, fs_zero };

fn reg(text: []const u8, wide: bool) !Naked.Reg {
    const q = [_][]const u8{ "rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi", "r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15" };
    const l = [_][]const u8{ "eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi", "r8d", "r9d", "r10d", "r11d", "r12d", "r13d", "r14d", "r15d" };
    const name = std.mem.cutPrefix(u8, text, "%%") orelse return error.UnsupportedAssembly;
    return @intCast(try slot(if (wide) &q else &l, name));
}

fn decimal(comptime T: type, text: []const u8) !T {
    const digits = std.mem.cutPrefix(u8, text, "-") orelse text;
    if (digits.len > 1 and digits[0] == '0') return error.UnsupportedAssembly;
    for (digits) |c| if (!std.ascii.isDigit(c)) return error.UnsupportedAssembly;
    return std.fmt.parseInt(T, text, 10) catch error.UnsupportedAssembly;
}

fn address(text: []const u8) !Naked.Address {
    const parts = std.mem.cutScalar(u8, text, '(') orelse return error.UnsupportedAssembly;
    const base = std.mem.cutSuffix(u8, parts[1], ")") orelse return error.UnsupportedAssembly;
    const offset = parts[0];
    const displacement: i32 = if (std.mem.cutPrefix(u8, offset, "0x")) |digits| blk: {
        for (digits) |c| if (!std.ascii.isHex(c)) return error.UnsupportedAssembly;
        break :blk std.fmt.parseInt(i32, digits, 16) catch return error.UnsupportedAssembly;
    } else if (offset.len == 0) 0 else try decimal(i32, offset);
    return .{ .base = try reg(base, true), .displacement = displacement };
}

/// Framed asm may bind a caller-saved base, store GPRs and capture the next PC.
pub fn registerStores(arena: Allocator, tree: Ast, node: Ast.full.Asm, template: []const u8, size: u32) !struct { base: Naked.Reg, ops: []const Naked } {
    if (node.volatile_token == null) return error.UnsupportedAssembly;
    const constraint = try literal(tree, tree.nodeMainToken(node.inputs[0]) + 2);
    const names = [_][]const u8{ "{rcx}", "{rdx}", "{rsi}", "{rdi}", "{r8}", "{r9}", "{r10}", "{r11}" };
    const ids = [_]Naked.Reg{ 1, 2, 6, 7, 8, 9, 10, 11 };
    const base = ids[try slot(&names, constraint)];
    var ops: std.ArrayList(Naked) = .empty;
    try naked(arena, &ops, tree, node, template, null, 0);
    var stores = false;
    var scratch = false;
    for (ops.items) |inst| switch (inst.op) {
        .storeq => |m| {
            const d = m.address.displacement;
            if (m.address.base != base or d < 0 or @as(u32, @intCast(d)) + 8 > size) return error.UnsupportedAssembly;
            stores = true;
        },
        .lea_rip => |dst| {
            if (dst != 0) return error.UnsupportedAssembly;
            scratch = true;
        },
        else => return error.UnsupportedAssembly,
    };
    if (!stores) return error.UnsupportedAssembly;
    if (scratch) try checkClobbers(tree, node, &.{ "rax", "memory" }) else try checkClobbers(tree, node, &.{"memory"});
    return .{ .base = base, .ops = ops.items };
}

/// Resolve numeric forward references within one template, before it leaves Sema.
pub fn naked(arena: Allocator, ops: *std.ArrayList(Naked), tree: Ast, node: Ast.full.Asm, template: []const u8, input: ?u32, line: u32) !void {
    if (std.mem.findScalar(u8, template, 0) != null) return error.UnsupportedAssembly;
    const start = ops.items.len;
    var used = false;
    var lines = std.mem.tokenizeScalar(u8, template, '\n');
    while (lines.next()) |raw| {
        const code = if (std.mem.cut(u8, raw, "//")) |parts| parts[0] else raw;
        var statements = std.mem.tokenizeScalar(u8, code, ';');
        while (statements.next()) |stmt| {
            const text = std.mem.trim(u8, stmt, " \t\r");
            if (text.len == 0) continue;
            const op = try nakedInstruction(tree, node, text, input, &used);
            try ops.append(arena, .{ .line = line, .op = op });
        }
    }
    if (input != null and !used) return error.UnsupportedAssembly;
    var next: [10]?usize = @splat(null);
    var i = ops.items.len;
    while (i > start) {
        i -= 1;
        switch (ops.items[i].op) {
            .label => |id| next[id] = i,
            .jz => |*id| id.* = next[id.*] orelse return error.UnsupportedAssembly,
            else => {},
        }
    }
}

fn nakedInstruction(tree: Ast, node: Ast.full.Asm, line: []const u8, input: ?u32, used: *bool) !Naked.Op {
    if (std.mem.eql(u8, line, "syscall")) return .syscall;
    if (std.mem.eql(u8, line, "ret") or std.mem.eql(u8, line, "retq")) return .ret;
    if (std.mem.eql(u8, line, "ud2")) return .ud2;
    if (line.len == 2 and std.ascii.isDigit(line[0]) and line[1] == ':') return .{ .label = line[0] - '0' };
    const end = std.mem.findAny(u8, line, " \t") orelse return error.UnsupportedAssembly;
    const args = std.mem.trimStart(u8, line[end..], " \t");
    if (std.mem.eql(u8, line[0..end], ".cfi_undefined") and std.mem.eql(u8, args, "%%rip")) return .undefined_rip;
    const Tag = enum { movl, movq, leaq, andq, subq, testq, xorl, jz, popq, callq };
    const tag = std.meta.stringToEnum(Tag, line[0..end]) orelse return error.UnsupportedAssembly;
    switch (tag) {
        .popq => return .{ .popq = try reg(args, true) },
        .callq => return .{ .callq = try reg(std.mem.cutPrefix(u8, args, "*") orelse return error.UnsupportedAssembly, true) },
        .jz => {
            if (args.len != 2 or !std.ascii.isDigit(args[0]) or args[1] != 'f') return error.UnsupportedAssembly;
            return .{ .jz = args[0] - '0' };
        },
        else => {},
    }
    const parts = std.mem.cutScalar(u8, args, ',') orelse return error.UnsupportedAssembly;
    const src = std.mem.trimEnd(u8, parts[0], " \t");
    const dst = std.mem.trimStart(u8, parts[1], " \t");
    switch (tag) {
        .leaq => {
            if (!std.mem.eql(u8, src, "(%%rip)")) return error.UnsupportedAssembly;
            return .{ .lea_rip = try reg(dst, true) };
        },
        .movq => {
            if (std.mem.endsWith(u8, src, ")")) return .{ .loadq = .{ .address = try address(src), .reg = try reg(dst, true) } };
            if (std.mem.endsWith(u8, dst, ")")) return .{ .storeq = .{ .address = try address(dst), .reg = try reg(src, true) } };
            return .{ .movq = .{ .src = try reg(src, true), .dst = try reg(dst, true) } };
        },
        .testq => return .{ .testq = .{ .src = try reg(src, true), .dst = try reg(dst, true) } },
        .xorl => return .{ .xorl = .{ .src = try reg(src, false), .dst = try reg(dst, false) } },
        .movl => {
            if (std.mem.startsWith(u8, src, "%%")) return .{ .movl_reg = .{ .src = try reg(src, false), .dst = try reg(dst, false) } };
            const value: i32 = if (std.mem.cutPrefix(u8, src, "$")) |text| try decimal(i32, text) else blk: {
                const bits = input orelse return error.UnsupportedAssembly;
                const token = tree.nodeMainToken(node.inputs[0]);
                if (!std.mem.eql(u8, try literal(tree, token + 2), "i") or !named(src, tree.tokenSlice(token))) return error.UnsupportedAssembly;
                used.* = true;
                break :blk @bitCast(bits);
            };
            return .{ .movl = .{ .dst = try reg(dst, false), .value = value } };
        },
        inline .andq, .subq => |op| return @unionInit(Naked.Op, @tagName(op), .{
            .dst = try reg(dst, true),
            .value = try decimal(i32, std.mem.cutPrefix(u8, src, "$") orelse return error.UnsupportedAssembly),
        }),
        else => unreachable,
    }
}

/// A single mov to an =r output.
pub fn move(tree: Ast, node: Ast.full.Asm, bits: u16) !Move {
    const suffix: u8 = switch (bits) {
        8 => 'b',
        16 => 'w',
        32 => 'l',
        64 => 'q',
        else => return error.UnsupportedAssembly,
    };
    if (node.ast.clobbers != .none) try checkClobbers(tree, node, &.{});
    const text = node.ast.template;
    const template = if (tree.nodeTag(text) == .multiline_string_literal) blk: {
        if (tree.firstToken(text) != tree.lastToken(text)) return error.UnsupportedAssembly;
        break :blk std.mem.trim(u8, tree.tokenSlice(tree.firstToken(text))[2..], " \t\r\n");
    } else try literal(tree, tree.nodeMainToken(text));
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
        return .input;
    }
    if (node.inputs.len != 0) return error.UnsupportedAssembly;
    if (bits == 64 and std.mem.eql(u8, src, "%%fs:0")) return .fs_zero;
    if (src.len == 0 or src[0] != '$') return error.UnsupportedAssembly;
    const n = std.fmt.parseInt(i128, src[1..], 0) catch return error.UnsupportedAssembly;
    const limit = @as(i128, 1) << @intCast(bits);
    if (n < -@min(limit >> 1, 1 << 31) or n >= limit) return error.UnsupportedAssembly;
    return .{ .immediate = @intCast(n & (limit - 1)) };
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
    // Adjacent classes share one alternative. Either order permits memory
    // even when the evaluated operand cannot supply a general register.
    if (std.mem.eql(u8, text, "m") or std.mem.eql(u8, text, "rm") or std.mem.eql(u8, text, "mr")) return true;
    if (std.mem.eql(u8, text, "r")) return false;
    return error.UnsupportedAssembly;
}

pub fn statement(tree: Ast, node: Ast.full.Asm, register: bool) !Statement {
    if (node.outputs.len > 1 or node.inputs.len > 1) return error.UnsupportedAssembly;
    const template = try literal(tree, tree.nodeMainToken(node.ast.template));
    const out = if (node.outputs.len == 1) tree.nodeMainToken(node.outputs[0]) else null;
    const in = if (node.inputs.len == 1) tree.nodeMainToken(node.inputs[0]) else null;
    if (out == null and in == null and node.volatile_token != null and node.ast.clobbers == .none and
        std.mem.eql(u8, template, "pause")) return .pause;
    if (template.len == 0) {
        if (node.volatile_token == null) return error.UnsupportedAssembly;
        if (node.ast.clobbers != .none) checkClobbers(tree, node, &.{}) catch try checkClobbers(tree, node, &.{"memory"});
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
    const forms = [_][]const u8{ "=r", "=m", "=rm", "=mr", "=r,r", "=m,r", "=r,m", "=m,m", "=rm,r", "=r,mr" };
    const memory = [_]u2{ 0, 1, 1, 1, 0, 1, 2, 3, 1, 2 };
    for (forms, memory) |out, dst| {
        for (forms, memory) |in, src| {
            for ([_]bool{ false, true }) |register| {
                const aligned = std.mem.countScalar(u8, out, ',') == std.mem.countScalar(u8, in, ',');
                const expected = aligned and (if (register) dst else dst & src) != 0;
                const actual = emptyConstraints(out, in[1..], register);
                if (expected) try actual else try testing.expectError(error.UnsupportedAssembly, actual);
            }
        }
    }
    for ([_][]const u8{ "rm,", "rm,x", "rm\x00", "rmm", "mm", "=rm" }) |bad| {
        try testing.expectError(error.UnsupportedAssembly, emptyConstraints(null, bad, true));
    }
    for ([_][]const u8{ "m,r", "=m,", "=m,,r", "=m,x", "=m,=r", "=m\x00r" }) |bad| {
        try testing.expectError(error.UnsupportedAssembly, emptyConstraints(bad, null, true));
    }
}

test "fourth argument is r10, not the SysV rcx or another argument" {
    const testing = std.testing;
    inline for (.{ "r10", "rcx", "rdx", "r8", "r10}\\x00{" }, 0..) |register, i| {
        const source = "fn f() u64 { return asm volatile (\"syscall\" : [o] \"={rax}\" (-> u64) : " ++
            "[a] \"{" ++ register ++ "}\" (1), [b] \"{rdx}\" (2), [c] \"{rax}\" (3), [d] \"{rdi}\" (4), [e] \"{rsi}\" (5)" ++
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
