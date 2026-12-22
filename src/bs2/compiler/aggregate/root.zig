//! Aggregate declarations and initializers from AstGen. Names and array
//! operands borrow the ZIR. Field lists borrow the caller's scratch.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;
const Inst = Zir.Inst;

/// Compare after coercion. A runtime value has no equality result, even
/// when an optimizer could predict the bits it will produce.
pub fn checkFixed(equal: ?bool) !void {
    if (!(equal orelse return error.RuntimeArgument)) return error.TypeMismatch;
}

test "fixed fields require a known equal value" {
    try checkFixed(true);
    try testing.expectError(error.RuntimeArgument, checkFixed(null));
    try testing.expectError(error.TypeMismatch, checkFixed(false));
}

fn resultRef(zir: *const Zir, body: []const Inst.Index) ?Inst.Ref {
    if (body.len == 0) return null;
    const last = zir.instructions.get(@backingInt(body[body.len - 1]));
    return switch (last.tag) {
        .break_inline, .@"break" => last.data.@"break".operand,
        else => null,
    };
}

/// The uncoerced type of a literal. Do not look through casts: even a
/// compile-time known constant can have a runtime representation.
pub fn literalType(zir: *const Zir, ref: Inst.Ref) ?Inst.Ref {
    if (ref.toIndex()) |i| {
        const inst = zir.instructions.get(@backingInt(i));
        return switch (inst.tag) {
            .int, .int_big => .comptime_int_type,
            .float, .float128 => .comptime_float_type,
            .negate => literalType(zir, inst.data.un_node.operand),
            else => null,
        };
    }
    return switch (ref) {
        .null_value => .null_type,
        .undef => .undefined_type,
        .zero, .one, .negative_one => .comptime_int_type,
        .bool_true, .bool_false, .undef_bool => .bool_type,
        .zero_u8, .one_u8, .four_u8 => .u8_type,
        .zero_usize, .one_usize => .usize_type,
        .zero_u1, .one_u1 => .u1_type,
        else => if (@backingInt(ref) <= @backingInt(Inst.Ref.noreturn_type)) .type_type else null,
    };
}

test "literal inference preserves explicit widths" {
    var zir = try lower("var a = 42; var b = -2.5; var c = @as(u32, 42);");
    defer zir.deinit(testing.allocator);
    const decls = zir.getStructDecl(.main_struct_inst).decls;
    try testing.expectEqual(Inst.Ref.comptime_int_type, literalType(&zir, value(&zir, decls[0]).toRef()).?);
    try testing.expectEqual(Inst.Ref.comptime_float_type, literalType(&zir, value(&zir, decls[1]).toRef()).?);
    try testing.expect(literalType(&zir, value(&zir, decls[2]).toRef()) == null);
    try testing.expectEqual(Inst.Ref.u8_type, literalType(&zir, .one_u8).?);
}

/// Only direct type expressions. Named or computed types need resolution.
pub fn requiresComptime(zir: *const Zir, ref: Inst.Ref) bool {
    if (ref == .type_type or ref == .comptime_int_type or ref == .comptime_float_type or ref == .enum_literal_type) return true;
    const i = ref.toIndex() orelse return false;
    const inst = zir.instructions.get(@backingInt(i));
    return switch (inst.tag) {
        .optional_type => requiresComptime(zir, inst.data.un_node.operand),
        .block_inline => blk: {
            const block = zir.extraData(Inst.Block, inst.data.pl_node.payload_index);
            const child = resultRef(zir, zir.bodySlice(block.end, block.data.body_len)) orelse return false;
            break :blk zir.instructions.items(.tag)[@backingInt(child.toIndex() orelse return false)] == .func;
        },
        .extended => inst.data.extended.opcode == .struct_decl and comptimeCause(zir, i) != null,
        else => false,
    };
}

/// A fixed struct field occupies no storage. Union alternatives, even
/// inactive ones, participate in deciding whether the value can exist at runtime.
pub fn comptimeCause(zir: *const Zir, owner: Inst.Index) ?struct { index: usize, ty: Inst.Ref, node: frontend.Ast.Node.Index, kind: []const u8 } {
    switch (zir.instructions.items(.data)[@backingInt(owner)].extended.opcode) {
        inline .struct_decl, .union_decl => |op| {
            const record = op == .struct_decl;
            const decl = if (record) zir.getStructDecl(owner) else zir.getUnionDecl(owner);
            var it = decl.iterateFields();
            var index: usize = 0;
            while (it.next()) |field| : (index += 1) {
                if (record and field.is_comptime) continue;
                const body = if (record) field.type_body else field.type_body orelse continue;
                const child = resultRef(zir, body) orelse continue;
                if (requiresComptime(zir, child)) return .{ .index = index, .ty = child, .node = decl.src_node, .kind = if (record) "struct" else "union" };
            }
        },
        else => {},
    }
    return null;
}

test "fixed fields do not force runtime siblings to be known" {
    var zir = try lower(
        \\const A = struct { comptime T: type = u8, x: u8 };
        \\const B = struct { x: u8, n: comptime_int = 1 };
        \\const C = union { n: u8, T: type };
        \\const D = union { n: u8, p: *const fn () void };
    );
    defer zir.deinit(testing.allocator);
    const decls = zir.getStructDecl(.main_struct_inst).decls;
    try testing.expect(comptimeCause(&zir, value(&zir, decls[0])) == null);
    try testing.expectEqual(1, comptimeCause(&zir, value(&zir, decls[1])).?.index);
    try testing.expectEqual(Inst.Ref.type_type, comptimeCause(&zir, value(&zir, decls[2])).?.ty);
    try testing.expect(comptimeCause(&zir, value(&zir, decls[3])) == null);
}

pub const Field = struct {
    fixed: bool,
    name: []const u8,
    ty: Inst.Ref,
    type_body: []const Inst.Index,
    align_body: ?[]const Inst.Index,
    default_body: ?[]const Inst.Index,
};

pub const Unpackable = enum { comptime_only, pointer, slice, inferred_tag, non_packed_struct, non_packed_union, other };

/// Reject only types whose representation is known from the operand.
/// A computed type still needs the caller's normal resolution.
pub fn unpackable(zir: *const Zir, ref: Inst.Ref) ?Unpackable {
    const i = ref.toIndex() orelse return switch (ref) {
        .type_type, .comptime_int_type, .comptime_float_type, .null_type, .undefined_type, .enum_literal_type => .comptime_only,
        .anyerror_type, .noreturn_type => .other,
        .ptr_usize_type, .ptr_const_comptime_int_type, .manyptr_u8_type, .manyptr_const_u8_type, .manyptr_const_u8_sentinel_0_type, .manyptr_const_slice_const_u8_type, .manyptr_const_type_type => .pointer,
        .slice_const_u8_type, .slice_const_u8_sentinel_0_type, .slice_const_slice_const_u8_type, .slice_const_type_type => .slice,
        else => null,
    };
    const inst = zir.instructions.get(@backingInt(i));
    return switch (inst.tag) {
        .ptr_type => if (inst.data.ptr_type.size == .slice) .slice else .pointer,
        .optional_type => blk: {
            const child = inst.data.un_node.operand;
            const idx = child.toIndex() orelse break :blk if (unpackable(zir, child) == .pointer) .pointer else .other;
            const elem = zir.instructions.get(@backingInt(idx));
            if (elem.tag != .ptr_type) break :blk .other;
            const ptr = elem.data.ptr_type;
            break :blk if (ptr.size == .slice or ptr.size == .c or ptr.flags.is_allowzero) .other else .pointer;
        },
        .array_type, .array_type_sentinel, .vector_type, .error_union_type, .func, .func_fancy => .other,
        .extended => switch (inst.data.extended.opcode) {
            .struct_decl => if (zir.getStructDecl(i).layout == .@"packed") null else .non_packed_struct,
            .union_decl => if (zir.getUnionDecl(i).kind.layout() == .@"packed") null else .non_packed_union,
            .enum_decl => blk: {
                const body = zir.getEnumDecl(i).tag_type_body orelse break :blk .inferred_tag;
                const last = zir.instructions.get(@backingInt(body[body.len - 1]));
                break :blk if (last.tag == .break_inline and last.data.@"break".operand == .noreturn_type) .other else null;
            },
            else => null,
        },
        else => null,
    };
}

/// A missing field answers a presence query but fails a type query.
/// Both use the same logical tuple index, including zero-sized fields.
pub const Query = struct {
    kind: Kind,
    name: []const u8,

    pub const Kind = enum { declaration, field, field_type };

    pub fn tupleIndex(q: Query, count: usize) !?usize {
        if (q.kind == .declaration) return null;
        return Tuple.memberIndex(count, q.name) catch |err| {
            if (q.kind == .field) return null;
            return err;
        };
    }

    pub fn anonymous(q: Query, labels: []const []const u8) !bool {
        if (q.kind == .declaration) return false;
        if (q.kind == .field_type) return error.UnsupportedExpression;
        for (labels) |label| if (std.mem.eql(u8, label, q.name)) return true;
        return false;
    }

    pub fn sequence(q: Query, kind: enum { array, slice }) !bool {
        return switch (q.kind) {
            .declaration => error.ExpectedNamespace,
            .field_type => error.TypeMismatch,
            .field => std.mem.eql(u8, q.name, "len") or (kind == .slice and std.mem.eql(u8, q.name, "ptr")),
        };
    }
};

/// Query the declaration, never the storage layout or namespace. A tag
/// without a payload has type void; an enum member has no field type.
pub const Member = union(enum) {
    tag,
    payload: struct { body: ?[]const Inst.Index, baseline: frontend.Ast.Node.Index },
};

pub fn member(zir: *const Zir, owner: Inst.Index, name: []const u8) !?Member {
    const inst = zir.instructions.get(@backingInt(owner));
    if (inst.tag != .extended) return error.TypeMismatch;
    switch (inst.data.extended.opcode) {
        .enum_decl => {
            for (zir.getEnumDecl(owner).field_names) |field| {
                if (std.mem.eql(u8, zir.nullTerminatedString(field), name)) return .tag;
            }
        },
        inline .struct_decl, .union_decl => |op| {
            const decl = if (op == .struct_decl) zir.getStructDecl(owner) else zir.getUnionDecl(owner);
            var it = decl.iterateFields();
            while (it.next()) |field| {
                if (std.mem.eql(u8, zir.nullTerminatedString(field.name), name))
                    return .{ .payload = .{ .body = field.type_body, .baseline = decl.fields_baseline_src_node } };
            }
        },
        else => return error.TypeMismatch,
    }
    return null;
}

pub fn fields(zir: *const Zir, i: Inst.Index, scratch: []Field) ![]const Field {
    const result = try structFields(zir, i, scratch, false);
    for (result) |field| if (field.fixed) return error.UnsupportedDeclaration;
    return result;
}

pub fn structFields(zir: *const Zir, i: Inst.Index, scratch: []Field, captures: bool) ![]const Field {
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .extended or inst.data.extended.opcode != .struct_decl) return error.UnsupportedDeclaration;
    const decl = zir.getStructDecl(i);
    if ((!captures and (decl.layout == .@"packed" or decl.captures.len != 0)) or
        (decl.field_comptime_bits != null and decl.layout != .auto)) return error.UnsupportedDeclaration;
    if (decl.field_names.len > scratch.len) return error.NoSpaceLeft;
    var it = decl.iterateFields();
    while (it.next()) |field| {
        const last = zir.instructions.get(@backingInt(field.type_body[field.type_body.len - 1]));
        if (last.tag != .break_inline) return error.UnsupportedDeclaration;
        scratch[field.idx] = .{ .fixed = field.is_comptime, .name = zir.nullTerminatedString(field.name), .ty = last.data.@"break".operand, .type_body = field.type_body, .align_body = field.align_body, .default_body = field.default_body };
    }
    return scratch[0..decl.field_names.len];
}

pub const InitField = struct {
    name: []const u8,
    operand: Inst.Ref,
    /// AstGen supplies struct_init_field_type or struct_init_field_ptr.
    /// For @unionInit, Sema keeps the union_init site that supplies the field type.
    result_location: Inst.Ref,
};
pub const StructInit = struct { ty: Inst.Ref, fields: []const InitField };
pub const ArrayInit = struct { ty: Inst.Ref, operands: []const Inst.Ref };

pub const StructIssue = union(enum) {
    unknown: usize,
    missing: []const []const u8,
};

/// Explain a failed initialization from declaration metadata alone. An
/// unknown name wins over omissions, even if it replaced a required field.
pub fn structIssue(arena: Allocator, zir: *const Zir, owner: Inst.Index, items: []const InitField) !?StructIssue {
    const decl = zir.getStructDecl(owner);
    var supplied: std.StringHashMapUnmanaged(void) = .empty;
    for (items) |item| if ((try supplied.getOrPut(arena, item.name)).found_existing) return null;
    var missing: std.ArrayList([]const u8) = .empty;
    var it = decl.iterateFields();
    while (it.next()) |field| {
        const name = zir.nullTerminatedString(field.name);
        if (!supplied.remove(name) and field.default_body == null) try missing.append(arena, name);
    }
    for (items, 0..) |item, i| if (supplied.contains(item.name)) return .{ .unknown = i };
    return if (missing.items.len == 0) null else .{ .missing = missing.items };
}

/// Tuples supply values to coerce, arrays supply element types. In particular
/// a comptime_int array has no single value to test for a lossless coercion.
pub const Concat = enum {
    tuple,
    sequence,
    literal_ints,
    enumeration,
    incompatible,

    pub fn peer(a: Concat, b: Concat) Concat {
        if (a == .tuple) return b;
        if (b == .tuple or a == b) return a;
        return .incompatible;
    }
};

test "concatenation takes the array peer on either side of a tuple" {
    const shapes = [_]Concat{ .sequence, .literal_ints, .enumeration };
    try testing.expectEqual(Concat.tuple, Concat.peer(.tuple, .tuple));
    for (shapes) |a| {
        try testing.expectEqual(a, Concat.peer(.tuple, a));
        try testing.expectEqual(a, a.peer(.tuple));
        for (shapes) |b| try testing.expectEqual(if (a == b) a else Concat.incompatible, a.peer(b));
    }
}

/// Only the resolved shape matters. Never inspect or evaluate the elements.
pub const ArrayTarget = union(enum) {
    array: u64,
    vector: u64,
    invalid: []const u8,
    slice: struct { name: []const u8, child: []const u8 },

    pub fn check(target: ArrayTarget, arena: Allocator, count: usize) !?struct {
        message: []const u8,
        note: ?[]const u8 = null,
        highlight_type: bool = false,
    } {
        switch (target) {
            .array, .vector => |len| return if (len == count) null else .{
                .message = try arena.print("expected {d} {s} elements; found {d}", .{ len, @tagName(target), count }),
            },
            .invalid, .slice => return .{
                .message = try arena.print("type '{s}' does not support array initialization syntax", .{if (target == .slice) target.slice.name else target.invalid}),
                .note = if (target == .slice) try arena.print("inferred array length is specified with an underscore: '[_]{s}'", .{target.slice.child}) else null,
                .highlight_type = count != 0,
            },
        }
    }
};

test "array initializer arity checks exact counts including empty vectors" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const array: ArrayTarget = .{ .array = 2 };
    const vector: ArrayTarget = .{ .vector = 0 };
    try testing.expect(try array.check(a, 2) == null);
    try testing.expectEqualStrings("expected 2 array elements; found 3", (try array.check(a, 3)).?.message);
    try testing.expect(try vector.check(a, 0) == null);
    try testing.expectEqualStrings("expected 0 vector elements; found 1", (try vector.check(a, 1)).?.message);
}

/// `struct { T, ... }` interleaves types and defaults. `@Tuple(&.{T, ...})`
/// has only types. Both views borrow the ZIR and preserve logical indices.
pub const Tuple = struct {
    refs: []const Inst.Ref,
    stride: usize,

    // A file-level alias can be replayed from its source alone only if
    // the type list and defaults don't read other declarations.
    pub fn validPrefix(zir: *const Zir, prefix: []const Inst.Index, scope: enum { file, local }) bool {
        for (prefix) |i| switch (zir.instructions.items(.tag)[@backingInt(i)]) {
            .validate_ref_ty, .validate_array_init_ref_ty, .array_init_elem_type, .array_init_ref, .struct_init_empty_ref_result => {},
            .int_type, .ptr_type, .int, .float, .negate => {},
            .decl_val, .optional_type => if (scope == .file) return false,
            .extended => switch (zir.instructions.items(.data)[@backingInt(i)].extended.opcode) {
                .struct_decl, .reify_tuple => if (scope == .file) return false,
                else => return false,
            },
            else => return false,
        };
        return true;
    }

    // AstGen wraps local type lists and defaults in a comptime block. Don't
    // skip unrelated instructions even if the final result is a literal.
    pub fn operand(zir: *const Zir, ref: Inst.Ref) !Inst.Ref {
        const i = ref.toIndex() orelse return ref;
        const inst = zir.instructions.get(@backingInt(i));
        if (inst.tag != .block_comptime) return ref;
        const block = zir.extraData(Inst.BlockComptime, inst.data.pl_node.payload_index);
        const body = zir.bodySlice(block.end, block.data.body_len);
        if (!validPrefix(zir, body[0 .. body.len - 1], .local)) return error.UnsupportedExpression;
        const end = zir.instructions.get(@backingInt(body[body.len - 1]));
        if (end.tag != .break_inline) return error.UnsupportedExpression;
        return end.data.@"break".operand;
    }

    pub fn read(zir: *const Zir, i: Inst.Index) !Tuple {
        const inst = zir.instructions.get(@backingInt(i));
        if (inst.tag != .extended) return error.UnsupportedDeclaration;
        const ext = inst.data.extended;
        if (ext.opcode == .tuple_decl) {
            const header = zir.extraData(Inst.TupleDecl, ext.operand);
            return .{ .refs = zir.refSlice(header.end, 2 * @as(usize, ext.small)), .stride = 2 };
        }
        if (ext.opcode != .reify_tuple) return error.UnsupportedDeclaration;
        const list = try operand(zir, zir.extraData(Inst.UnNode, ext.operand).data.operand);
        const arg = list.toIndex() orelse return error.UnsupportedExpression;
        const tags = zir.instructions.items(.tag);
        if (tags[@backingInt(arg)] == .struct_init_empty_ref_result) return .{ .refs = &.{}, .stride = 1 };
        if (tags[@backingInt(arg)] != .array_init_ref) return error.UnsupportedExpression;
        const array = try arrayInit(zir, arg);
        const ty = array.ty.toIndex() orelse return error.UnsupportedExpression;
        if (tags[@backingInt(ty)] != .validate_array_init_ref_ty) return error.UnsupportedExpression;
        return .{ .refs = array.operands, .stride = 1 };
    }

    pub fn len(t: Tuple) usize {
        return t.refs.len / t.stride;
    }

    pub fn field(t: Tuple, index: usize) struct { ty: Inst.Ref, default: Inst.Ref } {
        const start = index * t.stride;
        return .{ .ty = t.refs[start], .default = if (t.stride == 2) t.refs[start + 1] else .none };
    }

    pub fn memberIndex(count: usize, name: []const u8) !usize {
        if (name.len > 1 and name[0] == '0') return error.MissingMember;
        for (name) |c| if (!std.ascii.isDigit(c)) return error.MissingMember;
        const index = std.fmt.parseUnsigned(u32, name, 10) catch return error.MissingMember;
        if (index >= count) return error.IndexOutOfBounds;
        return index;
    }
};

/// Map source fields to destination slots before touching their values. A
/// numeric label is an index only on tuples. Defaults may be supplied once.
pub const Assignment = struct {
    slots: []Slot,
    labels: ?[]const []const u8,

    pub const Slot = enum { required, defaulted, supplied };

    pub fn namedIndex(labels: []const []const u8, name: []const u8) !usize {
        for (labels, 0..) |label, i| if (std.mem.eql(u8, label, name)) return i;
        return error.MissingMember;
    }

    pub fn claim(a: Assignment, position: usize, label: ?[]const u8) !usize {
        const i = if (label) |name| blk: {
            if (a.labels) |labels| break :blk try namedIndex(labels, name);
            break :blk try Tuple.memberIndex(a.slots.len, name);
        } else position;
        if (i >= a.slots.len) return error.ArrayLengthMismatch;
        if (a.slots[i] == .supplied) return error.TypeMismatch;
        a.slots[i] = .supplied;
        return i;
    }

    pub fn missing(a: Assignment) ?usize {
        return std.mem.findScalar(Slot, a.slots, .required);
    }
};

test "assignment distinguishes numeric names, tuple indices and omitted defaults" {
    var slots = [_]Assignment.Slot{ .defaulted, .required };
    const named: Assignment = .{ .slots = &slots, .labels = &.{ "1", "0" } };
    try testing.expectEqual(1, try named.claim(0, "0"));
    try testing.expectEqual(null, named.missing());
    try testing.expectError(error.TypeMismatch, named.claim(1, "0"));
    try testing.expectError(error.MissingMember, named.claim(1, "2"));
    slots = .{ .defaulted, .required };
    const tuple: Assignment = .{ .slots = &slots, .labels = null };
    try testing.expectEqual(0, try tuple.claim(0, "0"));
    try testing.expectError(error.IndexOutOfBounds, tuple.claim(1, "2"));
    try testing.expectEqual(1, tuple.missing().?);
    try testing.expectEqual(1, try tuple.claim(1, null));
    try testing.expectError(error.ArrayLengthMismatch, tuple.claim(2, null));
}

/// A literal writes its results one by one, including an explicit discard.
/// A value instead has one validation and projections only for used fields.
/// Declarations become visible after the last store in either form.
pub const Destructure = struct {
    pub const FieldStore = struct {
        lhs: Inst.Ref,
        rhs: Inst.Ref,
        binding: Inst.Ref,

        pub const empty: FieldStore = .{ .lhs = .none, .rhs = .none, .binding = .none };
    };

    pub fn stores(zir: *const Zir, tree: frontend.Ast, nodes: []const frontend.Ast.Node.Index, body: []const Inst.Index, operand: ?Inst.Ref, out: []FieldStore) !usize {
        var pos: usize = 0;
        for (nodes, out, 0..) |node, *field, index| {
            const discard = tree.nodeTag(node) == .identifier and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "_");
            field.* = .empty;
            if (operand) |base| {
                if (discard) continue;
                if (pos == body.len) return error.UnsupportedBody;
                const inst = zir.instructions.get(@backingInt(body[pos]));
                if (inst.tag != .elem_val_imm or inst.data.elem_val_imm.operand != base or inst.data.elem_val_imm.idx != index) return error.UnsupportedBody;
                field.rhs = body[pos].toRef();
                pos += 1;
            } else {
                // Operand instructions can separate stores. Never cross a
                // control-flow boundary or swallow another statement.
                while (pos < body.len) : (pos += 1) switch (zir.instructions.items(.tag)[@backingInt(body[pos])]) {
                    .store_node, .store_to_inferred_ptr, .ensure_result_non_error => break,
                    .block => {
                        // A fallback expression can be the value of this store.
                        if (pos + 1 >= body.len) return error.UnsupportedBody;
                        const next = zir.instructions.get(@backingInt(body[pos + 1]));
                        if (next.tag != .store_node and next.tag != .store_to_inferred_ptr) return error.UnsupportedBody;
                        if (zir.extraData(Inst.Bin, next.data.pl_node.payload_index).data.rhs != body[pos].toRef()) return error.UnsupportedBody;
                    },
                    .switch_block, .loop, .@"break", .ensure_result_used, .dbg_var_val, .dbg_var_ptr, .validate_destructure, .validate_ptr_array_init, .validate_ptr_struct_init => return error.UnsupportedBody,
                    else => {},
                };
            }
            if (pos == body.len) return error.UnsupportedBody;
            const inst = zir.instructions.get(@backingInt(body[pos]));
            pos += 1;
            if (discard) {
                if (inst.tag != .ensure_result_non_error) return error.UnsupportedBody;
                field.rhs = inst.data.un_node.operand;
                continue;
            }
            if (inst.tag != .store_node and inst.tag != .store_to_inferred_ptr) return error.UnsupportedBody;
            const store = zir.extraData(Inst.Bin, inst.data.pl_node.payload_index).data;
            if (operand != null and store.rhs != field.rhs) return error.UnsupportedBody;
            field.* = .{ .lhs = store.lhs, .rhs = store.rhs, .binding = .none };
        }
        return pos;
    }

    pub const Scope = enum { function, comptime_block };

    pub fn bindings(zir: *const Zir, tree: frontend.Ast, nodes: []const frontend.Ast.Node.Index, body: []const Inst.Index, out: []FieldStore, scope: Scope) !usize {
        var pos: usize = 0;
        for (nodes, out) |node, *field| {
            const decl = tree.fullVarDecl(node) orelse continue;
            const inferred = decl.ast.type_node == .none;
            field.binding = field.lhs;
            if (inferred or tree.tokenTag(decl.ast.mut_token) == .keyword_const) {
                if (pos == body.len) return error.UnsupportedBody;
                const ptr = zir.instructions.get(@backingInt(body[pos]));
                const tag: Inst.Tag = if (inferred) .resolve_inferred_alloc else .make_ptr_const;
                if (ptr.tag != tag or ptr.data.un_node.operand != field.lhs) return error.UnsupportedBody;
                field.binding = body[pos].toRef();
                pos += 1;
            }
            if (scope == .comptime_block) continue;
            if (pos == body.len) return error.UnsupportedBody;
            const dbg = zir.instructions.get(@backingInt(body[pos]));
            if (dbg.tag != .dbg_var_ptr or dbg.data.str_op.operand != field.binding) return error.UnsupportedBody;
            pos += 1;
        }
        return pos;
    }
};

/// AstGen closes each result location with a validation listing its
/// component pointers in source order. Each pointer owns one store or
/// nested validation. Consume these before publishing the local.
pub const Stores = struct {
    values: std.AutoHashMapUnmanaged(Inst.Ref, Inst.Ref),

    pub const empty: Stores = .{ .values = .empty };

    /// A result-location initializer writes through the allocation, but later
    /// reads name the const pointer AstGen makes after the final write.
    pub fn constantBinding(zir: *const Zir, write: Inst.Index, rest: []const Inst.Index) !struct { ty: Inst.Ref, ref: Inst.Ref } {
        const inst = zir.instructions.get(@backingInt(write));
        const dest = if (inst.tag == .store_node) zir.extraData(Inst.Bin, inst.data.pl_node.payload_index).data.lhs else destination(zir, write);
        const alloc = zir.instructions.get(@backingInt(dest.toIndex() orelse return error.UnsupportedBody));
        if (alloc.tag != .alloc or rest.len == 0) return error.UnsupportedBody;
        const binding = zir.instructions.get(@backingInt(rest[0]));
        if (binding.tag != .make_ptr_const or binding.data.un_node.operand != dest) return error.UnsupportedBody;
        return .{ .ty = alloc.data.un_node.operand, .ref = rest[0].toRef() };
    }

    /// Only the outer validation names the write. A field or element pointer
    /// produced by AstGen for the initializer belongs to that same write.
    pub fn isComponent(tag: Inst.Tag) bool {
        return tag == .array_init_elem_ptr or tag == .struct_init_field_ptr;
    }

    pub fn collect(s: *Stores, arena: Allocator, zir: *const Zir, i: Inst.Index) !bool {
        const inst = zir.instructions.get(@backingInt(i));
        const payload = inst.data.pl_node.payload_index;
        if (inst.tag == .store_node) {
            const bin = zir.extraData(Inst.Bin, payload).data;
            const ptr = bin.lhs.toIndex() orelse return false;
            if (!isComponent(zir.instructions.items(.tag)[@backingInt(ptr)])) return false;
            try s.values.putNoClobber(arena, bin.lhs, bin.rhs);
        } else {
            try s.values.putNoClobber(arena, destination(zir, i), i.toRef());
        }
        return true;
    }

    pub fn destination(zir: *const Zir, i: Inst.Index) Inst.Ref {
        const ptrs = components(zir, i);
        const first = zir.instructions.get(@backingInt(ptrs[0]));
        const base = if (zir.instructions.items(.tag)[@backingInt(i)] == .validate_ptr_array_init)
            zir.extraData(Inst.ElemPtrImm, first.data.pl_node.payload_index).data.ptr
        else
            zir.extraData(Inst.Field, first.data.pl_node.payload_index).data.lhs;
        return zir.instructions.get(@backingInt(base.toIndex().?)).data.un_node.operand;
    }

    pub fn components(zir: *const Zir, i: Inst.Index) []const Inst.Index {
        const header = zir.extraData(Inst.Block, zir.instructions.items(.data)[@backingInt(i)].pl_node.payload_index);
        return zir.bodySlice(header.end, header.data.body_len);
    }

    pub fn take(s: *Stores, ptr: Inst.Ref) !Inst.Ref {
        return (s.values.fetchRemove(ptr) orelse return error.UnsupportedExpression).value;
    }

    pub fn record(s: *Stores, zir: *const Zir, i: Inst.Index, scratch: []InitField) ![]const InitField {
        const ptrs = components(zir, i);
        if (ptrs.len > scratch.len) return error.MissingMember;
        const out = scratch[0..ptrs.len];
        for (ptrs, out) |ptr, *field| {
            const info = zir.extraData(Inst.Field, zir.instructions.items(.data)[@backingInt(ptr)].pl_node.payload_index).data;
            field.* = .{ .name = zir.nullTerminatedString(info.field_name_start), .operand = try s.take(ptr.toRef()), .result_location = ptr.toRef() };
        }
        return out;
    }
};

/// A contextual .{ ... } can have a type just like T{ ... }. Only the
/// untyped form returns .none. Preserve evaluation order, not layout order.
pub fn structInit(zir: *const Zir, i: Inst.Index, scratch: []InitField) !StructInit {
    if (zir.instructions.items(.tag)[@backingInt(i)] == .struct_init_ref) return error.UnsupportedExpression;
    return structInitOrRef(zir, i, scratch);
}

pub fn structInitOrRef(zir: *const Zir, i: Inst.Index, scratch: []InitField) !StructInit {
    const inst = zir.instructions.get(@backingInt(i));
    switch (inst.tag) {
        .struct_init, .struct_init_ref => {
            const header = zir.extraData(Inst.StructInit, inst.data.pl_node.payload_index);
            if (header.data.fields_len > scratch.len) return error.NoSpaceLeft;
            const out = scratch[0..header.data.fields_len];
            var cursor = header.end;
            var ty: Inst.Ref = .none;
            for (out) |*field| {
                const item = zir.extraData(Inst.StructInit.Item, cursor);
                cursor = item.end;
                const type_inst = zir.instructions.get(@backingInt(item.data.field_type));
                if (type_inst.tag != .struct_init_field_type) return error.UnsupportedExpression;
                const info = zir.extraData(Inst.FieldType, type_inst.data.pl_node.payload_index).data;
                ty = info.container_type;
                field.* = .{ .name = zir.nullTerminatedString(info.name_start), .operand = item.data.init, .result_location = item.data.field_type.toRef() };
            }
            return .{ .ty = ty, .fields = out };
        },
        .struct_init_anon => {
            const header = zir.extraData(Inst.StructInitAnon, inst.data.pl_node.payload_index);
            if (header.data.fields_len > scratch.len) return error.NoSpaceLeft;
            const out = scratch[0..header.data.fields_len];
            var cursor = header.end;
            for (out) |*field| {
                const item = zir.extraData(Inst.StructInitAnon.Item, cursor);
                cursor = item.end;
                field.* = .{ .name = zir.nullTerminatedString(item.data.field_name), .operand = item.data.init, .result_location = .none };
            }
            return .{ .ty = .none, .fields = out };
        },
        else => return error.UnsupportedExpression,
    }
}

/// Empty positional literals share the struct tags. Skip anonymous tuples
/// and references, which do not take the argument's type directly.
pub fn typedInitializer(zir: *const Zir, i: Inst.Index) !?ArrayInit {
    const inst = zir.instructions.get(@backingInt(i));
    return switch (inst.tag) {
        .array_init => try arrayInit(zir, i),
        .struct_init_empty, .struct_init_empty_result => .{ .ty = inst.data.un_node.operand, .operands = &.{} },
        else => null,
    };
}

pub fn arrayInit(zir: *const Zir, i: Inst.Index) !ArrayInit {
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .array_init and inst.tag != .array_init_ref and inst.tag != .array_init_anon) return error.UnsupportedExpression;
    const header = zir.extraData(Inst.MultiOp, inst.data.pl_node.payload_index);
    const refs = zir.refSlice(header.end, header.data.operands_len);
    if (inst.tag == .array_init_anon) return .{ .ty = .none, .operands = refs };
    return .{ .ty = refs[0], .operands = refs[1..] };
}

/// AstGen pushes a typed initializer's coercion into each if arm. Only
/// the exact destination can reapply that coercion to the selected value.
pub fn initializerOperand(zir: *const Zir, dest: Inst.Ref, ref: Inst.Ref) Inst.Ref {
    const i = ref.toIndex() orelse return ref;
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .as_node) return ref;
    const cast = zir.extraData(Inst.As, inst.data.pl_node.payload_index).data;
    const elem = zir.instructions.get(@backingInt(cast.dest_type.toIndex() orelse return ref));
    if (elem.tag != .elem_type) return ref;
    const ptr = zir.instructions.get(@backingInt(elem.data.un_node.operand.toIndex() orelse return ref));
    return if (ptr.tag == .typeof and ptr.data.un_node.operand == dest) cast.operand else ref;
}

pub fn pointerInitializer(zir: *const Zir, ref: Inst.Ref) Inst.Ref {
    const i = ref.toIndex() orelse return ref;
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .coerce_ptr_elem_ty) return ref;
    return zir.extraData(Inst.Bin, inst.data.pl_node.payload_index).data.rhs;
}

/// Only a contextual &.{ ... } gets its array type from the destination.
/// An explicit &[N]T{ ... } must keep its own type for coercion. AstGen
/// uses the empty struct instruction for &.{} regardless of its context.
pub fn referenceOperands(zir: *const Zir, i: Inst.Index) !?[]const Inst.Ref {
    switch (zir.instructions.items(.tag)[@backingInt(i)]) {
        .struct_init_empty_ref_result => return &.{},
        .array_init_ref => {
            const array = try arrayInit(zir, i);
            const ty = array.ty.toIndex() orelse return null;
            if (zir.instructions.items(.tag)[@backingInt(ty)] == .validate_array_init_ref_ty) return array.operands;
        },
        else => {},
    }
    return null;
}

pub fn structFieldError(layout: std.lang.Type.ContainerLayout, fixed: bool, has_default: bool, aligned: bool) ?[]const u8 {
    if (fixed) {
        if (!has_default) return "comptime field without default initialization value";
        switch (layout) {
            .auto => {},
            .@"extern" => return "extern struct fields cannot be marked comptime",
            .@"packed" => return "packed struct fields cannot be marked comptime",
        }
    }
    if (aligned and layout == .@"packed") return "packed struct fields cannot be aligned";
    return null;
}

test "comptime requirements precede packed alignment and runtime fields need no default" {
    try testing.expectEqualStrings("comptime field without default initialization value", structFieldError(.@"packed", true, false, true).?);
    try testing.expectEqualStrings("packed struct fields cannot be marked comptime", structFieldError(.@"packed", true, true, true).?);
    try testing.expectEqualStrings("packed struct fields cannot be aligned", structFieldError(.@"packed", false, false, true).?);
    try testing.expect(structFieldError(.@"packed", false, false, false) == null);
    try testing.expect(structFieldError(.@"extern", false, false, true) == null);
    try testing.expect(structFieldError(.auto, true, true, true) == null);
}

/// Only contextual initializers have the @Union field attribute type.
pub fn unionAlignment(zir: *const Zir, attr: Inst.Ref) !?Inst.Ref {
    const i = attr.toIndex() orelse return error.TypeMismatch;
    const initializer = zir.instructions.get(@backingInt(i));
    var buf: [1]InitField = undefined;
    const init: StructInit = switch (initializer.tag) {
        .struct_init_empty_result => .{ .ty = initializer.data.un_node.operand, .fields = &.{} },
        .struct_init => structInit(zir, i, &buf) catch return error.TypeMismatch,
        else => return error.TypeMismatch,
    };
    const elem = init.ty.toIndex() orelse return error.TypeMismatch;
    switch (zir.instructions.items(.tag)[@backingInt(elem)]) {
        .array_init_elem_type, .splat_op_result_ty => {},
        else => return error.TypeMismatch,
    }
    if (init.fields.len == 0) return null;
    const field = init.fields[0];
    if (!std.mem.eql(u8, field.name, "align")) return error.TypeMismatch;
    return if (field.operand == .null_value) null else field.operand;
}

/// A file initializer already runs at comptime. Its list operands precede
/// the constructor in the same body, not in separate comptime blocks.
pub fn reifiedDeclaration(zir: *const Zir, body: []const Inst.Index) bool {
    if (body.len < 2) return false;
    const last = zir.instructions.get(@backingInt(body[body.len - 1]));
    const owner = body[body.len - 2];
    if (last.tag != .break_inline or last.data.@"break".operand != owner.toRef()) return false;
    const result = zir.instructions.get(@backingInt(owner));
    if (result.tag != .extended) return false;
    return switch (result.data.extended.opcode) {
        .reify_enum, .reify_union, .reify_struct => true,
        else => false,
    };
}

test "only a returned container constructor defines the reified declaration" {
    var zir = try lower(
        \\const E = @Enum(u8, .exhaustive, &.{"x"}, &.{4});
        \\const U = @Union(.auto, E, &.{"x"}, &.{u8}, &@splat(.{}));
        \\const S = @Struct(.auto, null, &.{"n"}, &.{u32}, &@splat(.{}));
        \\const T = enum { x };
        \\const A = U;
        \\const N = @sizeOf(@Union(.auto, null, &.{"x"}, &.{u8}, &@splat(.{})));
    );
    defer zir.deinit(testing.allocator);
    for (zir.typeDecls(.main_struct_inst), [_]bool{ true, true, true, false, false, false }) |decl, expected| {
        try testing.expectEqual(expected, reifiedDeclaration(&zir, zir.getDeclaration(decl).value_body.?));
    }
}

/// AstGen elides the wrapper in an already comptime scope. Otherwise
/// unwrap the list only when doing so cannot discard a statement.
pub fn reifyOperand(zir: *const Zir, ref: Inst.Ref) !Inst.Index {
    const index = ref.toIndex() orelse return error.TypeMismatch;
    const block = zir.instructions.get(@backingInt(index));
    if (block.tag != .block_comptime) return index;
    const header = zir.extraData(Inst.BlockComptime, block.data.pl_node.payload_index);
    const body = zir.bodySlice(header.end, header.data.body_len);
    try checkReifyBody(zir, body);
    const end = zir.instructions.get(@backingInt(body[body.len - 1]));
    if (end.tag != .break_inline or zir.extraData(Inst.Break, end.data.@"break".payload_index).data.block_inst != index) return error.TypeMismatch;
    return end.data.@"break".operand.toIndex() orelse error.TypeMismatch;
}

pub fn checkReifyBody(zir: *const Zir, body: []const Inst.Index) !void {
    for (body[0 .. body.len - 1]) |inst| switch (zir.instructions.items(.tag)[@backingInt(inst)]) {
        .validate_ref_ty, .validate_array_init_ref_ty, .array_init_elem_type, .array_init_ref, .struct_init_empty_ref_result, .struct_init_empty_result, .int_type => {},
        .validate_struct_init_result_ty, .struct_init_field_type, .struct_init => {},
        .elem_type, .splat_op_result_ty, .as_node, .splat, .coerce_ptr_elem_ty, .ref => {},
        .str, .int, .negate, .slice_end => {},
        else => return error.TypeMismatch,
    };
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

fn value(zir: *const Zir, decl: Inst.Index) Inst.Index {
    const body = zir.getDeclaration(decl).value_body.?;
    return zir.instructions.get(@backingInt(body[body.len - 1])).data.@"break".operand.toIndex().?;
}

test "packed fields require a bit representation, not just a known size" {
    var zir = try lower(
        \\const A = packed struct { bits: u8 };
        \\const B = extern struct { bits: u8 };
        \\const C = packed union { bits: u8 };
        \\const D = enum { a, b };
        \\const E = enum(u1) { a, b };
        \\const F = enum(noreturn) {};
        \\const G = ?*u8;
        \\const H = []u8;
        \\const I = [1]u8;
    );
    defer zir.deinit(testing.allocator);
    const expected = [_]?Unpackable{ null, .non_packed_struct, null, .inferred_tag, null, .other, .pointer, .slice, .other };
    for (zir.getStructDecl(.main_struct_inst).decls, expected) |decl, issue|
        try testing.expectEqual(issue, unpackable(&zir, value(&zir, decl).toRef()));
}

test "only the owning local can consume an arm's result coercion" {
    var zir = try lower(
        \\fn f(comptime T: type, comptime yes: bool, x: T) T {
        \\    var a: T = if (yes) x else undefined;
        \\    a = x;
        \\    return a;
        \\}
    );
    defer zir.deinit(testing.allocator);
    const tags = zir.instructions.items(.tag);
    const dest: Inst.Index = @fromBackingInt(@as(u32, @intCast(std.mem.findScalar(Inst.Tag, tags, .alloc_mut).?)));
    for (tags, 0..) |tag, n| {
        if (tag != .as_node) continue;
        const i: Inst.Index = @fromBackingInt(@as(u32, @intCast(n)));
        const cast = zir.extraData(Inst.As, zir.instructions.get(n).data.pl_node.payload_index).data;
        if (cast.operand != .undef) continue;
        try testing.expectEqual(Inst.Ref.undef, initializerOperand(&zir, dest.toRef(), i.toRef()));
        try testing.expectEqual(i.toRef(), initializerOperand(&zir, .none, i.toRef()));
        return;
    }
    return error.MissingCoercion;
}

test "constant result locations require their own binding" {
    var zir = try lower("fn f() void { const a: [2]u8 = .{ 1, 2 }; const b: [2]u8 = .{ 3, 4 }; _ = a; _ = b; }");
    defer zir.deinit(testing.allocator);
    const body = zir.getFnInfo(value(&zir, zir.getStructDecl(.main_struct_inst).decls[0])).body;
    var first: ?Inst.Index = null;
    for (body, 0..) |i, pos| {
        if (zir.instructions.items(.tag)[@backingInt(i)] != .validate_ptr_array_init) continue;
        const rest = body[pos + 1 ..];
        const binding = try Stores.constantBinding(&zir, i, rest);
        try testing.expectEqual(rest[0].toRef(), binding.ref);
        try testing.expectError(error.UnsupportedBody, Stores.constantBinding(&zir, i, &.{}));
        if (first) |other| {
            try testing.expectError(error.UnsupportedBody, Stores.constantBinding(&zir, other, rest));
            return;
        }
        first = i;
    }
    return error.MissingValidation;
}

test "destructure skips discarded projections without shifting later bindings" {
    const gpa = testing.allocator;
    var tree = try frontend.Ast.parse(gpa,
        \\test {
        \\    const a, _, var b: u16 = [_]u8{ 3, 5, 7 };
        \\    b += a;
        \\}
    , .{ .language = .zig_0_17 });
    defer tree.deinit(gpa);
    var zir = try frontend.AstGen.generate(gpa, tree);
    defer zir.deinit(gpa);
    try testing.expect(!zir.hasCompileErrors());
    const block = tree.nodeData(tree.rootDecls()[0]).opt_token_and_node[1];
    var buf: [2]frontend.Ast.Node.Index = undefined;
    const stmt = tree.blockStatements(&buf, block).?[0];
    const nodes = tree.assignDestructure(stmt).ast.variables;
    const body = zir.getFnInfo(value(&zir, zir.getStructDecl(.main_struct_inst).decls[0])).body;
    for (body, 0..) |i, pos| {
        const inst = zir.instructions.get(@backingInt(i));
        if (inst.tag != .validate_destructure) continue;
        const operand = zir.extraData(Inst.ValidateDestructure, inst.data.pl_node.payload_index).data.operand;
        const items = body[pos + 1 ..];
        var out: [3]Destructure.FieldStore = undefined;
        for (0..4) |n| try testing.expectError(error.UnsupportedBody, Destructure.stores(&zir, tree, nodes, items[0..n], operand, &out));
        try testing.expectEqual(4, try Destructure.stores(&zir, tree, nodes, items, operand, &out));
        try testing.expectEqual(3, try Destructure.bindings(&zir, tree, nodes, items[4..], &out, .function));
        try testing.expectEqual(items[4].toRef(), out[0].binding);
        try testing.expectEqual(Destructure.FieldStore.empty, out[1]);
        try testing.expectEqual(out[2].lhs, out[2].binding);
        try testing.expectEqual(2, zir.instructions.get(@backingInt(out[2].rhs.toIndex().?)).data.elem_val_imm.idx);
        return;
    }
    return error.MissingValidation;
}

test "field lookup agrees with Zig, including implicit void and namespace-only names" {
    const S = struct {
        x: u16 = 7,
        y: bool,
        pub const other = 1;
    };
    const U = union(enum) { x: u32, y };
    const E = enum { x, y };
    var zir = try lower(
        \\const S = struct { x: u16 = 7, y: bool, pub const other = 1; };
        \\const U = union(enum) { x: u32, y };
        \\const E = enum { x, y };
    );
    defer zir.deinit(testing.allocator);
    const decls = zir.getStructDecl(.main_struct_inst).decls;
    inline for (.{ S, U, E }, 0..) |T, idx| {
        const owner = value(&zir, decls[idx]);
        inline for (.{ "x", "y", "other", "X", "" }) |name| {
            const found = try member(&zir, owner, name);
            try testing.expectEqual(@hasField(T, name), found != null);
            if (@hasField(T, name)) {
                if (T == E) {
                    try testing.expect(found.? == .tag);
                } else {
                    const body = found.?.payload.body;
                    const actual = if (body) |b| zir.instructions.get(@backingInt(b[b.len - 1])).data.@"break".operand else Inst.Ref.void_type;
                    const expected = @field(Inst.Ref, @typeName(@FieldType(T, name)) ++ "_type");
                    try testing.expectEqual(expected, actual);
                }
            }
        }
    }
}

test "initializer issues follow required fields, not declaration count or storage size" {
    var zir = try lower(
        \\const S = struct { z: void, opt: u8 = 2, a: u8, const lazy = @compileError("unused"); };
    );
    defer zir.deinit(testing.allocator);
    const owner = value(&zir, zir.getStructDecl(.main_struct_inst).decls[0]);
    var scratch = std.heap.ArenaAllocator.init(testing.allocator);
    defer scratch.deinit();
    const arena = scratch.allocator();
    const items = [_]InitField{
        .{ .name = "a", .operand = .none, .result_location = .none },
        .{ .name = "z", .operand = .none, .result_location = .none },
        .{ .name = "lazy", .operand = .none, .result_location = .none },
    };
    try testing.expect(try structIssue(arena, &zir, owner, items[0..2]) == null);
    try testing.expectEqual(@as(usize, 1), (try structIssue(arena, &zir, owner, items[1..])).?.unknown);
    const missing = (try structIssue(arena, &zir, owner, &.{})).?.missing;
    try testing.expectEqual(2, missing.len);
    try testing.expectEqualStrings("z", missing[0]);
    try testing.expectEqualStrings("a", missing[1]);
}

test "only contextual references borrow the destination's array shape" {
    var zir = try lower(
        \\const a: [:7]const u8 = &.{ 1, 0 };
        \\const b: [*:7]const u8 = &.{};
        \\const c: *const [2:7]u8 = &[_:7]u8{ 1, 0 };
        \\const d = &.{ 1, 0 };
    );
    defer zir.deinit(testing.allocator);
    const decls = zir.getStructDecl(.main_struct_inst).decls;
    try testing.expectEqualSlices(Inst.Ref, &.{ .one, .zero }, (try referenceOperands(&zir, value(&zir, decls[0]))).?);
    try testing.expectEqual(0, (try referenceOperands(&zir, value(&zir, decls[1]))).?.len);
    for (decls[2..]) |decl| try testing.expectEqual(null, try referenceOperands(&zir, value(&zir, decl)));
}

test "inferred array length, contextual and explicit structs preserve source order" {
    var zir = try lower(
        \\const Point = struct { x: u8, y: u32, fn sum(p: Point) u32 { return p.x + p.y; } };
        \\const points = [_]Point{ .{ .y = 1, .x = 0 }, Point{ .x = 1, .y = 0 } };
    );
    defer zir.deinit(testing.allocator);
    const decls = zir.getStructDecl(.main_struct_inst).decls;
    const point = value(&zir, decls[0]);
    var buf: [2]Field = undefined;
    try testing.expectError(error.NoSpaceLeft, fields(&zir, point, buf[0..1]));
    const fs = try fields(&zir, point, &buf);
    try testing.expectEqual(2, fs.len);
    try testing.expectEqualStrings("x", fs[0].name);
    try testing.expectEqual(Inst.Ref.u8_type, fs[0].ty);
    try testing.expectEqualStrings("y", fs[1].name);
    try testing.expectEqual(Inst.Ref.u32_type, fs[1].ty);

    const array = try arrayInit(&zir, value(&zir, decls[1]));
    try testing.expectEqual(2, array.operands.len);
    const ty = zir.instructions.get(@backingInt(array.ty.toIndex().?));
    try testing.expectEqual(Inst.Tag.array_type, ty.tag);
    const elem = zir.extraData(Inst.Bin, ty.data.pl_node.payload_index).data.rhs;
    var scratch: [2]InitField = undefined;
    try testing.expectError(error.NoSpaceLeft, structInit(&zir, array.operands[0].toIndex().?, scratch[0..1]));
    for (array.operands, 0..) |ref, idx| {
        const init = try structInit(&zir, ref.toIndex().?, &scratch);
        if (idx == 0) try testing.expectEqual(elem, init.ty);
        try testing.expect(init.ty != .none);
        try testing.expectEqual(2, init.fields.len);
        try testing.expectEqualStrings(if (idx == 0) "y" else "x", init.fields[0].name);
        try testing.expectEqualStrings(if (idx == 0) "x" else "y", init.fields[1].name);
        try testing.expectEqual(Inst.Ref.one, init.fields[0].operand);
        try testing.expectEqual(Inst.Ref.zero, init.fields[1].operand);
    }
}

test "untyped initializers and unsupported shapes" {
    var zir = try lower(
        \\const items = .{ .{ .z = 1 }, 0 };
        \\const Defaults = struct { x: u8 = 0, y: bool };
        \\const Tuple = struct { u8, bool };
    );
    defer zir.deinit(testing.allocator);
    const decls = zir.getStructDecl(.main_struct_inst).decls;
    const items = value(&zir, decls[0]);
    const array = try arrayInit(&zir, items);
    try testing.expectEqual(Inst.Ref.none, array.ty);
    try testing.expectEqual(2, array.operands.len);
    try testing.expectEqual(Inst.Ref.zero, array.operands[1]);
    var scratch: [1]InitField = undefined;
    const init = try structInit(&zir, array.operands[0].toIndex().?, &scratch);
    try testing.expectEqual(Inst.Ref.none, init.ty);
    try testing.expectEqualStrings("z", init.fields[0].name);
    try testing.expectEqual(Inst.Ref.one, init.fields[0].operand);
    try testing.expectError(error.UnsupportedExpression, structInit(&zir, items, &scratch));
    try testing.expectError(error.UnsupportedExpression, arrayInit(&zir, array.operands[0].toIndex().?));
    var buf: [2]Field = undefined;
    const fs = try fields(&zir, value(&zir, decls[1]), &buf);
    const body = fs[0].default_body.?;
    try testing.expectEqual(Inst.Ref.zero, zir.instructions.get(@backingInt(body[body.len - 1])).data.@"break".operand);
    try testing.expect(fs[1].default_body == null);
    try testing.expectError(error.UnsupportedDeclaration, fields(&zir, value(&zir, decls[2]), &buf));
}

test "tuple declarations and reified type lists preserve void slots and defaults" {
    var zir = try lower(
        \\const A = struct { u8, void, comptime u32 = 1 };
        \\const B = @Tuple(&.{ u8, void, u32 });
        \\const C = @Tuple(&.{});
    );
    defer zir.deinit(testing.allocator);
    const decls = zir.getStructDecl(.main_struct_inst).decls;
    for (decls[0..2], 0..) |decl, index| {
        const tuple = try Tuple.read(&zir, value(&zir, decl));
        try testing.expectEqual(3, tuple.len());
        for ([_]Inst.Ref{ .u8_type, .void_type, .u32_type }, 0..) |ty, i| {
            try testing.expectEqual(ty, tuple.field(i).ty);
            try testing.expectEqual(if (index == 0 and i == 2) Inst.Ref.one else Inst.Ref.none, tuple.field(i).default);
        }
    }
    try testing.expectEqual(0, (try Tuple.read(&zir, value(&zir, decls[2]))).len());
}

test "tuple field names are canonical decimal indices" {
    try testing.expectEqual(0, try Tuple.memberIndex(1, "0"));
    try testing.expectEqual(12, try Tuple.memberIndex(13, "12"));
    try testing.expectError(error.IndexOutOfBounds, Tuple.memberIndex(12, "12"));
    for ([_][]const u8{ "", "00", "01", "+1", "1_2", "len" }) |name| {
        try testing.expectError(error.MissingMember, Tuple.memberIndex(13, name));
    }
}
