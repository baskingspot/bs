//! ZON decisions on one borrowed node. Values own their bits; list ranges
//! and type refs only identify entries in the caller's current revision.

const std = @import("std");
const testing = std.testing;

const frontend = @import("frontend");
const Ref = frontend.Zir.Inst.Ref;
const Node = frontend.Zoir.Node;
const names = @import("names");

pub const Scalar = enum { inferred, boolean, integer, float };
pub const Value = union(enum) { null_value, boolean: bool, integer: i130, float: f128 };

/// Preserve mathematical integers until the caller checks the destination
/// range. Narrowing first loses the value needed to diagnose e.g. 256.0 in u5.
pub fn convert(node: Node, target: Scalar) !Value {
    switch (node) {
        .null => if (target == .inferred) return .null_value,
        .true, .false => if (target == .inferred or target == .boolean) return .{ .boolean = node == .true },
        .int_literal => |n| switch (target) {
            .boolean => {},
            // LowerZon rounds directly, including integers wider than i130.
            .float => return .{ .float = switch (n) {
                .small => |v| @floatFromInt(v),
                .big => |v| v.toFloat(f128, .nearest_even)[0],
            } },
            else => return .{ .integer = switch (n) {
                .small => |v| v,
                .big => |v| v.toInt(i130) catch return error.OutOfRange,
            } },
        },
        .char_literal => |v| switch (target) {
            .boolean => {},
            .float => return .{ .float = @floatFromInt(v) },
            else => return .{ .integer = v },
        },
        .float_literal => |v| switch (target) {
            .boolean => {},
            .integer => {
                if (@trunc(v) != v) return error.TypeMismatch;
                if (!(v >= -0x1p129 and v < 0x1p129)) return error.OutOfRange;
                return .{ .integer = @intFromFloat(v) };
            },
            else => return .{ .float = v },
        },
        .pos_inf, .neg_inf, .nan => if (target == .float) return .{ .float = switch (node) {
            .pos_inf => std.math.inf(f128),
            .neg_inf => -std.math.inf(f128),
            else => std.math.nan(f128),
        } },
        else => return error.UnsupportedZonValue,
    }
    return error.TypeMismatch;
}

pub fn unknownType(node: Node) ?[]const u8 {
    return switch (node) {
        .pos_inf => "infinity requires a known result type",
        .neg_inf => "negative infinity requires a known result type",
        .nan => "NaN requires a known result type",
        else => null,
    };
}

pub fn list(node: Node) !Node.Index.Range {
    return switch (node) {
        .empty_literal => .{ .start = .root, .len = 0 },
        .array_literal => |range| range,
        else => error.ArrayLengthMismatch,
    };
}

pub fn items(node: Node, len: u64) !Node.Index.Range {
    const range = try list(node);
    if (range.len != len) return error.ArrayLengthMismatch;
    return range;
}

pub const Shape = enum {
    unknown,
    boolean,
    integer,
    float,
    enumeration,
    sequence,
    slice,
    record,
    variant,

    /// Only reject impossible shapes. Lengths, field names and element
    /// conversions have their own errors at more precise sites.
    pub fn accepts(shape: Shape, node: Node) bool {
        return switch (shape) {
            .unknown => true,
            .boolean => node == .true or node == .false,
            .integer => node == .int_literal or node == .char_literal or node == .float_literal,
            .float => Shape.integer.accepts(node) or unknownType(node) != null,
            .enumeration => node == .enum_literal,
            .sequence => node == .array_literal or node == .empty_literal,
            .slice => Shape.sequence.accepts(node) or node == .string_literal,
            .record => node == .struct_literal or node == .empty_literal,
            .variant => node == .enum_literal or (node == .struct_literal and node.struct_literal.names.len == 1),
        };
    }
};

pub const Rejection = struct { types: Types, ty: Ref, note: ?[]const u8 };

fn result(zir: *const frontend.Zir, body: []const frontend.Zir.Inst.Index) Ref {
    if (body.len == 0) return .none;
    const last = zir.instructions.get(@backingInt(body[body.len - 1]));
    return if (last.tag == .break_inline) last.data.@"break".operand else .none;
}

pub const Types = struct {
    zir: *const frontend.Zir,
    roots: *const names.Declarations,
    enclosing: ?names.Container = null,
    captures: []const frontend.Zir.Inst.Capture = &.{},

    fn fieldScope(t: Types, owner: frontend.Zir.Inst.Index, captures: []const frontend.Zir.Inst.Capture) Types {
        return .{ .zir = t.zir, .roots = t.roots, .enclosing = .{ .owner = owner, .scope = .checked }, .captures = captures };
    }

    fn unavailable(t: Types, ty: Ref, note: ?[]const u8) Rejection {
        return .{ .types = t, .ty = ty, .note = note };
    }

    /// Follow type aliases without asking for the destination's value layout.
    pub fn resolve(t: Types, operand: Ref) Ref {
        const zir = t.zir;
        var ref = operand;
        for (0..64) |_| {
            const i = ref.toIndexAllowNone() orelse return ref;
            const inst = zir.instructions.get(@backingInt(i));
            switch (inst.tag) {
                .block_comptime => {
                    const b = zir.extraData(frontend.Zir.Inst.BlockComptime, inst.data.pl_node.payload_index);
                    ref = result(zir, zir.bodySlice(b.end, b.data.body_len));
                },
                .extended => {
                    const ext = inst.data.extended;
                    if (ext.opcode != .closure_get or ext.small >= t.captures.len) return ref;
                    const capture = t.captures[ext.small].unwrap();
                    if (capture != .instruction) return ref;
                    ref = capture.instruction.toRef();
                },
                .decl_val => {
                    const binding = names.lookup(zir, t.roots, t.enclosing, inst.data.str_tok.get(zir.*)) catch return ref;
                    const decl = switch (binding) {
                        .file => |idx| t.roots.values()[idx],
                        .sibling => |member| zir.getDeclaration(member),
                        .missing => return ref,
                    };
                    if (decl.kind != .@"const") return ref;
                    ref = result(zir, decl.value_body orelse return ref);
                },
                else => return ref,
            }
            if (ref == .none) return operand;
        }
        return operand;
    }

    pub fn reject(t: Types, arena: std.mem.Allocator, ty: Ref) !?Rejection {
        var visited = std.AutoHashMap(Ref, void).init(arena);
        defer visited.deinit();
        return check(t, &visited, ty, null, 0);
    }
};

/// A single pointer preserves the outer optional. Aggregate children start
/// fresh chains, even when the aggregate contains no values.
fn check(t: Types, visited: *std.AutoHashMap(Ref, void), operand: Ref, parent: ?Ref, depth: u32) !?Rejection {
    const Inst = frontend.Zir.Inst;
    if (depth >= 64) return null;
    const zir = t.zir;
    const ty = t.resolve(operand);
    const mutable = "ZON does not allow mutable pointers";
    const many = "ZON does not allow many-pointers";
    switch (ty) {
        .void_type, .noreturn_type, .type_type, .undefined_type, .anyerror_type, .anyopaque_type => return t.unavailable(ty, null),
        .manyptr_const_u8_type, .manyptr_const_u8_sentinel_0_type => return t.unavailable(ty, many),
        .manyptr_u8_type => return t.unavailable(ty, mutable),
        else => {},
    }
    const i = ty.toIndexAllowNone() orelse return null;
    const inst = zir.instructions.get(@backingInt(i));
    switch (inst.tag) {
        .error_set_decl, .error_union_type => return t.unavailable(ty, null),
        .optional_type => {
            if (parent) |outer| return t.unavailable(outer, "ZON does not allow nested optionals");
            return check(t, visited, inst.data.un_node.operand, ty, depth + 1);
        },
        .ptr_type => {
            const ptr = inst.data.ptr_type;
            if (ptr.flags.is_mutable) return t.unavailable(ty, mutable);
            switch (ptr.size) {
                .many => return t.unavailable(ty, many),
                .c => return t.unavailable(ty, "ZON does not allow C pointers"),
                else => {},
            }
            const child = zir.extraData(Inst.PtrType, ptr.payload_index).data.elem_type;
            return check(t, visited, child, if (ptr.size == .one) parent else null, depth + 1);
        },
        .array_type, .vector_type => return check(t, visited, zir.extraData(Inst.Bin, inst.data.pl_node.payload_index).data.rhs, null, depth + 1),
        .array_type_sentinel => return check(t, visited, zir.extraData(Inst.ArrayTypeSentinel, inst.data.pl_node.payload_index).data.elem_type, null, depth + 1),
        .extended => switch (inst.data.extended.opcode) {
            .tuple_decl => {
                const ext = inst.data.extended;
                const tuple = zir.extraData(Inst.TupleDecl, ext.operand);
                const refs = zir.refSlice(tuple.end, 2 * @as(usize, ext.small));
                for (0..ext.small) |n| if (try check(t, visited, refs[n * 2], null, depth + 1)) |issue| return issue;
            },
            .struct_decl => {
                if ((try visited.getOrPut(ty)).found_existing) return null;
                const decl = zir.getStructDecl(i);
                const scope = t.fieldScope(i, decl.captures);
                var fields = decl.iterateFields();
                while (fields.next()) |f| if (try check(scope, visited, result(zir, f.type_body), null, depth + 1)) |issue| return issue;
            },
            .union_decl => {
                if ((try visited.getOrPut(ty)).found_existing) return null;
                const decl = zir.getUnionDecl(i);
                const scope = t.fieldScope(i, decl.captures);
                var fields = decl.iterateFields();
                while (fields.next()) |f| {
                    const payload = scope.resolve(result(zir, f.type_body orelse continue));
                    if (payload == .void_type) continue;
                    if (try check(scope, visited, payload, null, depth + 1)) |issue| return issue;
                }
            },
            else => {},
        },
        else => {},
    }
    return null;
}

test "integer conversion preserves out-of-range values for the destination check" {
    for ([_]i130{ -0x10000000000000001, -17, 16, 32, 256, 0x10000000000000001 }) |n| {
        try testing.expectEqual(n, (try convert(.{ .float_literal = @floatFromInt(n) }, .integer)).integer);
    }
    try testing.expectError(error.OutOfRange, convert(.{ .float_literal = 0x1p129 }, .integer));
    try testing.expectError(error.TypeMismatch, convert(.{ .float_literal = -0.25 }, .integer));
    try testing.expectEqual(0x1f600, (try convert(.{ .char_literal = 0x1f600 }, .integer)).integer);
}

test "a rejected leaf cannot escape as a different scalar kind" {
    for ([_]Node{ .true, .false, .null }) |node| {
        try testing.expectError(error.TypeMismatch, convert(node, .float));
        try testing.expectError(error.TypeMismatch, convert(node, .integer));
    }
    for ([_]Node{ .pos_inf, .neg_inf, .nan }) |node| {
        try testing.expectError(error.TypeMismatch, convert(node, .inferred));
        try testing.expectError(error.TypeMismatch, convert(node, .integer));
        try testing.expect(!std.math.isFinite((try convert(node, .float)).float));
    }
    try testing.expect(std.math.signbit((try convert(.{ .float_literal = -0.0 }, .float)).float));
}

test "empty literals can initialize lists and records, strings only slices" {
    try testing.expectEqual(0, (try items(.empty_literal, 0)).len);
    try testing.expectError(error.ArrayLengthMismatch, items(.empty_literal, 1));
    try testing.expect(Shape.record.accepts(.empty_literal));
    try testing.expect(!Shape.variant.accepts(.empty_literal));
    try testing.expect(Shape.slice.accepts(.{ .string_literal = "a" }));
    try testing.expect(!Shape.sequence.accepts(.{ .string_literal = "a" }));
}

test "only single pointers preserve optional depth; check even empty and fixed fields" {
    const gpa = testing.allocator;
    var tree = try frontend.Ast.parse(gpa,
        \\const Good = ?[]const ?u8;
        \\const AlsoGood = ?[0]?bool;
        \\const Bad = ?*const ?u8;
        \\const Tuple = struct { ?f32, ??f32, f32 };
        \\const Fixed = struct { comptime v: ??u8 = null };
        \\const Vector = @Vector(0, [*c]const u8);
        \\const Union = union(enum) { ok: void, bad: [*]const u8 };
        \\const Mutable = [*]u8;
    , .{ .language = .zig_0_17 });
    defer tree.deinit(gpa);
    var zir = try frontend.AstGen.generate(gpa, tree);
    defer zir.deinit(gpa);
    try testing.expect(!zir.hasCompileErrors());
    const nested = "ZON does not allow nested optionals";
    const expected = [_]?[]const u8{ null, null, nested, nested, nested, "ZON does not allow C pointers", "ZON does not allow many-pointers", "ZON does not allow mutable pointers" };
    const decls = zir.typeDecls(.main_struct_inst);
    try testing.expectEqual(expected.len, decls.len);
    for (decls, expected, 0..) |decl, note, n| {
        const ty = result(&zir, zir.getDeclaration(decl).value_body.?);
        try testing.expect(ty != .none);
        const types: Types = .{ .zir = &zir, .roots = &.empty };
        const issue = try types.reject(gpa, ty);
        if (note) |text| {
            try testing.expect(issue != null);
            try testing.expectEqualStrings(text, issue.?.note.?);
            if (n == 2) try testing.expectEqual(ty, issue.?.ty);
        } else try testing.expect(issue == null);
    }
}
