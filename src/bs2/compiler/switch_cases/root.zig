//! Integer and type info switches in successful Zig 0.17 AstGen output.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;
const Inst = Zir.Inst;
const Item = Inst.SwitchBlock.ItemInfo;

pub const Switch = struct {
    operand: Inst.Ref,
    cases: []const Case,
    fallback: Arm,
};

pub const Case = struct {
    ranges: []const Range,
    arm: Arm,
};

/// Inclusive. A single item has equal endpoints.
pub const Range = struct { first: i128, last: i128 };

pub const Arm = struct {
    /// Includes the final break or compile_error. Only Sema knows which
    /// arms are demanded, so keep the failing instruction as their result.
    body: []const Inst.Index,
    result: Inst.Ref,
};

pub const Selection = struct {
    index: Zir.UnwrappedSwitchBlock.Case.Index,
    body: []const Inst.Index,

    pub fn expression(sel: Selection, zir: Zir, target: Inst.Index) !Inst.Ref {
        const reader: Reader = .{ .zir = zir, .target = target, .offset = 0 };
        return (try reader.arm(sel.body)).result;
    }

    /// AstGen numbers single and grouped cases independently in source order.
    pub fn statement(sel: Selection, tree: frontend.Ast, node: frontend.Ast.Node.Index) !frontend.Ast.Node.Index {
        const sw = tree.fullSwitch(node) orelse return error.UnsupportedBody;
        var ordinal: usize = 0;
        for (sw.ast.cases) |case| {
            const c = tree.fullSwitchCase(case).?.ast;
            if (c.values.len == 0) {
                if (std.meta.eql(sel.index, .@"else")) return c.target_expr;
                continue;
            }
            if ((c.values.len == 1) != (sel.index.kind == .scalar)) continue;
            if (ordinal == sel.index.value) return c.target_expr;
            ordinal += 1;
        }
        return error.UnsupportedBody;
    }
};

/// Validate the entire label set, but borrow only the selected body. Enum
/// literals are packed into ItemInfo and have no trailing instruction body.
pub fn selectEnum(zir: Zir, block: Zir.UnwrappedSwitchBlock, key: anytype) !Selection {
    const Enum = @TypeOf(key);
    if (block.has_continue or block.has_under or block.anyRanges()) return error.UnsupportedExpression;
    var seen: std.EnumSet(Enum) = .empty;
    var selected: ?Selection = null;
    var offset = block.end;
    var it = block.iterateCases();
    while (it.next()) |c| {
        const info = c.prong_info;
        for (c.item_infos) |item| {
            if (item.kind != .enum_literal) return error.UnsupportedExpression;
            const name = zir.nullTerminatedString(item.unwrap().enum_literal);
            const tag = std.meta.stringToEnum(Enum, name) orelse return error.UnsupportedExpression;
            if (seen.contains(tag)) return error.UnsupportedExpression;
            seen.insert(tag);
            if (tag != key) continue;
            if (info.capture != .none or info.has_tag_capture) return error.UnsupportedExpression;
            selected = .{ .index = c.index, .body = zir.bodySlice(offset, info.body_len) };
        }
        offset += info.body_len;
    }
    if (seen.eql(.full) != (block.else_case == null)) return error.UnsupportedExpression;
    if (selected) |sel| return sel;
    const other = block.else_case.?;
    if (other.capture != .none or other.has_tag_capture) return error.UnsupportedExpression;
    return .{ .index = other.index, .body = other.body };
}

/// Cases and ranges live in arena (including partial allocations on error).
/// Bodies and refs borrow zir. AstGen groups scalar cases before multi cases.
pub fn decode(arena: Allocator, zir: Zir, i: Inst.Index, max_items: u32) !Switch {
    if (zir.instructions.items(.tag)[@backingInt(i)] != .switch_block) return error.UnsupportedExpression;
    const block = zir.getSwitchBlock(i);
    if (block.has_continue or block.has_under) return error.UnsupportedExpression;
    const count = block.totalItemsLen();
    if (count > max_items) return error.ExpressionTooDeep;
    const fallback = block.else_case orelse return error.UnsupportedExpression;
    if (fallback.capture != .none or fallback.is_inline or fallback.has_tag_capture) return error.UnsupportedExpression;
    var reader: Reader = .{ .zir = zir, .target = i, .offset = block.end };
    const other = try reader.arm(fallback.body);
    const cases = try arena.alloc(Case, block.prong_infos.len);
    const ranges = try arena.alloc(Range, count);
    var used: usize = 0;
    var it = block.iterateCases();
    for (cases) |*case| {
        const c = it.next().?;
        const info = c.prong_info;
        if (info.capture != .none or info.is_inline or info.has_tag_capture) return error.UnsupportedExpression;
        const arm = try reader.arm(reader.take(info.body_len));
        const items = ranges[used..][0 .. c.item_infos.len + c.range_infos.len];
        // The payload follows the arm with all singletons, then endpoint pairs.
        for (c.item_infos, 0..) |item, n| {
            const value = try reader.literal(item);
            items[n] = .{ .first = value, .last = value };
        }
        for (c.range_infos, items[c.item_infos.len..]) |pair, *range| {
            range.first = try reader.literal(pair[0]);
            range.last = try reader.literal(pair[1]);
        }
        // The caller bounds the comparison chain, so check all preceding
        // intervals in place, including earlier items of this same prong.
        for (items) |item| {
            if (item.first > item.last) return error.UnsupportedExpression;
            for (ranges[0..used]) |prev| {
                if (item.first <= prev.last and prev.first <= item.last) return error.UnsupportedExpression;
            }
            used += 1;
        }
        case.* = .{ .ranges = items, .arm = arm };
    }
    return .{ .operand = block.main_operand, .cases = cases, .fallback = other };
}

const Reader = struct {
    zir: Zir,
    target: Inst.Index,
    offset: usize,

    fn take(r: *Reader, len: u32) []const Inst.Index {
        const body = r.zir.bodySlice(r.offset, len);
        r.offset += len;
        return body;
    }

    fn result(r: Reader, body: []const Inst.Index, tag: Inst.Tag) !Inst.Ref {
        if (body.len == 0) return error.UnsupportedExpression;
        const end = r.zir.instructions.get(@backingInt(body[body.len - 1]));
        if (end.tag != tag) return error.UnsupportedExpression;
        const br = end.data.@"break";
        if (r.zir.extraData(Inst.Break, br.payload_index).data.block_inst != r.target) return error.UnsupportedExpression;
        return br.operand;
    }

    fn arm(r: Reader, body: []const Inst.Index) !Arm {
        if (body.len != 0) {
            const last = body[body.len - 1];
            if (r.zir.instructions.items(.tag)[@backingInt(last)] == .compile_error)
                return .{ .body = body, .result = last.toRef() };
        }
        const value = try r.result(body, .@"break");
        if (value == .void_value) return error.UnsupportedExpression;
        // Sema follows the result ref. Never let it skip an independent
        // statement, a nested block or a store through a result pointer.
        for (body[0 .. body.len - 1]) |i| switch (r.zir.instructions.items(.tag)[@backingInt(i)]) {
            .call => {
                const payload = r.zir.instructions.items(.data)[@backingInt(i)].pl_node.payload_index;
                if (r.zir.extraData(Inst.Call, payload).data.flags.ensure_result_used) return error.UnsupportedExpression;
            },
            .dbg_stmt, .int, .decl_val, .load, .as_node, .as_shift_operand, .int_cast, .truncate => {},
            .typeof_log2_int_type, .field_ptr_load, .ref, .int_from_bool, .enum_literal => {},
            .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte, .bool_not => {},
            .negate, .negate_wrap, .bit_not, .bit_and, .bit_or, .xor, .shl, .shr => {},
            .add, .sub, .mul, .addwrap, .subwrap, .mulwrap, .add_sat, .sub_sat, .mul_sat => {},
            .div, .div_floor, .div_trunc, .mod_rem, .mod, .rem, .clz, .ctz, .pop_count, .byte_swap, .bit_reverse => {},
            else => return error.UnsupportedExpression,
        };
        return .{ .body = body, .result = value };
    }

    fn literal(r: *Reader, item: Item) !i128 {
        const body = r.take(item.bodyLen() orelse return error.UnsupportedExpression);
        const ref = try r.result(body, .break_inline);
        if (body.len == 1) return switch (ref) {
            .zero => 0,
            .one => 1,
            .negative_one => -1,
            else => error.UnsupportedExpression,
        };
        const first = r.zir.instructions.get(@backingInt(body[0]));
        if (first.tag != .int) return error.UnsupportedExpression;
        const n: i128 = first.data.int;
        if (body.len == 2 and ref == body[0].toRef()) return n;
        if (body.len != 3 or ref != body[1].toRef()) return error.UnsupportedExpression;
        const neg = r.zir.instructions.get(@backingInt(body[1]));
        if (neg.tag != .negate or neg.data.un_node.operand != body[0].toRef()) return error.UnsupportedExpression;
        return -n;
    }
};

const Fixture = struct {
    zir: Zir,
    index: Inst.Index,

    fn init(arena: Allocator, source: [:0]const u8) !Fixture {
        const tree = try frontend.Ast.parse(arena, source, .{ .language = .zig_0_17 });
        const zir = try frontend.AstGen.generate(arena, tree);
        try testing.expect(!zir.hasCompileErrors());
        for (zir.instructions.items(.tag), 0..) |tag, n| {
            if (tag == .switch_block or tag == .switch_block_ref) return .{ .zir = zir, .index = @fromBackingInt(@intCast(n)) };
        }
        return error.MissingSwitch;
    }

    fn expectUse(f: Fixture, tag: Inst.Tag) !void {
        for (f.zir.instructions.items(.tag), f.zir.instructions.items(.data)) |op, data| {
            if (op != tag) continue;
            const ref = if (op == .ret_node) data.un_node.operand else data.str_op.operand;
            return testing.expectEqual(f.index.toRef(), ref);
        }
        return error.MissingUse;
    }

    fn expectOp(f: Fixture, ref: Inst.Ref, tag: Inst.Tag) !Inst.Data {
        const i = ref.toIndex() orelse return error.ExpectedInstruction;
        const inst = f.zir.instructions.get(@backingInt(i));
        try testing.expectEqual(tag, inst.tag);
        return inst.data;
    }
};

test "type info checks later labels even when the first case matches" {
    inline for (.{
        ".int => 1, .float, .int => 2, else => 3",
        ".int => 1, .unknown => 2, else => 3",
        ".int => 1, .bool => 2",
        ".int => |n| n.bits, else => 3",
    }) |prongs| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const f = try Fixture.init(arena.allocator(), "fn pick(comptime T: type) u16 { return switch (@typeInfo(T)) { " ++ prongs ++ " }; }");
        try testing.expectError(error.UnsupportedExpression, selectEnum(f.zir, f.zir.getSwitchBlock(f.index), std.lang.TypeId.int));
    }
}

test "return switch preserves coercions and associates reordered bodies with their own endpoints" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = try Fixture.init(arena.allocator(),
        \\fn select(x: i32) i32 {
        \\    return switch (x) {
        \\        -8...-1, 0, 1, 20...23 => x + 3,
        \\        9 => x * 2,
        \\        11...15 => x - 7,
        \\        else => x ^ 5,
        \\    };
        \\}
    );
    try f.expectUse(.ret_node);
    try testing.expectError(error.ExpressionTooDeep, decode(arena.allocator(), f.zir, f.index, 5));
    const sw = try decode(arena.allocator(), f.zir, f.index, 6);
    _ = try f.expectOp(sw.operand, .param);
    try testing.expectEqual(3, sw.cases.len);
    try testing.expectEqualSlices(Range, &.{.{ .first = 9, .last = 9 }}, sw.cases[0].ranges);
    try testing.expectEqualSlices(Range, &.{
        .{ .first = 0, .last = 0 },   .{ .first = 1, .last = 1 },
        .{ .first = -8, .last = -1 }, .{ .first = 20, .last = 23 },
    }, sw.cases[1].ranges);
    try testing.expectEqualSlices(Range, &.{.{ .first = 11, .last = 15 }}, sw.cases[2].ranges);
    const arms = [_]Arm{ sw.cases[0].arm, sw.cases[1].arm, sw.cases[2].arm, sw.fallback };
    for (arms, [_]Inst.Tag{ .mul, .add, .sub, .xor }, [_]u64{ 2, 3, 7, 5 }) |arm, tag, n| {
        const cast = try f.expectOp(arm.result, .as_node);
        const as = f.zir.extraData(Inst.As, cast.pl_node.payload_index).data;
        try testing.expectEqual(.i32_type, as.dest_type);
        const op = try f.expectOp(as.operand, tag);
        const bin = f.zir.extraData(Inst.Bin, op.pl_node.payload_index).data;
        try testing.expectEqual(sw.operand, bin.lhs);
        try testing.expectEqual(n, (try f.expectOp(bin.rhs, .int)).int);
        try testing.expectEqual(arm.result, arm.body[arm.body.len - 2].toRef());
    }
}

test "const switch keeps a shared expression, a direct operand and a typed literal" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = try Fixture.init(arena.allocator(),
        \\fn select(x: u8) u8 {
        \\    const y = switch (x) { 0 => x, 1, 3, 5 => (x + 2) * 4, else => @as(u8, 19) };
        \\    return y;
        \\}
    );
    try f.expectUse(.dbg_var_val);
    const sw = try decode(arena.allocator(), f.zir, f.index, 4);
    try testing.expectEqual(2, sw.cases.len);
    try testing.expectEqual(sw.operand, sw.cases[0].arm.result);
    try testing.expectEqualSlices(Range, &.{
        .{ .first = 1, .last = 1 }, .{ .first = 3, .last = 3 }, .{ .first = 5, .last = 5 },
    }, sw.cases[1].ranges);
    const mul = try f.expectOp(sw.cases[1].arm.result, .mul);
    _ = try f.expectOp(f.zir.extraData(Inst.Bin, mul.pl_node.payload_index).data.lhs, .add);
    _ = try f.expectOp(sw.fallback.result, .as_node);
}

test "reject captures, inline, computed labels, missing else and work outside the result" {
    inline for (.{
        "0 => |n| n, else => x",
        "0 => x, else => |n| n",
        "inline 0, 1 => x, else => 2",
        "0 => x, inline else => 2",
        "1 + 2 => x, else => 2",
        "0 => x",
        "0 => blk: { sink(); break :blk x; }, else => 2",
        "0 => x, else => return 2",
    }) |prongs| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const f = try Fixture.init(arena.allocator(), "fn sink() void {} fn select(x: u8) u8 { return switch (x) { " ++ prongs ++ " }; }");
        try testing.expectError(error.UnsupportedExpression, decode(arena.allocator(), f.zir, f.index, 63));
    }
}
