//! Read Zig 0.17 error unions and direct `try` and `catch` calls from successful AstGen
//! output. All references borrow the same ZIR. Sema resolves names, checks
//! payload types and lowers the call and its arguments in evaluation order.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const error_sets = @import("error_sets");
const Set = error_sets.Set;
const Value = error_sets.Value;
const frontend = @import("frontend");
const Ast = frontend.Ast;
const Zir = frontend.Zir;
const Inst = Zir.Inst;
const names = @import("names");

/// One byte per decoded name in the link's identity table. Private calls
/// carry addresses; only offsets in this table are Zig error integers.
pub const Codes = struct {
    names: error_sets.InternOrder,

    pub const empty: Codes = .{ .names = .empty };
    pub const symbol = ":errors";
    pub const names_symbol = ":error-names";
    pub const name_stride = 16;

    /// Indexed by the same one-based code as the identity table. Relative
    /// offsets keep the names relocatable, including in comptime memory.
    pub fn nameTable(c: *const Codes, arena: Allocator) ![]const u8 {
        var pos = (c.names.count() + 1) * name_stride;
        var size = pos;
        for (c.names.keys()) |name| size += name.len + 1;
        const bytes = try arena.alloc(u8, size);
        @memset(bytes[0..name_stride], 0);
        for (c.names.keys(), 1..) |name, code| {
            const entry = bytes[code * name_stride ..];
            std.mem.writeInt(u64, entry[0..8], pos, .little);
            std.mem.writeInt(u64, entry[8..16], name.len, .little);
            @memcpy(bytes[pos..][0..name.len], name);
            pos += name.len;
            bytes[pos] = 0;
            pos += 1;
        }
        return bytes;
    }

    /// Only the base is dereferenced. The first two bytes can hold the
    /// final count even though the first error's address is base + 1.
    pub fn table(c: *const Codes, arena: Allocator) ![]const u8 {
        const bytes = try arena.alloc(u8, @max(2, c.names.count() + 1));
        std.mem.writeInt(u16, bytes[0..2], @intCast(c.names.count()), .little);
        @memset(bytes[2..], 0);
        return bytes;
    }

    pub fn sameMapping(c: *const Codes, other: *const Codes) bool {
        const set: Set = .{ .members = c.names.keys() };
        return set.sameNames(.{ .members = other.names.keys() });
    }

    pub fn add(c: *Codes, arena: Allocator, name: []const u8) !void {
        if (c.names.count() == std.math.maxInt(u16) and !c.names.contains(name)) return error.BudgetExceeded;
        try c.names.put(arena, name, {});
    }

    pub fn encode(c: *const Codes, name: []const u8) !u16 {
        return @intCast(1 + (c.names.getIndex(name) orelse return error.MissingMember));
    }

    pub fn decode(c: *const Codes, code: u16) ?[]const u8 {
        if (code == 0 or code > c.names.count()) return null;
        return c.names.keys()[code - 1];
    }
};

test "global codes reserve zero, deduplicate names and exceed status width" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var codes: Codes = .empty;
    try testing.expectEqualSlices(u8, &.{ 0, 0 }, try codes.table(a));
    try testing.expectEqual(null, codes.decode(0));
    for (1..301) |i| {
        const name = try a.print("E{d}", .{i});
        try codes.add(a, name);
        try codes.add(a, name);
        try testing.expectEqual(i, try codes.encode(name));
        try testing.expectEqualStrings(name, codes.decode(@intCast(i)).?);
    }
    const table = try codes.table(a);
    try testing.expectEqual(301, table.len);
    try testing.expectEqualSlices(u8, &.{ 0x2c, 0x01 }, table[0..2]);
    const strings = try codes.nameTable(a);
    for (1..301) |code| {
        const entry = strings[code * Codes.name_stride ..];
        const start = std.mem.readInt(u64, entry[0..8], .little);
        const len = std.mem.readInt(u64, entry[8..16], .little);
        try testing.expectEqualStrings(try a.print("E{d}", .{code}), strings[start..][0..len]);
        try testing.expectEqual(0, strings[start + len]);
    }
    try testing.expectEqual(null, codes.decode(301));
    try testing.expectEqual(null, codes.decode(65535));
}

/// One catch and the calls expanded into it borrow names from their ZIR.
/// Code zero means success. No code escapes the expansion.
pub const Capture = struct {
    names: std.array_hash_map.String(void),
    open: bool,
    identity_slot: ?u32 = null,
    dynamic: bool = false,
    /// Every dynamic failure came from the function whose set is being
    /// collected, so forwarding one adds nothing to that set.
    own: bool = false,

    pub const dynamic_status = std.math.maxInt(u8);

    pub const empty: Capture = .{ .names = .empty, .open = false };

    pub fn lookup(set: *const Capture, name: []const u8) ?u8 {
        const index = set.names.getIndex(name) orelse return null;
        return @intCast(index + 1);
    }

    pub fn code(set: *Capture, arena: Allocator, name: []const u8) !u8 {
        if (set.names.count() == dynamic_status - @as(usize, @intFromBool(set.dynamic))) return set.lookup(name) orelse error.BudgetExceeded;
        const entry = try set.names.getOrPut(arena, name);
        return @intCast(entry.index + 1);
    }

    pub fn count(set: *const Capture) ?usize {
        return if (set.open) null else set.names.count();
    }

    pub fn accepts(set: *const Capture, value: Value) bool {
        return set.open or value.fits(.{ .members = set.names.keys() });
    }
};

test "a full capture keeps every old code and reserves zero for success" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var set: Capture = .empty;
    var seen = std.bit_set.Static(256).empty;
    seen.set(0);
    var codes: [255]u8 = undefined;
    for (&codes, 0..) |*code, i| {
        code.* = try set.code(a, try a.print("E{d}", .{i}));
        try testing.expect(!seen.isSet(code.*));
        seen.set(code.*);
    }
    try testing.expectError(error.BudgetExceeded, set.code(a, "Extra"));
    try testing.expectEqual(null, set.lookup("Extra"));
    try testing.expectEqual(255, set.count().?);
    set.open = true;
    try testing.expectEqual(null, set.count());
    for (codes, 0..) |code, i| try testing.expectEqual(code, try set.code(a, try a.print("E{d}", .{i})));
}

pub const ReturnType = struct {
    /// `.none` means an inferred error set. Explicit sets still need checking.
    error_set: Inst.Ref,
    payload: Inst.Ref,
    array_body: []const Inst.Index,
    sentinel_body: []const Inst.Index = &.{},
    optional: bool,
    // In E!?anyerror!T the inner union has its own status after the optional tag.
    nested_payload: ?Inst.Ref = null,
};

/// Pass getFnInfo for a .func or .func_inferred declaration. A plain
/// return type gives null. Never discard code computing a return type.
pub fn returnType(zir: Zir, info: Zir.FnInfo) error{UnsupportedSignature}!?ReturnType {
    const body = info.ret_ty_body;
    if (info.ret_ty_is_generic) return error.UnsupportedSignature;
    if (info.inferred_error_set and body.len == 0) return .{ .error_set = .none, .payload = info.ret_ty_ref, .array_body = &.{}, .optional = false };
    if (body.len == 0) return null;

    if (body.len < 2) return error.UnsupportedSignature;
    const ty = body[body.len - 2];
    const end = zir.instructions.get(@backingInt(body[body.len - 1]));
    if (end.tag != .break_inline or end.data.@"break".operand != ty.toRef()) return error.UnsupportedSignature;
    if (info.inferred_error_set) {
        const result = try checkedResult(zir, body[0 .. body.len - 1], ty.toRef(), .none);
        return result;
    }
    var prefix = body[0 .. body.len - 2];
    var union_type = zir.instructions.get(@backingInt(ty));
    const optional = union_type.tag == .optional_type;
    if (optional) {
        if (prefix.len == 0 or union_type.data.un_node.operand != prefix[prefix.len - 1].toRef()) return error.UnsupportedSignature;
        union_type = zir.instructions.get(@backingInt(prefix[prefix.len - 1]));
        prefix = prefix[0 .. prefix.len - 1];
    }
    if (union_type.tag != .error_union_type) return error.UnsupportedSignature;
    const bin = zir.extraData(Inst.Bin, union_type.data.pl_node.payload_index).data;
    const payload = try names.setPrefix(&zir, prefix, bin.lhs);
    var result = try checkedResult(zir, payload, bin.rhs, bin.lhs);
    result.optional = optional;
    return result;
}

fn checkedResult(zir: Zir, body: []const Inst.Index, ref: Inst.Ref, set: Inst.Ref) error{UnsupportedSignature}!ReturnType {
    const result: ReturnType = .{ .error_set = set, .payload = ref, .array_body = &.{}, .optional = false };
    const payload = ref.toIndex() orelse return if (body.len == 0) result else error.UnsupportedSignature;
    if (body.len == 0 or body[body.len - 1] != payload) return error.UnsupportedSignature;
    const ty = zir.instructions.get(@backingInt(payload));
    switch (ty.tag) {
        .int_type, .decl_val, .import => if (body.len != 1) return error.UnsupportedSignature,
        .vector_type => {
            const bin = zir.extraData(Inst.Bin, ty.data.pl_node.payload_index).data;
            var prefix = body[0 .. body.len - 1];
            for ([_]Inst.Ref{ bin.rhs, bin.lhs }) |operand| if (operand.toIndex()) |i| {
                if (prefix.len == 0 or prefix[prefix.len - 1] != i) return error.UnsupportedSignature;
                prefix = prefix[0 .. prefix.len - 1];
            };
            if (prefix.len != 0) return error.UnsupportedSignature;
        },
        .extended => switch (ty.data.extended.opcode) {
            .this, .union_decl, .struct_decl, .closure_get => if (body.len != 1) return error.UnsupportedSignature,
            .tuple_decl => for (body[0 .. body.len - 1]) |step| switch (zir.instructions.items(.tag)[@backingInt(step)]) {
                .decl_val, .decl_ref, .field_ptr, .field_ptr_load, .ptr_type, .optional_type => {},
                else => return error.UnsupportedSignature,
            },
            else => return error.UnsupportedSignature,
        },
        .array_type => return .{ .error_set = set, .payload = ref, .array_body = body, .optional = false },
        .ptr_type => {
            // Alignment expressions may follow the array. Program checks both expressions.
            const child = zir.extraData(Inst.PtrType, ty.data.ptr_type.payload_index).data.elem_type;
            if (child.toIndex()) |i| if (zir.instructions.items(.tag)[@backingInt(i)] == .array_type)
                return .{ .error_set = set, .payload = ref, .array_body = body, .optional = false };
            try optionalChild(zir, body, ref);
        },
        .field_ptr_load => _ = try names.setPrefix(&zir, body, ref),
        .optional_type => {
            const child = ty.data.un_node.operand;
            const prefix = body[0 .. body.len - 1];
            if (child.toIndex()) |i| if (zir.instructions.items(.tag)[@backingInt(i)] == .extended and
                zir.instructions.items(.data)[@backingInt(i)].extended.opcode == .tuple_decl)
            {
                _ = try checkedResult(zir, prefix, child, set);
                return result;
            };
            if (prefix.len == 1 and prefix[0].toRef() == child) {
                const inner = zir.instructions.get(@backingInt(prefix[0]));
                if (inner.tag == .extended and inner.data.extended.opcode == .struct_decl) return result;
            }
            if (child.toIndex()) |i| if (zir.instructions.items(.tag)[@backingInt(i)] == .error_union_type) {
                if (prefix.len != 2 or prefix[1] != i) return error.UnsupportedSignature;
                const bin = zir.extraData(Inst.Bin, zir.instructions.items(.data)[@backingInt(i)].pl_node.payload_index).data;
                if (bin.lhs != .anyerror_type or bin.rhs != prefix[0].toRef()) return error.UnsupportedSignature;
                if (!names.isThis(&zir, bin.rhs) and zir.instructions.items(.tag)[@backingInt(prefix[0])] != .decl_val) return error.UnsupportedSignature;
                return .{ .error_set = set, .payload = ref, .array_body = &.{}, .optional = false, .nested_payload = bin.rhs };
            };
            // Program checks the literal and its coercion against the element type.
            if (child.toIndex()) |i| if (zir.instructions.items(.tag)[@backingInt(i)] == .ptr_type) {
                const ptr = zir.instructions.items(.data)[@backingInt(i)].ptr_type;
                if (ptr.size == .slice and ptr.flags.has_sentinel and !ptr.flags.is_mutable and
                    zir.extraData(Inst.PtrType, ptr.payload_index).data.elem_type.toIndex() == null)
                    return .{ .error_set = set, .payload = ref, .array_body = &.{}, .optional = false, .sentinel_body = body };
            };
            try optionalChild(zir, prefix, child);
        },
        else => return error.UnsupportedSignature,
    }
    return result;
}

// The wrapper consumes the entire preceding type expression. Never skip
// computations merely because its final instruction names a known type.
pub fn optionalChild(zir: Zir, body: []const Inst.Index, child: Inst.Ref) error{UnsupportedSignature}!void {
    var prefix = body;
    var ref = child;
    // Each slice consumes its own type instruction before its child.
    while (true) {
        const i = ref.toIndex() orelse break;
        if (zir.instructions.items(.tag)[@backingInt(i)] != .ptr_type) break;
        if (prefix.len == 0 or prefix[prefix.len - 1] != i) return error.UnsupportedSignature;
        const ptr = zir.instructions.items(.data)[@backingInt(i)].ptr_type;
        const extra = zir.extraData(Inst.PtrType, ptr.payload_index);
        ref = extra.data.elem_type;
        prefix = prefix[0 .. prefix.len - 1];
        if (ptr.flags.has_sentinel) {
            if (ptr.flags.has_align) return error.UnsupportedSignature;
            // pointer.decode checks the cast's destination and value.
            if (zir.refSlice(extra.end, 1)[0].toIndex()) |cast| {
                if (prefix.len == 0 or prefix[prefix.len - 1] != cast or zir.instructions.items(.tag)[@backingInt(cast)] != .as_node) return error.UnsupportedSignature;
                prefix = prefix[0 .. prefix.len - 1];
            }
        }
        if (ptr.flags.has_align) if (zir.refSlice(extra.end, 1)[0].toIndex()) |alignment| {
            // AstGen emits the child type before the alignment operand.
            if (prefix.len == 0 or prefix[prefix.len - 1] != alignment) return error.UnsupportedSignature;
            switch (zir.instructions.items(.tag)[@backingInt(alignment)]) {
                .int, .decl_val => {},
                else => return error.UnsupportedSignature,
            }
            prefix = prefix[0 .. prefix.len - 1];
        };
        if (ptr.size != .slice) break;
        const elem = ref.toIndex() orelse break;
        if (zir.instructions.items(.tag)[@backingInt(elem)] == .optional_type) {
            if (prefix.len == 0 or prefix[prefix.len - 1] != elem) return error.UnsupportedSignature;
            prefix = prefix[0 .. prefix.len - 1];
            ref = zir.instructions.items(.data)[@backingInt(elem)].un_node.operand;
        }
    }
    const leaf = ref.toIndex() orelse return if (prefix.len == 0) {} else error.UnsupportedSignature;
    switch (zir.instructions.items(.tag)[@backingInt(leaf)]) {
        .extended => if (prefix.len != 1 or prefix[0] != leaf or (!names.isThis(&zir, ref) and zir.instructions.items(.data)[@backingInt(leaf)].extended.opcode != .closure_get)) return error.UnsupportedSignature,
        .int_type, .decl_val => if (prefix.len != 1 or prefix[0] != leaf) return error.UnsupportedSignature,
        .field_ptr_load => if ((try names.setPrefix(&zir, prefix, ref)).len != 0) return error.UnsupportedSignature,
        .array_type => {
            // The element of ?[]const [N]T. Only a literal length precedes it.
            if (prefix.len == 0 or prefix[prefix.len - 1] != leaf) return error.UnsupportedSignature;
            for (prefix[0 .. prefix.len - 1]) |i| if (zir.instructions.items(.tag)[@backingInt(i)] != .int) return error.UnsupportedSignature;
        },
        else => return error.UnsupportedSignature,
    }
}

/// A stored call result can have the same ZIR ref as the original call.
/// Only a direct call expression should be emitted at the use site.
pub fn callSyntax(tree: Ast, node: Ast.Node.Index) bool {
    var buf: [1]Ast.Node.Index = undefined;
    return switch (tree.nodeTag(node)) {
        .builtin_call, .builtin_call_comma => std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "@call"),
        else => tree.fullCall(&buf, node) != null,
    };
}

pub fn isCall(tag: Inst.Tag) bool {
    return tag == .call or tag == .field_call or tag == .builtin_call;
}

/// Index uses that can inspect a saved error's identity. A plain `catch x`
/// needs only the status. Copies and arguments can expose the name elsewhere.
pub fn identityUses(arena: Allocator, zir: *const Zir) !std.bit_set.Dynamic {
    const tags = zir.instructions.items(.tag);
    const data = zir.instructions.items(.data);
    var uses = try std.bit_set.Dynamic.initEmpty(arena, tags.len);
    for (tags, 0..) |tag, i| {
        const ref = switch (tag) {
            .err_union_code => data[i].un_node.operand,
            .switch_block_err_union => zir.getSwitchBlock(@fromBackingInt(@intCast(i))).main_operand,
            .as_node => zir.extraData(Inst.As, data[i].pl_node.payload_index).data.operand,
            .store_node => zir.extraData(Inst.Bin, data[i].pl_node.payload_index).data.rhs,
            .@"break", .break_inline => data[i].@"break".operand,
            else => continue,
        };
        if (ref.toIndexAllowNone()) |producer| uses.set(@backingInt(producer));
    }
    return uses;
}

pub const TryCall = struct {
    operand: Inst.Index,
    source: enum { call, stored, deref, expression },
    defers: []const Inst.Index,
};

pub fn mutableStorage(tag: Inst.Tag) bool {
    return tag == .alloc_mut or tag == .resolve_inferred_alloc;
}

/// Return the offending primitive when the child is known before layout.
pub fn invalidOptionalChild(zir: Zir, child: Inst.Ref) ?Inst.Ref {
    if (child == .anyopaque_type or child == .null_type) return child;
    const inst = zir.instructions.get(@backingInt(child.toIndex() orelse return null));
    if (inst.tag != .typeof_builtin) return null;
    const block = zir.extraData(Inst.Block, inst.data.pl_node.payload_index);
    const body = zir.bodySlice(block.end, block.data.body_len);
    const last = zir.instructions.get(@backingInt(body[body.len - 1]));
    if (last.tag != .break_inline and last.tag != .@"break") return null;
    return if (last.data.@"break".operand == .null_value) .null_type else null;
}

test "optional child validity depends on the queried type, not the query syntax" {
    var f = try Fixture.init("comptime { _ = ?@TypeOf(null); _ = ?@TypeOf(true); _ = ?anyopaque; _ = ?*anyopaque; }");
    defer f.deinit();
    const expected = [_]?Inst.Ref{ .null_type, null, .anyopaque_type, null };
    var n: usize = 0;
    for (f.zir.instructions.items(.tag), f.zir.instructions.items(.data)) |tag, data| {
        if (tag != .optional_type) continue;
        try testing.expectEqual(expected[n], invalidOptionalChild(f.zir, data.un_node.operand));
        n += 1;
    }
    try testing.expectEqual(expected.len, n);
}

/// A witness for a failed subset check, never a proof of the whole set.
/// Follow result locations, not arbitrary error literals in argument lists,
/// handlers or payload fields. Unknown paths contribute no witness.
pub fn missingReturn(zir: Zir, info: Zir.FnInfo, dest: Set) ?[]const u8 {
    if (!info.inferred_error_set or dest.members == null) return null;
    return returned(zir, info.body, dest, null, 0);
}

fn returned(zir: Zir, body: []const Inst.Index, dest: Set, target: ?Inst.Index, depth: u32) ?[]const u8 {
    if (depth >= 64) return null;
    const tags = zir.instructions.items(.tag);
    const data = zir.instructions.items(.data);
    for (body) |step| {
        const d = data[@backingInt(step)];
        switch (tags[@backingInt(step)]) {
            .ret_err_value => {
                const name = d.str_tok.get(zir);
                if (!dest.contains(name)) return name;
            },
            .store_node, .ret_node, .@"break" => |tag| {
                const ref = switch (tag) {
                    .store_node => blk: {
                        const store = zir.extraData(Inst.Bin, d.pl_node.payload_index).data;
                        if (tags[@backingInt(store.lhs.toIndex() orelse continue)] != .ret_ptr) continue;
                        break :blk store.rhs;
                    },
                    .@"break" => blk: {
                        if (zir.extraData(Inst.Break, d.@"break".payload_index).data.block_inst != target) continue;
                        break :blk d.@"break".operand;
                    },
                    else => d.un_node.operand,
                };
                var idx = ref.toIndex() orelse continue;
                if (tags[@backingInt(idx)] == .as_node) idx = zir.extraData(Inst.As, data[@backingInt(idx)].pl_node.payload_index).data.operand.toIndex() orelse continue;
                if (tags[@backingInt(idx)] == .error_value) {
                    const name = data[@backingInt(idx)].str_tok.get(zir);
                    if (!dest.contains(name)) return name;
                } else if (tags[@backingInt(idx)] == .block) {
                    const block = zir.extraData(Inst.Block, data[@backingInt(idx)].pl_node.payload_index);
                    if (returned(zir, zir.bodySlice(block.end, block.data.body_len), dest, idx, depth + 1)) |name| return name;
                }
            },
            .condbr => {
                const br = zir.extraData(Inst.CondBr, d.pl_node.payload_index);
                if (br.data.condition.toIndex() == null) continue;
                const arms = zir.bodySlice(br.end, br.data.then_body_len + br.data.else_body_len);
                if (returned(zir, arms, dest, target, depth + 1)) |name| return name;
            },
            .switch_block => {
                const sw = zir.getSwitchBlock(step);
                if (sw.anyRanges() or sw.has_continue or sw.main_operand.toIndex() == null) continue;
                const last = zir.instructions.get(@backingInt(body[body.len - 1]));
                const exit = if (last.tag == .ret_node and last.data.un_node.operand == step.toRef()) step else target;
                var offset = sw.end;
                var cases = sw.iterateCases();
                while (cases.next()) |case| {
                    const arm = zir.bodySlice(offset, case.prong_info.body_len);
                    if (returned(zir, arm, dest, exit, depth + 1)) |name| return name;
                    offset += arm.len;
                    for (case.item_infos) |item| offset += item.bodyLen() orelse 0;
                }
                if (sw.else_case) |other| if (returned(zir, other.body, dest, exit, depth + 1)) |name| return name;
            },
            else => {},
        }
    }
    return null;
}

test "only errors reaching a return location witness a missing member" {
    var f = try Fixture.init(
        \\fn choose(b: bool, c: bool) !u8 {
        \\    const other = error.Unrelated;
        \\    _ = &other;
        \\    return switch (b) { true => 3, false => if (c) @as(u8, 2) else error.Absent };
        \\}
    );
    defer f.deinit();
    try testing.expectEqualStrings("Absent", missingReturn(f.zir, f.function(0), .{ .members = &.{} }).?);
    try testing.expectEqual(null, missingReturn(f.zir, f.function(0), .{ .members = &.{"Absent"} }));
}

/// Private status codes are not numeric operands. Preserve source order
/// even when the error is on the right of a commutative operation.
pub fn binaryMismatch(arena: Allocator, tag: Inst.Tag, lhs: ?std.lang.TypeId, rhs: ?std.lang.TypeId) !?[]const u8 {
    if (lhs != .error_set and rhs != .error_set) return null;
    const kind = switch (tag) {
        .bit_and, .bit_or, .xor => "bitwise ",
        else => "",
    };
    const a = @tagName(lhs orelse return error.TypeMismatch);
    const b = @tagName(rhs orelse return error.TypeMismatch);
    const message = try arena.print("invalid operands to binary {s}expression: '{s}' and '{s}'", .{ kind, a, b });
    return message;
}

test "error operands do not participate in numeric peer resolution" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("invalid operands to binary expression: 'error_set' and 'comptime_int'", (try binaryMismatch(a, .add, .error_set, .comptime_int)).?);
    try testing.expectEqualStrings("invalid operands to binary expression: 'int' and 'error_set'", (try binaryMismatch(a, .sub, .int, .error_set)).?);
    try testing.expectEqualStrings("invalid operands to binary bitwise expression: 'error_set' and 'error_set'", (try binaryMismatch(a, .xor, .error_set, .error_set)).?);
    try testing.expectEqual(null, try binaryMismatch(a, .add, .int, .comptime_int));
}

/// The test owns the source site even when several tests share a value.
/// A storage address alone tells us nothing about its payload type.
pub const PayloadTest = struct {
    use: Use,
    operand: Inst.Ref,
    node: Ast.Node.Index,

    pub const Use = enum {
        optional,
        error_union,
        propagate,

        pub const Found = enum { plain, optional, error_union };
        pub const Mismatch = struct { expected: []const u8, note: ?[]const u8 };

        pub fn mismatch(use: Use, found: Found) ?Mismatch {
            if (use == .optional) return switch (found) {
                .optional => null,
                .plain, .error_union => .{ .expected = "optional", .note = if (found == .error_union) "consider using 'try', 'catch', or 'if'" else null },
            };
            if (found == .error_union) return null;
            return .{ .expected = "error union", .note = if (use == .propagate) "consider omitting 'try'" else null };
        }
    };

    pub fn read(tree: Ast, zir: Zir, baseline: Ast.Node.Index, condition: Inst.Ref) ?PayloadTest {
        const i = condition.toIndex() orelse return null;
        const inst = zir.instructions.get(@backingInt(i));
        const use: Use = switch (inst.tag) {
            .is_non_null, .is_non_null_ptr, .optional_payload_safe, .optional_payload_safe_ptr => .optional,
            .is_non_err, .is_non_err_ptr => .error_union,
            .@"try", .try_ptr => .propagate,
            else => return null,
        };
        var operand = if (use == .propagate) zir.extraData(Inst.Try, inst.data.pl_node.payload_index).data.operand else inst.data.un_node.operand;
        switch (inst.tag) {
            .is_non_null_ptr, .optional_payload_safe_ptr, .is_non_err_ptr, .try_ptr => {
                const ptr = zir.instructions.get(@backingInt(operand.toIndex() orelse return null));
                if (ptr.tag != .ref) return null;
                operand = ptr.data.un_tok.operand;
            },
            else => {},
        }
        const node = if (use == .propagate) tree.nodeData(inst.data.pl_node.src_node.toAbsolute(baseline)).node else inst.data.un_node.src_node.toAbsolute(baseline);
        return .{ .use = use, .operand = operand, .node = node };
    }
};

test "only propagation suggests removing try, only optional tests accept null" {
    const Use = PayloadTest.Use;
    try testing.expect(Use.optional.mismatch(.optional) == null);
    try testing.expect(Use.optional.mismatch(.plain).?.note == null);
    try testing.expectEqualStrings("consider using 'try', 'catch', or 'if'", Use.optional.mismatch(.error_union).?.note.?);
    for ([_]Use{ .error_union, .propagate }) |use| {
        try testing.expect(use.mismatch(.error_union) == null);
        for ([_]Use.Found{ .plain, .optional }) |found| {
            const failure = use.mismatch(found).?;
            try testing.expectEqualStrings("error union", failure.expected);
            try testing.expectEqual(use == .propagate, failure.note != null);
        }
    }
}

// Field receivers request a reference. AstGen wraps the error union in
// a ref, but the call or saved value still owns the result storage.
fn unionOperand(zir: Zir, ref: Inst.Ref, by_ref: bool) ?Inst.Index {
    const i = ref.toIndex() orelse return null;
    if (!by_ref) return i;
    const inst = zir.instructions.get(@backingInt(i));
    if (mutableStorage(inst.tag) or inst.tag == .field_ptr or inst.tag == .optional_payload_safe_ptr or inst.tag == .decl_ref or inst.tag == .make_ptr_const or inst.tag == .alloc_comptime_mut) return i;
    if (inst.tag != .ref) return null;
    return inst.data.un_tok.operand.toIndex();
}

/// Pass the `try` syntax node and its ZIR result (the operand of
/// ensure_result_used for a statement or dbg_var_val for a const binding).
pub fn tryOperand(tree: Ast, zir: Zir, node: Ast.Node.Index, i: Inst.Index) error{UnsupportedBody}!TryCall {
    if (tree.language != .zig_0_17 or tree.nodeTag(node) != .@"try") return error.UnsupportedBody;
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .@"try" and inst.tag != .try_ptr) return error.UnsupportedBody;
    const unwrap = zir.extraData(Inst.Try, inst.data.pl_node.payload_index);
    const tags = zir.instructions.items(.tag);
    var lhs = tree.nodeData(node).node;
    while (tree.nodeTag(lhs) == .grouped_expression) lhs = tree.nodeData(lhs).node_and_token[0];
    const by_ref = inst.tag == .try_ptr and tree.nodeTag(lhs) != .deref;
    const call = unionOperand(zir, unwrap.data.operand, by_ref) orelse return error.UnsupportedBody;
    const source: @FieldType(TryCall, "source") = switch (tree.nodeTag(lhs)) {
        .identifier => .stored,
        .deref => .deref,
        .array_access => if (tags[@backingInt(call)] == .elem_ptr_load) .expression else return error.UnsupportedBody,
        .field_access => if (tags[@backingInt(call)] == .field_ptr_load) .expression else return error.UnsupportedBody,
        .@"if", .if_simple => if (tags[@backingInt(call)] == .block) .expression else return error.UnsupportedBody,
        .@"switch", .switch_comma => if (tags[@backingInt(call)] == .switch_block) .expression else return error.UnsupportedBody,
        .unwrap_optional => if (tags[@backingInt(call)] == .optional_payload_safe) .expression else return error.UnsupportedBody,
        .builtin_call_two, .builtin_call_two_comma => switch (tags[@backingInt(call)]) {
            .decl_literal, .as_node => .expression,
            else => return error.UnsupportedBody,
        },
        else => if (callSyntax(tree, lhs) and isCall(tags[@backingInt(call)])) .call else return error.UnsupportedBody,
    };

    if (unwrap.data.body_len < 3) return error.UnsupportedBody;
    const body = zir.bodySlice(unwrap.end, unwrap.data.body_len);
    const code = zir.instructions.get(@backingInt(body[0]));
    const ret = zir.instructions.get(@backingInt(body[body.len - 1]));
    const code_tag: Inst.Tag = if (inst.tag == .try_ptr) .err_union_code_ptr else .err_union_code;
    if (code.tag != code_tag or code.data.un_node.operand != unwrap.data.operand or
        tags[@backingInt(body[body.len - 2])] != .dbg_stmt or
        ret.tag != .ret_node or ret.data.un_node.operand != body[0].toRef()) return error.UnsupportedBody;
    const defers = body[1 .. body.len - 2];
    for (defers) |d| if (tags[@backingInt(d)] != .@"defer") return error.UnsupportedBody;
    return .{ .operand = call, .source = source, .defers = defers };
}

pub const Catch = struct {
    operand: Inst.Index,
    source: enum { call, stored, chain, expression },
    payload: Inst.Ref,
    trap: ?Ast.Node.Index,
    capture: bool,
};

/// A stored operand retains its initializer's ZIR tag. Never repeat it.
pub fn catchOperand(tree: Ast, zir: Zir, baseline: Ast.Node.Index, condition: Inst.Ref, yes: []const Inst.Index) error{UnsupportedExpression}!?Catch {
    const i = condition.toIndex() orelse return null;
    const test_inst = zir.instructions.get(@backingInt(i));
    const by_ref = test_inst.tag == .is_non_err_ptr;
    if (!by_ref and test_inst.tag != .is_non_err) return null;
    const test_data = test_inst.data.un_node;
    const node = test_data.src_node.toAbsolute(baseline);
    if (tree.nodeTag(node) != .@"catch") return error.UnsupportedExpression;
    const operand = unionOperand(zir, test_data.operand, by_ref) orelse return error.UnsupportedExpression;
    const tag = zir.instructions.items(.tag)[@backingInt(operand)];
    var lhs = tree.nodeData(node).node_and_node[0];
    while (tree.nodeTag(lhs) == .grouped_expression) lhs = tree.nodeData(lhs).node_and_token[0];
    const stored = switch (tree.nodeTag(lhs)) {
        .identifier => true,
        .@"if" => tag == .block and !by_ref,
        .field_access => tag == .field_ptr or tag == .field_ptr_load,
        .unwrap_optional => tag == .optional_payload_safe or (by_ref and tag == .optional_payload_safe_ptr),
        .deref => tag == .deref,
        else => false,
    };
    const chain = tag == .block and (tree.nodeTag(lhs) == .@"catch" or tree.nodeTag(lhs) == .@"orelse");
    var buf: [2]Ast.Node.Index = undefined;
    const expression = !stored and (tag == .as_node or (tag == .switch_block and tree.fullSwitch(lhs) != null) or
        (tag == .block and !by_ref and tree.blockStatements(&buf, lhs) != null));
    if (!stored and !chain and !expression and (!isCall(tag) or !callSyntax(tree, lhs))) return error.UnsupportedExpression;
    const payload = zir.instructions.get(@backingInt(yes[0]));
    const payload_tag: Inst.Tag = if (by_ref) .err_union_payload_unsafe_ptr else .err_union_payload_unsafe;
    if (payload.tag != payload_tag or payload.data.un_node.operand != test_data.operand) return error.UnsupportedExpression;
    const handler = tree.nodeData(node).node_and_node[1];
    return .{
        .operand = operand,
        .source = if (stored) .stored else if (chain) .chain else if (expression) .expression else .call,
        .payload = yes[0].toRef(),
        .trap = if (tree.nodeTag(handler) == .unreachable_literal) handler else null,
        .capture = tree.tokenTag(tree.nodeMainToken(node) + 1) == .pipe,
    };
}

const Fixture = struct {
    tree: Ast,
    zir: Zir,

    fn init(source: [:0]const u8) !Fixture {
        var tree = try Ast.parse(testing.allocator, source, .{ .language = .zig_0_17 });
        errdefer tree.deinit(testing.allocator);
        try testing.expectEqual(0, tree.errors.len);
        var zir = try frontend.AstGen.generate(testing.allocator, tree);
        errdefer zir.deinit(testing.allocator);
        try testing.expect(!zir.hasCompileErrors());
        return .{ .tree = tree, .zir = zir };
    }

    fn deinit(f: *Fixture) void {
        f.zir.deinit(testing.allocator);
        f.tree.deinit(testing.allocator);
        f.* = undefined;
    }

    fn function(f: Fixture, index: usize) Zir.FnInfo {
        var n: usize = 0;
        for (f.zir.instructions.items(.tag), 0..) |tag, i| {
            if (tag != .func and tag != .func_inferred) continue;
            if (n == index) return f.zir.getFnInfo(@fromBackingInt(@intCast(i)));
            n += 1;
        }
        unreachable;
    }

    fn readTry(f: Fixture, marker: Inst.Tag) !TryCall {
        for (f.tree.nodes.items(.tag), 0..) |tag, n| {
            if (tag != .@"try") continue;
            for (f.zir.instructions.items(.tag), f.zir.instructions.items(.data)) |op, data| {
                if (op != marker) continue;
                const ref = if (op == .dbg_var_val) data.str_op.operand else data.un_node.operand;
                const i = ref.toIndex() orelse continue;
                if (f.zir.instructions.items(.tag)[@backingInt(i)] != .@"try") continue;
                return tryOperand(f.tree, f.zir, @fromBackingInt(@intCast(n)), i);
            }
        }
        return error.MissingTry;
    }
};

test "try expect propagates the inferred error or falls through with void" {
    var f = try Fixture.init(
        \\fn expect(ok: bool) !void { if (!ok) return error.Bad; }
        \\test { try expect(true); }
    );
    defer f.deinit();
    const info = f.function(0);
    const ty = (try returnType(f.zir, info)).?;
    try testing.expectEqual(.none, ty.error_set);
    try testing.expectEqual(.void_type, ty.payload);
    const last = f.zir.instructions.get(@backingInt(info.body[info.body.len - 1]));
    try testing.expectEqual(.ret_implicit, last.tag);
    try testing.expectEqual(.void_value, last.data.un_tok.operand);
    const call = (try f.readTry(.ensure_result_used)).operand;
    try testing.expectEqual(.call, f.zir.instructions.items(.tag)[@backingInt(call)]);
}

test "try preserves a namespace call" {
    var f = try Fixture.init(
        \\const checks = struct { fn run() !void {} };
        \\test { try checks.run(); }
    );
    defer f.deinit();
    const call = (try f.readTry(.ensure_result_used)).operand;
    try testing.expectEqual(.field_call, f.zir.instructions.items(.tag)[@backingInt(call)]);
}

test "const binding unwraps the typed result of a call" {
    var f = try Fixture.init(
        \\fn next(x: u8) !u8 { if (x == 0) return error.Bad; return x + 1; }
        \\test { const n = try next(2); if (n != 3) return error.Wrong; }
    );
    defer f.deinit();
    const ty = (try returnType(f.zir, f.function(0))).?;
    try testing.expectEqual(.u8_type, ty.payload);
    const call = (try f.readTry(.dbg_var_val)).operand;
    const data = f.zir.instructions.items(.data)[@backingInt(call)];
    const callee = f.zir.extraData(Inst.Call, data.pl_node.payload_index).data.callee.toIndex().?;
    try testing.expectEqualStrings("next", f.zir.instructions.items(.data)[@backingInt(callee)].str_tok.get(f.zir));
}

test "explicit sets retain their identity; plain returns are distinct" {
    var f = try Fixture.init(
        \\const E = error{Bad};
        \\fn a() E!u16 { return 7; }
        \\fn b() error{Bad}!bool { return true; }
        \\fn c() anyerror!void {}
        \\fn d() u8 { return 2; }
        \\const Future = opaque {};
        \\fn e() E!*Future { return error.Bad; }
    );
    defer f.deinit();
    const a = (try returnType(f.zir, f.function(0))).?;
    const b = (try returnType(f.zir, f.function(1))).?;
    const c = (try returnType(f.zir, f.function(2))).?;
    const tags = f.zir.instructions.items(.tag);
    try testing.expectEqual(.decl_val, tags[@backingInt(a.error_set.toIndex().?)]);
    try testing.expectEqual(.u16_type, a.payload);
    try testing.expectEqual(.error_set_decl, tags[@backingInt(b.error_set.toIndex().?)]);
    try testing.expectEqual(.bool_type, b.payload);
    try testing.expectEqual(.anyerror_type, c.error_set);
    try testing.expectEqual(.void_type, c.payload);
    try testing.expect(try returnType(f.zir, f.function(3)) == null);
    const e = (try returnType(f.zir, f.function(4))).?;
    try testing.expectEqual(.decl_val, tags[@backingInt(e.error_set.toIndex().?)]);
    try testing.expectEqual(.ptr_type, tags[@backingInt(e.payload.toIndex().?)]);
}

test "fallible pointers consume the qualified element and reject computed prefixes" {
    var f = try Fixture.init(
        \\const Api = @import("api.zig");
        \\fn open() Api.Error!*Api.Handle { return error.Bad; }
        \\fn lookup() !*const Api.Nested.Handle { return error.Bad; }
        \\fn aligned() !*align(64) Api.Handle { return error.Bad; }
        \\fn computed() !*const @TypeOf(Api.value) { return error.Bad; }
    );
    defer f.deinit();
    const tags = f.zir.instructions.items(.tag);
    for (0..3) |i| {
        const ty = (try returnType(f.zir, f.function(i))).?;
        const ptr = f.zir.instructions.get(@backingInt(ty.payload.toIndex().?));
        try testing.expectEqual(.ptr_type, ptr.tag);
        const elem = f.zir.extraData(Inst.PtrType, ptr.data.ptr_type.payload_index).data.elem_type;
        try testing.expectEqual(.field_ptr_load, tags[@backingInt(elem.toIndex().?)]);
    }
    try testing.expectError(error.UnsupportedSignature, returnType(f.zir, f.function(3)));
}

test "optional returns consume the whole child type before the wrapper" {
    var f = try Fixture.init(
        \\const Node = struct {};
        \\fn a() !?u32 { return null; }
        \\fn b() error{Bad}!?u13 { return null; }
        \\fn c() anyerror!?*const Node { return null; }
        \\fn d() !?@TypeOf(true) { return null; }
        \\fn e() !?*const @TypeOf(true) { return null; }
        \\fn f() ?error{Bad}!u32 { return null; }
    );
    defer f.deinit();
    for (0..3) |i| {
        const ty = (try returnType(f.zir, f.function(i))).?;
        try testing.expect(!ty.optional);
        try testing.expectEqual(.optional_type, f.zir.instructions.items(.tag)[@backingInt(ty.payload.toIndex().?)]);
    }
    for (3..5) |i| try testing.expectError(error.UnsupportedSignature, returnType(f.zir, f.function(i)));
    const outer = (try returnType(f.zir, f.function(5))).?;
    try testing.expect(outer.optional);
    try testing.expectEqual(.u32_type, outer.payload);
}

test "a pointer table consumes exactly its element, wrappers and sentinel casts" {
    var f = try Fixture.init(
        \\fn table() ![:null]const ?[*:0]const u16 { return error.Full; }
    );
    defer f.deinit();
    const info = f.function(0);
    const ty = (try returnType(f.zir, info)).?;
    const body = info.ret_ty_body[0 .. info.ret_ty_body.len - 1];
    var edited: [8]Inst.Index = undefined;
    for (body, 0..) |step, i| {
        @memcpy(edited[0..i], body[0..i]);
        @memcpy(edited[i..][0 .. body.len - i - 1], body[i + 1 ..]);
        try testing.expectError(error.UnsupportedSignature, checkedResult(f.zir, edited[0 .. body.len - 1], ty.payload, .none));
        edited[i] = step;
        @memcpy(edited[i + 1 ..][0 .. body.len - i], body[i..]);
        try testing.expectError(error.UnsupportedSignature, checkedResult(f.zir, edited[0 .. body.len + 1], ty.payload, .none));
    }
}

test "computed types cannot be skipped" {
    var f = try Fixture.init(
        \\fn set() type { return error{Bad}; }
        \\fn a() set()!u8 { return 1; }
        \\fn b() !@TypeOf(true) { return true; }
    );
    defer f.deinit();
    try testing.expectError(error.UnsupportedSignature, returnType(f.zir, f.function(1)));
    try testing.expectError(error.UnsupportedSignature, returnType(f.zir, f.function(2)));
}

test "do not discard deferred work or repeat a stored call" {
    inline for (.{ "defer cleanup(); try run();", "errdefer cleanup(); try run();" }) |stmt| {
        var f = try Fixture.init("fn cleanup() void {} fn run() !void {} test { " ++ stmt ++ " }");
        defer f.deinit();
        try testing.expectEqual(1, (try f.readTry(.ensure_result_used)).defers.len);
    }
    var f = try Fixture.init("fn run() !void {} test { const saved = run(); try saved; }");
    defer f.deinit();
    try testing.expectEqual(.stored, (try f.readTry(.ensure_result_used)).source);
}
