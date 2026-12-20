//! A cast whose type depends on a missing result location. Offsets use
//! the enclosing declaration's baseline, just like the borrowed ZIR.

const std = @import("std");
const testing = std.testing;

const aggregate = @import("aggregate");
const frontend = @import("frontend");
const ungroup = @import("iteration").ungroup;

const Cast = @This();
const Ast = frontend.Ast;
const Zir = frontend.Zir;
const Inst = Zir.Inst;

node: Ast.Node.Offset,
origin: ?Ast.Node.Offset,
/// Combined pointer casts may require the name of an inner builtin.
builtin: ?[]const u8,

pub const UnknownResult = union(enum) {
    anytype_call: Inst.Index,
    opaque_pointer,
};

/// Search initializer operands in source order. Only membership in the
/// caller's local bindings matters; a bound value already has a type.
pub fn first(zir: *const Zir, ref: Inst.Ref, cause: UnknownResult, locals: anytype) !?Cast {
    return find(zir, ref, cause, locals, 0);
}

fn find(zir: *const Zir, ref: Inst.Ref, cause: UnknownResult, locals: anytype, depth: u32) error{ ExpressionTooDeep, UnsupportedExpression }!?Cast {
    const i = ref.toIndex() orelse return null;
    if (locals.contains(ref)) return null;
    if (depth >= 64) return error.ExpressionTooDeep;
    const inst = zir.instructions.get(@backingInt(i));
    const data = inst.data;
    var name: ?[]const u8 = null;
    const cast: Inst.BinNode = switch (inst.tag) {
        .ref => return find(zir, aggregate.pointerInitializer(zir, data.un_tok.operand), cause, locals, depth + 1),
        .struct_init, .struct_init_ref => {
            const header = zir.extraData(Inst.StructInit, data.pl_node.payload_index);
            var cursor = header.end;
            for (0..header.data.fields_len) |_| {
                const item = zir.extraData(Inst.StructInit.Item, cursor);
                if (try find(zir, item.data.init, cause, locals, depth + 1)) |site| return site;
                cursor = item.end;
            }
            return null;
        },
        .array_init, .array_init_ref => {
            for ((try aggregate.arrayInit(zir, i)).operands) |operand| {
                if (try find(zir, operand, cause, locals, depth + 1)) |site| return site;
            }
            return null;
        },
        .ptr_from_int, .ptr_cast, .int_cast, .int_from_float, .enum_from_int, .float_cast, .float_from_int, .truncate, .bitcast, .from_backing_int, .splat => blk: {
            const bin = zir.extraData(Inst.Bin, data.pl_node.payload_index).data;
            break :blk .{ .node = data.pl_node.src_node, .lhs = bin.lhs, .rhs = bin.rhs };
        },
        .extended => blk: {
            const ext = data.extended;
            switch (ext.opcode) {
                .ptr_cast_full => {
                    const flags: Inst.FullPtrCastFlags = @bitCast(@as(u5, @intCast(ext.small)));
                    name = flags.needResultTypeBuiltinName();
                },
                .error_cast => {},
                else => return null,
            }
            break :blk zir.extraData(Inst.BinNode, ext.operand).data;
        },
        else => return null,
    };
    return trace(zir, cast, name, cause);
}

// Explicit types end the search. Pointer projections are transparent for
// a call, but are themselves the missing type for an opaque pointer.
fn trace(zir: *const Zir, cast: Inst.BinNode, name: ?[]const u8, cause: UnknownResult) ?Cast {
    var dest = cast.lhs;
    const origin: ?Ast.Node.Offset = while (dest.toIndex()) |i| {
        const inst = zir.instructions.get(@backingInt(i));
        const data = inst.data;
        dest = switch (inst.tag) {
            .struct_init_field_type => zir.extraData(Inst.FieldType, data.pl_node.payload_index).data.container_type,
            .array_init_elem_type => data.bin.lhs,
            .elem_type => if (cause == .opaque_pointer) break data.un_node.src_node else data.un_node.operand,
            .validate_array_init_ref_ty => if (cause == .opaque_pointer) break null else zir.extraData(Inst.ArrayInitRefTy, data.pl_node.payload_index).data.ptr_ty,
            else => {
                if (cause == .anytype_call and i == cause.anytype_call) break data.pl_node.src_node;
                return null;
            },
        };
    } else return null;
    return .{ .node = cast.node, .builtin = name, .origin = origin };
}

// These calls have a single value operand. The enclosing ZIR still owns
// each conversion, including the precision of an inner @as.
pub fn operandNode(tree: Ast, initializer: Ast.Node.Index) Ast.Node.Index {
    var node = ungroup(tree, initializer);
    var buf: [2]Ast.Node.Index = undefined;
    while (tree.builtinCallParams(&buf, node)) |args| {
        const name = tree.tokenSlice(tree.nodeMainToken(node));
        const info = frontend.BuiltinFn.get(tree.language, name) orelse break;
        node = ungroup(tree, switch (info.tag) {
            .as => args[1],
            .float_cast,
            .float_from_int,
            .int_from_float,
            .int_cast,
            .bit_cast,
            .truncate,
            .floor,
            .ceil,
            .trunc,
            .round,
            => args[0],
            else => break,
        });
    }
    return node;
}

test "operand sites peel scalar conversions and groups, not unrelated builtins" {
    var tree = try Ast.parse(testing.allocator,
        \\const a = (@as(f64, @floatCast((@round(@as(f32, (value)))))));
        \\const b = @intCast(@abs(value));
    , .{ .language = .zig_0_17 });
    defer tree.deinit(testing.allocator);
    try testing.expectEqual(0, tree.errors.len);
    for (tree.rootDecls(), [_][]const u8{ "value", "@abs(value)" }) |decl, expected| {
        const init = tree.fullVarDecl(decl).?.ast.init_node.unwrap().?;
        try testing.expectEqualStrings(expected, tree.getNodeSource(operandNode(tree, init)));
    }
}

test "only the owning call lacks a result type, and bound fields stop the search" {
    var tree = try Ast.parse(testing.allocator,
        \\fn accept(_: anytype) void {}
        \\fn f(n: u8) void {
        \\    accept(.{ .v = .{ .a = @as(u16, @intCast(n)) } });
        \\    accept(.{ .v = .{ .a = @intCast(n), .b = @floatFromInt(n) } });
        \\    accept(&.{ @as(u16, @intCast(n)), @truncate(n) });
        \\    accept(&@intCast(n));
        \\    accept(@alignCast(@ptrCast(&n)));
        \\}
    , .{ .language = .zig_0_17 });
    defer tree.deinit(testing.allocator);
    var zir = try frontend.AstGen.generate(testing.allocator, tree);
    defer zir.deinit(testing.allocator);
    try testing.expect(!zir.hasCompileErrors());
    var buf: [1]Ast.Node.Index = undefined;
    const baseline = tree.fullFnProto(&buf, tree.rootDecls()[1]).?.ast.proto_node;
    var locals: std.array_hash_map.Auto(Inst.Ref, void) = .empty;
    defer locals.deinit(testing.allocator);
    var owner: ?Inst.Index = null;
    var int_cast: Inst.Ref = .none;
    var count: usize = 0;
    for (zir.instructions.items(.tag), 0..) |tag, n| {
        if (tag == .int_cast) int_cast = @as(Inst.Index, @fromBackingInt(@intCast(n))).toRef();
        if (tag != .break_inline) continue;
        const br = zir.instructions.items(.data)[n].@"break";
        const call = zir.extraData(Inst.Break, br.payload_index).data.block_inst;
        if (zir.instructions.items(.tag)[@backingInt(call)] != .call) continue;
        const cause: UnknownResult = .{ .anytype_call = call };
        const result = try first(&zir, br.operand, cause, &locals);
        defer count += 1;
        if (count == 0) {
            try testing.expect(result == null);
            owner = call;
            continue;
        }
        try testing.expect(try first(&zir, br.operand, .{ .anytype_call = owner.? }, &locals) == null);
        const site = result orelse return error.MissingCast;
        const node = site.node.toAbsolute(baseline);
        const expected = [_][]const u8{ "@intCast(n)", "@truncate(n)", "@intCast(n)", "@alignCast(@ptrCast(&n))" };
        try testing.expectEqualStrings(expected[count - 1], tree.getNodeSource(node));
        const origin = site.origin.?.toAbsolute(baseline);
        try testing.expectEqual(Ast.Node.Tag.call_one, tree.nodeTag(origin));
        try testing.expectEqual(tree.tokenLocation(0, tree.nodeMainToken(node)).line, tree.tokenLocation(0, tree.nodeMainToken(origin)).line);
        switch (count) {
            1 => {
                // Two field projections put the cast at depth 63 or 64.
                try testing.expectEqual(site, (try find(&zir, br.operand, cause, &locals, 61)).?);
                try testing.expectError(error.ExpressionTooDeep, find(&zir, br.operand, cause, &locals, 62));
                try locals.put(testing.allocator, int_cast, {});
                const next = (try first(&zir, br.operand, cause, &locals)).?;
                try testing.expectEqualStrings("@floatFromInt(n)", tree.getNodeSource(next.node.toAbsolute(baseline)));
            },
            2 => try testing.expect((try first(&zir, br.operand, .opaque_pointer, &locals)).?.origin == null),
            3 => try testing.expect((try first(&zir, br.operand, .opaque_pointer, &locals)).?.origin != null),
            4 => try testing.expectEqualStrings("@ptrCast", site.builtin.?),
            else => unreachable,
        }
    }
    try testing.expectEqual(5, count);
}
