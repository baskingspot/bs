//! Zig 0.17.1 backend comparisons. Like src/Builtin.zig, report the backend
//! upstream selects for static x86_64-linux Debug, independent of the host
//! and of the backend used to build bs itself.

const std = @import("std");
const testing = std.testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;
const Inst = Zir.Inst;

const backend: std.lang.CompilerBackend = .stage2_x86_64;

pub const Comparison = struct {
    namespace: union(enum) { declaration: []const u8, import_path: []const u8 },
    member: []const u8,
    unequal: bool,

    /// The caller resolves the namespace and records dependencies. Only a
    /// proven builtin import gives the literal a CompilerBackend context.
    pub fn resolve(c: Comparison, namespace: enum { builtin, other }) error{InvalidBackendMember}!?bool {
        if (namespace == .other) return null;
        const tag = std.meta.stringToEnum(std.lang.CompilerBackend, c.member) orelse return error.InvalidBackendMember;
        return (tag == backend) != c.unequal;
    }
};

/// Read one comparison from successful AstGen output. Strings borrow zir.
/// Leave `!`, short-circuiting and all surrounding statements to Sema.branch.
/// Never peel blocks or calls to find a constant result.
pub fn read(zir: *const Zir, index: Inst.Index) ?Comparison {
    const inst = zir.instructions.get(@backingInt(index));
    if (inst.tag != .cmp_eq and inst.tag != .cmp_neq) return null;
    const bin = zir.extraData(Inst.Bin, inst.data.pl_node.payload_index).data;
    const lhs = zir.instructions.get(@backingInt(bin.lhs.toIndex() orelse return null));
    const rhs = zir.instructions.get(@backingInt(bin.rhs.toIndex() orelse return null));
    const field, const literal = if (lhs.tag == .enum_literal) .{ rhs, lhs } else .{ lhs, rhs };
    if (field.tag != .field_ptr_load or literal.tag != .enum_literal) return null;
    const access = zir.extraData(Inst.Field, field.data.pl_node.payload_index).data;
    if (!std.mem.eql(u8, zir.nullTerminatedString(access.field_name_start), "zig_backend")) return null;
    const base = zir.instructions.get(@backingInt(access.lhs.toIndex() orelse return null));
    return .{
        .namespace = switch (base.tag) {
            .decl_ref => .{ .declaration = base.data.str_tok.get(zir.*) },
            .ref => blk: {
                const value = zir.instructions.get(@backingInt(base.data.un_tok.operand.toIndex() orelse return null));
                if (value.tag != .import) return null;
                const imp = zir.extraData(Inst.Import, value.data.pl_tok.payload_index).data;
                break :blk .{ .import_path = zir.nullTerminatedString(imp.path) };
            },
            else => return null,
        },
        .member = literal.data.str_tok.get(zir.*),
        .unequal = inst.tag == .cmp_neq,
    };
}

test "every named CompilerBackend member in both comparison directions" {
    var zir = try lower(
        \\const platform = @import("builtin");
        \\const a = platform.zig_backend == .stage2_x86_64;
        \\const b = .stage2_llvm != @import("builtin").zig_backend;
    );
    defer zir.deinit(testing.allocator);
    const eq = read(&zir, initializer(&zir, 1)).?;
    const ne = read(&zir, initializer(&zir, 2)).?;
    try testing.expectEqualStrings("platform", eq.namespace.declaration);
    try testing.expectEqualStrings("builtin", ne.namespace.import_path);
    try testing.expectEqualStrings("stage2_x86_64", eq.member);
    try testing.expectEqualStrings("stage2_llvm", ne.member);
    for (@typeInfo(std.lang.CompilerBackend).@"enum".field_names) |name| {
        const expected = std.mem.eql(u8, name, "stage2_x86_64");
        for ([_]Comparison{ eq, ne }, [_]bool{ expected, !expected }) |comparison, result| {
            var c = comparison;
            c.member = name;
            try testing.expectEqual(result, (try c.resolve(.builtin)).?);
            try testing.expect(try c.resolve(.other) == null);
        }
    }
}

test "a declaration named builtin does not establish the type of the literal" {
    var zir = try lower(
        \\const builtin = struct { const zig_backend = enum { custom }.custom; };
        \\const a = builtin.zig_backend != .custom;
    );
    defer zir.deinit(testing.allocator);
    const c = read(&zir, initializer(&zir, 1)).?;
    try testing.expectEqualStrings("builtin", c.namespace.declaration);
    try testing.expect(try c.resolve(.other) == null);
    try testing.expectError(error.InvalidBackendMember, c.resolve(.builtin));
}

test "branch owns negation and short circuiting; computed operands are not imports or literals" {
    var zir = try lower(
        \\const b = @import("builtin");
        \\const a = !(b.zig_backend != .stage2_x86_64);
        \\const c = b.zig_backend == .stage2_arm and side.flag();
        \\const d = side.get().zig_backend == .stage2_arm;
        \\const e = b.zig_backend == blk: { side.run(); break :blk .stage2_arm; };
        \\const f = b.mode == .debug;
        \\const g = b.zig_backend < .stage2_arm;
        \\const h = b.zig_backend == 0;
        \\const i = b.zig_backend == b.zig_backend;
        \\const side = @import("side.zig");
    );
    defer zir.deinit(testing.allocator);
    for (1..zir.getStructDecl(.main_struct_inst).decls.len) |i| {
        try testing.expect(read(&zir, initializer(&zir, i)) == null);
    }
    const negation = zir.instructions.get(@backingInt(initializer(&zir, 1)));
    try testing.expectEqual(.bool_not, negation.tag);
    const inner = read(&zir, negation.data.un_node.operand.toIndex().?).?;
    try testing.expectEqual(false, (try inner.resolve(.builtin)).?);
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

fn initializer(zir: *const Zir, i: usize) Inst.Index {
    const decl = zir.getStructDecl(.main_struct_inst).decls[i];
    const body = zir.getDeclaration(decl).value_body.?;
    return zir.instructions.items(.data)[@backingInt(body[body.len - 1])].@"break".operand.toIndex().?;
}
