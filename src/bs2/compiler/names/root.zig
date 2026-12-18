//! Syntactic paths in successful AstGen output. Only Sema can tell
//! whether a declaration names a namespace or a runtime value.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;
const Inst = Zir.Inst;

pub const Path = struct {
    start: union(enum) { decl: []const u8, import: []const u8 },
    fields: []const []const u8,

    pub fn decl(name: []const u8) Path {
        return .{ .start = .{ .decl = name }, .fields = &.{} };
    }

    /// Replay needs the original spelling even after the source ZIR is gone.
    pub fn clone(path: Path, arena: Allocator) !Path {
        const fields = try arena.alloc([]const u8, path.fields.len);
        for (fields, path.fields) |*dst, src| dst.* = try arena.dupe(u8, src);
        return .{ .fields = fields, .start = switch (path.start) {
            .decl => |name| .{ .decl = try arena.dupe(u8, name) },
            .import => |name| .{ .import = try arena.dupe(u8, name) },
        } };
    }
};

pub const max_fields = 32;

pub fn setCall(zir: *const Zir, index: Inst.Index) error{UnsupportedSignature}!struct { callee: Inst.Ref, field: ?[]const u8, argument: []const Inst.Index } {
    const inst = zir.instructions.get(@backingInt(index));
    const callee, const field, const start = switch (inst.tag) {
        .call => blk: {
            const call = zir.extraData(Inst.Call, inst.data.pl_node.payload_index);
            if (call.data.flags.args_len != 1) return error.UnsupportedSignature;
            break :blk .{ call.data.callee, @as(?[]const u8, null), call.end };
        },
        .field_call => blk: {
            const call = zir.extraData(Inst.FieldCall, inst.data.pl_node.payload_index);
            if (call.data.flags.args_len != 1) return error.UnsupportedSignature;
            break :blk .{ call.data.obj_ptr, zir.nullTerminatedString(call.data.field_name_start), call.end };
        },
        else => return error.UnsupportedSignature,
    };
    return .{ .callee = callee, .field = field, .argument = zir.bodySlice(start + 1, zir.extra[start] - 1) };
}

/// Consume exactly the explicit set before an error union's payload. Leave
/// computed types to a resolver that can evaluate their effects.
pub fn setPrefix(zir: *const Zir, body: []const Inst.Index, ref: Inst.Ref) error{UnsupportedSignature}![]const Inst.Index {
    if (ref == .anyerror_type) return body;
    const index = ref.toIndex() orelse return error.UnsupportedSignature;
    const tags = zir.instructions.items(.tag);
    if (tags[@backingInt(index)] == .call or tags[@backingInt(index)] == .field_call) {
        const pos = std.mem.findScalar(Inst.Index, body, index) orelse return error.UnsupportedSignature;
        if (pos < 2 or tags[@backingInt(body[pos - 1])] != .dbg_stmt) return error.UnsupportedSignature;
        if ((try setCall(zir, index)).callee != body[pos - 2].toRef()) return error.UnsupportedSignature;
        for (body[0 .. pos - 1]) |step| switch (tags[@backingInt(step)]) {
            .decl_val, .decl_ref, .import, .ref, .field_ptr => {},
            else => return error.UnsupportedSignature,
        };
        return body[pos + 1 ..];
    }
    for (body, 0..) |i, pos| {
        if (i == index) return switch (tags[@backingInt(i)]) {
            .decl_val, .error_set_decl => if (pos == 0) body[1..] else error.UnsupportedSignature,
            .field_ptr_load => body[pos + 1 ..],
            else => error.UnsupportedSignature,
        };
        switch (tags[@backingInt(i)]) {
            .import, .ref, .decl_ref, .field_ptr => {},
            else => return error.UnsupportedSignature,
        }
    }
    return error.UnsupportedSignature;
}

/// Pass a field_call's obj_ptr and decoded field_name, or a name ref
/// and null. Fields borrow the tail of scratch in source order. Strings
/// borrow the ZIR and the supplied field_name.
pub fn read(zir: *const Zir, ref: Inst.Ref, field_name: ?[]const u8, scratch: [][]const u8) error{ ExpectedName, NameTooDeep }!Path {
    var pos = scratch.len;
    if (field_name) |name| {
        if (pos == 0) return error.NameTooDeep;
        if (std.mem.findScalar(u8, name, ':') != null) return error.ExpectedName;
        pos -= 1;
        scratch[pos] = name;
    }
    var current = ref;
    while (current.toIndex()) |i| {
        const inst = zir.instructions.get(@backingInt(i));
        switch (inst.tag) {
            .decl_val, .decl_ref => {
                const name = inst.data.str_tok.get(zir.*);
                // A quoted source name must not alias an internal method key.
                if (std.mem.findScalar(u8, name, ':') != null) return error.ExpectedName;
                return .{ .start = .{ .decl = name }, .fields = scratch[pos..] };
            },
            .import => {
                const imp = zir.extraData(Inst.Import, inst.data.pl_tok.payload_index).data;
                return .{ .start = .{ .import = zir.nullTerminatedString(imp.path) }, .fields = scratch[pos..] };
            },
            .ref => {
                current = inst.data.un_tok.operand;
                const base = current.toIndex() orelse return error.ExpectedName;
                if (zir.instructions.items(.tag)[@backingInt(base)] != .import) return error.ExpectedName;
            },
            .field_ptr, .field_ptr_load => {
                if (pos == 0) return error.NameTooDeep;
                pos -= 1;
                const field = zir.extraData(Inst.Field, inst.data.pl_node.payload_index).data;
                scratch[pos] = zir.nullTerminatedString(field.field_name_start);
                if (std.mem.findScalar(u8, scratch[pos], ':') != null) return error.ExpectedName;
                current = field.lhs;
            },
            else => return error.ExpectedName,
        }
    }
    return error.ExpectedName;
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

fn initializer(zir: *const Zir, index: usize) Inst.Ref {
    const decl = zir.getStructDecl(.main_struct_inst).decls[index];
    const body = zir.getDeclaration(decl).value_body.?;
    return zir.instructions.items(.data)[@backingInt(body[body.len - 1])].@"break".operand;
}

test "Zig 0.17.1 import and declaration aliases preserve quoted segments" {
    var zir = try lower(
        \\pub const testing = @import("testing.zig");
        \\const @"my std" = @import("std");
        \\const alias = @"my std";
        \\const check = @"my std".testing.@"expect.true";
    );
    defer zir.deinit(testing.allocator);
    var scratch: [2][]const u8 = undefined;
    const imp = try read(&zir, initializer(&zir, 0), null, &.{});
    try testing.expectEqualStrings("testing.zig", imp.start.import);
    const alias = try read(&zir, initializer(&zir, 2), null, &.{});
    try testing.expectEqualStrings("my std", alias.start.decl);
    try testing.expectEqual(0, alias.fields.len);
    const check = initializer(&zir, 3);
    try testing.expectError(error.NameTooDeep, read(&zir, check, null, scratch[0..1]));
    const path = try read(&zir, check, null, &scratch);
    try testing.expectEqualStrings("my std", path.start.decl);
    try testing.expectEqualStrings("testing", path.fields[0]);
    try testing.expectEqualStrings("expect.true", path.fields[1]);
}

test "direct import calls include the final field in the depth limit" {
    var zir = try lower(
        \\const check = @import("std").testing.expect(true);
        \\const direct = @import("testing.zig").expect(false);
    );
    defer zir.deinit(testing.allocator);
    var scratch: [2][]const u8 = undefined;
    for (0..2) |i| {
        const inst = zir.instructions.get(@backingInt(initializer(&zir, i).toIndex().?));
        try testing.expectEqual(.field_call, inst.tag);
        const call = zir.extraData(Inst.FieldCall, inst.data.pl_node.payload_index).data;
        const name = zir.nullTerminatedString(call.field_name_start);
        try testing.expectError(error.NameTooDeep, read(&zir, call.obj_ptr, name, scratch[0 .. 1 - i]));
        const path = try read(&zir, call.obj_ptr, name, &scratch);
        try testing.expectEqualStrings(if (i == 0) "std" else "testing.zig", path.start.import);
        try testing.expectEqual(2 - i, path.fields.len);
        if (i == 0) try testing.expectEqualStrings("testing", path.fields[0]);
        try testing.expectEqualStrings("expect", path.fields[1 - i]);
    }
}

test "computed expressions and parameter receivers are not paths" {
    var zir = try lower(
        \\fn make() void {}
        \\const computed = make().testing;
        \\const literal = true;
        \\fn run(receiver: u8) void { receiver.expect(); }
    );
    defer zir.deinit(testing.allocator);
    var scratch: [2][]const u8 = undefined;
    for (1..3) |i| try testing.expectError(error.ExpectedName, read(&zir, initializer(&zir, i), null, &scratch));
    for (zir.instructions.items(.tag), zir.instructions.items(.data)) |tag, data| {
        if (tag != .field_call) continue;
        const call = zir.extraData(Inst.FieldCall, data.pl_node.payload_index).data;
        return testing.expectError(error.ExpectedName, read(&zir, call.obj_ptr, zir.nullTerminatedString(call.field_name_start), &scratch));
    }
    return error.MissingFieldCall;
}
