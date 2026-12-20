//! A comptime allocation may be read, but its address must not escape into
//! runtime storage, a global initializer or a type's capture environment.
//! Follow ZIR operands, not names: an address survives a coercion, while a
//! load sees only the stored value. Unknown values prove neither an escape
//! nor a runtime boundary and are left to ordinary lowering.

const std = @import("std");

const aggregate = @import("aggregate");
const Diagnostic = @import("diagnostic").Diagnostic;
const frontend = @import("frontend");
const Node = frontend.Ast.Node.Index;
const Inst = frontend.Zir.Inst;
const namespace = @import("local_namespace");
const names = @import("names");

const Files = @import("Files.zig");
const Program = @import("Program.zig");
const Sema = @import("Sema.zig");

const Reference = struct {
    origin: Node,
    path: []const u8 = "",
    // A pointer into an immutable aggregate makes the *whole* allocation
    // reachable, even if the addressed field itself is harmless.
    projection: ?[]const u8 = null,
};

const Value = union(enum) {
    unknown,
    runtime,
    reference: Reference,
};

const Escape = struct {
    site: Node,
    field: bool = false,
    ref: Reference,
    kind: enum { runtime, global, capture } = .runtime,
    name: []const u8 = "runtime_value",
    call: ?Node = null,
};

const Flow = struct {
    p: *const Program,
    arena: std.mem.Allocator,
    base: Node,
    runtime: bool,
    values: std.AutoHashMapUnmanaged(Inst.Ref, Value) = .empty,
    contents: std.AutoHashMapUnmanaged(Inst.Ref, Value) = .empty,

    fn value(f: *const Flow, ref: Inst.Ref) Value {
        if (f.values.get(ref)) |v| return v;
        const i = ref.toIndexAllowNone() orelse return .unknown;
        return switch (f.p.tag(i)) {
            .param, .param_anytype, .alloc_mut, .alloc_inferred_mut => .runtime,
            .decl_val, .decl_ref => blk: {
                const decl = f.p.decls.get(f.p.data(i).str_tok.get(f.p.zir)) orelse return .unknown;
                break :blk if (decl.kind == .@"var") .runtime else .unknown;
            },
            else => .unknown,
        };
    }

    fn load(f: *const Flow, ptr: Inst.Ref) Value {
        if (f.value(ptr) == .runtime) return .runtime;
        return f.contents.get(ptr) orelse .unknown;
    }

    fn site(f: *const Flow, i: Inst.Index) Node {
        return f.p.data(i).pl_node.src_node.toAbsolute(f.base);
    }

    fn escape(f: *const Flow, node: Node, ref: Inst.Ref) ?Escape {
        const v = f.value(ref);
        return if (v == .reference) .{ .site = node, .ref = v.reference } else null;
    }

    fn initializer(f: *Flow, i: Inst.Index) !?Escape {
        const p = f.p;
        const tag = p.tag(i);
        const ptr = tag == .validate_ptr_array_init or tag == .validate_ptr_struct_init;
        const named = tag == .validate_ptr_struct_init or tag == .struct_init or tag == .struct_init_anon;
        const components = if (ptr) aggregate.Stores.components(&p.zir, i) else &.{};
        if (ptr and components.len == 0) return null;
        const dest = if (ptr) aggregate.Stores.destination(&p.zir, i) else .none;
        const args = if (!ptr and !named) (try aggregate.arrayInit(&p.zir, i)).operands else &.{};
        const fields = if (!ptr and named) blk: {
            const count = p.zir.extraData(Inst.StructInit, p.data(i).pl_node.payload_index).data.fields_len;
            break :blk (try aggregate.structInit(&p.zir, i, try f.arena.alloc(aggregate.InitField, count))).fields;
        } else &.{};
        var result: Value = .unknown;
        var index: usize = 0;
        var dynamic = ptr and f.value(dest) == .runtime;
        for (0..components.len + args.len + fields.len) |n| {
            const item = if (ptr) f.load(components[n].toRef()) else f.value(if (named) fields[n].operand else args[n]);
            if (item == .runtime) dynamic = true;
            if (item == .reference and result != .reference) {
                result = item;
                index = n;
            }
        }
        if (result == .reference) {
            const node = f.site(i);
            if (dynamic and f.runtime) {
                var buf: [2]Node = undefined;
                const elements = if (p.tree.fullStructInit(&buf, node)) |init| init.ast.fields else if (p.tree.fullArrayInit(&buf, node)) |init| init.ast.elements else return null;
                if (index >= elements.len) return null;
                return .{ .site = elements[index], .field = tag == .struct_init_anon, .ref = result.reference };
            }
            const r = &result.reference;
            if (named) {
                const name = if (ptr) p.zir.nullTerminatedString(p.zir.extraData(Inst.Field, p.data(components[index]).pl_node.payload_index).data.field_name_start) else fields[index].name;
                r.path = try f.arena.print(".{s}{s}", .{ name, r.path });
            } else r.path = try f.arena.print("[{d}]{s}", .{ index, r.path });
        } else if (dynamic) result = .runtime;
        if (ptr) {
            try f.contents.put(f.arena, dest, result);
        } else try f.values.put(f.arena, i.toRef(), result);
        return null;
    }

    fn capture(f: *const Flow, decl: anytype) ?Escape {
        for (decl.captures, decl.capture_names) |cap, name| {
            const v = switch (cap.unwrap()) {
                .instruction => |i| f.value(i.toRef()),
                .instruction_load => |i| f.load(i.toRef()),
                else => continue,
            };
            if (v == .reference) return .{ .site = decl.src_node, .kind = .capture, .name = f.p.zir.nullTerminatedString(name), .ref = v.reference };
        }
        return null;
    }

    fn call(f: *Flow, i: Inst.Index) !?Escape {
        const p = f.p;
        const z = &p.zir;
        const payload = p.data(i).pl_node.payload_index;
        var receiver: ?Inst.Ref = null;
        var owner: Inst.Index = .main_struct_inst;
        const name, const start, const count = if (p.tag(i) == .field_call) blk: {
            const field = z.extraData(Inst.FieldCall, payload);
            const obj = field.data.obj_ptr;
            if (namespace.callOwner(z, obj)) |local| {
                owner = local;
            } else {
                const alloc = obj.toIndex() orelse return null;
                if (p.tag(alloc) != .alloc_comptime_mut) return null;
                const ty = p.declName(p.data(alloc).un_node.operand) catch return null;
                owner = namespace.container(z, p.decls.get(ty) orelse return null) orelse return null;
                receiver = obj;
            }
            break :blk .{ z.nullTerminatedString(field.data.field_name_start), field.end, field.data.flags.args_len };
        } else blk: {
            const direct = z.extraData(Inst.Call, payload);
            break :blk .{ p.declName(direct.data.callee) catch return null, direct.end, direct.data.flags.args_len };
        };
        const member = (names.findMember(z, .file, z.typeDecls(owner), name) catch return null) orelse return null;
        const method = namespace.method(z, member) orelse return null;
        const info = z.getFnInfo(method.function);
        const skip: usize = @intFromBool(receiver != null);
        if (info.total_params_len != count + skip) return null;
        var buf: [1]Node = undefined;
        const syntax = p.tree.fullCall(&buf, f.site(i)) orelse return null;
        if (syntax.ast.params.len != count) return null;
        // Even a comptime argument belongs to the specialization of a
        // runtime call. An inline or comptime call creates no such boundary.
        const runtime_call = f.runtime and !Program.generic.isInline(z.*, method.function) and
            info.ret_ty_ref != .none and !Program.generic.comptimeOnly(z.*, info.ret_ty_ref);
        var child: Flow = .{ .p = p, .base = method.decl.src_node, .arena = f.arena, .runtime = false };
        var n: usize = 0;
        for (info.param_body) |param| {
            switch (p.tag(param)) {
                .param_comptime, .param_anytype_comptime, .param, .param_anytype => {},
                else => continue,
            }
            const v = if (n < skip) blk: {
                // A method taking self by value receives a load, not &self.
                if (p.tag(param) != .param and p.tag(param) != .param_comptime) return null;
                const ty = (p.parameterType(param) catch return null).toIndex() orelse return null;
                break :blk if (p.tag(ty) == .ptr_type) f.value(receiver.?) else f.load(receiver.?);
            } else f.value(p.result(p.argumentBody(start, count, n - skip)) catch return null);
            if (v == .reference) {
                if (runtime_call) return .{ .site = if (n < skip) syntax.ast.fn_expr else syntax.ast.params[n - skip], .ref = v.reference };
                try child.values.put(f.arena, param.toRef(), v);
            }
            n += 1;
        }
        if (child.values.count() != 0) {
            if (try child.scan(info.body, false)) |issue| {
                var e = issue;
                e.call = f.site(i);
                return e;
            }
        }
        return null;
    }

    fn scan(f: *Flow, body: []const Inst.Index, calls: bool) anyerror!?Escape {
        const p = f.p;
        const z = &p.zir;
        for (body) |i| {
            const data = p.data(i);
            const v: Value = switch (p.tag(i)) {
                .alloc_comptime_mut => .{ .reference = .{ .origin = data.un_node.src_node.toAbsolute(f.base) } },
                .alloc_inferred_comptime_mut => blk: {
                    const decl = p.tree.fullVarDecl(data.node.toAbsolute(f.base)) orelse continue;
                    break :blk .{ .reference = .{ .origin = decl.ast.init_node.unwrap() orelse continue } };
                },
                .resolve_inferred_alloc => f.value(data.un_node.operand),
                .load, .deref => f.load(data.un_node.operand),
                .ptr_cast => f.value(p.storeOperands(i).rhs),
                .as_node => f.value(z.extraData(Inst.As, data.pl_node.payload_index).data.operand),
                .ref, .make_ptr_const => blk: {
                    const inner = if (p.tag(i) == .ref) f.value(data.un_tok.operand) else f.load(data.un_node.operand);
                    try f.contents.put(f.arena, i.toRef(), inner);
                    if (inner != .reference) continue;
                    var r = inner.reference;
                    r.projection = "";
                    break :blk .{ .reference = r };
                },
                .elem_ptr_node => blk: {
                    const bin = p.storeOperands(i);
                    const base = f.value(bin.lhs);
                    if (base != .reference or base.reference.projection == null) break :blk base;
                    var r = base.reference;
                    const index = p.integer(bin.rhs) catch continue;
                    r.projection = try f.arena.print("{s}[{d}]", .{ r.projection.?, index });
                    break :blk .{ .reference = r };
                },
                .field_ptr => f.value(z.extraData(Inst.Field, data.pl_node.payload_index).data.lhs),
                .slice_start, .slice_end => f.load(z.extraData(Inst.SliceStart, data.pl_node.payload_index).data.lhs),
                .store_node, .store_to_inferred_ptr => {
                    const bin = p.storeOperands(i);
                    if (f.runtime and f.value(bin.lhs) == .runtime) {
                        const node = f.site(i);
                        const rhs = if (p.tree.nodeTag(node) == .assign) p.tree.nodeData(node).node_and_node[1] else node;
                        if (f.escape(rhs, bin.rhs)) |e| return e;
                    } else try f.contents.put(f.arena, bin.lhs, f.value(bin.rhs));
                    continue;
                },
                .validate_ptr_array_init, .validate_ptr_struct_init, .struct_init, .struct_init_anon, .array_init, .array_init_anon => {
                    if (try f.initializer(i)) |e| return e;
                    continue;
                },
                .extended => {
                    const issue = switch (data.extended.opcode) {
                        .struct_decl => f.capture(z.getStructDecl(i)),
                        .union_decl => f.capture(z.getUnionDecl(i)),
                        .enum_decl => f.capture(z.getEnumDecl(i)),
                        .opaque_decl => f.capture(z.getOpaqueDecl(i)),
                        else => null,
                    };
                    if (issue) |e| return e;
                    continue;
                },
                .call, .field_call => {
                    if (calls) if (try f.call(i)) |e| return e;
                    continue;
                },
                .ret_node => {
                    if (!f.runtime) return null;
                    const node = data.un_node.src_node.toAbsolute(f.base);
                    const expr = if (p.tree.nodeTag(node) == .@"return") p.tree.nodeData(node).opt_node.unwrap() orelse return null else node;
                    return f.escape(expr, data.un_node.operand);
                },
                .memset, .memcpy, .memmove => {
                    const bin = p.storeOperands(i);
                    if (!f.runtime or f.value(bin.lhs) != .runtime) continue;
                    var buf: [2]Node = undefined;
                    const args = p.tree.builtinCallParams(&buf, f.site(i)) orelse continue;
                    if (f.escape(args[1], bin.rhs)) |e| return e;
                    continue;
                },
                .cmp_eq, .cmp_neq => blk: {
                    const bin = p.storeOperands(i);
                    if (f.value(bin.lhs) == .runtime or f.value(bin.rhs) == .runtime) break :blk .runtime;
                    continue;
                },
                .condbr => {
                    const branch = z.extraData(Inst.CondBr, data.pl_node.payload_index);
                    if (!f.runtime or f.value(branch.data.condition) != .runtime) continue;
                    const yes = z.bodySlice(branch.end, branch.data.then_body_len);
                    const no = z.bodySlice(branch.end + yes.len, branch.data.else_body_len);
                    for ([_][]const Inst.Index{ yes, no }) |arm| {
                        const last = arm[arm.len - 1];
                        if (p.tag(last) != .@"break") continue;
                        const br = p.data(last).@"break";
                        const offset = z.extraData(Inst.Break, br.payload_index).data.operand_src_node.unwrap() orelse continue;
                        if (f.escape(offset.toAbsolute(f.base), br.operand)) |e| return e;
                    }
                    continue;
                },
                .block => blk: {
                    const nested = p.blockBody(i);
                    if (try f.scan(nested, calls)) |e| return e;
                    if (nested.len == 0) continue;
                    break :blk f.value(p.result(nested) catch continue);
                },
                else => continue,
            };
            if (v != .unknown) try f.values.put(f.arena, i.toRef(), v);
        }
        return null;
    }
};

fn find(arena: std.mem.Allocator, p: *const Program, decl: Program.Decl) !?Escape {
    const init = decl.value_body orelse return null;
    const runtime = p.tree.nodeTag(decl.src_node) == .fn_decl;
    const base = if (runtime) p.tree.nodeData(decl.src_node).node_and_node[0] else decl.src_node;
    const body = if (runtime) p.zir.getFnInfo((try p.result(init)).toIndex().?).body else init;
    for (body) |i| switch (p.tag(i)) {
        .alloc_comptime_mut, .alloc_inferred_comptime_mut => break,
        .block => if (!runtime) break,
        else => {},
    } else return null;
    var flow: Flow = .{ .p = p, .arena = arena, .base = base, .runtime = runtime };
    if (try flow.scan(body, true)) |e| return e;
    const global = p.tree.fullVarDecl(base) orelse return null;
    const v = flow.value(p.result(body) catch return null);
    if (v != .reference) return null;
    return .{
        .site = global.ast.init_node.unwrap().?,
        .kind = .global,
        .name = p.zir.nullTerminatedString(decl.name),
        .ref = v.reference,
    };
}

pub fn check(s: *Sema, file: *const Files.File, decl: Program.Decl) !void {
    s.diagnostic = try diagnose(s.evaluation.scratch, file, decl) orelse return;
    return error.TypeMismatch;
}

pub fn diagnose(arena: std.mem.Allocator, file: *const Files.File, decl: Program.Decl) !?Diagnostic {
    const p = &file.program;
    const e = try find(arena, p, decl) orelse return null;
    const span = if (e.field) p.tree.tokenToSpan(p.tree.firstToken(e.site) - 2) else p.tree.nodeToSpan(e.site);
    var d = Sema.sourceDiagnostic(file, span, .{ .lowering = switch (e.kind) {
        .runtime => "runtime value contains reference to comptime var",
        .global => "global variable contains reference to comptime var",
        .capture => "captured value contains reference to comptime var",
    } });
    var notes: std.ArrayList(Diagnostic.Note) = .empty;
    if (e.kind == .runtime) try notes.append(arena, Sema.sourceNote(&d, file, span, "comptime var pointers are not available at runtime"));
    if (e.ref.projection) |part| try notes.append(arena, Sema.sourceNote(&d, file, span, try arena.print("'{s}' points to 'v0{s}', where", .{ e.name, part })));
    const note = try arena.print("'{s}{s}' points to comptime var declared here", .{ if (e.ref.projection != null) "v0" else e.name, e.ref.path });
    try notes.append(arena, Sema.sourceNote(&d, file, p.tree.nodeToSpan(e.ref.origin), note));
    if (e.call) |node| try notes.append(arena, Sema.sourceNote(&d, file, p.tree.nodeToSpan(node), "called at comptime here"));
    d.notes = notes.items;
    return d;
}
