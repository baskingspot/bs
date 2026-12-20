//! Check a pointer conversion from ZIR when a slot or parameter
//! has no runtime representation. Never evaluate the initializer a second time.

const std = @import("std");

const aggregate = @import("aggregate");
const backend = @import("backend");
const Set = @import("error_sets").Set;
const expression_site = @import("expression_site");
const frontend = @import("frontend");
const Ast = frontend.Ast;
const Inst = frontend.Zir.Inst;
const namespace = @import("local_namespace");
const Conversion = @import("pointer_type").Conversion;
const Peer = @import("pointer_type").Peers.Peer;
const declaredAlignment = @import("types").declaredAlignment;

const pointer = @import("pointer.zig");
const Program = @import("Program.zig");
const Sema = @import("Sema.zig");

const Shape = struct {
    outer: ?Conversion.Type = null,
    inner: ?Conversion.Type = null,
    leaf: Inst.Ref,
    errors: ?Set = null,
    owner: ?Inst.Index = null,

    fn wrap(child: Shape, s: *Sema, facts: Peer) !Shape {
        if (child.errors) |set| {
            if (child.outer != null or facts.kind != .single) return error.UnsupportedSignature;
            const name = try s.errorSetName(set);
            const bare = child.leaf == .none;
            const elem = if (bare) name else try s.evaluation.scratch.print("{s}!{s}", .{ name, try s.typeSpelling(.{ .ref = child.leaf }) });
            const natural = if (bare or child.leaf == .void_type) @alignOf(anyerror) else @max(@alignOf(anyerror), (try Program.intType(child.leaf)).abiAlignment(&backend.target(s.files.abi, s.files.cpu)));
            return .{ .outer = .{ .ptr = facts, .elem = elem, .natural = natural }, .errors = set, .leaf = child.leaf };
        }
        const inner = child.outer orelse {
            const elem = if (child.owner) |owner| try s.containerName(s.file, owner) else try s.typeSpelling(.{ .ref = child.leaf });
            const natural = if (child.owner != null or child.leaf == .anyopaque_type) 1 else (try Program.intType(child.leaf)).abiAlignment(&backend.target(s.files.abi, s.files.cpu));
            return .{ .outer = .{ .ptr = facts, .elem = elem, .natural = natural }, .leaf = child.leaf, .owner = child.owner };
        };
        if (child.inner != null or child.owner != null) return error.UnsupportedSignature;
        const ptr = inner.ptr;
        return .{ .outer = .{
            .ptr = facts,
            .elem = try inner.name(s.evaluation.scratch),
            .natural = 8,
            .child_allows_zero = ptr.optional or ptr.allow_zero or ptr.kind == .c,
        }, .inner = inner, .leaf = child.leaf };
    }
};

fn literal(p: *const Program, ref: Inst.Ref) !u64 {
    const n = if (ref.toIndex()) |i| if (p.tag(i) == .as_node) p.storeOperands(i).rhs else ref else ref;
    return std.math.cast(u64, try p.integer(n)) orelse error.UnsupportedSignature;
}

fn describe(s: *Sema, ref: Inst.Ref, depth: u8) anyerror!Shape {
    const p = &s.file.program;
    if (depth > 3) return error.UnsupportedSignature;
    const ty = try p.typeOperand(ref);
    if (depth != 0) if (try s.errorSetType(ty)) |set| return .{ .errors = set, .leaf = .none };
    var alignment: ?std.mem.Alignment = null;
    var aligned: ?pointer.Type = null;
    if (ty.toIndex()) |i| switch (p.tag(i)) {
        .ptr_type => if (p.data(i).ptr_type.flags.has_align) {
            const a = try pointer.aligned(&p.zir, p.data(i).ptr_type);
            alignment = try declaredAlignment(try literal(p, a.alignment));
            aligned = .{ .elem = a.child, .passing = a.passing() };
        },
        .error_union_type => {
            const pair = p.storeOperands(i);
            return .{ .errors = try s.errorSetType(pair.lhs) orelse return error.UnsupportedSignature, .leaf = try p.typeOperand(pair.rhs) };
        },
        .optional_type => {
            var result = try describe(s, p.data(i).un_node.operand, depth + 1);
            if (result.outer == null or result.outer.?.ptr.optional) return error.UnsupportedSignature;
            result.outer.?.ptr.optional = true;
            return result;
        },
        .decl_val => {
            const decl = p.decls.get(try p.declName(ty)) orelse return error.UnsupportedSignature;
            const owner = namespace.container(&p.zir, decl) orelse return error.UnsupportedSignature;
            if (p.data(owner).extended.opcode != .opaque_decl) return error.UnsupportedSignature;
            return .{ .leaf = ty, .owner = owner };
        },
        else => {},
    };
    const ptr = aligned orelse try pointer.decode(&p.zir, ty) orelse return .{ .leaf = ty };
    const mode = ptr.passing;
    var facts: Peer = .{
        .kind = if (mode.isSingle()) .single else if (mode.isSlice()) .slice else if (mode.isC()) .c else .many,
        .writable = mode.writableAddress() or mode.isMutableSlice(),
        .allow_zero = mode.allowZero(),
        .is_volatile = mode.isVolatile(),
        .alignment = alignment,
        .sentinel = if (mode.terminated()) 0 else null,
    };
    var elem = try p.typeOperand(ptr.elem);
    if (mode.isSingle()) if (p.arrayType(elem) catch null) |array| {
        facts.kind = .array;
        facts.len = std.math.cast(u32, try literal(p, array.len)) orelse return error.UnsupportedSignature;
        facts.sentinel = if (array.sentinel == .none) null else try literal(p, array.sentinel);
        elem = array.elem_type;
    };
    return (try describe(s, elem, depth + 1)).wrap(s, facts);
}

fn source(s: *Sema, ref: Inst.Ref, depth: u8) anyerror!Shape {
    const p = &s.file.program;
    const i = ref.toIndex() orelse return error.UnsupportedSignature;
    if (depth > 2) return error.UnsupportedSignature;
    switch (p.tag(i)) {
        .as_node => return describe(s, p.storeOperands(i).lhs, 0),
        .param => return describe(s, try p.parameterType(i), 0),
        .resolve_inferred_alloc => {
            const slot = p.data(i).un_node.operand;
            if (p.tag(slot.toIndex() orelse return error.UnsupportedSignature) != .alloc_inferred_mut) return error.UnsupportedSignature;
            const store: Inst.Index = @fromBackingInt(@intCast(@backingInt(i) - 1));
            if (p.tag(store) != .store_to_inferred_ptr or p.storeOperands(store).lhs != slot) return error.UnsupportedSignature;
            const child = try source(s, p.storeOperands(store).rhs, depth + 1);
            return child.wrap(s, .{ .kind = .single, .writable = true });
        },
        .load, .deref => {
            const slot = p.data(i).un_node.operand.toIndex() orelse return error.UnsupportedSignature;
            if (p.tag(slot) != .alloc_mut) return error.UnsupportedSignature;
            return describe(s, p.data(slot).un_node.operand, 0);
        },
        .ref, .alloc_mut => {
            const child = if (p.tag(i) == .ref)
                try source(s, aggregate.pointerInitializer(&p.zir, p.data(i).un_tok.operand), depth + 1)
            else
                try describe(s, p.data(i).un_node.operand, 1);
            const facts: Peer = .{ .kind = .single, .writable = p.tag(i) == .alloc_mut };
            return child.wrap(s, facts);
        },
        else => return error.UnsupportedSignature,
    }
}

// A direct address has no side effects and a discarded pointer needs no
// runtime representation. Only accept shapes whose full type we checked.
pub fn discardAddress(s: *Sema, dest: Inst.Ref, arg: Inst.Ref) !bool {
    if (s.file.program.tag(arg.toIndex() orelse return false) != .alloc_mut) return false;
    const to = describe(s, dest, 0) catch |err| return if (err == error.OutOfMemory) err else false;
    const outer = to.outer orelse return false;
    if (outer.ptr.kind != .single or outer.ptr.alignment != null or outer.ptr.optional) return false;
    const from = source(s, arg, 0) catch |err| return if (err == error.OutOfMemory) err else false;
    if (from.leaf != to.leaf) return false;
    if (to.errors) |set| return (from.errors orelse return false).storedMismatch(set, outer.ptr.writable) == null;
    const c: Conversion = .{ .from = from.inner orelse return false, .to = to.inner orelse return false };
    if (c.from.ptr.kind != .single or c.to.ptr.kind != .single or c.from.ptr.optional or c.to.ptr.optional) return false;
    return c.storedQualifier(outer.ptr.writable) == null;
}

fn mismatch(s: *Sema, node: Ast.Node.Index, dest: Inst.Ref, arg: Inst.Ref) !bool {
    const p = &s.file.program;
    const arena = s.evaluation.scratch;
    const to = describe(s, dest, 0) catch |err| return if (err == error.OutOfMemory) err else false;
    if (to.outer == null or (to.inner == null and to.errors == null and to.owner == null and to.leaf != .anyopaque_type)) return false;
    const from = source(s, arg, 0) catch |err| return if (err == error.OutOfMemory) err else false;
    const c: Conversion = .{ .from = from.outer orelse return false, .to = to.outer.? };
    var detail: ?[]const u8 = null;
    var last: ?[]const u8 = null;
    var missing: []const []const u8 = &.{};
    const msg = if (to.inner == null and to.leaf == .anyopaque_type) blk: {
        const message = try c.explainErasure(arena) orelse return false;
        if (c.erasure() == .optional) last = try arena.print("'{s}' could have null values which are illegal in type '{s}'", .{ try c.from.name(arena), try c.to.name(arena) });
        break :blk message;
    } else blk: {
        // A const slot cannot be written even if its stored type is identical.
        if (c.issue(null) == .constant) break :blk try c.explain(arena, null) orelse return false;
        if (to.errors) |set| {
            if (from.leaf != to.leaf) return false;
            const problem = (from.errors orelse return false).storedMismatch(set, c.to.ptr.writable) orelse return false;
            missing = try problem.from.mismatchNotes(problem.to, arena);
        } else if (to.inner) |inner| {
            const nested: Conversion = .{ .from = from.inner orelse return false, .to = inner };
            switch (nested.stored(c.to.ptr.writable) orelse return false) {
                .representation => {},
                .nullable, .constant, .volatile_, .alignment => |problem| detail = try nested.qualifierNote(arena, problem),
                .sentinel, .child => |reason| {
                    detail = try arena.print("pointer type child '{s}' cannot cast into pointer type child '{s}'", .{ try nested.from.child(arena), try inner.child(arena) });
                    if (reason == .sentinel) {
                        last = try arena.print("source array cannot be guaranteed to maintain '{d}' sentinel", .{nested.from.ptr.sentinel.?});
                    } else {
                        const a = Program.intType(from.leaf) catch return false;
                        const b = Program.intType(to.leaf) catch return false;
                        if (!a.canCoerceTo(b)) last = try Sema.narrowing(a, b).narrowing.note(arena);
                    }
                },
            }
        } else if (from.leaf != .anyopaque_type) return false;
        break :blk try c.explain(arena, null) orelse return false;
    };
    const span = p.tree.nodeToSpan(node);
    var d = Sema.sourceDiagnostic(s.file, span, .{ .lowering = msg.text });
    if (msg.note) |note| try s.addNote(&d, s.file, span, note);
    if (detail orelse msg.hint) |note| try s.addNote(&d, s.file, span, note);
    if (last) |note| try s.addNote(&d, s.file, span, note);
    for (missing) |note| try s.addNote(&d, s.file, span, note);
    s.diagnostic = d;
    if (to.owner) |owner| try s.containerNote(s.file, owner);
    return true;
}

// A literal has no runtime storage. Taking its address preserves the
// comptime child type even if a later use demands a fixed-width integer.
pub fn constantAddress(s: *Sema, ref: Inst.Ref) !?Conversion.Type {
    const p = &s.file.program;
    if (p.tag(ref.toIndex() orelse return null) != .decl_val) return null;
    const found = try s.caller.lookup(try p.declName(ref));
    if (found != .file) return null;
    const alias = p.decls.values()[found.file];
    if (alias.type_body != null) return null;
    const ptr = try p.staticPointer(alias) orelse return null;
    const child = p.decls.get(p.declName(ptr.address) catch return null) orelse return null;
    const scalar = p.scalarInit(child, null) catch return null;
    if (scalar.ty) |ty| if (!ty.is(.comptime_int_type)) return null;
    switch (scalar.operand) {
        .zero, .one, .negative_one => {},
        else => {
            var i = scalar.operand.toIndex() orelse return null;
            if (p.tag(i) == .negate) i = p.data(i).un_node.operand.toIndex() orelse return null;
            if (p.tag(i) != .int and p.tag(i) != .int_big) return null;
        },
    }
    return .{ .ptr = .{ .kind = .single, .writable = false }, .elem = "comptime_int", .natural = 1 };
}

pub fn call(s: *Sema, i: Inst.Index) !bool {
    const p = &s.file.program;
    if (p.tag(i) != .call) return false;
    if (s.diagnostic) |d| if (d.reason != .expression_failure or d.reason.expression_failure != error.UnsupportedSignature) return false;
    const data = p.zir.extraData(Inst.Call, p.data(i).pl_node.payload_index);
    const decl = p.decls.get(p.declName(data.data.callee) catch return false) orelse return false;
    if (!p.isFunctionDecl(decl)) return false;
    const func = if (decl.linkage == .@"extern") p.externPrototype(decl) catch return false else (p.result(decl.value_body orelse return false) catch return false).toIndex() orelse return false;
    const info = p.zir.getFnInfo(func);
    var buf: [1]Ast.Node.Index = undefined;
    const args = (p.tree.fullCall(&buf, p.data(i).pl_node.src_node.toAbsolute(s.baseline)) orelse return false).ast.params;
    if (args.len != info.total_params_len or args.len != data.data.flags.args_len) return false;
    var proto_buf: [1]Ast.Node.Index = undefined;
    const proto = p.tree.fullFnProto(&proto_buf, decl.src_node) orelse return false;
    var it = proto.iterate(&p.tree);
    for (args, 0..) |node, index| {
        const site = (it.next() orelse return false).type_expr orelse continue;
        const param = info.param_body[index];
        if (p.tag(param) != .param) continue;
        const arg = p.result(p.argumentBody(data.end, data.data.flags.args_len, index)) catch continue;
        if (!try mismatch(s, node, p.parameterType(param) catch continue, arg)) continue;
        try s.addNote(&s.diagnostic.?, s.file, p.tree.nodeToSpan(site), "parameter type declared here");
        return true;
    }
    return false;
}

pub fn check(s: *Sema, baseline: Ast.Node.Index, body: []const Inst.Index, failed: ?Ast.Node.Index) !bool {
    if (s.diagnostic != null) return false;
    const p = &s.file.program;
    for (body) |i| {
        if (p.tag(i) != .as_node and p.tag(i) != .store_node) continue;
        const pair = p.storeOperands(i);
        if (pair.rhs == .undef) continue;
        var node = p.data(i).pl_node.src_node.toAbsolute(baseline);
        var dest = pair.lhs;
        if (p.tag(i) == .store_node) {
            const slot = dest.toIndex() orelse continue;
            if (p.tag(slot) != .alloc_mut or p.tree.nodeTag(node) != .assign) continue;
            dest = p.data(slot).un_node.operand;
            node = p.tree.nodeData(node).node_and_node[1];
        }
        var buf: [2]Ast.Node.Index = undefined;
        if (p.tree.builtinCallParams(&buf, node)) |args| if (args.len == 2 and std.mem.eql(u8, p.tree.tokenSlice(p.tree.nodeMainToken(node)), "@as")) {
            node = args[1];
        };
        if (failed) |site| if (site != node) {
            const operand = pair.rhs.toIndex() orelse continue;
            if (p.tag(operand) != .as_node and p.tag(operand) != .load) continue;
            const origin = if (p.tag(operand) == .load) p.data(operand).un_node.operand.toIndex() orelse continue else operand;
            if (expression_site.instruction(p.zir, baseline, origin.toRef()) != site) continue;
        };
        if (try mismatch(s, node, dest, pair.rhs)) return true;
    }
    return false;
}
