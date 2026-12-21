//! Slots are valid only for identical source, logical path and frontend.
//! The locator owns no storage. Resolution borrows the new file and symbol.

const std = @import("std");
const testing = std.testing;

const Diagnostic = @import("diagnostic").Diagnostic;
const Inst = @import("frontend").Zir.Inst;
const namespace = @import("local_namespace");

const Files = @import("Files.zig");
const instance_codec = @import("instance_codec.zig");
const Program = @import("Program.zig");

const Self = @This();

root: u32,
member: ?struct { owner: u32, slot: u32 } = null,

fn save(decl: Files.Decl) ?Self {
    if (decl.decl.kind != .@"const") return null;
    const file = decl.file;
    const p = &file.program;
    const locator: Self = if (decl.enclosing) |e| blk: {
        if (e.source != null or e.factory != null or e.factory_file != null or
            e.factory_parent != null or e.element_owner != null or e.local_record != null) return null;
        const path = after(e.prefix, file.path) orelse return null;
        const name = std.mem.sliceTo(path, ':');
        const root = p.decls.getIndex(name) orelse return null;
        if (@backingInt(e.owner) >= p.zir.instructions.len or namespace.containerIndex(&p.zir, e.owner.toRef()) == null) return null;
        const body = decl.decl.value_body orelse return null;
        if (body.len == 0) return null;
        const index = p.exitTarget(body[body.len - 1], .break_inline) catch return null;
        const members = p.zir.typeDecls(e.owner);
        const slot = std.sort.binarySearch(Inst.Index, members, index, order) orelse return null;
        break :blk .{ .root = @intCast(root), .member = .{ .owner = @backingInt(e.owner), .slot = @intCast(slot) } };
    } else .{ .root = @intCast(p.decls.getIndex(p.zir.nullTerminatedString(decl.decl.name)) orelse return null) };
    const found = locator.base(file, decl.symbol, decl.instance.len) orelse return null;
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

    pub fn capture(arena: std.mem.Allocator, decl: Files.Decl) ?Target {
        const locator = save(decl) orelse return null;
        if (decl.instance.len == 0) return .{ .locator = locator, .arguments = &.{} };
        var buffer: [instance_codec.max_bytes]u8 = undefined;
        const bytes = instance_codec.encode(&buffer, decl.instance) orelse return null;
        return .{ .locator = locator, .arguments = arena.dupe(u8, bytes) catch return null };
    }

    pub fn resolve(t: Target, arena: std.mem.Allocator, file: *const Files.File, symbol: []const u8) ?Files.Decl {
        if (t.arguments.len == 0) return t.locator.base(file, symbol, 0);
        const args = instance_codec.decode(arena, t.arguments) catch return null;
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
        const scope = enclosing(file, locator.root, @fromBackingInt(m.owner), symbol) orelse return null;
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
    if (decl.linkage != .normal or std.mem.findScalar(u8, p.decls.keys()[root], ':') != null) return null;
    var rest = after(symbol, file.symbols[root]) orelse return null;
    var parent: ?Inst.Index = null;
    for (0..64) |_| {
        const owner = namespace.container(&p.zir, decl) orelse return null;
        if (namespace.captures(&p.zir, owner).len != 0) return null;
        if (owner == target) return .{
            .prefix = symbol[0 .. symbol.len - rest.len - 1],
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
        const name = p.zir.nullTerminatedString(decl.name);
        if (std.mem.findScalar(u8, name, ':') != null) return null;
        rest = after(rest, name) orelse return null;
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
    d.enclosing.?.parent = null;
    try testing.expect(save(d) == null);
    d.enclosing.?.parent = outer;
    var factory: Program.Factory = .init(.{ .file = 1 }, inner, &.{}, &.{});
    d.enclosing.?.factory = &factory;
    try testing.expect(save(d) == null);
    d.enclosing.?.factory = null;
    d.enclosing.?.source = bytes;
    try testing.expect(save(d) == null);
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
    var target = Target.capture(a, d).?;
    const result = target.resolve(a, file, d.symbol).?;
    try testing.expectEqual(13, result.instance[0].literal);
    try testing.expect(result.symbol.ptr == d.symbol.ptr);
    var other = file.declaration(0);
    try other.instantiate(a, &.{.{ .literal = 23 }});
    try testing.expect(target.resolve(a, file, other.symbol) == null);
    try testing.expect(target.resolve(a, file, ":generic:99:short") == null);
    var buf: [instance_codec.max_bytes]u8 = undefined;
    target.arguments = instance_codec.encode(&buf, &.{ .{ .literal = 13 }, .fixed }).?;
    try testing.expect(target.resolve(a, file, d.symbol) == null);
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
    const forged: Self = .{ .root = 0, .member = .{ .owner = @backingInt(owner), .slot = 0 } };
    try testing.expect(forged.base(file, d.symbol, 0) == null);
}
