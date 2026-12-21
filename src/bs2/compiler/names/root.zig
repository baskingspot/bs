//! Paths and lexical bindings in successful AstGen output. Look up the
//! declaration before deciding whether it names a type, value or function.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;
const Inst = Zir.Inst;

pub const Declarations = std.array_hash_map.String(Inst.Declaration.Unwrapped);
pub const Scope = enum { file, local, checked };
pub const Container = struct { owner: Inst.Index, scope: Scope };

/// Zig 0.17 abbreviates a repeated type when the extra occurrences save
/// at least twenty bytes. The caller counts occurrences by type identity.
pub const Abbreviations = struct {
    const labels = [_][]const u8{ "T", "U", "V", "W", "X", "Y", "Z" };
    definitions: [labels.len][]const u8 = undefined,
    count: usize = 0,

    pub fn choose(a: *Abbreviations, arena: Allocator, name: []const u8, occurrences: usize) ![]const u8 {
        if (occurrences < 2 or (name.len - 1) * (occurrences - 1) < 20 or a.count == labels.len) return name;
        const label = labels[a.count];
        a.definitions[a.count] = try arena.print("{s} = {s}", .{ label, name });
        a.count += 1;
        return label;
    }
};

test "comparison abbreviates in display order at the saving threshold" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var a: Abbreviations = .{};
    const name = "01234567890123456789";
    try testing.expectEqualStrings(name, try a.choose(arena.allocator(), name, 2));
    try testing.expectEqualStrings("T", try a.choose(arena.allocator(), name ++ "b", 2));
    try testing.expectEqualStrings("U", try a.choose(arena.allocator(), "comptime_int", 3));
    try testing.expectEqualStrings("U = comptime_int", a.definitions[1]);
}

/// File indices and sibling instructions belong to this lowering only. Replay
/// looks up the spelling again, since edits can move either declaration.
pub const Binding = union(enum) { file: usize, sibling: Inst.Index, missing };

pub fn lookup(zir: *const Zir, roots: *const Declarations, enclosing: ?Container, name: []const u8) !Binding {
    if (enclosing) |ns| {
        if (try findMember(zir, ns.scope, zir.typeDecls(ns.owner), name)) |index| return .{ .sibling = index };
    }
    return .{ .file = roots.getIndex(name) orelse return .missing };
}

pub fn findMember(zir: *const Zir, scope: Scope, decls: []const Inst.Index, name: []const u8) !?Inst.Index {
    var found: ?Inst.Index = null;
    const data = zir.instructions.items(.data);
    for (decls) |idx| {
        // A lookup needs only the header and name, not the five body slices
        // getDeclaration constructs for every sibling on every lookup.
        const header = zir.extraData(Inst.Declaration, data[@backingInt(idx)].declaration.payload_index);
        const flags: Inst.Declaration.Flags = @bitCast([2]u32{ header.data.flags_0, header.data.flags_1 });
        const kind = flags.id.kind();
        // Queue.reach checks files; Sema checks reached local and factory scopes.
        if ((scope != .file and flags.id.linkage() == .@"export") or (scope == .local and kind == .@"comptime")) return error.UnsupportedDeclaration;
        if (kind != .@"const" and kind != .@"var") continue;
        const start = zir.extra[header.end];
        if (name.len != 0 and zir.string_bytes[start] != name[0]) continue;
        if (!std.mem.eql(u8, zir.nullTerminatedString(@fromBackingInt(start)), name)) continue;
        if (found != null) return error.DuplicateName;
        found = idx;
    }
    return found;
}

/// @hasDecl tests public visibility even inside the declaring file.
pub fn hasDecl(zir: *const Zir, roots: *const Declarations, owner: Inst.Index, name: []const u8) !bool {
    if (owner == .main_struct_inst) return (roots.get(name) orelse return false).is_pub;
    const index = try findMember(zir, .file, zir.typeDecls(owner), name) orelse return false;
    return zir.getDeclaration(index).is_pub;
}

pub const Path = struct {
    start: union(enum) { decl: []const u8, import: []const u8 },
    fields: []const []const u8,
    // An explicit @This().member must not fall back to a file declaration
    // when an edit removes the member but leaves the method unchanged.
    explicit_container: bool,

    pub fn init(start: @FieldType(Path, "start"), fields: []const []const u8) Path {
        return .{ .start = start, .fields = fields, .explicit_container = false };
    }

    pub fn decl(name: []const u8) Path {
        return .init(.{ .decl = name }, &.{});
    }

    /// Replay needs the original spelling even after the source ZIR is gone.
    pub fn clone(path: Path, arena: Allocator) !Path {
        const fields = try arena.alloc([]const u8, path.fields.len);
        for (fields, path.fields) |*dst, src| dst.* = try arena.dupe(u8, src);
        return .{ .fields = fields, .explicit_container = path.explicit_container, .start = switch (path.start) {
            .decl => |name| .{ .decl = try arena.dupe(u8, name) },
            .import => |name| .{ .import = try arena.dupe(u8, name) },
        } };
    }
};

pub const max_fields = 32;

pub fn inferredCall(zir: *const Zir, index: Inst.Index) error{UnsupportedSignature}!struct { callee: Inst.Index, argument: ?[]const Inst.Index } {
    const inst = zir.instructions.get(@backingInt(index));
    if (inst.tag != .call) return error.UnsupportedSignature;
    const call = zir.extraData(Inst.Call, inst.data.pl_node.payload_index);
    const callee = call.data.callee.toIndex() orelse return error.UnsupportedSignature;
    if (zir.instructions.items(.tag)[@backingInt(callee)] != .decl_literal_no_coerce) return error.UnsupportedSignature;
    return .{ .callee = callee, .argument = switch (call.data.flags.args_len) {
        0 => null,
        1 => (try setCall(zir, index)).argument,
        else => return error.UnsupportedSignature,
    } };
}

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
    if (tags[@backingInt(index)] == .merge_error_sets) {
        const pos = std.mem.findScalar(Inst.Index, body, index) orelse return error.UnsupportedSignature;
        for (body[0..pos]) |step| switch (tags[@backingInt(step)]) {
            .import, .ref, .decl_ref, .field_ptr, .field_ptr_load, .decl_val, .error_set_decl, .merge_error_sets => {},
            else => return error.UnsupportedSignature,
        };
        return body[pos + 1 ..];
    }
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
            .extended => if (pos != 0 or zir.instructions.items(.data)[@backingInt(i)].extended.opcode != .closure_get) return error.UnsupportedSignature,
            else => return error.UnsupportedSignature,
        }
    }
    return error.UnsupportedSignature;
}

/// AstGen uses the same reference for @This() and a local alias of it.
pub fn isThis(zir: *const Zir, ref: Inst.Ref) bool {
    const i = ref.toIndex() orelse return false;
    const inst = zir.instructions.get(@backingInt(i));
    return inst.tag == .extended and inst.data.extended.opcode == .this;
}

/// Pass a field_call's obj_ptr and decoded field_name, or a name ref
/// and null. Fields borrow the tail of scratch in source order. Strings
/// borrow the ZIR and the supplied field_name.
pub fn read(zir: *const Zir, ref: Inst.Ref, field_name: ?[]const u8, scratch: [][]const u8) error{ ExpectedName, NameTooDeep }!Path {
    const path = try readLexical(zir, ref, field_name, scratch);
    if (path.explicit_container) return error.ExpectedName;
    return path;
}

pub fn selectedMember(zir: *const Zir, root: Inst.Ref, selected: []const u8, member: []const u8, scratch: [][]const u8) !Path {
    if (scratch.len == 0) return error.NameTooDeep;
    const base = try read(zir, root, selected, scratch[0 .. scratch.len - 1]);
    if (std.mem.findScalar(u8, member, ':') != null) return error.ExpectedName;
    scratch[scratch.len - 1] = member;
    return .init(base.start, scratch[scratch.len - base.fields.len - 1 ..]);
}

pub fn readLexical(zir: *const Zir, ref: Inst.Ref, field_name: ?[]const u8, scratch: [][]const u8) error{ ExpectedName, NameTooDeep }!Path {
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
                return .init(.{ .decl = name }, scratch[pos..]);
            },
            .import => {
                const imp = zir.extraData(Inst.Import, inst.data.pl_tok.payload_index).data;
                return .init(.{ .import = zir.nullTerminatedString(imp.path) }, scratch[pos..]);
            },
            .ref => {
                current = inst.data.un_tok.operand;
                if (pos + 1 == scratch.len and isThis(zir, current)) {
                    return .{ .start = .{ .decl = scratch[pos] }, .fields = &.{}, .explicit_container = true };
                }
                const base = current.toIndex() orelse return error.ExpectedName;
                switch (zir.instructions.items(.tag)[@backingInt(base)]) {
                    .import => {},
                    // AstGen takes a ref to a local alias's initializer for
                    // member access. A bare &name is still an address.
                    .decl_val, .field_ptr_load => if (pos == scratch.len) return error.ExpectedName,
                    else => return error.ExpectedName,
                }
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

pub fn factoryName(arena: Allocator, prefix: []const u8, name: []const u8, args: []const []const u8) ![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    try out.writer.print("{s}.{s}(", .{ prefix, name });
    for (args, 0..) |arg, n| {
        if (n != 0) try out.writer.writeByte(',');
        try out.writer.writeAll(arg);
    }
    try out.writer.writeByte(')');
    return out.written();
}

test "factory arguments keep their own paths in parameter order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const name = try factoryName(arena.allocator(), "lib.math", "Pair", &.{ "root.Point", "other.Tag" });
    try testing.expectEqualStrings("lib.math.Pair(root.Point,other.Tag)", name);
}

/// A declaration and a bare prototype use the same source spelling, even
/// when the runtime signature has dropped all the comptime parameters.
pub const Function = struct {
    pub const Param = struct { ty: []const u8, is_comptime: bool, is_noalias: bool };
    params: []const Param,
    variadic: bool,
    convention: ?[]const u8,
    incoming_stack_alignment: ?u64 = null,
    inferred_from: ?[]const u8 = null,
    result: []const u8,

    pub fn pointerPrefix(arena: Allocator, alignment: ?std.mem.Alignment) ![]const u8 {
        const a = alignment orelse return "*const ";
        return arena.print("*align({d}) const ", .{a.toByteUnits()});
    }

    pub fn spell(f: Function, arena: Allocator) ![]const u8 {
        var out: Io.Writer.Allocating = .init(arena);
        const w = &out.writer;
        try w.writeAll("fn (");
        for (f.params, 0..) |param, n| {
            if (n != 0) try w.writeAll(", ");
            if (param.is_comptime) try w.writeAll("comptime ");
            if (param.is_noalias) try w.writeAll("noalias ");
            try w.writeAll(param.ty);
        }
        if (f.variadic) try w.writeAll(if (f.params.len == 0) "..." else ", ...");
        try w.writeAll(") ");
        if (f.convention) |cc| {
            if (f.incoming_stack_alignment) |alignment| {
                try w.print("callconv(.{{ .{s} = .{{ .incoming_stack_alignment = {d} }} }}) ", .{ if (std.mem.eql(u8, cc, "c")) "x86_64_sysv" else cc, alignment });
            } else if (std.mem.eql(u8, cc, "x86_64_win")) {
                try w.writeAll("callconv(.{ .x86_64_win = .{ .incoming_stack_alignment = null } }) ");
            } else try w.print("callconv(.{f}) ", .{std.zig.fmtId(cc)});
        }
        if (f.inferred_from) |path| try w.print("@typeInfo(@typeInfo(@TypeOf({s})).@\"fn\".return_type.?).error_union.error_set!", .{path});
        try w.writeAll(f.result);
        return out.written();
    }
};

test "function type spelling keeps the source of the inferred error set" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f: Function = .{
        .params = &.{.{ .ty = "u16", .is_comptime = true, .is_noalias = false }},
        .variadic = false,
        .convention = null,
        .inferred_from = "pkg.Reader.next",
        .result = "bool",
    };
    try testing.expectEqualStrings("fn (comptime u16) @typeInfo(@typeInfo(@TypeOf(pkg.Reader.next)).@\"fn\".return_type.?).error_union.error_set!bool", try f.spell(arena.allocator()));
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

test "a bare name stays in the current container until a file declaration is selected" {
    var zir = try lower(
        \\const base = u8;
        \\const Box = struct {
        \\    const Word = base;
        \\    comptime {}
        \\};
    );
    defer zir.deinit(testing.allocator);
    var roots: Declarations = .empty;
    defer roots.deinit(testing.allocator);
    for (zir.getStructDecl(.main_struct_inst).decls) |i| {
        const decl = zir.getDeclaration(i);
        try roots.put(testing.allocator, zir.nullTerminatedString(decl.name), decl);
    }
    const owner = initializer(&zir, 1).toIndex().?;
    const word = zir.getStructDecl(owner).decls[0];
    for ([_]Scope{ .file, .checked }) |scope| {
        const ns: Container = .{ .owner = owner, .scope = scope };
        try testing.expectEqual(word, (try lookup(&zir, &roots, ns, "Word")).sibling);
        try testing.expectEqual(0, (try lookup(&zir, &roots, ns, "base")).file);
        try testing.expect(try lookup(&zir, &roots, ns, "absent") == .missing);
    }
    try testing.expect(try lookup(&zir, &roots, null, "Word") == .missing);
    try testing.expectError(error.UnsupportedDeclaration, lookup(&zir, &roots, .{ .owner = owner, .scope = .local }, "Word"));
    try testing.expectError(error.DuplicateName, findMember(&zir, .file, &.{ word, word }, "Word"));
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
