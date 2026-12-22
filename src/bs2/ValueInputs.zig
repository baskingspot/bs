//! Within one file and compiler, frame every unchanged source span between
//! literal reads. The caller can reuse a shape only after checking its reads.

const std = @import("std");
const Cache = std.Build.Cache;

const Diagnostic = @import("diagnostic").Diagnostic;
const frontend = @import("frontend");
const Inst = frontend.Zir.Inst;

const Program = @import("Program.zig");

pub const Fact = struct {
    instruction: u32,
    value: Cache.BinDigest,
};

pub const Inputs = struct { shape: Cache.BinDigest, facts: []const Fact };

pub fn scan(arena: std.mem.Allocator, p: *const Program) !Inputs {
    var s: Scanner = .{ .arena = arena, .p = p };
    const tree = &p.tree;
    for (p.zir.getStructDecl(.main_struct_inst).decls) |index| {
        const decl = p.zir.getDeclaration(index);
        if (decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null) continue;
        if (tree.nodeTag(decl.src_node) != .simple_var_decl) continue;
        const init = tree.simpleVarDecl(decl.src_node).ast.init_node.unwrap() orelse continue;
        const body = decl.value_body orelse continue;
        const result = (p.result(body) catch continue).toIndex() orelse continue;
        switch (p.tag(result)) {
            .str => {
                if (tree.nodeTag(init) != .string_literal) continue;
                try s.literal(tree.nodeMainToken(init), result, p.data(result).str.len);
            },
            .extended => {
                if (p.data(result).extended.opcode != .struct_decl) continue;
                const record = p.zir.getStructDecl(result);
                if (record.src_node != init) continue;
                var buf: [2]frontend.Ast.Node.Index = undefined;
                const container = tree.fullContainerDecl(&buf, init) orelse continue;
                var fields = record.iterateFields();
                for (container.ast.members) |member| {
                    const field = tree.fullContainerField(member) orelse continue;
                    const f = fields.next() orelse break;
                    const default = f.default_body orelse continue;
                    if (f.is_comptime or field.comptime_token != null or field.ast.tuple_like) continue;
                    if ((p.result(f.type_body) catch continue) != .bool_type) continue;
                    const value = field.ast.value_expr.unwrap() orelse continue;
                    if (tree.nodeTag(value) != .identifier) continue;
                    const spelling = switch (p.result(default) catch continue) {
                        .bool_true => "true",
                        .bool_false => "false",
                        else => continue,
                    };
                    const token = tree.nodeMainToken(value);
                    if (!std.mem.eql(u8, tree.tokenSlice(token), spelling)) continue;
                    if (!endsLine(tree.source[tree.tokenStart(token) + spelling.len ..])) continue;
                    try s.literal(token, default[default.len - 1], null);
                }
            },
            else => {},
        }
    }
    s.shape.addBytes(tree.source[s.cursor..]);
    s.shape.add(s.facts.items.len);
    return .{ .shape = s.shape.peekBin(), .facts = s.facts.items };
}

// Changing the width of a bool must not move any later expression's column.
fn endsLine(tail: []const u8) bool {
    const comma = std.mem.trimStart(u8, tail, " \t\r");
    if (comma.len == 0 or comma[0] != ',') return false;
    const rest = std.mem.trimStart(u8, comma[1..], " \t\r");
    return std.mem.startsWith(u8, rest, "\n") or std.mem.startsWith(u8, rest, "//");
}

const Scanner = struct {
    arena: std.mem.Allocator,
    p: *const Program,
    shape: Cache.HashHelper = .{},
    cursor: usize = 0,
    facts: std.ArrayList(Fact) = .empty,

    fn literal(s: *Scanner, token: frontend.Ast.TokenIndex, inst: Inst.Index, decoded_len: ?u32) !void {
        const tree = &s.p.tree;
        const start = tree.tokenStart(token);
        const bytes = tree.tokenSlice(token);
        s.shape.addBytes(tree.source[s.cursor..start]);
        s.shape.add(token);
        s.shape.add(@backingInt(inst));
        s.shape.add(decoded_len != null);
        if (decoded_len) |len| {
            s.shape.add(bytes.len);
            s.shape.add(len);
        }
        s.cursor = start + bytes.len;
        var value: Cache.HashHelper = .{};
        value.addBytes(bytes);
        try s.facts.append(s.arena, .{ .instruction = @backingInt(inst), .value = value.peekBin() });
    }
};

fn parse(arena: std.mem.Allocator, source: [:0]const u8) !Inputs {
    var failure: ?Diagnostic = null;
    var p = try Program.parse(arena, arena, "input.zig", source, .{ .first = &failure });
    defer p.deinit();
    return scan(arena, &p);
}

test "value inputs preserve source order and isolate edits across a width change" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const prefix = "pub const S = struct { n: u8, flag: bool = ";
    const middle = ", // comment\r\n};\npub const label = ";
    const original = try parse(a, prefix ++ "false" ++ middle ++ "\"ab\";");
    const flag = try parse(a, prefix ++ "true" ++ middle ++ "\"ab\";");
    const label = try parse(a, prefix ++ "false" ++ middle ++ "\"cd\";");
    try std.testing.expectEqual(2, original.facts.len);
    for ([_]Inputs{ flag, label }, 0..) |edit, changed| {
        try std.testing.expectEqual(original.shape, edit.shape);
        for (original.facts, edit.facts, 0..) |before, after, i| {
            try std.testing.expectEqual(before.instruction, after.instruction);
            try std.testing.expectEqual(i != changed, std.meta.eql(before.value, after.value));
        }
    }
}

test "value inputs invalidate changes to lengths, surrounding bytes and unsupported expressions" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const record = "const S = struct { ";
    for ([_][2][:0]const u8{
        .{ "const x = \"a\";", "const x = \"\\x61\";" },
        .{ "const x = \"abcd\";", "const x = \"\\x61\";" },
        .{ "const x = \"a\";", "const y = \"b\";" },
        .{ "const x = \"a\";", "const x = \"a\"; " },
        .{ "const x: []const u8 = \"a\";", "const x: []const u8 = \"b\";" },
        .{ "const x = (\"a\");", "const x = (\"b\");" },
        .{ record ++ "const x = \"a\"; };", record ++ "const x = \"b\"; };" },
        .{ record ++ "comptime x: bool = false,\n};", record ++ "comptime x: bool = true,\n};" },
        .{ record ++ "x: bool = false, y: u8,\n};", record ++ "x: bool = true, y: u8,\n};" },
        .{ record ++ "x: bool = false, // a\n};", record ++ "x: bool = true, // b\n};" },
        .{ record ++ "x: bool = false\n};", record ++ "x: bool = true\n};" },
        .{ record ++ "x: bool = !false,\n};", record ++ "x: bool = !true,\n};" },
    }) |pair| {
        const before = try parse(a, pair[0]);
        const after = try parse(a, pair[1]);
        try std.testing.expect(!std.meta.eql(before.shape, after.shape));
    }
}
