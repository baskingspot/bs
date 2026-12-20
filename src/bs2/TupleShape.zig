//! A failed layout can hide an earlier initializer error. Follow only
//! contextual literals and direct declarations in the same file. Never
//! evaluate fields or request another layout while explaining a failure.

const std = @import("std");

const aggregate = @import("aggregate");
const Inst = @import("frontend").Zir.Inst;
const names = @import("names");

const Program = @import("Program.zig");

pub const Omission = struct { site: Inst.Index, assignment: aggregate.Assignment };

pub fn omissions(arena: std.mem.Allocator, p: *const Program, elem: Inst.Ref, operand: Inst.Ref) !?Omission {
    const items = try aggregate.referenceOperands(&p.zir, operand.toIndex() orelse return null) orelse return null;
    const name = p.declName(try p.typeOperand(elem)) catch return null;
    const decl = p.decls.get(name) orelse return null;
    for (items) |item| if (try inspect(arena, p, decl, item, 0)) |issue| return issue;
    return null;
}

fn inspect(arena: std.mem.Allocator, p: *const Program, decl: Program.Decl, operand: Inst.Ref, depth: u32) anyerror!?Omission {
    if (depth == 64 or decl.kind != .@"const" or decl.type_body != null) return null;
    const body = decl.value_body orelse return null;
    const owner = (try p.result(body)).toIndex() orelse return null;
    const site = operand.toIndex() orelse return null;
    if (p.isTupleDecl(owner)) {
        const input = try aggregate.typedInitializer(&p.zir, site) orelse return null;
        if (p.tag(input.ty.toIndex() orelse return null) != .struct_init_field_type) return null;
        const tuple = try aggregate.Tuple.read(&p.zir, owner);
        if (input.operands.len >= tuple.len()) return null;
        const assignment: aggregate.Assignment = .{
            .slots = try arena.alloc(aggregate.Assignment.Slot, tuple.len()),
            .labels = null,
        };
        for (assignment.slots, 0..) |*slot, i| slot.* = if (tuple.field(i).default == .none) .required else .defaulted;
        for (0..input.operands.len) |i| _ = try assignment.claim(i, null);
        return if (assignment.missing() != null) .{ .site = site, .assignment = assignment } else null;
    }
    if (p.tag(owner) != .extended or p.tag(site) != .struct_init) return null;
    const op = p.data(owner).extended.opcode;
    if (op != .struct_decl and op != .union_decl) return null;
    const n = p.zir.extraData(Inst.StructInit, p.data(site).pl_node.payload_index).data.fields_len;
    const input = try aggregate.structInit(&p.zir, site, try arena.alloc(aggregate.InitField, n));
    const ty = input.ty.toIndex() orelse return null;
    if (p.tag(ty) != .array_init_elem_type and p.tag(ty) != .struct_init_field_type) return null;
    for (input.fields) |field| {
        const member = try aggregate.member(&p.zir, owner, field.name) orelse return null;
        const field_type = try p.result(member.payload.body orelse continue);
        const name = p.declName(field_type) catch continue;
        const child = try names.findMember(&p.zir, .file, p.zir.typeDecls(owner), name) orelse continue;
        if (try inspect(arena, p, p.zir.getDeclaration(child), field.operand, depth + 1)) |issue| return issue;
    }
    return null;
}
