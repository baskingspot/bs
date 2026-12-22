//! Integer, packed, enum, error set and type info switches in successful Zig 0.17 AstGen output.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;
const Inst = Zir.Inst;
const Item = Inst.SwitchBlock.ItemInfo;

/// Classify the source type before lowering it to a comparison key. A slice
/// is not an address, and a packed aggregate switches on its backing bits.
pub const Target = enum {
    slice,
    array,
    vector,
    float,
    null,
    undefined,
    optional,
    error_union,
    nonpacked_struct,
    untagged_union,
    backing_bits,
    tagged_union,
    address,
    comptime_int,
    enum_literal,
    function,
    type,

    pub fn aggregate(zir: Zir, owner: Inst.Index) ?Target {
        return switch (zir.instructions.items(.data)[@backingInt(owner)].extended.opcode) {
            .struct_decl => if (zir.getStructDecl(owner).layout == .@"packed") .backing_bits else .nonpacked_struct,
            .union_decl => switch (zir.getUnionDecl(owner).kind) {
                .auto, .@"extern" => .untagged_union,
                .@"packed", .packed_explicit => .backing_bits,
                else => .tagged_union,
            },
            else => null,
        };
    }

    pub fn check(target: Target, has_else: bool) !void {
        switch (target) {
            .backing_bits, .tagged_union => {}, // Coverage depends on the labels.
            .address, .comptime_int, .enum_literal, .function, .type => if (!has_else) return error.MissingSwitchCase,
            else => return error.TypeMismatch,
        }
    }
};

pub const Switch = struct {
    operand: Inst.Ref,
    cases: []const Case,
    fallback: Arm,
    ranges: []const Range,
    capture: ?struct { ref: Inst.Ref, boolean: bool } = null,
    tag_capture: ?Inst.Ref = null,

    pub fn select(sw: Switch, known: ?i130) ?Arm {
        if (sw.cases.len == 0) return sw.fallback;
        const n = known orelse return null;
        for (sw.cases) |case| for (case.ranges) |range| {
            if (n >= range.first and n <= range.last) return case.arm;
        };
        return sw.fallback;
    }

    /// Keep the fallback last on ties, otherwise postpone the first best
    /// case. Its ranges then test the fallback with the opposite polarity.
    pub fn postponed(sw: Switch, zir: Zir, target: Inst.Index) ?usize {
        var best = armEnd(zir, target, sw.fallback.body).priority(zir);
        var index: ?usize = null;
        for (sw.cases, 0..) |case, i| {
            if (best == .live) break;
            const candidate = armEnd(zir, target, case.arm.body).priority(zir);
            if (@backingInt(candidate) > @backingInt(best)) {
                index = i;
                best = candidate;
            }
        }
        return index;
    }

    /// The last case to lower after a default that only traps.
    pub fn afterTrap(sw: Switch, zir: Zir) ?usize {
        if (directExit(zir, sw.fallback.body, .@"unreachable") == null) return null;
        var i = sw.cases.len;
        while (i != 0) {
            i -= 1;
            if (directExit(zir, sw.cases[i].arm.body, .@"unreachable") == null) return i;
        }
        return null;
    }

    /// A void catch can resume on success and on empty handlers. Include
    /// the default in the partition: coverage may have put a return there.
    pub fn forwarding(sw: Switch, arena: Allocator, zir: Zir, owner: Inst.Index) !?[]const Arm {
        var returns: std.ArrayList(Arm) = .empty;
        var resumes = false;
        for (0..sw.cases.len + 1) |i| {
            const arm = if (i == sw.cases.len) sw.fallback else sw.cases[i].arm;
            if (arm.forwarded_error != null) {
                try returns.append(arena, arm);
            } else {
                if (arm.result != .void_value) return null;
                const exit = directBreak(zir, arm.body) orelse return null;
                const br = zir.instructions.items(.data)[@backingInt(exit)].@"break";
                if (zir.extraData(Inst.Break, br.payload_index).data.block_inst != owner) return null;
                resumes = true;
            }
        }
        return if (resumes and returns.items.len != 0) returns.items else null;
    }

    // AstGen fuses `if (call()) ... else |e| switch (e)` into one
    // dispatch. Only attach status zero after checking error coverage.
    pub fn withSuccess(sw: Switch, arena: Allocator, body: []const Inst.Index) !Switch {
        const cases = try arena.alloc(Case, sw.cases.len + 1);
        cases[0] = .{ .ranges = &.{.{ .first = 0, .last = 0 }}, .arm = .init(body, .void_value, null) };
        @memcpy(cases[1..], sw.cases);
        return .{ .operand = sw.operand, .cases = cases, .fallback = sw.fallback, .ranges = sw.ranges };
    }
};

pub const Case = struct {
    ranges: []const Range,
    arm: Arm,
};

/// Inclusive. A single item has equal endpoints.
pub const Range = struct { first: i128, last: i128 };

pub const Duplicate = struct {
    previous: usize,
    current: usize,
    // Impossible errors have a source position but no runtime code.
    error_name: ?[]const u8 = null,
};

/// Borrows the arena's explicit labels in ZIR order, even on failure.
pub const Coverage = struct {
    ranges: []const Range,
    duplicate: ?Duplicate,
    reversed: ?usize = null,
    unresolved: ?struct { item: usize, end: bool = false } = null,
    invalid_range: ?usize = null,
    missing_default: bool = false,

    pub const empty: Coverage = .{ .ranges = &.{}, .duplicate = null };

    pub fn contains(c: Coverage, value: i130) bool {
        for (c.ranges) |r| if (r.first <= value and value <= r.last) return true;
        return false;
    }
};

/// Endpoints have already been coerced to the operand type. Check the
/// bounded comparison chain in place, without reordering arms. A comptime
/// integer has no finite width and always needs a fallback.
fn coversDomain(ranges: []const Range, bits: ?u7) !bool {
    var coverage: Coverage = .empty;
    return checkCoverage(ranges, bits, &coverage);
}

fn checkCoverage(ranges: []const Range, bits: ?u7, coverage: *Coverage) !bool {
    coverage.* = .{ .ranges = ranges, .duplicate = null };
    var covered: i128 = 0;
    for (ranges, 0..) |item, n| {
        if (item.first > item.last) {
            coverage.reversed = n;
            return error.ReversedSwitchRange;
        }
        for (ranges[0..n], 0..) |prev, j| {
            if (item.first <= prev.last and prev.first <= item.last) {
                coverage.duplicate = .{ .previous = j, .current = n };
                return error.DuplicateSwitchValue;
            }
        }
        if (bits != null) covered += item.last - item.first + 1;
    }
    return bits != null and covered == @as(i128, 1) << bits.?;
}

pub const Arm = struct {
    /// Includes the terminator. Only Sema knows which arms are demanded,
    /// so keep unreachable and compile_error as their own results.
    body: []const Inst.Index,
    result: Inst.Ref,
    value_block: ?Inst.Index = null,
    index: ?Zir.UnwrappedSwitchBlock.Case.Index,
    terminal_statements: bool,
    forwarded_error: ?[]const u8,
    error_capture: ?*const ErrorCapture = null,
    /// A switch on storage may mix pointer and value prongs.
    storage_capture: Inst.SwitchBlock.ProngInfo.Capture,
    /// A single label or an inline specialization makes a capture known.
    capture_item: ?*const Range = null,
    capture_by_ref: bool,
    union_field: ?usize = null,

    pub const ErrorCapture = struct {
        ref: Inst.Ref,
        names: []const []const u8,
        codes: []const Range,
    };

    pub fn init(body: []const Inst.Index, result: Inst.Ref, index: ?Zir.UnwrappedSwitchBlock.Case.Index) Arm {
        return .{ .body = body, .result = result, .index = index, .terminal_statements = false, .forwarded_error = null, .storage_capture = .none, .capture_by_ref = false };
    }

    pub fn selectedResult(a: Arm, zir: Zir, target: Inst.Index) !Inst.Ref {
        const reader: Reader = .{ .zir = zir, .target = target, .offset = 0, .mode = .return_expression };
        const selected = try reader.arm(a.body, a.index orelse return error.UnsupportedBody, false);
        if (!reader.breaksToTarget(a.body)) return error.UnsupportedBody;
        return selected.result;
    }
};

pub const ArmEnd = union(enum) {
    live: Inst.Ref,
    transfer: enum { repeat, outer_break, outer_continue },
    terminal,

    // A plain fallthrough can join assignments. AstGen also emits a break
    // for calls that may resolve to noreturn. An enclosing loop can need a
    // break last, but only a local continue closes this switch header.
    fn priority(end: ArmEnd, zir: Zir) enum { terminal, outer_continue, outer_break, repeat, call, live } {
        switch (end) {
            .terminal => return .terminal,
            .transfer => |edge| return switch (edge) {
                // An enclosing switch needs a back edge, not a trap, last.
                .outer_continue => .outer_continue,
                .outer_break => .outer_break,
                .repeat => .repeat,
            },
            .live => |operand| {
                const i = operand.toIndex() orelse return .live;
                return switch (zir.instructions.items(.tag)[@backingInt(i)]) {
                    .call, .field_call, .builtin_call => .call,
                    else => .live,
                };
            },
        }
    }
};

/// Decoded bodies include their terminator. The join target may be a
/// labeled destination rather than the switch that contains the arm.
pub fn armEnd(zir: Zir, target: Inst.Index, body: []const Inst.Index) ArmEnd {
    const end = zir.instructions.get(@backingInt(body[body.len - 1]));
    if (end.tag != .@"break" and end.tag != .break_inline and end.tag != .switch_continue) return .terminal;
    const br = end.data.@"break";
    const local = zir.extraData(Inst.Break, br.payload_index).data.block_inst == target;
    if (end.tag == .switch_continue) return .{ .transfer = if (local) .repeat else .outer_continue };
    return if (local) .{ .live = br.operand } else .{ .transfer = .outer_break };
}

/// Inspect exits before resolving the switch operand or its labels.
pub fn exitArm(zir: Zir, block: Zir.UnwrappedSwitchBlock, target: Inst.Index) ?[]const Inst.Index {
    return findExit(zir, block, target, null);
}

/// Whether an arm's value is the null literal.
pub fn hasNullArm(zir: Zir, block: Zir.UnwrappedSwitchBlock, target: Inst.Index) bool {
    return findExit(zir, block, target, .null_value) != null;
}

/// In `break :outer switch (...) { ... => arm: { ... } }`, a guarded
/// break to outer can join the arm's result only if both breaks pass
/// their operand on unchanged. Even an intervening cast may trap.
pub fn forwardsArm(zir: Zir, arm: Inst.Index, outer: Inst.Index) bool {
    const tags = zir.instructions.items(.tag);
    if (tags[@backingInt(arm)] != .block or tags[@backingInt(outer)] != .block) return false;
    const block = zir.extraData(Inst.Block, zir.instructions.items(.data)[@backingInt(outer)].pl_node.payload_index);
    const body = zir.bodySlice(block.end, block.data.body_len);
    const exit = armEnd(zir, outer, body);
    if (exit != .live) return false;
    const sw = exit.live.toIndex() orelse return false;
    if (tags[@backingInt(sw)] != .switch_block) return false;
    return findExit(zir, zir.getSwitchBlock(sw), sw, arm.toRef()) != null;
}

fn findExit(zir: Zir, block: Zir.UnwrappedSwitchBlock, target: Inst.Index, operand: ?Inst.Ref) ?[]const Inst.Index {
    var reader: Reader = .{ .zir = zir, .target = target, .offset = block.end };
    if (block.else_case) |fallback| if (reader.exitsWith(fallback.body, operand)) return fallback.body;
    var it = block.iterateCases();
    while (it.next()) |case| {
        const body = reader.take(case.prong_info.body_len);
        if (reader.exitsWith(body, operand)) return body;
        for (case.item_infos) |item| reader.offset += item.bodyLen() orelse 0;
        for (case.range_infos) |range| {
            reader.offset += range[0].bodyLen() orelse 0;
            reader.offset += range[1].bodyLen() orelse 0;
        }
    }
    return null;
}

/// A prong can end in an inner switch whose arms supply the outer label's
/// value or return. AstGen still appends an unreachable void break.
pub fn nestedExit(zir: Zir, sw: Inst.Index) bool {
    const block = zir.getSwitchBlock(sw);
    var reader: Reader = .{ .zir = zir, .target = sw, .offset = block.end };
    if (block.else_case) |fallback| if (reader.endsInExit(fallback.body)) return true;
    var it = block.iterateCases();
    while (it.next()) |case| {
        const body = reader.take(case.prong_info.body_len);
        if (reader.endsInExit(body)) return true;
        for (case.item_infos) |item| reader.offset += item.bodyLen() orelse 0;
        for (case.range_infos) |range| {
            reader.offset += range[0].bodyLen() orelse 0;
            reader.offset += range[1].bodyLen() orelse 0;
        }
    }
    return false;
}

pub const Selection = struct {
    index: Zir.UnwrappedSwitchBlock.Case.Index,
    body: []const Inst.Index,
    capture: Inst.SwitchBlock.ProngInfo.Capture,
    /// Union field indices in source order, for non-inline grouped captures.
    capture_fields: []const usize = &.{},
    tag_capture: bool,
    whole_union: bool,

    pub fn expression(sel: Selection, zir: Zir, target: Inst.Index) !Inst.Ref {
        const reader: Reader = .{ .zir = zir, .target = target, .offset = 0 };
        return (try reader.arm(sel.body, sel.index, false)).result;
    }

    pub fn valueArm(sel: Selection, zir: Zir, target: Inst.Index, loop: ?Loop, mode: Mode) !Arm {
        // Loop transfers contribute no peer. Lower any preceding statements
        // on the selected edge before transferring control.
        if (loop) |targets| if (sel.body.len != 0) {
            const exit = sel.body[sel.body.len - 1];
            if (zir.instructions.items(.tag)[@backingInt(exit)] == .@"break") {
                const br = zir.instructions.items(.data)[@backingInt(exit)].@"break";
                if (targets.contains(zir.extraData(Inst.Break, br.payload_index).data.block_inst)) {
                    var arm: Arm = .init(sel.body, exit.toRef(), sel.index);
                    arm.terminal_statements = directExit(zir, sel.body, .@"break") == null;
                    return arm;
                }
            }
        };
        const reader: Reader = .{ .zir = zir, .target = target, .offset = 0, .mode = mode };
        return reader.arm(sel.body, sel.index, false);
    }

    pub fn breakValue(sel: Selection, zir: Zir, sw: Inst.Index, mode: Mode) !Inst.Ref {
        const reader: Reader = .{ .zir = zir, .target = sw, .offset = 0, .mode = mode };
        return (try reader.arm(sel.body, sel.index, false)).result;
    }
};

/// AstGen emits scalar prongs first, then groups with singles before ranges.
/// `_` consumes no slot in the decoded ranges.
pub fn itemNode(tree: frontend.Ast, node: frontend.Ast.Node.Index, index: usize) ?frontend.Ast.Node.Index {
    const sw = tree.fullSwitch(node) orelse return null;
    var ordinal: usize = 0;
    for ([_]bool{ true, false }) |scalar| {
        for (sw.ast.cases) |case| {
            const values = tree.fullSwitchCase(case).?.ast.values;
            if (scalar != (values.len == 1 and tree.nodeTag(values[0]) != .switch_range)) continue;
            for ([_]bool{ false, true }) |range| {
                for (values) |value| {
                    if (range != (tree.nodeTag(value) == .switch_range)) continue;
                    if (tree.nodeTag(value) == .identifier and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(value)), "_")) continue;
                    if (ordinal == index) return value;
                    ordinal += 1;
                }
            }
        }
    }
    return null;
}

/// AstGen numbers single and grouped cases independently in source order.
pub fn statement(prong: ?Zir.UnwrappedSwitchBlock.Case.Index, tree: frontend.Ast, node: frontend.Ast.Node.Index) !frontend.Ast.Node.Index {
    const target = if (tree.fullIf(node)) |branch| blk: {
        if (prong == null) return branch.ast.then_expr;
        break :blk branch.ast.else_expr.unwrap() orelse return error.UnsupportedBody;
    } else node;
    const index = prong orelse return error.UnsupportedBody;
    const sw = tree.fullSwitch(target) orelse return error.UnsupportedBody;
    var ordinal: usize = 0;
    for (sw.ast.cases) |case| {
        const c = tree.fullSwitchCase(case).?.ast;
        if (c.values.len == 0) {
            if (std.meta.eql(index, .@"else")) return c.target_expr;
            continue;
        }
        const scalar = c.values.len == 1 and tree.nodeTag(c.values[0]) != .switch_range;
        if (scalar != (index.kind == .scalar)) continue;
        if (ordinal == index.value) return c.target_expr;
        ordinal += 1;
    }
    return error.UnsupportedBody;
}

pub fn selectVoid(zir: Zir, i: Inst.Index) !Selection {
    const block = zir.getSwitchBlock(i);
    if (block.has_under or block.has_continue or block.anyRanges()) return error.UnsupportedExpression;
    if (block.prong_infos.len == 0) {
        if (block.else_case == null) return error.MissingSwitchCase;
        if (block.else_case.?.capture != .none) return error.UnsupportedExpression;
        return selectFallback(block);
    }
    var reader: Reader = .{ .zir = zir, .target = i, .offset = block.end };
    var it = block.iterateCases();
    const c = it.next().?;
    const body = reader.take(c.prong_info.body_len);
    const steps = reader.take(c.item_infos[0].bodyLen() orelse return error.UnsupportedExpression);
    if (steps.len != 1 or try reader.result(steps, .break_inline) != .void_value) return error.UnsupportedExpression;
    if (block.totalItemsLen() != 1) return error.UnsupportedExpression;
    if (block.else_case != null) return error.UnreachableElse;
    if (c.prong_info.capture != .none or c.prong_info.has_tag_capture) return error.UnsupportedExpression;
    return .{ .body = body, .index = c.index, .capture = .none, .tag_capture = false, .whole_union = false };
}

pub fn selectFallback(block: Zir.UnwrappedSwitchBlock) !Selection {
    if (block.prong_infos.len != 0 or block.has_continue or block.has_under) return error.UnsupportedExpression;
    const arm = block.else_case orelse return error.UnsupportedExpression;
    if (arm.is_inline or arm.has_tag_capture or arm.capture == .by_ref) return error.UnsupportedExpression;
    return .{ .body = arm.body, .index = arm.index, .capture = arm.capture, .tag_capture = false, .whole_union = false };
}

/// Validate against the enum carried by the field, not the field tag.
pub fn selectEnumField(zir: Zir, block: Zir.UnwrappedSwitchBlock, field: anytype) !Selection {
    return switch (field) {
        inline else => |value| selectEnum(zir, block, value),
    };
}

/// A comptime integer has no finite domain. Check every label, but leave
/// the bodies (including dead compile errors) to declaration resolution.
pub fn selectInteger(zir: Zir, i: Inst.Index, block: Zir.UnwrappedSwitchBlock, key: i128) ![]const Inst.Index {
    if (block.has_continue or block.has_under) return error.UnsupportedExpression;
    const other = block.else_case orelse return error.MissingSwitchCase;
    if (other.capture != .none or other.has_tag_capture or other.is_inline) return error.UnsupportedExpression;
    var ranges: [63]Range = undefined;
    if (block.totalItemsLen() > ranges.len) return error.ExpressionTooDeep;
    var used: usize = 0;
    var selected = other.body;
    var reader: Reader = .{ .zir = zir, .target = i, .offset = block.end };
    var it = block.iterateCases();
    while (it.next()) |c| {
        const info = c.prong_info;
        if (info.capture != .none or info.has_tag_capture) return error.UnsupportedExpression;
        const body = reader.take(info.body_len);
        const start = used;
        for (c.item_infos) |item| {
            const value = try reader.integer(item, null);
            ranges[used] = .{ .first = value, .last = value };
            used += 1;
        }
        for (c.range_infos) |pair| {
            ranges[used].first = try reader.integer(pair[0], null);
            ranges[used].last = try reader.integer(pair[1], null);
            used += 1;
        }
        for (ranges[start..used]) |range| {
            if (range.first <= key and key <= range.last) selected = body;
        }
    }
    _ = try coversDomain(ranges[0..used], null);
    return selected;
}

/// Validate the entire label set, but borrow only the selected body. Enum
/// literals are packed into ItemInfo and have no trailing instruction body.
pub fn selectEnum(zir: Zir, block: Zir.UnwrappedSwitchBlock, key: anytype) !Selection {
    // Index named members, never the entire u64 domain of CompilerBackend.
    const fields = @typeInfo(@TypeOf(key)).@"enum";
    const members = std.StaticStringMap(@TypeOf(key)).initEnum();
    var seen: std.bit_set.Static(fields.field_names.len) = .empty;
    return selectNamed(null, zir, block, members, &seen, fields.mode == .exhaustive, key, null);
}

pub const UnionFields = std.array_hash_map.String(Inst.Ref);

pub const UnionArm = struct { field: usize, selection: Selection };

/// AstGen can use the switch instruction itself instead of a placeholder.
pub fn hasCapture(block: Zir.UnwrappedSwitchBlock) bool {
    for (block.prong_infos) |info| if (info.capture != .none or info.has_tag_capture) return true;
    if (block.else_case) |other| return other.capture != .none or other.has_tag_capture;
    return false;
}

/// Specialize each inhabited field once, including inline and catch-all prongs.
pub fn unionArms(arena: Allocator, zir: Zir, block: Zir.UnwrappedSwitchBlock, fields: *const UnionFields, limit: usize, labels: anytype) ![]UnionArm {
    if (fields.count() > limit or block.totalItemsLen() > limit) return error.ExpressionTooDeep;
    const arms = try arena.alloc(UnionArm, fields.count());
    var n: usize = 0;
    for (fields.values(), 0..) |ty, field| {
        if (ty == .noreturn_type) continue;
        const sel = try selectUnion(arena, zir, block, fields, field, labels);
        if (sel.body.len == 0) return error.UnsupportedBody;
        // Embedded variants require identical storage. For standalone
        // unions Sema coerces each active field to the group's peer type.
        if (@TypeOf(labels) == @TypeOf(null)) for (sel.capture_fields) |index| {
            if (fields.values()[index] != ty) return error.UnsupportedUnionType;
        };
        arms[n] = .{ .field = field, .selection = sel };
        n += 1;
    }
    if (n == 0) return error.UnsupportedExpression;
    return arms[0..n];
}

pub fn selectOpenEnumTag(arena: Allocator, zir: Zir, block: Zir.UnwrappedSwitchBlock, fields: *const UnionFields, active: usize) !Selection {
    var seen = try std.bit_set.Dynamic.initEmpty(arena, fields.count());
    defer seen.deinit(arena);
    return selectNamed(arena, zir, block, fields, &seen, false, active, null);
}

pub fn selectUnion(arena: Allocator, zir: Zir, block: Zir.UnwrappedSwitchBlock, fields: *const UnionFields, active: usize, labels: anytype) !Selection {
    var seen = try std.bit_set.Dynamic.initEmpty(arena, fields.count());
    defer seen.deinit(arena);
    var sel = try selectNamed(arena, zir, block, fields, &seen, true, active, labels);
    // Field access can put a ref before the payload's debug binding.
    if (sel.capture != .none or sel.tag_capture) {
        const tags = zir.instructions.items(.tag);
        const n: usize = @intFromBool(sel.body.len != 0 and tags[@backingInt(sel.body[0])] == .ref);
        if (sel.body.len > n and tags[@backingInt(sel.body[n])] == .dbg_var_val)
            sel.body = sel.body[n + 1 ..];
        if (sel.capture != .none and sel.tag_capture and sel.body.len != 0 and tags[@backingInt(sel.body[0])] == .dbg_var_val)
            sel.body = sel.body[1..];
    }
    return sel;
}

/// Optimize's legacy declarations and their tags share a coverage bit.
pub fn optimizeAlias(name: []const u8) ?std.lang.Optimize {
    inline for (@typeInfo(std.lang.Optimize).@"enum".decl_names) |decl| {
        const alias = @field(std.lang.Optimize, decl);
        if (@TypeOf(alias) == std.lang.Optimize and std.mem.eql(u8, name, decl)) return alias;
    }
    return null;
}

fn selectNamed(arena: ?Allocator, zir: Zir, block: Zir.UnwrappedSwitchBlock, members: anytype, seen: anytype, exhaustive: bool, key: anytype, labels: anytype) !Selection {
    const is_union = @TypeOf(members) == *const UnionFields;
    if ((!is_union and block.has_continue) or block.has_under or block.anyRanges()) return error.UnsupportedExpression;
    var selected: ?Selection = null;
    var offset = block.end;
    var it = block.iterateCases();
    while (it.next()) |c| {
        const info = c.prong_info;
        const arm = zir.bodySlice(offset, info.body_len);
        offset += info.body_len;
        const group: []usize = if (is_union and info.capture != .none and !info.is_inline and c.item_infos.len > 1)
            try arena.?.alloc(usize, c.item_infos.len)
        else
            &.{};
        for (c.item_infos, 0..) |item, position| {
            const index = if (item.kind == .enum_literal) blk: {
                const name = zir.nullTerminatedString(item.unwrap().enum_literal);
                if (members.getIndex(name)) |index| break :blk index;
                if (@TypeOf(key) == std.lang.Optimize) {
                    const alias = optimizeAlias(name) orelse return error.UnsupportedExpression;
                    break :blk members.getIndex(@tagName(alias)).?;
                }
                return error.UnsupportedExpression;
            } else blk: {
                if (@TypeOf(labels) == @TypeOf(null) or item.kind != .body_len) return error.UnsupportedExpression;
                var reader: Reader = .{ .zir = zir, .target = labels.owner, .offset = offset };
                const body = reader.take(item.unwrap().body_len);
                offset = reader.offset;
                break :blk try labels.fieldIndex(try reader.itemRef(body, .enumeration));
            };
            if (seen.isSet(index)) return error.UnsupportedExpression;
            seen.set(index);
            if (is_union) {
                if (group.len != 0) group[position] = index;
                if (index != key) continue;
            } else {
                if (members.values()[index] != key) continue;
                if (info.has_tag_capture) return error.UnsupportedExpression;
                if (info.capture != .none and (@TypeOf(key) != std.lang.TypeId or (key != .int and key != .vector and key != .array and key != .float and key != .pointer and key != .optional and key != .error_union and key != .error_set and key != .@"struct" and key != .@"enum" and key != .@"union" and key != .@"opaque" and key != .@"fn") or
                    info.capture != .by_val or (!info.is_inline and c.item_infos.len != 1))) return error.UnsupportedExpression;
            }
            // An inline group binds the active field alone, without peer resolution.
            selected = .{ .index = c.index, .body = arm, .capture = info.capture, .capture_fields = group, .tag_capture = info.has_tag_capture, .whole_union = false };
        }
    }
    const covered = exhaustive and seen.count() == seen.capacity();
    if (covered != (block.else_case == null)) {
        if (!is_union) return error.UnsupportedExpression;
        if (@TypeOf(labels) != @TypeOf(null)) try labels.invalidCoverage(seen, covered);
        return if (covered) error.UnreachableElse else error.MissingSwitchCase;
    }
    if (block.else_case) |other| {
        if (!is_union and selected == null and (other.capture != .none or other.has_tag_capture)) return error.UnsupportedExpression;
    }
    if (selected) |sel| return sel;
    const other = block.else_case.?;
    return .{ .index = other.index, .body = other.body, .capture = other.capture, .tag_capture = other.has_tag_capture, .whole_union = is_union and !other.is_inline };
}

pub fn selectType(zir: Zir, i: Inst.Index, key: Inst.Ref) !Selection {
    return selectTypeLabels(zir, i, key, null, null, null);
}

/// Check every label, even after finding the selected prong. Primitive
/// labels need no lookup; named types compare by declaration, not spelling.
pub fn selectTypeLabels(zir: Zir, i: Inst.Index, key: anytype, labels: anytype, arena: ?Allocator, node: ?frontend.Ast.Node.Index) !Selection {
    const block = zir.getSwitchBlock(i);
    if (block.has_continue or block.has_under or block.anyRanges()) return error.UnsupportedExpression;
    const other = block.else_case orelse return error.MissingSwitchCase;
    const primitive_count = @backingInt(Inst.Ref.enum_literal_type) + 1;
    const primitive = @TypeOf(labels) == @TypeOf(null);
    var seen: if (primitive) std.bit_set.Static(primitive_count) else std.AutoHashMapUnmanaged(@TypeOf(key), usize) = .empty;
    var ordinal: usize = 0;
    var reader: Reader = .{ .zir = zir, .target = i, .offset = block.end };
    var selected: ?Selection = null;
    var it = block.iterateCases();
    while (it.next()) |c| {
        const info = c.prong_info;
        const body = reader.take(info.body_len);
        for (c.item_infos) |item| {
            const steps = reader.take(item.bodyLen() orelse return error.UnsupportedExpression);
            const label = try reader.result(steps, .break_inline);
            if (primitive) {
                if (steps.len != 1 or @backingInt(label) >= primitive_count) return error.UnsupportedExpression;
                if (seen.isSet(@backingInt(label))) return error.DuplicateSwitchValue;
                seen.set(@backingInt(label));
                if (label != key) continue;
            } else {
                const first = zir.instructions.get(@backingInt(steps[0]));
                if (steps.len == 1) {
                    // A local type can be referenced directly by the break.
                    if (label == .none) return error.UnsupportedExpression;
                } else if ((steps.len == 3 or steps.len == 4) and first.tag == .block_comptime) {
                    // AstGen isolates the pointer or optional child's type expression.
                    if (steps.len == 4 or zir.instructions.items(.tag)[@backingInt(steps[1])] == .ptr_type) {
                        const ptr = zir.instructions.get(@backingInt(steps[1]));
                        if (ptr.tag != .ptr_type or zir.extraData(Inst.PtrType, ptr.data.ptr_type.payload_index).data.elem_type != steps[0].toRef()) return error.UnsupportedExpression;
                    }
                    const last = steps.len - 2;
                    const wrapper = zir.instructions.get(@backingInt(steps[last]));
                    if (steps[last].toRef() != label) return error.UnsupportedExpression;
                    if (steps.len == 4 or wrapper.tag != .ptr_type) {
                        if (wrapper.tag != .optional_type or wrapper.data.un_node.operand != steps[last - 1].toRef()) return error.UnsupportedExpression;
                    }
                } else if (steps.len == 3 and first.tag == .ptr_type) {
                    const wrapper = zir.instructions.get(@backingInt(steps[1]));
                    const child = switch (wrapper.tag) {
                        .optional_type => wrapper.data.un_node.operand,
                        .ptr_type => zir.extraData(Inst.PtrType, wrapper.data.ptr_type.payload_index).data.elem_type,
                        else => return error.UnsupportedExpression,
                    };
                    if (child != steps[0].toRef() or steps[1].toRef() != label) return error.UnsupportedExpression;
                } else if (steps.len == 2 and (first.tag == .ptr_type or first.tag == .optional_type or first.tag == .typeof_builtin or (first.tag == .extended and first.data.extended.opcode == .closure_get))) {
                    if (steps[0].toRef() != label) return error.UnsupportedExpression;
                } else if (first.tag == .decl_val and steps.len >= 3) {
                    const call = steps[steps.len - 2];
                    const inst = zir.instructions.get(@backingInt(call));
                    if (call.toRef() != label or inst.tag != .call or zir.extraData(Inst.Call, inst.data.pl_node.payload_index).data.callee != steps[0].toRef()) return error.UnsupportedExpression;
                    for (steps[1 .. steps.len - 2]) |step| if (zir.instructions.items(.tag)[@backingInt(step)] != .dbg_stmt) return error.UnsupportedExpression;
                } else {
                    const root: Inst.Tag = if (steps.len == 2) .decl_val else .decl_ref;
                    if (zir.instructions.items(.tag)[@backingInt(steps[0])] != root) return error.UnsupportedExpression;
                    var path = steps[0].toRef();
                    for (steps[1 .. steps.len - 1]) |step| {
                        const inst = zir.instructions.get(@backingInt(step));
                        if (inst.tag == .dbg_stmt) continue;
                        if (step.toRef() == label and inst.tag == .field_call) {
                            if (zir.extraData(Inst.FieldCall, inst.data.pl_node.payload_index).data.obj_ptr != path) return error.UnsupportedExpression;
                        } else {
                            const expected: Inst.Tag = if (step.toRef() == label) .field_ptr_load else .field_ptr;
                            if (inst.tag != expected or zir.extraData(Inst.Field, inst.data.pl_node.payload_index).data.lhs != path) return error.UnsupportedExpression;
                        }
                        path = step.toRef();
                    }
                    if (path != label) return error.UnsupportedExpression;
                }
                const identity = try labels.typeIdentity(label);
                const slot = try seen.getOrPut(arena.?, identity);
                if (slot.found_existing) {
                    if (node) |site| try labels.duplicateType(site, identity, .{ .previous = slot.value_ptr.*, .current = ordinal });
                    return error.DuplicateSwitchValue;
                }
                slot.value_ptr.* = ordinal;
                ordinal += 1;
                if (!std.meta.eql(identity, key)) continue;
            }
            if (info.has_tag_capture or info.capture == .by_ref) return error.UnsupportedExpression;
            selected = .{ .index = c.index, .body = body, .capture = info.capture, .tag_capture = false, .whole_union = false };
        }
    }
    if (selected) |sel| return sel;
    if (other.has_tag_capture or other.capture == .by_ref) return error.UnsupportedExpression;
    return .{ .index = other.index, .body = other.body, .capture = other.capture, .tag_capture = false, .whole_union = false };
}

/// Cases and ranges live in arena (including partial allocations on error).
/// Bodies and refs borrow zir. AstGen groups scalar cases before multi cases.
pub fn decode(arena: Allocator, zir: Zir, i: Inst.Index, max_items: u32) !Switch {
    return decodeCases(arena, zir, i, max_items, null, .expression);
}

/// A direct `else => return error.Name` has no value or preceding effects.
pub fn errorFallback(zir: Zir, block: Zir.UnwrappedSwitchBlock) ?Inst.Index {
    const other = block.else_case orelse return null;
    if (other.is_inline) return null;
    return directExit(zir, other.body, .ret_err_value);
}

fn directBreak(zir: Zir, body: []const Inst.Index) ?Inst.Index {
    if (body.len == 0) return null;
    const first = zir.instructions.get(@backingInt(body[0]));
    const restore = first.tag == .extended and first.data.extended.opcode == .restore_err_ret_index;
    return directExit(zir, body[@intFromBool(restore)..], .@"break");
}

pub fn directExit(zir: Zir, body: []const Inst.Index, tag: Inst.Tag) ?Inst.Index {
    if (body.len == 0) return null;
    const last = body[body.len - 1];
    const tags = zir.instructions.items(.tag);
    if (tags[@backingInt(last)] != tag) return null;
    for (body[0 .. body.len - 1]) |inst| {
        const prefix = tags[@backingInt(inst)];
        if (prefix == .dbg_stmt) continue;
        if (tag == .ret_node and prefix == .int) continue;
        if (tag == .break_inline and prefix == .check_comptime_control_flow) continue;
        if ((tag == .@"break" or tag == .break_inline or tag == .ret_node) and prefix == .restore_err_ret_index_unconditional) continue;
        return null;
    }
    return last;
}

pub const Loop = struct {
    exit: ?Inst.Index,
    step: Inst.Index,
    /// The second place a loop can leave to: the enclosing void label or, when
    /// `exit` is an enclosing value block, the loop's own break.
    label: ?Inst.Index = null,
    parent: ?*const Loop = null,

    fn accepts(loop: Loop, dest: Inst.Index, operand: Inst.Ref) bool {
        return operand == .void_value and loop.contains(dest);
    }

    pub fn contains(loop: Loop, dest: Inst.Index) bool {
        var current: ?*const Loop = &loop;
        while (current) |l| : (current = l.parent) {
            if (dest == l.exit or dest == l.step or dest == l.label) return true;
        }
        return false;
    }
};

pub const Mode = union(enum) { expression, inferred, initializer, return_expression, return_void, returns, error_statement, statement, known_statement, loop_statement, dispatch, inline_loop, catch_return, catch_record: ?Loop, catch_label: Inst.Index, catch_loop: Loop, break_value: struct { target: Inst.Index, outer: ?Inst.Index = null }, break_operand: Inst.Index };

/// A switch continue replaces the operand. A break (including AstGen's
/// implicit prong break) supplies the result instead. Neither may consume
/// a transfer intended for an enclosing label.
pub const Transition = union(enum) {
    redispatch: Inst.Ref,
    finish: Inst.Ref,
    trap,

    pub fn read(zir: Zir, owner: Inst.Index, end: Inst.Index) !Transition {
        const inst = zir.instructions.get(@backingInt(end));
        if (inst.tag == .@"unreachable") return .trap;
        if (inst.tag != .@"break" and inst.tag != .switch_continue) return error.UnsupportedBody;
        const br = inst.data.@"break";
        if (zir.extraData(Inst.Break, br.payload_index).data.block_inst != owner) return error.UnsupportedBody;
        return if (inst.tag == .switch_continue) .{ .redispatch = br.operand } else .{ .finish = br.operand };
    }
};

fn decodeCases(arena: Allocator, zir: Zir, i: Inst.Index, max_items: u32, labels: anytype, mode: Mode) !Switch {
    var coverage: Coverage = .empty;
    return decodeChecked(arena, zir, i, max_items, labels, mode, &coverage);
}

pub fn decodeChecked(arena: Allocator, zir: Zir, i: Inst.Index, max_items: u32, labels: anytype, mode: Mode, coverage: *Coverage) !Switch {
    const named = @TypeOf(labels) != @TypeOf(null) and @TypeOf(labels).named;
    const tag = zir.instructions.items(.tag)[@backingInt(i)];
    const by_ref = tag == .switch_block_ref and !named and mode == .returns;
    if (tag != .switch_block and !by_ref and !(named and tag == .switch_block_err_union)) return error.UnsupportedExpression;
    const block = zir.getSwitchBlock(i);
    if (block.has_continue != (mode == .dispatch)) return error.UnsupportedExpression;
    const open_tags = if (block.has_under) blk: {
        if (!named) return error.InvalidSwitchUnderscore;
        break :blk labels.openTags() orelse return error.InvalidSwitchUnderscore;
    } else null;
    const scalar = !named and @TypeOf(labels) != @TypeOf(null);
    const boolean = scalar and labels.boolean;
    const address = scalar and labels.address != null;
    const record = scalar and labels.record != null;
    var captured = false;
    const count = block.totalItemsLen();
    if (count > max_items) return error.ExpressionTooDeep;
    if (named and block.anyRanges()) {
        if (labels.closedTags() != null or labels.openTags() != null) return error.UnsupportedExpression;
        var ordinal: usize = 0;
        var cases = block.iterateCases();
        while (cases.next()) |case| {
            ordinal += case.item_infos.len;
            if (case.range_infos.len == 0) continue;
            coverage.invalid_range = ordinal;
            return error.InvalidSwitchRange;
        }
    }
    if ((boolean or address or record) and block.anyRanges()) return error.UnsupportedExpression;
    var reader: Reader = .{ .zir = zir, .target = i, .offset = block.end, .mode = mode };
    const catching = tag == .switch_block_err_union or mode == .error_statement or mode == .catch_label;
    const closed_tags: ?[]const i130 = if (named and !catching) labels.closedTags() else null;
    const value_operand = scalar or closed_tags != null or (named and labels.openTags() != null);
    const by_value = mode == .dispatch or (value_operand and mode != .inline_loop);
    const specialize = value_operand and (mode != .dispatch or closed_tags != null);
    // Explicit items are finite even when an open enum's unnamed values
    // prevent enumerating `else`. Only `_` takes those values out of `else`.
    const inline_else = specialize and (scalar or closed_tags != null or open_tags != null) and block.else_case != null and block.else_case.?.is_inline;
    // Record bindings keep the strict label checks of .returns, even
    // when their handler contributes a value instead of returning.
    const recovery = tag == .switch_block_err_union and (mode == .catch_return or mode == .catch_label or mode == .catch_loop);
    const errors = named and !value_operand and mode != .dispatch;
    const residual = if (block.else_case) |fallback| errors and fallback.capture == .by_val and labels.count() != null else false;
    const other: ?Arm = if (block.else_case) |fallback| blk: {
        if (fallback.capture == .by_ref and !by_ref) return error.UnsupportedExpression;
        // An open set cannot list its fallback's errors. Sema binds the
        // original failure there instead of a narrower capture.
        const open_catch = tag == .switch_block_err_union and mode == .error_statement;
        if (fallback.capture == .by_val and !residual and !by_value and !recovery and !open_catch) return error.UnsupportedExpression;
        if (fallback.is_inline and !residual and !recovery and !inline_else) return error.UnsupportedExpression;
        if (fallback.has_tag_capture) return error.UnsupportedExpression;
        captured = fallback.capture != .none;
        if (residual) break :blk try reader.pendingArm(fallback.body, .@"else", true);
        if (!named and mode == .expression) if (errorFallback(zir, block)) |ret| break :blk .init(fallback.body, ret.toRef(), .@"else");
        if (mode == .loop_statement) if (directExit(zir, fallback.body, .@"break")) |exit| {
            const br = zir.instructions.items(.data)[@backingInt(exit)].@"break";
            if (zir.extraData(Inst.Break, br.payload_index).data.block_inst != i)
                break :blk .init(fallback.body, exit.toRef(), .@"else");
        };
        var arm = try reader.pendingArm(fallback.body, .@"else", false);
        if (by_ref) arm.storage_capture = fallback.capture;
        break :blk arm;
    } else null;
    // An explicit unnamed tag occupies a slot without covering a named tag.
    const capacity = if (open_tags) |tags| @min(max_items, count + tags.len) else if (named and residual) @max(count, labels.count().?) else count;
    if (capacity > max_items) return error.ExpressionTooDeep;
    const case_count = if (errors or (open_tags != null and inline_else)) capacity else if (open_tags != null) count else block.prong_infos.len;
    const storage = try arena.alloc(Case, case_count);
    const ranges = try arena.alloc(Range, capacity);
    var n_cases: usize = 0;
    var used: usize = 0;
    var under: ?Arm = null;
    var omitted: std.array_hash_map.String(usize) = .empty;
    var ordinal: usize = 0;
    var it = block.iterateCases();
    while (it.next()) |c| {
        const info = c.prong_info;
        const capture = errors and info.capture == .by_val;
        if (info.capture == .by_ref and !by_ref) return error.UnsupportedExpression;
        if (info.capture == .by_val and !capture and !by_value) return error.UnsupportedExpression;
        if (info.has_tag_capture or (info.is_inline and !capture and !recovery and !specialize)) return error.UnsupportedExpression;
        captured = captured or info.capture != .none;
        const raw = reader.take(info.body_len);
        var items = ranges[used..][0 .. c.item_infos.len + c.range_infos.len];
        var has_under = false;
        defer ordinal += c.item_infos.len + c.range_infos.len - @intFromBool(has_under);
        var skipped: usize = 0;
        // The payload follows the arm with all singletons, then endpoint pairs.
        for (c.item_infos, 0..) |item, n| {
            errdefer coverage.unresolved = .{ .item = ordinal + n - @intFromBool(has_under) };
            const value = if (named) switch (item.unwrap()) {
                .error_value => |name| blk: {
                    const key = zir.nullTerminatedString(name);
                    // Only an explicit `comptime unreachable` permits a label
                    // outside the set. It still participates in duplicate checks.
                    if (info.is_comptime_unreach and labels.excludesError(key)) {
                        const slot = try omitted.getOrPut(arena, key);
                        if (slot.found_existing) {
                            coverage.duplicate = .{ .previous = slot.value_ptr.*, .current = ordinal + n, .error_name = key };
                            return error.DuplicateSwitchValue;
                        }
                        slot.value_ptr.* = ordinal + n;
                        skipped += 1;
                        continue;
                    }
                    break :blk try labels.errorValue(key);
                },
                .enum_literal => |name| try labels.member(zir.nullTerminatedString(name), ordinal + n - @intFromBool(has_under)),
                .body_len => |len| blk: {
                    const body = reader.take(len);
                    break :blk try labels.qualified(try reader.itemRef(body, if (catching) .name else .enumeration));
                },
                .under => {
                    if (has_under or under != null) return error.DuplicateSwitchValue;
                    has_under = true;
                    items.len -= 1;
                    continue;
                },
            } else if (record) blk: {
                break :blk try labels.packedLabel(try reader.packedRef(item));
            } else if (boolean or address) blk: {
                const ref = try reader.itemRef(reader.take(item.bodyLen() orelse return error.UnsupportedExpression), .name);
                if (address) break :blk try labels.qualified(ref);
                break :blk switch (ref) {
                    .bool_true => @as(i128, 1),
                    .bool_false => @as(i128, 0),
                    else => try labels.qualified(ref),
                };
            } else try reader.integer(item, labels);
            items[n - @intFromBool(has_under) - skipped] = .{ .first = value, .last = value };
        }
        items.len -= skipped;
        if (skipped != 0 and items.len == 0) continue;
        const arm = try reader.pendingArm(raw, c.index, capture);
        if (has_under) under = arm;
        const singles = items.len - c.range_infos.len;
        for (c.range_infos, items[singles..], used + singles..) |pair, *range, index| {
            var end = false;
            errdefer coverage.unresolved = .{ .item = index, .end = end };
            range.first = try reader.integer(pair[0], labels);
            end = true;
            range.last = try reader.integer(pair[1], labels);
        }
        used += items.len;
        if (has_under) continue;
        if (named and capture) {
            n_cases += try reader.errorCases(arena, storage[n_cases..], arm, labels.errorNames(), items, info.is_inline);
        } else if (open_tags != null and info.is_inline) {
            n_cases += specializeItems(storage[n_cases..], items, arm);
        } else {
            storage[n_cases] = .{ .ranges = items, .arm = arm };
            if (by_ref) storage[n_cases].arm.storage_capture = info.capture;
            if (value_operand and info.capture == .by_val and c.item_infos.len == 1 and c.range_infos.len == 0)
                storage[n_cases].arm.capture_item = &items[0];
            n_cases += 1;
        }
    }
    const bits = if (scalar) try labels.validate(ranges[0..used]) else null;
    const covered = checkCoverage(ranges[0..used], bits, coverage) catch |err| {
        if (!named and !scalar) return error.UnsupportedExpression;
        if (named and omitted.count() != 0) if (coverage.duplicate) |*pair| {
            pair.error_name = labels.errorNames()[@intCast(ranges[pair.current].first - 1)];
            for (omitted.values()) |pos| {
                if (pair.previous >= pos) pair.previous += 1;
                if (pair.current >= pos) pair.current += 1;
            }
        };
        return err;
    };
    // Without `_`, an open enum uses the ordinary fallback for unnamed tags.
    if (!named or (value_operand and open_tags == null)) {
        const complete = if (closed_tags) |values| used == values.len else covered;
        if (complete != (other == null)) {
            if (!named and !scalar) return error.UnsupportedExpression;
            if (named and !complete) if (labels.openTags()) |tags| {
                for (tags) |tag_value| {
                    if (!coverage.contains(tag_value)) break;
                } else coverage.missing_default = true;
            };
            return if (complete) error.UnreachableElse else error.MissingSwitchCase;
        }
        if (reader.invalid_body) return error.UnsupportedBody;
        if (complete and used == 0) return error.UnsupportedExpression;
        const missing = if (inline_else) try complement(arena, ranges[0..used], max_items - used, closed_tags, bits, if (scalar and bits != null) labels.minimum() else 0) else &.{};
        const cases = try expandInline(arena, storage, block.prong_infos, max_items - used - missing.len, missing, other);
        const fallback = if (inline_else) null else other;
        const explicit = cases.len - @intFromBool(fallback == null);
        return .{
            .operand = block.main_operand,
            .cases = cases[0..explicit],
            .fallback = fallback orelse cases[explicit].arm,
            .ranges = ranges[0..used],
            .capture = if (captured and (mode != .dispatch or closed_tags != null)) .{ .ref = (block.payload_capture_placeholder.unwrap() orelse i).toRef(), .boolean = boolean } else null,
        };
    }
    // `_` also owns any names grouped with it. They count for duplicate
    // checking but need no comparison. Only unlisted names go to `else`.
    if (open_tags) |tags| {
        const start = used;
        for (tags) |value| {
            for (ranges[0..start]) |item| {
                if (item.first == value) break;
            } else {
                const fallback = other orelse return error.MissingSwitchCase;
                if (used == capacity) return error.ExpressionTooDeep;
                const n = std.math.cast(i128, value) orelse return error.UnsupportedExpression;
                ranges[used] = .{ .first = n, .last = n };
                if (inline_else) {
                    storage[n_cases] = .{ .ranges = ranges[used..][0..1], .arm = fallback };
                    storage[n_cases].arm.capture_item = &ranges[used];
                    n_cases += 1;
                }
                used += 1;
            }
        }
        if (other) |fallback| {
            if (used == start) return error.UnreachableElse;
            if (!inline_else) {
                storage[n_cases] = .{ .ranges = ranges[start..used], .arm = fallback };
                n_cases += 1;
            }
        }
        if (reader.invalid_body) return error.UnsupportedBody;
        return .{
            .operand = block.main_operand,
            .cases = storage[0..n_cases],
            .fallback = under.?,
            .ranges = ranges[0..used],
            .capture = if (captured and mode != .dispatch) .{ .ref = (block.payload_capture_placeholder.unwrap() orelse i).toRef(), .boolean = false } else null,
        };
    }
    if (named) {
        if (used == labels.count()) {
            // Zig permits a simple noreturn else on an exhausted error set.
            if (other != null and !(catching and block.else_case.?.is_simple_noreturn)) return error.UnreachableElse;
        } else if (other == null) {
            coverage.missing_default = labels.count() == null;
            return error.MissingSwitchCase;
        } else if (residual) {
            // Codes start at one and are private to the expanded call.
            // Return names, never these codes, to the enclosing catch.
            var seen: std.bit_set.Static(256) = .empty;
            for (ranges[0..used]) |range| seen.set(@intCast(range.first));
            const start = used;
            for (1..labels.errorNames().len + 1) |code| {
                if (seen.isSet(code)) continue;
                ranges[used] = .{ .first = code, .last = code };
                used += 1;
            }
            n_cases += try reader.errorCases(arena, storage[n_cases..], other.?, labels.errorNames(), ranges[start..used], block.else_case.?.is_inline);
        }
        if (reader.invalid_body) return error.UnsupportedBody;
        // Only after proving coverage can the last arm serve as the default.
        if (used == labels.count()) {
            if (n_cases == 0) return error.UnsupportedExpression;
            const last = n_cases - 1;
            return .{ .operand = block.main_operand, .cases = storage[0..last], .fallback = storage[last].arm, .ranges = ranges[0..used] };
        }
    }
    return .{ .operand = block.main_operand, .cases = storage[0..n_cases], .fallback = other.?, .ranges = ranges[0..used] };
}

/// Check the cardinality before walking the complement. Jump over entire
/// covered intervals, even if one spans almost the whole u64 domain.
fn complement(arena: Allocator, ranges: []const Range, remaining: usize, tags: ?[]const i130, bits: ?u7, minimum: i128) ![]const Range {
    var count: i130 = if (tags) |values| values.len else @as(i130, 1) << (bits orelse return error.UnsupportedExpression);
    for (ranges) |range| count -= @as(i130, range.last) - range.first + 1;
    if (count > remaining) return error.ExpressionTooDeep;
    const missing = try arena.alloc(Range, @intCast(count));
    var cursor: i130 = minimum;
    for (missing) |*item| {
        while (true) {
            const value = if (tags) |values| values[@intCast(cursor)] else cursor;
            cursor += 1;
            for (ranges) |range| {
                if (value < range.first or value > range.last) continue;
                if (tags == null) cursor = @as(i130, range.last) + 1;
                break;
            } else {
                const n = std.math.cast(i128, value) orelse return error.UnsupportedExpression;
                item.* = .{ .first = n, .last = n };
                break;
            }
        }
    }
    return missing;
}

/// An inline item supplies its own constant, even when the operand is
/// runtime. Charge each extra comparison before allocating or iterating.
fn expandInline(arena: Allocator, cases: []const Case, infos: []const Inst.SwitchBlock.ProngInfo, remaining: usize, missing: []const Range, other: ?Arm) ![]const Case {
    var extra: usize = 0;
    var singles: usize = 0;
    for (cases, infos) |case, info| {
        if (!info.is_inline) continue;
        for (case.ranges) |range| {
            const span = @as(i129, range.last) - range.first;
            if (span > remaining - extra) return error.ExpressionTooDeep;
            extra += @intCast(span);
            singles += 1 + @as(usize, @intCast(span));
        }
    }
    if (singles == 0 and missing.len == 0) return cases;
    const items = try arena.alloc(Range, singles);
    const result = try arena.alloc(Case, cases.len + singles + missing.len);
    var used: usize = 0;
    var n: usize = 0;
    for (cases, infos) |case, info| {
        if (!info.is_inline) {
            result[n] = case;
            n += 1;
            continue;
        }
        for (case.ranges) |range| {
            var value = range.first;
            while (true) : (value += 1) {
                items[used] = .{ .first = value, .last = value };
                result[n] = .{ .ranges = items[used..][0..1], .arm = case.arm };
                if (info.capture != .none) result[n].arm.capture_item = &items[used];
                n += 1;
                used += 1;
                if (value == range.last) break;
            }
        }
    }
    if (missing.len != 0) n += specializeItems(result[n..], missing, other.?);
    return result[0..n];
}

fn specializeItems(out: []Case, items: []const Range, arm: Arm) usize {
    for (items, 0..) |*item, index| {
        out[index] = .{ .ranges = items[index..][0..1], .arm = arm };
        out[index].arm.capture_item = item;
    }
    return items.len;
}

// Keep wide endpoints as ZIR references: even one unsigned endpoint can
// exceed Range's signed carrier. Sema checks them in the operand's domain.
pub const WideCase = struct {
    pub const Bounds = struct { first: Inst.Ref, last: Inst.Ref };
    ranges: []const Bounds,
    arm: Arm,
};

pub fn wideDispatch(arena: Allocator, zir: Zir, i: Inst.Index, limit: usize, mode: Mode, record: bool) ![]WideCase {
    const block = zir.getSwitchBlock(i);
    if (block.has_continue != (mode == .dispatch) or block.has_under) return error.UnsupportedExpression;
    if (record and block.anyRanges()) return error.TypeMismatch;
    const other = block.else_case orelse return error.UnsupportedExpression;
    if (other.is_inline or other.has_tag_capture or other.capture == .by_ref) return error.UnsupportedExpression;
    if (block.totalItemsLen() > limit) return error.ExpressionTooDeep;
    var reader: Reader = .{ .zir = zir, .target = i, .offset = block.end, .mode = mode };
    const cases = try arena.alloc(WideCase, block.prong_infos.len + 1);
    var it = block.iterateCases();
    for (cases[0 .. cases.len - 1]) |*case| {
        const c = it.next().?;
        const info = c.prong_info;
        if (info.is_inline or info.has_tag_capture or info.capture == .by_ref) return error.UnsupportedExpression;
        const body = reader.take(info.body_len);
        const ranges = try arena.alloc(WideCase.Bounds, c.item_infos.len + c.range_infos.len);
        for (c.item_infos, ranges[0..c.item_infos.len]) |item, *range| {
            const ref = if (record) try reader.packedRef(item) else try reader.wideRef(item);
            range.* = .{ .first = ref, .last = ref };
        }
        for (c.range_infos, ranges[c.item_infos.len..]) |pair, *range| {
            range.first = try reader.wideRef(pair[0]);
            range.last = try reader.wideRef(pair[1]);
        }
        case.* = .{ .ranges = ranges, .arm = try reader.arm(body, c.index, false) };
    }
    cases[cases.len - 1] = .{ .ranges = &.{}, .arm = try reader.arm(other.body, .@"else", false) };
    return cases;
}

pub fn capturePrefix(zir: Zir, raw: []const Inst.Index, capture: Inst.Ref) usize {
    // A field access can take the capture's address before its debug binding.
    const first = zir.instructions.get(@backingInt(raw[0]));
    const offset: usize = @intFromBool(first.tag == .ref and first.data.un_tok.operand == capture and raw.len > 1);
    const binding = zir.instructions.get(@backingInt(raw[offset]));
    return if (binding.tag == .dbg_var_val and binding.data.str_op.operand == capture) offset + 1 else 0;
}

const Reader = struct {
    zir: Zir,
    target: Inst.Index,
    offset: usize,
    mode: Mode = .expression,
    invalid_body: bool = false,

    // Zig checks the label partition before demanding statement bodies.
    // Keep walking the interleaved ZIR, but never dispatch an invalid arm.
    fn pendingArm(r: *Reader, raw: []const Inst.Index, index: Zir.UnwrappedSwitchBlock.Case.Index, forwarding: bool) !Arm {
        return r.arm(raw, index, forwarding) catch |err| switch (err) {
            error.UnsupportedBody => {
                r.invalid_body = true;
                return .init(raw, .void_value, index);
            },
            else => return err,
        };
    }

    fn take(r: *Reader, len: u32) []const Inst.Index {
        const body = r.zir.bodySlice(r.offset, len);
        r.offset += len;
        return body;
    }

    fn terminalExit(r: Reader, end: Inst) bool {
        switch (end.tag) {
            .ret_node, .ret_load, .ret_err_value, .@"unreachable", .panic => return true,
            .@"break" => {
                const br = end.data.@"break";
                const dest = r.zir.extraData(Inst.Break, br.payload_index).data.block_inst;
                return switch (r.mode) {
                    .catch_label => |label| dest == label,
                    .catch_loop => |loop| loop.contains(dest),
                    .catch_record => |loop| if (loop) |l| l.accepts(dest, br.operand) else false,
                    else => false,
                };
            },
            else => return false,
        }
    }

    fn breaksToTarget(r: Reader, body: []const Inst.Index) bool {
        return r.exitsWith(body, null);
    }

    // A break past the switch supplies its operand to that destination. Only
    // in `break :out switch (...)` does it join the switch's own peers.
    fn transfers(r: Reader, body: []const Inst.Index) bool {
        if (r.breaksToTarget(body)) return false;
        const br = r.zir.instructions.items(.data)[@backingInt(body[body.len - 1])].@"break";
        return br.operand == .void_value or r.mode != .break_operand or
            r.zir.extraData(Inst.Break, br.payload_index).data.block_inst != r.mode.break_operand;
    }

    fn exitsWith(r: Reader, body: []const Inst.Index, operand: ?Inst.Ref) bool {
        const exit = armEnd(r.zir, r.target, body);
        if (exit != .live) return false;
        const wanted = operand orelse return true;
        if (exit.live == wanted) return true;
        // A result type wraps each arm's null in its own coercion.
        const i = exit.live.toIndex() orelse return false;
        if (wanted != .null_value or r.zir.instructions.items(.tag)[@backingInt(i)] != .as_node) return false;
        return r.zir.extraData(Inst.As, r.zir.instructions.items(.data)[@backingInt(i)].pl_node.payload_index).data.operand == wanted;
    }

    fn result(r: Reader, body: []const Inst.Index, tag: Inst.Tag) !Inst.Ref {
        if (body.len == 0) return error.UnsupportedExpression;
        const end = r.zir.instructions.get(@backingInt(body[body.len - 1]));
        if (end.tag != tag) return error.UnsupportedExpression;
        const br = end.data.@"break";
        const dest = r.zir.extraData(Inst.Break, br.payload_index).data.block_inst;
        // In `break :out switch (...)` either destination supplies the
        // same value. Label expressions still break_inline to the switch.
        if (dest != r.target and !(tag == .@"break" and r.mode == .break_operand and dest == r.mode.break_operand)) return error.UnsupportedExpression;
        return br.operand;
    }

    // Direct returns forward one name per edge. Lower a statement body once,
    // with a capture covering exactly the errors that reach it.
    fn errorCases(r: Reader, arena: Allocator, out: []Case, a: Arm, names: []const []const u8, codes: []const Range, is_inline: bool) !usize {
        const ref = (r.zir.getSwitchBlock(r.target).payload_capture_placeholder.unwrap() orelse r.target).toRef();
        const forwards = r.forward(a.body, ref);
        const count = if (forwards or is_inline) codes.len else 1;
        for (out[0..count], 0..) |*case, n| {
            const items = if (count == 1) codes else codes[n..][0..1];
            case.* = .{ .ranges = items, .arm = a };
            if (forwards) {
                case.arm.forwarded_error = names[@intCast(items[0].first - 1)];
            } else {
                const capture = try arena.create(Arm.ErrorCapture);
                capture.* = .{ .ref = ref, .names = names, .codes = items };
                case.arm.error_capture = capture;
            }
        }
        return count;
    }

    fn forward(r: Reader, body: []const Inst.Index, capture: Inst.Ref) bool {
        const end = r.zir.instructions.get(@backingInt(body[body.len - 1]));
        if (end.tag != .ret_node or end.data.un_node.operand != capture) return false;
        // Even `return e` needs statement lowering when the prong registers
        // a cleanup. AstGen emits its body on the return edge.
        for (body[0 .. body.len - 1]) |i| switch (r.zir.instructions.items(.tag)[@backingInt(i)]) {
            .save_err_ret_index, .restore_err_ret_index_unconditional, .restore_err_ret_index_fn_entry, .dbg_stmt, .dbg_var_val => {},
            else => return false,
        };
        return true;
    }

    fn statementArm(r: Reader, body: []const Inst.Index, index: Zir.UnwrappedSwitchBlock.Case.Index) !Arm {
        const operand = try r.result(body, .@"break");
        if (operand == .undef and body.len == 1 and r.mode == .returns and r.zir.instructions.items(.tag)[@backingInt(r.target)] == .switch_block)
            return .init(body, operand, index);
        // Bare control flow supplies the break operand. selectedStatements
        // lowers the producer and checks that its live paths yield void.
        if (operand != .void_value) {
            const i = operand.toIndex() orelse return error.UnsupportedBody;
            const tags = r.zir.instructions.items(.tag);
            const tag = tags[@backingInt(r.target)];
            // AstGen emits a break even for a noreturn call. Keep the
            // operand so Sema can require termination on the error edge.
            if (r.mode == .returns and tag == .switch_block_err_union and (tags[@backingInt(i)] == .call or tags[@backingInt(i)] == .field_call)) {
                var terminal: Arm = .init(body, operand, index);
                terminal.terminal_statements = true;
                return terminal;
            }
            if (r.mode != .statement and r.mode != .error_statement and !(r.mode == .returns and (tag == .switch_block or tag == .switch_block_ref))) return error.UnsupportedBody;
            switch (tags[@backingInt(i)]) {
                .as_node => {
                    // A returned catch coerces the empty arm to the enclosing result.
                    const cast = r.zir.extraData(Inst.As, r.zir.instructions.items(.data)[@backingInt(i)].pl_node.payload_index).data;
                    if (r.mode != .error_statement or cast.operand != .void_value or tags[@backingInt(cast.dest_type.toIndex() orelse return error.UnsupportedBody)] != .ret_type) return error.UnsupportedBody;
                },
                .block, .block_comptime, .switch_block, .switch_block_err_union, .loop, .@"try", .call, .field_call, .builtin_call => {},
                else => return error.UnsupportedBody,
            }
        }
        return .init(body, .void_value, index);
    }

    // The type of a nested literal comes from the outer literal's field or element.
    fn withinType(r: Reader, initial: Inst.Ref, outer: Inst.Ref) bool {
        var ty = initial;
        while (ty != outer) {
            const inst = r.zir.instructions.get(@backingInt(ty.toIndexAllowNone() orelse return false));
            ty = switch (inst.tag) {
                .struct_init_field_type => r.zir.extraData(Inst.FieldType, inst.data.pl_node.payload_index).data.container_type,
                .array_init_elem_type => inst.data.bin.lhs,
                else => return false,
            };
        }
        return true;
    }

    fn arrayResult(r: Reader, initial: Inst.Ref, users: []const Inst.Index, array: Inst.Ref) bool {
        var ref = initial;
        for (users) |user| {
            if (ref == array) return true;
            const inst = r.zir.instructions.get(@backingInt(user));
            if (inst.tag != .array_cat) continue;
            const bin = r.zir.extraData(Inst.Bin, inst.data.pl_node.payload_index).data;
            if (bin.lhs == ref or bin.rhs == ref) ref = user.toRef();
        }
        return ref == array;
    }

    // Sema evaluates only the result. A computed field can feed a later
    // projection either as the container or as its runtime index.
    fn projectionResult(r: Reader, initial: Inst.Ref, users: []const Inst.Index, source: Inst.Ref) bool {
        var ref = initial;
        for (users) |user| {
            const inst = r.zir.instructions.get(@backingInt(user));
            switch (inst.tag) {
                .field_ptr, .field_ptr_load => if (r.zir.extraData(Inst.Field, inst.data.pl_node.payload_index).data.lhs != ref) continue,
                .elem_ptr_node, .elem_ptr_load => {
                    const bin = r.zir.extraData(Inst.Bin, inst.data.pl_node.payload_index).data;
                    if (bin.lhs != ref and bin.rhs != ref) continue;
                },
                else => continue,
            }
            ref = user.toRef();
            if (ref == source) return true;
        }
        return false;
    }

    fn vectorOperand(r: Reader, ref: Inst.Ref) !void {
        const i = ref.toIndex() orelse return;
        const inst = r.zir.instructions.get(@backingInt(i));
        if (inst.tag != .block_comptime) return;
        const block = r.zir.extraData(Inst.BlockComptime, inst.data.pl_node.payload_index);
        const body = r.zir.bodySlice(block.end, block.data.body_len);
        var nested = r;
        nested.target = i;
        // Sema follows only the result ref, not statements in the operand.
        const result_ref = try nested.result(body, .break_inline);
        if (body.len == 2 and result_ref == body[0].toRef()) switch (r.zir.instructions.items(.tag)[@backingInt(body[0])]) {
            .int, .int_type => return,
            else => {},
        };
        _ = try nested.itemRef(body, .name);
    }

    fn suppliesResult(r: Reader, i: Inst.Index, next: Inst.Index, value: Inst.Ref) bool {
        if (value == i.toRef()) return true;
        if (value != next.toRef()) return false;
        const cast = r.zir.instructions.get(@backingInt(next));
        return cast.tag == .as_node and r.zir.extraData(Inst.As, cast.data.pl_node.payload_index).data.operand == i.toRef();
    }

    fn endsInExit(r: Reader, body: []const Inst.Index) bool {
        if (body.len < 2) return false;
        const end = r.zir.instructions.get(@backingInt(body[body.len - 1]));
        if (end.tag != .@"break" or end.data.@"break".operand != .void_value or
            r.zir.extraData(Inst.Break, end.data.@"break".payload_index).data.block_inst != r.target) return false;
        var last = body.len - 2;
        while (last != 0 and r.zir.instructions.items(.tag)[@backingInt(body[last])] != .switch_block) last -= 1;
        const inner = body[last];
        if (r.zir.instructions.items(.tag)[@backingInt(inner)] != .switch_block) return false;
        return exitArm(r.zir, r.zir.getSwitchBlock(inner), r.target) != null;
    }

    fn feedsResult(r: Reader, initial: Inst.Ref, users: []const Inst.Index, value: Inst.Ref) bool {
        var ref = initial;
        for (users) |user| {
            if (ref == value) return true;
            const inst = r.zir.instructions.get(@backingInt(user));
            switch (inst.tag) {
                .ref => if (inst.data.un_tok.operand == ref) {
                    ref = user.toRef();
                },
                .field_ptr, .field_ptr_load => if (r.zir.extraData(Inst.Field, inst.data.pl_node.payload_index).data.lhs == ref) {
                    ref = user.toRef();
                },
                .field_call => if (r.zir.extraData(Inst.FieldCall, inst.data.pl_node.payload_index).data.obj_ptr == ref) {
                    ref = user.toRef();
                },
                .bool_br_and, .bool_br_or => if (r.zir.extraData(Inst.BoolBr, inst.data.pl_node.payload_index).data.lhs == ref) {
                    ref = user.toRef();
                },
                .has_decl, .has_field => {
                    const bin = r.zir.extraData(Inst.Bin, inst.data.pl_node.payload_index).data;
                    if (bin.lhs == ref or bin.rhs == ref) ref = user.toRef();
                },
                .@"try", .try_ptr => if (r.zir.extraData(Inst.Try, inst.data.pl_node.payload_index).data.operand == ref) {
                    ref = user.toRef();
                },
                .call => if (r.zir.extraData(Inst.Call, inst.data.pl_node.payload_index).data.callee == ref) {
                    ref = user.toRef();
                },
                .builtin_call => {
                    const call = r.zir.extraData(Inst.BuiltinCall, inst.data.pl_node.payload_index).data;
                    if (call.callee == ref or call.args == ref) ref = user.toRef();
                },
                .extended => if (inst.data.extended.opcode == .select) {
                    const select = r.zir.extraData(Inst.Select, inst.data.extended.operand).data;
                    if (select.elem_type == ref or select.a == ref or select.b == ref or select.pred == ref) ref = user.toRef();
                },
                .as_node => {
                    const cast = r.zir.extraData(Inst.As, inst.data.pl_node.payload_index).data;
                    if (cast.operand == ref or cast.dest_type == ref) ref = user.toRef();
                },
                .array_init, .array_init_ref, .array_init_anon => {
                    const init = r.zir.extraData(Inst.MultiOp, inst.data.pl_node.payload_index);
                    const operands = r.zir.refSlice(init.end, init.data.operands_len);
                    if (std.mem.findScalar(Inst.Ref, operands, ref) != null) ref = user.toRef();
                },
                .slice_start => {
                    const slice = r.zir.extraData(Inst.SliceStart, inst.data.pl_node.payload_index).data;
                    if (slice.lhs == ref or slice.start == ref) ref = user.toRef();
                },
                .struct_init, .struct_init_ref => {
                    const init = r.zir.extraData(Inst.StructInit, inst.data.pl_node.payload_index);
                    var pos = init.end;
                    for (0..init.data.fields_len) |_| {
                        const field = r.zir.extraData(Inst.StructInit.Item, pos);
                        if (field.data.init == ref) {
                            ref = user.toRef();
                            break;
                        }
                        pos = field.end;
                    }
                },
                .ptr_type => if (r.zir.extraData(Inst.PtrType, inst.data.ptr_type.payload_index).data.elem_type == ref) {
                    ref = user.toRef();
                },
                .optional_type,
                .struct_init_empty,
                .bit_not,
                .bool_not,
                .negate,
                .negate_wrap,
                .deref,
                .load,
                .is_non_null,
                .is_non_null_ptr,
                .is_non_err,
                .is_non_err_ptr,
                .optional_payload_safe,
                .optional_payload_safe_ptr,
                .int_from_enum,
                .backing_int,
                .int_from_bool,
                => if (inst.data.un_node.operand == ref) {
                    ref = user.toRef();
                },
                .array_type,
                .array_cat,
                .coerce_ptr_elem_ty,
                .error_union_type,
                .cmp_eq,
                .cmp_neq,
                .cmp_lt,
                .cmp_lte,
                .cmp_gt,
                .cmp_gte,
                .elem_ptr_node,
                .elem_ptr_load,
                .int_cast,
                .bitcast,
                .truncate,
                .float_from_int,
                .from_backing_int,
                .shl,
                .shr,
                .bit_and,
                .bit_or,
                .xor,
                .splat,
                .min,
                .max,
                .add,
                .sub,
                .mul,
                .addwrap,
                .subwrap,
                .mulwrap,
                .add_sat,
                .sub_sat,
                .mul_sat,
                .div,
                .div_exact,
                .div_ceil,
                .div_floor,
                .div_trunc,
                .mod_rem,
                .mod,
                .rem,
                => {
                    const bin = r.zir.extraData(Inst.Bin, inst.data.pl_node.payload_index).data;
                    if (bin.lhs == ref or bin.rhs == ref) ref = user.toRef();
                },
                else => {},
            }
        }
        return ref == value;
    }

    fn statementCall(r: Reader, i: Inst.Index) bool {
        const inst = r.zir.instructions.get(@backingInt(i));
        return switch (inst.tag) {
            .call => r.zir.extraData(Inst.Call, inst.data.pl_node.payload_index).data.flags.ensure_result_used,
            .field_call => r.zir.extraData(Inst.FieldCall, inst.data.pl_node.payload_index).data.flags.ensure_result_used,
            else => false,
        };
    }

    fn arm(r: Reader, raw: []const Inst.Index, index: Zir.UnwrappedSwitchBlock.Case.Index, forwarding: bool) !Arm {
        // Only the selected body determines whether execution continues.
        // Sema lowers it in full after every label has been checked.
        if (raw.len == 0) return error.UnsupportedExpression;
        const first = r.zir.instructions.get(@backingInt(raw[0]));
        const capture = (r.zir.getSwitchBlock(r.target).payload_capture_placeholder.unwrap() orelse r.target).toRef();
        const skip = capturePrefix(r.zir, raw, capture);
        if (raw.len == skip) return error.UnsupportedBody;
        if (r.mode == .known_statement or r.mode == .dispatch) return .init(raw[skip..], .void_value, index);
        // AstGen saves the error trace at entry to each catch switch prong.
        var body = if (first.tag == .save_err_ret_index) raw[1..] else raw[skip..];
        var reader = r;
        // Cleanup before a transfer runs on this edge alone, so the arm
        // supplies no value. A bare transfer keeps its own direct path.
        const evaluates = r.mode == .expression or r.mode == .initializer or r.mode == .return_expression or r.mode == .break_operand;
        if (evaluates and !forwarding and directExit(r.zir, raw, .@"break") == null) {
            const exit = raw[raw.len - 1];
            const end = r.zir.instructions.get(@backingInt(exit));
            const returns = r.mode == .break_operand and (end.tag == .ret_node or end.tag == .ret_err_value);
            if (returns or (end.tag == .@"break" and r.transfers(raw))) {
                var terminal: Arm = .init(body, exit.toRef(), index);
                terminal.terminal_statements = true;
                return terminal;
            }
        }
        if (r.mode == .inferred) {
            const exit = raw[raw.len - 1];
            const end = r.zir.instructions.get(@backingInt(exit));
            // A loop transfer has no peer value. Sema checks the target
            // and executes the entire prong, including preceding stores.
            if (end.tag == .switch_continue or (end.tag == .@"break" and !r.breaksToTarget(raw))) {
                var terminal: Arm = .init(body, exit.toRef(), index);
                terminal.terminal_statements = true;
                return terminal;
            }
            if (end.tag == .@"break") {
                const ref = end.data.@"break".operand;
                if (ref == .void_value) return .init(raw[skip..], ref, index);
                // A break to the switch label has no enclosing block instruction.
                // Sema must execute the entire prong before reading its value.
                for (body) |step| switch (r.zir.instructions.items(.tag)[@backingInt(step)]) {
                    .dbg_var_val, .dbg_var_ptr, .store_node, .ensure_result_used => |tag| {
                        // A for expression stores its own index before the loop.
                        if (tag == .store_node) if (ref.toIndex()) |i| if (r.zir.instructions.items(.tag)[@backingInt(i)] == .loop) continue;
                        var a: Arm = .init(body, ref, index);
                        a.value_block = r.target;
                        return a;
                    },
                    else => {},
                };
            }
            reader.mode = .expression;
        }
        // In `return switch`, a break supplies the enclosing return's value.
        // An explicit return owns its statements and cleanups instead.
        if (r.mode == .return_expression or r.mode == .return_void or r.mode == .inferred or r.mode == .initializer) {
            const last = r.zir.instructions.items(.tag)[@backingInt(raw[raw.len - 1])];
            reader.mode = if (last == .@"break") .expression else .returns;
        }
        const recovery = r.mode == .catch_return or r.mode == .catch_record or r.mode == .catch_label or r.mode == .catch_loop;
        const exits = reader.mode == .returns or recovery or reader.mode == .error_statement;
        const catching = r.zir.instructions.items(.tag)[@backingInt(r.target)] == .switch_block_err_union or r.mode == .error_statement or r.mode == .catch_label;
        if (forwarding and exits and r.forward(body, capture)) return .init(body, capture, index);
        // Only prong exits target the enclosing label. Label expressions
        // still break_inline to the switch itself.
        if (r.mode == .break_value) {
            reader.target = r.mode.break_value.target;
            if (r.mode.break_value.outer) |outer| {
                if (!reader.breaksToTarget(body)) reader.target = outer;
            }
        }
        // A labeled expression breaks to its own block, then to the switch.
        // Peel only that wrapper. Validate the entire inner body below.
        while ((reader.mode == .expression or reader.mode == .break_operand) and body.len >= 2) {
            const i = body[body.len - 2];
            const inst = r.zir.instructions.get(@backingInt(i));
            if (inst.tag != .block or try reader.result(body, .@"break") != i.toRef()) break;
            const block = r.zir.extraData(Inst.Block, inst.data.pl_node.payload_index);
            const nested = r.zir.bodySlice(block.end, block.data.body_len);
            if (nested.len == 0) break;
            const nested_end = r.zir.instructions.items(.tag)[@backingInt(nested[nested.len - 1])];
            // Every value leaves this scope through an earlier labeled break.
            if ((r.mode == .expression or r.mode == .inferred or r.mode == .return_expression) and (nested_end == .ret_node or nested_end == .ret_load))
                return .init(body, i.toRef(), index);
            if (nested_end != .@"break") break;
            for (body[0 .. body.len - 2]) |prefix| if (r.zir.instructions.items(.tag)[@backingInt(prefix)] != .dbg_stmt) return error.UnsupportedExpression;
            const outer = reader.target == r.target;
            reader.target = i;
            // A store must join on this prong's edge, even if a binding or
            // fallible break would otherwise keep the scope as an expression.
            var discard = false;
            if ((r.mode == .initializer or r.mode == .inferred) and outer) for (nested) |stmt| {
                const tag = r.zir.instructions.items(.tag)[@backingInt(stmt)];
                if (tag == .ensure_result_non_error or tag == .ensure_result_used) discard = true;
                if (tag != .store_node) continue;
                var a: Arm = .init(body, try reader.result(nested, .@"break"), index);
                a.value_block = i;
                return a;
            };
            // Lower the whole scope on the selected edge so that a binding's
            // initializer or a statement call runs before the break operand.
            if (r.mode == .expression or r.mode == .inferred or r.mode == .return_expression or r.mode == .return_void) {
                // A terminal switch or if can bypass the implicit void break.
                // AstGen may coerce that break to the function's return type.
                var value = try reader.result(nested, .@"break");
                if (value.toIndex()) |ref| {
                    const inst_value = r.zir.instructions.get(@backingInt(ref));
                    if (inst_value.tag == .as_node) value = r.zir.extraData(Inst.As, inst_value.data.pl_node.payload_index).data.operand;
                }
                for (nested) |child| {
                    const tag = r.zir.instructions.items(.tag)[@backingInt(child)];
                    const terminal = value == .void_value and tag == .switch_block;
                    // Only a block statement discards its own result.
                    const scope = tag == .block and child.toRef() != value and r.statementBlock(child);
                    if (scope or tag == .store_node or tag == .dbg_var_val or tag == .dbg_var_ptr or tag == .@"try" or tag == .ensure_result_used or terminal or r.statementCall(child)) return .init(body, i.toRef(), index);
                }
            }
            // A discarded call still runs before the break on this edge.
            if (discard) return .init(body, i.toRef(), index);
            body = nested;
        }
        if (!forwarding) if (directExit(r.zir, body, .@"unreachable")) |trap| return .init(body, trap.toRef(), index);
        if ((r.mode == .expression or r.mode == .inferred or r.mode == .initializer or r.mode == .break_operand) and body.len != 0) {
            const ret = body[body.len - 1];
            const tag = r.zir.instructions.items(.tag)[@backingInt(ret)];
            if (tag == .ret_node or tag == .ret_load or tag == .ret_err_value) {
                var arm_value: Arm = .init(body, ret.toRef(), index);
                arm_value.terminal_statements = true;
                return arm_value;
            }
            // Statements can precede a transfer to an enclosing loop. A bare
            // transfer has none to lower.
            if (tag == .@"break" and !reader.breaksToTarget(body) and r.transfers(body)) {
                var exit: Arm = .init(body, ret.toRef(), index);
                exit.terminal_statements = directExit(r.zir, body, .@"break") == null;
                return exit;
            }
        }
        // A break past the value label leaves the initializer. Keep its
        // destination for Sema to check against the live loop header.
        if (r.mode == .break_value) if (directBreak(r.zir, body)) |exit| {
            if (!reader.breaksToTarget(body)) return .init(body, exit.toRef(), index);
        };
        if (r.mode == .break_operand) if (directExit(r.zir, body, .@"break")) |exit| {
            const br = r.zir.instructions.items(.data)[@backingInt(exit)].@"break";
            if (br.operand == .void_value) return .init(body, exit.toRef(), index);
        };
        // Sema validates the target against the enclosing loop and visits
        // the entire arm, including any statements before an exit.
        if ((r.mode == .loop_statement or r.mode == .inline_loop) and body.len != 0)
            return .init(body, .void_value, index);
        // Statement lowering visits the whole body, including its stores.
        if (r.mode == .statement) return r.statementArm(body, index);
        if (!forwarding and body.len != 0) {
            const last = body[body.len - 1];
            if (r.zir.instructions.items(.tag)[@backingInt(last)] == .compile_error) return .init(body, last.toRef(), index);
        }
        const value = if (exits) blk: {
            if (body.len == 0) return error.UnsupportedBody;
            const end = r.zir.instructions.get(@backingInt(body[body.len - 1]));
            // AstGen splits a return with errdefer into two cleanup paths.
            // Sema validates both paths and lowers their shared operand once.
            const cleanup = end.tag == .condbr and body.len >= 2 and r.zir.instructions.items(.tag)[@backingInt(body[body.len - 2])] == .ret_is_non_err;
            const exits_arm = r.terminalExit(end);
            const conditional = forwarding and r.mode == .catch_label and end.tag == .@"break" and !exits_arm and
                if ((try r.result(body, .@"break")).toIndex()) |i| r.zir.instructions.items(.tag)[@backingInt(i)] == .block else false;
            if (exits_arm or conditional or cleanup or (catching and end.tag == .condbr)) {
                var terminal: Arm = .init(body, body[body.len - 1].toRef(), index);
                terminal.terminal_statements = true;
                return terminal;
            }
            // Sema checks transfers to an enclosing loop and runs its cleanups.
            if (r.mode == .error_statement and end.tag == .@"break" and
                r.zir.extraData(Inst.Break, end.data.@"break".payload_index).data.block_inst != r.target)
                return .init(body, .void_value, index);
            if (end.tag == .@"break" and recovery) break :blk try r.result(body, .@"break");
            if (end.tag == .@"break") return r.statementArm(body, index);
            return error.UnsupportedBody;
        } else try reader.result(body, .@"break");
        // A nested switch can initialize the enclosing return pointer in
        // each prong. Sema checks the destination and consumes the stores.
        if (value == .void_value and r.mode == .return_expression and body.len >= 2 and
            r.zir.instructions.items(.tag)[@backingInt(body[body.len - 2])] == .validate_ptr_struct_init)
            return .init(body, value, index);
        // An array reference can supply the result through a slice and a
        // destination coercion. Neither may hide an unrelated initializer.
        var source = value;
        var destination: Inst.Ref = .none;
        // An explicit @as can sit inside the implicit return coercion.
        while (source.toIndex()) |i| {
            const inst = r.zir.instructions.get(@backingInt(i));
            if (inst.tag != .as_node) break;
            const cast = r.zir.extraData(Inst.As, inst.data.pl_node.payload_index).data;
            source = cast.operand;
            if (source.toIndex()) |operand| switch (r.zir.instructions.items(.tag)[@backingInt(operand)]) {
                .decl_ref, .elem_ptr_node, .field_ptr, .alloc, .alloc_mut => destination = cast.dest_type,
                else => {},
            };
        }
        // Sema lowers the statements preceding the return coercion, including
        // effects which are not dependencies of the implicit void operand.
        if (r.mode == .return_void and source == .void_value and body.len > 2 and body[body.len - 2].toRef() == value)
            return .init(body, value, index);
        // AstGen appends a void break even when every branch exits. Only
        // a typed result adds a coercion. Sema proves no fallthrough.
        if (r.mode == .return_expression and source == .void_value and body.len > 2 and body[body.len - 2].toRef() == value) {
            var terminal: Arm = .init(body, value, index);
            terminal.terminal_statements = true;
            return terminal;
        }
        const suffix: usize = if (value == .void_value) 2 else 3;
        if ((r.mode == .catch_return or r.mode == .catch_loop) and source == .void_value and body.len > suffix) {
            const check = body[body.len - suffix - 1];
            const restore = r.zir.instructions.get(@backingInt(body[body.len - 2]));
            if (r.zir.instructions.items(.tag)[@backingInt(check)] == .ensure_result_used and
                (value == .void_value or body[body.len - 3].toRef() == value) and
                restore.tag == .extended and restore.data.extended.opcode == .restore_err_ret_index)
            {
                var terminal: Arm = .init(body[0 .. body.len - suffix], check.toRef(), index);
                terminal.terminal_statements = true;
                return terminal;
            }
        }
        if (value == .void_value) return error.UnsupportedExpression;
        var array = source;
        var array_type: Inst.Ref = .none;
        const union_init = if (source.toIndex()) |i| blk: {
            const inst = r.zir.instructions.get(@backingInt(i));
            if (inst.tag != .union_init) break :blk null;
            break :blk r.zir.extraData(Inst.UnionInit, inst.data.pl_node.payload_index).data;
        } else null;
        var coercion: Inst.Ref = .none;
        var record_type: Inst.Ref = .none;
        if (source.toIndex()) |i| {
            const inst = r.zir.instructions.get(@backingInt(i));
            if (inst.tag == .builtin_call) array = r.zir.extraData(Inst.BuiltinCall, inst.data.pl_node.payload_index).data.args;
            // `&.{}` carries the expected pointer type on the initializer itself.
            if (inst.tag == .struct_init_empty_ref_result) destination = inst.data.un_node.operand;
            // For &.{ .field = ... } AstGen puts the child type on each field.
            if (inst.tag == .struct_init_ref) {
                const init = r.zir.extraData(Inst.StructInit, inst.data.pl_node.payload_index);
                if (init.data.fields_len == 0) return error.UnsupportedExpression;
                const field_type = r.zir.extraData(Inst.StructInit.Item, init.end).data.field_type;
                const field = r.zir.instructions.get(@backingInt(field_type));
                if (field.tag != .struct_init_field_type) return error.UnsupportedExpression;
                record_type = r.zir.extraData(Inst.FieldType, field.data.pl_node.payload_index).data.container_type;
                const child = r.zir.instructions.get(@backingInt(record_type.toIndex() orelse return error.UnsupportedExpression));
                if (child.tag != .elem_type) return error.UnsupportedExpression;
                destination = child.data.un_node.operand;
            }
            if (inst.tag == .array_init_ref) {
                const init = r.zir.extraData(Inst.MultiOp, inst.data.pl_node.payload_index);
                array_type = @fromBackingInt(r.zir.extra[init.end]);
                if (array_type.toIndex()) |idx| {
                    const check = r.zir.instructions.get(@backingInt(idx));
                    if (check.tag == .validate_array_init_ref_ty) destination = r.zir.extraData(Inst.ArrayInitRefTy, check.data.pl_node.payload_index).data.ptr_ty;
                }
            }
            if (inst.tag == .slice_start) {
                array = r.zir.extraData(Inst.SliceStart, inst.data.pl_node.payload_index).data.lhs;
                if (array.toIndex()) |ptr| {
                    const lhs = r.zir.instructions.get(@backingInt(ptr));
                    if (lhs.tag == .ref) array = lhs.data.un_tok.operand;
                }
            }
            if (inst.tag == .elem_ptr_load) {
                const lhs = r.zir.extraData(Inst.Bin, inst.data.pl_node.payload_index).data.lhs;
                if (lhs.toIndex()) |ptr| if (r.zir.instructions.items(.tag)[@backingInt(ptr)] == .array_init_ref) {
                    array = lhs;
                };
            }
            if (inst.tag == .ref) if (inst.data.un_tok.operand.toIndex()) |cast| {
                const op = r.zir.instructions.get(@backingInt(cast));
                if (op.tag == .coerce_ptr_elem_ty) {
                    const bin = r.zir.extraData(Inst.Bin, op.data.pl_node.payload_index).data;
                    coercion = cast.toRef();
                    destination = bin.lhs;
                    array = bin.rhs;
                }
                // `&.name` takes the literal's type from the pointer's child.
                if (array.toIndex()) |name| if (r.zir.instructions.items(.tag)[@backingInt(name)] == .decl_literal) {
                    const data = r.zir.instructions.items(.data)[@backingInt(name)].pl_node;
                    record_type = r.zir.extraData(Inst.Field, data.payload_index).data.lhs;
                };
            };
        }
        var result_arm: Arm = .init(body, value, index);
        // The counter store belongs to a for expression. Sema decodes
        // the loop when it follows the arm result, including its inputs.
        var start: usize = 0;
        var end = body.len - 1;
        const tags = r.zir.instructions.items(.tag);
        if (body.len >= 5 and tags[@backingInt(body[1])] == .store_node and tags[@backingInt(body[end - 2])] == .for_len and
            body[end - 1].toRef() == value and switch (tags[@backingInt(body[0])]) {
            .alloc_comptime_mut => tags[@backingInt(body[end - 1])] == .block_inline,
            .alloc => tags[@backingInt(body[end - 1])] == .loop,
            else => false,
        }) {
            const data = r.zir.instructions.items(.data);
            const store = r.zir.extraData(Inst.Bin, data[@backingInt(body[1])].pl_node.payload_index).data;
            if (data[@backingInt(body[0])].un_node.operand != .usize_type or store.lhs != body[0].toRef() or store.rhs != .zero_usize) return error.UnsupportedExpression;
            start = 2;
            end -= 2;
        }
        // Sema follows the result ref. Never let it skip an independent
        // statement, a nested block or a store through a result pointer.
        for (body[start..end], start + 1..) |i, next| switch (tags[@backingInt(i)]) {
            .save_err_ret_index, .restore_err_ret_index_unconditional, .restore_err_ret_index_fn_entry => if (!exits) return error.UnsupportedExpression,
            .@"defer", .ret_is_non_err => if (!catching or !exits) return error.UnsupportedExpression,
            .call, .field_call => if (r.statementCall(i)) return error.UnsupportedExpression,
            .builtin_call => if (i.toRef() != source) return error.UnsupportedExpression,
            .tag_name => if (i.toRef() != source and !r.feedsResult(i.toRef(), body[next..], value)) return error.UnsupportedExpression,
            .bool_br_and, .bool_br_or, .reify_int, .vector_type, .reduce, .splat => |tag| {
                if ((tag == .splat or tag == .bool_br_and or tag == .bool_br_or) and r.feedsResult(i.toRef(), body[next..], value)) continue;
                if (tag == .vector_type) {
                    const bin = r.zir.extraData(Inst.Bin, r.zir.instructions.items(.data)[@backingInt(i)].pl_node.payload_index).data;
                    try r.vectorOperand(bin.lhs);
                    try r.vectorOperand(bin.rhs);
                    const user = r.zir.instructions.get(@backingInt(value.toIndex() orelse return error.UnsupportedExpression));
                    if (user.tag == .array_init) {
                        const init = r.zir.extraData(Inst.MultiOp, user.data.pl_node.payload_index);
                        if (r.zir.refSlice(init.end, init.data.operands_len)[0] != i.toRef()) return error.UnsupportedExpression;
                        continue;
                    }
                }
                if (!r.suppliesResult(i, body[next], value)) return error.UnsupportedExpression;
            },
            .dbg_stmt, .str, .array_cat, .int, .int_big, .float, .float128, .int_type, .decl_val, .decl_ref, .import, .load, .as_node, .as_shift_operand, .int_cast, .float_cast, .float_from_int, .truncate, .bitcast, .error_set_decl, .error_value => {},
            .typeof_log2_int_type, .field_ptr, .field_ptr_load, .field_ptr_named_load, .ref, .int_from_bool, .int_from_ptr, .enum_literal, .decl_literal, .decl_literal_no_coerce, .backing_int, .int_from_enum => {},
            .from_backing_int_arg_ty, .from_backing_int => {},
            .dbg_var_val, .size_of, .bit_size_of, .align_of, .elem_ptr_node, .elem_ptr_load => {},
            .typeof_builtin, .type_info => if (i.toRef() != value) {
                const result_inst = value.toIndex() orelse return error.UnsupportedExpression;
                const user = r.zir.instructions.get(@backingInt(result_inst));
                if (user.tag == .switch_block and r.zir.getSwitchBlock(result_inst).main_operand == i.toRef()) continue;
                if (!r.feedsResult(i.toRef(), body[next..], value)) return error.UnsupportedExpression;
            },
            .optional_type, .error_union_type => if (!r.feedsResult(i.toRef(), body[next..], value)) return error.UnsupportedExpression,
            .ptr_type, .ptr_from_int => |tag| {
                if (tag == .ptr_type and r.feedsResult(i.toRef(), body[next..], value)) continue;
                if (tag == .ptr_from_int and r.suppliesResult(i, body[next], value)) continue;
                const load = r.zir.instructions.get(@backingInt(source.toIndex() orelse return error.UnsupportedExpression));
                if (load.tag != .deref) return error.UnsupportedExpression;
                const ptr = r.zir.instructions.get(@backingInt(load.data.un_node.operand.toIndex() orelse return error.UnsupportedExpression));
                if (ptr.tag != .as_node) return error.UnsupportedExpression;
                const cast = r.zir.extraData(Inst.As, ptr.data.pl_node.payload_index).data;
                if ((if (tag == .ptr_type) cast.dest_type else cast.operand) != i.toRef()) return error.UnsupportedExpression;
            },
            .block, .@"try", .deref, .optional_payload_safe, .int_from_float => |tag| {
                // A trapping or effectful instruction must be on the result walk. Otherwise
                // lowering the result alone could silently skip an effect.
                if (tag == .deref or tag == .optional_payload_safe) {
                    if (value.toIndex()) |user| if (tags[@backingInt(user)] == .switch_block and
                        r.zir.getSwitchBlock(user).main_operand == i.toRef()) continue;
                }
                if (tag == .block) {
                    if (source.toIndex()) |idx| switch (tags[@backingInt(idx)]) {
                        .slice_start, .array_init_ref, .array_init => if (r.feedsResult(i.toRef(), body[next..], source)) continue,
                        else => {},
                    };
                    const block = r.zir.extraData(Inst.Block, r.zir.instructions.items(.data)[@backingInt(i)].pl_node.payload_index);
                    const nested = r.zir.bodySlice(block.end, block.data.body_len);
                    if (nested.len == 0) return error.UnsupportedExpression;
                    // Preserve the labeled scope for Sema to run on this error edge.
                    if (r.mode == .catch_record) {
                        if (source != i.toRef()) return error.UnsupportedExpression;
                        // The outer break is synthetic only if neither edge
                        // contributes a value to the conditional.
                        const last = nested[nested.len - 1];
                        if (tags[@backingInt(last)] == .condbr and source == value) {
                            const cond = r.zir.extraData(Inst.CondBr, r.zir.instructions.items(.data)[@backingInt(last)].pl_node.payload_index);
                            reader.offset = cond.end;
                            for ([_]u32{ cond.data.then_body_len, cond.data.else_body_len }) |len| {
                                if (len == 0) return error.UnsupportedExpression;
                                const exit = reader.take(len)[len - 1];
                                if (!r.terminalExit(r.zir.instructions.get(@backingInt(exit)))) return error.UnsupportedExpression;
                            }
                            result_arm.terminal_statements = true;
                            continue;
                        }
                        reader.target = i;
                        result_arm.result = try reader.result(nested, .@"break");
                        result_arm.value_block = i;
                        continue;
                    }
                    if (r.zir.instructions.items(.tag)[@backingInt(nested[nested.len - 1])] != .condbr) {
                        // Sema evaluates a labeled result on the matching error edge.
                        if ((r.mode == .catch_return or r.mode == .catch_loop) and value == i.toRef()) continue;
                        try r.voidBlock(i, nested);
                        continue;
                    }
                }
                var ref = i.toRef();
                for (body[next .. body.len - 1]) |user| {
                    if (ref == value) break;
                    const inst = r.zir.instructions.get(@backingInt(user));
                    switch (inst.tag) {
                        .bit_reverse, .byte_swap => if (inst.data.un_node.operand == ref) {
                            ref = user.toRef();
                        },
                        .as_node => {
                            if (r.zir.extraData(Inst.As, inst.data.pl_node.payload_index).data.operand == ref) ref = user.toRef();
                        },
                        .union_init => {
                            if (r.zir.extraData(Inst.UnionInit, inst.data.pl_node.payload_index).data.init == ref) ref = user.toRef();
                        },
                        .struct_init => {
                            const init = r.zir.extraData(Inst.StructInit, inst.data.pl_node.payload_index);
                            var cursor = init.end;
                            for (0..init.data.fields_len) |_| {
                                const field = r.zir.extraData(Inst.StructInit.Item, cursor);
                                if (field.data.init == ref) {
                                    ref = user.toRef();
                                    break;
                                }
                                cursor = field.end;
                            }
                        },
                        .float_from_int, .int_from_float, .bitcast, .int_cast, .from_backing_int => {
                            if (r.zir.extraData(Inst.Bin, inst.data.pl_node.payload_index).data.rhs == ref) ref = user.toRef();
                        },
                        .add, .sub, .mul, .div, .addwrap, .subwrap, .mulwrap, .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte => {
                            const bin = r.zir.extraData(Inst.Bin, inst.data.pl_node.payload_index).data;
                            if (bin.lhs == ref or bin.rhs == ref) ref = user.toRef();
                        },
                        else => {},
                    }
                }
                if (ref != value and !r.feedsResult(i.toRef(), body[next..], value)) return error.UnsupportedExpression;
            },
            .optional_payload_safe_ptr => {
                if (r.feedsResult(i.toRef(), body[next..], value)) continue;
                // The unwrap can trap. Follow the field address chain through
                // the final load so an unrelated unwrap cannot disappear.
                var ptr = i.toRef();
                for (body[next..]) |user| {
                    const inst = r.zir.instructions.get(@backingInt(user));
                    if (inst.tag == .dbg_stmt) continue;
                    if (inst.tag != .field_ptr and inst.tag != .field_ptr_load) return error.UnsupportedExpression;
                    if (r.zir.extraData(Inst.Field, inst.data.pl_node.payload_index).data.lhs != ptr) return error.UnsupportedExpression;
                    ptr = user.toRef();
                    if (inst.tag == .field_ptr_load) break;
                }
                if (ptr != source) return error.UnsupportedExpression;
            },
            .array_type, .array_type_sentinel, .validate_array_init_ty, .validate_array_init_result_ty, .array_init_elem_type => |tag_name| {
                if (record_type != .none) {
                    const data = r.zir.instructions.items(.data)[@backingInt(i)];
                    const ty = switch (tag_name) {
                        .validate_array_init_ty, .validate_array_init_result_ty => r.zir.extraData(Inst.ArrayInit, data.pl_node.payload_index).data.ty,
                        .array_init_elem_type => data.bin.lhs,
                        else => .none,
                    };
                    if (r.withinType(ty, record_type)) continue;
                }
                if (tag_name == .validate_array_init_result_ty) return error.UnsupportedExpression;
                const result_inst = array.toIndex() orelse return error.UnsupportedExpression;
                const tag = r.zir.instructions.items(.tag)[@backingInt(result_inst)];
                if (tag == .struct_init_empty and r.zir.instructions.items(.data)[@backingInt(result_inst)].un_node.operand == i.toRef()) continue;
                if (tag != .array_init and tag != .array_init_ref and tag != .array_cat) return error.UnsupportedExpression;
            },
            .struct_init_empty => if (i.toRef() != array) return error.UnsupportedExpression,
            .validate_ref_ty => if (r.zir.instructions.items(.data)[@backingInt(i)].un_tok.operand != destination) return error.UnsupportedExpression,
            .validate_array_init_ref_ty => if (i.toRef() != array_type) return error.UnsupportedExpression,
            .elem_type => if (i.toRef() != record_type) return error.UnsupportedExpression,
            .struct_init_ref, .struct_init_empty_ref_result => if (source != i.toRef()) return error.UnsupportedExpression,
            .field_ptr_named => if (!r.projectionResult(i.toRef(), body[next..], source)) return error.UnsupportedExpression,
            .coerce_ptr_elem_ty => if (coercion != i.toRef()) return error.UnsupportedExpression,
            .array_init, .array_init_ref, .array_init_anon => if (!r.arrayResult(i.toRef(), body[next..], array) and
                !(record_type != .none and r.feedsResult(i.toRef(), body[next..], value))) return error.UnsupportedExpression,
            .slice_start, .slice_end, .slice_length => if (!r.arrayResult(i.toRef(), body[next..], source)) return error.UnsupportedExpression,
            .splat_op_result_ty => {},
            .validate_struct_init_ty, .validate_struct_init_result_ty, .struct_init_field_type => if (record_type != .none) {
                const inst = r.zir.instructions.get(@backingInt(i));
                const ty = if (inst.tag == .struct_init_field_type)
                    r.zir.extraData(Inst.FieldType, inst.data.pl_node.payload_index).data.container_type
                else
                    inst.data.un_node.operand;
                if (!r.withinType(ty, record_type)) return error.UnsupportedExpression;
            } else if (r.mode != .return_expression) {
                const init = array.toIndex() orelse return error.UnsupportedExpression;
                switch (r.zir.instructions.items(.tag)[@backingInt(init)]) {
                    .struct_init, .array_init, .array_init_ref => {},
                    else => return error.UnsupportedExpression,
                }
            },
            .union_init => if (source != i.toRef()) return error.UnsupportedExpression,
            .field_type_ref => {
                const init = union_init orelse return error.UnsupportedExpression;
                const field = r.zir.extraData(Inst.FieldTypeRef, r.zir.instructions.items(.data)[@backingInt(i)].pl_node.payload_index).data;
                if (field.container_type != init.union_type or field.field_name != init.field_name) return error.UnsupportedExpression;
            },
            .struct_init => if (!r.feedsResult(i.toRef(), body[next..], value)) return error.UnsupportedExpression,
            .struct_init_anon, .switch_block, .switch_block_err_union => if (value != i.toRef()) return error.UnsupportedExpression,
            .extended => {
                const ext = r.zir.instructions.items(.data)[@backingInt(i)].extended;
                switch (ext.opcode) {
                    .restore_err_ret_index, .int_from_error, .float_op_result_ty, .round_op_ty => {},
                    .round_op => if (!r.suppliesResult(i, body[next], value)) return error.UnsupportedExpression,
                    .field_parent_ptr => {
                        const init = union_init orelse return error.UnsupportedExpression;
                        if (!r.feedsResult(i.toRef(), body[next..], init.init)) return error.UnsupportedExpression;
                    },
                    .std_lang_value => if (ext.small != @backingInt(Inst.StdLangValue.clobbers) and ext.small != @backingInt(Inst.StdLangValue.signedness) and ext.small != @backingInt(Inst.StdLangValue.reduce_op) and ext.small != @backingInt(Inst.StdLangValue.call_modifier)) return error.UnsupportedExpression,
                    .select => if (!r.suppliesResult(i, body[next], value) and !r.feedsResult(i.toRef(), body[next..], value)) return error.UnsupportedExpression,
                    .closure_get => if (!r.suppliesResult(i, body[next], value)) {
                        if (union_init) |init| if (init.union_type == i.toRef()) continue;
                        const call = r.zir.instructions.get(@backingInt(source.toIndex() orelse return error.UnsupportedExpression));
                        if (call.tag != .field_call or r.zir.extraData(Inst.FieldCall, call.data.pl_node.payload_index).data.obj_ptr != i.toRef()) return error.UnsupportedExpression;
                    },
                    .struct_decl, .enum_decl, .union_decl, .opaque_decl => if (!r.suppliesResult(i, body[next], value)) return error.UnsupportedExpression,
                    // Never skip a volatile instruction independent of the arm result.
                    .@"asm", .asm_expr => if (!r.suppliesResult(i, body[next], value)) return error.UnsupportedAssembly,
                    else => return error.UnsupportedExpression,
                }
            },
            .block_comptime => {
                if (value == i.toRef()) continue;
                if (union_init) |init| if (init.union_type == i.toRef() or init.field_name == i.toRef()) continue;
                if (r.feedsResult(i.toRef(), body[next..], value)) continue;
                if (coercion != .none and r.feedsResult(i.toRef(), body[next..], array)) continue;
                // The result must consume the block as a value or type operand.
                var consumer = next;
                while (consumer < body.len - 1) : (consumer += 1) {
                    const tag = r.zir.instructions.items(.tag)[@backingInt(body[consumer])];
                    if (tag != .dbg_stmt and tag != .decl_val and tag != .min and tag != .max) break;
                }
                const query = r.zir.instructions.get(@backingInt(body[consumer]));
                switch (query.tag) {
                    .switch_block => if (body[consumer].toRef() != value or r.zir.getSwitchBlock(body[consumer]).main_operand != i.toRef()) return error.UnsupportedExpression,
                    .field_ptr_named, .field_ptr_named_load => if (r.zir.extraData(Inst.FieldNamed, query.data.pl_node.payload_index).data.field_name != i.toRef()) return error.UnsupportedExpression,
                    .validate_struct_init_ty => if (query.data.un_node.operand != i.toRef()) return error.UnsupportedExpression,
                    .block_comptime => {
                        // @Int and @Vector can wrap both operands in separate blocks.
                        const user = r.zir.instructions.get(@backingInt(body[consumer + 1]));
                        if (user.tag != .reify_int and user.tag != .vector_type) return error.UnsupportedExpression;
                        const bin = r.zir.extraData(Inst.Bin, user.data.pl_node.payload_index).data;
                        if (bin.lhs != i.toRef() or bin.rhs != body[consumer].toRef()) return error.UnsupportedExpression;
                    },
                    .as_node => {
                        const cast = r.zir.extraData(Inst.As, query.data.pl_node.payload_index).data;
                        if (cast.dest_type != i.toRef() and (cast.operand != i.toRef() or body[consumer].toRef() != value)) return error.UnsupportedExpression;
                    },
                    .size_of, .bit_size_of, .align_of, .type_info, .from_backing_int_arg_ty => if (query.data.un_node.operand != i.toRef()) return error.UnsupportedExpression,
                    .bitcast, .int_cast, .truncate => if (r.zir.extraData(Inst.Bin, query.data.pl_node.payload_index).data.lhs != i.toRef()) return error.UnsupportedExpression,
                    .reify_int, .vector_type => {
                        const bin = r.zir.extraData(Inst.Bin, query.data.pl_node.payload_index).data;
                        if (bin.lhs != i.toRef() and bin.rhs != i.toRef()) return error.UnsupportedExpression;
                    },
                    .extended => switch (query.data.extended.opcode) {
                        .@"asm" => if (r.zir.extraData(Inst.Asm, query.data.extended.operand).data.clobbers != i.toRef()) return error.UnsupportedExpression,
                        .select => if (r.zir.extraData(Inst.Select, query.data.extended.operand).data.elem_type != i.toRef()) return error.UnsupportedExpression,
                        else => return error.UnsupportedExpression,
                    },
                    else => return error.UnsupportedExpression,
                }
            },
            .has_decl, .has_field => if (!r.feedsResult(i.toRef(), body[next..], value)) return error.UnsupportedExpression,
            .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte, .bool_not => {},
            .negate, .negate_wrap, .bit_not, .bit_and, .bit_or, .xor, .shl, .shr => {},
            .add, .sub, .mul, .addwrap, .subwrap, .mulwrap, .add_sat, .sub_sat, .mul_sat, .min, .max => {},
            .abs, .sqrt, .floor, .ceil, .trunc, .round, .sin, .cos, .tan, .exp, .exp2, .log, .log2, .log10 => {},
            .div, .div_exact, .div_ceil, .div_floor, .div_trunc, .mod_rem, .mod, .rem, .clz, .ctz, .pop_count, .byte_swap, .bit_reverse => {},
            else => if (!r.feedsResult(i.toRef(), body[next..], value)) return error.UnsupportedExpression,
        };
        // Validate the operand as usual, but leave a loop exit out of peer inference.
        if (r.mode == .break_value and reader.target == r.mode.break_value.outer)
            result_arm.result = body[body.len - 1].toRef();
        return result_arm;
    }

    fn itemRef(r: Reader, body: []const Inst.Index, kind: enum { name, integer, enumeration }) !Inst.Ref {
        const ref = try r.result(body, .break_inline);
        for (body[0 .. body.len - 1]) |inst| switch (r.zir.instructions.items(.tag)[@backingInt(inst)]) {
            .dbg_stmt, .decl_ref, .decl_val, .ref, .load, .field_ptr_load, .decl_literal, .import, .field_ptr => {},
            .int, .int_big, .negate, .add, .sub, .mul, .as_node, .block_comptime, .size_of, .align_of, .bit_size_of, .int_type => if (kind == .name) return error.UnsupportedExpression,
            .from_backing_int_arg_ty, .from_backing_int => if (kind != .enumeration) return error.UnsupportedExpression,
            .backing_int, .bit_or, .bit_and, .xor, .shl, .shr => if (kind != .integer) return error.UnsupportedExpression,
            .int_cast, .bitcast => |tag| {
                if (tag == .bitcast and kind != .integer) return error.UnsupportedExpression;
                const cast = r.zir.extraData(Inst.Bin, r.zir.instructions.items(.data)[@backingInt(inst)].pl_node.payload_index).data;
                if (kind == .name or (cast.lhs == r.target.toRef() and (kind != .integer or inst.toRef() != ref))) return error.UnsupportedExpression;
            },
            .extended => switch (r.zir.instructions.items(.data)[@backingInt(inst)].extended.opcode) {
                .struct_decl => if (kind == .name) return error.UnsupportedExpression,
                .closure_get => if (kind != .enumeration or inst.toRef() != ref) return error.UnsupportedExpression,
                else => return error.UnsupportedExpression,
            },
            .block, .optional_payload_safe => if (kind != .integer or inst.toRef() != ref) return error.UnsupportedExpression,
            .call, .field_call => {
                if (inst.toRef() == ref) continue;
                // The unwrap or field lookup must consume the call and its arguments.
                const load = r.zir.instructions.get(@backingInt(ref.toIndex() orelse return error.UnsupportedExpression));
                if (load.tag == .optional_payload_safe and load.data.un_node.operand == inst.toRef()) continue;
                if (load.tag != .field_ptr_load) return error.UnsupportedExpression;
                const lhs = r.zir.extraData(Inst.Field, load.data.pl_node.payload_index).data.lhs;
                const addr = r.zir.instructions.get(@backingInt(lhs.toIndex() orelse return error.UnsupportedExpression));
                if (addr.tag != .ref or addr.data.un_tok.operand != inst.toRef()) return error.UnsupportedExpression;
            },
            else => return error.UnsupportedExpression,
        };
        return ref;
    }

    // An empty block is a void field and has no statements to run.
    fn statementBlock(r: Reader, i: Inst.Index) bool {
        const block = r.zir.extraData(Inst.Block, r.zir.instructions.items(.data)[@backingInt(i)].pl_node.payload_index);
        const body = r.zir.bodySlice(block.end, block.data.body_len);
        if (body.len < 2) return false;
        const last = r.zir.instructions.get(@backingInt(body[body.len - 1]));
        return last.tag == .@"break" and last.data.@"break".operand == .void_value;
    }

    // A void field can be spelled `{}`. Never skip statements or a nonlocal break.
    fn voidBlock(r: Reader, i: Inst.Index, body: []const Inst.Index) !void {
        const nested: Reader = .{ .zir = r.zir, .target = i, .offset = 0 };
        if (directExit(r.zir, body, .@"break") == null or try nested.result(body, .@"break") != .void_value) return error.UnsupportedExpression;
    }

    fn packedRef(r: *Reader, item: Item) !Inst.Ref {
        const body = r.take(item.bodyLen() orelse return error.UnsupportedExpression);
        const ref = try r.result(body, .break_inline);
        for (body[0 .. body.len - 1]) |i| {
            const inst = r.zir.instructions.get(@backingInt(i));
            switch (inst.tag) {
                .dbg_stmt, .decl_val, .int, .int_big, .negate, .enum_literal, .decl_literal, .struct_init, .struct_init_field_type, .struct_init_empty, .validate_struct_init_result_ty, .validate_struct_init_ty => {},
                .block_comptime => {
                    const b = r.zir.extraData(Inst.BlockComptime, inst.data.pl_node.payload_index);
                    if (b.data.reason != .type) return error.UnsupportedExpression;
                    var nested = r.*;
                    nested.target = i;
                    _ = try nested.itemRef(r.zir.bodySlice(b.end, b.data.body_len), .name);
                },
                .block => {
                    const b = r.zir.extraData(Inst.Block, inst.data.pl_node.payload_index);
                    try r.voidBlock(i, r.zir.bodySlice(b.end, b.data.body_len));
                },
                else => return error.UnsupportedExpression,
            }
        }
        return ref;
    }

    fn wideRef(r: *Reader, item: Item) !Inst.Ref {
        const body = r.take(item.bodyLen() orelse return error.UnsupportedExpression);
        return r.itemRef(body, .integer);
    }

    fn integer(r: *Reader, item: Item, labels: anytype) !i128 {
        const body = r.take(item.bodyLen() orelse return error.UnsupportedExpression);
        const ref = try r.result(body, .break_inline);
        if (body.len == 1) return switch (ref) {
            .zero => 0,
            .one => 1,
            .negative_one => -1,
            else => if (@TypeOf(labels) != @TypeOf(null) and ref.toIndex() != null) labels.qualified(ref) else error.UnsupportedExpression,
        };
        const first = r.zir.instructions.get(@backingInt(body[0]));
        if (first.tag == .int) {
            if (body.len == 2 and ref == body[0].toRef()) return first.data.int;
            if (body.len == 3 and ref == body[1].toRef()) {
                const neg = r.zir.instructions.get(@backingInt(body[1]));
                if (neg.tag == .negate and neg.data.un_node.operand == body[0].toRef()) return -@as(i128, first.data.int);
            }
        }
        if (@TypeOf(labels) == @TypeOf(null)) return error.UnsupportedExpression;
        return labels.qualified(try r.itemRef(body, .integer));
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
            if (tag == .switch_block or tag == .switch_block_ref or tag == .switch_block_err_union) return .{ .zir = zir, .index = @fromBackingInt(@intCast(n)) };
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

test "a fallback closes open domains but cannot legalize an invalid operand" {
    for ([_]Target{ .slice, .array, .vector, .float, .null, .undefined, .optional, .error_union, .nonpacked_struct, .untagged_union }) |target| {
        try testing.expectError(error.TypeMismatch, target.check(false));
        try testing.expectError(error.TypeMismatch, target.check(true));
    }
    for ([_]Target{ .address, .comptime_int, .enum_literal, .function, .type }) |target| {
        try testing.expectError(error.MissingSwitchCase, target.check(false));
        try target.check(true);
    }
    try Target.backing_bits.check(false);
    try Target.tagged_union.check(false);
}

test "void has exactly one case, explicit or implicit" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const head = "fn f() void { switch ({}) { ";
    const tail = " } }";
    const empty = try Fixture.init(arena.allocator(), head ++ tail);
    try testing.expectError(error.MissingSwitchCase, selectVoid(empty.zir, empty.index));
    const both = try Fixture.init(arena.allocator(), head ++ "{} => {}, else => {}," ++ tail);
    try testing.expectError(error.UnreachableElse, selectVoid(both.zir, both.index));
    inline for (.{ "{}", "else" }) |label| {
        const single = try Fixture.init(arena.allocator(), head ++ label ++ " => {}," ++ tail);
        _ = try selectVoid(single.zir, single.index);
    }
}

test "reversed intervals retain their label ordinal, equal endpoints are valid" {
    var coverage: Coverage = .empty;
    const ranges = [_]Range{ .{ .first = -3, .last = -3 }, .{ .first = -1, .last = -2 }, .{ .first = 0, .last = 2 } };
    try testing.expectError(error.ReversedSwitchRange, checkCoverage(&ranges, 3, &coverage));
    try testing.expectEqual(1, coverage.reversed.?);
    try testing.expect(!try checkCoverage(ranges[0..1], 3, &coverage));
    try testing.expect(coverage.reversed == null);
}

test "interval coverage agrees with marking each i3 value" {
    for (0..8) |a| for (a..8) |b| for (0..8) |c| for (c..8) |d| {
        const ranges = [_]Range{
            .{ .first = @as(i128, a) - 4, .last = @as(i128, b) - 4 },
            .{ .first = @as(i128, c) - 4, .last = @as(i128, d) - 4 },
        };
        var seen: [8]bool = @splat(false);
        for (a..b + 1) |i| seen[i] = true;
        var duplicate = false;
        for (c..d + 1) |i| {
            duplicate = duplicate or seen[i];
            seen[i] = true;
        }
        var coverage: Coverage = .empty;
        if (duplicate) {
            try testing.expectError(error.DuplicateSwitchValue, checkCoverage(&ranges, 3, &coverage));
            try testing.expectEqual(0, coverage.duplicate.?.previous);
            try testing.expectEqual(1, coverage.duplicate.?.current);
        } else {
            try testing.expectEqual(std.mem.allEqual(bool, &seen, true), try checkCoverage(&ranges, 3, &coverage));
            try testing.expect(coverage.duplicate == null);
        }
        for (seen, 0..) |present, i| try testing.expectEqual(present, coverage.contains(@as(i130, i) - 4));
    };
    const zero = [_]Range{.{ .first = 0, .last = 0 }};
    try testing.expect(try coversDomain(&zero, 0));
    try testing.expect(!try coversDomain(&zero, null));
    try testing.expect(try coversDomain(&.{.{ .first = 0, .last = std.math.maxInt(u64) }}, 64));
    try testing.expect(try coversDomain(&.{.{ .first = std.math.minInt(i64), .last = std.math.maxInt(i64) }}, 64));
}

test "inline else specializes the complement of every pair of disjoint i3 ranges" {
    const Labels = struct {
        const Self = @This();
        const named = false;
        boolean: bool = false,
        address: ?void = null,
        record: ?void = null,

        fn packedLabel(_: Self, _: Inst.Ref) !i128 {
            return error.UnsupportedExpression;
        }

        fn validate(_: Self, _: []const Range) !?u7 {
            return 3;
        }

        fn qualified(_: Self, _: Inst.Ref) !i128 {
            return error.UnsupportedExpression;
        }

        fn minimum(_: Self) i128 {
            return -4;
        }
    };
    for (0..8) |a| for (a..8) |b| for (b + 1..8) |c| for (c..8) |d| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const alloc = arena.allocator();
        const values = [_]i8{ -4, -3, -2, -1, 0, 1, 2, 3 };
        const pattern = "fn f(x: i3) i3 {{ return switch (x) {{ {d}...{d} => 0, inline {d}...{d} => |v| v, inline else => |v| v }}; }}";
        const source = try alloc.printSentinel(pattern, .{ values[c], values[d], values[a], values[b] }, 0);
        const f = try Fixture.init(alloc, source);
        const Kind = enum { ordinary, specialized, missing };
        var expected: [8]Kind = @splat(.missing);
        @memset(expected[a .. b + 1], .specialized);
        @memset(expected[c .. d + 1], .ordinary);
        if (std.mem.findScalar(Kind, &expected, .missing) == null) {
            try testing.expectError(error.UnreachableElse, decodeCases(alloc, f.zir, f.index, 8, Labels{}, .expression));
            continue;
        }
        const limit: u32 = @intCast(1 + expected.len - std.mem.countScalar(Kind, &expected, .ordinary));
        const sw = try decodeCases(alloc, f.zir, f.index, limit, Labels{}, .expression);
        try testing.expectError(error.ExpressionTooDeep, decodeCases(alloc, f.zir, f.index, limit - 1, Labels{}, .expression));
        for (expected, values) |kind, x| {
            const arm = sw.select(x).?;
            try testing.expectEqual(kind == .missing, std.meta.eql(arm.index.?, .@"else"));
            if (kind == .ordinary) try testing.expect(arm.capture_item == null) else try testing.expectEqual(x, arm.capture_item.?.first);
        }
    };
}

test "inline else skips a nearly full u64 interval and bounds an empty label list" {
    const max = std.math.maxInt(u64);
    const missing = try complement(testing.allocator, &.{.{ .first = 1, .last = max - 1 }}, 2, null, 64, 0);
    defer testing.allocator.free(missing);
    try testing.expectEqualSlices(Range, &.{ .{ .first = 0, .last = 0 }, .{ .first = max, .last = max } }, missing);
    try testing.expectError(error.ExpressionTooDeep, complement(testing.allocator, &.{}, 63, null, 64, 0));
}

test "union loop dispatch covers inhabited fields in declaration order within budget" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f = try Fixture.init(a,
        \\const U = union(enum) { a: u8, dead: noreturn, c: u32, b: u32 };
        \\fn run(u: U) bool {
        \\    return s: switch (u) {
        \\        inline .b, .a => |x, tag| { _ = tag; continue :s .{ .c = x }; },
        \\        else => |un, tag| tag == .c and un.c == 7,
        \\    };
        \\}
    );
    var fields: UnionFields = .empty;
    for ([_][]const u8{ "a", "dead", "c", "b" }, [_]Inst.Ref{ .u8_type, .noreturn_type, .u32_type, .u32_type }) |name, ty| try fields.put(a, name, ty);
    const block = f.zir.getSwitchBlock(f.index);
    try testing.expectError(error.ExpressionTooDeep, unionArms(a, f.zir, block, &fields, 3, null));
    const arms = try unionArms(a, f.zir, block, &fields, 4, null);
    try testing.expectEqual(3, arms.len);
    for (arms, [_]usize{ 0, 2, 3 }) |arm, field| {
        try testing.expectEqual(field, arm.field);
        try testing.expect(arm.selection.tag_capture);
        try testing.expectEqual(field == 2, arm.selection.whole_union);
        const body = arm.selection.body;
        const edge = try Transition.read(f.zir, f.index, body[body.len - 1]);
        try testing.expect(if (field == 2) edge == .finish else edge == .redispatch);
    }
}

test "a break operand joins only the switch and its immediate destination" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f = try Fixture.init(a,
        \\fn pick(n: u8) u8 {
        \\    const x = out: { break :out switch (n) { 1 => 2, else => break :out 3 }; };
        \\    return x;
        \\}
    );
    const dest: Inst.Index = for (f.zir.instructions.items(.tag), 0..) |tag, i| {
        if (tag == .block) break @fromBackingInt(@intCast(i));
    } else return error.MissingBlock;
    // For any other destination the break is an exit, never the prong's value.
    for ([_]Mode{ .expression, .initializer, .{ .break_operand = .main_struct_inst } }) |mode| {
        const exits = try decodeCases(a, f.zir, f.index, 1, null, mode);
        const end = f.zir.instructions.get(@backingInt(exits.fallback.result.toIndex().?));
        try testing.expectEqual(.@"break", end.tag);
        try testing.expectEqual(dest, f.zir.extraData(Inst.Break, end.data.@"break".payload_index).data.block_inst);
    }
    const sw = try decodeCases(a, f.zir, f.index, 1, null, .{ .break_operand = dest });
    try testing.expectEqual(2, (try f.expectOp(sw.cases[0].arm.result, .int)).int);
    try testing.expectEqual(3, (try f.expectOp(sw.fallback.result, .int)).int);
    try testing.expectEqual(0, sw.postponed(f.zir, f.index).?);
    try testing.expectEqual(null, sw.postponed(f.zir, dest));
}

test "a prong forwards to the label only across two direct value breaks" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    inline for (.{ "", "1 + " }) |after_switch| {
        inline for (.{ "", "2 + " }) |after_arm| {
            const f = try Fixture.init(arena.allocator(), "fn pick(n: u8) u8 { const x: u8 = out: { break :out " ++ after_switch ++
                "switch (n) { 1 => 2, else => " ++ after_arm ++ "arm: { if (n == 0) break :out 3; break :arm 4; } }; }; return x; }");
            const tags = f.zir.instructions.items(.tag);
            const outer = std.mem.findScalar(Inst.Tag, tags, .block).?;
            const arm = std.mem.findScalarPos(Inst.Tag, tags, outer + 1, .block).?;
            try testing.expectEqual(after_switch.len == 0 and after_arm.len == 0, forwardsArm(f.zir, @fromBackingInt(@intCast(arm)), @fromBackingInt(@intCast(outer))));
        }
    }
}

test "only the inner continue closes the inner header ahead of an outer break" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f = try Fixture.init(a,
        \\fn run(x: u8, y: u8) void {
        \\    outer: switch (x) {
        \\        0 => inner: switch (y) {
        \\            0 => continue :outer 1,
        \\            1 => continue :inner 2,
        \\            else => break :outer,
        \\        },
        \\        else => return,
        \\    }
        \\}
    );
    const inner: Inst.Index = for (f.zir.instructions.items(.tag), 0..) |tag, i| {
        if (tag == .switch_block and i != @backingInt(f.index)) break @fromBackingInt(@intCast(i));
    } else return error.MissingSwitch;
    const sw = try decodeCases(a, f.zir, inner, 2, null, .dispatch);
    try testing.expectEqual(@as(?usize, 1), sw.postponed(f.zir, inner));
    try testing.expectEqual(null, sw.postponed(f.zir, f.index));
}

test "postpone the first plain join before calls and calls before repeats, keeping tied defaults" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f = try Fixture.init(a,
        \\fn run(x: u8) void {
        \\    again: switch (x) {
        \\        0 => continue :again 1,
        \\        1 => run(2),
        \\        2 => run(3),
        \\        3 => {},
        \\        4 => {},
        \\        else => return,
        \\    }
        \\}
    );
    var sw = try decodeCases(a, f.zir, f.index, 5, null, .dispatch);
    const cases = sw.cases;
    for ([_]usize{ 0, 1, 1, 3, 3 }, 1..) |expected, n| {
        sw.cases = cases[0..n];
        try testing.expectEqual(expected, sw.postponed(f.zir, f.index).?);
    }
    sw.cases = cases[0..2];
    sw.fallback = cases[2].arm;
    try testing.expectEqual(null, sw.postponed(f.zir, f.index));
}

test "switch loop distinguishes replacement from result and checks the owner" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = try Fixture.init(arena.allocator(),
        \\fn select(x: u8) u8 {
        \\    return s: switch (x) { 0...2 => |v| v, else => |v| continue :s v - 1 };
        \\}
    );
    const sw = try decodeCases(arena.allocator(), f.zir, f.index, 1, null, .dispatch);
    const done = sw.cases[0].arm.body;
    const next = sw.fallback.body;
    const capture = f.zir.getSwitchBlock(f.index).payload_capture_placeholder.unwrap() orelse f.index;
    const cast = try f.expectOp((try Transition.read(f.zir, f.index, done[done.len - 1])).finish, .as_node);
    try testing.expectEqual(capture.toRef(), f.zir.extraData(Inst.As, cast.pl_node.payload_index).data.operand);
    const end = next[next.len - 1];
    _ = try f.expectOp((try Transition.read(f.zir, f.index, end)).redispatch, .sub);
    try testing.expectError(error.UnsupportedBody, Transition.read(f.zir, end, end));
}

test "catch switch partitions private codes before choosing a default" {
    const Labels = struct {
        const Self = @This();
        const named = true;
        names: []const []const u8,

        fn count(l: Self) ?usize {
            return l.names.len;
        }
        fn openTags(_: Self) ?[]const i128 {
            return null;
        }
        fn closedTags(_: Self) ?[]const i130 {
            return null;
        }
        fn errorNames(l: Self) []const []const u8 {
            return l.names;
        }
        fn excludesError(l: Self, name: []const u8) bool {
            for (l.names) |key| if (std.mem.eql(u8, key, name)) return false;
            return true;
        }
        fn errorValue(l: Self, name: []const u8) !i128 {
            for (l.names, 1..) |key, code| if (std.mem.eql(u8, key, name)) return code;
            return error.TypeMismatch;
        }
        fn member(_: Self, _: []const u8, _: usize) !i128 {
            return error.TypeMismatch;
        }
        fn qualified(_: Self, _: Inst.Ref) !i128 {
            return error.TypeMismatch;
        }
    };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const head = "fn get() !u8 { return 0; } fn f() !u8 { return get() catch |e| switch (e) { error.A => 7, ";
    const tail = " }; }";
    const labels: Labels = .{ .names = &.{ "C", "A", "B" } };
    const range = try Fixture.init(a, head ++ "error.B...error.C => 8" ++ tail);
    var coverage: Coverage = .empty;
    try testing.expectError(error.InvalidSwitchRange, decodeChecked(a, range.zir, range.index, 3, labels, .catch_return, &coverage));
    try testing.expectEqual(1, coverage.invalid_range.?);
    const list = try Fixture.init(a, head ++ "error.B, error.C => 8" ++ tail);
    _ = try decodeCases(a, list.zir, list.index, 3, labels, .catch_return);
    const retry = try Fixture.init(a,
        \\const Entry = struct { id: u32 };
        \\fn get() error{A,B,C}!Entry { return error.A; }
        \\fn f() !?Entry {
        \\    return done: {
        \\        again: while (true) {
        \\            break :done get() catch |e| switch (e) {
        \\                error.A => continue :again,
        \\                error.B => return null,
        \\                error.C => |err| return err,
        \\            };
        \\        }
        \\    };
        \\}
    );
    const block = retry.zir.getSwitchBlock(retry.index);
    const first = retry.zir.bodySlice(block.end, block.prong_infos[0].body_len);
    const transfer = retry.zir.instructions.get(@backingInt(first[first.len - 1]));
    try testing.expectEqual(Inst.Tag.@"break", transfer.tag);
    const step = retry.zir.extraData(Inst.Break, transfer.data.@"break".payload_index).data.block_inst;
    const plan = try decodeCases(a, retry.zir, retry.index, 3, labels, .{ .catch_record = .{ .exit = null, .step = step } });
    try testing.expect(plan.select(2).?.terminal_statements);
    try testing.expectEqualStrings("C", plan.select(1).?.forwarded_error.?);
    try testing.expectError(error.UnsupportedExpression, decodeCases(a, retry.zir, retry.index, 3, labels, .{ .catch_record = null }));

    const nested = try Fixture.init(a,
        \\fn get() error{A,B,C}!u8 { return error.B; }
        \\fn log() void {}
        \\fn f(n: u8) !u8 {
        \\    while (true) {
        \\        return get() catch |e| switch (e) {
        \\            error.A => continue,
        \\            error.B => { log(); switch (n) { 0 => return 1, else => continue } },
        \\            error.C => 9,
        \\        };
        \\    }
        \\}
    );
    const loop = nested.zir.getSwitchBlock(nested.index);
    const again = nested.zir.bodySlice(loop.end, loop.prong_infos[0].body_len);
    const jump = try nested.expectOp(again[again.len - 1].toRef(), .@"break");
    const target = nested.zir.extraData(Inst.Break, jump.@"break".payload_index).data.block_inst;
    const handler = try decodeCases(a, nested.zir, nested.index, 3, labels, .{ .catch_loop = .{ .exit = null, .step = target } });
    try testing.expect(handler.select(3).?.terminal_statements);
    _ = try nested.expectOp(handler.select(3).?.result, .ensure_result_used);
    try testing.expect(!handler.select(1).?.terminal_statements);

    const grouped = try Fixture.init(a,
        \\fn f(e: error{C,A,B,D}) void {
        \\    switch (e) {
        \\        error.B, error.C => |x| comptime { _ = @TypeOf(x); },
        \\        inline else => |x| comptime { _ = @TypeOf(x); },
        \\    }
        \\}
    );
    const four: Labels = .{ .names = &.{ "C", "A", "B", "D" } };
    const narrowed = try decodeCases(a, grouped.zir, grouped.index, 4, four, .error_statement);
    try testing.expectEqual(2, narrowed.cases.len);
    const codes = narrowed.cases[0].arm.error_capture.?.codes;
    try testing.expectEqual(2, codes.len);
    try testing.expectEqual(3, codes[0].first);
    try testing.expectEqual(1, codes[1].first);
    try testing.expectEqual(2, narrowed.cases[1].arm.error_capture.?.codes[0].first);
    try testing.expectEqual(4, narrowed.fallback.error_capture.?.codes[0].first);
    const f = try Fixture.init(a, head ++ "else => |x| return x" ++ tail);
    const sw = try decodeCases(a, f.zir, f.index, 3, labels, .catch_return);
    try testing.expectEqual(2, sw.cases.len);
    try testing.expectEqual(2, sw.cases[0].ranges[0].first);
    try testing.expectEqual(null, sw.cases[0].arm.forwarded_error);
    try testing.expectEqual(1, sw.cases[1].ranges[0].first);
    try testing.expectEqualStrings("C", sw.cases[1].arm.forwarded_error.?);
    try testing.expectEqualStrings("B", sw.fallback.forwarded_error.?);
    try testing.expectError(error.ExpressionTooDeep, decodeCases(a, f.zir, f.index, 2, labels, .catch_return));
    const single: Labels = .{ .names = &.{"A"} };
    const exhausted = try decodeCases(a, f.zir, f.index, 3, single, .catch_return);
    try testing.expectEqual(null, exhausted.fallback.forwarded_error);
    const redundant = try Fixture.init(a, head ++ "else => 8" ++ tail);
    try testing.expectError(error.UnreachableElse, decodeCases(a, redundant.zir, redundant.index, 3, single, .catch_return));
    const missing = try Fixture.init(a, head ++ tail);
    try testing.expectError(error.MissingSwitchCase, decodeCases(a, missing.zir, missing.index, 3, labels, .catch_return));
    const duplicate = try Fixture.init(a, head ++ "error.A => 8, else => |x| return x" ++ tail);
    try testing.expectError(error.DuplicateSwitchValue, decodeCases(a, duplicate.zir, duplicate.index, 3, labels, .catch_return));

    const prefix = "fn get() !void {} fn f() !void { get() catch |e| switch (e) { ";
    inline for (.{ "error.C, error.B => |x| return x, else => {}", "error.A => {}, else => |x| return x" }) |arms| {
        const g = try Fixture.init(a, prefix ++ arms ++ tail);
        const cases = try decodeCases(a, g.zir, g.index, 3, labels, .returns);
        const forwarded = (try cases.forwarding(a, g.zir, g.index)).?;
        try testing.expectEqual(2, forwarded.len);
        try testing.expectEqualStrings("C", forwarded[0].forwarded_error.?);
        try testing.expectEqualStrings("B", forwarded[1].forwarded_error.?);
    }
}

test "vector type arms cannot skip work in either operand" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const head =
        \\fn fail() void { @compileError("must run"); }
        \\fn pick(comptime T: type, comptime n: u32, comptime Lane: type) type {
        \\    return switch (T) { u8 => @Vector(
    ;
    inline for (.{ "blk: { fail(); break :blk n; }, Lane", "n, blk: { fail(); break :blk Lane; }" }) |args| {
        const f = try Fixture.init(arena.allocator(), head ++ args ++ "), else => Lane }; }");
        const sel = try selectType(f.zir, f.index, .u8_type);
        try testing.expectError(error.UnsupportedExpression, sel.expression(f.zir, f.index));
    }
}

test "type switch checks duplicate and computed labels after a match" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const head = "fn pick(comptime T: type) u16 { return switch (T) { u8 => 1, ";
    const tail = " => 2, else => 3 }; }";
    const duplicate = try Fixture.init(arena.allocator(), head ++ "u16, u8" ++ tail);
    try testing.expectError(error.DuplicateSwitchValue, selectType(duplicate.zir, duplicate.index, .u8_type));
    const computed = try Fixture.init(arena.allocator(), head ++ "@TypeOf(1)" ++ tail);
    try testing.expectError(error.UnsupportedExpression, selectType(computed.zir, computed.index, .u8_type));
}

test "type info checks later labels even when the first case matches" {
    inline for (.{
        ".int => 1, .float, .int => 2, else => 3",
        ".int => 1, .unknown => 2, else => 3",
        ".int => 1, .bool => 2",
        ".int, .bool => |n| n.bits, else => 3",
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

test "a direct return terminates an expression prong" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = try Fixture.init(arena.allocator(), "fn select(x: u8) u8 { return switch (x) { 0 => x, else => return 2 }; }");
    const sw = try decode(arena.allocator(), f.zir, f.index, 63);
    try testing.expect(sw.fallback.terminal_statements);
    _ = try f.expectOp(sw.fallback.result, .ret_node);
}

test "a call before a labeled break stays inside the selected expression" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = try Fixture.init(arena.allocator(),
        \\fn sink() void {}
        \\fn select(x: u8) u8 { return switch (x) { 0 => blk: { sink(); break :blk x; }, else => 2 }; }
    );
    const sw = try decode(arena.allocator(), f.zir, f.index, 63);
    const block = try f.expectOp(sw.select(0).?.result, .block);
    const inner = f.zir.extraData(Inst.Block, block.pl_node.payload_index);
    const body = f.zir.bodySlice(inner.end, inner.data.body_len);
    for (body) |step| {
        if (f.zir.instructions.items(.tag)[@backingInt(step)] == .call) break;
    } else return error.MissingCall;
    const other = try f.expectOp(sw.select(1).?.result, .as_node);
    const value = f.zir.extraData(Inst.As, other.pl_node.payload_index).data.operand;
    try testing.expectEqual(2, (try f.expectOp(value, .int)).int);
}

test "a terminal expression arm retains calls before either kind of return" {
    inline for (.{ "error.Bad", "2" }, .{ Inst.Tag.ret_err_value, Inst.Tag.ret_node }) |value, tag| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const f = try Fixture.init(arena.allocator(), "fn sink() void {} fn select(x: u8) error{Bad}!u8 { return switch (x) { 0 => x, else => { sink(); return " ++ value ++ "; } }; }");
        const sw = try decode(arena.allocator(), f.zir, f.index, 63);
        const arm = sw.fallback;
        try testing.expect(arm.terminal_statements);
        try testing.expectEqual(arm.result, arm.body[arm.body.len - 1].toRef());
        _ = try f.expectOp(arm.result, tag);
        for (arm.body[0 .. arm.body.len - 1]) |step| {
            if (f.zir.instructions.items(.tag)[@backingInt(step)] == .call) break;
        } else return error.MissingCall;
    }
}

test "reject captures, inline, computed labels and missing else" {
    inline for (.{
        "0 => |n| n, else => x",
        "0 => x, else => |n| n",
        "inline 0, 1 => x, else => 2",
        "0 => x, inline else => 2",
        "1 + 2 => x, else => 2",
        "0 => x",
    }) |prongs| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const f = try Fixture.init(arena.allocator(), "fn select(x: u8) u8 { return switch (x) { " ++ prongs ++ " }; }");
        try testing.expectError(error.UnsupportedExpression, decode(arena.allocator(), f.zir, f.index, 63));
    }
}
