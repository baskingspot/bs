//! A live demand can be compared without reconstructing its namespace. The
//! caller guards the ordered library sources, root observations and quota.

const std = @import("std");
const Cache = std.Build.Cache;

const Diagnostic = @import("diagnostic").Diagnostic;
const Inst = @import("frontend").Zir.Inst;
const import_path = @import("import_path");
const namespace = @import("local_namespace");
const Int = @import("types").Int;

const Locator = @import("DeclLocator.zig");
const Files = @import("Files.zig");
const codec = @import("instance_codec.zig");
const Program = @import("Program.zig");

pub fn key(files: *const Files, decl: Files.Decl, scratch: std.mem.Allocator) ?Cache.BinDigest {
    const file = decl.file;
    if (import_path.stdRelative(file.path) == null) return null;
    const index = files.by_path.getIndex(file.path) orelse return null;
    if (index >= files.observed or files.by_path.values()[index] != file) return null;
    var h: Cache.HashHelper = .{};
    h.addBytes(file.path);
    h.addBytes(decl.symbol);
    const target = Locator.Target.capture(scratch, files, decl);
    h.add(target != null);
    if (target) |t| {
        h.add(t.locator.root);
        h.add(t.locator.member != null);
        if (t.locator.member) |m| {
            h.add(m.owner);
            h.add(m.slot);
            h.add(m.has_parent);
            h.add(m.has_file);
        }
        h.addBytes(t.arguments);
    } else {
        const p = &file.program;
        if (decl.decl.linkage != .normal or p.tree.nodeTag(decl.decl.src_node) != .fn_decl) return null;
        h.add(decl.enclosing != null);
        if (decl.enclosing) |e| {
            if (e.parent != null or e.factory_parent != null or e.local_record != null or e.element_owner != null) return null;
            const body = decl.decl.value_body orelse return null;
            const member = p.exitTarget(body[body.len - 1], .break_inline) catch return null;
            if (std.mem.findScalar(@TypeOf(member), p.zir.typeDecls(e.owner), member) == null) return null;
            const method = namespace.method(&p.zir, member) orelse return null;
            if (!std.meta.eql(method.decl, decl.decl)) return null;
            h.add(@backingInt(member));
            h.add(@backingInt(e.owner));
            h.addBytes(e.prefix);
            h.add(e.factory != null);
            if (e.factory) |f| {
                // Only a direct file factory with a closed receiver layout.
                if (e.factory_file != file or f.origin != .file or f.owner != e.owner or f.scope != .checked or
                    f.parent != null or f.members.count() != 0 or f.selected or f.scratch_receiver or
                    f.nominal != null or f.pointee != null or f.optional_element != null or f.field_scope != null) return null;
                if (!std.mem.eql(u8, e.source orelse return null, file.declaration(f.origin.file).source())) return null;
                h.add(f.origin.file);
                h.add(f.params.len);
                for (f.params) |param| h.add(@backingInt(param));
                if (!arguments(&h, files, f.args)) return null;
                h.add(f.record != null);
                if (f.record) |r| {
                    if (r.inst != e.owner or !std.mem.eql(u8, r.file, file.path)) return null;
                    // Method lookup checks the scope on a copy. Guard the
                    // layout owner's scope and require identical bindings.
                    const owner = r.factory orelse return null;
                    h.add(owner == f);
                    if (owner != f) {
                        h.add(owner.scope);
                        var layout = owner.*;
                        layout.scope = f.scope;
                        if (!std.meta.eql(layout, f.*)) return null;
                    }
                    if (!receiver(&h, files, r)) return null;
                }
            } else {
                // A switch-selected file container need not have a direct
                // declaration path. Its owner index is stable under the guard.
                if (e.source != null or e.factory_file != null or namespace.captures(&p.zir, e.owner).len != 0) return null;
            }
        } else {
            const slot = p.decls.getIndex(p.zir.nullTerminatedString(decl.decl.name)) orelse return null;
            if (!std.meta.eql(file.declaration(slot).decl, decl.decl)) return null;
            h.add(slot);
        }
        if (!arguments(&h, files, decl.instance)) return null;
    }
    return h.peekBin();
}

// A resolver can supply field types from another file. Only accept nested
// records that Program itself indexed in a guarded library file.
fn receiver(h: *Cache.HashHelper, files: *const Files, r: *const Program.Record) bool {
    if (r.projected or r.reified != null or r.tuple_schema != null) return false;
    h.addBytes(r.name);
    h.addBytes(r.literal);
    h.add(@backingInt(r.baseline));
    h.add(r.kind);
    h.add(r.layout.size);
    h.add(r.layout.alignment);
    h.add(r.fields.len);
    for (r.fields) |field| {
        h.addBytes(field.name);
        h.add(field.offset);
        h.addOptional(field.alignment);
        h.add(field.fixed);
        h.add(field.empty_slice_default);
        h.addOptional(field.factory_pointer_writable);
        h.add(field.default_body != null);
        if (field.default_body) |body| h.addBytes(std.mem.sliceAsBytes(body));
        h.add(std.meta.activeTag(field.ty));
        switch (field.ty) {
            .record => |child| {
                if (!child.fileOwned() or import_path.stdRelative(child.file) == null) return false;
                const index = files.by_path.getIndex(child.file) orelse return false;
                if (index >= files.observed) return false;
                const p = &files.by_path.values()[index].program;
                if ((p.local_records.types.get(child.inst) orelse return false) != child) return false;
                h.addBytes(child.file);
                h.add(@backingInt(child.inst));
            },
            inline .scalar, .optional => |s| {
                if (s != .integer) return false;
                h.add(@as(i32, @backingInt(s.integer)));
            },
            .slice => |s| {
                h.add(s.writable);
                h.add(s.optional);
                h.addOptional(s.alignment);
                h.add(std.meta.activeTag(s.elem));
                if (s.elem == .incomplete) {
                    // The element identity must name a guarded factory argument.
                    for (r.factory.?.args, 0..) |arg, i| {
                        if (arg != .inline_struct or arg.inline_struct != .declared) continue;
                        const d = arg.inline_struct.declared;
                        if (s.elem.incomplete == &d.file.program.zir.instructions.items(.data)[@backingInt(d.inst)]) {
                            h.add(i);
                            break;
                        }
                    } else return false;
                    continue;
                }
                if (s.elem == .scalar and s.elem.scalar == .integer) {
                    h.add(@as(i32, @backingInt(s.elem.scalar.integer)));
                    continue;
                }
                if (s.elem != .slice or s.elem.slice.child != .integer) return false;
                const inner = s.elem.slice;
                h.add(@as(i32, @backingInt(inner.child.integer)));
                h.add(inner.writable);
                h.add(inner.optional);
                h.addOptional(inner.alignment);
                h.addOptional(inner.sentinel);
            },
            else => return false,
        }
    }
    return true;
}

fn callback(h: *Cache.HashHelper, files: *const Files, cb: *const Program.Argument.Callback) bool {
    if (cb.factory_args != null) return false;
    // The method still owns the body, but its caller can expose a writable
    // pointer to a read-only parameter. Only accept self-contained slots.
    h.add(cb.view != null);
    if (cb.view) |view| {
        if (view.errors != null) return false;
        var buffer: [codec.max_bytes]u8 = undefined;
        h.addBytes(codec.encode(&buffer, &.{.{ .type_arg = view.result orelse return false }}, files) orelse return false);
        h.add(view.params.len);
        for (view.params) |param| {
            const ty = param orelse return false;
            h.add(std.meta.activeTag(ty));
            if (ty != .single_pointer) {
                h.addBytes(codec.encode(&buffer, &.{.{ .type_arg = ty }}, files) orelse return false);
                continue;
            }
            const ptr = ty.single_pointer;
            if (ptr.child != .scalar or ptr.child.scalar != .integer) return false;
            h.add(@as(i32, @backingInt(ptr.child.scalar.integer)));
            h.add(ptr.writable);
            h.add(ptr.is_volatile);
            h.add(ptr.allow_zero);
            h.add(ptr.optional);
            h.addOptional(ptr.alignment);
        }
    }
    const e = cb.local orelse return false;
    if (e.parent != null or e.factory != null or e.factory_file != null or e.factory_parent != null or
        e.local_record != null or e.element_owner != null) return false;
    const index = files.by_path.getIndex(cb.file) orelse return false;
    if (index >= files.observed) return false;
    const p = &files.by_path.values()[index].program;
    const z = &p.zir;
    if (@backingInt(e.owner) >= z.instructions.len or namespace.structIndex(z, e.owner.toRef()) == null or
        namespace.captures(z, e.owner).len != 0 or z.getStructDecl(e.owner).field_names.len != 0) return false;
    const members = z.typeDecls(e.owner);
    if (members.len != 1) return false;
    const method = namespace.method(z, members[0]) orelse return false;
    if (!std.mem.eql(u8, method.name, cb.name)) return false;

    // Even a capture-free method can read an application constant. Reject
    // possible file references except a direct import of the guarded std.
    const tree = &p.tree;
    const node = method.decl.src_node;
    if (tree.nodeTag(node) != .fn_decl) return false;
    h.addBytes(tree.getNodeSource(node));
    var token = tree.firstToken(node);
    const last = tree.lastToken(node);
    while (token <= last) : (token += 1) switch (tree.tokenTag(token)) {
        .builtin => return false,
        .identifier => {
            const name = tree.tokenSlice(token);
            if (name[0] == '@') return false;
            const binding = p.decls.get(name);
            h.add(binding != null);
            if (binding) |decl| {
                if (!p.isImport(name, "std") or p.tag(decl.value_body.?[0]) != .import) return false;
            }
        },
        else => {},
    };
    // AstGen can substitute constants even without ZIR captures. The
    // anonymous symbol identifies a position, not the enclosing body.
    h.addBytes(cb.file);
    h.addBytes(cb.name);
    h.addBytes(e.prefix);
    h.add(@backingInt(e.owner));
    // A runtime callback's atom includes absolute source positions.
    h.add(method.decl.src_line);
    h.add(method.decl.src_column);
    h.addBytes(e.source orelse return false);
    return true;
}

fn arguments(h: *Cache.HashHelper, files: *const Files, args: []const Program.Argument) bool {
    var buffer: [codec.max_bytes]u8 = undefined;
    h.add(args.len);
    for (args) |arg| {
        const encoded = codec.encode(&buffer, &.{arg}, files);
        h.add(encoded != null);
        if (encoded) |bytes| {
            h.addBytes(bytes);
            continue;
        }
        h.add(std.meta.activeTag(arg));
        if (arg == .inline_struct and arg.inline_struct == .declared) {
            const d = arg.inline_struct.declared;
            const i = files.by_path.getIndex(d.file.path) orelse return false;
            if (i >= files.observed or files.by_path.values()[i] != d.file or import_path.stdRelative(d.file.path) == null or d.packed_scope != null) return false;
            if (namespace.captures(&d.file.program.zir, d.inst).len != 0) return false;
            h.addBytes(d.file.path);
            h.add(@backingInt(d.inst));
            continue;
        }
        if (arg == .inferred_single) {
            const p = arg.inferred_single;
            if (p.child != .scalar or p.child.scalar != .integer) return false;
            h.add(@as(i32, @backingInt(p.child.scalar.integer)));
            h.add(p.writable);
            h.add(p.inner_const);
            h.add(p.is_volatile);
            h.add(p.allow_zero);
            h.addOptional(p.alignment);
            h.addOptional(p.array_len);
            h.addOptional(p.array_sentinel);
            h.add(p.optional_slot);
            continue;
        }
        if (arg == .type_arg and arg.type_arg == .pointer) {
            // The codec checks every pointer attribute against its decoding.
            h.addBytes(codec.encode(&buffer, &.{.{ .inferred_pointer = arg.type_arg.pointer }}, files) orelse return false);
            continue;
        }
        if (arg == .function) {
            if (!callback(h, files, arg.function)) return false;
            continue;
        }
        if (arg != .tuple or arg.tuple.len != 1 or arg.tuple[0] != .array_ptr) return false;
        const a = arg.tuple[0].array_ptr;
        if (a.ty.elem != .integer) return false;
        h.add(@as(i32, @backingInt(a.ty.elem.integer)));
        h.add(a.ty.len);
        h.add(a.mode);
        h.addOptional(a.sentinel);
        h.addOptional(a.alignment);
        h.add(a.allow_zero);
    }
    return true;
}

const testing = std.testing;

fn parse(files: *Files, arena: std.mem.Allocator, bytes: [:0]const u8) !*const Files.File {
    var failure: ?Diagnostic = null;
    try files.enqueue(arena, "std:lib.zig");
    try files.observe(testing.allocator, arena, .{ .bytes = bytes }, &.empty, .{ .first = &failure });
    try testing.expect(failure == null);
    return files.by_path.values()[0];
}

test "library input compares tuple array shape even with an unchanged symbol" {
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const a = pool.allocator();
    var files: Files = .empty;
    defer files.releaseExcept(testing.allocator, &.empty);
    const file = try parse(&files, a, "pub fn print(comptime fmt: []const u8, args: anytype) void { _ = fmt; _ = args; }");
    var d = file.declaration(0);
    const array: Program.ArrayInfo = .{
        .ty = try Program.FixedArray.init(try Int.init(.unsigned, 8), 8),
        .mode = .read_only,
        .alignment = null,
        .sentinel = 0,
        .allow_zero = false,
    };
    var fields = [_]Program.Argument.Field{.{ .array_ptr = array }};
    const args = [_]Program.Argument{ .{ .string = .whole("{s}") }, .{ .tuple = &fields } };
    try d.instantiate(a, &args);
    const saved = Locator.Target.capture(a, &files, d).?;
    const restored = saved.resolve(a, &files, file, d.symbol).?;
    try testing.expectEqual(array, restored.instance[1].tuple[0].array_ptr);
    const original = key(&files, d, a).?;
    var variants: [6]Program.ArrayInfo = @splat(array);
    variants[0].ty.len += 1;
    variants[1].ty.elem.integer = try Int.init(.signed, 8);
    variants[2].mode = .writable;
    variants[3].alignment = .@"4";
    variants[4].sentinel = null;
    variants[5].allow_zero = true;
    for (variants) |variant| {
        fields[0].array_ptr = variant;
        try testing.expect(!std.meta.eql(original, key(&files, d, a).?));
    }
    // Non-default pointers still use the comparison-only key.
    try testing.expect(Locator.Target.capture(a, &files, d) == null);
    const fallback = key(&files, d, a).?;
    fields[0].array_ptr.ty.len += 1;
    try testing.expect(!std.meta.eql(fallback, key(&files, d, a).?));
    fields[0] = .{ .indirect = .{ .ref = .none } };
    try testing.expect(key(&files, d, a) == null);
}

test "library input includes file factory captures and refuses local owners" {
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const a = pool.allocator();
    var files: Files = .empty;
    defer files.releaseExcept(testing.allocator, &.empty);
    const file = try parse(&files, a,
        \\pub fn scoped(comptime scope: @EnumLiteral()) type {
        \\    return struct { pub fn read() bool { return scope == .a; } };
        \\}
    );
    var args = [_]Program.Argument{.{ .enum_arg = "a" }};
    var f = (try file.program.returnedStruct(0, &args)).?;
    f.scope = .checked;
    const z = &file.program.zir;
    const method = namespace.method(z, z.typeDecls(f.owner)[0]).?;
    var d: Files.Decl = .init(file, method.decl, "same:read");
    d.enclosing = .{ .owner = f.owner, .factory = &f, .factory_file = file, .prefix = "same", .source = file.declaration(0).source() };
    const first = key(&files, d, a).?;
    args[0] = .{ .enum_arg = "b" };
    try testing.expect(!std.meta.eql(first, key(&files, d, a).?));
    args[0] = .{ .enum_arg = "a" };
    try testing.expectEqual(first, key(&files, d, a).?);
    f.origin = .{ .local = .{ .prefix = "same", .source = d.source() } };
    try testing.expect(key(&files, d, a) == null);
}

test "library input distinguishes receiver layout and slice captures under one method symbol" {
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const a = pool.allocator();
    var files: Files = .empty;
    defer files.releaseExcept(testing.allocator, &.empty);
    const file = try parse(&files, a,
        \\pub fn List(comptime T: type) type {
        \\    return struct { items: []T, capacity: usize, pub fn read() void {} };
        \\}
    );
    const byte = try Int.init(.unsigned, 8);
    var args = [_]Program.Argument{.{ .type_arg = .{ .pointer = try .fromPassing(byte, .slice, null) } }};
    var f = (try file.program.returnedStruct(0, &args)).?;
    f.scope = .checked;
    const z = &file.program.zir;
    const method = namespace.method(z, z.typeDecls(f.owner)[0]).?;
    var d: Files.Decl = .init(file, method.decl, "same:read");
    d.enclosing = .{ .owner = f.owner, .factory = &f, .factory_file = file, .prefix = "same", .source = file.declaration(0).source() };
    var r = (try f.layout(a, &file.program)).*;
    f.record = &r;
    const original = key(&files, d, a).?;
    args[0].type_arg.pointer.attrs.alignment = .@"4";
    try testing.expect(!std.meta.eql(original, key(&files, d, a).?));
    args[0].type_arg.pointer.attrs.alignment = null;
    const fields = try a.dupe(Program.Record.Field, r.fields);
    r.fields = fields;
    try testing.expectEqual(original, key(&files, d, a).?);
    var copy = f;
    d.enclosing.?.factory = &copy;
    const copied = key(&files, d, a).?;
    try testing.expect(!std.meta.eql(original, copied));
    // Change only the layout owner's captures, not the method or symbol.
    f.args = &.{.{ .enum_arg = "other" }};
    try testing.expect(key(&files, d, a) == null);
    f = copy;
    f.scratch_receiver = true;
    try testing.expect(key(&files, d, a) == null);
    f = copy;
    f.record = null;
    try testing.expect(key(&files, d, a) == null);
    f = copy;
    try testing.expectEqual(copied, key(&files, d, a).?);
    args[0].type_arg.pointer.attrs.alignment = .@"4";
    try testing.expect(!std.meta.eql(copied, key(&files, d, a).?));
    args[0].type_arg.pointer.attrs.alignment = null;
    fields[0].ty.slice.elem.slice.writable = true;
    try testing.expect(!std.meta.eql(copied, key(&files, d, a).?));
    fields[0].ty.slice.elem = .byte;
    const scalar = key(&files, d, a).?;
    try testing.expect(!std.meta.eql(copied, scalar));
    const capacity = fields[1].ty;
    fields[1].ty = .{ .optional = .{ .integer = capacity.scalar.integer } };
    const optional = key(&files, d, a).?;
    try testing.expect(!std.meta.eql(scalar, optional));
    fields[1].ty.optional.integer = byte;
    try testing.expect(!std.meta.eql(optional, key(&files, d, a).?));
    fields[1].ty.optional = .boolean;
    try testing.expect(key(&files, d, a) == null);
    fields[1].ty = capacity;
    const slice = fields[0].ty.slice;
    var variants: [5]@TypeOf(slice) = @splat(slice);
    variants[0].writable = !slice.writable;
    variants[1].optional = !slice.optional;
    variants[2].alignment = .@"4";
    variants[3].elem.scalar.integer = try Int.init(.signed, 8);
    variants[4].elem.scalar.integer = try Int.init(.unsigned, 16);
    for (variants) |variant| {
        fields[0].ty.slice = variant;
        try testing.expect(!std.meta.eql(scalar, key(&files, d, a).?));
    }
    fields[0].ty.slice.elem = .{ .scalar = .boolean };
    try testing.expect(key(&files, d, a) == null);
    fields[0].ty.slice.elem = .{ .incomplete = &z.instructions.items(.data)[@backingInt(f.owner)] };
    try testing.expect(key(&files, d, a) == null);
    args[0] = .{ .inline_struct = .{ .declared = .{ .file = file, .inst = .main_struct_inst } } };
    try testing.expect(key(&files, d, a) == null);
    fields[0].ty.slice.elem.incomplete = &z.instructions.items(.data)[@backingInt(Inst.Index.main_struct_inst)];
    const declared = key(&files, d, a).?;
    f.scope = .local;
    try testing.expect(!std.meta.eql(declared, key(&files, d, a).?));
    fields[0].ty = .layout_only;
    try testing.expect(key(&files, d, a) == null);
}

test "library input guards inferred integer pointer attributes" {
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const a = pool.allocator();
    var files: Files = .empty;
    defer files.releaseExcept(testing.allocator, &.empty);
    const file = try parse(&files, a, "pub fn bytes(p: anytype) void { _ = p; }");
    var d = file.declaration(0);
    var args = [_]Program.Argument{.{ .inferred_single = .scalar(.{ .integer = try Int.init(.unsigned, 64) }, .forSingle(false, false)) }};
    try d.instantiate(a, &args);
    const original = key(&files, d, a).?;
    args[0].inferred_single.alignment = .@"4";
    try testing.expect(!std.meta.eql(original, key(&files, d, a).?));
    args[0].inferred_single.child = .{ .scalar = .boolean };
    try testing.expect(key(&files, d, a) == null);
}

test "library input misses same-symbol callback body edits across fresh parses" {
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const a = pool.allocator();
    var symbol: ?[]const u8 = null;
    var digests: [5]?Cache.BinDigest = undefined;
    for ([_][:0]const u8{
        "fn main() void { _ = (struct { fn less() bool { return true; } }).less; } fn other() u8 { return 1; }",
        "fn main() void { _ = (struct { fn less() bool { return true; } }).less; } fn other() u8 { return 2; }",
        "fn main() void { _ = (struct { fn less() bool { return false; } }).less; } fn other() u8 { return 2; }",
        "fn main() void { _ = (struct { fn less() bool { return flag; } }).less; } const flag = true;",
        "fn main(comptime flag: bool) void { _ = (struct { fn less() bool { return flag; } }).less; }",
    }, &digests) |source, *digest| {
        var files: Files = .empty;
        defer files.releaseExcept(testing.allocator, &.empty);
        const file = try parse(&files, a, "pub fn sort(comptime less: anytype) void { _ = less; }");
        var failure: ?Diagnostic = null;
        try files.enqueue(a, "app.zig");
        try files.observe(testing.allocator, a, .{ .bytes = source }, &.empty, .{ .first = &failure });
        try testing.expect(failure == null);
        const app = files.by_path.get("app.zig").?;
        const z = &app.program.zir;
        const owner = for (1..z.instructions.len) |i| {
            const inst: Inst.Index = @fromBackingInt(@intCast(i));
            if (namespace.structIndex(z, inst.toRef()) != null) break inst;
        } else return error.MissingStruct;
        var e: Program.Enclosing = .{ .source = app.declaration(0).source(), .prefix = "same", .owner = owner, .factory = null };
        const cb: Program.Argument.Callback = .{ .file = app.path, .name = "less", .factory_args = null, .local = &e };
        var d = file.declaration(0);
        try d.instantiate(a, &.{.{ .function = &cb }});
        if (symbol) |prior| try testing.expectEqualStrings(prior, d.symbol);
        symbol = d.symbol;
        digest.* = key(&files, d, a);
        e.source = null;
        try testing.expect(key(&files, d, a) == null);
    }
    try testing.expectEqual(digests[0].?, digests[1].?);
    try testing.expect(!std.meta.eql(digests[1].?, digests[2].?));
    try testing.expect(digests[3] == null);
    try testing.expect(digests[4] == null);
}

test "library input distinguishes file owners selected under one name" {
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const a = pool.allocator();
    var files: Files = .empty;
    defer files.releaseExcept(testing.allocator, &.empty);
    const file = try parse(&files, a,
        \\pub const T = if (flag) struct { pub fn read() u8 { return 7; } }
        \\    else struct { pub fn read() u8 { return 9; } };
        \\const flag = true;
    );
    const z = &file.program.zir;
    const owners = namespace.conditionalOwners(z, file.declaration(0).decl).?;
    var keys: [2]Cache.BinDigest = undefined;
    for (owners, &keys) |owner, *digest| {
        const method = namespace.method(z, z.typeDecls(owner.?)[0]).?;
        var d: Files.Decl = .init(file, method.decl, "std:lib.zig:T:read");
        d.enclosing = .{ .owner = owner.?, .factory = null, .prefix = file.symbols[0], .source = null };
        try testing.expect(Locator.Target.capture(a, &files, d) == null);
        digest.* = key(&files, d, a).?;
    }
    try testing.expect(!std.meta.eql(keys[0], keys[1]));
}
