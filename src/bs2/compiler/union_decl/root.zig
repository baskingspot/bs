//! Non-packed union syntax in successful AstGen output. Names and unresolved
//! refs borrow this revision's ZIR. Consume through null to check every field.

const std = @import("std");
const testing = std.testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;
const Inst = Zir.Inst;

/// Zig 0.17 requires the same names in the same order. Once checked,
/// a payload index also indexes the enum's (possibly sparse) values.
pub const Mismatch = union(enum) {
    extra: usize,
    missing: usize,
    order: struct { field: usize, tag: usize },
};

pub const Fields = std.array_hash_map.String(Inst.Ref);
pub const Tags = std.array_hash_map.String(i130);

pub fn checkTag(fields: *const Fields, tags: *const Tags) ?Mismatch {
    if (fields.count() == tags.count()) {
        for (fields.keys(), tags.keys()) |field, tag| {
            if (!std.mem.eql(u8, field, tag)) break;
        } else return null;
    }
    // Zig diagnoses unknown names before omissions, and omissions before order.
    for (fields.keys(), 0..) |name, i| if (!tags.contains(name)) return .{ .extra = i };
    var order: ?Mismatch = null;
    for (tags.keys(), 0..) |name, i| {
        const j = fields.getIndex(name) orelse return .{ .missing = i };
        if (i != j and order == null) order = .{ .order = .{ .field = j, .tag = i } };
    }
    return order;
}

/// Map the discriminant to a field. Sema checks whether that field needs
/// an initializer, just as it does for a tag supplied by name.
pub fn fromTag(values: []const i130, value: i130) !usize {
    return std.mem.findScalar(i130, values, value) orelse error.InvalidEnumTag;
}

test "sparse signed tags select payloads by value, not index" {
    const values: []const i130 = &.{ 2, -3, 42 };
    try testing.expectEqual(1, try fromTag(values, -3));
    try testing.expectEqual(2, try fromTag(values, 42));
    try testing.expectError(error.InvalidEnumTag, fromTag(values, 1));
}

test "a named tag covers the union in declaration order" {
    const gpa = testing.allocator;
    var fields: Fields = .empty;
    defer fields.deinit(gpa);
    var tags: Tags = .empty;
    defer tags.deinit(gpa);
    try testing.expectEqual(null, checkTag(&fields, &tags));
    try fields.put(gpa, "b", .void_type);
    try testing.expectEqual(0, checkTag(&fields, &tags).?.extra);
    try tags.put(gpa, "b", -7);
    try testing.expectEqual(null, checkTag(&fields, &tags));
    try tags.put(gpa, "a", 9);
    fields.clearRetainingCapacity();
    try testing.expectEqual(0, checkTag(&fields, &tags).?.missing);
    try fields.put(gpa, "a", .u8_type);
    try fields.put(gpa, "b", .void_type);
    try testing.expectEqualDeep(Mismatch{ .order = .{ .field = 1, .tag = 0 } }, checkTag(&fields, &tags).?);
    try tags.put(gpa, "c", 10);
    try testing.expectEqual(2, checkTag(&fields, &tags).?.missing);
    try fields.put(gpa, "d", .void_type);
    try testing.expectEqual(2, checkTag(&fields, &tags).?.extra);
}

pub const Declaration = struct {
    zir: *const Zir,
    owner: Inst.Index,
    tag: Tag,
    fields: Zir.UnwrappedUnionDecl.FieldIterator,

    pub const Tag = union(enum) { ordinary, @"extern", inferred, backing: Inst.Ref, explicit: Inst.Ref };

    pub const Field = struct {
        name: []const u8,
        payload: Inst.Ref,
        type_body: ?[]const Inst.Index,
        value: ?Inst.Ref,
        align_body: ?[]const Inst.Index,
    };

    pub fn next(d: *Declaration) !?Field {
        const f = d.fields.next() orelse return null;
        if (f.type_body == null and (d.tag == .ordinary or d.tag == .@"extern")) return error.UnsupportedUnionType;
        return .{
            .name = d.zir.nullTerminatedString(f.name),
            .payload = if (f.type_body) |body| try payloadType(d.zir, d.owner, body) else .void_type,
            .type_body = f.type_body,
            .value = if (f.value_body) |body| try result(d.zir, d.owner, body, .value) else null,
            .align_body = f.align_body,
        };
    }
};

pub fn read(zir: *const Zir, owner: Inst.Index) !Declaration {
    if (zir.getUnionDecl(owner).field_align_body_lens != null) return error.UnsupportedUnionAlignment;
    return readWithAlignment(zir, owner);
}

pub fn readWithAlignment(zir: *const Zir, owner: Inst.Index) !Declaration {
    const decl = zir.getUnionDecl(owner);
    const tag: Declaration.Tag = switch (decl.kind) {
        .auto => .ordinary,
        .@"extern" => .@"extern",
        .tagged_enum => .inferred,
        .tagged_enum_explicit => .{ .backing = try result(zir, owner, decl.arg_type_body.?, .type) },
        .tagged_explicit => .{ .explicit = try result(zir, owner, decl.arg_type_body.?, .type) },
        else => return error.UnsupportedUnionLayout,
    };
    // Captures can belong solely to lazy namespace declarations. Reject
    // a capture only when a field or tag actually reads it.
    if (decl.field_names.len == 0) return error.EmptyUnion;
    return .{
        .zir = zir,
        .owner = owner,
        .tag = tag,
        .fields = decl.iterateFields(),
    };
}

pub fn payloadType(zir: *const Zir, owner: Inst.Index, body: []const Inst.Index) !Inst.Ref {
    return result(zir, owner, body, .payload);
}

fn isThis(zir: *const Zir, ref: Inst.Ref) bool {
    const i = ref.toIndex() orelse return false;
    return zir.instructions.items(.tag)[@backingInt(i)] == .extended and zir.instructions.items(.data)[@backingInt(i)].extended.opcode == .this;
}

// Never skip a call, effect or branch to reach a simple result.
fn result(zir: *const Zir, owner: Inst.Index, body: []const Inst.Index, comptime kind: enum { type, payload, value }) !Inst.Ref {
    const unsupported = if (kind == .value) error.UnsupportedUnionValue else error.UnsupportedUnionType;
    const last = zir.instructions.get(@backingInt(body[body.len - 1]));
    if (last.tag != .break_inline) return unsupported;
    const br = last.data.@"break";
    if (zir.extraData(Inst.Break, br.payload_index).data.block_inst != owner) return unsupported;
    for (body[0 .. body.len - 1]) |i| switch (zir.instructions.items(.tag)[@backingInt(i)]) {
        .dbg_stmt => {},
        .extended => switch (zir.instructions.items(.data)[@backingInt(i)].extended.opcode) {
            .closure_get => if (kind == .value and br.operand != i.toRef()) return error.UnsupportedUnionCapture,
            .std_lang_value => if (kind != .payload) return unsupported,
            .this, .struct_decl, .tuple_decl, .union_decl, .enum_decl => if (kind == .value) return unsupported,
            else => return unsupported,
        },
        .decl_val, .decl_ref, .field_ptr, .field_ptr_load, .int_type, .ptr_type, .array_type, .error_set_decl => if (kind == .value) return unsupported,
        .import => if (kind != .payload) return unsupported,
        // `union(@This().Tag)` names a tag declared in the union itself.
        .ref => if (kind == .value or (kind == .type and !isThis(zir, zir.instructions.items(.data)[@backingInt(i)].un_tok.operand))) return unsupported,
        .vector_type, .optional_type, .error_union_type => if (kind != .payload) return unsupported,
        .decl_literal, .reify_int, .str => if (kind != .payload) return unsupported,
        .call, .field_call, .field_type_ref => if (kind != .payload or br.operand != i.toRef()) return unsupported,
        .block => {
            // Forward the whole conditional, never an arbitrary block's final value.
            if (kind != .payload or body.len != 2 or br.operand != i.toRef()) return unsupported;
            const block = zir.extraData(Inst.Block, zir.instructions.items(.data)[@backingInt(i)].pl_node.payload_index);
            const inner = zir.bodySlice(block.end, block.data.body_len);
            if (zir.instructions.items(.tag)[@backingInt(inner[inner.len - 1])] != .condbr) return unsupported;
        },
        .block_inline => {
            if (kind == .payload and body.len == 2 and br.operand == i.toRef()) continue;
            if (kind == .value or body.len != 3 or body[0] != i) return unsupported;
            const ptr = zir.instructions.get(@backingInt(body[1]));
            if (ptr.tag != .ptr_type or zir.extraData(Inst.PtrType, ptr.data.ptr_type.payload_index).data.elem_type != i.toRef()) return unsupported;
        },
        .int => {}, // Also an array length.
        .negate => if (kind != .value) return unsupported,
        else => return unsupported,
    };
    return br.operand;
}

fn generate(source: [:0]const u8) !Zir {
    const gpa = testing.allocator;
    var tree = try frontend.Ast.parse(gpa, source, .{ .language = .zig_0_17 });
    defer tree.deinit(gpa);
    try testing.expectEqual(0, tree.errors.len);
    var zir = try frontend.AstGen.generate(gpa, tree);
    errdefer zir.deinit(gpa);
    try testing.expect(!zir.hasCompileErrors());
    return zir;
}

fn firstUnion(zir: *const Zir) !Declaration {
    for (zir.instructions.items(.tag), zir.instructions.items(.data), 0..) |tag, data, i| {
        if (tag == .extended and data.extended.opcode == .union_decl) return read(zir, @fromBackingInt(@intCast(i)));
    }
    return error.MissingUnion;
}

test "inline inferred tag, quoted name, omitted and explicit void" {
    var zir = try generate("const info = @typeInfo(union(enum) { A, @\"b-c\": i32, C: void });");
    defer zir.deinit(testing.allocator);
    var d = try firstUnion(&zir);
    try testing.expect(d.tag == .inferred);
    for ([_][]const u8{ "A", "b-c", "C" }, [_]Inst.Ref{ .void_type, .i32_type, .void_type }) |name, ty| {
        const f = (try d.next()).?;
        try testing.expectEqualStrings(name, f.name);
        try testing.expectEqual(ty, f.payload);
        try testing.expectEqual(null, f.value);
    }
    try testing.expectEqual(null, try d.next());
}

test "named enum and generated enum with backing integer stay distinct" {
    var named = try generate("const Letter = enum { A, B, C }; const U = union(Letter) { A: i32, B: f64, C: bool };");
    defer named.deinit(testing.allocator);
    var u = try firstUnion(&named);
    const tag = named.instructions.get(@backingInt(u.tag.explicit.toIndex().?));
    try testing.expectEqual(.decl_val, tag.tag);
    try testing.expectEqualStrings("Letter", tag.data.str_tok.get(named));
    for ([_]Inst.Ref{ .i32_type, .f64_type, .bool_type }) |ty| try testing.expectEqual(ty, (try u.next()).?.payload);
    try testing.expectEqual(null, try u.next());

    var backed = try generate("const U = union(enum(u32)) { A = 20, B: u8, C = 1 };");
    defer backed.deinit(testing.allocator);
    var d = try firstUnion(&backed);
    try testing.expectEqual(.u32_type, d.tag.backing);
    const value = (try d.next()).?.value.?.toIndex().?;
    try testing.expectEqual(20, backed.instructions.get(@backingInt(value)).data.int);
    const b = (try d.next()).?;
    try testing.expectEqual(.u8_type, b.payload);
    try testing.expectEqual(null, b.value);
    try testing.expectEqual(.one, (try d.next()).?.value.?);
    try testing.expectEqual(null, try d.next());
}

test "ordinary and extern unions have no language tag" {
    inline for (.{ "", "extern " }, .{ .ordinary, .@"extern" }) |prefix, kind| {
        var zir = try generate("const U = " ++ prefix ++ "union { a: u8, b: f64 };");
        defer zir.deinit(testing.allocator);
        var d = try firstUnion(&zir);
        try testing.expect(d.tag == kind);
        try testing.expectEqual(.u8_type, (try d.next()).?.payload);
        try testing.expectEqual(.f64_type, (try d.next()).?.payload);
        try testing.expectEqual(null, try d.next());
    }
}

test "unsupported declarations and field bodies fail at their own boundary" {
    inline for (.{
        .{ "const U = packed union { a: u8 };", error.UnsupportedUnionLayout },
        .{ "const U = union(enum) { a: u8 align(8) };", error.UnsupportedUnionAlignment },
        .{ "fn tag() type { return u8; } const U = union(tag()) { a: u8 };", error.UnsupportedUnionType },
    }) |case| {
        var zir = try generate(case[0]);
        defer zir.deinit(testing.allocator);
        try testing.expectError(case[1], firstUnion(&zir));
    }
    var captured = try generate("fn U(comptime T: type) type { return union(enum) { a: T }; }");
    defer captured.deinit(testing.allocator);
    var union_type = try firstUnion(&captured);
    const payload = (try union_type.next()).?.payload.toIndex().?;
    try testing.expectEqual(Inst.Extended.closure_get, captured.instructions.get(@backingInt(payload)).data.extended.opcode);
    inline for (.{
        .{ "union(enum) { a, b: blk: { run(); break :blk u8; } }", error.UnsupportedUnionType },
        .{ "union(enum(u8)) { a, b = tag() }", error.UnsupportedUnionValue },
    }) |case| {
        var zir = try generate("fn run() void {} fn tag() u8 { return 2; } const U = " ++ case[0] ++ ";");
        defer zir.deinit(testing.allocator);
        var d = try firstUnion(&zir);
        try testing.expectEqualStrings("a", (try d.next()).?.name);
        try testing.expectError(case[1], d.next());
    }
}
