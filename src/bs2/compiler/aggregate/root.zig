//! Aggregate initializers from successful AstGen output. Names and array
//! operands borrow the ZIR. Field lists borrow the caller's scratch.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;
const Inst = Zir.Inst;

pub const Field = struct { name: []const u8, ty: Inst.Ref, type_body: []const Inst.Index, default_body: ?[]const Inst.Index };

pub fn fields(zir: *const Zir, i: Inst.Index, scratch: []Field) ![]const Field {
    return structFields(zir, i, scratch, false);
}

pub fn structFields(zir: *const Zir, i: Inst.Index, scratch: []Field, captures: bool) ![]const Field {
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .extended or inst.data.extended.opcode != .struct_decl) return error.UnsupportedDeclaration;
    const decl = zir.getStructDecl(i);
    if ((!captures and (decl.layout == .@"packed" or decl.captures.len != 0)) or
        decl.field_align_body_lens != null or
        decl.field_comptime_bits != null) return error.UnsupportedDeclaration;
    if (decl.field_names.len > scratch.len) return error.NoSpaceLeft;
    var it = decl.iterateFields();
    while (it.next()) |field| {
        const last = zir.instructions.get(@backingInt(field.type_body[field.type_body.len - 1]));
        if (last.tag != .break_inline) return error.UnsupportedDeclaration;
        scratch[field.idx] = .{ .name = zir.nullTerminatedString(field.name), .ty = last.data.@"break".operand, .type_body = field.type_body, .default_body = field.default_body };
    }
    return scratch[0..decl.field_names.len];
}

pub const InitField = struct { name: []const u8, operand: Inst.Ref };
pub const StructInit = struct { ty: Inst.Ref, fields: []const InitField };
pub const ArrayInit = struct { ty: Inst.Ref, operands: []const Inst.Ref };

/// AstGen closes each result location with a validation listing its
/// component pointers in source order. Each pointer owns one store or
/// nested validation. Consume these before publishing the local.
pub const Stores = struct {
    values: std.AutoHashMapUnmanaged(Inst.Ref, Inst.Ref),

    pub const empty: Stores = .{ .values = .empty };

    pub fn collect(s: *Stores, arena: Allocator, zir: *const Zir, i: Inst.Index) !bool {
        const inst = zir.instructions.get(@backingInt(i));
        const payload = inst.data.pl_node.payload_index;
        if (inst.tag == .store_node) {
            const bin = zir.extraData(Inst.Bin, payload).data;
            const ptr = bin.lhs.toIndex() orelse return false;
            switch (zir.instructions.items(.tag)[@backingInt(ptr)]) {
                .array_init_elem_ptr, .struct_init_field_ptr => try s.values.putNoClobber(arena, bin.lhs, bin.rhs),
                else => return false,
            }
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
            field.* = .{ .name = zir.nullTerminatedString(info.field_name_start), .operand = try s.take(ptr.toRef()) };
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
                field.* = .{ .name = zir.nullTerminatedString(info.name_start), .operand = item.data.init };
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
                field.* = .{ .name = zir.nullTerminatedString(item.data.field_name), .operand = item.data.init };
            }
            return .{ .ty = .none, .fields = out };
        },
        else => return error.UnsupportedExpression,
    }
}

pub fn arrayInit(zir: *const Zir, i: Inst.Index) !ArrayInit {
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .array_init and inst.tag != .array_init_ref and inst.tag != .array_init_anon) return error.UnsupportedExpression;
    const header = zir.extraData(Inst.MultiOp, inst.data.pl_node.payload_index);
    const refs = zir.refSlice(header.end, header.data.operands_len);
    if (inst.tag == .array_init_anon) return .{ .ty = .none, .operands = refs };
    return .{ .ty = refs[0], .operands = refs[1..] };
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
