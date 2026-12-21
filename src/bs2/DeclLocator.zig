//! Slots are valid only for identical source, logical path and frontend.
//! The locator owns no storage. Resolution borrows the new file and symbol.

const std = @import("std");
const testing = std.testing;

const Diagnostic = @import("diagnostic").Diagnostic;
const Inst = @import("frontend").Zir.Inst;
const import_path = @import("import_path");
const namespace = @import("local_namespace");

const Files = @import("Files.zig");
const instance_codec = @import("instance_codec.zig");
const Receiver = instance_codec.Receiver;
const Program = @import("Program.zig");

const Self = @This();

root: u32,
member: ?struct { owner: u32, slot: u32, has_parent: bool, has_file: bool } = null,

fn save(decl: Files.Decl) ?Self {
    return locate(decl, null);
}

fn locate(decl: Files.Decl, receiver: ?Program.Enclosing) ?Self {
    if (decl.decl.kind != .@"const") return null;
    const file = decl.file;
    const p = &file.program;
    const locator: Self = if (decl.enclosing) |e| blk: {
        if ((e.factory_file != null and e.factory_file != file) or e.factory_parent != null or e.element_owner != null or e.local_record != null) return null;
        const root = if (receiver) |scope| scope.factory.?.origin.file else named: {
            if (e.source != null or e.factory != null) return null;
            const path = after(e.prefix, file.path) orelse return null;
            const name = path[0 .. std.mem.findAny(u8, path, ":.") orelse path.len];
            break :named p.decls.getIndex(name) orelse return null;
        };
        if (@backingInt(e.owner) >= p.zir.instructions.len or namespace.containerIndex(&p.zir, e.owner.toRef()) == null) return null;
        const body = decl.decl.value_body orelse return null;
        if (body.len == 0) return null;
        const index = p.exitTarget(body[body.len - 1], .break_inline) catch return null;
        const members = p.zir.typeDecls(e.owner);
        const slot = std.sort.binarySearch(Inst.Index, members, index, order) orelse return null;
        break :blk .{ .root = @intCast(root), .member = .{
            .owner = @backingInt(e.owner),
            .slot = @intCast(slot),
            .has_parent = e.parent != null,
            .has_file = e.factory_file != null,
        } };
    } else .{ .root = @intCast(p.decls.getIndex(p.zir.nullTerminatedString(decl.decl.name)) orelse return null) };
    const found = locator.bind(file, decl.symbol, decl.instance.len, receiver) orelse return null;
    if (decl.enclosing) |e| {
        const scope = found.enclosing.?;
        if (scope.parent != e.parent or !std.mem.eql(u8, scope.prefix, e.prefix)) return null;
    }
    if (!std.meta.eql(found.decl, decl.decl)) return null;
    return locator;
}

/// The symbol alone cannot reconstruct an instance. Keep only arguments
/// whose value and type have no dependence on the old snapshot.
pub const Target = struct {
    locator: Self,
    arguments: []const u8,

    pub fn capture(arena: std.mem.Allocator, files: *const Files, decl: Files.Decl) ?Target {
        var buffer: [instance_codec.max_bytes]u8 = undefined;
        if (decl.enclosing) |e| if (e.factory) |f| {
            if (decl.instance.len != 0 or e.factory_file != decl.file or f.origin != .file or f.scope != .checked) return null;
            const record = f.record orelse return null;
            const owner = record.factory orelse return null;
            const kind: Receiver = if (owner == f) .direct else if (owner.scope == .local) .local_copy else .checked_copy;
            const bytes = kind.encodeArgs(&buffer, f.args, files) orelse return null;
            const scope = factoryScope(arena, decl.file, f.origin.file, f.args, kind, decl.symbol) orelse return null;
            if (!std.mem.eql(u8, e.source orelse return null, scope.source.?)) return null;
            if (!matches(f, scope.factory.?)) return null;
            const locator = locate(decl, scope) orelse return null;
            return .{ .locator = locator, .arguments = arena.dupe(u8, bytes) catch return null };
        };
        const locator = save(decl) orelse return null;
        if (decl.instance.len == 0) return .{ .locator = locator, .arguments = &.{} };
        const bytes = instance_codec.encode(&buffer, decl.instance, files) orelse return null;
        return .{ .locator = locator, .arguments = arena.dupe(u8, bytes) catch return null };
    }

    pub fn resolve(t: Target, arena: std.mem.Allocator, files: *const Files, file: *const Files.File, symbol: []const u8) ?Files.Decl {
        if (t.arguments.len == 0) return t.locator.base(file, symbol, 0);
        if (std.enums.fromInt(Receiver, t.arguments[0])) |kind| {
            const args = instance_codec.decode(arena, t.arguments[1..], files) catch return null;
            if (!Receiver.closed(args)) return null;
            const scope = factoryScope(arena, file, t.locator.root, args, kind, symbol) orelse return null;
            return t.locator.bind(file, symbol, 0, scope);
        }
        const args = instance_codec.decode(arena, t.arguments, files) catch return null;
        if (args.len == 0) return null;
        var result = t.locator.base(file, symbol, args.len) orelse return null;
        result.instantiate(arena, args) catch return null;
        if (!std.mem.eql(u8, result.symbol, symbol)) return null;
        // The argument arena lasts through discovery, but the linker's key
        // must live as long as the committed snapshot.
        result.symbol = symbol;
        return result;
    }
};

fn base(locator: Self, file: *const Files.File, key: []const u8, arity: usize) ?Files.Decl {
    return locator.bind(file, key, arity, null);
}

fn bind(locator: Self, file: *const Files.File, key: []const u8, arity: usize, receiver: ?Program.Enclosing) ?Files.Decl {
    const symbol = if (arity == 0) key else blk: {
        const rest = std.mem.cutPrefix(u8, key, ":generic:") orelse return null;
        const size, const text = std.mem.cutScalar(u8, rest, ':') orelse return null;
        const n = std.fmt.parseUnsigned(usize, size, 10) catch return null;
        if (n >= text.len) return null;
        break :blk text[0..n];
    };
    const p = &file.program;
    if (locator.root >= p.decls.count()) return null;
    var result = file.declaration(locator.root);
    if (locator.member) |m| {
        var scope = receiver orelse enclosing(file, locator.root, @fromBackingInt(m.owner), symbol) orelse return null;
        if (receiver != null and (!m.has_file or m.owner != @backingInt(scope.owner))) return null;
        // A receiver can carry a qualified type name without a lookup parent.
        // Preserve that distinction even when the lexical parent is known.
        if (m.has_parent and scope.parent == null) return null;
        if (!m.has_parent) scope.parent = null;
        if (m.has_file) scope.factory_file = file;
        const members = p.zir.typeDecls(scope.owner);
        if (m.slot >= members.len) return null;
        const method = namespace.method(&p.zir, members[m.slot]) orelse return null;
        if (method.decl.linkage != .normal or std.mem.findScalar(u8, method.name, ':') != null) return null;
        if (!std.mem.eql(u8, method.name, symbol[scope.prefix.len + 1 ..])) return null;
        result.decl = method.decl;
        result.enclosing = scope;
    } else if (!std.mem.eql(u8, result.symbol, symbol)) return null;
    if (p.tree.nodeTag(result.decl.src_node) != .fn_decl) return null;
    const func = (p.result(result.decl.value_body orelse return null) catch return null).toIndex() orelse return null;
    if (Program.generic.hasGenericParameters(p.zir, func) != (arity != 0)) return null;
    if (arity != 0 and p.zir.getFnInfo(func).total_params_len != arity) return null;
    result.symbol = symbol;
    return result;
}

// Recompute the layout without a resolver. A source-stable factory can
// otherwise carry a field whose type depends on the application.
fn factoryScope(arena: std.mem.Allocator, file: *const Files.File, root: usize, args: []const Program.Argument, kind: Receiver, symbol: []const u8) ?Program.Enclosing {
    const p = &file.program;
    if (import_path.stdRelative(file.path) == null or root >= p.decls.count()) return null;
    var parent = file.declaration(root);
    if (parent.decl.linkage != .normal or p.tree.nodeTag(parent.decl.src_node) != .fn_decl) return null;
    const func = (p.result(parent.decl.value_body orelse return null) catch return null).toIndex() orelse return null;
    const info = p.zir.getFnInfo(func);
    if (args.len != info.total_params_len or args.len > info.param_body.len) return null;
    parent.instantiate(arena, args) catch return null;
    const prefix, _ = std.mem.cutScalarLast(u8, symbol, ':') orelse return null;
    if (!std.mem.eql(u8, prefix, parent.symbol)) return null;
    const owner = arena.create(Program.Factory) catch return null;
    owner.* = (p.returnedStruct(root, args) catch return null) orelse return null;
    if (kind != .local_copy) owner.scope = .checked;
    const record = owner.layout(arena, p) catch return null;
    for (record.fields) |field| switch (field.ty) {
        inline .scalar, .optional => |s| if (s != .integer) return null,
        .slice => |s| if (s.elem != .scalar or s.elem.scalar != .integer) return null,
        else => return null,
    };
    const f = if (kind == .direct) owner else copy: {
        const checked = arena.create(Program.Factory) catch return null;
        checked.* = owner.*;
        checked.scope = .checked;
        break :copy checked;
    };
    return .{ .source = parent.source(), .prefix = prefix, .owner = f.owner, .factory = f, .factory_file = file };
}

fn matches(f: *const Program.Factory, rebuilt: *const Program.Factory) bool {
    const record = f.record.?;
    const fresh = rebuilt.record.?;
    // The lookup scope may be a checked copy of the layout owner.
    for ([_]*const Program.Factory{ f, record.factory.? }, [_]*const Program.Factory{ rebuilt, fresh.factory.? }) |old, new| {
        var expected = new.*;
        expected.record = record;
        if (!std.meta.eql(old.*, expected)) return false;
    }
    var expected = fresh.*;
    expected.factory = record.factory;
    expected.fields = record.fields;
    if (!std.meta.eql(record.*, expected) or record.fields.len != fresh.fields.len) return false;
    for (record.fields, fresh.fields) |old, new| if (!std.meta.eql(old, new)) return false;
    return true;
}

fn after(path: []const u8, prefix: []const u8) ?[]const u8 {
    if (path.len <= prefix.len or path[prefix.len] != ':' or !std.mem.startsWith(u8, path, prefix)) return null;
    return path[prefix.len + 1 ..];
}

fn order(a: Inst.Index, b: Inst.Index) std.math.Order {
    return std.math.order(@backingInt(a), @backingInt(b));
}

// Never dereference the recorded owner. AstGen reserves each declaration
// before its body, so only the predecessor can contain the requested owner.
fn enclosing(file: *const Files.File, root: usize, target: Inst.Index, symbol: []const u8) ?Program.Enclosing {
    const p = &file.program;
    var decl = p.decls.values()[root];
    if (decl.linkage != .normal) return null;
    const prefix, _ = std.mem.cutScalarLast(u8, symbol, ':') orelse return null;
    const path = after(prefix, file.path) orelse return null;
    // Namespace lookups join names with ':', record names with '.'.
    const separator: u8 = if (std.mem.findScalar(u8, path, ':') != null) ':' else '.';
    var names = std.mem.splitScalar(u8, path, separator);
    var parent: ?Inst.Index = null;
    for (0..64) |_| {
        const name = names.next() orelse return null;
        if (std.mem.findScalar(u8, name, '.') != null or !std.mem.eql(u8, name, p.zir.nullTerminatedString(decl.name))) return null;
        const owner = namespace.container(&p.zir, decl) orelse return null;
        if (namespace.captures(&p.zir, owner).len != 0) return null;
        if (owner == target and names.next() != null) return null;
        if (owner == target) return .{
            .prefix = prefix,
            .source = null,
            .factory = null,
            .owner = owner,
            .parent = parent,
        };
        const members = p.zir.typeDecls(owner);
        const end = std.sort.lowerBound(Inst.Index, members, target, order);
        if (end == 0) return null;
        decl = p.zir.getDeclaration(members[end - 1]);
        if (decl.kind != .@"const") return null;
        parent = owner;
    }
    return null;
}

fn parse(files: *Files, arena: std.mem.Allocator, bytes: [:0]const u8) !*const Files.File {
    var failure: ?Diagnostic = null;
    try files.enqueue(arena, "std:lib.zig");
    try files.observe(testing.allocator, arena, .{ .bytes = bytes }, &.empty, .{ .first = &failure });
    try testing.expect(failure == null);
    return files.by_path.values()[0];
}

test "DeclLocator rebinds file functions and nested methods across parses" {
    const bytes =
        \\pub fn run(n: u32) u32 { return n; }
        \\pub const Outer = struct {
        \\    pub fn run() void {}
        \\    pub const Inner = struct { pub fn run() u32 { return 42; } };
        \\};
    ;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var old: Files = .empty;
    defer old.releaseExcept(testing.allocator, &.empty);
    var fresh: Files = .empty;
    defer fresh.releaseExcept(testing.allocator, &.empty);
    const a = try parse(&old, arena.allocator(), bytes);
    const b = try parse(&fresh, arena.allocator(), bytes);
    const run = save(a.declaration(0)).?;
    const symbol = "std:lib.zig:run";
    const rebound = run.base(b, symbol, 0).?;
    try testing.expect(rebound.file == b and rebound.symbol.ptr == symbol.ptr);
    try testing.expectEqual(b.declaration(0).decl, rebound.decl);
    const z = &a.program.zir;
    const outer = namespace.container(z, a.declaration(1).decl).?;
    const direct = namespace.method(z, z.typeDecls(outer)[0]).?;
    var sibling: Files.Decl = .init(a, direct.decl, "std:lib.zig:Outer:run");
    sibling.enclosing = .{ .source = null, .factory = null, .prefix = a.symbols[1], .owner = outer };
    const first = save(sibling).?.base(b, sibling.symbol, 0).?;
    try testing.expectEqualStrings("pub fn run() void {}", first.source());
    try testing.expect(first.enclosing.?.parent == null);
    const inner = namespace.container(z, z.getDeclaration(z.typeDecls(outer)[1])).?;
    const method = namespace.method(z, z.typeDecls(inner)[0]).?;
    const prefix = "std:lib.zig:Outer:Inner";
    var d: Files.Decl = .init(a, method.decl, prefix ++ ":run");
    d.enclosing = .{ .source = null, .factory = null, .prefix = prefix, .owner = inner, .parent = outer };
    const saved = save(d).?;
    const copy = saved.base(b, d.symbol, 0).?;
    try testing.expectEqualStrings("pub fn run() u32 { return 42; }", copy.source());
    try testing.expectEqual(outer, copy.enclosing.?.parent.?);
    try testing.expect(copy.enclosing.?.prefix.ptr == d.symbol.ptr);
    try testing.expect(saved.base(b, "std:lib.zig:Outer:run", 0) == null);
    var bad = saved;
    bad.member.?.owner = std.math.maxInt(u32);
    try testing.expect(bad.base(b, d.symbol, 0) == null);
    bad = saved;
    bad.member.?.slot = 1;
    try testing.expect(bad.base(b, d.symbol, 0) == null);
    bad.root = 2;
    try testing.expect(bad.base(b, d.symbol, 0) == null);
    d.enclosing.?.parent = inner;
    try testing.expect(save(d) == null);
    d.enclosing.?.parent = null;
    try testing.expect(save(d).?.base(b, d.symbol, 0).?.enclosing.?.parent == null);
    d.enclosing.?.parent = outer;
    d.enclosing.?.factory_file = a;
    const bound = save(d).?.base(b, d.symbol, 0).?;
    try testing.expect(bound.enclosing.?.factory_file == b);
    try testing.expectEqual(outer, bound.enclosing.?.parent.?);
    d.enclosing.?.factory_file = b;
    try testing.expect(save(d) == null);
    d.enclosing.?.factory_file = null;
    var factory: Program.Factory = .init(.{ .file = 1 }, inner, &.{}, &.{});
    d.enclosing.?.factory = &factory;
    try testing.expect(save(d) == null);
    d.enclosing.?.factory = null;
    d.enclosing.?.source = bytes;
    try testing.expect(save(d) == null);
}

test "DeclLocator checks each dotted receiver component against the defining container" {
    const bytes =
        \\const Header = struct {
        \\    const Table = struct {
        \\        const Entry = enum { a, fn find() u8 { return 7; } };
        \\        const Alias = Entry;
        \\    };
        \\};
    ;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var old: Files = .empty;
    defer old.releaseExcept(testing.allocator, &.empty);
    var fresh: Files = .empty;
    defer fresh.releaseExcept(testing.allocator, &.empty);
    const a = try parse(&old, arena.allocator(), bytes);
    const b = try parse(&fresh, arena.allocator(), bytes);
    const z = &a.program.zir;
    const header = namespace.container(z, a.declaration(0).decl).?;
    const table = namespace.container(z, z.getDeclaration(z.typeDecls(header)[0])).?;
    const entry = namespace.container(z, z.getDeclaration(z.typeDecls(table)[0])).?;
    const method = namespace.method(z, z.typeDecls(entry)[0]).?;
    const prefix = "std:lib.zig:Header.Table.Entry";
    var d: Files.Decl = .init(a, method.decl, prefix ++ ":find");
    d.enclosing = .{ .source = null, .factory = null, .prefix = prefix, .owner = entry };
    const saved = Target.capture(arena.allocator(), &old, d).?;
    const copy = saved.resolve(arena.allocator(), &fresh, b, d.symbol).?;
    try testing.expect(copy.file == b and copy.enclosing.?.parent == null);
    try testing.expectEqualStrings(prefix, copy.enclosing.?.prefix);
    try testing.expectEqualStrings("fn find() u8 { return 7; }", copy.source());
    for ([_][]const u8{
        "std:other.zig:Header.Table.Entry:find",
        "std:lib.zig:Header.Entry:find",
        "std:lib.zig:Header.Table.Alias:find",
        "std:lib.zig:Header.Table.Entry.More:find",
        "std:lib.zig:Header:Table.Entry:find",
        "std:lib.zig:Header.Table.Entry.find",
    }) |bad| try testing.expect(saved.resolve(arena.allocator(), &fresh, b, bad) == null);
}

test "DeclLocator misses non-functions, synthetic symbols and generic declarations" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var files: Files = .empty;
    defer files.releaseExcept(testing.allocator, &.empty);
    const file = try parse(&files, arena.allocator(),
        \\const value = 1;
        \\fn generic(comptime T: type) T { return undefined; }
        \\fn any(x: anytype) void { _ = x; }
        \\fn plain() void {}
    );
    for (0..3) |i| {
        const d = file.declaration(i);
        try testing.expect(save(d) == null);
        const forged: Self = .{ .root = @intCast(i) };
        try testing.expect(forged.base(file, d.symbol, 0) == null);
    }
    var d = file.declaration(3);
    d.instance = &.{.fixed};
    try testing.expect(save(d) == null);
    d.instance = &.{};
    d.symbol = ":synthetic";
    try testing.expect(save(d) == null);
}

test "DeclLocator rejects mismatched instance keys and arities" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var files: Files = .empty;
    defer files.releaseExcept(testing.allocator, &.empty);
    const file = try parse(&files, a, "fn n(comptime x: u8) u8 { return x; }");
    var d = file.declaration(0);
    try d.instantiate(a, &.{.{ .literal = 13 }});
    var target = Target.capture(a, &files, d).?;
    const result = target.resolve(a, &files, file, d.symbol).?;
    try testing.expectEqual(13, result.instance[0].literal);
    try testing.expect(result.symbol.ptr == d.symbol.ptr);
    var other = file.declaration(0);
    try other.instantiate(a, &.{.{ .literal = 23 }});
    try testing.expect(target.resolve(a, &files, file, other.symbol) == null);
    try testing.expect(target.resolve(a, &files, file, ":generic:99:short") == null);
    var buf: [instance_codec.max_bytes]u8 = undefined;
    target.arguments = instance_codec.encode(&buf, &.{ .{ .literal = 13 }, .fixed }, &files).?;
    try testing.expect(target.resolve(a, &files, file, d.symbol) == null);
}

test "DeclLocator verifies the receiver layout even with a matching factory symbol" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var files: Files = .empty;
    defer files.releaseExcept(testing.allocator, &.empty);
    const file = try parse(&files, a,
        \\fn Make(comptime T: type) type {
        \\    return struct { value: T, fn read(self: *@This()) T { return self.value; } };
        \\}
    );
    const args = &[_]Program.Argument{.{ .type_arg = .{ .ref = .u8_type } }};
    var parent = file.declaration(0);
    try parent.instantiate(a, args);
    const symbol = try a.print("{s}:read", .{parent.symbol});
    var owner = (try file.program.returnedStruct(0, args)).?;
    const z = &file.program.zir;
    const method = namespace.method(z, z.typeDecls(owner.owner)[0]).?;
    var d: Files.Decl = .init(file, method.decl, symbol);
    var record = (try owner.layout(a, &file.program)).*;
    owner.record = &record;
    var checked = owner;
    checked.scope = .checked;
    d.enclosing = .{ .owner = owner.owner, .factory = &checked, .factory_file = file, .prefix = parent.symbol, .source = parent.source() };
    const saved = Target.capture(a, &files, d).?;
    const copy = saved.resolve(a, &files, file, symbol).?.enclosing.?.factory.?;
    try testing.expect(copy.scope == .checked and copy.record.?.factory.?.scope == .local);
    try testing.expect(saved.resolve(a, &files, file, "wrong:read") == null);
    owner.scope = .checked;
    d.enclosing.?.factory = &owner;
    const direct = Target.capture(a, &files, d).?;
    const rebound = direct.resolve(a, &files, file, symbol).?.enclosing.?.factory.?;
    try testing.expect(rebound.record.?.factory == rebound);
    const fields = try a.dupe(Program.Record.Field, record.fields);
    record.fields = fields;
    fields[0].offset += 1;
    try testing.expect(Target.capture(a, &files, d) == null);
}

test "DeclLocator does not infer a named owner from a captured factory result" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var files: Files = .empty;
    defer files.releaseExcept(testing.allocator, &.empty);
    const file = try parse(&files, arena.allocator(),
        \\fn Make(comptime n: u32) type {
        \\    return struct { fn run() u32 { return n; } };
        \\}
    );
    const p = &file.program;
    const func = (try p.result(file.declaration(0).decl.value_body.?)).toIndex().?;
    const owner = p.returnedContainer(p.zir.getFnInfo(func), .struct_decl).?;
    try testing.expect(namespace.captures(&p.zir, owner).len != 0);
    const method = namespace.method(&p.zir, p.zir.typeDecls(owner)[0]).?;
    var d: Files.Decl = .init(file, method.decl, "std:lib.zig:Make:run");
    d.enclosing = .{ .source = null, .factory = null, .prefix = file.symbols[0], .owner = owner };
    try testing.expect(save(d) == null);
    const forged: Self = .{ .root = 0, .member = .{ .owner = @backingInt(owner), .slot = 0, .has_parent = false, .has_file = false } };
    try testing.expect(forged.base(file, d.symbol, 0) == null);
}
