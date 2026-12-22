//! Local container namespaces in successful AstGen output. All slices borrow
//! the ZIR. Instruction identities are local to one lowering of one file.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;
const Inst = Zir.Inst;
const iteration = @import("iteration");
const names = @import("names");

pub const Namespace = struct {
    name: []const u8,
    owner: Inst.Index,
    decls: []const Inst.Index,
    captures: []const Inst.Capture,
};

pub fn structIndex(zir: *const Zir, ref: Inst.Ref) ?Inst.Index {
    const i = ref.toIndex() orelse return null;
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .extended or inst.data.extended.opcode != .struct_decl) return null;
    return i;
}

pub fn ownerIndex(zir: *const Zir, ref: Inst.Ref) ?Inst.Index {
    const i = containerIndex(zir, ref) orelse return null;
    return switch (zir.instructions.items(.data)[@backingInt(i)].extended.opcode) {
        .struct_decl, .union_decl => i,
        else => null,
    };
}

/// Enum members go through tag lookup before namespace lookup.
pub fn localOwner(zir: *const Zir, ref: Inst.Ref) ?Inst.Index {
    const i = containerIndex(zir, ref) orelse return null;
    return if (zir.instructions.items(.data)[@backingInt(i)].extended.opcode == .enum_decl) null else i;
}

/// Reflection accepts every namespace, including types with no layout.
pub fn containerIndex(zir: *const Zir, ref: Inst.Ref) ?Inst.Index {
    const i = ref.toIndex() orelse return null;
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .extended) return null;
    return switch (inst.data.extended.opcode) {
        .struct_decl, .union_decl, .enum_decl, .opaque_decl => i,
        else => null,
    };
}

// Use a declaration-relative site: unrelated edits can renumber every
// instruction and AST node in the file without invalidating the caller.
pub fn localName(zir: *const Zir, arena: Allocator, prefix: []const u8, decl: Inst.Declaration.Unwrapped, func: Inst.Index, owner: Inst.Index) ![]const u8 {
    const scope = switch (decl.kind) {
        .@"test" => "test.",
        .@"const" => "",
        else => return error.UnsupportedExpression,
    };
    const parent = zir.nullTerminatedString(decl.name);
    const op = zir.instructions.items(.data)[@backingInt(owner)].extended.opcode;
    switch (op) {
        inline .struct_decl, .union_decl, .enum_decl, .opaque_decl => |kind| {
            const schema = switch (kind) {
                .struct_decl => zir.getStructDecl(owner),
                .union_decl => zir.getUnionDecl(owner),
                .enum_decl => zir.getEnumDecl(owner),
                .opaque_decl => zir.getOpaqueDecl(owner),
                else => unreachable,
            };
            if (schema.name_strategy == .anon) {
                const suffix = std.mem.cutSuffix(u8, @tagName(kind), "_decl").?;
                const site = @abs(@backingInt(decl.src_node.toOffset(schema.src_node)));
                return arena.print("{s}.{s}{s}__{s}_{d}", .{ prefix, scope, parent, suffix, site });
            }
        },
        .reify_union => {},
        else => unreachable,
    }
    const name = bindingName(zir, zir.getFnInfo(func).body, owner, 0) orelse return error.UnsupportedExpression;
    return arena.print("{s}.{s}{s}.{s}", .{ prefix, scope, parent, name });
}

fn bindingName(zir: *const Zir, body: []const Inst.Index, owner: Inst.Index, depth: u32) ?[]const u8 {
    if (depth >= 64) return null;
    for (body) |step| {
        const inst = zir.instructions.get(@backingInt(step));
        if (inst.tag == .block) {
            const block = zir.extraData(Inst.Block, inst.data.pl_node.payload_index);
            if (bindingName(zir, zir.bodySlice(block.end, block.data.body_len), owner, depth + 1)) |name| return name;
        }
        if (inst.tag != .dbg_var_val) continue;
        const local = inst.data.str_op;
        if (local.operand == owner.toRef()) return local.getStr(zir.*);
    }
    return null;
}

pub fn captures(zir: *const Zir, owner: Inst.Index) []const Inst.Capture {
    return switch (zir.instructions.items(.data)[@backingInt(owner)].extended.opcode) {
        .enum_decl => zir.getEnumDecl(owner).captures,
        .opaque_decl => zir.getOpaqueDecl(owner).captures,
        .union_decl => zir.getUnionDecl(owner).captures,
        .struct_decl => zir.getStructDecl(owner).captures,
        else => unreachable,
    };
}

/// Scan the enclosing body, not the instruction table. An alias can give
/// the same owner another name. Track the enclosing source even without
/// captures: AstGen substitutes trivial refs such as .zero directly.
pub fn binding(zir: *const Zir, i: Inst.Index) ?Namespace {
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .dbg_var_val) return null;
    const local = inst.data.str_op;
    const owner = localOwner(zir, local.operand) orelse return null;
    return .{ .name = local.getStr(zir.*), .owner = owner, .decls = zir.typeDecls(owner), .captures = captures(zir, owner) };
}

/// FieldCall.obj_ptr for S.foo() refers to a .ref of the initializer,
/// not a .decl_ref of S. Match this owner and the call's field name.
pub fn callOwner(zir: *const Zir, obj_ptr: Inst.Ref) ?Inst.Index {
    const i = obj_ptr.toIndex() orelse return null;
    const inst = zir.instructions.get(@backingInt(i));
    if (inst.tag != .ref) return null;
    return structIndex(zir, inst.data.un_tok.operand);
}

/// A qualified type and a method used as a value have the same spelling.
/// Preserve the initializer identity even when several locals name it.
pub fn projection(zir: *const Zir, ref: Inst.Ref) ?struct { owner: Inst.Index, ptr: Inst.Ref, name: []const u8 } {
    const load = zir.instructions.get(@backingInt(ref.toIndex() orelse return null));
    if (load.tag != .field_ptr_load) return null;
    const field = zir.extraData(Inst.Field, load.data.pl_node.payload_index).data;
    const owner = callOwner(zir, field.lhs) orelse return null;
    return .{ .owner = owner, .ptr = field.lhs, .name = zir.nullTerminatedString(field.field_name_start) };
}

/// A qualified access is confined to the explicit owner. A bare name in a
/// local method may still belong to the file if there is no sibling.
pub fn typeMember(zir: *const Zir, ref: Inst.Ref, spaces: []const Namespace, enclosing: ?Inst.Index) !?struct { owner: Inst.Index, decls: []const Inst.Index, index: Inst.Index } {
    if (projection(zir, ref)) |field| {
        for (spaces) |ns| {
            if (ns.owner != field.owner) continue;
            const index = try names.findMember(zir, .checked, ns.decls, field.name) orelse return error.MissingMember;
            return .{ .owner = ns.owner, .decls = ns.decls, .index = index };
        }
        return error.UnknownNamespace;
    }
    const owner = enclosing orelse return null;
    const inst = zir.instructions.get(@backingInt(ref.toIndex() orelse return null));
    if (inst.tag != .decl_val) return null;
    const decls = zir.typeDecls(owner);
    const index = try names.findMember(zir, .checked, decls, inst.data.str_tok.get(zir.*)) orelse return null;
    return .{ .owner = owner, .decls = decls, .index = index };
}

/// Only a direct container initializer owns its name, never an alias or a
/// declaration with the same spelling in another local namespace.
pub fn container(zir: *const Zir, decl: Inst.Declaration.Unwrapped) ?Inst.Index {
    const body = decl.value_body orelse return null;
    if (decl.kind != .@"const" or body.len != 2) return null;
    const last = zir.instructions.get(@backingInt(body[1]));
    if (last.tag != .break_inline or last.data.@"break".operand != body[0].toRef()) return null;
    return containerIndex(zir, body[0].toRef());
}

/// Both arms can introduce a type under the same spelling. An arm that
/// returns an alias introduces none. The caller selects the live arm.
pub fn conditionalOwners(zir: *const Zir, decl: Inst.Declaration.Unwrapped) ?[2]?Inst.Index {
    if (decl.kind != .@"const") return null;
    const body = decl.value_body orelse return null;
    if (body.len == 0) return null;
    const last = zir.instructions.get(@backingInt(body[body.len - 1]));
    if (last.tag != .break_inline) return null;
    const block = last.data.@"break".operand.toIndex() orelse return null;
    const tag = zir.instructions.items(.tag)[@backingInt(block)];
    if (tag != .block and tag != .block_inline) return null;
    const cond = iteration.Branch.read(zir.*, block) catch return null;
    var owners: [2]?Inst.Index = .{ null, null };
    for ([_][]const Inst.Index{ cond.yes, cond.no }, &owners) |arm, *owner| {
        if (arm.len != 2) continue;
        const exit = zir.instructions.get(@backingInt(arm[1]));
        if (exit.tag != .@"break" and exit.tag != .break_inline) continue;
        const br = exit.data.@"break";
        if (br.operand != arm[0].toRef() or zir.extraData(Inst.Break, br.payload_index).data.block_inst != block) continue;
        owner.* = containerIndex(zir, br.operand);
    }
    return if (owners[0] == null and owners[1] == null) null else owners;
}

pub fn siblingDecl(zir: *const Zir, scope: ?names.Container, path: names.Path) !?Inst.Index {
    const ns = scope orelse return null;
    if (path.start != .decl) return null;
    return names.findMember(zir, .file, zir.typeDecls(ns.owner), path.start.decl);
}

/// Search from the innermost container out. Imports and known file names
/// bypass this walk. No result borrows the scratch path.
pub fn lexicalScope(zir: *const Zir, roots: *const names.Declarations, owner: Inst.Index, path: names.Path) !?names.Container {
    if (path.start != .decl or roots.contains(path.start.decl)) return null;
    var stack: [64]Inst.Index = undefined;
    const chain = ancestry(zir, .main_struct_inst, owner, &stack, .lexical) orelse return null;
    var n = chain.len;
    while (n > 0) {
        n -= 1;
        const scope: names.Container = .{ .owner = chain[n], .scope = .file };
        if (try siblingDecl(zir, scope, path) != null) return scope;
    }
    return null;
}

fn beforeOwner(owner: Inst.Index, decl: Inst.Index) bool {
    return @backingInt(decl) < @backingInt(owner);
}

/// AstGen reserves a declaration before lowering its body and finishes it
/// before reserving the next sibling. Only the preceding declaration can
/// contain owner. Verify the candidate: fields can fall between siblings.
fn candidate(decls: []const Inst.Index, owner: Inst.Index) []const Inst.Index {
    const end = std.sort.partitionPoint(Inst.Index, decls, owner, beforeOwner);
    return decls[end -| 1..end];
}

/// Return the path below parent, including owner, in the caller's stack.
/// An exhausted stack cannot prove a path. Only direct declarations are
/// stable symbol components; anonymous fields and arms inherit scope too.
pub fn ancestry(zir: *const Zir, parent: Inst.Index, owner: Inst.Index, stack: []Inst.Index, comptime kind: enum { named, lexical }) ?[]const Inst.Index {
    if (stack.len == 0) return null;
    for (candidate(zir.typeDecls(parent), owner)) |idx| {
        const decl = zir.getDeclaration(idx);
        const children: [2]?Inst.Index = if (container(zir, decl)) |child|
            .{ child, null }
        else if (kind == .lexical) blk: {
            if (method(zir, idx)) |m| {
                const body = zir.getFnInfo(m.function).ret_ty_body;
                if (body.len != 2) continue;
                break :blk .{ containerIndex(zir, body[0].toRef()), null };
            }
            break :blk conditionalOwners(zir, decl) orelse continue;
        } else continue;
        for (children) |item| {
            const child = item orelse continue;
            stack[0] = child;
            if (child == owner) return stack[0..1];
            if (ancestry(zir, child, owner, stack[1..], kind)) |rest| return stack[0 .. rest.len + 1];
        }
    }
    if (kind == .lexical) switch (zir.instructions.items(.data)[@backingInt(parent)].extended.opcode) {
        inline .struct_decl, .union_decl => |op| {
            var fields = if (op == .struct_decl) zir.getStructDecl(parent).iterateFields() else zir.getUnionDecl(parent).iterateFields();
            while (fields.next()) |field| {
                const body = if (op == .struct_decl) field.type_body else field.type_body orelse continue;
                if (fieldAncestry(zir, body, owner, stack)) |chain| return chain;
            }
        },
        else => {},
    };
    return null;
}

// A type literal passed to a field's factory belongs to the surrounding
// declaration. AstGen stores call arguments outside the field body.
fn fieldAncestry(zir: *const Zir, body: []const Inst.Index, owner: Inst.Index, stack: []Inst.Index) ?[]const Inst.Index {
    for (body) |inst| {
        const op = zir.instructions.get(@backingInt(inst));
        switch (op.tag) {
            inline .call, .field_call => |tag| {
                const call = zir.extraData(if (tag == .call) Inst.Call else Inst.FieldCall, op.data.pl_node.payload_index);
                const n = call.data.flags.args_len;
                if (n == 0) continue;
                const args = zir.bodySlice(call.end + n, zir.extra[call.end + n - 1] - n);
                if (fieldAncestry(zir, args, owner, stack)) |chain| return chain;
            },
            else => {
                const child = containerIndex(zir, inst.toRef()) orelse continue;
                stack[0] = child;
                if (child == owner) return stack[0..1];
                if (ancestry(zir, child, owner, stack[1..], .lexical)) |rest| return stack[0 .. rest.len + 1];
            },
        }
    }
    return null;
}

pub fn containerPath(zir: *const Zir, inst: Inst.Index, parts: *[64][]const u8) !struct { parent: Inst.Index, names: []const []const u8 } {
    var stack: [parts.len]Inst.Index = undefined;
    const chain = ancestry(zir, .main_struct_inst, inst, &stack, .named) orelse return error.UnknownNamespace;
    var parent: Inst.Index = .main_struct_inst;
    for (chain, 0..) |child, i| {
        const name = declaringName(zir, zir.typeDecls(parent), child) orelse return error.UnknownNamespace;
        parts[i] = zir.nullTerminatedString(name);
        if (std.mem.findScalar(u8, parts[i], ':') != null) return error.UnsupportedName;
        parent = child;
    }
    return .{
        .parent = if (chain.len > 1) chain[chain.len - 2] else .main_struct_inst,
        .names = parts[0..chain.len],
    };
}

/// AstGen captures the declaration name in `const T = struct { n: u8 =
/// @sizeOf(T) }`. A declaration capture needs no runtime environment, but
/// only the declaration that introduced this exact type can mean self.
pub fn capturedSelf(zir: *const Zir, decls: []const Inst.Index, owner: Inst.Index, slot: u16) bool {
    const cap = captures(zir, owner)[slot].unwrap();
    const name = switch (cap) {
        .decl_val, .decl_ref => |name| name,
        else => return false,
    };
    return declaringName(zir, decls, owner) == name;
}

/// A default in an inline payload can capture the union's own name through
/// its parent. Check both the declaration and the exact field instruction.
pub fn payloadOwner(zir: *const Zir, decls: []const Inst.Index, record: Inst.Index, slot: u16) ?Inst.Index {
    const cap = captures(zir, record)[slot].unwrap();
    if (cap != .nested) return null;
    for (decls) |index| {
        const decl = zir.getDeclaration(index);
        const owner = container(zir, decl) orelse continue;
        if (zir.instructions.items(.data)[@backingInt(owner)].extended.opcode != .union_decl) continue;
        const u = zir.getUnionDecl(owner);
        if (cap.nested >= u.captures.len) continue;
        const parent = u.captures[cap.nested].unwrap();
        if (parent != .decl_val or parent.decl_val != decl.name) continue;
        var fields = u.iterateFields();
        while (fields.next()) |field| if (field.type_body) |body| {
            if (body.len == 2 and body[0] == record) return owner;
        };
    }
    return null;
}

pub fn declaringName(zir: *const Zir, decls: []const Inst.Index, owner: Inst.Index) ?Zir.NullTerminatedString {
    for (candidate(decls, owner)) |index| {
        const decl = zir.getDeclaration(index);
        if (container(zir, decl) == owner) return decl.name;
    }
    return null;
}

/// A selected type can use its declaration's name for a self reference,
/// even when there is no unconditional symbol path to that type.
pub fn lexicalName(zir: *const Zir, decls: []const Inst.Index, owner: Inst.Index) ?Zir.NullTerminatedString {
    if (declaringName(zir, decls, owner)) |name| return name;
    for (candidate(decls, owner)) |idx| {
        const decl = zir.getDeclaration(idx);
        const arms = conditionalOwners(zir, decl) orelse continue;
        if (arms[0] == owner or arms[1] == owner) return decl.name;
    }
    return null;
}

pub const Method = struct {
    name: []const u8,
    function: Inst.Index,
    decl: Inst.Declaration.Unwrapped,
};

/// Given an entry in Namespace.decls, return the function definition, if
/// any. Anchor comparisons at the full definition, including the body.
pub fn method(zir: *const Zir, i: Inst.Index) ?Method {
    var decl = zir.getDeclaration(i);
    if (decl.kind != .@"const" or decl.linkage == .@"extern") return null;
    const body = decl.value_body.?;
    const last = zir.instructions.get(@backingInt(body[body.len - 1]));
    if (last.tag != .break_inline) return null;
    const function = last.data.@"break".operand.toIndex() orelse return null;
    const inst = zir.instructions.get(@backingInt(function));
    switch (inst.tag) {
        .func, .func_inferred, .func_fancy => {},
        else => return null,
    }
    if (zir.getFnInfo(function).body.len == 0) return null;
    decl.src_node = inst.data.pl_node.src_node.toAbsolute(decl.src_node);
    return .{ .name = zir.nullTerminatedString(decl.name), .function = function, .decl = decl };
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

fn testBody(zir: *const Zir) []const Inst.Index {
    const decl = zir.getStructDecl(.main_struct_inst).decls[0];
    const body = zir.getDeclaration(decl).value_body.?;
    const last = zir.instructions.get(@backingInt(body[body.len - 1]));
    return zir.getFnInfo(last.data.@"break".operand.toIndex().?).body;
}

test "a declaration owns both literal arms but never the type behind an alias" {
    var zir = try lower(
        \\const Outer = struct {
        \\    const State = if (flag) enum { yes } else enum { no };
        \\    const Other = if (flag) State else enum { other };
        \\    const Alias = if (flag) State else Other;
        \\};
        \\const flag = true;
    );
    defer zir.deinit(testing.allocator);
    const outer = zir.getDeclaration(zir.typeDecls(.main_struct_inst)[0]).value_body.?[0];
    const decls = zir.typeDecls(outer);
    const arms = conditionalOwners(&zir, zir.getDeclaration(decls[0])).?;
    var parts: [64][]const u8 = undefined;
    for (arms, [_][]const u8{ "yes", "no" }) |arm, label| {
        const owner = arm.?;
        try testing.expectEqualStrings(label, zir.nullTerminatedString(zir.getEnumDecl(owner).field_names[0]));
        try testing.expectEqual(zir.getDeclaration(decls[0]).name, lexicalName(&zir, decls, owner));
        try testing.expect(lexicalName(&zir, decls[1..], owner) == null);
        const scope = (try lexicalScope(&zir, &.empty, owner, .decl("State"))).?;
        try testing.expectEqual(outer, scope.owner);
        try testing.expectEqual(decls[0], (try siblingDecl(&zir, scope, .decl("State"))).?);
        try testing.expectError(error.UnknownNamespace, containerPath(&zir, owner, &parts));
    }
    const other = conditionalOwners(&zir, zir.getDeclaration(decls[1])).?;
    try testing.expect(other[0] == null and other[1] != null);
    try testing.expect(conditionalOwners(&zir, zir.getDeclaration(decls[2])) == null);
}

test "anonymous field types inherit lexical scope without a symbol component" {
    var zir = try lower(
        \\const Outer = struct {
        \\    const Byte = u8;
        \\    const Record = union { value: struct { number: Byte } };
        \\    const Alias = Record;
        \\};
    );
    defer zir.deinit(testing.allocator);
    const outer = zir.getDeclaration(zir.typeDecls(.main_struct_inst)[0]).value_body.?[0];
    const record = zir.getDeclaration(zir.typeDecls(outer)[1]).value_body.?[0];
    var fields = zir.getUnionDecl(record).iterateFields();
    const payload = fields.next().?.type_body.?[0];
    var stack: [3]Inst.Index = undefined;
    try testing.expect(ancestry(&zir, .main_struct_inst, payload, stack[0..2], .lexical) == null);
    try testing.expectEqualSlices(Inst.Index, &.{ outer, record, payload }, ancestry(&zir, .main_struct_inst, payload, &stack, .lexical).?);
    try testing.expectEqual(outer, (try lexicalScope(&zir, &.empty, payload, .decl("Byte"))).?.owner);
    try testing.expect(try lexicalScope(&zir, &.empty, payload, .decl("Missing")) == null);
    var parts: [64][]const u8 = undefined;
    try testing.expectError(error.UnknownNamespace, containerPath(&zir, payload, &parts));
    const path = try containerPath(&zir, record, &parts);
    try testing.expectEqual(outer, path.parent);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "Outer", "Record" }), path.names);
}

test "anonymous sites keep their test scope and stay distinct across unrelated edits" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const body = "test \"local types\" { const v = .{ .a = struct {}, .b = struct {}, .c = union { x: u8 }, .d = enum { x } }; _ = v; }";
    const kinds = [_][]const u8{ "struct", "struct", "union", "enum" };
    var before: [kinds.len][]const u8 = undefined;
    for ([_][:0]const u8{ body, "const pad = 123; " ++ body }, 0..) |src, edit| {
        var zir = try lower(src);
        defer zir.deinit(testing.allocator);
        const decl = zir.getDeclaration(zir.typeDecls(.main_struct_inst)[edit]);
        const steps = decl.value_body.?;
        const func = zir.instructions.get(@backingInt(steps[steps.len - 1])).data.@"break".operand.toIndex().?;
        var n: usize = 0;
        for (zir.getFnInfo(func).body) |i| {
            const owner = containerIndex(&zir, i.toRef()) orelse continue;
            const name = try localName(&zir, arena.allocator(), "a.b", decl, func, owner);
            const prefix = try arena.allocator().print("a.b.test.local types__{s}_", .{kinds[n]});
            try testing.expectStringStartsWith(name, prefix);
            _ = try std.fmt.parseInt(u32, name[prefix.len..], 10);
            if (edit == 0) before[n] = name else try testing.expectEqualStrings(before[n], name);
            n += 1;
        }
        try testing.expectEqual(kinds.len, n);
    }
    try testing.expect(!std.mem.eql(u8, before[0], before[1]));
}

test "qualified and bare type names stay with the selected owner" {
    var zir = try lower(
        \\test {
        \\    const A = struct { const T = struct {}; };
        \\    const B = struct { const T = struct { n: u8 = @sizeOf(T) }; const Alias = T; };
        \\    _ = A;
        \\    _ = B.T;
        \\}
    );
    defer zir.deinit(testing.allocator);
    var spaces: [2]Namespace = undefined;
    var n: usize = 0;
    var ref: Inst.Ref = .none;
    for (testBody(&zir)) |i| {
        if (binding(&zir, i)) |ns| {
            spaces[n] = ns;
            n += 1;
        }
        if (projection(&zir, i.toRef()) != null) ref = i.toRef();
    }
    try testing.expectEqual(2, n);
    const a, const b = spaces;
    const ty = container(&zir, zir.getDeclaration(b.decls[0])).?;
    try testing.expect(capturedSelf(&zir, b.decls, ty, 0));
    try testing.expect(!capturedSelf(&zir, a.decls, ty, 0));
    try testing.expectEqual(b.decls[0], (try typeMember(&zir, ref, &spaces, a.owner)).?.index);
    try testing.expectError(error.UnknownNamespace, typeMember(&zir, ref, spaces[0..1], a.owner));
    const bare = zir.getDeclaration(b.decls[1]).value_body.?[0].toRef();
    try testing.expectEqual(b.decls[0], (try typeMember(&zir, bare, &spaces, b.owner)).?.index);
    try testing.expect(try typeMember(&zir, bare, &spaces, null) == null);
    spaces[1].decls = &.{ b.decls[0], b.decls[0] };
    try testing.expectError(error.DuplicateName, typeMember(&zir, ref, &spaces, a.owner));
    spaces[1].decls = &.{};
    try testing.expectError(error.MissingMember, typeMember(&zir, ref, &spaces, a.owner));
}

test "same member spelling, distinct owners, alias and non-namespace calls" {
    var zir = try lower(
        \\test "calls" {
        \\    const S = struct { const n = 1; fn foo() !void {} };
        \\    const T = struct { pub fn foo() u8 { return 2; } };
        \\    const Alias = S;
        \\    _ = T.foo();
        \\    try Alias.foo();
        \\    try S.foo();
        \\    Global.foo();
        \\}
        \\const Global = struct { fn foo() void {} };
    );
    defer zir.deinit(testing.allocator);
    var spaces: [3]Namespace = undefined;
    var count: usize = 0;
    var calls: usize = 0;
    for (testBody(&zir)) |i| {
        if (binding(&zir, i)) |ns| {
            spaces[count] = ns;
            count += 1;
        }
        const inst = zir.instructions.get(@backingInt(i));
        if (inst.tag != .field_call) continue;
        try testing.expectEqual(3, count);
        const call = zir.extraData(Inst.FieldCall, inst.data.pl_node.payload_index).data;
        try testing.expectEqualStrings("foo", zir.nullTerminatedString(call.field_name_start));
        const expected: ?Inst.Index = switch (calls) {
            0 => spaces[1].owner,
            1, 2 => spaces[0].owner,
            else => null,
        };
        try testing.expectEqual(expected, callOwner(&zir, call.obj_ptr));
        calls += 1;
    }
    try testing.expectEqual(4, calls);
    try testing.expectEqualStrings("S", spaces[0].name);
    try testing.expectEqualStrings("Alias", spaces[2].name);
    try testing.expectEqual(spaces[0].owner, spaces[2].owner);
    try testing.expect(spaces[0].owner != spaces[1].owner);
    try testing.expectEqual(0, spaces[0].captures.len);
    try testing.expect(method(&zir, spaces[0].decls[0]) == null);
    const a = method(&zir, spaces[0].decls[1]).?;
    const b = method(&zir, spaces[1].decls[0]).?;
    try testing.expectEqualStrings("foo", a.name);
    try testing.expectEqualStrings(a.name, b.name);
    try testing.expect(a.function != b.function);
    try testing.expect(zir.getFnInfo(a.function).inferred_error_set);
    try testing.expect(b.decl.is_pub);
    try testing.expectEqual(Inst.Ref.u8_type, zir.getFnInfo(b.function).ret_ty_ref);
}

test "body edit changes the nested declaration hash but not the prototype" {
    const prefix = "test { const S = struct { fn foo() u8 { return ";
    const suffix = "; } }; _ = S.foo(); }";
    var before = try lower(prefix ++ "1" ++ suffix);
    defer before.deinit(testing.allocator);
    var after = try lower(prefix ++ "2" ++ suffix);
    defer after.deinit(testing.allocator);
    const a = firstNamespace(&before).decls[0];
    const b = firstNamespace(&after).decls[0];
    const foo = method(&before, a).?;
    try testing.expect(foo.decl.src_node != before.getDeclaration(a).src_node);
    try testing.expectEqual(before.getAssociatedSrcHash(foo.function), after.getAssociatedSrcHash(method(&after, b).?.function));
    try testing.expect(!std.mem.eql(u8, &before.getAssociatedSrcHash(a).?, &after.getAssociatedSrcHash(b).?));
}

fn firstNamespace(zir: *const Zir) Namespace {
    for (testBody(zir)) |i| if (binding(zir, i)) |ns| return ns;
    unreachable;
}

test "capture references the enclosing initializer, not a file declaration" {
    var zir = try lower(
        \\test {
        \\    const n = 42;
        \\    const S = struct { fn foo() u8 { return n; } };
        \\    _ = S.foo();
        \\}
    );
    defer zir.deinit(testing.allocator);
    const ns = firstNamespace(&zir);
    try testing.expectEqual(1, ns.captures.len);
    const foo = method(&zir, ns.decls[0]).?;
    const body = zir.getFnInfo(foo.function).body;
    const ret = zir.instructions.get(@backingInt(body[body.len - 1]));
    try testing.expectEqual(Inst.Tag.ret_node, ret.tag);
    const value = zir.instructions.get(@backingInt(ret.data.un_node.operand.toIndex().?));
    try testing.expectEqual(Inst.Tag.extended, value.tag);
    try testing.expectEqual(Inst.Extended.closure_get, value.data.extended.opcode);
    for (testBody(&zir)) |i| {
        const inst = zir.instructions.get(@backingInt(i));
        if (inst.tag != .dbg_var_val) continue;
        try testing.expectEqualStrings("n", inst.data.str_op.getStr(zir));
        const capture = ns.captures[value.data.extended.small].unwrap();
        try testing.expectEqual(inst.data.str_op.operand, capture.instruction.toRef());
        return;
    }
    return error.MissingLocal;
}

test "outer constant edit changes the method result even without a closure slot" {
    const suffix = "; const S = struct { fn foo() u8 { return n; } }; _ = S.foo(); }";
    var before = try lower("test { const n = 0" ++ suffix);
    defer before.deinit(testing.allocator);
    var after = try lower("test { const n = 1" ++ suffix);
    defer after.deinit(testing.allocator);
    const a = firstNamespace(&before);
    const b = firstNamespace(&after);
    try testing.expectEqual(before.getAssociatedSrcHash(a.decls[0]), after.getAssociatedSrcHash(b.decls[0]));
    for ([_]*const Zir{ &before, &after }, [_]Namespace{ a, b }, [_]Inst.Ref{ .zero, .one }) |zir, ns, expected| {
        try testing.expectEqual(0, ns.captures.len);
        const foo = method(zir, ns.decls[0]).?;
        const body = zir.getFnInfo(foo.function).body;
        const ret = zir.instructions.get(@backingInt(body[body.len - 1]));
        try testing.expectEqual(Inst.Tag.ret_node, ret.tag);
        try testing.expectEqual(expected, ret.data.un_node.operand);
    }
}
