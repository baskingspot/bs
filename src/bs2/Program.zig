//! Index one source file. Resolve methods only when a caller needs them,
//! independently of whether the enclosing struct has a supported layout.

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

const aggregate = @import("aggregate");
const backend = @import("backend");
const cleanups = @import("cleanups");
const Diagnostic = @import("diagnostic").Diagnostic;
const Reason = @import("diagnostic").Reason;
const enum_decl = @import("enum_decl");
const enum_tags = @import("enum_tags");
const error_flow = @import("error_flow");
const error_sets = @import("error_sets");
const expression_site = @import("expression_site");
const frontend = @import("frontend");
const Ast = frontend.Ast;
const Zir = frontend.Zir;
const Inst = Zir.Inst;
const import_path = @import("import_path");
const ir = @import("ir");
const iteration = @import("iteration");
const namespace = @import("local_namespace");
const names = @import("names");
const PackedLayout = @import("packed_value").Layout;
const scalar_peers = @import("scalar_peers");
const ScalarPeers = scalar_peers.Peers;
const LineIndex = @import("source").LineIndex;
const subscript = @import("subscript");
const switch_cases = @import("switch_cases");
const sysv = @import("sysv_amd64");
const declaredAlignment = @import("types").declaredAlignment;
const Int = @import("types").Int;
const Layout = @import("types").Layout;
const union_decl = @import("union_decl");
const wide_literal = @import("wide_literal");

const constant_data = @import("constant_data.zig");
const Enum = @import("Enum.zig");
const Files = @import("Files.zig");
const pointer = @import("pointer.zig");

pub const CallLayout = @import("call_layout").CallLayout;
pub const max_parameters = CallLayout.max_parameters;
pub const Decl = Inst.Declaration.Unwrapped;
pub const generic = @import("generic");

const Program = @This();

file_path: []const u8,
tree: Ast,
lines: LineIndex,
zir: Zir,
// Borrow both columns once. Debug leaves a Slice.items call on every read.
tags: []const Inst.Tag,
payloads: []const Inst.Data,
syntax_allocator: ?Allocator,
std_root_sibling: bool,
libc_abi: ?std.Target.Abi = null,
addresses: pointer.Addresses,
decls: names.Declarations,
records: std.array_hash_map.String(*const Record),
local_records: *LocalRecords,
imports: []const []const u8,
checks: []const Inst.Index,
// Only a fresh disk-cache recording attaches these instruction slots.
// A committed file never retains a pointer to discovery state.
value_reads: ?struct { bits: *u64, slots: []const u8 } = null,

const LocalRecords = struct {
    const SignatureMember = struct { owner: Inst.Index, scope: names.Scope, ref: Inst.Ref };

    arena: Allocator,
    alignments: std.AutoHashMapUnmanaged(Inst.Index, Alignment) = .empty,
    // A failed revision can retry a lookup against the same file arena.
    // Cache unsupported layouts too, so each literal allocates only once.
    types: std.AutoHashMapUnmanaged(Inst.Index, ?*const Record) = .empty,
    tagged: std.AutoHashMapUnmanaged(Inst.Index, ?*const Record.Tagged) = .empty,
    nested: std.StringHashMapUnmanaged(Argument.RecordType) = .empty,
    sets: std.AutoHashMapUnmanaged(Inst.Index, ErrorSet) = .empty,
    error_params: std.AutoHashMapUnmanaged(Inst.Index, *const Result) = .empty,
    error_identity_uses: ?std.bit_set.Dynamic = null,
    callbacks: std.AutoHashMapUnmanaged(Inst.Index, *const Signature) = .empty,
    arrays: std.AutoHashMapUnmanaged(Signature.NestedArray, *const Signature.NestedArray) = .empty,
    // Distance to an equal ZIR initializer, or zero for a new row. Never
    // keep encoded bytes here: the imported row type can change independently.
    repeated_rows: std.AutoHashMapUnmanaged(Inst.Index, []const u8) = .empty,
    signature_members: std.AutoHashMapUnmanaged(SignatureMember, ?Inst.Index) = .empty,
};

/// The caller owns each cloned diagnostic, including any completed before
/// an allocation failure. Without extra storage only the first is reported.
pub const Diagnostics = struct {
    pub const limit = 64;

    first: *?Diagnostic,
    extra: ?*std.ArrayList(Diagnostic) = null,
};

/// Pool small frontend allocations with the file. Bound the temporary storage
/// retained there: larger allocations still return to the GPA as parsing goes.
pub fn parse(gpa: Allocator, arena: Allocator, file_path: []const u8, source: [:0]const u8, failure: Diagnostics) !Program {
    const backing = try arena.create(std.heap.BufferFirstAllocator);
    const capacity = std.math.clamp(source.len *| 32, 2048, 8192);
    backing.* = .init(try arena.alloc(u8, capacity), gpa);
    const syntax = backing.allocator();
    var tree = try Ast.parse(syntax, source, .{ .language = .newest });
    errdefer tree.deinit(syntax);
    // AstGen also renders parser errors, including invalid bytes inside tokens.
    // Files and Session compare source bytes and replay dependencies directly.
    var zir = try frontend.AstGen.generateWithoutSourceHashes(syntax, tree);
    errdefer zir.deinit(syntax);
    var p = try borrow(gpa, arena, file_path, &.{ .tree = tree, .zir = zir }, failure);
    p.syntax_allocator = syntax;
    return p;
}

pub const Syntax = struct {
    tree: Ast,
    zir: Zir,
    indexes: ?struct { lines: LineIndex, addresses: pointer.Addresses } = null,

    /// Both indexes depend only on immutable frontend input. The arena must
    /// outlive every session borrowing the syntax, just like the AST and ZIR.
    pub fn indexed(tree: Ast, zir: Zir, arena: Allocator) !Syntax {
        if (zir.hasCompileErrors()) return .{ .tree = tree, .zir = zir };
        return .{ .tree = tree, .zir = zir, .indexes = .{
            .lines = try LineIndex.init(arena, tree.source),
            .addresses = try pointer.addresses(arena, &zir),
        } };
    }
};

pub fn parseZon(gpa: Allocator, path: []const u8, bytes: [:0]const u8, failure: *?Diagnostic) !frontend.Zoir {
    var tree = try Ast.parse(gpa, bytes, .{ .mode = .zon, .language = .newest });
    defer tree.deinit(gpa);
    const zoir = try frontend.ZonGen.generate(gpa, tree, .{});
    if (!zoir.hasCompileErrors()) return zoir;
    defer zoir.deinit(gpa);
    const first = zoir.compile_errors[0];
    var lines = try LineIndex.init(gpa, bytes);
    defer lines.deinit(gpa);
    const notes = try gpa.alloc(Diagnostic.Note, first.note_count);
    defer gpa.free(notes);
    if (notes.len != 0) {
        for (notes, first.getNotes(&zoir)) |*note, item| note.* = zonMessage(tree, lines, &zoir, item);
    }
    const syntax = tree.errors.len != 0;
    failure.* = try frontendDiagnostic(path, syntax, zonMessage(tree, lines, &zoir, first), notes).clone(gpa);
    return if (syntax) error.Syntax else error.Lowering;
}

fn zonMessage(tree: Ast, lines: LineIndex, zoir: *const frontend.Zoir, item: anytype) Diagnostic.Note {
    const span = if (item.token.unwrap()) |tok| tokenSpan(tree, tok, item.node_or_offset) else tree.nodeToSpan(@fromBackingInt(item.node_or_offset));
    return frontendMessage(lines, span, item.msg.get(zoir));
}

fn zigMessage(tree: Ast, lines: LineIndex, zir: Zir, item: Inst.CompileErrors.Item) Diagnostic.Note {
    const span = if (item.node.unwrap()) |node| tree.nodeToSpan(node) else tokenSpan(tree, item.token.unwrap().?, item.byte_offset);
    return frontendMessage(lines, span, zir.nullTerminatedString(item.msg));
}

/// Recover the operand token only on failure. AstGen already keeps one per name.
pub fn importSite(p: *const Program, literal: []const u8) Ast.Span {
    const header = p.zir.extraData(Inst.Imports, p.zir.extra[@backingInt(Zir.ExtraIndex.imports)]);
    var cursor = header.end;
    for (p.imports) |name| {
        const item = p.zir.extraData(Inst.Imports.Item, cursor);
        if (std.mem.eql(u8, name, literal)) return p.tree.tokenToSpan(item.data.token);
        cursor = item.end;
    }
    unreachable;
}

fn tokenSpan(tree: Ast, token: Ast.TokenIndex, offset: u32) Ast.Span {
    var span = tree.tokenToSpan(token);
    span.start += offset;
    span.main = span.start;
    return span;
}

fn frontendMessage(lines: LineIndex, span: Ast.Span, text: []const u8) Diagnostic.Note {
    return .{
        .file = null,
        .location = lines.location(span.main).?,
        .span = .{ .start = span.start, .main = span.main, .end = span.end },
        .message = text,
    };
}

fn frontendDiagnostic(path: []const u8, syntax: bool, first: Diagnostic.Note, notes: []const Diagnostic.Note) Diagnostic {
    return .{
        .file = path,
        .location = first.location,
        .span = first.span,
        .file_only = false,
        .reason = if (syntax) .{ .syntax = first.message } else .{ .lowering = first.message },
        .notes = notes,
    };
}

pub fn borrow(gpa: Allocator, arena: Allocator, file_path: []const u8, parsed: *const Syntax, failure: Diagnostics) !Program {
    const tree = parsed.tree;
    const zir = parsed.zir;
    const lines = if (parsed.indexes) |idx| idx.lines else try LineIndex.init(arena, tree.source);
    if (zir.hasCompileErrors()) {
        const errors = zir.extraData(Inst.CompileErrors, zir.extra[@backingInt(Zir.ExtraIndex.compile_errors)]);
        const syntax = tree.errors.len != 0;
        const count = if (failure.extra != null) @min(errors.data.items_len, Diagnostics.limit) else 1;
        if (failure.extra) |extra| try extra.ensureUnusedCapacity(gpa, count - 1);
        var cursor = errors.end;
        for (0..count) |n| {
            const item = zir.extraData(Inst.CompileErrors.Item, cursor);
            cursor = item.end;
            const primary = zigMessage(tree, lines, zir, item.data);
            const notes = try arena.alloc(Diagnostic.Note, item.data.notesLen(zir));
            if (item.data.notes != 0) {
                const block = zir.extraData(Inst.Block, item.data.notes);
                for (notes, zir.extra[block.end..][0..notes.len]) |*note, index| {
                    note.* = zigMessage(tree, lines, zir, zir.extraData(Inst.CompileErrors.Item, index).data);
                }
            }
            const d = try frontendDiagnostic(file_path, syntax, primary, notes).clone(gpa);
            if (n == 0) failure.first.* = d else failure.extra.?.appendAssumeCapacity(d);
        }
        if (syntax) return error.Syntax;
        if (zir.loweringFailed() or failure.extra == null or count == Diagnostics.limit) return error.Lowering;
    }
    var p: Program = .{
        .file_path = file_path,
        .tree = tree,
        .lines = lines,
        .zir = zir,
        .tags = zir.instructions.items(.tag),
        .payloads = zir.instructions.items(.data),
        .syntax_allocator = null,
        .std_root_sibling = if (import_path.stdRelative(file_path)) |path| std.mem.findScalar(u8, path, '/') == null else false,
        // Failed declarations can leave unreachable instructions with
        // uninitialized payloads. Never scan the whole instruction stream.
        .addresses = if (parsed.indexes) |idx| idx.addresses else if (zir.hasCompileErrors()) .empty else try pointer.addresses(arena, &zir),
        .decls = .empty,
        .records = .empty,
        .local_records = try arena.create(LocalRecords),
        .imports = &.{},
        .checks = &.{},
    };
    p.local_records.* = .{ .arena = arena };
    const index = zir.extra[@backingInt(Zir.ExtraIndex.imports)];
    if (index != 0) {
        const header = zir.extraData(Inst.Imports, index);
        const imports = try arena.alloc([]const u8, header.data.imports_len);
        var cursor = header.end;
        for (imports) |*path| {
            const item = zir.extraData(Inst.Imports.Item, cursor);
            path.* = zir.nullTerminatedString(item.data.name);
            cursor = item.end;
        }
        p.imports = imports;
    }
    const decls = zir.getStructDecl(.main_struct_inst).decls;
    try p.decls.ensureTotalCapacity(arena, decls.len);
    var checks: std.ArrayList(Inst.Index) = .empty;
    var structures: std.ArrayList(Inst.Index) = .empty;
    for (decls) |i| {
        const decl = zir.getDeclaration(i);
        switch (decl.kind) {
            .unnamed_test, .@"test", .decltest => continue,
            .@"comptime" => {
                try checks.append(arena, i);
                continue;
            },
            .@"var", .@"const" => {},
        }
        if (decl.name == .empty) return error.UnsupportedDeclaration;
        const name = zir.nullTerminatedString(decl.name);
        if (std.mem.findScalar(u8, name, ':') != null) return error.UnsupportedName;
        const value = try p.indexDecl(arena, name, decl) orelse continue;
        if (p.tag(value) != .extended) continue;
        const container = switch (p.data(value).extended.opcode) {
            .struct_decl => value,
            .this => if (try p.isThisAlias(i)) Inst.Index.main_struct_inst else continue,
            else => continue,
        };
        // Most fieldless declarations are namespaces. Wait for a type use.
        if (zir.getStructDecl(container).field_names.len != 0) try structures.append(arena, i);
    }
    // An annotation of `type` adds nothing to a call that returns a type.
    for (p.decls.values()) |*decl| if (decl.kind == .@"const" and try p.annotatedTypeCall(decl.*)) {
        decl.type_body = null;
    };
    // A field can name an enum declared later in the file.
    for (structures.items) |i| {
        const decl = zir.getDeclaration(i);
        const name = zir.nullTerminatedString(decl.name);
        const value = (try p.result(decl.value_body.?)).toIndex().?;
        if (p.data(value).extended.opcode == .this) {
            // All aliases share the file's nominal type and cached layout.
            if (try p.recordType(.main_struct_inst)) |record| try p.records.put(arena, name, record);
        } else if (try p.namedRecord(name, value)) |record| {
            try p.records.put(arena, name, record);
        }
    }
    p.checks = checks.items;
    return p;
}

/// `const T: type = f(...)`, where this file declares f with a `type` result.
fn annotatedTypeCall(p: *const Program, decl: Decl) !bool {
    const annotation = decl.type_body orelse return false;
    const body = decl.value_body orelse return false;
    if (decl.linkage != .normal or annotation.len != 1 or try p.result(annotation) != .type_type) return false;
    const call = generic.directCall(p.zir, body[0 .. body.len - 1], try p.result(body), &.{}) catch return false;
    const callee = p.decls.get(call.name) orelse return false;
    if (!p.isFunctionDecl(callee)) return false;
    const func = (try p.result(callee.value_body orelse return false)).toIndex() orelse return false;
    return p.tag(func) == .func and p.zir.getFnInfo(func).ret_ty_ref == .type_type;
}

pub fn exportedData(p: *const Program, decl: Decl) bool {
    return decl.linkage == .@"export" and !p.isFunctionDecl(decl);
}

// Exported and explicitly placed constants have linkable addresses even if
// every Zig use is a read.
pub fn hasStorage(p: *const Program, decl: Decl) bool {
    return decl.kind == .@"var" or p.exportedData(decl) or (decl.type_body != null and (decl.linksection_body != null or decl.align_body != null or p.cPointerGlobal(decl)));
}

// A C pointer constant keeps its type through its storage, since the address
// of a global alone would be a single pointer.
fn cPointerGlobal(p: *const Program, decl: Decl) bool {
    if (decl.linkage != .normal) return false;
    const ty = (p.result(decl.type_body orelse return false) catch return false).toIndex() orelse return false;
    if (p.tag(ty) != .ptr_type or p.data(ty).ptr_type.size != .c) return false;
    const body = decl.value_body orelse return false;
    const value = p.result(body) catch return false;
    return (body.len == 1 and value == .null_value) or p.directAddressBody(body, value);
}

/// Unsupported declarations still occupy their names. Check visibility before
/// demanding one, and never interpret extern data as a function prototype.
pub fn checkDecl(p: *const Program, decl: Decl) !void {
    try p.checkAttributes(decl);
    if (decl.linksection_body) |body| {
        const expected: []const u8 = if (p.isFunctionDecl(decl)) ".text" else if (decl.kind == .@"var") ".data" else ".rodata";
        const section = p.sectionName(body) catch return error.UnsupportedDeclaration;
        if (!std.mem.eql(u8, section, expected)) return error.UnsupportedDeclaration;
    }
}

pub fn isFunctionDecl(p: *const Program, decl: Decl) bool {
    return p.tree.tokenTag(p.tree.nodeMainToken(decl.src_node)) == .keyword_fn;
}

// Only section name resolution needs forward references.
fn checkAttributes(p: *const Program, decl: Decl) !void {
    if (decl.lib_name != .empty) {
        const abi = p.libc_abi orelse return error.UnsupportedDeclaration;
        const target = backend.target(abi, &backend.baseline);
        if (!std.zig.target.isLibCLibName(&target, p.zir.nullTerminatedString(decl.lib_name))) return error.UnsupportedDeclaration;
    }
    if (decl.addrspace_body) |body| {
        // On x86_64 .generic is the default for both code and data. Require
        // AstGen's entire literal body so no comptime work is skipped.
        if (body.len != 3 or p.tag(body[0]) != .extended or p.tag(body[1]) != .decl_literal or
            try p.result(body) != body[1].toRef()) return error.UnsupportedDeclaration;
        const ty = p.data(body[0]).extended;
        const field = p.zir.extraData(Inst.Field, p.data(body[1]).pl_node.payload_index).data;
        if (ty.opcode != .std_lang_value or ty.small != @backingInt(Inst.StdLangValue.address_space) or
            field.lhs != body[0].toRef() or !std.mem.eql(u8, p.zir.nullTerminatedString(field.field_name_start), "generic")) return error.UnsupportedDeclaration;
    }
    if (decl.linkage == .@"extern" and !p.isFunctionDecl(decl)) return error.UnsupportedDeclaration;
    if (decl.align_body == null and decl.linksection_body == null) return;
    if (decl.linkage == .@"extern" or (decl.is_threadlocal and decl.linksection_body != null)) return error.UnsupportedDeclaration;
    // Sema evaluates the alignment in the array's declaring namespace.
    if (decl.linksection_body == null and (try p.staticArray(decl) or p.arrayBlock(decl, null) != null)) return;
    if (!p.isFunctionDecl(decl) and !(decl.kind == .@"const" and decl.linksection_body == null and p.selfInitializer(decl))) {
        const ty = decl.type_body orelse return error.UnsupportedDeclaration;
        if (ty.len == 1) {
            _ = intType(try p.result(ty)) catch return error.UnsupportedDeclaration;
        } else {
            if (decl.kind != .@"var" or decl.linksection_body != null) return error.UnsupportedDeclaration;
            const last = ty[ty.len - 2];
            const named = (p.tag(last) == .decl_val or p.tag(last) == .field_ptr_load) and try p.result(ty) == last.toRef();
            if (!named and !try p.namedOptionalBody(ty)) return error.UnsupportedDeclaration;
        }
    }
    _ = try p.declAlignment(decl);
}

fn indexDecl(p: *Program, arena: Allocator, name: []const u8, decl: Decl) !?Inst.Index {
    const slot = try p.decls.getOrPut(arena, name);
    if (slot.found_existing) return error.DuplicateName;
    slot.value_ptr.* = decl;
    if (decl.kind == .@"var") return null;
    // Test discovery validates exports only when it reaches their namespace.
    if (decl.linkage != .@"export") p.checkAttributes(decl) catch return null;
    const body = decl.value_body orelse return null;
    const value = (p.result(body) catch return null).toIndex() orelse return null;
    // AstGen anchors functions at their prototypes. Compare the entire
    // definition when deciding whether an old body is still valid.
    if (generic.isRegular(p.zir, value) or p.tag(value) == .func_fancy)
        slot.value_ptr.src_node = p.data(value).pl_node.src_node.toAbsolute(decl.src_node);
    return value;
}

pub fn literalSentinelSlice(p: *const Program, body: []const Inst.Index, ref: Inst.Ref) !?pointer.Info {
    if (body.len < 2 or body[body.len - 2].toRef() != ref) return null;
    const ptr = try pointer.terminated(&p.zir, ref) orelse return null;
    if (ptr.passing != .slice_z or ptr.elem.toIndex() != null) return null;
    const end = try p.literalSentinel(body[0 .. body.len - 2], ptr.elem, ptr.sentinel);
    const info = try pointer.Info.init(try intType(ptr.elem), .slice, .{ .is_const = true, .is_volatile = false, .allow_zero = false }, end);
    return info;
}

fn optionalSentinelBytes(p: *const Program, field: aggregate.Field) !bool {
    const i = field.ty.toIndex() orelse return false;
    if (p.tag(i) != .optional_type) return false;
    const body = field.type_body;
    const ptr = try p.literalSentinelSlice(body[0 .. body.len - 1], p.data(i).un_node.operand) orelse return false;
    return ptr.child == ir.Width.byte.integer() and ptr.sentinel == 0;
}

pub fn sliceField(p: *const Program, body: []const Inst.Index, ref: Inst.Ref) !?Record.FieldType {
    if (body.len == 4 and body[2].toRef() == ref and p.tag(body[0]) == .ptr_type and p.tag(body[1]) == .optional_type and p.data(body[1]).un_node.operand == body[0].toRef()) {
        if (try pointer.decode(&p.zir, ref)) |view| if (view.passing == .writable and view.elem == body[1].toRef()) {
            if (try p.optionalElement(view.elem)) |elem| if (elem == .slice) return .{ .descriptor_ptr = elem.slice };
        };
    }
    if (try p.literalSentinelSlice(body, ref)) |ptr| {
        if (ptr.child == ir.Width.byte.integer() and ptr.sentinel == 0) return .{ .sentinel_slice = .{ .optional = false, .end = .zero_byte } };
        return .{ .sentinel_slice = .{ .optional = false, .end = .{ .integer = ptr } } };
    }
    if (body.len > 3 or (body.len > 1 and body[body.len - 2].toRef() != ref)) return null;
    // Named aligned slices need the declaring container's lookup in autoField.
    if (body.len == 3 and p.tag(body[0]) == .decl_val and p.tag(body[1]) == .ptr_type and p.data(body[1]).ptr_type.flags.has_align) return null;
    const view = try pointer.decode(&p.zir, ref) orelse return null;
    if (body.len == 3 and view.elem != body[0].toRef()) return null;
    if ((view.passing == .slice_z or view.passing == .mutable_slice_z) and view.elem == .u8_type)
        return .{ .sentinel_slice = .{ .optional = false, .end = .zero_byte, .passing = view.passing } };
    if (!view.passing.isMany() and view.passing != .slice and view.passing != .mutable_slice) return null;
    const elem: Element = if (try pointer.decode(&p.zir, view.elem)) |child| blk: {
        if (view.passing.isC()) return null;
        if (view.passing == .slice and child.passing == .many_z and child.elem == .u8_type) return .slice_string;
        break :blk Element.sliceType(child) catch return null;
    } else if (view.elem == .void_type and !view.passing.isMany())
        .{ .scalar = .void_value }
    else if (!view.passing.isMany())
        .{ .scalar = Scalar.fromElementRef(view.elem) catch return null }
    else
        .{ .scalar = .{ .integer = intType(view.elem) catch return null } };
    if (view.passing.isMany()) return .{ .many = .{ .elem = elem, .passing = view.passing } };
    return .{ .slice = .{ .elem = elem, .writable = view.passing == .mutable_slice } };
}

pub fn siblingManyField(p: *const Program, owner: Inst.Index, field: aggregate.Field) !?Record.FieldType {
    const body = field.type_body;
    if (body.len != 3 or p.tag(body[0]) != .decl_val or body[1].toRef() != field.ty or p.tag(body[1]) != .ptr_type) return null;
    const ptr = (pointer.decode(&p.zir, field.ty) catch return null) orelse return null;
    if ((ptr.passing != .many and ptr.passing != .mutable_many) or ptr.elem != body[0].toRef()) return null;
    const elem = try p.siblingIntegerElement(owner, ptr.elem) orelse return null;
    return .{ .many = .{ .elem = elem, .passing = ptr.passing } };
}

pub fn siblingIntegerElement(p: *const Program, owner: Inst.Index, ref: Inst.Ref) !?Element {
    if (p.tag(ref.toIndex() orelse return null) != .decl_val) return null;
    const index = try p.signatureMember(.{ .owner = owner, .scope = .file }, ref) orelse return null;
    const decl = p.zir.getDeclaration(index);
    if (decl.kind != .@"const" or decl.type_body != null or decl.linkage != .normal) return null;
    const alias = decl.value_body orelse return null;
    if (alias.len != 1) return null;
    try p.checkDecl(decl);
    const int = intType(try p.result(alias)) catch return null;
    return .{ .scalar = .{ .integer = int } };
}

fn fieldBody(p: *const Program, decl: Decl) ![]const Inst.Index {
    try p.checkDecl(decl);
    if (decl.kind != .@"const" or decl.type_body != null) return error.UnsupportedSignature;
    // Cached file layouts survive ABI changes. Only fold invariant facts.
    return p.selectedSwitch(decl.value_body orelse return error.UnsupportedSignature, null);
}

pub fn selectedSwitch(p: *const Program, body: []const Inst.Index, platform: ?backend.Platform) ![]const Inst.Index {
    const i = (try p.result(body)).toIndex() orelse return body;
    if (p.tag(i) != .switch_block) return body;
    try p.checkSelector(body, i);
    return p.targetArm(platform, i);
}

// Resolve aliases inside the declaring container, not in the file namespace.
// The selected declaration, rather than the alias, owns the method symbols.
pub fn nestedAlias(p: *const Program, scope: names.Scope, decls: []const Inst.Index, first: Decl, platform: ?backend.Platform) !Decl {
    var decl = first;
    for (0..alias_limit) |_| {
        try p.checkDecl(decl);
        if (decl.kind != .@"const" or decl.type_body != null or decl.linkage != .normal) return error.UnsupportedSignature;
        const body = try p.selectedSwitch(decl.value_body orelse return error.UnsupportedSignature, platform);
        decl.value_body = body;
        if (body.len != 2 or p.tag(body[0]) != .decl_val or try p.result(body) != body[0].toRef()) return decl;
        const member = try names.findMember(&p.zir, scope, decls, try p.declName(body[0].toRef())) orelse return decl;
        decl = p.zir.getDeclaration(member);
    }
    return error.NameTooDeep;
}

// File layouts survive ABI changes. Fold only predicates whose answer is
// fixed across all supported ABIs, including aliases of builtin queries.
pub fn invariantBody(p: *const Program, body: []const Inst.Index) ![]const Inst.Index {
    const block = (try p.result(body)).toIndex() orelse return body;
    if (p.tag(block) != .block and p.tag(block) != .block_inline) return body;
    try p.checkSelector(body, block);
    return p.invariantArm(block);
}

fn invariantArm(p: *const Program, block: Inst.Index) ![]const Inst.Index {
    const branch = try p.conditional(block);
    try p.checkSelector(p.blockBody(block), branch.condition.toIndex() orelse block);
    const ref = try p.unalias(branch.condition, null);
    const yes = if (ref == .bool_true or ref == .bool_false) ref == .bool_true else blk: {
        var query = backend.query(&p.zir, ref.toIndex() orelse return error.UnsupportedExpression) orelse return error.UnsupportedExpression;
        query.subject = try p.unalias(query.subject, null);
        const cmp = query.bind(&p.zir, null) orelse return error.UnsupportedExpression;
        if (!p.builtinNamespace(cmp.namespace)) return error.UnsupportedExpression;
        break :blk (try cmp.resolve(.builtin)).?;
    };
    return if (yes) branch.yes else branch.no;
}

pub fn nestedField(p: *const Program, decls: []const Inst.Index, prefix: []const u8, name: []const u8) anyerror!?Record.FieldType {
    const member = try names.findMember(&p.zir, .local, decls, name) orelse return null;
    if (std.mem.countScalar(u8, prefix, ':') >= alias_limit) return error.NameTooDeep;
    const decl = try p.nestedAlias(.local, decls, p.zir.getDeclaration(member), null);
    const body = try p.invariantBody(decl.value_body.?);
    if (body.len == 1) return .{ .scalar = try Scalar.fromElementRef(try p.result(body)) };
    if (try p.vectorField(try p.result(body))) |ty| return ty;
    if (body.len != 2 or try p.result(body) != body[0].toRef()) return error.UnsupportedSignature;
    const child = body[0];
    if (p.tag(child) == .decl_val) {
        const owner = try p.enumDecl(child.toRef());
        const field = try p.enumField(owner.name, owner.inst);
        return field;
    }
    if (p.tag(child) != .extended) return error.UnsupportedSignature;
    const cache = p.local_records;
    if (cache.types.get(child)) |r| return .{ .record = r orelse return error.UnsupportedSignature };
    const child_name = p.zir.nullTerminatedString(decl.name);
    if (std.mem.findScalar(u8, child_name, ':') != null) return error.UnsupportedName;
    const qualified = try cache.arena.print("{s}:{s}", .{ prefix, child_name });
    if (p.data(child).extended.opcode == .enum_decl) {
        const field = try p.enumField(qualified, child);
        return field;
    }
    if (p.data(child).extended.opcode != .struct_decl) return error.UnsupportedSignature;
    return .{ .record = (try p.nestedRecord(qualified, child)).record };
}

fn nestedRecord(p: *const Program, qualified: []const u8, child: Inst.Index) anyerror!Argument.RecordType {
    const cache = p.local_records;
    const record = try p.namedRecord(qualified, child) orelse return error.UnsupportedSignature;
    const ty: Argument.RecordType = .{ .record = record, .symbol = try cache.arena.print("{s}:{s}", .{ p.file_path, qualified }) };
    try cache.nested.put(cache.arena, qualified, ty);
    return ty;
}

// Only by-value edges need the child layout during indexing.
fn namedRecord(p: *const Program, name: []const u8, value: Inst.Index) anyerror!?*const Record {
    const cache = p.local_records;
    if (cache.types.get(value)) |record| return record;
    try cache.types.put(cache.arena, value, null);
    // Indexing a name doesn't demand its layout. Leave an oversized record
    // uncached as a concrete type so Sema can diagnose it at first use.
    const record = p.makeRecord(cache.arena, name, value, null, null) catch |err| switch (err) {
        error.Overflow => null,
        else => return err,
    };
    cache.types.getPtr(value).?.* = record;
    return record;
}

fn aggregateDecl(p: *const Program, decl: Decl) !Inst.Index {
    const body = try p.fieldBody(decl);
    if (body.len != 2 or try p.result(body) != body[0].toRef() or p.tag(body[0]) != .extended) return error.UnsupportedSignature;
    return switch (p.data(body[0]).extended.opcode) {
        .struct_decl, .union_decl => body[0],
        else => error.UnsupportedSignature,
    };
}

pub fn recordDecl(p: *const Program, decl: Decl) !Inst.Index {
    const owner = try p.aggregateDecl(decl);
    if (p.data(owner).extended.opcode != .struct_decl) return error.UnsupportedSignature;
    return owner;
}

fn pointedRecord(p: *const Program, ref: Inst.Ref) !*const Record {
    const name = try p.declName(ref);
    if (p.records.get(name)) |record| return record;
    const child = try p.recordDecl(p.decls.get(name) orelse return error.UnsupportedSignature);
    return try p.namedRecord(name, child) orelse error.UnsupportedSignature;
}

// Identify a struct or union pointee without asking for its layout.
// A null peer lifts the other operand's pointer type to the same optional.
pub fn optionalRecordPointer(p: *const Program, arena: Allocator, f: aggregate.Field, container: Inst.Index, resolver: anytype) !?Record.FieldType {
    const i = f.ty.toIndex() orelse return null;
    const body = f.type_body;
    const child = if (p.tag(i) == .optional_type and body.len >= 4 and body[body.len - 2] == i) blk: {
        const ref = body[body.len - 3].toRef();
        if (p.data(i).un_node.operand != ref) return error.UnsupportedSignature;
        break :blk ref;
    } else if (body.len == 2 and body[0] == i and p.tag(i) == .extended and p.data(i).extended.opcode == .typeof_peer) blk: {
        const ext = p.data(i).extended;
        const peer = p.zir.extraData(Inst.TypeOfPeer, ext.operand);
        const args = p.zir.refSlice(peer.end, ext.small);
        if (args.len != 2 or (args[0] != .null_value and args[1] != .null_value)) return null;
        const steps = p.zir.bodySlice(peer.data.body_index, peer.data.body_len);
        if (steps.len != 4 or try generic.operand(p.zir, i, steps[3]) != .void_value) return null;
        const cast = if (args[0] == .null_value) args[1] else args[0];
        if (cast != steps[2].toRef() or p.tag(steps[2]) != .as_node) return null;
        const as = p.zir.extraData(Inst.As, p.data(steps[2]).pl_node.payload_index).data;
        if (as.operand != .undef or as.dest_type != steps[1].toRef()) return null;
        break :blk as.dest_type;
    } else return null;
    const ptr = try pointer.decode(&p.zir, child) orelse return null;
    if (ptr.passing != .read_only and ptr.passing != .writable) return null;
    var elem = try generic.castTarget(p.zir, ptr.elem);
    if (@TypeOf(resolver) != @TypeOf(null) and p == &resolver.sema.file.program and f.default_body == null and body.len >= 4) {
        if (elem.toIndex()) |idx| if (p.tag(idx) == .call and body[body.len - 4] == idx) {
            const record = try resolver.generatedRecord(resolver.sema.caller.decl, idx, null, null);
            return .{ .optional_single = .recordPointer(record, ptr.passing == .writable) };
        };
    }
    // Keep the extent for coercion and indexing. The field stores only an
    // address, so computing its layout never needs the array's stride.
    var len: ?u32 = null;
    if (elem.toIndex()) |idx| if (p.tag(idx) == .array_type) {
        const array = p.storeOperands(idx);
        len = try p.fieldDimension(container, array.lhs, resolver) orelse return error.UnsupportedSignature;
        elem = array.rhs;
    };
    var local_child: ?Inst.Index = null;
    const target: ?names.Path = if (names.isThis(&p.zir, elem)) null else blk: {
        if (namespace.structIndex(&p.zir, elem)) |owner| {
            local_child = owner;
            break :blk null;
        }
        if (@TypeOf(resolver) != @TypeOf(null)) if (try resolver.siblingStruct(container, elem)) |owner| {
            local_child = owner;
            break :blk null;
        };
        if (elem.toIndex()) |idx| if (p.tag(idx) == .field_ptr_load) {
            const field = try p.namedPointerField(arena, container, .{ .elem = elem, .passing = ptr.passing });
            const path = field.record_pointer.target orelse return error.UnsupportedSignature;
            if (path.start == .decl and container != .main_struct_inst and try names.findMember(&p.zir, .file, p.zir.typeDecls(container), path.start.decl) != null) return error.UnsupportedSignature;
            break :blk path;
        };
        const name = try p.declName(elem);
        const decl = p.decls.get(name) orelse {
            if (container != .main_struct_inst) if (try names.findMember(&p.zir, .local, p.zir.typeDecls(container), name)) |member| {
                if (try p.isThisAlias(member)) break :blk null;
            };
            return error.UnsupportedSignature;
        };
        if (len == null) if (try p.opaqueDecl(decl)) |opaque_owner| {
            if (container != .main_struct_inst and try names.findMember(&p.zir, .local, p.zir.typeDecls(container), name) != null) return error.UnsupportedSignature;
            local_child = opaque_owner;
            break :blk null;
        };
        // Preserve the alias as the lookup root. The pointed-to declaration
        // belongs to another namespace and has no local container index.
        if (len == null) {
            const alias = try p.fieldBody(decl);
            const ref = try p.result(alias);
            if (ref.toIndex()) |i_alias| if (p.tag(i_alias) == .field_ptr_load or p.tag(i_alias) == .import) {
                try Files.checkAlias(p, alias[0 .. alias.len - 1], ref);
                if (container != .main_struct_inst and try names.findMember(&p.zir, .local, p.zir.typeDecls(container), name) != null) return error.UnsupportedSignature;
                break :blk .decl(name);
            };
        }
        const owner = try p.aggregateDecl(decl);
        // The file queue checks comptime declarations on a named self-reference.
        const scope: names.Scope = if (owner == container) .file else .local;
        if (container != .main_struct_inst and try names.findMember(&p.zir, scope, p.zir.typeDecls(container), name) != null) return error.UnsupportedSignature;
        break :blk if (owner == container) null else .decl(name);
    };
    if (f.default_body) |init| {
        const ref = try p.result(init);
        if ((init.len != 1 or ref != .null_value) and !p.directAddressBody(init, ref)) return error.UnsupportedSignature;
    }
    return .{ .record_pointer = .{ .target = target, .local_child = local_child, .array_len = len, .writable = ptr.passing == .writable, .optional = true } };
}

pub fn vectorField(p: *const Program, ref: Inst.Ref) !?Record.FieldType {
    const i = ref.toIndex() orelse return null;
    if (p.tag(i) != .vector_type) return null;
    const v = try p.literalVector(i);
    if (v.lane.child().is(.bool_type)) {
        if (v.len == 0 or v.len > Vector.max_lanes) return error.UnsupportedSignature;
    } else _ = try v.storageLane();
    return .{ .vector = v };
}

fn lexicalVector(p: *const Program, owner: Inst.Index, name: []const u8) !?Vector {
    const path = names.Path.decl(name);
    const scope = try namespace.lexicalScope(&p.zir, &p.decls, owner, path) orelse return null;
    const member = (try namespace.siblingDecl(&p.zir, scope, path)).?;
    const decl = p.zir.getDeclaration(member);
    if (decl.kind != .@"const" or decl.type_body != null or decl.linkage != .normal) return null;
    const ty = (try p.result(try p.fieldBody(decl))).toIndex() orelse return null;
    if (p.tag(ty) != .vector_type) return null;
    const vector = try p.literalVector(ty);
    return vector;
}

pub fn capturedVectorField(p: *const Program, owner: Inst.Index, slot: u16) !?Record.FieldType {
    const captures = namespace.captures(&p.zir, owner);
    if (slot >= captures.len) return null;
    const capture = captures[slot].unwrap();
    if (capture != .instruction) return null;
    return p.vectorField(capture.instruction.toRef());
}

fn siblingOpaque(p: *const Program, container: Inst.Index, ref: Inst.Ref) !?Inst.Index {
    if (p.tag(ref.toIndex() orelse return null) != .decl_val) return null;
    const index = try names.findMember(&p.zir, if (container == .main_struct_inst) .file else .local, p.zir.typeDecls(container), try p.declName(ref)) orelse return null;
    return p.opaqueDecl(p.zir.getDeclaration(index));
}

fn opaqueDecl(p: *const Program, decl: Decl) !?Inst.Index {
    const child = namespace.container(&p.zir, decl) orelse return null;
    if (p.data(child).extended.opcode != .opaque_decl) return null;
    try p.checkDecl(decl);
    return child;
}

pub fn namedPointerField(p: *const Program, arena: Allocator, container: Inst.Index, ptr: pointer.Type) !Record.FieldType {
    if (ptr.passing != .read_only and ptr.passing != .writable) return error.UnsupportedSignature;
    var fields: [names.max_fields][]const u8 = undefined;
    var path = try names.read(&p.zir, ptr.elem, null, &fields);
    if (path.start == .decl) {
        if (path.fields.len == 0 and container != .main_struct_inst) {
            const member = try names.findMember(&p.zir, .file, p.zir.typeDecls(container), path.start.decl) orelse outer: {
                const scope = try namespace.lexicalScope(&p.zir, &p.decls, container, path) orelse break :outer null;
                break :outer try namespace.siblingDecl(&p.zir, scope, path);
            };
            if (member) |index| {
                const decl = p.zir.getDeclaration(index);
                // A qualified alias names a pointee in another namespace. Keep
                // its path relative to the field's file for lookup and replay.
                const body = try p.fieldBody(decl);
                const ref = try p.result(body);
                if (ref.toIndex()) |i| if (p.tag(i) == .field_ptr_load) {
                    try Files.checkAlias(p, body[0 .. body.len - 1], ref);
                    const target = try names.read(&p.zir, ref, null, &fields);
                    if (target.start == .decl and !p.decls.contains(target.start.decl)) return error.UnsupportedSignature;
                    return .{ .record_pointer = .{ .target = try target.clone(arena), .writable = ptr.passing == .writable } };
                };
                if (namespace.container(&p.zir, decl)) |child| if (p.data(child).extended.opcode == .union_decl)
                    return .{ .record_pointer = .{ .target = null, .local_child = child, .writable = ptr.passing == .writable } };
                const child = try p.opaqueDecl(decl) orelse try p.recordDecl(decl);
                return .{ .record_pointer = .{ .target = null, .local_child = child, .writable = ptr.passing == .writable } };
            }
        }
        const decl = p.decls.get(path.start.decl) orelse return error.UnsupportedSignature;
        if (path.fields.len == 0 and container == .main_struct_inst) if (try p.opaqueDecl(decl)) |child|
            return .{ .record_pointer = .{ .target = null, .local_child = child, .writable = ptr.passing == .writable } };
        if (path.fields.len == 0 and namespace.container(&p.zir, decl) == container)
            return .{ .record_pointer = .{ .target = null, .writable = ptr.passing == .writable } };
    }
    path.fields = try arena.dupe([]const u8, path.fields);
    return .{ .record_pointer = .{ .target = path, .writable = ptr.passing == .writable } };
}

fn packedRecordField(p: *const Program, f: aggregate.Field, inst: Inst.Index) !?Record.FieldType {
    if (f.fixed or f.default_body != null) return null;
    const child = p.zir.getStructDecl(inst);
    if (child.layout != .@"packed" or child.field_names.len == 0) return null;
    if (child.field_align_body_lens != null or child.field_comptime_bits != null) return error.UnsupportedSignature;
    var layout: PackedLayout = .{ .overlay = false };
    var it = child.iterateFields();
    while (it.next()) |field| {
        const ref = try p.scalarBody(field.type_body);
        _ = try layout.place(try p.typeValue(if (ref == .bool_type) .u1_type else ref).integer());
    }
    const backing = if (child.backing_int_type_body) |body| try p.typeValue(try p.scalarBody(body)).integer() else null;
    const int = try layout.finish(backing);
    if (int.bits() == 0 or int.bits() > 64) return error.UnsupportedSignature;
    return .{ .packed_record = .{ .file = p.file_path, .inst = inst, .int = int } };
}

fn fieldRecordChild(p: *const Program, container: Inst.Index, child: Inst.Index, parent: ?Enclosing) !?*const Record {
    if (p.tag(child) == .decl_val) {
        const name = try p.declName(child.toRef());
        const decl = p.decls.get(name) orelse return null;
        const inst = p.recordDecl(decl) catch return null;
        return p.namedRecord(name, inst);
    }
    if (p.tag(child) == .extended and p.data(child).extended.opcode == .struct_decl) return p.namedRecord("", child);
    return p.capturedRecord(container, child.toRef(), parent);
}

// A file-local prototype fixes the field kind without resolving its parameter
// types. Keep the full path for the same checked lookup as a parameter on use.
pub fn namedCallbackField(p: *const Program, f: aggregate.Field) !bool {
    if (f.type_body.len < 4 or f.default_body != null or f.fixed) return false;
    const ptr = (pointer.decode(&p.zir, f.ty) catch return false) orelse return false;
    if (ptr.passing != .read_only or p.tag(ptr.elem.toIndex() orelse return false) != .field_ptr_load) return false;
    var fields: [names.max_fields][]const u8 = undefined;
    const path = names.read(&p.zir, ptr.elem, null, &fields) catch return false;
    const decl = try p.localPathDecl(path, null) orelse return false;
    const body = decl.value_body orelse return false;
    return decl.kind == .@"const" and decl.type_body == null and body.len == 2 and p.isPrototype(try p.result(body));
}

fn fileCallbackField(p: *const Program, body: []const Inst.Index) !?Record.FieldType {
    if (body.len < 3 or !p.isPrototype(body[0].toRef())) return null;
    const ptr = try pointer.decode(&p.zir, try p.result(body)) orelse return error.UnsupportedSignature;
    if (ptr.passing != .read_only or ptr.elem != body[0].toRef()) return null;
    return .{ .callback = .{ .file_alias = body } };
}

fn autoField(p: *const Program, arena: Allocator, f: aggregate.Field, container: Inst.Index, prefix: []const u8, resolver: anytype) anyerror!Record.FieldType {
    const parent = if (@TypeOf(resolver) == @TypeOf(null)) null else resolver.enclosing;
    if (parent) |scope| if (f.default_body != null and f.type_body.len == 3 and f.ty == f.type_body[1].toRef()) {
        if (try pointer.decode(&p.zir, f.ty)) |ptr| if ((ptr.passing == .read_only or ptr.passing == .writable) and ptr.elem == f.type_body[0].toRef()) {
            const slot = generic.captureSlot(p.zir, f.type_body[0]) orelse return error.UnsupportedSignature;
            if (!namespace.capturedSelf(&p.zir, p.zir.typeDecls(scope.owner), container, slot)) return error.UnsupportedSignature;
            return .{ .record_pointer = .{ .target = null, .writable = ptr.passing == .writable } };
        };
    };
    const anonymous = prefix.len == 0 and container != .main_struct_inst and p.zir.getStructDecl(container).name_strategy == .anon;
    if (!f.fixed) if (try p.optionalCallbackBody(f.type_body)) |ptr| {
        if (f.default_body) |body| if (body.len != 1 or try p.result(body) != .null_value) return error.UnsupportedSignature;
        return .{ .callback = .{ .optional = ptr } };
    };
    if (!f.fixed and f.type_body.len == 3) if (try p.optionalName(f.ty)) |child| {
        if (child == f.type_body[0].toRef() and try p.scopedCallbackAlias(child, .{ .owner = container, .scope = .file }, resolver) != null) {
            if (f.default_body) |body| if (body.len != 1 or try p.result(body) != .null_value) return error.UnsupportedSignature;
            const decl = p.decls.get(try p.declName(child)).?;
            return .{ .callback = .{ .optional = (try p.result(decl.value_body.?)).toIndex().? } };
        }
    };
    if (try p.optionalRecordPointer(arena, f, container, resolver)) |ty| return ty;
    // *const ?*const T stores the address of an optional slot. Check the
    // whole type body, including the capture supplying a local record.
    if (f.type_body.len == 5 and f.default_body == null and f.ty == f.type_body[3].toRef() and p.tag(f.type_body[2]) == .optional_type) {
        const outer = try pointer.decode(&p.zir, f.ty) orelse return error.UnsupportedSignature;
        const inner = try pointer.decode(&p.zir, f.type_body[1].toRef()) orelse return error.UnsupportedSignature;
        if (outer.passing != .read_only or outer.elem != f.type_body[2].toRef() or
            p.data(f.type_body[2]).un_node.operand != f.type_body[1].toRef() or
            inner.passing != .read_only or inner.elem != f.type_body[0].toRef()) return error.UnsupportedSignature;
        if (try p.capturedRecord(container, inner.elem, parent)) |record| return .{ .indirect_optional = .{ .record = record } };
        const slice = try pointer.decode(&p.zir, inner.elem) orelse return error.UnsupportedSignature;
        if (slice.passing != .slice or slice.elem != .u8_type) return error.UnsupportedSignature;
        return .{ .indirect_optional = .{ .slice = .{ .child = .{ .integer = ir.Width.byte.integer() }, .writable = false, .optional = false } } };
    }
    if (try p.namedCallbackField(f)) return .{ .callback = .{ .deferred = f.type_body } };
    const callback = if (f.fixed and f.type_body.len == 2 and f.ty == f.type_body[0].toRef() and p.tag(f.type_body[0]) == .block_inline)
        try p.functionCallback(f.type_body[0], null, p.local_records.arena, container) orelse return error.UnsupportedSignature
    else
        p.resolveCallback(f.type_body[0], f.type_body, null, p.local_records.arena, container) catch |err| {
            if (err == error.IncompleteResult and f.default_body == null) return .{ .callback = .{ .deferred = f.type_body } };
            return err;
        };
    if (callback) |sig| {
        const target = if (f.default_body) |body| blk: {
            const ref = try p.result(body);
            if (!f.fixed and body.len == 1 and ref == .undef) break :blk "";
            if (body.len != 2 and !(body.len == 3 and p.tag(body[0]) == .validate_ref_ty)) return error.UnsupportedSignature;
            if (ref != body[body.len - 2].toRef()) return error.UnsupportedSignature;
            break :blk try p.declName(ref);
        } else "";
        return .{ .callback = .{ .known = .{ .signature = sig, .default_name = target } } };
    }
    if (f.type_body.len == 2 and f.type_body[0].toRef() == f.ty and f.default_body != null and !try p.undefinedDefault(f.default_body.?)) {
        if (try pointer.decode(&p.zir, f.ty)) |ptr| {
            if (ptr.passing == .read_only and ptr.elem.toIndex() == null)
                return .{ .single = .{ .child = .{ .integer = try intType(ptr.elem) }, .passing = ptr.passing } };
        }
    }
    if (f.type_body.len >= 2 and f.type_body[f.type_body.len - 2].toRef() == f.ty and f.default_body == null) {
        const root = f.type_body[f.type_body.len - 2];
        var alignment: ?std.mem.Alignment = null;
        const view: ?pointer.Type = if (p.tag(root) == .ptr_type and p.data(root).ptr_type.flags.has_align) blk: {
            const ptr = try pointer.aligned(&p.zir, p.data(root).ptr_type);
            if (ptr.size != .slice or ptr.allow_zero or p.tag(f.type_body[0]) != .decl_val) return error.UnsupportedSignature;
            alignment = try pointer.byteAlignment(try p.integer(ptr.alignment));
            break :blk .{ .elem = ptr.child, .passing = ptr.passing() };
        } else try pointer.decode(&p.zir, f.ty);
        if (view) |ptr| {
            if (ptr.passing == .slice or ptr.passing == .mutable_slice) {
                if (@TypeOf(resolver) != @TypeOf(null) and prefix.len == 0) if (ptr.elem.toIndex()) |child| {
                    if (p.tag(child) == .field_ptr_load) {
                        try p.checkSelector(f.type_body, f.ty.toIndex().?);
                        if (anonymous) if (try resolver.fileRecord(ptr.elem, .value)) |record|
                            return .{ .slice = .{ .elem = .{ .record = record }, .writable = ptr.passing == .mutable_slice } };
                        const elem = try resolver.mutableSliceElement(ptr.elem);
                        return .{ .slice = .{ .elem = elem, .writable = ptr.passing == .mutable_slice } };
                    }
                };
                const elem = f.type_body[0];
                if (@TypeOf(resolver) != @TypeOf(null) and f.type_body.len == 4 and p.tag(f.type_body[1]) == .optional_type and
                    ptr.elem == f.type_body[1].toRef() and p.data(f.type_body[1]).un_node.operand == elem.toRef() and
                    try resolver.siblingStruct(container, elem.toRef()) == container)
                    return .{ .record_slice = .{ .target = null, .writable = ptr.passing == .mutable_slice, .optional_element = true } };
                if (f.type_body.len != 3 or ptr.elem != elem.toRef()) return error.UnsupportedSignature;
                if (namespace.structIndex(&p.zir, ptr.elem)) |child| {
                    const record = try p.recordType(child) orelse return error.UnsupportedSignature;
                    return .{ .slice = .{ .elem = .{ .record = record }, .writable = ptr.passing == .mutable_slice } };
                }
                if (@TypeOf(resolver) != @TypeOf(null) and p == &resolver.file.program and resolver.file == resolver.sema.file) if (generic.captureSlot(p.zir, elem)) |slot| {
                    const capture = p.zir.getStructDecl(container).captures[slot].unwrap();
                    if (capture == .instruction and namespace.structIndex(&p.zir, capture.instruction.toRef()) != null) {
                        const record = try resolver.sema.bodyRecord(capture.instruction) orelse return error.UnsupportedSignature;
                        return .{ .slice = .{ .elem = .{ .record = record }, .writable = ptr.passing == .mutable_slice } };
                    }
                    if (capture == .instruction and p.tag(capture.instruction) == .extended and p.data(capture.instruction).extended.opcode == .enum_decl) {
                        const e = try resolver.sema.fileEnum(resolver.file, capture.instruction, null);
                        // The layout outlives this lowering's enum table.
                        const saved = try Argument.forCall(arena, &.{.{ .inline_enum = e }});
                        return .{ .slice = .{ .elem = .{ .enumeration = saved[0].inline_enum }, .writable = ptr.passing == .mutable_slice } };
                    }
                };
                if (try p.capturedRecord(container, ptr.elem, parent)) |child|
                    return .{ .slice = .{ .elem = .{ .record = child }, .writable = ptr.passing == .mutable_slice } };
                // A recursive edge needs only the descriptor layout. Resolve
                // the element in its declaring file when the slice is used.
                var target: ?names.Path = null;
                if (p.tag(elem) != .extended or p.data(elem).extended.opcode != .this) {
                    if (p.tag(elem) != .decl_val) return error.UnsupportedSignature;
                    const name = try p.declName(ptr.elem);
                    switch (try names.lookup(&p.zir, &p.decls, .{ .owner = container, .scope = .local }, name)) {
                        .sibling => |member| _ = try p.recordDecl(p.zir.getDeclaration(member)),
                        .file => |index| _ = p.recordDecl(p.decls.values()[index]) catch |err| {
                            if (@TypeOf(resolver) != @TypeOf(null) and p == &resolver.file.program and alignment == null) {
                                if (try resolver.taggedResult(ptr.elem)) |tagged|
                                    return .{ .slice = .{ .elem = try resolver.taggedElement(tagged), .writable = ptr.passing == .mutable_slice } };
                            }
                            return err;
                        },
                        .missing => {
                            const outer = try namespace.lexicalScope(&p.zir, &p.decls, container, .decl(name)) orelse return error.UnsupportedSignature;
                            const member = (try namespace.siblingDecl(&p.zir, outer, .decl(name))).?;
                            _ = try p.recordDecl(p.zir.getDeclaration(member));
                        },
                    }
                    target = .decl(name);
                }
                return .{ .record_slice = .{ .target = target, .writable = ptr.passing == .mutable_slice, .alignment = alignment } };
            }
            if (ptr.passing != .read_only and ptr.passing != .writable) return error.UnsupportedSignature;
            if (ptr.elem == .anyopaque_type) return .{ .context = ptr.passing == .writable };
            if (f.type_body.len == 2 and ptr.elem.toIndex() == null) return .{ .single = .{
                .child = if (ptr.elem == .void_type) .void_value else try Scalar.fromRef(ptr.elem),
                .passing = ptr.passing,
            } };
            if (f.type_body.len < 3) return error.UnsupportedSignature;
            const elem = f.type_body[f.type_body.len - 3];
            if (ptr.elem != elem.toRef()) return error.UnsupportedSignature;
            if (namespace.structIndex(&p.zir, ptr.elem)) |child|
                return .{ .record_pointer = .{ .target = null, .writable = ptr.passing == .writable, .local_child = child } };
            if (@TypeOf(resolver) != @TypeOf(null) and p.tag(elem) == .optional_type) {
                const child = try resolver.siblingStruct(container, p.data(elem).un_node.operand) orelse return error.UnsupportedSignature;
                return .{ .record_pointer = .{ .target = null, .writable = ptr.passing == .writable, .optional_child = child } };
            }
            const target: ?names.Path = if (p.tag(elem) == .extended and p.data(elem).extended.opcode == .this) null else blk: {
                if (@TypeOf(resolver) != @TypeOf(null)) if (generic.captureSlot(p.zir, elem)) |slot| {
                    if (resolver.sema.capturedSelf(container, slot)) break :blk null;
                    if (try resolver.siblingStructAt(container, slot)) |child|
                        return .{ .record_pointer = .{ .target = null, .writable = ptr.passing == .writable, .local_child = child } };
                    const capture = namespace.captures(&p.zir, container)[slot].unwrap();
                    if (capture == .instruction and p.tag(capture.instruction) == .field_ptr_load and p == &resolver.sema.file.program) {
                        const path = try resolver.sema.importPath(capture.instruction.toRef()) orelse return error.UnsupportedSignature;
                        break :blk try path.clone(p.local_records.arena);
                    }
                    if (capture == .nested) if (parent) |e| if (e.parent) |outer| {
                        if (namespace.capturedSelf(&p.zir, p.zir.typeDecls(outer), e.owner, capture.nested))
                            return .{ .record_pointer = .{ .target = null, .writable = ptr.passing == .writable, .local_child = e.owner } };
                    };
                    return error.UnsupportedSignature;
                };
                return p.namedPointerField(p.local_records.arena, container, ptr) catch |err| {
                    if (err != error.UnsupportedSignature or p.tag(elem) != .decl_val) return err;
                    // A nested record can point back to its declaring type.
                    // Keep the qualified path so resolving the pointer needn't
                    // materialize an in-progress parent layout.
                    var parts: [64][]const u8 = undefined;
                    const chain = namespace.containerPath(&p.zir, container, &parts) catch return err;
                    if (chain.names.len < 3 or !std.mem.eql(u8, chain.names[chain.names.len - 2], try p.declName(ptr.elem))) return err;
                    const path: names.Path = .init(.{ .decl = parts[0] }, try p.local_records.arena.dupe([]const u8, chain.names[1 .. chain.names.len - 1]));
                    return .{ .record_pointer = .{ .target = path, .writable = ptr.passing == .writable } };
                };
            };
            return .{ .record_pointer = .{ .target = target, .writable = ptr.passing == .writable } };
        }
    }
    const steps = f.type_body[0 .. f.type_body.len - 1];
    if (steps.len == 1 and steps[0].toRef() == f.ty and p.tag(steps[0]) == .optional_type and p.data(steps[0]).un_node.operand == .anyerror_type) {
        if (f.default_body) |body| if (body.len != 1 or try p.result(body) != .null_value) return error.UnsupportedSignature;
        return .optional_anyerror;
    }
    if (steps.len == 2 and steps[1].toRef() == f.ty and p.tag(steps[1]) == .error_union_type) {
        const bin = p.storeOperands(steps[1]);
        if (bin.lhs != .anyerror_type or bin.rhs != steps[0].toRef()) return error.UnsupportedSignature;
        const r = try p.fieldRecordChild(container, steps[0], parent) orelse return error.UnsupportedSignature;
        if (r.fields.len != 0) return error.UnsupportedSignature;
        return .{ .empty_error_record = r };
    }
    if (steps.len >= 2 and steps[steps.len - 1].toRef() == f.ty and p.tag(steps[steps.len - 1]) == .optional_type) {
        const child = steps[steps.len - 2];
        if (p.data(steps[steps.len - 1]).un_node.operand != child.toRef()) return error.UnsupportedSignature;
        if (steps.len == 2) if (try p.fieldRecordChild(container, child, parent)) |r| {
            if (r.hasBorrow(.any)) {
                // An empty literal default needs the child's defaults and a
                // present tag. Null and absent defaults can use shallow storage.
                const body = f.default_body orelse return error.UnsupportedSignature;
                if (body.len != 2 or p.tag(body[0]) != .struct_init_empty_result or
                    try p.result(body) != body[0].toRef() or !r.readOnlyBytes()) return error.UnsupportedSignature;
            }
            return .{ .optional_record = r };
        };
        if (f.default_body) |body| if (body.len != 1 or try p.result(body) != .null_value) return error.UnsupportedSignature;
        if (p.tag(child) == .error_union_type) {
            const bin = p.storeOperands(child);
            if (bin.rhs != .void_type or (try names.setPrefix(&p.zir, steps, bin.lhs)).len != 2) return error.UnsupportedSignature;
            const set = try p.errorSet(bin.lhs, resolver) orelse return error.UnsupportedSignature;
            return .{ .error_union = .{
                .codes = try set.fieldCodes(arena),
                .layout = try ErrorSet.layout.withPresence(true),
                .error_offset = 0,
                .void_payload = true,
                .optional = true,
            } };
        }
        if (p.tag(child) == .array_type) {
            const array = try generic.fixedArray(p.zir, steps[0 .. steps.len - 1], child.toRef(), &.{}) orelse return error.UnsupportedSignature;
            const payload = if (array.elem.toIndex() == null)
                try (try Scalar.fromElementRef(array.elem)).layout().array(try Signature.dimension(&.{}, p, &.{}, array.len, 0))
            else
                (try Signature.fixedArray(&.{}, p, array)).layout();
            return .{ .optional_storage = .{ .layout = try payload.withPresence(true), .presence = payload.size } };
        }
        if (p.tag(child) == .error_set_decl or p.tag(child) == .decl_val or p.tag(child) == .field_ptr_load) {
            _ = try names.setPrefix(&p.zir, steps, child.toRef());
            const set = try p.errorSet(child.toRef(), resolver) orelse return error.UnsupportedSignature;
            return .{ .optional_error = try set.fieldCodes(arena) };
        }
        if (@TypeOf(resolver) != @TypeOf(null) and p == &resolver.file.program and steps.len > 2 and p.tag(child) == .ptr_type) {
            if (try pointer.decode(&p.zir, child.toRef())) |ptr| if (ptr.passing == .slice or ptr.passing == .mutable_slice) {
                if ((try names.setPrefix(&p.zir, steps, ptr.elem)).len != 2) return error.UnsupportedSignature;
                if (try resolver.taggedResult(ptr.elem)) |tagged|
                    return .{ .slice = .{ .elem = try resolver.taggedElement(tagged), .writable = ptr.passing.isMutableSlice(), .optional = true } };
            };
        }
        if (steps.len != 2) return error.UnsupportedSignature;
        if (p.countType(child.toRef())) |int| return .{ .optional = .{ .integer = int } };
        if (f.default_body == null or (f.default_body.?.len == 1 and try p.result(f.default_body.?) == .null_value)) if (try pointer.decode(&p.zir, child.toRef())) |ptr| {
            if (ptr.elem == .anyopaque_type and (ptr.passing == .read_only or ptr.passing == .writable))
                return .{ .optional_context = ptr.passing == .writable };
        };
        const opt = try p.optionalPointer(f.ty) orelse return error.UnsupportedSignature;
        if (opt == .optional_single) {
            const one = opt.optional_single;
            if (!one.passing.isSingle() or one.tagged() or one.child != .scalar) return error.UnsupportedSignature;
            return .{ .optional_single = one };
        }
        const slice = opt.optional_slice;
        if (slice.passing.terminated() or slice.alignment != null) return error.UnsupportedSignature;
        return .{ .slice = .{ .elem = slice.elem, .writable = slice.passing.isMutableSlice(), .optional = true } };
    }
    const inst = steps[steps.len - 1];
    if (inst.toRef() != f.ty) return error.UnsupportedSignature;
    if (steps.len != 1) {
        if (p.tag(inst) != .extended or p.data(inst).extended.opcode != .reify_tuple) return error.UnsupportedSignature;
        if (!aggregate.Tuple.validPrefix(&p.zir, steps[0 .. steps.len - 1], .local)) return error.UnsupportedSignature;
    }
    if (p.tag(inst) == .extended) switch (p.data(inst).extended.opcode) {
        .tuple_decl, .reify_tuple => return .{ .record = try p.tupleRecord(inst, container) },
        .enum_decl => return p.enumField("", inst),
        .struct_decl => {
            if (@TypeOf(resolver) != @TypeOf(null) and f.default_body != null and p.zir.getStructDecl(inst).layout == .@"packed")
                return resolver.packedFieldLayout(inst);
            if (try p.packedRecordField(f, inst)) |ty| return ty;
            if (@TypeOf(resolver) != @TypeOf(null) and p.zir.getStructDecl(inst).captures.len != 0) {
                var nested = resolver.*;
                nested.enclosing = parent orelse .{ .owner = container, .source = null, .prefix = prefix, .factory = null };
                if (parent) |scope| {
                    nested.enclosing.?.parent = scope.owner;
                    nested.enclosing.?.owner = container;
                }
                return .{ .record = try p.makeRecord(arena, "", inst, null, &nested) orelse return error.UnsupportedSignature };
            }
            return .{ .record = try p.namedRecord("", inst) orelse return error.UnsupportedSignature };
        },
        .union_decl => {
            const decl = p.zir.getUnionDecl(inst);
            if (@TypeOf(resolver) != @TypeOf(null) and decl.kind.layout() == .@"packed") return resolver.packedFieldLayout(inst);
            if (@TypeOf(resolver) != @TypeOf(null) and decl.kind == .tagged_enum)
                return .{ .tagged = try resolver.declaredTagged(resolver.file, "", inst) };
            if (decl.kind == .tagged_enum or decl.kind == .tagged_enum_explicit or decl.kind == .@"extern") return .{ .tagged = try p.unionField("", inst) };
            if (decl.kind != .auto or decl.field_names.len != 1) return error.UnsupportedSignature;
            var it = decl.iterateFields();
            const field = it.next().?;
            const body = field.type_body orelse return error.UnsupportedSignature;
            if (body.len != 1 or field.value_body != null) return error.UnsupportedSignature;
            const ty = try p.result(body);
            var layout = (try Scalar.fromElementRef(ty)).layout();
            if (field.align_body) |alignment| {
                const a = try p.fieldAlignment(inst, alignment, null);
                layout.alignment = @intCast(a.toByteUnits());
            }
            return p.singleVariant(arena, inst, p.zir.nullTerminatedString(field.name), ty, layout);
        },
        .closure_get => {
            const capture = p.zir.getStructDecl(container).captures[p.data(inst).extended.small].unwrap();
            if (anonymous and capture == .decl_val) if (parent) |scope| {
                const decls = p.zir.typeDecls(scope.owner);
                const name = p.zir.nullTerminatedString(capture.decl_val);
                if (try names.findMember(&p.zir, .checked, decls, name)) |member| {
                    const decl = try p.nestedAlias(.checked, decls, p.zir.getDeclaration(member), null);
                    if (namespace.container(&p.zir, decl)) |child| if (p.data(child).extended.opcode == .enum_decl)
                        return p.enumField("", child);
                }
            };
            if (capture == .instruction and p.tag(capture.instruction) == .extended and p.data(capture.instruction).extended.opcode == .union_decl and p.zir.getUnionDecl(capture.instruction).kind == .@"extern")
                return .{ .tagged = try p.unionField("", capture.instruction) };
            if (capture == .instruction and p.tag(capture.instruction) == .extended and p.data(capture.instruction).extended.opcode == .enum_decl)
                return p.enumField("", capture.instruction);
            if (capture == .instruction and f.default_body == null) {
                if (try p.vectorField(capture.instruction.toRef())) |ty| return ty;
                if (prefix.len != 0) if (try generic.fixedArray(p.zir, &.{capture.instruction}, capture.instruction.toRef(), &.{})) |array| {
                    const fixed = try Signature.fixedArray(&.{}, p, array);
                    return .{ .array = .{ .elem = .{ .scalar = fixed.elem }, .len = fixed.len } };
                };
            }
            if (capture == .nested and parent != null and f.default_body == null) {
                if (try p.capturedVectorField(parent.?.owner, capture.nested)) |ty| return ty;
                if (parent.?.parent) |outer| {
                    const captures = namespace.captures(&p.zir, parent.?.owner);
                    if (capture.nested >= captures.len) return error.UnsupportedSignature;
                    const next = captures[capture.nested].unwrap();
                    if (next == .nested) if (try p.capturedVectorField(outer, next.nested)) |ty| return ty;
                }
            }
            if (try p.capturedRecord(container, f.ty, parent)) |record| return .{ .record = record };
            if (capture == .instruction and p.tag(capture.instruction) == .extended and p.data(capture.instruction).extended.opcode == .struct_decl) {
                if (try p.packedRecordField(f, capture.instruction)) |ty| return ty;
            }
            if (@TypeOf(resolver) != @TypeOf(null)) {
                const ty = try resolver.capturedField(container, f.ty);
                if (f.default_body != null and ty != .record and !(ty == .tagged and ty.tagged.tag_offset == null)) return error.UnsupportedSignature;
                return ty;
            }
            return error.UnsupportedSignature;
        },
        else => {},
    };
    if (try p.optionalField(f.ty)) |ty| return ty;
    const name = try p.declName(f.ty);
    if (container != .main_struct_inst) if (try names.findMember(&p.zir, .local, p.zir.typeDecls(container), name)) |member| {
        // A union payload can demand this record before it has a qualified
        // name. Its own types still take precedence over file declarations.
        if (prefix.len == 0) if (namespace.container(&p.zir, p.zir.getDeclaration(member))) |child| {
            if (p.data(child).extended.opcode == .enum_decl) return p.enumField("", child);
            if (p.data(child).extended.opcode == .union_decl and f.default_body == null) return .{ .tagged = try p.unionField("", child) };
        };
        if (f.default_body == null) {
            if (try p.alignedSelfDecl(member)) |ty| return ty;
            if (try p.optionalCallbackDecl(p.zir.getDeclaration(member))) |ptr| return .{ .callback = .{ .optional = ptr } };
            if (@TypeOf(resolver) != @TypeOf(null) and prefix.len == 0 and p == &resolver.sema.file.program) {
                if (try resolver.localMemberRecord(container, member)) |r| return .{ .record = r };
            }
        }
    };
    if (prefix.len != 0) {
        if (try p.nestedField(p.zir.getStructDecl(container).decls, prefix, name)) |nested| {
            if (f.default_body != null and nested != .tag and nested != .vector) return error.UnsupportedSignature;
            return nested;
        }
        if (try p.lexicalVector(container, name)) |v| {
            _ = try v.storageLane();
            return .{ .vector = v };
        }
    }
    const body = try p.fieldBody(p.decls.get(name) orelse return error.UnsupportedSignature);
    if (f.default_body == null and body.len == 2 and p.tag(body[0]) == .error_set_decl and try p.result(body) == body[0].toRef()) {
        const set = try ErrorSet.literal(p, body[0]);
        return .{ .bare_error = try set.fieldCodes(arena) };
    }
    if (@TypeOf(resolver) != @TypeOf(null) and (container == .main_struct_inst or prefix.len == 0)) {
        if ((try p.result(body)).toIndex()) |i| if (p.tag(i) == .call or p.tag(i) == .field_call)
            return resolver.namedField(arena, f);
        if ((try p.result(body)).toIndex()) |i| if (p.tag(i) == .field_ptr_load or p.tag(i) == .import or
            (p.tag(i) == .extended and p.data(i).extended.opcode == .struct_decl) or
            (container != .main_struct_inst and try p.isThisBody(body)))
        {
            if (try resolver.fileRecord(f.ty, .value)) |r| return .{ .record = r };
            return resolver.namedField(arena, f);
        };
    }
    // A named container can embed its file's @This() by value, even when
    // the alias follows the container in source order.
    if (prefix.len != 0 and f.default_body == null and try p.isThisBody(body))
        return .{ .record = try p.namedRecord("", .main_struct_inst) orelse return error.UnsupportedSignature };
    if ((f.fixed or f.default_body == null) and body.len == 2 and p.tag(body[0]) == .extended and p.data(body[0]).extended.opcode == .struct_decl)
        return .{ .record = try p.pointedRecord(f.ty) };
    if (try p.vectorField(try p.result(body))) |ty| return ty;
    if (f.default_body == null) {
        const ref = try p.result(body);
        if (try p.fileCallbackField(body)) |ty| return ty;
        if (body.len == 2 and ref == body[0].toRef()) if (try p.optionalField(ref)) |ty| return ty;
        if (try p.sliceField(body, ref)) |slice| return slice;
    }
    if (body.len == 1) return .{ .scalar = try Scalar.fromRef(try p.result(body)) };
    if (body.len == 2 and try p.result(body) == body[0].toRef() and p.tag(body[0]) == .extended and p.data(body[0]).extended.opcode == .union_decl) {
        const tagged = p.unionField(name, body[0]) catch |err| {
            if (@TypeOf(resolver) != @TypeOf(null) and err == error.UnsupportedSignature) return resolver.namedField(arena, f);
            return err;
        };
        return .{ .tagged = tagged };
    }
    if (@TypeOf(resolver) != @TypeOf(null) and container == .main_struct_inst)
        return resolver.namedField(arena, f);
    const owner = try p.enumDecl(f.ty);
    return p.enumField(owner.name, owner.inst);
}

fn optionalField(p: *const Program, ref: Inst.Ref) !?Record.FieldType {
    const payload = try p.optionalPayload(ref) orelse return null;
    return .{ .optional = payload };
}

fn singleVariant(p: *const Program, arena: Allocator, inst: Inst.Index, name: []const u8, ty: Inst.Ref, payload: Layout) !Record.FieldType {
    const variants = try arena.alloc(Record.Tagged.Variant, 1);
    variants[0] = .{ .name = name, .ty = ty };
    const tagged = try arena.create(Record.Tagged);
    tagged.* = .{
        .captured = false,
        .file = p.file_path,
        .inst = inst,
        .name = "",
        .variants = variants,
        .has_slice = false,
        .has_pointer = false,
        .read_only_bytes = false,
        .relocatable = false,
        .has_record_pointer = false,
        .tag_offset = null,
        .layout = (try Layout.unionStorage(payload, null)).layout,
    };
    return .{ .tagged = tagged };
}

pub fn taggedField(p: *const Program, name: []const u8, inst: Inst.Index) !*const Record.Tagged {
    if (p.zir.getUnionDecl(inst).kind != .tagged_enum) return error.UnsupportedSignature;
    return p.unionField(name, inst);
}

fn unionField(p: *const Program, name: []const u8, inst: Inst.Index) !*const Record.Tagged {
    if (p.local_records.tagged.get(inst)) |cached| return cached orelse error.UnsupportedSignature;
    const tagged = p.declaredVariants(p.local_records.arena, name, inst, null) catch |err| switch (err) {
        error.UnsupportedSignature => null,
        else => return err,
    };
    try p.local_records.tagged.put(p.local_records.arena, inst, tagged);
    return tagged orelse error.UnsupportedSignature;
}

// Imported payload declarations can change while the union's ZIR survives.
pub fn declaredVariants(p: *const Program, arena: Allocator, name: []const u8, inst: Inst.Index, resolver: anytype) !*const Record.Tagged {
    var decl = try union_decl.read(&p.zir, inst);
    const count = p.zir.getUnionDecl(inst).field_names.len;
    const external = @TypeOf(resolver) == @TypeOf(null) and decl.tag == .@"extern";
    if ((!external and count == 0) or count > 256) return error.UnsupportedSignature;
    // The record stores the variant index in one byte. Explicit values
    // are rejected below, so only the backing width and range can differ.
    if (decl.tag == .backing) {
        const int = p.countType(decl.tag.backing) orelse try intType(decl.tag.backing);
        if (count == 1 or int.bits() > 8 or !int.fits(count - 1)) return error.UnsupportedSignature;
    } else if (!external and decl.tag != .inferred) return error.UnsupportedSignature;
    const variants = try arena.alloc(Record.Tagged.Variant, count);
    var has_pointer = false;
    for (variants, 0..) |*variant, i| {
        const field = (try decl.next()).?;
        if (field.value != null) return error.UnsupportedSignature;
        for (variants[0..i]) |prev| if (std.mem.eql(u8, prev.name, field.name)) return error.DuplicateName;
        if (external) _ = try intType(field.payload);
        variant.* = .{ .name = field.name, .ty = field.payload };
        if (@TypeOf(resolver) != @TypeOf(null) and field.payload.toIndex() != null and try pointer.decode(&p.zir, field.payload) == null) {
            const idx = field.payload.toIndex().?;
            if (p.tag(idx) == .error_union_type) {
                try resolver.errorPayload(variant);
                continue;
            }
            if (resolver.slice_element and p.tag(idx) == .extended and p.data(idx).extended.opcode == .union_decl) {
                variant.layout_only = try resolver.unionPayloadLayout(idx);
                has_pointer = true;
                continue;
            }
            if (p.tag(idx) == .optional_type) {
                if (try pointer.decode(&p.zir, p.data(idx).un_node.operand)) |ptr| if (ptr.elem == .u8_type and ptr.passing == .slice) {
                    try variant.resolve(arena, .{ .slice = .{ .elem = .byte, .writable = false, .optional = true } });
                    continue;
                };
            }
            if (resolver.specialization != null and p.tag(idx) == .optional_type) {
                if (try pointer.decode(&p.zir, p.data(idx).un_node.operand)) |ptr| {
                    if (ptr.passing != .writable and ptr.passing != .read_only) return error.UnsupportedSignature;
                    variant.layout_only = .{ .size = 8, .alignment = 8 };
                    has_pointer = true;
                    continue;
                }
            }
            if ((resolver.specialization != null and generic.captureSlot(p.zir, idx) != null) or
                (p.tag(idx) == .decl_val and try names.findMember(&p.zir, .file, p.zir.typeDecls(inst), try p.declName(field.payload)) != null))
            {
                try resolver.siblingPayload(arena, inst, variant);
                if (namespace.structIndex(&p.zir, variant.ty) == null) continue;
            }
            const resolved = try resolver.variantType(arena, inst, variant);
            // A primitive alias now carries the same ZIR reference as a literal type.
            if (resolved == .scalar and variant.ty.toIndex() == null) continue;
            if (resolved == .layout_only) {
                has_pointer = true;
                continue;
            }
            try variant.resolve(arena, resolved);
        }
    }
    const implicit = if (external) null else Record.Tagged.soleVariant(variants);
    const tagged = try p.unionVariants(arena, name, inst, variants, if (external or implicit != null) null else byte_tag);
    tagged.implicit_tag = implicit;
    tagged.has_pointer = has_pointer;
    tagged.has_slice = tagged.has_slice or has_pointer;
    if (@TypeOf(resolver) != @TypeOf(null)) if (resolver.specialization) |scope| {
        // A factory returning the union itself has no enclosing record.
        // Its own arguments still distinguish equal-sized specializations.
        tagged.factory = scope.parent orelse scope;
    };
    return tagged;
}

pub const byte_tag: Layout = .{ .size = 1, .alignment = 1 };

/// Reified variants belong to the analysis. Only the caller may cache a declared type.
pub fn unionVariants(p: *const Program, arena: Allocator, name: []const u8, inst: Inst.Index, variants: []Record.Tagged.Variant, tag_layout: ?Layout) !*Record.Tagged {
    var payload: Layout.UnionPayload = .{};
    var has_slice = false;
    var direct = true;
    for (variants) |*variant| {
        if (variant.ty == .void_type or variant.ty == .noreturn_type) continue;
        if (variant.layout_only != null or variant.resolved != null) direct = false;
        const layout: Layout = variant.layout_only orelse if (try pointer.decode(&p.zir, variant.ty)) |ptr| blk: {
            if (ptr.passing == .read_only and ptr.elem.toIndex() != null and p.tag(ptr.elem.toIndex().?) == .block_inline) {
                variant.layout_only = .{ .size = 8, .alignment = 8 };
                break :blk variant.layout_only.?;
            }
            if (ptr.elem != .u8_type or ptr.passing != .slice) return error.UnsupportedSignature;
            variant.ty = .slice_const_u8_type;
            has_slice = true;
            break :blk .{ .size = 16, .alignment = 8 };
        } else if (variant.resolved) |ty| switch (ty.*) {
            .tag => |t| (Scalar{ .integer = t.ty }).layout(),
            .vector => |v| try v.layout(),
            .optional => |opt| try opt.optionalLayout(),
            .record => |r| blk: {
                has_slice = has_slice or r.hasBorrow(.any);
                break :blk r.layout;
            },
            .optional_record => |r| blk: {
                has_slice = has_slice or r.hasBorrow(.any);
                break :blk try r.layout.withPresence(true);
            },
            .slice => blk: {
                has_slice = true;
                break :blk .{ .size = 16, .alignment = 8 };
            },
            .tagged => |t| blk: {
                has_slice = has_slice or t.has_slice;
                break :blk t.layout;
            },
            .reified_union => |u| blk: {
                has_slice = has_slice or u.borrows;
                break :blk u.storage.layout;
            },
            .optional_storage => |opt| blk: {
                has_slice = has_slice or opt.has_slice;
                break :blk opt.layout;
            },
            .error_union => |eu| eu.layout,
            .record_pointer => .{ .size = 8, .alignment = 8 },
            else => unreachable,
        } else (try Scalar.fromElementRef(variant.ty)).layout();
        payload.add(layout, null);
    }
    const storage = try Layout.unionStorage(payload.extent, tag_layout);
    const tagged = try arena.create(Record.Tagged);
    tagged.* = .{
        .captured = false,
        .file = p.file_path,
        .inst = inst,
        // Qualified names are built in the resolving function's scratch arena.
        .name = try arena.dupe(u8, name),
        .variants = variants,
        .has_slice = has_slice,
        .has_pointer = false,
        .has_record_pointer = false,
        .relocatable = has_slice and direct,
        // The direct descriptor above is always []const u8. Nested and
        // layout-only alternatives may carry other kinds of addresses.
        .read_only_bytes = has_slice and for (variants) |v| {
            if (v.resolved != null or v.layout_only != null) break false;
        } else true,
        .tag_offset = storage.tag_offset,
        .layout = storage.layout,
    };
    return tagged;
}

fn enumField(p: *const Program, name: []const u8, inst: Inst.Index) !Record.FieldType {
    const e = try enum_decl.read(&p.zir, inst);
    if (e.has_checks) return error.UnsupportedEnum;
    if (e.fields.names.len == 0 and e.tag_body == null) return error.UnsupportedSignature;
    const backing = if (e.tag_body) |body| blk: {
        const ref = try enum_decl.result(&p.zir, body);
        break :blk p.typeValue(ref).wordPair() orelse try intType(ref);
    } else try Int.init(.unsigned, std.math.log2_int_ceil(u32, @intCast(e.fields.names.len)));
    return .{ .tag = .{ .file = p.file_path, .name = name, .ty = backing, .inst = inst } };
}

// Keep the defining name in the layout so retargeting an alias to a
// different enum with the same backing type invalidates its readers.
pub fn enumDecl(p: *const Program, ref: Inst.Ref) !struct { name: []const u8, inst: Inst.Index } {
    var current = ref;
    for (0..64) |_| {
        const name = try p.declName(current);
        const decl = p.decls.get(name) orelse return error.UnsupportedSignature;
        try p.checkDecl(decl);
        const body = decl.value_body orelse return error.UnsupportedSignature;
        if (decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null or body.len != 2 or try p.result(body) != body[0].toRef()) return error.UnsupportedSignature;
        if (p.tag(body[0]) == .extended and p.data(body[0]).extended.opcode == .enum_decl) return .{ .name = name, .inst = body[0] };
        current = body[0].toRef();
    }
    return error.NameTooDeep;
}

pub fn capturedRecord(p: *const Program, owner: Inst.Index, ref: Inst.Ref, parent: ?Enclosing) !?*const Record {
    const slot = generic.captureSlot(p.zir, ref.toIndex() orelse return null) orelse return null;
    const capture = p.zir.getStructDecl(owner).captures[slot].unwrap();
    if (capture == .nested) return (parent orelse return null).capturedRecord(p, capture.nested);
    if (capture != .instruction or p.tag(capture.instruction) != .extended) return null;
    return p.recordType(capture.instruction);
}

pub const Extrema = struct {
    refs: []const Inst.Ref,
    minimum: bool,
    src_node: Ast.Node.Offset,

    pub fn read(p: *const Program, i: Inst.Index) ?Extrema {
        switch (p.tag(i)) {
            .min, .max => |op| return .{ .refs = p.zir.refSlice(p.data(i).pl_node.payload_index, 2), .minimum = op == .min, .src_node = p.data(i).pl_node.src_node },
            .extended => {
                const ext = p.data(i).extended;
                if (ext.opcode != .min_multi and ext.opcode != .max_multi) return null;
                const extra = p.zir.extraData(Inst.NodeMultiOp, ext.operand);
                return .{ .refs = p.zir.refSlice(extra.end, ext.small), .minimum = ext.opcode == .min_multi, .src_node = extra.data.src_node };
            },
            else => return null,
        }
    }
};

fn fieldDimension(p: *const Program, owner: Inst.Index, ref: Inst.Ref, resolver: anytype) !?u32 {
    return p.fieldDimensionAt(owner, ref, resolver, 0);
}

fn fieldDimensionAt(p: *const Program, owner: Inst.Index, ref: Inst.Ref, resolver: anytype, depth: u32) !?u32 {
    if (depth >= 64) return null;
    if (ref.toIndex()) |i| if (Extrema.read(p, i)) |op| {
        var best: u32 = if (op.minimum) std.math.maxInt(u32) else 0;
        for (op.refs) |arg| {
            const n = try p.fieldDimensionAt(owner, arg, resolver, depth + 1) orelse return null;
            best = if (op.minimum) @min(best, n) else @max(best, n);
        }
        return best;
    };
    if (ref.toIndex()) |i| if (p.tag(i) == .decl_val) {
        const name = try p.declName(ref);
        const member = try names.findMember(&p.zir, if (owner == .main_struct_inst) .file else .local, p.zir.typeDecls(owner), name) orelse blk: {
            const scope = try namespace.lexicalScope(&p.zir, &p.decls, owner, .decl(name)) orelse return null;
            break :blk (try namespace.siblingDecl(&p.zir, scope, .decl(name))).?;
        };
        const decl = p.zir.getDeclaration(member);
        try p.checkDecl(decl);
        const init_value = p.scalarInit(decl, null) catch return null;
        const n = p.integer(init_value.operand) catch return null;
        if (init_value.ty) |ty| {
            const int = ty.integer() catch return null;
            if (!int.fits(n)) return null;
        }
        return std.math.cast(u32, n);
    };
    if (ref.toIndex()) |i| if (p.tag(i) == .size_of or p.tag(i) == .align_of) {
        const operand = p.data(i).un_node.operand;
        const layout: ?Layout = blk: {
            if (operand.toIndex() == null) break :blk (p.element(operand) catch return null).layout();
            if (try p.optionalPointer(operand)) |ptr| if (ptr == .optional_single) break :blk ptr.optional_single.layout();
            const parent = if (@TypeOf(resolver) != @TypeOf(null)) resolver.enclosing else null;
            if (try p.capturedRecord(owner, operand, parent)) |child| break :blk child.layout;
            break :blk if (@TypeOf(resolver) != @TypeOf(null)) try resolver.capturedLayout(owner, operand) else null;
        };
        if (layout) |l| return if (p.tag(i) == .size_of) l.size else l.alignment;
    };
    return std.math.cast(u32, Signature.dimension(&.{}, p, &.{}, ref, depth) catch return null);
}

pub fn optionalProjection(p: *const Program, field: aggregate.Field) bool {
    const body = field.type_body;
    return body.len == 4 and p.tag(body[0]) == .decl_ref and p.tag(body[1]) == .field_ptr_load and
        p.tag(body[2]) == .optional_type and p.data(body[2]).un_node.operand == body[1].toRef();
}

fn dependentField(p: *const Program, field: aggregate.Field) bool {
    const ty = field.ty.toIndex() orelse return false;
    switch (p.tag(ty)) {
        .block => return true,
        .optional_type => {
            const child = p.data(ty).un_node.operand.toIndex() orelse return false;
            if (p.tag(child) == .field_call or p.tag(child) == .call) return true;
            if (p.optionalProjection(field)) return true;
            if (p.tag(child) != .array_type) return false;
        },
        .ptr_type => {
            const body = field.type_body;
            if (p.data(ty).ptr_type.size == .slice and body.len >= 3 and p.tag(body[body.len - 3]) == .call) return true;
            return body.len == 6 and p.tag(body[1]) == .field_ptr_load and p.tag(body[3]) == .array_type and
                generic.captureSlot(p.zir, body[0]) != null and generic.captureSlot(p.zir, body[2]) != null;
        },
        .array_type => {},
        else => return false,
    }
    for (field.type_body) |i| if (p.tag(i) == .decl_val or generic.captureSlot(p.zir, i) != null) return true;
    return false;
}

pub fn isTupleDecl(p: *const Program, i: Inst.Index) bool {
    if (p.tag(i) != .extended) return false;
    const op = p.data(i).extended.opcode;
    return op == .tuple_decl or op == .reify_tuple;
}

fn tupleParameter(p: *const Program, ref: Inst.Ref, resolver: anytype) !?*const Record {
    const enclosing: ?Enclosing = if (@TypeOf(resolver) == @TypeOf(null)) null else resolver.enclosing;
    var i = ref.toIndex() orelse return null;
    if (generic.captureSlot(p.zir, i)) |slot| {
        const scope = enclosing orelse return null;
        if (scope.factory != null) return null;
        const capture = namespace.captures(&p.zir, scope.owner)[slot].unwrap();
        if (capture != .instruction) return null;
        i = capture.instruction;
    } else if (p.tag(i) == .decl_val and enclosing == null) {
        const decl = p.decls.get(try p.declName(ref)) orelse return null;
        if (decl.kind != .@"const" or decl.type_body != null or decl.linkage != .normal) return null;
        const body = decl.value_body orelse return null;
        if (body.len < 2) return null;
        i = body[body.len - 2];
        if (!p.isTupleDecl(i)) return null;
        const prefix = body[0 .. body.len - 2];
        const imported = !aggregate.Tuple.validPrefix(&p.zir, prefix, .local);
        if (imported) {
            if (@TypeOf(resolver) == @TypeOf(null)) return null;
            p.checkTupleResultPrefix(prefix) catch return null;
        }
        try p.checkDecl(decl);
        if (try p.result(body) != i.toRef()) return null;
        if (@TypeOf(resolver) != @TypeOf(null)) if (imported) {
            const tuple = try resolver.tupleResult(i, null, &.{}, &.{});
            return tuple;
        };
        // A named slice child can depend on imports. Resolve it with the
        // signature rather than caching its layout in the declaring file.
        if (@TypeOf(resolver) != @TypeOf(null)) for (body[0 .. body.len - 2]) |inst| {
            if (p.tag(inst) != .ptr_type) continue;
            const ptr = try pointer.decode(&p.zir, inst.toRef()) orelse continue;
            if (ptr.passing == .slice and p.tag(ptr.elem.toIndex() orelse continue) == .decl_val) {
                const tuple = try resolver.tupleResult(i, null, &.{}, &.{});
                return tuple;
            }
        };
    }
    if (!p.isTupleDecl(i)) return null;
    const cache = p.local_records;
    if (cache.types.get(i)) |record| return record orelse error.UnsupportedSignature;
    try cache.types.put(cache.arena, i, null);
    const record = try p.tupleRecord(i, .main_struct_inst);
    cache.types.getPtr(i).?.* = record;
    return record;
}

pub fn tupleRecord(p: *const Program, inst: Inst.Index, owner: Inst.Index) !*const Record {
    const baseline = switch (p.data(owner).extended.opcode) {
        .struct_decl => p.zir.getStructDecl(owner).fields_baseline_src_node,
        .union_decl => p.zir.getUnionDecl(owner).fields_baseline_src_node,
        else => return error.UnsupportedSignature,
    };
    return p.tupleLayout(inst, owner, baseline, 0);
}

pub fn tupleLayout(p: *const Program, inst: Inst.Index, owner: ?Inst.Index, baseline: Ast.Node.Index, depth: u32) !*const Record {
    if (depth >= 64) return error.ExpressionTooDeep;
    const arena = p.local_records.arena;
    const tuple = try aggregate.Tuple.read(&p.zir, inst);
    const fields = try arena.alloc(Record.Field, tuple.len());
    const layouts = try arena.alloc(Layout, tuple.len());
    for (fields, layouts, 0..) |*field, *layout, i| {
        const item = tuple.field(i);
        if (item.default != .none) return error.UnsupportedSignature;
        var ref = item.ty;
        field.* = .{ .name = try arena.print("{d}", .{i}), .ty = undefined, .offset = undefined, .default_body = null, .fixed = false, .empty_slice_default = false };
        if (ref.toIndex()) |idx| {
            if (p.isTupleDecl(idx)) {
                const nested = try p.tupleLayout(idx, owner, baseline, depth + 1);
                field.ty = .{ .record = nested };
                layout.* = nested.layout;
                continue;
            }
            if (p.tag(idx) == .extended and p.data(idx).extended.opcode == .union_decl) {
                const tagged = try p.unionField("", idx);
                field.ty = .{ .tagged = tagged };
                layout.* = tagged.layout;
                continue;
            }
            if (try p.optionalField(ref)) |ty| {
                field.ty = ty;
                layout.* = try ty.optional.optionalLayout();
                continue;
            }
        }
        if (try p.sliceField(&.{}, ref)) |ty| if (ty == .slice) {
            field.ty = ty;
            layout.* = .{ .size = 16, .alignment = 8 };
            continue;
        };
        if (ref.toIndex()) |idx| if (p.tag(idx) == .decl_val) {
            const name = try p.declName(item.ty);
            const decl = if (owner == .main_struct_inst)
                p.decls.get(name) orelse return error.UnsupportedSignature
            else
                p.zir.getDeclaration(try names.findMember(&p.zir, .local, p.zir.typeDecls(owner orelse return error.UnsupportedSignature), name) orelse return error.UnsupportedSignature);
            if (namespace.container(&p.zir, decl)) |child| if (p.data(child).extended.opcode == .union_decl) {
                try p.checkDecl(decl);
                const tagged = try p.unionField(name, child);
                field.ty = .{ .tagged = tagged };
                layout.* = tagged.layout;
                continue;
            };
            if (owner == .main_struct_inst) if (namespace.container(&p.zir, decl)) |child| if (p.data(child).extended.opcode == .enum_decl) {
                try p.checkDecl(decl);
                field.ty = try p.enumField(name, child);
                layout.* = (Scalar{ .integer = field.ty.tag.ty }).layout();
                continue;
            };
            ref = (try p.recordDecl(decl)).toRef();
        };
        const elem: Element = elem: {
            if (owner) |container| if (ref.toIndex()) |idx| if (generic.captureSlot(p.zir, idx)) |slot| {
                if (try p.capturedVectorField(container, slot)) |ty| break :elem .{ .vector = ty.vector };
            };
            const ty = try p.typeOperand(ref);
            if (p.countType(ty)) |int| break :elem .{ .scalar = .{ .integer = int } };
            break :elem try p.plainElement(ty);
        };
        field.ty = switch (elem) {
            .scalar => |t| .{ .scalar = t },
            .vector => |v| .{ .vector = v },
            .record => |r| .{ .record = r },
            else => return error.UnsupportedSignature,
        };
        layout.* = elem.layout();
    }
    const offsets = try arena.alloc(u32, fields.len);
    const layout = try Layout.structure(.tuple, layouts, offsets);
    return p.resolvedTuple(arena, inst, baseline, fields, offsets, layout);
}

pub fn resolvedTuple(p: *const Program, arena: Allocator, inst: Inst.Index, baseline: Ast.Node.Index, fields: []Record.Field, offsets: []const u32, layout: Layout) !*Record {
    for (fields, offsets) |*field, offset| field.offset = offset;
    const record = try arena.create(Record);
    record.* = .{
        .file = p.file_path,
        .name = "",
        .inst = inst,
        .factory = null,
        .literal = "",
        .fields = fields,
        .layout = layout,
        .baseline = baseline,
        .kind = .tuple,
        .projected = false,
        .capture_free = false,
    };
    return record;
}

pub fn fieldAlignment(p: *const Program, owner: Inst.Index, body: []const Inst.Index, resolver: anytype) !std.mem.Alignment {
    if (try p.closedAlignment(body)) |a| return a.get();
    const ref = try p.scalarBody(body);
    return pointer.byteAlignment(try p.fieldDimension(owner, ref, resolver) orelse return error.UnsupportedExpression);
}

pub fn optionalCallbackDecl(p: *const Program, decl: Decl) !?Inst.Index {
    if (decl.kind != .@"const" or decl.type_body != null or decl.linkage != .normal) return null;
    const body = decl.value_body orelse return null;
    const index = try p.optionalCallbackBody(body) orelse return null;
    try p.checkDecl(decl);
    return index;
}

pub fn optionalCallbackBody(p: *const Program, body: []const Inst.Index) !?Inst.Index {
    if (body.len != 4 or p.tag(body[0]) != .block_inline or p.tag(body[1]) != .ptr_type or p.tag(body[2]) != .optional_type) return null;
    if (try p.result(body) != body[2].toRef() or p.data(body[2]).un_node.operand != body[1].toRef()) return null;
    const ptr = try pointer.decode(&p.zir, body[1].toRef()) orelse return null;
    if (ptr.passing != .read_only or ptr.elem != body[0].toRef()) return null;
    return body[1];
}

pub fn alignedSelfDecl(p: *const Program, member: Inst.Index) !?Record.FieldType {
    const decl = p.zir.getDeclaration(member);
    if (decl.kind != .@"const" or decl.type_body != null) return null;
    const body = decl.value_body orelse return null;
    const ty = p.alignedSelf(try p.result(body)) orelse return null;
    try p.checkDecl(decl);
    return ty;
}

pub fn alignedSelf(p: *const Program, ref: Inst.Ref) ?Record.FieldType {
    const i = ref.toIndex() orelse return null;
    if (p.tag(i) != .ptr_type) return null;
    const ptr = pointer.aligned(&p.zir, p.data(i).ptr_type) catch return null;
    if (ptr.size != .one or ptr.allow_zero or !names.isThis(&p.zir, ptr.child)) return null;
    return .{ .record_pointer = .{
        .target = null,
        .writable = !ptr.is_const,
        .alignment = pointer.byteAlignment(p.integer(ptr.alignment) catch return null) catch return null,
    } };
}

fn capturedPointerField(p: *const Program, owner: Inst.Index, f: aggregate.Field, resolver: anytype) !?Record.FieldType {
    if (f.type_body.len != 3 or f.default_body != null or f.ty != f.type_body[1].toRef() or p.tag(f.type_body[1]) != .ptr_type) return null;
    const ptr = p.data(f.type_body[1]).ptr_type;
    if (ptr.size != .one or ptr.flags.is_allowzero) return null;
    const elem = pointer.plainChild(&p.zir, ptr) catch return null;
    if (elem != f.type_body[0].toRef()) return null;
    const slot = generic.captureSlot(p.zir, f.type_body[0]) orelse return null;
    const capture = p.zir.getStructDecl(owner).captures[slot].unwrap();
    const child = switch (capture) {
        .instruction => capture.instruction,
        .decl_val => if (@TypeOf(resolver) != @TypeOf(null)) try resolver.siblingContainer(owner, slot) orelse return null else return null,
        else => return null,
    };
    if (p.tag(child) != .extended) return null;
    switch (p.data(child).extended.opcode) {
        .struct_decl, .union_decl => {},
        else => return null,
    }
    return .{ .record_pointer = .{ .target = null, .local_child = child, .writable = ptr.flags.is_mutable, .is_volatile = ptr.flags.is_volatile } };
}

/// The type call behind a `*F(T)` field.
fn calledPointee(p: *const Program, f: aggregate.Field) ?Inst.Ref {
    const i = f.ty.toIndex() orelse return null;
    if (f.default_body != null or f.fixed or p.tag(i) != .ptr_type or f.type_body.len < 3 or f.type_body[f.type_body.len - 2] != i) return null;
    const ptr = p.data(i).ptr_type;
    if (ptr.size != .one or ptr.flags.is_volatile or ptr.flags.is_allowzero) return null;
    const child = pointer.plainChild(&p.zir, ptr) catch return null;
    const call = f.type_body[f.type_body.len - 3];
    if (child != call.toRef() or (p.tag(call) != .call and p.tag(call) != .field_call)) return null;
    return child;
}

pub fn undefinedDefault(p: *const Program, body: []const Inst.Index) !bool {
    return body.len == 1 and try p.result(body) == .undef;
}

pub fn emptyReference(p: *const Program, body: []const Inst.Index) !bool {
    return body.len == 3 and p.tag(body[0]) == .validate_ref_ty and
        p.tag(body[1]) == .struct_init_empty_ref_result and try p.result(body) == body[1].toRef();
}

// Match &[_]T{} or &[_][*]T{} against the field's captured element.
// The default and field type use separate instructions for the same slot.
fn emptyCapturedSlice(p: *const Program, field: aggregate.Field) !bool {
    const body = field.default_body.?;
    const ty = field.type_body;
    if ((ty.len != 3 and ty.len != 4) or body.len != ty.len + 4 or p.tag(body[0]) != .validate_ref_ty) return false;
    const slot = generic.captureSlot(p.zir, ty[0]) orelse return false;
    if (generic.captureSlot(p.zir, body[1]) != slot) return false;
    const slice = try pointer.decode(&p.zir, field.ty) orelse return false;
    if (slice.elem != ty[ty.len - 3].toRef()) return false;
    if (ty.len == 4) {
        const child = try pointer.decode(&p.zir, slice.elem) orelse return false;
        const elem = try pointer.decode(&p.zir, body[2].toRef()) orelse return false;
        if (child.passing != elem.passing or child.elem != ty[0].toRef() or elem.elem != body[1].toRef()) return false;
    }
    const tail = body[body.len - 5 ..];
    if (p.tag(tail[0]) != .array_type or p.tag(tail[1]) != .struct_init_empty or p.tag(tail[2]) != .coerce_ptr_elem_ty or
        p.tag(tail[3]) != .ref or try p.result(body) != tail[3].toRef()) return false;
    const array = try p.arrayType(tail[0].toRef());
    return (array.len == .zero_usize or array.len == .zero) and array.elem_type == body[ty.len - 2].toRef() and
        p.data(tail[1]).un_node.operand == tail[0].toRef() and p.storeOperands(tail[2]).rhs == tail[1].toRef() and
        p.data(tail[3]).un_tok.operand == tail[2].toRef();
}

pub fn fixedByteView(p: *const Program, f: aggregate.Field) !?Record.FieldType {
    const body = f.default_body orelse return null;
    if (!f.fixed or f.align_body != null or body.len != 2 or p.tag(body[0]) != .str) return null;
    const view = (p.sliceField(f.type_body, f.ty) catch null) orelse return null;
    if (view != .slice or view.slice.writable or !view.slice.elem.same(.byte) or try p.result(body) != body[0].toRef()) return null;
    return view;
}

pub fn makeRecord(p: *const Program, arena: Allocator, name: []const u8, value: Inst.Index, context: ?*Factory, resolver: anytype) !?*const Record {
    const container = p.zir.getStructDecl(value);
    const count = container.field_names.len;
    // Empty records and a single integer occupying the packed carrier at
    // offset zero need no bit offsets. Other packed layouts do.
    if (container.layout == .@"packed") {
        if (count == 0) {
            if (container.backing_int_type_body) |body| if (try p.scalarBody(body) != .u0_type) return null;
        } else if (context != null) {
            if (@TypeOf(resolver) == @TypeOf(null) or count != 1) return null;
        } else if (count == 1 or name.len != 0 or container.backing_int_type_body != null or container.name_strategy != .anon) return null;
    }
    // Local defaults, self pointers and alignments can capture a declaration
    // by name. No runtime capture is available to this layout.
    const local_decl = name.len == 0 and (container.name_strategy == .parent or container.field_align_body_lens != null) and container.captures.len == 1 and container.captures[0].tag == .decl_val;
    // Direct container instructions have one identity in this ZIR. Other
    // captures need the enclosing specialization to resolve their value.
    const parent = if (@TypeOf(resolver) != @TypeOf(null) and context == null) resolver.enclosing else null;
    const query_fields = @TypeOf(resolver) != @TypeOf(null) and context == null and name.len == 0 and
        container.layout == .auto and p == &resolver.sema.file.program;
    const local_types = for (container.captures) |capture| {
        const item = capture.unwrap();
        if (item == .decl_val and @TypeOf(resolver) != @TypeOf(null) and (container.name_strategy == .parent or (container.name_strategy == .anon and parent != null))) continue;
        if (item == .decl_ref and parent != null and namespace.declaringName(&p.zir, p.zir.typeDecls(parent.?.owner), value) == item.decl_ref) continue;
        // An inline union payload can refer to the outer declaration in a
        // default. Resolve that capture when evaluating the default, not here.
        if (item == .nested and (parent != null or (container.name_strategy == .anon and container.layout == .auto and container.field_default_body_lens != null))) continue;
        if (item == .instruction and p.tag(item.instruction) == .array_init and container.field_default_body_lens != null) continue;
        // A body-local @TypeOf can use the type of a mutable capture.
        if (query_fields and item == .instruction_load) continue;
        // A method may close over a typed or projected constant without the layout
        // needing its value. The field resolver checks actual uses below.
        if (query_fields and item == .instruction) switch (p.tag(item.instruction)) {
            .field_ptr_load, .as_node, .int, .call, .field_call, .param => continue,
            else => {},
        };
        if (name.len != 0 and item == .instruction and p.tag(item.instruction) == .array_type) continue;
        if (item == .instruction and p.tag(item.instruction) == .vector_type) continue;
        if (item == .instruction and p.tag(item.instruction) == .extended and p.data(item.instruction).extended.opcode == .enum_decl) continue;
        if (item != .instruction or namespace.ownerIndex(&p.zir, item.instruction.toRef()) == null) break false;
    } else true;
    // In a fieldless namespace only the methods can demand captures.
    const captures = context != null or local_decl or local_types or (@TypeOf(resolver) != @TypeOf(null) and query_fields and (count == 0 or resolver.sema.query_depth != 0));
    const raw = aggregate.structFields(&p.zir, value, try arena.alloc(aggregate.Field, count), captures) catch return null;
    if (container.layout == .@"packed" and context == null and count != 0) {
        var carrier = false;
        for (raw) |f| {
            if (f.type_body.len != 1 or f.align_body != null) return null;
            if (f.ty == .void_type) continue;
            if (carrier) return null;
            _ = intType(f.ty) catch return null;
            carrier = true;
        }
        if (!carrier) return null;
    }
    var observe_source = name.len == 0 and value != .main_struct_inst;
    // Pointer elements retain this identity but never read the unfinished layout.
    const record = try arena.create(Record);
    const fields = try arena.alloc(Record.Field, count);
    const layouts = try arena.alloc(Layout, count);
    for (raw, fields, layouts) |input, *field, *layout| {
        const f = if (@TypeOf(resolver) != @TypeOf(null) and context == null and container.captures.len != 0) try resolver.identityField(value, input) else input;
        if (f.fixed and (f.default_body == null or f.align_body != null)) return null;
        // A literal byte slice needs no runtime descriptor or factory capture.
        if (f.fixed and f.default_body.?.len == 2 and p.tag(f.default_body.?[0]) == .str) {
            const view = try p.fixedByteView(f) orelse return null;
            observe_source = true;
            field.* = .{ .name = f.name, .ty = view, .offset = undefined, .default_body = f.default_body, .fixed = true, .empty_slice_default = false };
            layout.* = .{ .size = 0, .alignment = 1 };
            continue;
        }
        if (f.fixed and context != null) return null;
        const direct_auto = container.layout == .auto and
            (f.type_body.len == 1 or (f.type_body.len == 2 and f.ty == f.type_body[0].toRef()));
        const padded = if (direct_auto) p.countType(f.ty) else null;
        // Layout needs only a status word. Resolve the captured error set
        // on use, so taking @sizeOf never analyzes the callback body.
        if (context != null and direct_auto and f.type_body.len == 2 and f.default_body == null) {
            if (generic.captureSlot(p.zir, f.type_body[0])) |slot| status: {
                const arg = context.?.capture(p, slot) catch break :status;
                if (arg != .inferred_error_void and arg != .explicit_error_void) break :status;
                field.* = .{ .name = f.name, .ty = .{ .error_void_storage = slot }, .offset = undefined, .default_body = null, .fixed = false, .empty_slice_default = false };
                layout.* = ErrorSet.layout;
                continue;
            }
        }
        // Keep padded file structs on PointerLayout's incomplete borrow and alignment path.
        const full_pair = f.type_body.len == 1 and (f.ty == .i128_type or f.ty == .u128_type);
        const pair = if (full_pair or (direct_auto and value != .main_struct_inst)) p.typeValue(f.ty).wordPair() else null;
        const ty: Record.FieldType = if (@TypeOf(resolver) != @TypeOf(null) and context != null and container.layout == .@"packed")
            try resolver.factoryPacked(context.?, f)
        else if (@TypeOf(resolver) != @TypeOf(null) and query_fields and direct_auto and f.ty.toIndex() != null and p.tag(f.ty.toIndex().?) == .typeof_builtin)
            try resolver.queriedField(value, f)
        else if (padded) |int|
            .{ .scalar = .{ .integer = int } }
        else if (pair) |int|
            .{ .wide = int }
        else if ((direct_auto or container.layout == .@"extern" and f.type_body.len == 1) and p.typeValue(f.ty).extendedFloat())
            .{ .extended = f.ty }
        else if (try p.capturedPointerField(value, f, resolver)) |ptr|
            ptr
        else if (p.alignedSelf(f.ty)) |ptr| blk: {
            if (f.default_body != null) return null;
            break :blk ptr;
        } else if (context != null and f.ty.toIndex() != null and p.tag(f.ty.toIndex().?) == .ptr_type and p.data(f.ty.toIndex().?).ptr_type.flags.has_align)
            try context.?.fieldType(p, arena, f, resolver)
        else if (p.alignedIntegerPointer(f.type_body) catch return null) |one|
            .{ .single = one }
        else if (p.optionalSentinelBytes(f) catch return null) blk: {
            if (f.default_body) |body| if (body.len != 1 or try p.result(body) != .null_value) return null;
            break :blk .{ .sentinel_slice = .{ .optional = true, .end = .zero_byte } };
        } else if (p.sliceField(f.type_body, f.ty) catch return null) |slice| blk: {
            if (f.default_body) |body| {
                if ((slice == .slice or slice == .sentinel_slice) and try p.undefinedDefault(body)) break :blk slice;
                if (slice == .sentinel_slice or (slice == .slice and !slice.slice.writable and slice.slice.elem.same(.byte))) {
                    if (slice == .slice and body.len == 3 and p.tag(body[1]) == .field_ptr_load) {
                        try Files.checkAlias(p, body[0..2], try p.result(body));
                    } else {
                        if (body.len != 2 or try p.result(body) != body[0].toRef()) return null;
                        if (p.tag(body[0]) != .str and !(slice == .slice and context == null and p.tag(body[0]) == .decl_val)) return null;
                    }
                    observe_source = true;
                } else if (slice == .slice and !slice.slice.writable and slice.slice.elem == .slice and context == null) {
                    if (!p.directAddressBody(body, try p.result(body))) return null;
                } else if (context == null or slice != .many) return null;
            }
            break :blk slice;
        } else if (f.type_body.len == 1 and f.ty == .anyerror_type and f.default_body == null)
            .anyerror_value
        else if (f.type_body.len == 1 and f.ty == .void_type) blk: {
            if (f.default_body) |body| if (body.len != 1 or try p.result(body) != .void_value) return null;
            break :blk .void_value;
        } else if (floatWidth(f.ty)) |width|
            .{ .scalar = .{ .float = width } }
        else if (f.ty == .u0_type)
            .{ .scalar = .{ .integer = zero_bit } }
        else if (f.type_body.len == 1)
            .{ .scalar = Scalar.fromRef(f.ty) catch return null }
        else if (p.vectorField(f.ty) catch return null) |ty|
            ty
        else if (f.ty.toIndex() != null and p.tag(f.ty.toIndex().?) == .array_type_sentinel) blk: {
            if (f.fixed) return null;
            if (f.default_body) |body| if (body.len != 1 or try p.result(body) != .undef) {
                const init = (try p.result(body)).toIndex() orelse return null;
                if (p.tag(init) != .splat) return null;
                for (body) |step| switch (p.tag(step)) {
                    .splat_op_result_ty, .int, .as_node, .splat, .break_inline => {},
                    else => return null,
                };
                observe_source = true;
            };
            const array = try p.arrayType(f.ty);
            const int = intType(array.elem_type) catch return null;
            const len = try p.fieldDimension(value, array.len, resolver) orelse return null;
            const end = p.integer(array.sentinel) catch return null;
            if (!int.fits(end)) return null;
            break :blk .{ .array = .{
                .elem = .{ .scalar = .{ .integer = int } },
                .len = len,
                .sentinel = @intCast(end & storageWidth(int).mask()),
            } };
        } else if (@TypeOf(resolver) != @TypeOf(null) and context != null and p.dependentField(f))
            try resolver.dependentField(context.?, f, record)
        else if (f.ty.toIndex() != null and p.tag(f.ty.toIndex().?) == .array_type and f.type_body.len >= 4 and p.tag(f.type_body[f.type_body.len - 3]) == .ptr_type) blk: {
            const array = p.storeOperands(f.ty.toIndex().?);
            const ptr = (pointer.decode(&p.zir, array.rhs) catch return null) orelse return null;
            if (@TypeOf(resolver) != @TypeOf(null) and context != null and (ptr.passing == .many or ptr.passing == .mutable_many))
                break :blk try resolver.dependentField(context.?, f, record);
            if (ptr.passing != .writable or !names.isThis(&p.zir, ptr.elem) or f.default_body != null) return null;
            const len = try p.fieldDimension(value, array.lhs, resolver) orelse return null;
            break :blk .{ .array = .{ .elem = .{ .record_address = record }, .len = len } };
        } else if (f.type_body.len >= 3 and p.tag(f.type_body[f.type_body.len - 3]) == .array_type_sentinel and p.tag(f.type_body[f.type_body.len - 2]) == .ptr_type) blk: {
            if (f.fixed or f.default_body != null) return null;
            const ptr = (pointer.decode(&p.zir, f.ty) catch return null) orelse return null;
            if ((ptr.passing != .read_only and ptr.passing != .writable) or ptr.elem != f.type_body[f.type_body.len - 3].toRef()) return null;
            const array = try p.arrayType(ptr.elem);
            const len = try p.fieldDimension(value, array.len, resolver) orelse return null;
            const end = p.literalSentinel(f.type_body[0 .. f.type_body.len - 3], array.elem_type, array.sentinel) catch return null;
            break :blk .{ .record_pointer = .{
                .target = null,
                .array_len = len,
                .array_scalar = .{ .integer = try intType(array.elem_type) },
                .array_sentinel = end,
                .writable = ptr.passing == .writable,
            } };
        } else if (generic.fixedArray(p.zir, f.type_body[0 .. f.type_body.len - 1], f.ty, &.{}) catch return null) |array| blk: {
            if (array.mode != .value) {
                if (f.fixed or f.default_body != null) return null;
                const len = try p.fieldDimension(value, array.len, resolver) orelse return null;
                const fixed = Signature.fixedArrayLen(&.{}, p, array, len, null) catch return null;
                break :blk .{ .record_pointer = .{
                    .target = null,
                    .array_len = fixed.len,
                    .array_scalar = fixed.elem,
                    .writable = array.mode == .writable,
                } };
            }
            var leaf = array;
            var rows: ?u32 = null;
            if (array.elem.toIndex()) |i| if (p.tag(i) == .array_type) {
                rows = try p.fieldDimension(value, array.len, resolver) orelse return null;
                const inner = p.storeOperands(i);
                leaf.len = inner.lhs;
                leaf.elem = inner.rhs;
            };
            const len = try p.fieldDimension(value, leaf.len, resolver) orelse return null;
            if (!f.fixed) if (f.default_body) |body| {
                const init = try p.result(body);
                const void_splat = rows == null and leaf.elem == .void_type and p.literalSplat(body, init) == .void_value;
                const empty = (rows orelse len) == 0 and body.len == 2 and init == body[0].toRef() and p.tag(body[0]) == .struct_init_empty_result;
                if (!empty and !void_splat and (body.len != 1 or init != .undef)) {
                    if (rows != null) return null;
                    switch (p.tag(init.toIndex() orelse return null)) {
                        .field_call => {},
                        .splat => {
                            _ = intType(leaf.elem) catch return null;
                            for (body) |step| switch (p.tag(step)) {
                                .splat_op_result_ty, .int, .negate, .as_node, .splat, .break_inline => {},
                                else => return null,
                            };
                        },
                        .array_init => {
                            _ = intType(leaf.elem) catch return null;
                            if (len == 0) return null;
                        },
                        else => return null,
                    }
                    observe_source = true;
                }
            };
            if (rows == null and parent != null and leaf.elem.toIndex() != null) if (generic.captureSlot(p.zir, leaf.elem.toIndex().?)) |slot| {
                const capture = container.captures[slot].unwrap();
                if (capture == .nested) if (try p.capturedVectorField(parent.?.owner, capture.nested)) |ty|
                    break :blk .{ .array = .{ .elem = .{ .vector = ty.vector }, .len = len } };
            };
            if (rows == null) if (try p.capturedRecord(value, leaf.elem, parent)) |child|
                break :blk .{ .array = .{ .elem = .{ .record = child }, .len = len } };
            if (rows == null and name.len != 0 and leaf.elem.toIndex() != null and p.tag(leaf.elem.toIndex().?) == .decl_val) {
                const nested = p.nestedField(container.decls, name, try p.declName(leaf.elem)) catch |err| switch (err) {
                    error.OutOfMemory, error.MissingFile, error.NameTooDeep => return err,
                    else => return null,
                };
                if (nested) |child| break :blk .{ .array = .{ .elem = child.addressElement() orelse return null, .len = len } };
            }
            if (@TypeOf(resolver) != @TypeOf(null) and rows == null) if (try resolver.siblingStruct(value, leaf.elem)) |child|
                break :blk .{ .array = .{ .elem = .{ .record = try p.recordType(child) orelse return null }, .len = len } };
            if (@TypeOf(resolver) != @TypeOf(null) and rows == null and len == 0) if (try resolver.capturedArrayUnion(value, leaf.elem)) |elem|
                break :blk .{ .array = .{ .elem = elem, .len = len } };
            const fixed: FixedArray = if (rows == null and (leaf.elem == .void_type or leaf.elem == .u0_type or floatWidth(leaf.elem) != null))
                .{ .elem = (try p.element(leaf.elem)).scalar, .len = len }
            else
                Signature.fixedArrayLen(&.{}, p, leaf, len, null) catch return null;
            break :blk .{ .array = .{ .elem = if (rows != null) .{ .row = .{ .leaf = fixed, .rows = null } } else .{ .scalar = fixed.elem }, .len = rows orelse len } };
        } else if (@TypeOf(resolver) != @TypeOf(null) and (value == .main_struct_inst or context != null or query_fields) and f.ty.toIndex() != null and
            (p.tag(f.ty.toIndex().?) == .field_call or (query_fields and p.tag(f.ty.toIndex().?) == .call)))
            try resolver.factoryField(arena, value, f)
        else if (@TypeOf(resolver) != @TypeOf(null) and query_fields and p.calledPointee(f) != null) blk: {
            const body = try arena.dupe(Inst.Index, f.type_body[0 .. f.type_body.len - 1]);
            body[body.len - 1] = f.type_body[f.type_body.len - 1];
            var pointee = f;
            pointee.type_body = body;
            pointee.ty = p.calledPointee(f).?;
            const target = try resolver.factoryField(arena, value, pointee);
            if (target != .record) return error.UnsupportedSignature;
            break :blk .{ .record_pointer = .{
                .target = null,
                .captured = target.record,
                .writable = p.data(f.ty.toIndex().?).ptr_type.flags.is_mutable,
            } };
        } else if (@TypeOf(resolver) != @TypeOf(null) and f.ty.toIndex() != null and p.tag(f.ty.toIndex().?) == .field_ptr_load) blk: {
            if (context) |c| if (f.type_body.len == 3 and f.type_body[1] == f.ty.toIndex().?) {
                const selector = p.zir.extraData(Inst.Field, p.data(f.type_body[1]).pl_node.payload_index).data;
                if (selector.lhs == f.type_body[0].toRef() and try c.isSelf(p, selector.lhs))
                    break :blk try c.aliasField(p.zir.nullTerminatedString(selector.field_name_start), resolver);
            };
            if (context) |c| if (try resolver.optionRecord(c, f)) |r| break :blk .{ .record = r };
            if (context) |c| if (try resolver.capturedNamespaceField(c, f)) |ty| break :blk ty;
            if (query_fields) if (try Factory.capturedProjection(p, f.type_body)) |member| {
                const base = container.captures[member.slot].unwrap();
                if (base == .instruction and p.tag(base.instruction) == .field_ptr_load)
                    break :blk try resolver.projectedField(arena, f, base.instruction.toRef(), member.name);
            };
            try p.checkSelector(f.type_body, f.ty.toIndex().?);
            if (try resolver.fileRecord(f.ty, .value)) |r| break :blk .{ .record = r };
            break :blk try resolver.namedField(arena, f);
        } else if (@TypeOf(resolver) != @TypeOf(null) and context != null and p.tag(f.type_body[f.type_body.len - 2]) == .call) blk: {
            const call = try generic.directCall(p.zir, f.type_body[0 .. f.type_body.len - 1], f.ty, &.{});
            break :blk try resolver.computedField(context.?, call);
        } else if (context) |c|
            try c.fieldType(p, arena, f, resolver)
        else
            p.autoField(arena, f, value, name, resolver) catch |err| switch (err) {
                error.OutOfMemory, error.MissingFile => return err,
                else => return null,
            };
        if (ty != .scalar and ty != .wide and ty != .array and ty != .void_value and container.layout != .auto) {
            if (container.layout != .@"extern") return null;
            switch (ty) {
                .many, .layout_only, .extended => {},
                .optional_single => |ptr| if (ptr.tagged()) return null,
                .callback => if (f.fixed or ty.callback != .known) return null,
                .record_pointer => |ptr| if (!ptr.optional and ptr.local_child == null) return null,
                .record => |r| if (r.kind != .@"extern") return null,
                .packed_record => |r| {
                    // An inferred backing integer has no ABI signedness.
                    if (r.reified != null or p.zir.getStructDecl(r.inst).backing_int_type_body == null) return null;
                    switch (r.int.bits()) {
                        8, 16, 32, 64 => {},
                        else => return null,
                    }
                },
                .tag => |t| {
                    if (!std.mem.eql(u8, t.file, p.file_path) or p.zir.getEnumDecl(t.inst).tag_type_body == null) return null;
                    switch (t.ty.bits()) {
                        8, 16, 32, 64, 128 => {},
                        else => return null,
                    }
                },
                .tagged => |t| if (!std.mem.eql(u8, t.file, p.file_path) or p.zir.getUnionDecl(t.inst).kind != .@"extern") return null,
                else => return null,
            }
        }
        // Unlike scalar defaults, nested literals have no separate replay read.
        if (ty == .record) if (f.default_body) |body| {
            if (body.len > 2) observe_source = true;
            if (!f.fixed and body.len == 3 and p.tag(body[1]) == .struct_init_empty) {
                // In `child: B = B{}`, AstGen reads the same capture slot
                // with distinct closure_get instructions in the two bodies.
                if (p.data(body[1]).un_node.operand != body[0].toRef()) return null;
                const child = f.ty.toIndex() orelse return null;
                if (p.tag(child) == .decl_val and p.tag(body[0]) == .decl_val) {
                    if (!std.mem.eql(u8, try p.declName(f.ty), try p.declName(body[0].toRef()))) return null;
                } else {
                    const slot = generic.captureSlot(p.zir, child) orelse return null;
                    if (generic.captureSlot(p.zir, body[0]) != slot) return null;
                }
            }
        };
        if ((ty == .optional_record or ty == .empty_error_record or ty == .vector) and f.default_body != null) observe_source = true;
        // Inline enums and unions have no declaration of their own to observe on replay.
        if (ty == .tag and ty.tag.name.len == 0) observe_source = true;
        if (ty == .tagged and ty.tagged.name.len == 0) observe_source = true;
        var empty_slice_default = false;
        if (context != null and f.default_body != null and ((ty == .record_pointer and ty.record_pointer.optional) or
            (ty == .slice and ty.slice.optional) or (ty == .sentinel_slice and ty.sentinel_slice.optional) or
            ty == .optional_context or (ty == .callback and ty.callback == .optional) or
            ty == .optional or ty == .optional_tag or ty == .optional_record or ty == .optional_storage or ty == .optional_anyerror))
        {
            const body = f.default_body.?;
            if (body.len != 1 or try p.result(body) != .null_value) return null;
        } else if (context != null and f.default_body != null and (ty == .tag or ty == .tagged)) {
            const body = f.default_body.?;
            if (body.len != 2 or p.tag(body[0]) != .decl_literal or try p.result(body) != body[0].toRef()) return null;
            observe_source = true;
        } else if (context != null and f.default_body != null and ty == .slice) {
            empty_slice_default = try p.emptyReference(f.default_body.?) or try p.emptyCapturedSlice(f);
            if (!empty_slice_default and (ty.slice.writable or !ty.slice.elem.same(.byte)) and !try p.undefinedDefault(f.default_body.?)) return null;
        } else if (context != null and f.default_body != null and ty == .sentinel_slice and ty.sentinel_slice.passing == .slice_z) {
            const body = f.default_body.?;
            if (body.len != 2 or p.tag(body[0]) != .str or try p.result(body) != body[0].toRef()) return null;
            observe_source = true;
        } else if (context != null and f.default_body != null and ty != .scalar and ty != .wide and ty != .array and ty != .void_value and ty != .optional_many and ty != .record) {
            if (ty != .many and (ty != .record_pointer or ty.record_pointer.target == null)) return null;
            const body = f.default_body.?;
            if (ty != .many or !try p.undefinedDefault(body)) {
                if (body.len != 2 and !(body.len == 3 and p.tag(body[0]) == .validate_ref_ty)) return null;
                const ref = body[body.len - 2];
                if (p.tag(ref) != .decl_ref or try p.result(body) != ref.toRef()) return null;
                // The default reads a sibling constant whose bytes can change without a layout edit.
                observe_source = true;
            }
        }
        if (f.fixed and ty != .scalar and ty != .array and ty != .record and ty != .callback) return null;
        if (f.fixed and ty == .array) observe_source = true;
        field.* = .{ .name = f.name, .ty = ty, .offset = undefined, .default_body = f.default_body, .fixed = f.fixed, .empty_slice_default = empty_slice_default };
        layout.* = if (f.fixed) .{ .size = 0, .alignment = 1 } else switch (ty) {
            .record, .record_storage => |r| r.layout,
            .packed_record => |r| (Scalar{ .integer = r.int }).layout(),
            .record_pointer, .enum_pointer, .indirect_optional, .context, .optional_context, .callback, .optional_single, .optional_many, .many, .layout_only, .single, .address_ptr, .descriptor_ptr, .record_many => .{ .size = 8, .alignment = 8 },
            .tagged => |t| t.layout,
            .reified_union => |u| u.storage.layout,
            .wide, .extended => Record.wide_layout,
            .scalar => |scalar| scalar.layout(),
            .vector => |v| try v.layout(),
            .array => |a| try a.elem.layout().array(try Array.storageCount(a.len, a.sentinel)),
            .array_storage => |storage| storage.layout,
            .optional_records => |a| a.layout,
            .optional => |payload| try payload.optionalLayout(),
            .optional_tag => |backing| try (Payload{ .integer = backing.ty }).optionalLayout(),
            .optional_record => |r| .{ .size = try std.math.add(u32, r.layout.size, r.layout.alignment), .alignment = r.layout.alignment },
            .optional_storage => |storage| storage.layout,
            .bare_error, .optional_error, .anyerror_value, .optional_anyerror, .empty_error_record, .error_void_storage => ErrorSet.layout,
            .error_union => |eu| eu.layout,
            .tag => |backing| (Scalar{ .integer = backing.ty }).layout(),
            .slice, .slice_string, .record_slice, .sentinel_slice => .{ .size = 16, .alignment = 8 },
            .void_value, .type_fields => .{ .size = 0, .alignment = 1 },
        };
        // A nominal capture has the carrier's layout, not its operations.
        if (context != null and context.?.nominal != null and f.type_body.len == 2 and
            generic.captureSlot(p.zir, f.type_body[0]) != null) field.ty = .layout_only;
    }
    if (container.field_align_body_lens != null) for (raw, fields, layouts) |f, *field, *slot| {
        const body = f.align_body orelse continue;
        const alignment = p.fieldAlignment(value, body, resolver) catch |err| switch (err) {
            error.OutOfMemory => return err,
            error.OutOfRange => return null,
            else => blk: {
                if (@TypeOf(resolver) == @TypeOf(null)) return null;
                if (context == null) break :blk try resolver.fieldAlignment(body, container.fields_baseline_src_node);
                if ((try p.scalarBody(body)).toIndex()) |i| if (p.tag(i) == .align_of)
                    break :blk try resolver.factoryAlignment(context.?, i);
                if (body.len != 2 or p.tag(body[0]) != .decl_val or try p.result(body) != body[0].toRef()) return null;
                break :blk try pointer.byteAlignment(try resolver.namedDimension(body[0].toRef()));
            },
        };
        field.alignment = alignment;
        slot.alignment = @intCast(alignment.toByteUnits());
    };
    const order: Layout.Order = if (container.layout == .@"extern") .@"extern" else .auto;
    const offsets = try arena.alloc(u32, Layout.storageLen(order, @intCast(count)));
    const layout = try Layout.structure(order, layouts, offsets);
    for (fields, offsets[0..count]) |*field, offset| field.offset = offset;
    record.* = .{
        .file = p.file_path,
        .name = name,
        .inst = value,
        .factory = context,
        .capture_free = context == null and container.captures.len == 0,
        .literal = if (observe_source) p.tree.getNodeSource(container.src_node) else "",
        .fields = fields,
        .layout = layout,
        .baseline = container.fields_baseline_src_node,
        .kind = order,
        .projected = false,
    };
    return record;
}

pub fn deinit(p: *Program) void {
    if (p.syntax_allocator) |syntax| {
        p.zir.deinit(syntax);
        p.tree.deinit(syntax);
    }
    p.* = undefined;
}

pub fn tag(p: *const Program, i: Inst.Index) Inst.Tag {
    return p.tags[@backingInt(i)];
}

pub fn isTypeQuery(p: *const Program, i: Inst.Index) bool {
    return p.tag(i) == .typeof_builtin or (p.tag(i) == .extended and p.data(i).extended.opcode == .typeof_peer);
}

fn resultQuery(p: *const Program, body: []const Inst.Index, ref: Inst.Ref) !?Inst.Index {
    const i = ref.toIndex() orelse return null;
    if (body.len < 2 or body[body.len - 2] != i) return null;
    if (p.isTypeQuery(i) and body.len == 2) return i;
    if (p.tag(i) != .field_type_ref) return null;
    _ = try p.scalarResult(body, ref);
    return i;
}

fn isTypeParameterMember(p: *const Program, i: Inst.Index, params: []const generic.Parameter) bool {
    if (p.tag(i) != .field_ptr_load) return false;
    const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
    const ptr = field.lhs.toIndex() orelse return false;
    if (p.tag(ptr) != .ref) return false;
    const owner = p.data(ptr).un_tok.operand;
    for (params) |param| if (param.inst.toRef() == owner) return param.isTypeArgument();
    return false;
}

pub fn data(p: *const Program, i: Inst.Index) Inst.Data {
    if (p.value_reads) |reads| {
        const slot = reads.slots[@backingInt(i)];
        if (slot < 64) reads.bits.* |= @as(u64, 1) << @intCast(slot);
    }
    return p.payloads[@backingInt(i)];
}

pub fn result(p: *const Program, body: []const Inst.Index) !Inst.Ref {
    const last = body[body.len - 1];
    return switch (p.tag(last)) {
        .break_inline, .@"break" => p.data(last).@"break".operand,
        else => error.UnsupportedExpression,
    };
}

// The byte IR carrier for u0 is private. Do not give it a byte of
// aggregate layout or expose it as a C ABI type via Scalar.fromRef.
pub const zero_bit = Int.init(.unsigned, 0) catch unreachable;

pub fn intType(ref: Inst.Ref) !Int {
    return switch (ref) {
        .u8_type => ir.Width.byte.integer(),
        .u16_type => ir.Width.word.integer(),
        .u32_type => ir.Width.dword.integer(),
        .u64_type => ir.Width.qword.integer(),
        .usize_type => .usize,
        .i8_type => ir.Width.byte.signedInteger(),
        .i16_type => ir.Width.word.signedInteger(),
        .i32_type => ir.Width.dword.signedInteger(),
        .i64_type => ir.Width.qword.signedInteger(),
        .isize_type => .isize,
        .c_char_type => .c_char,
        .c_short_type => .c_short,
        .c_ushort_type => .c_ushort,
        .c_int_type => .c_int,
        .c_uint_type => .c_uint,
        .c_long_type => .c_long,
        .c_ulong_type => .c_ulong,
        .c_longlong_type => .c_longlong,
        .c_ulonglong_type => .c_ulonglong,
        else => error.UnsupportedSignature,
    };
}

pub fn intRef(ty: Int) !Inst.Ref {
    const refs = [_]Inst.Ref{
        .u8_type,     .u16_type,     .u32_type,        .u64_type,         .usize_type,
        .i8_type,     .i16_type,     .i32_type,        .i64_type,         .isize_type,
        .c_char_type, .c_short_type, .c_ushort_type,   .c_int_type,       .c_uint_type,
        .c_long_type, .c_ulong_type, .c_longlong_type, .c_ulonglong_type,
    };
    inline for (refs) |ref| if (ty == comptime try intType(ref)) return ref;
    return error.UnsupportedSignature;
}

// Keep padded integers out of intType: its callers include C signatures
// and aggregate storage. AstGen gives u1 and u29 their own builtin refs.
pub fn countType(p: *const Program, ref: Inst.Ref) ?Int {
    if (ref == .none) return null;
    if (ref == .u1_type) return Int.init(.unsigned, 1) catch unreachable;
    if (ref == .u29_type) return Int.init(.unsigned, 29) catch unreachable;
    const i = ref.toIndex() orelse return null;
    if (p.tag(i) != .int_type) return null;
    const t = p.data(i).int_type;
    if (t.bit_count == 0 or t.bit_count > 63) return null;
    return Int.init(t.signedness, t.bit_count) catch unreachable;
}

pub fn storageWidth(ty: Int) ir.Width {
    return ir.Width.forBits(ty.bits()).?;
}

pub const Payload = union(enum) {
    never,
    zero_enum: *const Enum,
    void_value,
    boolean,
    integer: Int,
    optional_integer: Int,
    optional_void,
    float: ir.Width,

    pub fn fromScalar(ty: Scalar) !Payload {
        return switch (ty) {
            .void_value => .void_value,
            .boolean => .boolean,
            .integer => |int| .{ .integer = int },
            .float => |width| .{ .float = width },
            .optional, .optional_context => error.UnsupportedSignature,
        };
    }

    // A zero-bit child still needs a presence byte unless it has no values.
    pub fn optionalLayout(ty: Payload) !Layout {
        return ty.scalar().layout().withPresence(ty != .never);
    }

    pub fn scalar(ty: Payload) Scalar {
        return switch (ty) {
            // Only the presence bit matters. Use the private zero-bit carrier.
            .never, .void_value, .zero_enum => .{ .integer = zero_bit },
            .boolean => .boolean,
            .integer => |int| .{ .integer = int },
            .optional_integer => |int| .{ .optional = .{ .integer = int } },
            .optional_void => .{ .optional = .void_value },
            .float => |width| .{ .float = width },
        };
    }
};

pub const Scalar = union(enum) {
    void_value,
    boolean,
    integer: Int,
    float: ir.Width,
    optional: Payload,
    optional_context: bool, // ?*anyopaque, writable; zero encodes null

    pub fn peer(ty: Scalar) scalar_peers.Peer {
        return switch (ty) {
            .boolean => .boolean,
            .integer => |int| .{ .integer = int },
            .float => |width| .{ .float = width },
            .void_value, .optional, .optional_context => .unsupported,
        };
    }

    pub fn fromPeers(peers: ScalarPeers) !?Scalar {
        return switch (try peers.result()) {
            .boolean => .boolean,
            .integer => |int| .{ .integer = int },
            .float => |width| .{ .float = width },
            .int_literal, .float_literal => null,
            .unsupported => unreachable,
        };
    }

    pub fn fromRef(ref: Inst.Ref) !Scalar {
        return if (ref == .bool_type) .boolean else .{ .integer = try intType(ref) };
    }

    pub fn zeroBit(ty: Scalar) bool {
        return ty == .void_value or (ty == .integer and ty.integer == zero_bit);
    }

    pub fn fromElementRef(ref: Inst.Ref) !Scalar {
        return if (floatWidth(ref)) |width| .{ .float = width } else fromRef(ref);
    }

    pub fn wideOptional(ty: Scalar) bool {
        return ty == .optional and ty.optional.scalar().storage() == .qword;
    }

    pub fn storage(ty: Scalar) ir.Width {
        return switch (ty) {
            .void_value => .byte,
            .boolean => .byte,
            .integer => |int| storageWidth(int),
            .float => |width| width,
            .optional, .optional_context => .qword,
        };
    }

    pub fn layout(ty: Scalar) Layout {
        if (ty.zeroBit()) return .{ .size = 0, .alignment = 1 };
        // The packed SSA word is private. Pointers, fields and array lanes
        // all address the payload followed by Zig's presence byte.
        if (ty == .optional) return ty.optional.optionalLayout() catch unreachable;
        if (ty == .integer and ty.integer.isWordPair()) return Record.wide_layout;
        const bytes = @divExact(@backingInt(ty.storage()), 8);
        return .{ .size = bytes, .alignment = bytes };
    }
};

pub const Record = struct {
    pub const wide_layout: Layout = .{ .size = 16, .alignment = 16 };

    file: []const u8,
    name: []const u8,
    inst: Inst.Index,
    factory: ?*Factory,
    literal: []const u8,
    fields: []const Field,
    layout: Layout,
    baseline: Ast.Node.Index,
    kind: Layout.Order,
    projected: bool,
    capture_free: bool,
    reified: ?*const StructFields.Reified = null,
    tuple_schema: ?[]const TupleField = null,

    pub fn fieldPointer(r: *const Record, base: ?std.mem.Alignment, field: Field) ?std.mem.Alignment {
        const natural = switch (field.ty) {
            .array => |a| a.elem.layout().alignment,
            .error_void_storage => ErrorSet.layout.alignment,
            .error_union => |eu| eu.layout.alignment,
            .optional_record => |r_child| r_child.layout.alignment,
            .indirect_optional, .slice, .record_slice => 8,
            .tagged => |t| t.layout.alignment,
            .tag => |backing| (Scalar{ .integer = backing.ty }).layout().alignment,
            .packed_record => |child| (Scalar{ .integer = child.int }).layout().alignment,
            else => field.ty.addressElement().?.layout().alignment,
        };
        return r.layout.fieldPointer(r.kind, base, field.offset, natural, field.alignment);
    }

    pub fn local(r: *const Record) ?*Factory {
        const f = r.factory orelse return null;
        return if (f.origin == .local) f else null;
    }

    pub fn fileOwned(r: *const Record) bool {
        return r.factory == null and (r.inst == .main_struct_inst or r.name.len != 0);
    }

    pub const Tagged = struct {
        pub const Variant = struct {
            name: []const u8,
            ty: Inst.Ref,
            resolved: ?*const FieldType = null,
            // Sema resolved the storage in the payload's lexical scope.
            // The calling convention can forward it, but has no value codec.
            layout_only: ?Layout = null,

            pub fn resolve(v: *Variant, arena: Allocator, value: FieldType) !void {
                const ty = try arena.create(FieldType);
                ty.* = value;
                v.resolved = ty;
            }
        };
        captured: bool,
        reified: ?*const UnionInfo.Frozen = null,
        file: []const u8,
        inst: Inst.Index,
        bare: bool = false,
        parent: ?Inst.Index = null,
        name: []const u8,
        variants: []const Variant,
        factory: ?*const Factory = null,
        has_slice: bool,
        has_pointer: bool,
        read_only_bytes: bool,
        // Const pointer alternatives can move with the union without being byte slices.
        relocatable: bool,
        // A storage-only record may carry an address without being a pointer variant.
        has_record_pointer: bool,
        tag_offset: ?u32, // Extern and single-field ordinary unions have no discriminant.
        tag_width: ir.Width = .byte,
        tag_values: []const u64 = &.{},
        implicit_tag: ?usize = null,
        safety_only: bool = false,
        layout: Layout,

        // An uninhabited arm reserves its ordinal but needs no discriminant.
        pub fn soleVariant(variants: []const Variant) ?usize {
            var active: ?usize = null;
            for (variants, 0..) |variant, i| {
                if (variant.ty == .noreturn_type) continue;
                if (active != null) return null;
                active = i;
            }
            return active;
        }

        pub fn mayBorrowPointer(t: *const Tagged) bool {
            return t.has_pointer or t.has_record_pointer;
        }

        pub fn declaredBy(t: *const Tagged, file: []const u8, inst: Inst.Index) bool {
            return !t.bare and (t.tag_offset != null or t.implicit_tag != null) and t.inst == inst and std.mem.eql(u8, t.file, file);
        }

        pub fn sameType(t: *const Tagged, other: *const Tagged) bool {
            if (t.reified) |schema| return std.mem.eql(u8, schema.symbol, (other.reified orelse return false).symbol);
            if (other.reified != null) return false;
            if (t.bare != other.bare or t.inst != other.inst or !std.mem.eql(u8, t.file, other.file)) return false;
            if (!Factory.sameArguments(t.factory, other.factory)) return false;
            // The inline union captures exactly its payload type.
            return t.tag_offset != null or t.variants[0].ty == other.variants[0].ty;
        }

        fn sameStorage(a: *const Tagged, b: *const Tagged) bool {
            if (a.variants.len != b.variants.len) return false;
            if (a.tag_offset != b.tag_offset or !std.meta.eql(a.layout, b.layout)) return false;
            if (a.tag_width != b.tag_width or !std.mem.eql(u64, a.tag_values, b.tag_values)) return false;
            if (a.implicit_tag != b.implicit_tag) return false;
            if (a.read_only_bytes != b.read_only_bytes or a.relocatable != b.relocatable) return false;
            if (a.has_slice != b.has_slice or a.has_pointer != b.has_pointer or a.has_record_pointer != b.has_record_pointer) return false;
            for (a.variants, b.variants) |x, y| {
                if (!std.mem.eql(u8, x.name, y.name) or !std.meta.eql(x.layout_only, y.layout_only)) return false;
                if (x.resolved) |ty| {
                    if (!ty.same((y.resolved orelse return false).*)) return false;
                } else if (y.resolved != null or x.ty != y.ty) return false;
            }
            return true;
        }

        pub fn index(t: *const Tagged, name: []const u8) !usize {
            for (t.variants, 0..) |v, i| if (std.mem.eql(u8, v.name, name)) return i;
            return error.MissingMember;
        }

        pub fn literalIndex(t: *const Tagged, name: []const u8) !usize {
            const i = try t.index(name);
            if (t.safety_only or t.variants[i].ty != .void_type) return error.TypeMismatch;
            return i;
        }

        pub fn tagValue(t: *const Tagged, i: usize) u64 {
            return if (t.tag_values.len == 0) i else t.tag_values[i];
        }

        pub fn tagIndex(t: *const Tagged, value: u64) ?usize {
            if (t.tag_values.len != 0) return std.mem.findScalar(u64, t.tag_values, value);
            return if (value < t.variants.len) @intCast(value) else null;
        }

        pub fn payloadOffset(t: *const Tagged) u32 {
            return if (t.tag_offset == 0) @backingInt(t.tag_width) / 8 else 0;
        }

        pub fn payload(t: *const Tagged, i: usize) !FieldType {
            if (t.variants[i].layout_only != null) return error.UnsupportedBody;
            if (t.variants[i].resolved) |ty| return ty.*;
            return switch (t.variants[i].ty) {
                .void_type => .void_value,
                .slice_const_u8_type => .{ .slice = .{ .elem = .byte, .writable = false } },
                .slice_const_u8_sentinel_0_type => .{ .sentinel_slice = .{ .optional = false, .end = .zero_byte } },
                else => |ref| .{ .scalar = try Scalar.fromElementRef(ref) },
            };
        }
    };

    const FieldArray = struct {
        elem: Element,
        len: u32,
        sentinel: ?u64 = null,
        default_table: ?*const constant_data.Table = null,

        pub fn count(a: FieldArray) u32 {
            if (a.elem == .row) return a.len * a.elem.row.count();
            if (a.elem == .enum_row) return a.len * a.elem.enum_row.count();
            return a.len + @as(u32, @intFromBool(a.sentinel != null));
        }

        pub fn scalar(a: FieldArray) !Scalar {
            return switch (a.elem) {
                .row => |row| row.leaf.elem,
                .scalar => |leaf| leaf,
                .enumeration => |e| .{ .integer = e.tag },
                .enum_row => |row| .{ .integer = row.elem.tag },
                else => error.UnsupportedBody,
            };
        }
    };

    pub const CallbackField = union(enum) {
        known: struct { signature: *const Signature, default_name: []const u8 },
        deferred: []const Inst.Index,
        file_alias: []const Inst.Index,
        optional: Inst.Index,
    };

    pub const FieldType = union(enum) {
        tagged: *const Tagged,
        reified_union: struct { schema: *const UnionInfo.Frozen, storage: Layout.Union, borrows: bool, pointers: bool },
        record: *const Record,
        packed_record: PackedRecord,
        indirect_optional: Element,
        // Resolve named targets in the declaring file on use. Captures
        // already belong to a specialization and may come from another file.
        record_pointer: struct {
            target: ?names.Path,
            captured: ?*const Record = null,
            captured_decl: ?StructFields.Declaration = null,
            writable: bool,
            is_volatile: bool = false,
            optional: bool = false,
            alignment: ?std.mem.Alignment = null,
            // *?T points at the optional slot, unlike ?*T.
            optional_child: ?Inst.Index = null,
            local_child: ?Inst.Index = null,
            array_len: ?u32 = null,
            array_scalar: ?Scalar = null,
            array_sentinel: ?u64 = null,
        },
        context: bool, // writable *anyopaque
        optional_context: bool, // nullable pointer, copied without unwrapping
        callback: CallbackField,
        scalar: Scalar,
        wide: Int,
        extended: Inst.Ref,
        vector: Vector,
        array: FieldArray,
        optional: Payload,
        optional_record: *const Record,
        empty_error_record: *const Record,
        single: SingleField,
        address_ptr: Element.Address,
        enum_pointer: @FieldType(TypeValue, "tuple_pointer"),
        descriptor_ptr: Element.Slice,
        optional_single: Result.OptionalSingle,
        // A null offset means the pointer itself encodes null.
        optional_storage: struct {
            layout: Layout,
            presence: ?u32,
            array: ?FieldArray = null,
            tagged: ?*const Tagged = null,
            reified: ?*const UnionInfo.Frozen = null,
            has_slice: bool = false,
            factory_call: ?Inst.Index = null,
            view: enum { none, read_only_bytes, opaque_error } = .none,
        },
        optional_many: struct { child: Inst.Index, passing: pointer.Passing },
        many: Result.Slice,
        record_many: struct { target: names.Path, passing: pointer.Passing },
        bare_error: *error_flow.Capture,
        optional_error: *error_flow.Capture,
        anyerror_value,
        optional_anyerror,
        error_union: struct {
            codes: *error_flow.Capture,
            layout: Layout,
            error_offset: u32,
            integer: ?Int = null,
            record: ?*const Record = null,
            void_payload: bool = false,
            optional: bool = false,

            pub fn payloadOffset(eu: @FieldType(FieldType, "error_union")) u32 {
                return if (eu.error_offset == 0) ErrorSet.layout.size else 0;
            }
        },
        tag: EnumTag,
        optional_tag: EnumTag,
        slice: struct { elem: Element, writable: bool, optional: bool = false, alignment: ?std.mem.Alignment = null },
        slice_string,
        sentinel_slice: struct {
            optional: bool,
            end: union(enum) { zero_byte, null_pointer, integer: pointer.Info },
            passing: pointer.Passing = .slice_z,
        },
        record_slice: struct { target: ?names.Path, writable: bool, alignment: ?std.mem.Alignment = null, optional_element: bool = false },
        type_fields: *const Anonymous,
        array_storage: struct { layout: Layout, copy: enum { unsupported, plain, byte_views } = .unsupported },
        optional_records: struct { layout: Layout, payload: *const Record, wrapped: bool = false },
        // A copy layout without the factory captures needed for a typed projection.
        record_storage: *const Record,
        error_void_storage: u16,
        void_value,
        layout_only,

        const EnumTag = struct {
            file: []const u8,
            name: []const u8,
            ty: Int,
            inst: Inst.Index,
            captured: ?*const Enum = null,

            fn eql(a: EnumTag, b: EnumTag) bool {
                if (a.captured) |e| {
                    if (!e.sameType(b.captured orelse return false)) return false;
                } else if (b.captured != null) return false;
                return a.ty == b.ty and std.mem.eql(u8, a.file, b.file) and std.mem.eql(u8, a.name, b.name);
            }
        };

        pub fn scalarOptional(ty: FieldType) ?Payload {
            return switch (ty) {
                .optional => |payload| payload,
                .optional_tag => |backing| .{ .integer = backing.ty },
                else => null,
            };
        }

        pub fn globalVariant(ty: FieldType) bool {
            return ty == .tagged or ty == .void_value or ty == .error_union or ty == .bare_error or ty == .optional_error or ty == .array_storage or ty == .optional_records;
        }

        // Member order determines the stored code even when layout is unchanged.
        fn sameCodes(a: *const error_flow.Capture, b: *const error_flow.Capture) bool {
            if (a.count() != b.count()) return false;
            for (a.names.keys(), b.names.keys()) |x, y| if (!std.mem.eql(u8, x, y)) return false;
            return true;
        }

        pub fn sameTarget(a: ?names.Path, b: ?names.Path) bool {
            const x = a orelse return b == null;
            const y = b orelse return false;
            if (x.fields.len != y.fields.len) return false;
            for (x.fields, y.fields) |left, right| if (!std.mem.eql(u8, left, right)) return false;
            return switch (x.start) {
                .decl => |name| y.start == .decl and std.mem.eql(u8, name, y.start.decl),
                .import => |path| y.start == .import and std.mem.eql(u8, path, y.start.import),
            };
        }

        fn same(a: FieldType, b: FieldType) bool {
            if (a == .type_fields) return b == .type_fields and (a.type_fields.sameType(b.type_fields.*) catch false);
            if (a == .reified_union) return b == .reified_union and a.reified_union.borrows == b.reified_union.borrows and a.reified_union.pointers == b.reified_union.pointers and std.meta.eql(a.reified_union.storage, b.reified_union.storage) and
                std.mem.eql(u8, a.reified_union.schema.symbol, b.reified_union.schema.symbol);
            if (a == .tagged) {
                return b == .tagged and std.mem.eql(u8, a.tagged.file, b.tagged.file) and
                    std.mem.eql(u8, a.tagged.name, b.tagged.name) and a.tagged.sameStorage(b.tagged);
            }
            if (a == .optional_storage and a.optional_storage.tagged != null) {
                if (b != .optional_storage) return false;
                return FieldType.same(.{ .tagged = a.optional_storage.tagged.? }, .{ .tagged = b.optional_storage.tagged orelse return false });
            }
            if (a == .optional_storage and a.optional_storage.reified != null) {
                if (b != .optional_storage) return false;
                const schema = b.optional_storage.reified orelse return false;
                // Separate evaluations own distinct snapshots of the same union.
                if (!std.mem.eql(u8, a.optional_storage.reified.?.symbol, schema.symbol)) return false;
                var normalized = a.optional_storage;
                normalized.reified = schema;
                return std.meta.eql(normalized, b.optional_storage);
            }
            if (a == .record) return b == .record and a.record.same(b.record);
            if (a == .enum_pointer and a.enum_pointer.enumeration != null) {
                if (b != .enum_pointer) return false;
                if (!a.enum_pointer.enumeration.?.sameType(b.enum_pointer.enumeration orelse return false)) return false;
                var normalized = a.enum_pointer;
                normalized.enumeration = b.enum_pointer.enumeration;
                return std.meta.eql(normalized, b.enum_pointer);
            }
            if (a == .indirect_optional) return b == .indirect_optional and a.indirect_optional.same(b.indirect_optional);
            if (a == .record_storage) return b == .record_storage and a.record_storage.same(b.record_storage);
            if (a == .optional_record) return b == .optional_record and a.optional_record.same(b.optional_record);
            if (a == .optional_records) return b == .optional_records and a.optional_records.wrapped == b.optional_records.wrapped and std.meta.eql(a.optional_records.layout, b.optional_records.layout) and a.optional_records.payload.same(b.optional_records.payload);
            if (a == .empty_error_record) return b == .empty_error_record and a.empty_error_record.same(b.empty_error_record);
            if (a == .array) return b == .array and a.array.len == b.array.len and a.array.sentinel == b.array.sentinel and a.array.elem.same(b.array.elem);
            if (a == .record_slice) return b == .record_slice and a.record_slice.writable == b.record_slice.writable and
                a.record_slice.alignment == b.record_slice.alignment and a.record_slice.optional_element == b.record_slice.optional_element and
                sameTarget(a.record_slice.target, b.record_slice.target);
            if (a == .record_many) return b == .record_many and a.record_many.passing == b.record_many.passing and sameTarget(a.record_many.target, b.record_many.target);
            if (a == .many) return b == .many and a.many.passing == b.many.passing and a.many.is_volatile == b.many.is_volatile and
                a.many.alignment == b.many.alignment and a.many.sentinel() == b.many.sentinel() and a.many.elem.same(b.many.elem);
            if (a == .slice) return b == .slice and a.slice.writable == b.slice.writable and a.slice.optional == b.slice.optional and a.slice.alignment == b.slice.alignment and a.slice.elem.same(b.slice.elem);
            if (a == .error_union) {
                if (b != .error_union) return false;
                const x = a.error_union;
                const y = b.error_union;
                if (x.void_payload != y.void_payload or x.optional != y.optional) return false;
                if ((x.record == null) != (y.record == null)) return false;
                if (x.record) |r| if (!r.same(y.record.?)) return false;
                return x.integer == y.integer and x.error_offset == y.error_offset and std.meta.eql(x.layout, y.layout) and sameCodes(x.codes, y.codes);
            }
            if (a == .bare_error) return b == .bare_error and sameCodes(a.bare_error, b.bare_error);
            if (a == .optional_error) return b == .optional_error and sameCodes(a.optional_error, b.optional_error);
            if (a == .record_pointer) {
                if (b != .record_pointer or a.record_pointer.writable != b.record_pointer.writable or a.record_pointer.optional != b.record_pointer.optional) return false;
                if (a.record_pointer.is_volatile != b.record_pointer.is_volatile) return false;
                if (a.record_pointer.alignment != b.record_pointer.alignment) return false;
                if (a.record_pointer.optional_child != b.record_pointer.optional_child) return false;
                if (a.record_pointer.local_child != b.record_pointer.local_child) return false;
                if (a.record_pointer.array_len != b.record_pointer.array_len) return false;
                if (a.record_pointer.array_sentinel != b.record_pointer.array_sentinel) return false;
                if (!std.meta.eql(a.record_pointer.array_scalar, b.record_pointer.array_scalar)) return false;
                if (!std.meta.eql(a.record_pointer.captured_decl, b.record_pointer.captured_decl)) return false;
                if (a.record_pointer.captured) |r| return r.same(b.record_pointer.captured orelse return false);
                if (b.record_pointer.captured != null) return false;
                return sameTarget(a.record_pointer.target, b.record_pointer.target);
            }
            if (a == .callback) {
                if (b != .callback) return false;
                return switch (a.callback) {
                    .known => |x| b.callback == .known and x.signature.eql(b.callback.known.signature) and std.mem.eql(u8, x.default_name, b.callback.known.default_name),
                    .deferred => |body| b.callback == .deferred and body.ptr == b.callback.deferred.ptr,
                    .file_alias => |body| b.callback == .file_alias and body.ptr == b.callback.file_alias.ptr,
                    .optional => |ptr| b.callback == .optional and ptr == b.callback.optional,
                };
            }
            if (a == .optional_tag) return b == .optional_tag and a.optional_tag.eql(b.optional_tag);
            if (a == .tag) return b == .tag and a.tag.eql(b.tag);
            if (a == .packed_record) return b == .packed_record and a.packed_record.same(b.packed_record);
            return std.meta.eql(a, b);
        }

        pub fn addressElement(ty: FieldType) ?Element {
            return switch (ty) {
                .void_value => .{ .scalar = .void_value },
                .scalar => |scalar| .{ .scalar = scalar },
                .single => |ptr| if (ptr.child == .integer and ptr.alignment == null) .{ .address = .init(ptr.child.integer, ptr.passing) } else null,
                .record => |record| .{ .record = record },
                else => null,
            };
        }

        pub fn storage(ty: FieldType) !ir.Width {
            return switch (ty) {
                .callback => .qword,
                .packed_record => |r| storageWidth(r.int),
                .scalar => |scalar| scalar.storage(),
                .record_pointer, .enum_pointer, .indirect_optional, .context, .optional_context, .optional_single, .optional_many, .many, .single, .address_ptr, .descriptor_ptr, .record_many => .qword,
                .bare_error, .optional_error, .anyerror_value, .optional_anyerror, .empty_error_record, .error_void_storage => .word,
                .tag => |backing| ir.Width.forBits(backing.ty.bits()) orelse error.UnsupportedBody,
                .optional_storage, .optional_tag, .type_fields, .array_storage, .optional_records, .reified_union => error.UnsupportedBody,
                .wide, .extended, .optional, .optional_record, .tagged, .record, .record_storage, .vector, .array, .slice, .slice_string, .record_slice, .sentinel_slice, .void_value, .error_union, .layout_only => error.UnsupportedBody,
            };
        }
    };
    pub const Field = struct {
        name: []const u8,
        ty: FieldType,
        offset: u32,
        alignment: ?std.mem.Alignment = null,
        default_body: ?[]const Inst.Index,
        fixed: bool,
        // An empty slice default emits constants with no separate scalar read.
        empty_slice_default: bool,
        // The pointee is resolved on access, but a copy already carries its borrow.
        factory_pointer_writable: ?bool = null,
    };

    pub fn hasBorrow(r: *const Record, access: enum { any, writable, scalar_pointer, record_address, descriptor, address_word, slice, context, writable_context, table, writable_table }) bool {
        for (r.fields) |field| switch (field.ty) {
            .layout_only => if (field.factory_pointer_writable) |writable| {
                if (access == .any or access == .record_address or (access == .writable and writable)) return true;
            },
            .tagged => |t| {
                if ((access == .any or access == .slice) and t.has_slice) return true;
                if ((access == .scalar_pointer or access == .record_address) and t.mayBorrowPointer()) return true;
            },
            .reified_union => |u| {
                if (u.borrows and (access == .any or access == .slice or access == .descriptor)) return true;
                if (u.pointers and (access == .scalar_pointer or access == .record_address)) return true;
            },
            .record, .record_storage, .optional_record => |child| if (child.hasBorrow(access)) return true,
            .optional_records => |a| if (a.payload.hasBorrow(access)) return true,
            .array_storage => |a| if (a.copy == .byte_views and (access == .any or access == .slice or access == .descriptor)) return true,
            .optional_storage => |opt| if (opt.has_slice and (access == .any or access == .slice or access == .descriptor)) return true,
            .many => |ptr| if (access == .any or access == .descriptor or (access == .writable and ptr.passing.isMutableMany())) return true,
            .record_many => |ptr| if (access == .any or access == .descriptor or (access == .writable and ptr.passing.isMutableMany())) return true,
            .scalar => |ty| if (access == .address_word and ty == .integer and ty.integer.bits() >= 64) return true,
            // The pointee can also be a field of a borrowed receiver.
            inline .single, .address_ptr => |ptr| if (access == .any or access == .scalar_pointer or access == .record_address or (access == .writable and ptr.passing == .writable)) return true,
            .enum_pointer => |ptr| if (access == .any or access == .scalar_pointer or access == .record_address or (access == .writable and ptr.mutable)) return true,
            .descriptor_ptr => if (access == .any or access == .descriptor or access == .record_address or access == .writable) return true,
            .optional_single => |ptr| if (access == .any or access == .scalar_pointer or (access == .writable and ptr.writable())) return true,
            .indirect_optional => if (access == .any or access == .record_address) return true,
            .record_pointer => |ptr| if (access == .record_address or (access == .scalar_pointer and ptr.array_scalar != null) or ((ptr.array_len != null or !ptr.optional) and
                (access == .any or (access == .writable and ptr.writable)))) return true,
            .array => |a| {
                if (a.elem == .record and a.elem.record.hasBorrow(access)) return true;
                if (a.elem == .slice and (access == .any or access == .slice or access == .descriptor or (access == .writable and a.elem.slice.writable))) return true;
                if (a.elem == .optional_record_address and (access == .any or access == .writable or access == .record_address)) return true;
                if (a.elem == .address and (access == .any or access == .descriptor or (access == .writable and a.elem.address.passing.isMutableMany()))) return true;
                if (a.elem == .record_address and (access == .any or access == .writable or access == .record_address)) return true;
            },
            .context, .optional_context => |writable| if (switch (access) {
                .any, .context => true,
                .writable, .writable_context => writable,
                .scalar_pointer, .record_address, .descriptor, .address_word, .slice, .table, .writable_table => false,
            }) return true,
            .slice => |slice| if (!field.fixed and switch (access) {
                .any, .slice, .descriptor => true,
                .writable => slice.writable or (slice.elem == .slice and slice.elem.slice.writable),
                // Only descriptor tables use synthesized slots. Ordinary
                // record arrays can still receive borrowed fields on write.
                .table => slice.elem == .slice,
                .writable_table => slice.writable and slice.elem.carriesBorrow(),
                .scalar_pointer, .record_address, .address_word, .context, .writable_context => false,
            }) return true,
            .slice_string => if (access == .any or access == .slice) return true,
            .sentinel_slice => |view| if (access == .any or access == .slice or (access == .writable and view.passing.isMutableSlice())) return true,
            .record_slice => |slice| if (access == .any or access == .slice or access == .descriptor or (access == .writable and slice.writable)) return true,
            else => {},
        };
        return false;
    }

    pub fn scalarFields(r: *const Record) bool {
        for (r.fields) |f| if (f.ty != .scalar) return false;
        return true;
    }

    pub fn readOnlyBytes(r: *const Record) bool {
        return r.byteView(.read_only);
    }

    // Moving a whole record copies its descriptors and opaque payloads
    // without certifying their borrows as read-only bytes.
    pub fn byteView(r: *const Record, use: enum { read_only, relocate }) bool {
        const moving = use == .relocate;
        var found = false;
        for (r.fields) |field| switch (field.ty) {
            .scalar => {},
            .reified_union => |u| if (moving or u.borrows) return false,
            // An optional scalar moves with the record and carries no loan.
            .anyerror_value, .optional, .optional_tag, .tag, .packed_record => if (!moving) return false,
            .array => |a| if (!moving or !a.elem.same(.byte)) return false,
            .optional_record => |child| if (!moving or !child.scalarFields()) return false,
            .record_pointer => |ptr| {
                if (!moving or ptr.writable) return false;
                if (!ptr.optional and (ptr.is_volatile or ptr.array_len != null or ptr.optional_child != null)) return false;
            },
            // The sentinel lives in the backing allocation, outside the
            // two words that move with the record.
            .optional_many, .record_slice, .sentinel_slice => {
                if (!moving) return false;
                found = true;
            },
            .record => |child| {
                // A nested value without borrows only contributes to the stride.
                if (child.scalarFields()) continue;
                if (!moving) return false;
                // Inline state moves with the record without publishing a descriptor.
                for (child.fields) |f| switch (f.ty) {
                    .scalar, .tag => {},
                    .tagged => |t| if (t.has_slice or t.mayBorrowPointer()) break,
                    else => break,
                } else continue;
                // Move an erased handle together with its immutable dispatch table.
                if (child.fields.len == 2 and child.fields[0].ty == .context and child.fields[1].ty == .record_pointer) {
                    const table = child.fields[1].ty.record_pointer;
                    if (table.writable or table.optional or table.is_volatile or table.array_len != null or table.optional_child != null) return false;
                } else if (!child.byteView(.relocate)) return false;
                found = true;
            },
            .tagged => |tagged| {
                // Scalar alternatives neither supply a byte view nor invalidate a sibling's.
                if (!moving and !tagged.has_slice and !tagged.mayBorrowPointer()) {
                    for (tagged.variants) |variant| {
                        if (variant.layout_only != null or variant.resolved != null) break;
                        if (variant.ty != .void_type and variant.ty != .noreturn_type) _ = Scalar.fromElementRef(variant.ty) catch break;
                    } else continue;
                }
                if (!tagged.read_only_bytes and (!moving or !tagged.relocatable)) return false;
                found = true;
            },
            .slice => |slice| {
                // Relocation strides over the descriptor, independent of its element layout.
                if (!moving and (slice.writable or !slice.elem.same(.byte))) return false;
                found = true;
            },
            .optional_storage => |opt| {
                if (!moving and opt.view != .read_only_bytes) return false;
                found = found or opt.has_slice or opt.view != .none;
            },
            else => return false,
        };
        return found;
    }

    // Whole-record stores also publish many pointers, which have no length.
    pub fn publishesBorrow(r: *const Record) bool {
        return r.hasBorrow(.any) or r.hasBorrow(.descriptor) or r.hasBorrow(.record_address);
    }

    // A const receiver can still reach writable storage through its fields.
    pub fn mayStoreDescriptor(r: *const Record, writable: bool) bool {
        // A factory's captured optional pointer occupies a layout-only field.
        if (writable) if (r.factory) |f| if (f.pointee != null) return true;
        for (r.fields) |field| switch (field.ty) {
            .layout_only => if (field.factory_pointer_writable != null) return true,
            .record, .record_storage, .optional_record => |child| if (child.mayStoreDescriptor(writable)) return true,
            .optional_records => |a| if (a.payload.mayStoreDescriptor(writable)) return true,
            .array => |a| if ((a.elem == .address and writable) or (a.elem == .record and a.elem.record.mayStoreDescriptor(writable))) return true,
            .array_storage => |a| if (writable and a.copy == .byte_views) return true,
            .optional_storage => |opt| if (writable and opt.has_slice) return true,
            .many, .optional_many, .slice_string, .sentinel_slice => if (writable) return true,
            .slice => |slice| {
                if (writable) return true;
                switch (slice.elem) {
                    .slice => if (slice.writable) return true,
                    .record => |child| if (child.mayStoreDescriptor(slice.writable)) return true,
                    else => {},
                }
            },
            .record_pointer, .record_slice, .record_many => return true,
            .context, .optional_context => |mutable| if (mutable) return true,
            .tagged => |t| if (t.has_slice) return true,
            else => {},
        };
        return false;
    }

    pub fn hasInlineArray(r: *const Record) bool {
        for (r.fields) |field| switch (field.ty) {
            .array, .array_storage, .optional_records => return true,
            .record, .record_storage => |child| if (child.hasInlineArray()) return true,
            else => {},
        };
        return false;
    }

    // A receiver with a single table and no other borrow cannot supply
    // unrelated local bytes to that table. Count nested borrows conservatively.
    pub fn onlyTable(r: *const Record) bool {
        var found = false;
        for (r.fields) |field| switch (field.ty) {
            .slice => |slice| {
                if (found or !slice.elem.carriesBorrow()) return false;
                found = true;
            },
            .record, .record_storage => |child| if (child.hasBorrow(.any)) return false,
            .array => |a| if (a.elem == .address or (a.elem == .record and a.elem.record.hasBorrow(.any))) return false,
            .tagged => |t| if (t.has_slice) return false,
            .context, .optional_context, .slice_string, .record_slice, .record_many, .sentinel_slice => return false,
            else => {},
        };
        return found;
    }

    pub fn fieldIndex(r: *const Record, name: []const u8) !usize {
        for (r.fields, 0..) |f, i| if (std.mem.eql(u8, f.name, name)) return i;
        return error.MissingMember;
    }

    pub fn positionalFields(r: *const Record, fields: []aggregate.InitField, operands: []const Inst.Ref) !void {
        if (operands.len != r.fields.len) return error.ArrayLengthMismatch;
        for (fields, r.fields, operands) |*field, member, operand| field.* = .{ .name = member.name, .operand = operand, .result_location = .none };
    }

    pub fn initField(r: *const Record, fields: []const aggregate.InitField, index: usize) !Field {
        const name = fields[index].name;
        for (fields[0..index]) |prev| if (std.mem.eql(u8, name, prev.name)) return error.DuplicateName;
        return r.fields[try r.fieldIndex(name)];
    }

    // By-value and global views can materialize the same declaration twice.
    // Compare declaration indices only within a snapshot; replay uses same.
    pub fn sameType(a: *const Record, b: *const Record) bool {
        if (a == b) return true;
        if (a.reified) |r| return r.sameType(b.reified orelse return false);
        if (a.kind == .tuple) return a.same(b);
        if (a.inst != b.inst) return false;
        // Views of one declaration can leave defaults or slice elements
        // opaque. Compare the specialization, not those projection details.
        if (!std.mem.eql(u8, a.file, b.file) or !std.meta.eql(a.layout, b.layout)) return false;
        if (a.fileOwned() and b.fileOwned()) return true;
        // A captured type argument and its pointer layout can reach the
        // same declaration without both retaining its qualified name.
        if (a.capture_free and b.capture_free and a.factory == null and b.factory == null) return true;
        var x: *const Factory = a.factory orelse return false;
        var y: *const Factory = b.factory orelse return false;
        var mixed_views = false;
        // A nested factory can take its own arguments as well as capturing
        // the enclosing specialization. Equal layouts do not imply equal types.
        while (true) {
            if (x.owner != y.owner or !x.sameNominal(y) or x.args.len != y.args.len) return false;
            for (x.args, y.args) |left, right| {
                if (left.sameCapture(right)) continue;
                if (left == .record_type and right == .record_type) {
                    // A forwarded argument can itself specialize a factory
                    // with a declaration view instead of its resolved record.
                    const l = left.record_type.record;
                    const r = right.record_type.record;
                    if (l.factory == null or r.factory == null or l.factory.?.origin != .file or r.factory.?.origin != .file or !l.sameType(r)) return false;
                } else if (!left.declaresRecord(right) and !right.declaresRecord(left)) return false;
                mixed_views = true;
            }
            x = x.parent orelse break;
            y = y.parent orelse return false;
        }
        if (y.parent != null) return false;
        if (x.origin == .local) {
            if (mixed_views or !a.same(b)) return false;
            if (y.origin != .local or !std.mem.eql(u8, x.origin.local.prefix, y.origin.local.prefix)) return false;
            // The prefix identifies the enclosing specialization. Its runtime
            // parameters do not participate in the captured record type.
            if (x.origin.local.signature_slot == null) {
                var captured = false;
                for (x.args) |arg| switch (arg) {
                    .fixed => {},
                    .record_type, .type_arg, .inline_enum, .factory_type, .value_arg, .literal, .float_literal, .enum_arg, .captured_enum, .union_arg => captured = true,
                    else => return false,
                };
                if (!captured) return false;
            }
            return true;
        }
        if (y.origin != .file or x.origin.file != y.origin.file) return false;
        // A projected field can retain the source literal instead of the
        // member name. Only replay needs those to identify the declaration.
        return mixed_views or a.sameFields(b, .specialization);
    }

    // Scalar defaults replay their reads. Callback defaults also compare
    // names because replay would otherwise rebind the old target.
    pub fn same(a: *const Record, b: *const Record) bool {
        if (a == b) return true;
        if (!std.mem.eql(u8, a.file, b.file)) return false;
        if (!std.mem.eql(u8, a.literal, b.literal)) return false;
        if (!std.mem.eql(u8, a.name, b.name) or !std.meta.eql(a.layout, b.layout)) return false;
        return a.sameFields(b, .replay);
    }

    fn sameFields(a: *const Record, b: *const Record, mode: enum { specialization, replay }) bool {
        if (a.kind != b.kind or a.fields.len != b.fields.len) return false;
        if (!TupleField.same(a.tuple_schema orelse &.{}, b.tuple_schema orelse &.{})) return false;
        for (a.fields, b.fields) |x, y| {
            if (x.fixed != y.fixed or (x.default_body == null) != (y.default_body == null)) return false;
            if (x.empty_slice_default != y.empty_slice_default) return false;
            if (x.offset != y.offset or x.alignment != y.alignment or !std.mem.eql(u8, x.name, y.name)) return false;
            // Only a matched factory specialization identifies the pointee
            // when one view has computed the pointer layout alone.
            if (mode == .specialization and ((x.ty == .layout_only and y.ty == .record_pointer) or
                (y.ty == .layout_only and x.ty == .record_pointer))) continue;
            // A forwarded factory can resolve the same enum in two analysis
            // scopes. Compare its declaration without relaxing replay checks.
            if (mode == .specialization and x.ty == .slice and y.ty == .slice and
                x.ty.slice.elem == .enumeration and y.ty.slice.elem == .enumeration and
                x.ty.slice.elem.enumeration.sameType(y.ty.slice.elem.enumeration))
            {
                var normalized = y.ty;
                normalized.slice.elem = x.ty.slice.elem;
                if (!x.ty.same(normalized)) return false;
                continue;
            }
            // Comparing the pointees here would restart this record comparison.
            if (x.ty == .array and x.ty.array.elem == .optional_record_address and x.ty.array.elem.optional_record_address == a) {
                if (y.ty != .array or y.ty.array.elem != .optional_record_address or y.ty.array.elem.optional_record_address != b or x.ty.array.len != y.ty.array.len) return false;
            } else if (!x.ty.same(y.ty)) return false;
        }
        return true;
    }
};

pub const PackedRecord = struct {
    file: []const u8,
    inst: Inst.Index,
    int: Int,
    reified: ?*const StructFields.Reified = null,

    fn same(a: PackedRecord, b: PackedRecord) bool {
        if (a.reified) |r| return r.sameType(b.reified orelse return false);
        if (b.reified != null) return false;
        return a.int == b.int and a.inst == b.inst and std.mem.eql(u8, a.file, b.file);
    }
};

pub const Element = union(enum) {
    pub const byte: Element = .{ .scalar = .{ .integer = ir.Width.byte.integer() } };
    pub const UnionStorage = struct {
        inst: Inst.Index,
        storage: Layout.Union,
        tagged: ?*const Record.Tagged,
        // A safety tag has no language enum. Keep the defining file for
        // nominal checks and for resolving payloads in the callee.
        ordinary_file: ?[]const u8 = null,
        bare: bool = false,

        fn sameOrdinary(named: *const UnionStorage, described: *const UnionStorage) bool {
            const file = named.ordinary_file orelse return false;
            const t = described.tagged orelse return false;
            return described.ordinary_file == null and t.safety_only and t.factory == null and t.reified == null and
                named.bare == t.bare and named.inst == t.inst and std.mem.eql(u8, file, t.file) and
                std.meta.eql(named.storage, described.storage);
        }
    };

    scalar: Scalar,
    enumeration: *const Enum,
    packed_record: PackedElement,
    extended: Inst.Ref,
    wide_integer: WideInteger,
    wide_row: struct { elem: WideInteger, len: u32 },
    row: Row,
    vector_row: VectorRow,
    packed_row: struct { elem: PackedElement, len: u32 },
    enum_row: EnumRow,
    record_row: struct { record: *const Record, len: u32 },
    slice_row: struct { elem: Slice, len: u32 },
    vector: Vector,
    optional_vector: Vector,
    wide_optional: Payload,
    error_vector: *const ErrorVector,
    error_record: *const ErrorRecord,
    record: *const Record,
    optional_record: *const Record,
    record_address: *const Record,
    named_address: struct { identity: *const Inst.Data, writable: bool },
    optional_record_address: *const Record,
    const_indirect: *const ConstIndirect,
    optional_address: OptionalAddress,
    union_storage: *const UnionStorage,
    optional_tagged: *const UnionStorage,
    // For single-pointer parameters and results. The container instruction is
    // unique within a live file revision, even without a record layout.
    // anyopaque has no container identity.
    incomplete: ?*const Inst.Data,
    slice: Slice,
    address: Address,
    callback: *const Signature,
    type_value,
    comptime_record: StructFields.Declaration,
    prototype: *const Argument.FrozenPrototype,

    pub const ConstIndirect = struct { record: *const Record, depth: u8, writable: bool };
    pub const ErrorVector = struct { payload: Vector, storage: Layout.ErrorUnion, errors: ErrorSet };
    pub const ErrorRecord = struct {
        payload: *const Record,
        storage: Layout.ErrorUnion,
        errors: ErrorSet,

        pub fn create(arena: Allocator, payload: *const Record, errors: ErrorSet) !*const ErrorRecord {
            const info = try arena.create(ErrorRecord);
            info.* = .{ .payload = payload, .storage = try Layout.errorUnion(payload.layout, ErrorSet.layout), .errors = errors };
            return info;
        }
    };
    pub const OptionalAddress = struct {
        identity: *const Inst.Data,
        passing: pointer.Passing,
        slot: bool,

        pub fn single(a: OptionalAddress) Result.OptionalSingle {
            return .{ .child = .{ .incomplete = a.identity }, .passing = a.passing, .nested = false };
        }
    };

    pub const Address = struct {
        child: ?Scalar,
        // A container instruction identifies the leaf within this revision.
        // When both fields are null the leaf is anyopaque.
        identity: ?*const Inst.Data = null,
        passing: pointer.Passing,
        optional: bool,
        len: u32 = 0, // String length, array length or vector lane count.
        sequence: SequenceKind = .vector,
        sentinel: ?u64 = null,
        // Each inner single pointer contributes its own writable and optional
        // bits, nearest first. The terminal is 1 for T, 2 for ?T, 3 for a sequence.
        layers: u16 = 1,

        const SequenceKind = enum(u6) { vector, array, slice, mutable_slice };
        const Flags = packed struct(u8) { optional: bool, sequence: SequenceKind, has_sentinel: bool };

        pub fn fromVector(v: Vector, passing: pointer.Passing, optional: bool) !Address {
            const a: Address = .{ .child = try v.storageLane(), .passing = passing, .optional = optional, .layers = 3, .len = v.len };
            if (!std.meta.eql(a.pointee().vector, v)) return error.UnsupportedSignature;
            return a;
        }

        pub fn fromScalar(s: Scalar, passing: pointer.Passing, optional: bool) !Address {
            if (s == .integer or s == .float or s == .boolean) return .{ .child = s, .passing = passing, .optional = optional };
            if (s != .optional or s.optional != .integer) return error.UnsupportedSignature;
            _ = try optionalScalarElement(s.optional);
            return .{ .child = s.optional.scalar(), .passing = passing, .optional = optional, .layers = 2 };
        }

        pub fn wrap(inner: Address, passing: pointer.Passing, optional: bool) !Address {
            if (!inner.passing.isSingle() or inner.passing.isVolatile() or inner.passing.allowZero() or inner.layers > 0x3fff) return error.UnsupportedSignature;
            return .{
                .child = inner.child,
                .identity = inner.identity,
                .len = inner.len,
                .sequence = inner.sequence,
                .sentinel = inner.sentinel,
                .passing = passing,
                .optional = optional,
                .layers = (inner.layers << 2) | (@as(u16, @intFromBool(inner.optional)) << 1) | @intFromBool(inner.passing.writableSingle()),
            };
        }

        pub fn init(child: ?Int, passing: pointer.Passing) Address {
            return .{ .child = if (child) |int| .{ .integer = int } else null, .passing = passing, .optional = false };
        }

        pub fn pointee(a: Address) Element {
            if (a.layers == 3) return switch (a.sequence) {
                .vector => .{ .vector = (Vector.Numeric{ .len = a.len, .lane = a.child.? }).expand() },
                .array => .{ .row = .{ .leaf = .{ .elem = a.child.?, .len = a.len }, .rows = null, .sentinel = a.sentinel } },
                .slice, .mutable_slice => .{ .slice = .{ .child = .{ .integer = a.child.?.integer }, .writable = a.sequence == .mutable_slice, .optional = false } },
            };
            if (a.layers == 2) return .{ .scalar = .{ .optional = .{ .integer = a.child.?.integer } } };
            if (a.layers != 1) return .{ .address = .{
                .child = a.child,
                .identity = a.identity,
                .len = a.len,
                .sequence = a.sequence,
                .sentinel = a.sentinel,
                .passing = .forSingle(a.layers & 1 != 0, false),
                .optional = a.layers & 2 != 0,
                .layers = a.layers >> 2,
            } };
            return if (a.child) |scalar| .{ .scalar = scalar } else .{ .incomplete = a.identity };
        }

        pub fn decode(ptr: pointer.Type) !Address {
            if (!ptr.passing.isSingle() and !ptr.passing.isMany()) return error.UnsupportedSignature;
            const child = if (ptr.passing.isSingle() and ptr.elem == .anyopaque_type) null else try intType(ptr.elem);
            return .init(child, ptr.passing);
        }

        pub fn peer(a: Address, b: Address) !Address {
            if (a.optional or b.optional or a.layers != 1 or b.layers != 1 or a.passing.isArray() or b.passing.isArray()) return if (std.meta.eql(a, b)) a else error.TypeMismatch;
            if (a.identity != b.identity or !std.meta.eql(a.child, b.child)) return error.TypeMismatch;
            return .{ .child = a.child, .identity = a.identity, .passing = try a.passing.addressPeer(b.passing), .optional = false };
        }
    };

    pub const WideInteger = struct { ty: Int, layout: Layout };
    pub const VectorRow = struct { len: u32, vector: Vector };

    pub const Row = struct {
        leaf: FixedArray,
        rows: ?u32,
        planes: ?u32 = null,
        sentinel: ?u64 = null,

        pub fn validate(a: Row) !void {
            _ = try a.leaf.elem.layout().array(try a.storageCount());
        }

        fn storageCount(a: Row) !u32 {
            const stride = try std.math.add(u32, a.leaf.len, @intFromBool(a.sentinel != null));
            const rows = try std.math.mul(u32, stride, a.rows orelse 1);
            return std.math.mul(u32, rows, a.planes orelse 1);
        }

        pub fn count(a: Row) u32 {
            return a.storageCount() catch unreachable;
        }

        pub fn len(a: Row) u32 {
            return a.planes orelse a.rows orelse a.leaf.len;
        }

        pub fn element(a: Row) Element {
            if (a.planes != null) return .{ .row = .{ .leaf = a.leaf, .rows = a.rows } };
            return if (a.rows != null) .{ .row = .{ .leaf = a.leaf, .rows = null } } else .{ .scalar = a.leaf.elem };
        }
    };

    pub const EnumRow = struct {
        elem: *const Enum,
        len: u32,
        // The inner length of a row that holds rows itself.
        inner: ?u32 = null,

        pub fn init(elem: *const Enum, len: u64, inner: ?u32) !EnumRow {
            const row: EnumRow = .{ .elem = elem, .len = std.math.cast(u32, len) orelse return error.Overflow, .inner = inner };
            const rows = try (Scalar{ .integer = try elem.runtimeTag() }).layout().array(inner orelse 1);
            _ = try rows.array(row.len);
            return row;
        }

        pub fn count(r: EnumRow) u32 {
            return r.len * (r.inner orelse 1);
        }

        pub fn element(r: EnumRow) Element {
            const inner = r.inner orelse return .{ .enumeration = r.elem };
            return .{ .enum_row = .{ .elem = r.elem, .len = inner } };
        }
    };

    pub const Slice = struct {
        child: union(enum) { integer: Int, nested: Int, record: *const Record, packed_record: *const PackedElement, incomplete: *const Inst.Data, enumeration: *const Enum, union_storage: *const UnionStorage },
        writable: bool,
        alignment: ?std.mem.Alignment = null,
        sentinel: ?u64 = null,
        optional: bool,

        pub fn element(s: Slice) Element {
            return switch (s.child) {
                .integer => |int| .{ .scalar = .{ .integer = int } },
                .nested => |int| .{ .slice = .{ .child = .{ .integer = int }, .writable = false, .optional = false } },
                .record => |record| .{ .record = record },
                .packed_record => |r| .{ .packed_record = r.* },
                .incomplete => |id| .{ .incomplete = id },
                .enumeration => |e| .{ .enumeration = e },
                .union_storage => |u| .{ .union_storage = u },
            };
        }

        pub fn packedChild(elem: Element) !*const PackedElement {
            const shape: Signature.NestedArray = .{ .len = 0, .elem = elem };
            const saved = try shape.intern(elem.packed_record.decl.file.program.local_records);
            return &saved.elem.packed_record;
        }

        pub fn fromInfo(ptr: pointer.Info) !Slice {
            if (ptr.size != .slice or ptr.attrs.allow_zero) return error.UnsupportedSignature;
            return .{ .child = .{ .integer = ptr.child }, .writable = !ptr.attrs.is_const, .alignment = ptr.attrs.alignment, .sentinel = ptr.sentinel, .optional = false };
        }

        pub fn info(s: Slice) !pointer.Info {
            if (s.optional or s.child != .integer) return error.UnsupportedSignature;
            return .init(s.child.integer, .slice, .{
                .is_const = !s.writable,
                .is_volatile = false,
                .allow_zero = false,
                .alignment = s.alignment,
            }, s.sentinel);
        }

        pub fn sequenceType(s: Slice) Result.Slice {
            return .{ .elem = s.element(), .passing = .forSlice(!s.writable, s.sentinel != null), .alignment = s.alignment, .sentinel_bits = s.sentinel };
        }
    };

    pub fn fromPointerInfo(ptr: pointer.Info) !Element {
        if (ptr.size == .slice) return .{ .slice = try .fromInfo(ptr) };
        if (ptr.size != .many or ptr.attrs.alignment != null or (ptr.sentinel orelse 0) != 0) return error.UnsupportedSignature;
        return .{ .address = .init(ptr.child, ptr.passing()) };
    }

    pub fn sliceType(ptr: pointer.Type) !Element {
        if (!ptr.passing.isSlice() or ptr.passing.allowZero() or ptr.passing == .slice_string) return error.UnsupportedSignature;
        return .{ .slice = .{
            .child = .{ .integer = try intType(ptr.elem) },
            .writable = ptr.passing.isMutableSlice(),
            .sentinel = if (ptr.passing.terminated()) 0 else null,
            .optional = false,
        } };
    }

    pub fn sliceElement(p: *const Program, ptr: pointer.Type) !Element {
        if (ptr.passing == .slice) if (try pointer.decode(&p.zir, ptr.elem)) |inner| {
            if (inner.passing != .slice) return error.UnsupportedSignature;
            return .{ .slice = .{ .child = .{ .nested = try intType(inner.elem) }, .writable = false, .optional = false } };
        };
        return sliceType(ptr);
    }

    pub fn isOpaque(e: Element) bool {
        return e == .incomplete and (e.incomplete == null or e.incomplete.?.extended.opcode == .opaque_decl);
    }

    pub fn isExternStruct(e: Element) bool {
        if (e != .incomplete or e.incomplete == null or e.incomplete.?.extended.opcode != .struct_decl) return false;
        const small: Inst.StructDecl.Small = @bitCast(e.incomplete.?.extended.small);
        return small.layout == .@"extern";
    }

    // A record assignment can publish descriptors into the backing array
    // even when the slice descriptor itself belongs to a local receiver.
    fn carriesBorrow(e: Element) bool {
        if (e == .optional_record) return e.optional_record.publishesBorrow();
        return e == .slice or (e == .record and e.record.publishesBorrow());
    }

    pub fn same(a: Element, b: Element) bool {
        if (a == .const_indirect and b == .const_indirect) return a.const_indirect.depth == b.const_indirect.depth and a.const_indirect.writable == b.const_indirect.writable and a.const_indirect.record.same(b.const_indirect.record);
        if (a == .callback and b == .callback) return a.callback.eql(b.callback);
        if (a == .prototype and b == .prototype) return std.mem.eql(u8, a.prototype.symbol, b.prototype.symbol);
        // Each lowering can build its own view of one enum declaration.
        if (a == .enumeration and b == .enumeration) return a.enumeration.sameType(b.enumeration);
        if (a == .enum_row and b == .enum_row) return a.enum_row.len == b.enum_row.len and a.enum_row.inner == b.enum_row.inner and a.enum_row.elem.sameType(b.enum_row.elem);
        if (a == .record and b == .record) return a.record.same(b.record);
        if (a == .packed_record and b == .packed_record) {
            const x = a.packed_record;
            const y = b.packed_record;
            if (!std.meta.eql(x.decl, y.decl) or !std.meta.eql(x.layout, y.layout) or !std.meta.eql(x.alias, y.alias)) return false;
            const owner = x.factory orelse return y.factory == null;
            return owner.sameType(y.factory orelse return false, &x.decl.file.program) catch false;
        }
        if (a == .error_record and b == .error_record) {
            const x = a.error_record;
            const y = b.error_record;
            return x.payload.same(y.payload) and x.errors.members.len == y.errors.members.len and x.errors.missing(y.errors) == null;
        }
        if (a == .optional_record and b == .optional_record) return a.optional_record.sameType(b.optional_record);
        if (a == .optional_tagged and b == .optional_tagged) return (Element{ .union_storage = a.optional_tagged }).same(.{ .union_storage = b.optional_tagged });
        if (a == .optional_record_address and b == .optional_record_address) return a.optional_record_address.sameType(b.optional_record_address);
        if (a == .error_vector and b == .error_vector) {
            const x = a.error_vector;
            const y = b.error_vector;
            return std.meta.eql(x.payload, y.payload) and x.errors.members.len == y.errors.members.len and x.errors.missing(y.errors) == null;
        }
        if (a == .record_row and b == .record_row) return a.record_row.len == b.record_row.len and a.record_row.record.sameType(b.record_row.record);
        if (a == .union_storage and b == .union_storage) {
            // A record field describes the safety tag. A slice names only the declaration.
            if (a.union_storage.sameOrdinary(b.union_storage) or b.union_storage.sameOrdinary(a.union_storage)) return true;
            if (a.union_storage.ordinary_file) |file| {
                const other = b.union_storage.ordinary_file orelse return false;
                return a.union_storage.bare == b.union_storage.bare and a.union_storage.inst == b.union_storage.inst and std.mem.eql(u8, file, other) and std.meta.eql(a.union_storage.storage, b.union_storage.storage);
            }
            const x = a.union_storage.tagged orelse return false;
            const y = b.union_storage.tagged orelse return false;
            // A captured element can have a qualified name in the slice and
            // a short name in the pointee. The declaration identifies both.
            return x.sameType(y) and x.sameStorage(y);
        }
        // Each parameter list can intern its own copy of a slice's payload type.
        if (a == .slice and b == .slice and std.meta.activeTag(a.slice.child) == std.meta.activeTag(b.slice.child)) {
            var x = a.slice;
            x.child = b.slice.child;
            return std.meta.eql(x, b.slice) and a.slice.element().same(b.slice.element());
        }
        return std.meta.eql(a, b);
    }

    pub const PackedElement = struct {
        decl: StructFields.Declaration,
        layout: Layout,
        factory: ?*const Factory = null,
        // A frozen array outlives the evaluator's factory scope. Rebind it
        // from the declaring file rather than retaining scratch pointers.
        alias: ?struct { file: *const Files.File, index: usize } = null,
    };

    pub fn rowInfo(e: Element) ?struct { elem: Element, len: u32, sentinel: ?u64 = null } {
        return switch (e) {
            .row => |r| .{ .elem = r.element(), .len = r.len(), .sentinel = r.sentinel },
            .wide_row => |r| .{ .elem = .{ .wide_integer = r.elem }, .len = r.len },
            .vector_row => |r| .{ .elem = .{ .vector = r.vector }, .len = r.len },
            .packed_row => |r| .{ .elem = .{ .packed_record = r.elem }, .len = r.len },
            .enum_row => |r| .{ .elem = r.element(), .len = r.len },
            .record_row => |r| .{ .elem = .{ .record = r.record }, .len = r.len },
            .slice_row => |r| .{ .elem = .{ .slice = r.elem }, .len = r.len },
            else => null,
        };
    }

    pub fn layout(e: Element) Layout {
        assert(e != .incomplete);
        if (e == .packed_record) return e.packed_record.layout;
        if (e == .enumeration) return (Scalar{ .integer = e.enumeration.tag }).layout();
        if (e == .union_storage) return e.union_storage.storage.layout;
        if (e == .row) return e.row.leaf.elem.layout().array(e.row.count()) catch unreachable;
        if (e == .enum_row) return (Scalar{ .integer = e.enum_row.elem.tag }).layout().array(e.enum_row.count()) catch unreachable;
        if (e == .record_row) return e.record_row.record.layout.array(e.record_row.len) catch unreachable;
        if (e == .slice_row) return e.rowInfo().?.elem.layout().array(e.slice_row.len) catch unreachable;
        if (e == .packed_row) return e.packed_row.elem.layout.array(e.packed_row.len) catch unreachable;
        if (e == .vector_row) return (e.vector_row.vector.layout() catch unreachable).array(e.vector_row.len) catch unreachable;
        if (e == .extended) return .{ .size = 16, .alignment = 16 };
        if (e == .wide_integer) return e.wide_integer.layout;
        if (e == .wide_row) return e.wide_row.elem.layout.array(e.wide_row.len) catch unreachable;
        if (e == .vector) return e.vector.layout() catch unreachable;
        if (e == .error_vector) return e.error_vector.storage.layout;
        if (e == .error_record) return e.error_record.storage.layout;
        if (e == .optional_record) return e.optional_record.layout.withPresence(true) catch unreachable;
        if (e == .optional_tagged) return e.optional_tagged.storage.layout.withPresence(true) catch unreachable;
        if (e == .wide_optional) return e.wide_optional.optionalLayout() catch unreachable;
        if (e == .optional_vector) {
            const payload = e.optional_vector.layout() catch unreachable;
            return .{ .size = payload.size + payload.alignment, .alignment = payload.alignment };
        }
        if (e == .slice) return .{ .size = 16, .alignment = 8 };
        if (e == .type_value or e == .comptime_record or e == .callback or e == .prototype or e == .address or e == .record_address or e == .named_address or e == .optional_record_address or e == .const_indirect or e == .optional_address) return .{ .size = 8, .alignment = 8 };
        return if (e == .record) e.record.layout else e.scalar.layout();
    }
};

pub fn comptimeBody(p: *const Program, ref: Inst.Ref) ?[]const Inst.Index {
    if (ref.toIndex()) |i| if (p.tag(i) == .block_comptime) {
        const block = p.zir.extraData(Inst.BlockComptime, p.data(i).pl_node.payload_index);
        return p.zir.bodySlice(block.end, block.data.body_len);
    };
    return null;
}

pub fn typeOperand(p: *const Program, ref: Inst.Ref) !Inst.Ref {
    if (p.comptimeBody(ref)) |body| return p.result(body);
    return ref;
}

// AstGen isolates local lengths in a comptime block. A file declaration
// already runs at comptime, so its type or initializer contains the calls.
pub fn lengthCall(p: *const Program, operand: Inst.Ref, root: Inst.Index, decl: ?*const Decl) ?Inst.Index {
    const body = p.comptimeBody(operand) orelse blk: {
        const owner = decl orelse return null;
        const ty = owner.type_body orelse &.{};
        if (std.mem.findScalar(Inst.Index, ty, root) != null) break :blk ty;
        break :blk owner.value_body orelse return null;
    };
    return p.lengthCallIn(body, root);
}

pub fn lengthCallIn(p: *const Program, body: []const Inst.Index, root: Inst.Index) ?Inst.Index {
    var call: ?Inst.Index = null;
    for (body) |step| {
        if (error_flow.isCall(p.tag(step))) call = step;
        // A catch keeps the call inside the block that tests its status.
        if (step == root and p.tag(step) == .block) {
            for (p.blockBody(step)) |inner| if (error_flow.isCall(p.tag(inner))) return inner;
        }
        if (step == root) return call;
    }
    return null;
}

// A file-level block can bind fixed array types before yielding its struct.
// Only accept literal dimensions: replay compares the named record's fields,
// and no dependency on another declaration may be hidden in the prefix.
fn blockRecord(p: *const Program, block: Inst.Index) ?Inst.Index {
    const body = p.blockBody(block);
    if (body.len < 2) return null;
    const last = body[body.len - 1];
    const owner = body[body.len - 2];
    if ((p.breakTarget(last) catch return null) != block or p.data(last).@"break".operand != owner.toRef()) return null;
    if (namespace.structIndex(&p.zir, owner.toRef()) == null) return null;
    for (body[0 .. body.len - 2]) |step| switch (p.tag(step)) {
        .int => {},
        .array_type => {
            const bin = p.storeOperands(step);
            _ = p.integer(bin.lhs) catch return null;
            if (bin.rhs.toIndex() != null) return null;
        },
        .validate_const => if (p.tag(p.data(step).un_node.operand.toIndex() orelse return null) != .array_type) return null,
        else => return null,
    };
    return owner;
}

pub fn argumentRecord(p: *const Program, name: []const u8) !?*const Record {
    if (p.records.get(name)) |record| return record;
    const decl = p.decls.get(name) orelse return null;
    if (decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null) return null;
    const body = decl.value_body orelse return null;
    if (body.len != 2 or try p.result(body) != body[0].toRef()) return null;
    const value = if (p.tag(body[0]) == .block)
        p.blockRecord(body[0]) orelse return null
    else if (p.tag(body[0]) == .extended) switch (p.data(body[0]).extended.opcode) {
        .this => Inst.Index.main_struct_inst,
        .struct_decl => body[0],
        else => return null,
    } else return null;
    if (p.tag(body[0]) == .extended and p.zir.getStructDecl(value).field_names.len != 0) return null;
    try p.checkDecl(decl);
    // Replay's lookup key belongs to the previous snapshot.
    return p.namedRecord(if (value == .main_struct_inst) "" else p.zir.nullTerminatedString(decl.name), value);
}

pub fn recordType(p: *const Program, i: Inst.Index) !?*const Record {
    if (p.tag(i) != .extended) return p.argumentRecord(try p.declName(i.toRef()));
    if (p.data(i).extended.opcode != .struct_decl) return null;
    if (p.local_records.types.get(i)) |record| return record;
    // An imported alias can reach the container before its declaring name.
    // Cache it under that name so replay never treats it as a caller local.
    if (i != .main_struct_inst and p.zir.getStructDecl(i).name_strategy == .parent) {
        for (p.decls.keys(), p.decls.values()) |name, decl| {
            const body = decl.value_body orelse continue;
            if (body.len == 2 and body[0] == i) return p.namedRecord(name, i);
        }
    }
    return p.namedRecord("", i);
}

pub fn element(p: *const Program, ref: Inst.Ref) !Element {
    const ty = try p.typeOperand(ref);
    if (ty.toIndex()) |i| if (p.isTupleDecl(i)) return .{ .record = try p.tupleLayout(i, null, .root, 0) };
    if (ty.toIndex()) |i| if (p.tag(i) == .decl_val) {
        if (try p.tupleParameter(ty, null)) |record| return .{ .record = record };
    };
    return p.plainElement(ty);
}

fn plainElement(p: *const Program, ty: Inst.Ref) !Element {
    if (ty == .u0_type) return .{ .scalar = .{ .integer = zero_bit } };
    if (ty == .void_type) return .{ .scalar = .void_value };
    const i = ty.toIndex() orelse {
        if (p.typeValue(ty).wordPair()) |int| return .{ .scalar = .{ .integer = int } };
        return .{ .scalar = try Scalar.fromElementRef(ty) };
    };
    if (p.tag(i) == .int_type) return error.UnsupportedSignature;
    return .{ .record = try p.recordType(i) orelse return error.UnsupportedSignature };
}

pub const Array = struct {
    elem: Element,
    alignment: ?std.mem.Alignment = null,
    // Explicit row initializers resolve their type in the array's namespace.
    owner: ?Inst.Index = null,
    /// Evaluated bytes include any sentinel. Undefined static arrays need
    /// only an extent, never one synthetic operand per element.
    storage: union(enum) {
        operands: []const Inst.Ref,
        evaluated: []const u8,
        snapshot: []const ?u8,
        frozen: struct { count: u32, table: *const constant_data.Table },
        uninitialized: u32,
    },
    /// Coerced storage bits. The terminator isn't an initializer operand.
    sentinel: ?u64,

    pub fn literal(elem: Element, operands: []const Inst.Ref, sentinel: ?u64) Array {
        return .{ .elem = elem, .storage = .{ .operands = operands }, .sentinel = sentinel };
    }

    pub fn storageCount(length: u64, sentinel: ?u64) !u64 {
        return std.math.add(u64, length, @intFromBool(sentinel != null));
    }

    pub fn len(a: Array) usize {
        return switch (a.storage) {
            .operands => |operands| operands.len,
            .snapshot => |bytes| @divExact(bytes.len, a.elem.layout().size),
            .frozen => |f| f.count,
            .evaluated => |bytes| @divExact(bytes.len, a.elem.layout().size) - @intFromBool(a.sentinel != null),
            .uninitialized => |count| count,
        };
    }

    pub fn layout(a: Array) !Layout {
        return a.elem.layout().array(try storageCount(a.len(), a.sentinel));
    }
};

pub const Global = struct {
    ty: Element,
    // ty describes the value, optional payload or pointer's pointee.
    storage: union(enum) {
        direct,
        optional_integer,
        optional_record,
        optional_records: Layout,
        error_union: Layout.ErrorUnion,
        pointer: struct { passing: pointer.Passing, optional: bool = false, alignment: ?std.mem.Alignment = null },
        tag: Enum.Key,
    },
    operand: Inst.Ref,
    owner: ?Inst.Index,
    alignment: ?std.mem.Alignment,
    read_only: bool,
    // Resolved in the enum's namespace, in declaration order among tag fields.
    tags: []const u64,
    // Snapshot-owned when a field was evaluated outside the initializer's ZIR.
    evaluated: ?[]const aggregate.InitField = null,
    // A copied literal retains its own call sites and source baseline.
    initializer: ?Initializer = null,
    // A relocation changes the data image, not the pointer's load shape.
    element_address: ?*const ElementAddress = null,

    pub const ElementAddress = struct { symbol: []const u8, writable: bool, array: Array, offset: u32 };
    pub const Initializer = union(enum) { file: usize, member: Inst.Index };

    pub fn scalar(g: Global) !Scalar {
        return if (g.storage == .direct and g.ty == .scalar) g.ty.scalar else error.TypeMismatch;
    }
};

fn storageRecord(p: *const Program, child: Inst.Ref, owner: ?Inst.Index) !*const Record {
    const record = if (names.isThis(&p.zir, child)) try p.recordType(owner orelse .main_struct_inst) else named: {
        const name = try p.declName(child);
        if (owner) |scope| if (try names.findMember(&p.zir, .checked, p.zir.typeDecls(scope), name)) |member|
            break :named try p.recordType(try p.recordDecl(p.zir.getDeclaration(member)));
        break :named try p.argumentRecord(name);
    };
    const ty = record orelse return error.UnsupportedSignature;
    if (ty.hasBorrow(.any)) return error.UnsupportedSignature;
    return ty;
}

pub fn undefinedStorage(p: *const Program, decl: Decl, declared: Inst.Ref, owner: ?Inst.Index) !Global {
    const body = decl.type_body.?;
    const ptr = try pointer.decode(&p.zir, declared);
    const child = if (ptr) |info| info.elem else declared;
    // Only the type name and its pointer constructor may precede the break.
    for (body[0 .. body.len - 1]) |i| {
        if (i.toRef() != child and i.toRef() != declared) return error.UnsupportedDeclaration;
    }
    const elem: Element = if (child.toIndex() == null)
        .{ .scalar = .{ .integer = try intType(child) } }
    else
        .{ .record = try p.storageRecord(child, owner) };
    if (ptr) |info| if (!info.passing.isSingle() and elem != .scalar) return error.UnsupportedSignature;
    return .{ .ty = elem, .storage = if (ptr) |info| .{ .pointer = .{ .passing = info.passing } } else .direct, .operand = .undef, .owner = owner, .alignment = try p.declAlignment(decl), .read_only = false, .tags = &.{} };
}

pub fn directAddressBody(p: *const Program, body: []const Inst.Index, ref: Inst.Ref) bool {
    const i = ref.toIndex() orelse return false;
    if (body.len != 2 and !(body.len == 3 and p.tag(body[0]) == .validate_ref_ty)) return false;
    return i == body[body.len - 2] and p.tag(i) == .decl_ref;
}

pub const SingleField = struct {
    child: Scalar,
    passing: pointer.Passing,
    alignment: ?std.mem.Alignment = null,

    pub fn result(field: SingleField) Result.Single {
        var ty = Result.Single.scalar(field.child, field.passing);
        ty.alignment = field.alignment;
        return ty;
    }
};

pub fn alignedIntegerPointer(p: *const Program, body: []const Inst.Index) !?SingleField {
    if (body.len < 2 or body.len > 4) return null;
    const ref = try p.result(body);
    const i = ref.toIndex() orelse return null;
    if (p.tag(i) != .ptr_type or p.data(i).ptr_type.size != .one or !p.data(i).ptr_type.flags.has_align) return null;
    const child = p.zir.extraData(Inst.PtrType, p.data(i).ptr_type.payload_index).data.elem_type;
    const integer_ty = intType(child) catch return null;
    const ptr = try p.alignedPointer(body, ref, null) orelse return null;
    return .{ .child = .{ .integer = integer_ty }, .passing = ptr.ty.passing(), .alignment = ptr.alignment };
}

pub const StaticPointer = struct {
    pub const Access = struct { writable: bool, optional: bool };
    access: Access,
    child: ?Element,
    deferred_record: ?Inst.Index = null,
    address: Inst.Ref,
};

pub fn staticPointer(p: *const Program, decl: Decl) !?StaticPointer {
    if (decl.kind != .@"const" or decl.linkage != .normal) return null;
    const body = decl.value_body orelse return null;
    const address = try p.result(body);
    if (address.toIndex()) |i| {
        if (p.tag(i) != .decl_ref and p.tag(i) != .field_ptr) return null;
        for (body[0 .. body.len - 1]) |inst| switch (p.tag(inst)) {
            .validate_ref_ty, .decl_ref, .field_ptr => {},
            else => return null,
        };
    } else if (address != .null_value or body.len != 1) return null;
    const annotation = decl.type_body orelse return if (address == .null_value) null else .{
        .access = .{ .writable = true, .optional = false },
        .child = null,
        .address = address,
    };
    const ty = (try p.result(annotation)).toIndex() orelse return null;
    const optional = p.tag(ty) == .optional_type;
    const named = !optional and annotation.len == 3 and p.tag(annotation[0]) == .decl_val;
    if (!named and annotation.len != @as(usize, 2) + @intFromBool(optional)) return null;
    const child = if (optional) p.data(ty).un_node.operand else ty.toRef();
    if (child != annotation[@intFromBool(named)].toRef()) return null;
    const ptr = try pointer.decode(&p.zir, child) orelse return null;
    if (ptr.passing != .writable and ptr.passing != .read_only) return null;
    const elem: Element = if (named) blk: {
        if (ptr.elem != annotation[0].toRef()) return null;
        const name = try p.declName(ptr.elem);
        if (try p.argumentRecord(name)) |record| break :blk .{ .record = record };
        // A field can require imports. Check the nominal type against the
        // storage once Sema has resolved its layout in the declaring file.
        if (address == .null_value) return null;
        const decl_ty = p.decls.get(name) orelse return null;
        const owner = if (try p.thisAliasDecl(decl_ty)) Inst.Index.main_struct_inst else namespace.container(&p.zir, decl_ty) orelse return null;
        if (p.data(owner).extended.opcode != .struct_decl) return null;
        return .{
            .access = .{ .writable = ptr.passing == .writable, .optional = false },
            .child = null,
            .deferred_record = owner,
            .address = address,
        };
    } else .{ .scalar = .{ .integer = intType(ptr.elem) catch return null } };
    return .{ .access = .{ .writable = ptr.passing == .writable, .optional = optional }, .child = elem, .address = address };
}

// A file's tuple flag depends on the container kind, not its fields or
// declarations. In particular, asking for it cannot force this export again.
fn globalBool(p: *const Program, body: []const Inst.Index, operand: Inst.Ref) !bool {
    if (body.len == 0) return switch (operand) {
        .bool_true => true,
        .bool_false => false,
        else => error.TypeMismatch,
    };
    if (body.len != 5 or operand != body[4].toRef()) return error.UnsupportedExpression;
    const ty = generic.typeInfoMember(p.zir, body[4], "struct", "is_tuple") orelse return error.UnsupportedExpression;
    if (ty != body[0].toRef()) return error.UnsupportedExpression;
    if (names.isThis(&p.zir, ty)) return false;
    if (try p.tupleParameter(ty, null) != null) return true;
    return error.UnsupportedExpression;
}

fn scalarGlobal(p: *const Program, decl: Decl, body: []const Inst.Index, declared: Inst.Ref, operand: Inst.Ref) !Global {
    for (body) |i| switch (p.tag(i)) {
        .int, .negate, .int_type => {},
        else => return error.UnsupportedExpression,
    };
    return .{
        .ty = .{ .scalar = if (p.countType(declared)) |int| .{ .integer = int } else try Scalar.fromRef(declared) },
        .storage = .direct,
        .operand = operand,
        .owner = null,
        .alignment = try p.declAlignment(decl),
        .read_only = decl.kind == .@"const",
        .tags = &.{},
    };
}

fn checkGlobalBreak(p: *const Program, body: []const Inst.Index, target: Inst.Index) !void {
    if (body.len == 0) return error.UnsupportedExpression;
    const actual = p.breakTarget(body[body.len - 1]) catch return error.UnsupportedExpression;
    if (actual != target) return error.UnsupportedExpression;
}

// Only defer a call or conditional that the writer will visit through
// the returned literal. An unused binding must not hide an effect.
fn globalInitField(p: *const Program, record: *const Record, value: Inst.Ref, target: Inst.Ref) !?*const Record.Field {
    const i = value.toIndex() orelse return null;
    if (p.tag(i) != .struct_init) return null;
    const literal = p.zir.extraData(Inst.StructInit, p.data(i).pl_node.payload_index);
    var cursor = literal.end;
    for (0..literal.data.fields_len) |_| {
        const item = p.zir.extraData(Inst.StructInit.Item, cursor);
        cursor = item.end;
        const operand = item.data.init;
        if (operand != target and p.tag(operand.toIndex() orelse continue) != .struct_init) continue;
        const info = p.zir.extraData(Inst.FieldType, p.data(item.data.field_type).pl_node.payload_index).data;
        const field = &record.fields[try record.fieldIndex(p.zir.nullTerminatedString(info.name_start))];
        if (operand == target) return field;
        if (field.ty == .record) {
            if (try p.globalInitField(field.ty.record, operand, target)) |found| return found;
        }
    }
    return null;
}

// AstGen refers directly to a const's initializer at each use. Check the
// entire executed body first, including instructions no field refers to.
pub fn globalInit(p: *const Program, body: []const Inst.Index, resolver: anytype, record: *const Record) !struct { operand: Inst.Ref, evaluated: ?[]aggregate.InitField } {
    const result_ref = try p.result(body);
    const block = if (body.len == 2 and body[0].toRef() == result_ref and p.tag(body[0]) == .block) body[0] else null;
    var init = if (block) |i| p.blockBody(i) else body;
    var selected: ?Inst.Ref = null;
    if (block) |i| {
        if (@TypeOf(resolver) != @TypeOf(null) and init.len != 0 and p.tag(init[init.len - 1]) == .condbr) {
            const arm = try resolver.globalConditional(i);
            if (arm.operand == .undef) return .{ .operand = .undef, .evaluated = null };
            selected = arm.operand;
            init = arm.body;
        }
        try p.checkGlobalBreak(init, i);
    }
    const value = selected orelse try p.result(init);
    var evaluated: ?[]aggregate.InitField = null;
    for (init[0 .. init.len - 1], 0..) |i, n| switch (p.tag(i)) {
        .decl_literal_no_coerce, .dbg_stmt => {},
        .call, .field_call => |kind| {
            // The writer evaluates only calls consumed by a field. Never
            // drop a statement or a call hidden in an unused binding.
            if (p.callStatement(i)) return error.UnsupportedExpression;
            if (kind == .field_call and block != null and @TypeOf(resolver) != @TypeOf(null)) {
                const call = p.zir.extraData(Inst.FieldCall, p.data(i).pl_node.payload_index).data;
                if (p.tag(call.obj_ptr.toIndex() orelse return error.UnsupportedExpression) == .ref) {
                    if (evaluated == null) evaluated = try resolver.globalFields(record, value);
                    for (evaluated.?) |*item| {
                        if (item.operand != i.toRef()) continue;
                        item.operand = if (try resolver.globalPredicate(i)) .bool_true else .bool_false;
                        break;
                    } else return error.UnsupportedExpression;
                    continue;
                }
            }
            if (value != i.toRef()) {
                const field = try p.globalInitField(record, value, i.toRef()) orelse return error.UnsupportedExpression;
                if (field.ty == .scalar) continue;
                if (field.ty == .record and kind == .field_call and p.zir.extraData(Inst.FieldCall, p.data(i).pl_node.payload_index).data.flags.args_len == 0) continue;
                if (field.ty != .record and kind == .call) {
                    _ = names.inferredCall(&p.zir, i) catch return error.UnsupportedExpression;
                    continue;
                }
            }
            if (kind == .call) {
                // Both top-level and nested record constructors can go through comptime.
                const call = p.zir.extraData(Inst.Call, p.data(i).pl_node.payload_index).data;
                if (p.tag(call.callee.toIndex() orelse return error.UnsupportedExpression) != .decl_literal_no_coerce) return error.UnsupportedExpression;
            } else _ = names.setCall(&p.zir, i) catch return error.UnsupportedExpression;
        },
        .splat_op_result_ty => {},
        .splat => {
            const field = try p.globalInitField(record, value, i.toRef()) orelse return error.UnsupportedExpression;
            if (field.ty != .array_storage and field.ty != .array) return error.UnsupportedExpression;
        },
        // A field writer reaches every element of its own array.
        .validate_array_init_result_ty, .array_init, .array_init_elem_type => {},
        .str, .enum_literal, .decl_literal, .field_ptr, .field_ptr_load, .error_value, .elem_type, .struct_init_ref, .struct_init_empty_ref_result => {},
        .decl_ref, .validate_ref_ty, .decl_val, .int, .int_big, .negate, .validate_struct_init_result_ty, .validate_struct_init_ty, .struct_init_field_type, .struct_init, .struct_init_empty_result, .struct_init_empty => {},
        .validate_const, .save_err_ret_index => if (block == null) return error.UnsupportedExpression,
        .coerce_ptr_elem_ty => {},
        .ref => {
            if (try p.globalInitField(record, value, i.toRef())) |field| if (field.ty == .record_pointer) continue;
            // AstGen takes a const's address at its binding, before the
            // method call. It is not a relocatable global address.
            if (block == null or p.tag(init[n + 1]) != .validate_const or p.data(init[n + 1]).un_node.operand != p.data(i).un_tok.operand) return error.UnsupportedExpression;
            for (init[n + 1 ..]) |use| {
                if (p.tag(use) == .field_call and p.zir.extraData(Inst.FieldCall, p.data(use).pl_node.payload_index).data.obj_ptr == i.toRef()) break;
            } else return error.UnsupportedExpression;
        },
        .block => {
            if (block == null) {
                // The writer selects field operands in the default's declaring scope.
                _ = try p.globalInitField(record, value, i.toRef()) orelse return error.UnsupportedExpression;
            } else _ = try p.globalOperand(i.toRef());
        },
        .as_node => {
            // scalarResult already stripped the selected arm's declaration coercion.
            if (selected != null and i.toRef() == try p.result(init) and value != i.toRef()) continue;
            if (p.splatOperand(i.toRef()) != i.toRef()) continue;
            if (block == null) return error.UnsupportedExpression;
            _ = try p.globalOperand(i.toRef());
        },
        .extended => if (!names.isThis(&p.zir, i.toRef())) {
            if (record.factory == null or generic.captureSlot(p.zir, i) == null) return error.UnsupportedExpression;
            const field = try p.globalInitField(record, value, i.toRef()) orelse return error.UnsupportedExpression;
            if (field.ty != .scalar) return error.UnsupportedExpression;
        },
        else => return error.UnsupportedExpression,
    };
    return .{ .operand = value, .evaluated = evaluated };
}

fn receiverType(p: *const Program, owner: Inst.Index, body: []const Inst.Index) !void {
    if (body.len != 2 or p.tag(body[0]) != .decl_val or try p.result(body) != body[0].toRef()) return error.TypeMismatch;
    const name = try p.declName(body[0].toRef());
    if (try names.findMember(&p.zir, .checked, p.zir.typeDecls(owner), name) != null) return error.UnsupportedSignature;
    if (try p.recordDecl(p.decls.get(name) orelse return error.TypeMismatch) != owner) return error.TypeMismatch;
}

fn sliceLength(p: *const Program, field: aggregate.Field, operand: Inst.Index) !usize {
    if (field.default_body != null or field.align_body != null) return error.UnsupportedSignature;
    for (field.type_body) |i| switch (p.tag(i)) {
        .ptr_type, .optional_type, .as_node, .break_inline => {},
        else => return error.UnsupportedSignature,
    };
    const slice = try pointer.decode(&p.zir, field.ty) orelse return error.TypeMismatch;
    if (slice.passing != .slice and slice.passing != .slice_z) return error.TypeMismatch;
    if (slice.elem.toIndex()) |el| {
        if (p.tag(el) != .optional_type) return error.UnsupportedSignature;
        const child = try pointer.decode(&p.zir, p.data(el).un_node.operand) orelse return error.UnsupportedSignature;
        _ = try intType(child.elem);
    } else _ = try intType(slice.elem);
    return switch (p.tag(operand)) {
        .struct_init_empty_ref_result => 0,
        .str => if (slice.elem == .u8_type) p.data(operand).str.get(p.zir).len else return error.TypeMismatch,
        else => error.UnsupportedExpression,
    };
}

// Check the whole constant before projecting a length, without inventing
// a pointer for the backing array (even an empty sentinel slice has one).
pub fn slicePredicate(p: *const Program, arena: Allocator, owner: Inst.Index, value: Decl, method: Decl) !bool {
    try p.receiverType(owner, value.type_body orelse return error.TypeMismatch);
    const n = p.zir.getStructDecl(owner).field_names.len;
    const fields = try aggregate.fields(&p.zir, owner, try arena.alloc(aggregate.Field, n));
    const body = value.value_body orelse return error.UnsupportedDeclaration;
    for (body) |i| switch (p.tag(i)) {
        .validate_struct_init_result_ty, .struct_init_field_type, .validate_ref_ty, .struct_init_empty_ref_result, .str, .struct_init, .break_inline => {},
        else => return error.UnsupportedExpression,
    };
    const init = try aggregate.structInit(&p.zir, (try p.result(body)).toIndex() orelse return error.TypeMismatch, try arena.alloc(aggregate.InitField, n));
    if (init.fields.len != n) return error.MissingMember;
    var lengths: std.StringHashMapUnmanaged(usize) = .empty;
    for (fields) |field| {
        const entry = try lengths.getOrPut(arena, field.name);
        if (entry.found_existing) return error.DuplicateName;
        for (init.fields) |item| {
            if (!std.mem.eql(u8, item.name, field.name)) continue;
            entry.value_ptr.* = try p.sliceLength(field, item.operand.toIndex() orelse return error.TypeMismatch);
            break;
        } else return error.MissingMember;
    }

    const decl = method.value_body orelse return error.UnsupportedDeclaration;
    if (decl.len != 3 or p.tag(decl[0]) != .param or p.tag(decl[1]) != .func or try p.result(decl) != decl[1].toRef()) return error.UnsupportedSignature;
    const param = p.zir.extraData(Inst.Param, p.data(decl[0]).pl_tok.payload_index);
    try p.receiverType(owner, p.zir.bodySlice(param.end, param.data.type.body_len));
    const info = p.zir.getFnInfo(decl[1]);
    if (info.ret_ty_ref != .bool_type or info.inferred_error_set) return error.TypeMismatch;
    var receiver: Inst.Ref = .none;
    var projection: Inst.Ref = .none;
    var length: Inst.Ref = .none;
    var len: i128 = undefined;
    var result_ref: Inst.Ref = .none;
    var answer: bool = undefined;
    for (info.body) |step| switch (p.tag(step)) {
        .dbg_stmt, .restore_err_ret_index_unconditional, .int => {},
        .ref => {
            if (p.data(step).un_tok.operand != decl[0].toRef()) return error.UnsupportedExpression;
            receiver = step.toRef();
        },
        .field_ptr => {
            const field = p.zir.extraData(Inst.Field, p.data(step).pl_node.payload_index).data;
            if (field.lhs != receiver or projection != .none) return error.UnsupportedExpression;
            len = lengths.get(p.zir.nullTerminatedString(field.field_name_start)) orelse return error.MissingMember;
            projection = step.toRef();
        },
        .field_ptr_load => {
            const field = p.zir.extraData(Inst.Field, p.data(step).pl_node.payload_index).data;
            if (field.lhs != projection or !std.mem.eql(u8, p.zir.nullTerminatedString(field.field_name_start), "len")) return error.UnsupportedExpression;
            length = step.toRef();
        },
        .ret_node => return if (result_ref != .none and p.data(step).un_node.operand == result_ref) answer else error.UnsupportedExpression,
        else => |operation| {
            const op = comparisonOp(operation) orelse return error.UnsupportedExpression;
            const bin = p.zir.extraData(Inst.Bin, p.data(step).pl_node.payload_index).data;
            if (bin.lhs != length and bin.rhs != length) return error.UnsupportedExpression;
            const lhs = if (bin.lhs == length) len else try p.integer(bin.lhs);
            const rhs = if (bin.rhs == length) len else try p.integer(bin.rhs);
            answer = std.math.compare(lhs, op, rhs);
            result_ref = step.toRef();
        },
    };
    return error.UnsupportedExpression;
}

pub fn literalSplat(p: *const Program, body: []const Inst.Index, value: Inst.Ref) ?Inst.Ref {
    if (body.len != 4 or p.tag(body[0]) != .splat_op_result_ty or p.tag(body[1]) != .as_node or
        p.tag(body[2]) != .splat or value != body[2].toRef() or p.storeOperands(body[2]).rhs != body[1].toRef()) return null;
    return p.splatOperand(body[1].toRef());
}

pub fn splatOperand(p: *const Program, operand: Inst.Ref) Inst.Ref {
    if (operand.toIndex()) |inst| if (p.tag(inst) == .as_node) {
        const cast = p.zir.extraData(Inst.As, p.data(inst).pl_node.payload_index).data;
        if (cast.dest_type.toIndex()) |dest| if (p.tag(dest) == .splat_op_result_ty) return cast.operand;
    };
    return operand;
}

pub fn globalOperand(p: *const Program, operand: Inst.Ref) !Inst.Ref {
    var ref = operand;
    for (0..alias_limit) |_| {
        const i = ref.toIndex() orelse return ref;
        switch (p.tag(i)) {
            .block => {
                const arm = try p.invariantArm(i);
                try p.checkGlobalBreak(arm, i);
                ref = try p.result(arm);
                for (arm[0 .. arm.len - 1]) |step| switch (p.tag(step)) {
                    .int, .negate, .decl_literal, .enum_literal, .decl_val, .decl_ref, .field_ptr, .field_ptr_load => {},
                    .as_node => if (step.toRef() != ref) return error.UnsupportedExpression,
                    else => return error.UnsupportedExpression,
                };
            },
            .as_node => {
                const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
                ref = cast.operand;
                if (cast.dest_type == .bool_type) {
                    if (ref != .bool_true and ref != .bool_false) return error.TypeMismatch;
                } else if (!(try intType(cast.dest_type)).fits(try p.integer(ref))) return error.OutOfRange;
                return ref;
            },
            else => return ref,
        }
    }
    return error.NameTooDeep;
}

pub fn selfInitializer(p: *const Program, decl: Decl) bool {
    if (decl.type_body != null) return false;
    const body = decl.value_body orelse return false;
    if (body.len < 3 or !names.isThis(&p.zir, body[0].toRef())) return false;
    const value = (p.result(body) catch return false).toIndex() orelse return false;
    const ty = switch (p.tag(value)) {
        .struct_init => blk: {
            const header = p.zir.extraData(Inst.StructInit, p.data(value).pl_node.payload_index);
            const field = p.zir.extraData(Inst.StructInit.Item, header.end).data.field_type;
            break :blk p.zir.extraData(Inst.FieldType, p.data(field).pl_node.payload_index).data.container_type;
        },
        .struct_init_empty => p.data(value).un_node.operand,
        else => return false,
    };
    return ty == body[0].toRef();
}

fn namedOptionalBody(p: *const Program, body: []const Inst.Index) !bool {
    return body.len == 3 and p.tag(body[0]) == .decl_val and p.tag(body[1]) == .optional_type and
        p.data(body[1]).un_node.operand == body[0].toRef() and try p.result(body) == body[1].toRef();
}

pub fn optionalCallbackAlias(p: *const Program, ref: Inst.Ref) !?struct { index: usize, signature: *const Signature } {
    const ty = try p.typeOperand(ref);
    const child = try p.optionalName(ty) orelse return null;
    if (p.tag(child.toIndex().?) != .decl_val) return null;
    if (p.comptimeBody(ref)) |body| if (!try p.namedOptionalBody(body)) return error.UnsupportedSignature;
    const index = p.decls.getIndex(try p.declName(child)) orelse return null;
    const alias = p.decls.values()[index];
    if (alias.kind != .@"const" or alias.linkage != .normal or alias.type_body != null) return null;
    const body = alias.value_body orelse return null;
    const sig = try p.callbackType(body[0], body) orelse return null;
    try p.checkDecl(alias);
    return .{ .index = index, .signature = sig };
}

/// `var x = T.method(args)`, or the same with a factory call for T.
fn constructedGlobal(p: *const Program, decl: Decl, i: Inst.Index, owner: ?Inst.Index, resolver: anytype) !Global {
    const body = decl.value_body.?;
    const call = p.zir.extraData(Inst.FieldCall, p.data(i).pl_node.payload_index).data;
    const addr = call.obj_ptr.toIndex() orelse return error.UnsupportedDeclaration;
    if (body.len < 4 or body[body.len - 4] != addr or p.tag(body[body.len - 3]) != .dbg_stmt or body[body.len - 2] != i) return error.UnsupportedDeclaration;
    const record = if (p.tag(addr) == .ref) factory: {
        // Factory(T).method(value): AstGen takes the address of the factory result.
        if (call.flags.args_len != 1) return error.UnsupportedSignature;
        const factory_call = p.data(addr).un_tok.operand.toIndex() orelse return error.UnsupportedDeclaration;
        if ((try names.setPrefix(&p.zir, body, factory_call.toRef())).len != 4) return error.UnsupportedDeclaration;
        break :factory try resolver.globalFactory(factory_call, owner, i.toRef());
    } else named: {
        // T.method(args): the writer checks the result against T.
        if (owner != null or call.flags.packed_modifier != 0) return error.UnsupportedDeclaration;
        for (body[0 .. body.len - 3]) |step| switch (p.tag(step)) {
            .decl_ref, .field_ptr => {},
            else => return error.UnsupportedDeclaration,
        };
        break :named try resolver.globalConstructor(call.obj_ptr);
    };
    return .{ .ty = .{ .record = record }, .storage = .direct, .operand = i.toRef(), .owner = owner, .alignment = try p.declAlignment(decl), .read_only = false, .tags = &.{} };
}

pub fn global(p: *const Program, decl: Decl, owner: ?Inst.Index, resolver: anytype) !Global {
    try p.checkDecl(decl);
    if (@TypeOf(resolver) != @TypeOf(null) and owner == null and p.cPointerGlobal(decl)) {
        const ptr = try pointer.decode(&p.zir, try p.result(decl.type_body.?)) orelse return error.UnsupportedSignature;
        return .{
            .ty = try resolver.globalMany(ptr.elem, owner),
            .storage = .{ .pointer = .{ .passing = ptr.passing } },
            .operand = try p.result(decl.value_body.?),
            .owner = null,
            .alignment = try p.declAlignment(decl),
            .read_only = decl.kind == .@"const",
            .tags = &.{},
        };
    }
    const exported = owner == null and p.exportedData(decl);
    if (!exported and (decl.linkage != .normal or (decl.is_pub and decl.kind != .@"var"))) return error.UnsupportedDeclaration;
    if (exported and (decl.type_body == null or decl.type_body.?.len != 1)) return error.UnsupportedDeclaration;
    const body = decl.value_body orelse return error.UnsupportedDeclaration;
    const operand = try p.result(body);
    if (decl.kind == .@"var") if (operand.toIndex()) |i| if (p.tag(i) == .array_init) {
        const init = try p.arrayInit(i);
        if (try p.vectorField(init.ty)) |field| {
            const v = field.vector;
            if (decl.type_body) |annotation| {
                const declared = try p.vectorField(try p.result(annotation)) orelse return error.TypeMismatch;
                if (!std.meta.eql(declared.vector, v)) return error.TypeMismatch;
            }
            if (init.operands.len != v.len) return error.ArrayLengthMismatch;
            return .{ .ty = .{ .vector = v }, .storage = .direct, .operand = operand, .owner = owner, .alignment = try p.declAlignment(decl), .read_only = false, .tags = &.{} };
        }
    };
    const ty = if (decl.type_body) |annotation| blk: {
        const declared = try p.result(annotation);
        const string = body.len == 2 and operand == body[0].toRef() and p.tag(body[0]) == .str;
        const empty = try p.emptyReference(body);
        if (@TypeOf(resolver) != @TypeOf(null) and decl.kind == .@"var" and (empty or operand == .null_value)) table: {
            const last = declared.toIndex() orelse break :table;
            const optional = p.tag(last) == .optional_type;
            if (optional != (operand == .null_value)) break :table;
            const outer = (pointer.decode(&p.zir, if (optional) p.data(last).un_node.operand else declared) catch break :table) orelse break :table;
            if (outer.passing != .slice) break :table;
            const inner = try pointer.decode(&p.zir, outer.elem) orelse break :table;
            if (inner.passing != .slice or inner.elem.toIndex() == null) break :table;
            _ = try p.scalarBody(annotation);
            const elem = try resolver.globalMany(inner.elem, owner);
            if (elem != .record) return error.UnsupportedSignature;
            return .{
                .ty = .{ .slice = .{ .child = .{ .record = elem.record }, .writable = false, .optional = false } },
                .storage = .{ .pointer = .{ .passing = outer.passing, .optional = optional } },
                .operand = operand,
                .owner = owner,
                .alignment = try p.declAlignment(decl),
                .read_only = false,
                .tags = &.{},
            };
        }
        if (decl.kind == .@"var" and (string or empty) and (annotation.len == 1 or (annotation.len == 2 and annotation[0].toRef() == declared))) {
            if (try pointer.decode(&p.zir, declared)) |ptr| if (ptr.passing.isSlice()) {
                if (string and (ptr.elem != .u8_type or (ptr.passing != .slice and ptr.passing != .slice_z))) return error.TypeMismatch;
                if (empty and ptr.passing.terminated()) return error.UnsupportedSignature;
                const elem = try Scalar.fromElementRef(ptr.elem);
                return .{ .ty = .{ .scalar = elem }, .storage = .{ .pointer = .{ .passing = ptr.passing } }, .operand = operand, .owner = owner, .alignment = try p.declAlignment(decl), .read_only = false, .tags = &.{} };
            };
        }
        if (decl.kind == .@"var" and operand == .undef and body.len == 1) {
            if (try pointer.decode(&p.zir, declared)) |outer| {
                if ((outer.passing.isSlice() or outer.passing.isSingle()) and outer.elem.toIndex() == null) return p.undefinedStorage(decl, declared, owner);
                if (outer.passing == .many) if (try pointer.decode(&p.zir, outer.elem)) |inner| {
                    return .{ .ty = .{ .address = try .decode(inner) }, .storage = .{ .pointer = .{ .passing = outer.passing } }, .operand = operand, .owner = owner, .alignment = null, .read_only = false, .tags = &.{} };
                };
            }
        }
        if (annotation.len == 1) {
            const steps = body[0 .. body.len - 1];
            if (owner == null and steps.len != 0) {
                const last = steps[steps.len - 1];
                if (@TypeOf(resolver) != @TypeOf(null) and steps.len == 1 and operand == last.toRef() and p.tag(last) == .block) {
                    const init = p.blockBody(last);
                    if (init.len != 0 and p.tag(init[init.len - 1]) == .condbr)
                        return p.scalarGlobal(decl, &.{}, declared, (try resolver.globalConditional(last)).operand);
                }
                if (operand == last.toRef() and p.tag(last) == .int_from_bool) {
                    _ = try intType(declared);
                    const b = try p.globalBool(steps[0 .. steps.len - 1], p.data(last).un_node.operand);
                    return p.scalarGlobal(decl, &.{}, declared, if (b) .one else .zero);
                }
                if (declared == .bool_type) {
                    const b = try p.globalBool(steps, operand);
                    return p.scalarGlobal(decl, &.{}, declared, if (b) .bool_true else .bool_false);
                }
            }
            return p.scalarGlobal(decl, steps, declared, operand);
        }
        const last = annotation[annotation.len - 2];
        if (@TypeOf(resolver) != @TypeOf(null) and owner == null and decl.kind == .@"var" and declared == last.toRef() and p.tag(last) == .array_type) {
            const array = try resolver.optionalRecordArray(declared);
            var fill = operand;
            var splat = body;
            if (operand.toIndex()) |i| if (p.tag(i) == .as_node) {
                const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
                const source = try resolver.optionalRecordArray(cast.dest_type);
                if (!array.payload.sameType(source.payload) or array.layout.size != source.layout.size) return error.TypeMismatch;
                fill = cast.operand;
                // The cast follows the three splat instructions instead of the break.
                if (body.len < 5) return error.UnsupportedDeclaration;
                splat = body[body.len - 5 ..][0..4];
            };
            if (p.literalSplat(splat, fill) != .null_value) return error.UnsupportedDeclaration;
            return .{ .ty = .{ .record = array.payload }, .storage = .{ .optional_records = array.layout }, .operand = operand, .owner = owner, .alignment = try p.declAlignment(decl), .read_only = false, .tags = &.{} };
        }
        if (decl.kind == .@"var" and annotation.len == 2 and last.toRef() == declared and p.tag(last) == .error_union_type) {
            const bin = p.zir.extraData(Inst.Bin, p.data(last).pl_node.payload_index).data;
            if (bin.lhs != .anyerror_type) return error.UnsupportedSignature;
            const payload = try intType(bin.rhs);
            if (payload == zero_bit or storageWidth(payload) == .qword) return error.UnsupportedSignature;
            const elem: Element = .{ .scalar = .{ .integer = payload } };
            for (body[0 .. body.len - 1]) |i| switch (p.tag(i)) {
                .int, .negate, .error_value => {},
                else => return error.UnsupportedExpression,
            };
            return .{ .ty = elem, .storage = .{ .error_union = try Layout.errorUnion(elem.layout(), ErrorSet.layout) }, .operand = operand, .owner = owner, .alignment = try p.declAlignment(decl), .read_only = false, .tags = &.{} };
        }
        if (owner == null and decl.kind == .@"var" and try p.namedOptionalBody(annotation)) {
            if (try p.optionalCallbackAlias(declared)) |alias| {
                return .{ .ty = .{ .callback = alias.signature }, .storage = .direct, .operand = try p.scalarBody(body), .owner = null, .alignment = try p.declAlignment(decl), .read_only = false, .tags = &.{} };
            }
        }
        if (decl.kind == .@"var" and body.len == 1 and operand == .null_value and
            declared == last.toRef() and p.tag(last) == .optional_type)
        {
            const child = p.data(last).un_node.operand;
            const aligned = if (owner == null and @TypeOf(resolver) != @TypeOf(null)) try p.alignedPointer(annotation[0 .. annotation.len - 1], child, resolver) else null;
            const decoded: ?pointer.Type = if (aligned) |a| .{ .elem = a.ty.child, .passing = a.ty.passing() } else try pointer.decode(&p.zir, child);
            if (decoded) |ptr| {
                if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedDeclaration;
                // Indexing needs a stride. Single pointers can defer the layout
                // of recursive pointees until field access.
                const elem: Element = switch (ptr.passing) {
                    .many, .mutable_many => try resolver.globalMany(ptr.elem, owner),
                    .writable, .read_only => if (ptr.passing == .read_only and ptr.elem.toIndex() != null and p.tag(ptr.elem.toIndex().?) == .block_inline)
                        .{ .callback = try p.callbackType(child.toIndex().?, null) orelse return error.UnsupportedSignature }
                    else if (ptr.elem.toIndex() != null and p.countType(ptr.elem) == null)
                        try resolver.globalPointee(ptr.elem, owner)
                    else
                        try p.optionalChild(ptr.elem, null),
                    else => return error.UnsupportedSignature,
                };
                return .{ .ty = elem, .storage = .{ .pointer = .{ .passing = ptr.passing, .optional = true, .alignment = if (aligned) |a| a.alignment else null } }, .operand = operand, .owner = owner, .alignment = try p.declAlignment(decl), .read_only = false, .tags = &.{} };
            }
            const payload: Element = if (child.toIndex() == null) scalar: {
                if (annotation.len != 2) return error.UnsupportedDeclaration;
                break :scalar .{ .scalar = .{ .integer = try intType(child) } };
            } else named: {
                if (@TypeOf(resolver) != @TypeOf(null)) {
                    if ((try names.setPrefix(&p.zir, annotation, child)).len != 2) return error.UnsupportedDeclaration;
                    var fields: [names.max_fields][]const u8 = undefined;
                    const path = try names.read(&p.zir, child, null, &fields);
                    break :named try resolver.globalPayload(path, owner);
                }
                if (annotation.len != 3 or child != annotation[0].toRef() or p.tag(annotation[0]) != .decl_val) return error.UnsupportedDeclaration;
                break :named .{ .record = try p.storageRecord(child, owner) };
            };
            if (payload == .record and payload.record.layout.size == 0) return error.UnsupportedSignature;
            return .{ .ty = payload, .storage = if (payload == .record) .optional_record else .optional_integer, .operand = operand, .owner = owner, .alignment = try p.declAlignment(decl), .read_only = false, .tags = &.{} };
        }
        if (@TypeOf(resolver) != @TypeOf(null) and decl.kind == .@"var" and declared == last.toRef()) pointee: {
            const optional = p.tag(last) == .optional_type;
            const child = if (optional) p.data(last).un_node.operand else declared;
            const ptr = try pointer.decode(&p.zir, child) orelse break :pointee;
            if (!ptr.passing.isSingle() or ptr.elem.toIndex() == null or p.countType(ptr.elem) != null) break :pointee;
            switch (p.tag(ptr.elem.toIndex().?)) {
                .decl_val, .field_ptr_load, .extended => {},
                else => break :pointee,
            }
            if (!optional and operand == .null_value) return error.TypeMismatch;
            const elem = try resolver.globalPointee(ptr.elem, owner);
            if (elem != .incomplete or elem.incomplete == null) break :pointee;
            // The data writer resolves the initializer's address.
            return .{ .ty = elem, .storage = .{ .pointer = .{ .passing = ptr.passing, .optional = optional } }, .operand = operand, .owner = owner, .alignment = try p.declAlignment(decl), .read_only = false, .tags = &.{} };
        }
        if (@TypeOf(resolver) != @TypeOf(null) and decl.kind == .@"var" and declared == last.toRef() and
            (p.tag(last) == .field_ptr_load or p.tag(last) == .call or p.tag(last) == .field_call))
        {
            if ((try names.setPrefix(&p.zir, annotation, declared)).len != 1) return error.UnsupportedDeclaration;
            if (p.tag(last) == .field_ptr_load) break :blk declared;
            if (operand.toIndex()) |i| if (p.tag(i) == .field_call) {
                const cell = try p.constructedGlobal(decl, i, owner, resolver);
                if (!cell.ty.record.sameType(try resolver.globalFactory(last, owner, operand))) return error.TypeMismatch;
                return cell;
            };
            const singleton = body.len == 2 and operand == body[0].toRef() and p.tag(body[0]) == .decl_literal;
            if (!singleton and operand != .undef) switch (p.tag(operand.toIndex() orelse return error.UnsupportedDeclaration)) {
                .call, .struct_init, .struct_init_empty_result => {},
                else => return error.UnsupportedDeclaration,
            };
            const record = try resolver.globalFactory(last, owner, operand);
            var cell = if (singleton) named: {
                const field = p.zir.extraData(Inst.Field, p.data(body[0]).pl_node.payload_index).data;
                break :named try resolver.recordSingleton(record, p.zir.nullTerminatedString(field.field_name_start));
            } else try p.recordGlobal(record, body, null, owner, false, resolver);
            cell.alignment = try p.declAlignment(decl);
            return cell;
        }
        if (annotation.len != 2 or annotation[0].toRef() != declared) return error.UnsupportedDeclaration;
        if (p.countType(declared) != null) return p.scalarGlobal(decl, body[0 .. body.len - 1], declared, operand);
        break :blk declared;
    } else blk: {
        if (operand == .bool_true or operand == .bool_false) return p.scalarGlobal(decl, body[0 .. body.len - 1], .bool_type, operand);
        if (operand.toIndex()) |i| if (p.tag(i) == .as_node and body.len >= 2 and body[body.len - 2] == i) {
            const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
            if (cast.dest_type.toIndex() != null and p.countType(cast.dest_type) == null) return error.UnsupportedDeclaration;
            return p.scalarGlobal(decl, body[0 .. body.len - 2], cast.dest_type, cast.operand);
        };
        if (@TypeOf(resolver) != @TypeOf(null) and decl.kind == .@"var") {
            if (operand.toIndex()) |i| if (owner == null and p.tag(i) == .field_ptr_load) break :blk .none;
            if (operand.toIndex()) |i| if (p.tag(i) == .field_call) return p.constructedGlobal(decl, i, owner, resolver);
        }
        // T{ ... } starts with the type name. recordFields checks the
        // initializer's actual container against this type when encoding.
        if (p.tag(body[0]) != .decl_val and !p.selfInitializer(decl)) return error.UnsupportedDeclaration;
        break :blk body[0].toRef();
    };
    if (@TypeOf(resolver) != @TypeOf(null) and owner == null and decl.kind == .@"var") {
        if (operand.toIndex()) |i| if (p.tag(i) == .field_ptr_load) {
            if ((try names.setPrefix(&p.zir, body, operand)).len != 1) return error.UnsupportedDeclaration;
            var fields: [names.max_fields][]const u8 = undefined;
            var path = try names.read(&p.zir, operand, null, &fields);
            const member = path.fields[path.fields.len - 1];
            path.fields = path.fields[0 .. path.fields.len - 1];
            return resolver.memberInitializer(path, member, operand, ty, try p.declAlignment(decl));
        };
    }
    const resolved: ?Element = if (@TypeOf(resolver) != @TypeOf(null) and decl.kind == .@"var" and decl.type_body != null)
        try resolver.staticContainer(ty, owner, .global)
    else
        null;
    if (@TypeOf(resolver) != @TypeOf(null)) if (resolved) |elem| if (elem == .enumeration) return resolver.declaredEnum(elem.enumeration, decl);
    if (resolved) |elem| if (elem == .scalar) return p.scalarGlobal(decl, body[0 .. body.len - 1], try intRef(elem.scalar.integer), operand);
    if (resolved) |elem| if (elem == .union_storage) {
        return .{ .ty = elem, .storage = .direct, .operand = try p.scalarBody(body), .owner = owner, .alignment = try p.declAlignment(decl), .read_only = false, .tags = &.{} };
    };
    const record = (if (resolved) |elem|
        elem.record
    else if (names.isThis(&p.zir, ty))
        try p.recordType(owner orelse .main_struct_inst)
    else
        try p.recordType(ty.toIndex() orelse return error.UnsupportedSignature)) orelse blk: {
        if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
        if (owner) |container| {
            if (decl.kind != .@"var" or decl.type_body == null or body.len != 2 or operand != body[0].toRef() or p.tag(body[0]) != .decl_literal) return error.UnsupportedSignature;
            const field = p.zir.extraData(Inst.Field, p.data(body[0]).pl_node.payload_index).data;
            var cell = try resolver.importedSingleton(try p.declName(ty), container, p.zir.nullTerminatedString(field.field_name_start));
            cell.alignment = try p.declAlignment(decl);
            return cell;
        }
        if (try p.fileType(ty)) break :blk try resolver.globalRecord(.main_struct_inst, null);
        const name = try p.declName(ty);
        const binding = p.decls.get(name) orelse return error.UnsupportedSignature;
        if (decl.kind == .@"var" and decl.type_body != null and body.len == 2 and operand == body[0].toRef() and p.tag(body[0]) == .decl_literal) {
            if (namespace.container(&p.zir, binding)) |child| if (p.data(child).extended.opcode == .enum_decl) {
                const field = p.zir.extraData(Inst.Field, p.data(body[0]).pl_node.payload_index).data;
                return resolver.memberInitializer(.decl(name), p.zir.nullTerminatedString(field.field_name_start), operand, .none, try p.declAlignment(decl));
            };
        }
        const container = try p.recordDecl(binding);
        break :blk try resolver.globalRecord(container, name);
    };
    if (record.layout.size == 0) return error.UnsupportedSignature;
    if (owner == null and decl.type_body != null and body.len == 4 and p.tag(body[0]) == .decl_ref and
        p.tag(body[1]) == .dbg_stmt and p.tag(body[2]) == .field_call and operand == body[2].toRef())
    {
        const call = p.zir.extraData(Inst.FieldCall, p.data(body[2]).pl_node.payload_index).data;
        if (call.obj_ptr != body[0].toRef() or call.flags.args_len != 0 or call.flags.packed_modifier != 0) return error.UnsupportedExpression;
        const receiver = try p.recordType(body[0]) orelse return error.TypeMismatch;
        if (!receiver.sameType(record)) return error.TypeMismatch;
        return .{ .ty = .{ .record = record }, .storage = .direct, .operand = operand, .owner = null, .alignment = try p.declAlignment(decl), .read_only = decl.kind == .@"const", .tags = &.{} };
    }
    // A container can initialize its singleton from a named constant.
    // Copy the literal into the instance, never alias the constant's storage.
    if (@TypeOf(resolver) != @TypeOf(null) and resolved != null and
        body.len == 2 and operand == body[0].toRef() and p.tag(body[0]) == .decl_literal)
    {
        const field = p.zir.extraData(Inst.Field, p.data(body[0]).pl_node.payload_index).data;
        var cell = try resolver.recordSingleton(record, p.zir.nullTerminatedString(field.field_name_start));
        cell.alignment = try p.declAlignment(decl);
        return cell;
    }
    var initializer: ?Global.Initializer = null;
    const init = if (record.inst == (owner orelse .main_struct_inst) and body.len == 2 and operand == body[0].toRef()) blk: {
        const name = switch (p.tag(body[0])) {
            .decl_literal => p.zir.nullTerminatedString(p.zir.extraData(Inst.Field, p.data(body[0]).pl_node.payload_index).data.field_name_start),
            .decl_val => try p.declName(operand),
            else => break :blk body,
        };
        const container = owner orelse {
            const index = p.decls.getIndex(name) orelse return error.MissingMember;
            initializer = .{ .file = index };
            break :blk try p.fileInitializer(index);
        };
        const index = try names.findMember(&p.zir, .checked, p.zir.typeDecls(container), name) orelse return error.MissingMember;
        initializer = .{ .member = index };
        const source = p.zir.getDeclaration(index);
        try p.checkDecl(source);
        if (source.kind != .@"const" or source.linkage != .normal) return error.TypeMismatch;
        if (!p.selfInitializer(source) and !try p.isThisBody(source.type_body orelse return error.TypeMismatch)) return error.TypeMismatch;
        break :blk source.value_body orelse return error.UnsupportedDeclaration;
    } else body;
    var cell = try p.recordGlobal(record, init, initializer, owner, decl.kind == .@"const", resolver);
    cell.alignment = try p.declAlignment(decl);
    return cell;
}

pub fn fileInitializer(p: *const Program, index: usize) ![]const Inst.Index {
    const source = p.decls.values()[index];
    try p.checkDecl(source);
    if (source.kind != .@"const" or source.linkage != .normal) return error.TypeMismatch;
    const annotation = source.type_body orelse return error.UnsupportedDeclaration;
    if (annotation.len != 2 or try p.result(annotation) != annotation[0].toRef()) return error.UnsupportedDeclaration;
    if (!try p.fileType(annotation[0].toRef())) return error.TypeMismatch;
    return source.value_body orelse error.UnsupportedDeclaration;
}

pub fn recordGlobal(p: *const Program, record: *const Record, init: []const Inst.Index, initializer: ?Global.Initializer, owner: ?Inst.Index, read_only: bool, resolver: anytype) !Global {
    const value = try p.globalInit(init, resolver, record);
    var tag_count: usize = 0;
    if (value.operand != .undef) for (record.fields) |field| {
        if (field.ty != .tag) continue;
        if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
        tag_count += 1;
    };
    const tags = if (@TypeOf(resolver) != @TypeOf(null) and tag_count != 0) try resolver.globalTags(record, value.operand, tag_count) else &.{};
    return .{ .ty = .{ .record = record }, .storage = .direct, .operand = value.operand, .owner = owner, .alignment = null, .read_only = read_only, .tags = tags, .evaluated = value.evaluated, .initializer = initializer };
}

pub fn fileType(p: *const Program, ty: Inst.Ref) !bool {
    if (names.isThis(&p.zir, ty)) return true;
    return p.thisAliasDecl(p.decls.get(try p.declName(ty)) orelse return false);
}

pub const StringInit = union(enum) {
    literal: []const u8,
    array: []const u8,
    slice: []const u8,
    embed: struct { path: []const u8, node: Ast.Node.Index },
};

pub const StringTable = struct {
    namespace: @FieldType(names.Path, "start"),
    elements: ?[]const Inst.Ref,
};

/// Evaluate a target switch with a contextual ?[N][]const u8 result. Only
/// the selected prong is live. Check every element before projecting one.
pub fn optionalStrings(p: *const Program, decl: Decl, aliases: ?*std.ArrayList(usize)) !?StringTable {
    const annotation = decl.type_body orelse return null;
    const ty = (try p.result(annotation)).toIndex() orelse return null;
    if (p.tag(ty) != .optional_type) return null;
    const child = p.data(ty).un_node.operand.toIndex() orelse return null;
    if (p.tag(child) != .array_type) return null;
    const array = p.storeOperands(child);
    const elem = try pointer.decode(&p.zir, array.rhs) orelse return null;
    if (elem.passing != .slice or elem.elem != .u8_type) return null;
    if (decl.kind != .@"const" or decl.linkage != .normal or decl.linksection_body != null) return error.UnsupportedDeclaration;
    try p.checkAttributes(decl);
    for (annotation[0 .. annotation.len - 1]) |inst| switch (p.tag(inst)) {
        .int, .decl_val, .ptr_type, .array_type, .optional_type => {},
        else => return error.UnsupportedExpression,
    };
    const len = std.math.cast(usize, try p.integer(try p.unalias(array.lhs, aliases))) orelse return error.OutOfRange;
    const init = decl.value_body orelse return error.UnsupportedExpression;
    const root = (try p.result(init)).toIndex() orelse return error.UnsupportedExpression;
    if (p.tag(root) != .switch_block) return error.UnsupportedExpression;
    try p.checkSelector(init, root);
    const block = p.zir.getSwitchBlock(root);
    const target = try p.platformOperand(null, block.main_operand, aliases) orelse return error.UnsupportedExpression;
    const selected = try switch_cases.selectEnumField(p.zir, block, target.field);
    if (selected.capture != .none) return error.UnsupportedExpression;
    const body = selected.body;
    const ref = try p.result(body);
    if (ref.toIndex()) |i| if (p.tag(i) == .array_init) {
        const init_array = try aggregate.arrayInit(&p.zir, i);
        if (init_array.operands.len != len or body.len != 3 + 2 * len or p.tag(body[0]) != .validate_array_init_result_ty) return error.TypeMismatch;
        for (init_array.operands, 0..) |op, n| {
            if (p.tag(body[1 + n * 2]) != .array_init_elem_type or op != body[2 + n * 2].toRef() or p.tag(body[2 + n * 2]) != .str) return error.UnsupportedExpression;
        }
        return .{ .namespace = target.namespace, .elements = init_array.operands };
    };
    if (try p.scalarBody(body) != .null_value) return error.UnsupportedExpression;
    return .{ .namespace = target.namespace, .elements = null };
}

fn stringElement(p: *const Program, body: []const Inst.Index) !?[]const u8 {
    if ((body.len != 4 and body.len != 5) or p.tag(body[0]) != .decl_ref or p.tag(body[1]) != .optional_payload_safe_ptr) return null;
    const i = body[body.len - 2];
    if (p.tag(i) != .elem_ptr_load or try p.result(body) != i.toRef()) return null;
    const bin = p.storeOperands(i);
    if (p.data(body[1]).un_node.operand != body[0].toRef() or bin.lhs != body[1].toRef() or
        (body.len == 5 and p.tag(body[2]) != .int and p.tag(body[2]) != .decl_val)) return null;
    const decl = p.decls.get(try p.declName(body[0].toRef())) orelse return null;
    const table = try p.optionalStrings(decl, null) orelse return null;
    const elements = table.elements orelse return error.TypeMismatch;
    const index = std.math.cast(usize, try p.integer(try p.unalias(bin.rhs, null))) orelse return error.OutOfRange;
    if (index >= elements.len) return error.OutOfRange;
    return p.data(elements[index].toIndex().?).str.get(p.zir);
}

fn sectionName(p: *const Program, expr: []const Inst.Index) ![]const u8 {
    var body = expr;
    for (0..alias_limit) |_| {
        const i = (try p.result(body)).toIndex() orelse return error.UnsupportedExpression;
        if (try p.stringElement(body)) |bytes| return bytes;
        if (body.len != 2 or body[0] != i) return error.UnsupportedExpression;
        if (p.tag(i) == .str) return p.data(i).str.get(p.zir);
        if (p.tag(i) != .decl_val) return error.UnsupportedExpression;
        const decl = p.decls.get(try p.declName(i.toRef())) orelse return error.UnknownNamespace;
        if (decl.kind != .@"const" or decl.linkage != .normal or decl.linksection_body != null) return error.UnsupportedDeclaration;
        try p.checkAttributes(decl);
        if (try p.constantString(decl)) |str| return switch (str) {
            .literal, .slice => |bytes| bytes,
            else => error.UnsupportedExpression,
        };
        if (decl.type_body != null) return error.UnsupportedExpression;
        body = decl.value_body orelse return error.UnsupportedExpression;
    }
    return error.NameTooDeep;
}

pub fn constantEnumLiteral(p: *const Program, decl: Decl) !?[]const u8 {
    if (decl.kind != .@"const" or decl.type_body != null or decl.linkage != .normal) return null;
    const body = decl.value_body orelse return null;
    if (body.len != 2 or p.tag(body[0]) != .enum_literal or try p.result(body) != body[0].toRef()) return null;
    try p.checkDecl(decl);
    return p.data(body[0]).str_tok.get(p.zir);
}

pub fn acceptsString(p: *const Program, decl: Decl) !bool {
    if (decl.type_body) |ty| {
        const ref = try p.result(ty);
        if (ty.len != 1 and !(ty.len == 2 and ty[0].toRef() == ref)) return false;
        const ptr = try pointer.decode(&p.zir, ref) orelse return false;
        return ptr.passing == .slice and ptr.elem == .u8_type;
    }
    return true;
}

pub fn constantString(p: *const Program, decl: Decl) !?StringInit {
    if (decl.kind != .@"const" or decl.linkage != .normal) return null;
    const body = decl.value_body orelse return null;
    if (body.len < 2 or (p.tag(body[0]) != .str and p.tag(body[0]) != .decl_ref)) return null;
    if (!try p.acceptsString(decl)) return null;
    if (p.tag(body[0]) == .decl_ref) return if (try p.stringElement(body)) |bytes| .{ .slice = bytes } else null;
    const bytes = p.data(body[0]).str.get(p.zir);
    if (body.len == 2 and try p.result(body) == body[0].toRef()) return .{ .literal = bytes };
    if (decl.type_body == null and body.len == 3 and p.tag(body[1]) == .deref and p.data(body[1]).un_node.operand == body[0].toRef() and
        try p.result(body) == body[1].toRef()) return .{ .array = bytes };
    if (body.len == 3 and p.tag(body[1]) == .embed_file and p.data(body[1]).un_node.operand == body[0].toRef() and
        try p.result(body) == body[1].toRef()) return .{ .embed = .{
        .path = bytes,
        .node = p.data(body[1]).un_node.src_node.toAbsolute(decl.src_node),
    } };
    return null;
}

pub fn returnsArray(p: *const Program, target: Decl) bool {
    const func = (p.result(target.value_body orelse return false) catch return false).toIndex() orelse return false;
    if (p.tag(func) != .func and p.tag(func) != .func_fancy) return false;
    const info = p.zir.getFnInfo(func);
    if (info.inferred_error_set or info.ret_ty_body.len == 0) return false;
    const ty = (p.result(info.ret_ty_body) catch return false).toIndex() orelse return false;
    return p.tag(ty) == .array_type;
}

// Recognize array initializers without executing scalar blocks or calls
// speculatively. Sema checks the statements and the actual result type.
pub fn arrayBlock(p: *const Program, decl: Decl, scope: ?names.Container) ?Inst.Index {
    if (decl.kind != .@"const" or decl.linkage != .normal) return null;
    const init_body = decl.value_body orelse return null;
    if (decl.type_body != null and decl.align_body == null) slice: {
        const root = (p.result(init_body) catch return null).toIndex() orelse return null;
        if (p.tag(root) != .array_init_ref and p.tag(root) != .array_cat and p.tag(root) != .block) break :slice;
        const ptr = (pointer.decode(&p.zir, p.result(decl.type_body.?) catch return null) catch break :slice) orelse break :slice;
        if (ptr.passing != .slice) break :slice;
        if (p.tag(root) == .block) {
            if (ptr.elem.toIndex() == null) return null;
            const cond = p.conditional(root) catch return null;
            for ([_][]const Inst.Index{ cond.yes, cond.no }) |arm| {
                const cast = (p.result(arm) catch continue).toIndex() orelse continue;
                if (p.tag(cast) != .as_node) continue;
                const value = p.zir.extraData(Inst.As, p.data(cast).pl_node.payload_index).data.operand.toIndex() orelse continue;
                if (p.tag(value) == .array_cat) return root;
            }
            return null;
        }
        if (p.tag(root) == .array_cat) return if (ptr.elem.toIndex() != null) root else null;
        const refs = (aggregate.referenceOperands(&p.zir, root) catch return null) orelse return null;
        for (refs) |ref| if (ref.toIndex()) |i| {
            if (error_flow.isCall(p.tag(i))) return root;
            // A constructor can initialize a field of a row, including in
            // a conditional arm. The static table writer only sees literals.
            if (p.tag(i) == .struct_init and ptr.elem.toIndex() != null) {
                for (init_body) |step| if (error_flow.isCall(p.tag(step)) or p.tag(step) == .block) return root;
                break;
            }
        };
    }
    if (init_body.len == 4 and p.tag(init_body[0]) == .decl_val and p.tag(init_body[1]) == .dbg_stmt and p.tag(init_body[2]) == .call) {
        if (decl.type_body) |ty| {
            const target = (p.result(ty) catch return null).toIndex() orelse return null;
            if (p.tag(target) != .array_type) return null;
        }
        const call = init_body[2];
        if ((p.result(init_body) catch return null) != call.toRef()) return null;
        const callee = p.zir.extraData(Inst.Call, p.data(call).pl_node.payload_index).data.callee;
        if (callee != init_body[0].toRef()) return null;
        return if (p.arrayCallee(callee, null, scope)) call else null;
    }
    if (init_body.len != 2 or p.tag(init_body[0]) != .block) return null;
    const root = init_body[0];
    if ((p.result(init_body) catch return null) != root.toRef()) return null;
    const body = p.blockBody(root);
    if (body.len == 0) return null;
    var value = (p.result(body) catch return null).toIndex() orelse return null;
    if (decl.type_body) |annotation| {
        const target = (p.result(annotation) catch return null).toIndex() orelse return null;
        if (p.tag(target) != .array_type or p.tag(value) != .as_node) return null;
        value = p.storeOperands(value).rhs.toIndex() orelse return null;
    }
    if (p.tag(value) == .call) {
        const callee = p.zir.extraData(Inst.Call, p.data(value).pl_node.payload_index).data.callee;
        return if (p.arrayCallee(callee, null, scope)) root else null;
    }
    if (p.tag(value) == .field_call) {
        const call = p.zir.extraData(Inst.FieldCall, p.data(value).pl_node.payload_index).data;
        return if (p.arrayCallee(call.obj_ptr, p.zir.nullTerminatedString(call.field_name_start), scope)) root else null;
    }
    if (p.tag(value) != .load) return null;
    const alloc = p.data(value).un_node.operand.toIndex() orelse return null;
    if (p.tag(alloc) != .alloc_comptime_mut) return null;
    const ty = p.data(alloc).un_node.operand.toIndex() orelse return null;
    return if (p.tag(ty) == .array_type) root else null;
}

fn arrayCallee(p: *const Program, callee: Inst.Ref, field: ?[]const u8, scope: ?names.Container) bool {
    if (field == null and p.tag(callee.toIndex() orelse return false) != .decl_val) return false;
    var fields: [names.max_fields][]const u8 = undefined;
    const path = names.read(&p.zir, callee, field, &fields) catch return false;
    const target = (p.localPathDecl(path, scope) catch return false) orelse return false;
    return p.returnsArray(target);
}

fn localPathDecl(p: *const Program, path: names.Path, scope: ?names.Container) !?Decl {
    if (path.start != .decl) return null;
    var target = switch (try names.lookup(&p.zir, &p.decls, scope, path.start.decl)) {
        .file => |index| p.decls.values()[index],
        .sibling => |index| p.zir.getDeclaration(index),
        .missing => return null,
    };
    for (path.fields) |name| {
        const owner = namespace.container(&p.zir, target) orelse return null;
        const member = try names.findMember(&p.zir, .file, p.zir.typeDecls(owner), name) orelse return null;
        target = p.zir.getDeclaration(member);
    }
    return target;
}

pub fn staticArray(p: *const Program, decl: Decl) !bool {
    if (decl.kind != .@"var" or decl.linkage != .normal) return false;
    const ty = (try p.result(decl.type_body orelse return false)).toIndex() orelse return false;
    if (p.tag(ty) != .array_type) return false;
    const value = try p.result(decl.value_body orelse return false);
    return value == .undef or p.tag(value.toIndex() orelse return false) == .splat;
}

pub fn constantArray(p: *const Program, decl: Decl) !?struct { init: aggregate.ArrayInit, pointer: bool } {
    if (decl.kind != .@"const" and decl.kind != .@"var") return null;
    const i = (try p.result(decl.value_body orelse return null)).toIndex() orelse return null;
    switch (p.tag(i)) {
        .array_init, .struct_init_empty, .struct_init_empty_result => {},
        .array_init_ref => if (decl.kind != .@"const" or decl.type_body != null) return null,
        .ref => {
            if (decl.kind != .@"const" or decl.type_body != null) return null;
            const value = p.data(i).un_tok.operand.toIndex() orelse return null;
            if (p.tag(value) != .struct_init_empty) return null;
            return .{ .init = try p.arrayInit(value), .pointer = true };
        },
        else => return null,
    }
    const init = try p.arrayInit(i);
    // Empty record literals and vectors share initializer tags with arrays.
    if (decl.kind == .@"var" or init.operands.len == 0) switch (p.tag(init.ty.toIndex() orelse return null)) {
        .array_type, .array_type_sentinel => {},
        .vector_type => if (decl.kind == .@"var") return null,
        else => return null,
    };
    return .{ .init = init, .pointer = p.tag(i) == .array_init_ref };
}

pub fn arrayInit(p: *const Program, i: Inst.Index) !aggregate.ArrayInit {
    const array: aggregate.ArrayInit = switch (p.tag(i)) {
        .struct_init_empty, .struct_init_empty_result => .{ .ty = p.data(i).un_node.operand, .operands = &.{} },
        else => try aggregate.arrayInit(&p.zir, i),
    };
    // A contextual .{ ... } points back to its declaration for the type.
    const ref = array.ty.toIndex() orelse return error.UnsupportedExpression;
    const ty = if (p.tag(ref) == .declaration) try p.result(p.zir.getDeclaration(ref).type_body orelse return error.UnsupportedExpression) else array.ty;
    return .{ .ty = ty, .operands = array.operands };
}

pub fn arrayType(p: *const Program, ref: Inst.Ref) !Inst.ArrayTypeSentinel {
    const t = ref.toIndex() orelse return error.UnsupportedExpression;
    if (p.tag(t) == .array_type_sentinel) return p.zir.extraData(Inst.ArrayTypeSentinel, p.data(t).pl_node.payload_index).data;
    if (p.tag(t) != .array_type) return error.UnsupportedExpression;
    const ty = p.storeOperands(t);
    return .{ .len = ty.lhs, .elem_type = ty.rhs, .sentinel = .none };
}

pub fn siblingRecord(p: *const Program, owner: Inst.Index, ref: Inst.Ref) !?*const Record {
    if (p.tag(ref.toIndex() orelse return null) != .decl_val) return null;
    const member = try namespace.typeMember(&p.zir, ref, &.{}, owner) orelse return null;
    const decl = p.zir.getDeclaration(member.index);
    return try p.recordType(try p.recordDecl(decl)) orelse error.UnsupportedSignature;
}

pub fn recordFields(p: *const Program, elem: Element, operand: Inst.Ref, fields: []aggregate.InitField, default_owner: ?Inst.Index) ![]const aggregate.InitField {
    const value = operand.toIndex() orelse return error.UnsupportedExpression;
    const record: aggregate.StructInit = switch (p.tag(value)) {
        .array_init => blk: {
            if (elem != .record or elem.record.kind != .tuple) return error.TypeMismatch;
            const literal = try aggregate.arrayInit(&p.zir, value);
            try elem.record.positionalFields(fields, literal.operands);
            break :blk .{ .ty = literal.ty, .fields = fields };
        },
        // An anonymous .{} takes its type from this element's result location.
        .struct_init_empty_result => return &.{},
        .struct_init_empty => .{ .ty = p.data(value).un_node.operand, .fields = &.{} },
        else => try aggregate.structInit(&p.zir, value, fields),
    };
    const ref = if (p.comptimeBody(record.ty)) |body| try p.scalarBody(body) else record.ty;
    if (ref.toIndex()) |ty| {
        // The array already resolved its tuple declaration in its lexical
        // scope. Reopening it without that scope loses named field types.
        if (elem == .record and elem.record.kind == .tuple and ty == elem.record.inst and std.mem.eql(u8, p.file_path, elem.record.file)) return record.fields;
        if (elem == .record and default_owner == elem.record.inst) {
            if (names.isThis(&p.zir, ref)) return record.fields;
            if (elem.record.factory) |fac| if (try fac.isSelf(p, ref)) return record.fields;
        }
        // AstGen uses the containing struct as the result location of a field default.
        if (ty == default_owner) return record.fields;
        if (p.tag(ty) == .splat_op_result_ty or p.tag(ty) == .array_init_elem_type or p.tag(ty) == .struct_init_field_type or p.tag(ty) == .declaration) return record.fields;
        if (default_owner) |owner| if (try p.siblingRecord(owner, ref)) |actual| {
            if (elem != .record or !actual.sameType(elem.record)) return error.TypeMismatch;
            return record.fields;
        };
    }
    // Naming the record's own declaration needs no layout from this file's table.
    if (elem == .record and elem.record.factory == null and std.mem.eql(u8, p.file_path, elem.record.file)) if (ref.toIndex()) |i| if (p.tag(i) == .decl_val) {
        if (p.decls.get(try p.declName(ref))) |decl| if (namespace.container(&p.zir, decl)) |inst| return if (inst == elem.record.inst) record.fields else error.TypeMismatch;
    };
    if (ref != .none) {
        const actual = try p.element(ref);
        if (actual != .record or elem != .record or !actual.record.sameType(elem.record)) return error.TypeMismatch;
    }
    return record.fields;
}

pub const Parameter = struct {
    elem: Element,
    passing: pointer.Passing,
    volatile_slice: bool = false,
    alignment: ?std.mem.Alignment = null,
    array_len: u32,
    sentinel_bits: ?u64 = null,
    tagged_optional: bool,

    pub fn sequenceType(param: Parameter) Result.Slice {
        return .{ .elem = param.elem, .passing = param.passing, .is_volatile = param.volatile_slice, .alignment = param.alignment, .sentinel_bits = param.sentinel_bits };
    }

    pub fn singleType(param: Parameter) Result.OptionalSingle {
        return .{ .child = param.elem, .passing = param.passing, .alignment = param.alignment, .nested = param.tagged_optional and !param.passing.acceptsZero() };
    }

    pub fn wideInteger(param: Parameter) ?Int {
        if (param.passing != .value or param.elem != .scalar or param.elem.scalar != .integer) return null;
        const ty = param.elem.scalar.integer;
        return if (ty.isWordPair()) ty else null;
    }

    fn shape(param: Parameter) CallLayout.Shape {
        if (param.passing == .value and param.elem == .record and param.elem.record.layout.size == 0) return .erased;
        if (param.passing == .value and param.elem == .scalar and param.elem.scalar.zeroBit()) return .erased;
        if (param.passing == .array_value and !param.tagged_optional and (param.elem.layout().size == 0 or
            (param.array_len == 0 and param.sentinel_bits == null))) return .erased;
        if (param.tagged_optional and param.passing.isSlice()) return .tagged_slice;
        if (param.wideInteger() != null or param.tagged_optional) return .wide;
        if (param.passing == .value and param.elem == .scalar and param.elem.scalar.wideOptional()) return .wide;
        return .{ .passing = param.passing };
    }
};

// Names borrow their own file's ZIR. Only file-local sets use slot reads;
// qualified sets replay the original path in Sema instead.
pub const ErrorSet = struct {
    members: []const []const u8,
    owners: []const u32,

    pub const layout: Layout = .{ .size = 2, .alignment = 2 };

    // An aliased optional slot stores the member index, not the name.
    pub fn sameCodes(set: ErrorSet, members: []const []const u8) bool {
        if (set.members.len != members.len) return false;
        for (set.members, members) |a, b| if (!std.mem.eql(u8, a, b)) return false;
        return true;
    }

    pub fn copyMembers(set: *ErrorSet, arena: Allocator) !void {
        const members = try arena.dupe([]const u8, set.members);
        for (members) |*member| member.* = try arena.dupe(u8, member.*);
        set.members = members;
    }

    // Closed dense codes fit in Zig's two-byte slot, with zero for null.
    pub fn fieldCodes(set: ErrorSet, arena: Allocator) !*error_flow.Capture {
        if (set.members.len > 255) return error.UnsupportedSignature;
        const codes = try arena.create(error_flow.Capture);
        codes.* = .empty;
        for (set.members) |name| _ = try codes.code(arena, name);
        return codes;
    }

    pub fn literal(p: *const Program, index: Inst.Index) !ErrorSet {
        const cache = p.local_records;
        if (cache.sets.get(index)) |set| return set;
        const decl = p.zir.extraData(Inst.ErrorSetDecl, p.data(index).pl_node.payload_index);
        const members = try cache.arena.alloc([]const u8, decl.data.fields_len);
        for (members, p.zir.extra[decl.end..][0..members.len]) |*name, field| name.* = p.zir.nullTerminatedString(@fromBackingInt(field));
        const set: ErrorSet = .{ .members = members, .owners = &.{} };
        try cache.sets.put(cache.arena, index, set);
        return set;
    }

    pub fn explicit(set: ErrorSet) error_sets.Set {
        return .{ .members = set.members };
    }

    pub fn contains(set: ErrorSet, name: []const u8) bool {
        return set.explicit().contains(name);
    }

    pub fn status(set: ErrorSet, name: []const u8) !u8 {
        return error_sets.status(set.members, name);
    }

    pub fn missing(dest: ErrorSet, src: ErrorSet) ?[]const u8 {
        return dest.explicit().missing(src.members);
    }

    pub fn missingInferred(dest: ErrorSet, p: *const Program, decl: Decl) !?[]const u8 {
        const func = (try p.result(decl.value_body.?)).toIndex().?;
        const info = p.zir.getFnInfo(func);
        if (!info.inferred_error_set or info.body.len == 0) return error.TypeMismatch;
        return dest.checkBody(p, info.body, 0) catch |err| {
            return error_flow.missingReturn(p.zir, info, dest.explicit()) orelse return err;
        };
    }

    pub fn inferredNames(p: *const Program, func: Inst.Index, arena: Allocator) !error_sets.Set {
        const body = p.zir.getFnInfo(func).body;
        if (body.len == 0) return error.UnsupportedSignature;
        // The subset check can prove emptiness. A missing name alone does
        // not prove membership: only count a direct error return here.
        const empty: ErrorSet = .{ .members = &.{}, .owners = &.{} };
        const last = body[body.len - 1];
        const direct = p.tag(last) == .ret_err_value;
        const prefix = if (direct) body[0 .. body.len - 1] else body;
        if (try empty.checkBody(p, prefix, 0) != null) return error.UnsupportedSignature;
        if (!direct) return empty.explicit();
        return .{ .members = try arena.dupe([]const u8, &.{p.data(last).str_tok.get(p.zir)}) };
    }

    // Prove a closed body, not just the absence of unknown error literals.
    // Follow both arms even for constant conditions. A call, captured value,
    // declaration read or unfamiliar nested body needs a separate proof.
    fn checkBody(dest: ErrorSet, p: *const Program, body: []const Inst.Index, depth: u32) error{TypeMismatch}!?[]const u8 {
        if (depth >= 64) return error.TypeMismatch;
        for (body) |i| switch (p.tag(i)) {
            .ret_err_value, .error_value => {
                const name = p.data(i).str_tok.get(p.zir);
                if (!dest.contains(name)) return name;
            },
            .block => if (try dest.checkBody(p, p.blockBody(i), depth + 1)) |name| return name,
            .condbr => {
                const br = p.zir.extraData(Inst.CondBr, p.data(i).pl_node.payload_index);
                const yes = p.zir.bodySlice(br.end, br.data.then_body_len);
                const no = p.zir.bodySlice(br.end + yes.len, br.data.else_body_len);
                if (try dest.checkBody(p, yes, depth + 1)) |name| return name;
                if (try dest.checkBody(p, no, depth + 1)) |name| return name;
            },
            .ret_node => if (p.data(i).un_node.operand.toIndex()) |value| switch (p.tag(value)) {
                .param, .int, .as_node, .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte => {},
                .extended => if (p.data(value).extended.opcode != .struct_decl) return error.TypeMismatch,
                else => return error.TypeMismatch,
            },
            .extended => if (p.data(i).extended.opcode != .struct_decl) return error.TypeMismatch,
            .ret_type, .dbg_stmt, .ensure_result_used, .@"break", .ret_implicit => {},
            // A contextual record literal builds the success payload in place.
            .ret_ptr, .opt_eu_base_ptr_init, .struct_init_field_ptr, .store_node, .validate_ptr_struct_init, .ret_load => {},
            .ref, .field_ptr_load, .elem_ptr_load, .slice_start => {},
            .restore_err_ret_index_fn_entry, .restore_err_ret_index_unconditional => {},
            .int, .int_type, .bool_not, .as_node, .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte => {},
            else => return error.TypeMismatch,
        };
        return null;
    }
};

// Visit each declaration once, even when aliases form a diamond. Only the
// active path is cyclic. A declaration body identifies both file and slot.
pub const SetBuilder = struct {
    seen: [64][*]const Inst.Index,
    owners: [64]u32,
    count: usize,
    active: std.bit_set.Static(64),
    merge: error_sets.Merge,
    open: bool,

    pub const empty: SetBuilder = .{
        .seen = undefined,
        .owners = undefined,
        .count = 0,
        .active = .empty,
        .merge = .{},
        .open = false,
    };

    fn operand(b: *SetBuilder, p: *const Program, ref: Inst.Ref) !void {
        if (ref == .anyerror_type) {
            b.open = true;
            return;
        }
        switch (p.tag(ref.toIndex() orelse return error.UnsupportedSignature)) {
            .error_set_decl, .decl_val, .field_ptr_load, .merge_error_sets => {},
            else => return error.UnsupportedSignature,
        }
    }

    pub fn visit(b: *SetBuilder, p: *const Program, decl: Decl, scope: ?names.Container, resolver: anytype) anyerror!void {
        try p.checkDecl(decl);
        if (decl.kind != .@"const" or decl.linkage != .normal) return error.UnsupportedSignature;
        if (decl.type_body) |ty| if (ty.len != 1 or try p.result(ty) != .type_type) return error.UnsupportedSignature;
        const body = decl.value_body orelse return error.UnsupportedSignature;
        if (std.mem.findScalar([*]const Inst.Index, b.seen[0..b.count], body.ptr)) |i| {
            if (b.active.isSet(i)) return error.UnsupportedSignature;
            return;
        }
        const n = b.count;
        if (n == b.owners.len) return error.UnsupportedSignature;
        b.seen[n] = body.ptr;
        if (@TypeOf(resolver) == @TypeOf(null)) b.owners[n] = @intCast(p.decls.getIndex(p.zir.nullTerminatedString(decl.name)).?);
        b.count += 1;
        b.active.set(n);
        defer b.active.unset(n);
        if (body.len == 0) return error.UnsupportedSignature;
        const root = p.result(body) catch return error.UnsupportedSignature;
        if (body.len == 1) {
            if (root != .anyerror_type) return error.UnsupportedSignature;
            b.open = true;
            return;
        }
        if (root != body[body.len - 2].toRef()) return error.UnsupportedSignature;
        // Path setup instructions cannot themselves be sets. Check the root
        // and both operands so a bare import never becomes an empty set.
        try b.operand(p, root);
        var steps = body[0 .. body.len - 1];
        while (steps.len != 0) : (steps = steps[1..]) switch (p.tag(steps[0])) {
            .error_set_decl => try b.merge.add((try ErrorSet.literal(p, steps[0])).members),
            .decl_val => {
                if (steps.len >= 5 and p.tag(steps[1]) == .dbg_stmt and p.tag(steps[2]) == .call) {
                    if (@TypeOf(resolver) == @TypeOf(null)) return error.QualifiedSet;
                    const last = try resolver.visitProjection(b, p, scope, steps);
                    steps = steps[last..];
                    continue;
                }
                const name = p.data(steps[0]).str_tok.get(p.zir);
                switch (try names.lookup(&p.zir, &p.decls, scope, name)) {
                    .sibling => |member| try b.visit(p, p.zir.getDeclaration(member), scope, resolver),
                    .file => |index| try b.visit(p, p.decls.values()[index], null, resolver),
                    .missing => {
                        const container = scope orelse return error.UnsupportedSignature;
                        if (container.scope != .file) return error.UnsupportedSignature;
                        const outer = try namespace.lexicalScope(&p.zir, &p.decls, container.owner, .decl(name)) orelse return error.UnsupportedSignature;
                        const member = (try namespace.siblingDecl(&p.zir, outer, .decl(name))).?;
                        try b.visit(p, p.zir.getDeclaration(member), outer, resolver);
                    },
                }
            },
            .decl_ref, .field_ptr, .import, .ref => {},
            .extended => if (generic.captureSlot(p.zir, steps[0]) == null) return error.UnsupportedSignature,
            .field_ptr_load => {
                if (@TypeOf(resolver) == @TypeOf(null)) return error.QualifiedSet;
                try resolver.visitField(b, p, scope, steps[0]);
            },
            .merge_error_sets => {
                const bin = p.zir.extraData(Inst.Bin, p.data(steps[0]).pl_node.payload_index).data;
                try b.operand(p, bin.lhs);
                try b.operand(p, bin.rhs);
            },
            else => return error.UnsupportedSignature,
        };
    }

    pub fn finish(b: *SetBuilder, arena: Allocator) !ErrorSet {
        if (b.open) return error.UnsupportedSignature;
        return .{ .members = try b.merge.finish(arena), .owners = &.{} };
    }
};

pub fn readsErrorIdentity(p: *const Program, call: Inst.Index) !bool {
    const cache = p.local_records;
    if (cache.error_identity_uses == null) {
        // An incomplete ZIR can contain uninitialized instruction payloads.
        if (p.zir.hasCompileErrors()) return true;
        cache.error_identity_uses = try error_flow.identityUses(cache.arena, &p.zir);
    }
    return cache.error_identity_uses.?.isSet(@backingInt(call));
}

pub fn errorSet(p: *const Program, ref: Inst.Ref, resolver: anytype) !?ErrorSet {
    if (ref == .none or ref == .anyerror_type) return null;
    const index = ref.toIndex() orelse return error.UnsupportedSignature;
    if (p.tag(index) == .error_set_decl) {
        const set = try ErrorSet.literal(p, index);
        return set;
    }
    if (@TypeOf(resolver) != @TypeOf(null) and p.tag(index) == .merge_error_sets) return resolver.mergedSet(ref);
    if (@TypeOf(resolver) != @TypeOf(null) and (p.tag(index) == .field_ptr_load or p.tag(index) == .call or p.tag(index) == .field_call)) {
        const set = try resolver.resolveSet(ref);
        return set;
    }
    if (p.tag(index) != .decl_val) return error.UnsupportedSignature;
    if (@TypeOf(resolver) != @TypeOf(null)) if (try resolver.siblingSet(ref)) |set| return set;
    const decl = p.decls.get(try p.declName(ref)) orelse return error.UnsupportedSignature;
    const body = decl.value_body orelse return error.UnsupportedSignature;
    const key = body[body.len - 1];
    const cache = p.local_records;
    if (cache.sets.get(key)) |set| return set;
    var b: SetBuilder = .empty;
    b.visit(p, decl, null, null) catch |err| switch (err) {
        error.QualifiedSet => return if (@TypeOf(resolver) == @TypeOf(null)) error.UnsupportedSignature else try resolver.resolveSet(ref),
        else => return err,
    };
    var set = try b.finish(cache.arena);
    set.owners = try cache.arena.dupe(u32, b.owners[0..b.count]);
    try cache.sets.put(cache.arena, key, set);
    return set;
}

pub const FixedArray = struct {
    elem: Scalar,
    len: u32,

    pub fn init(elem: Int, len: u64) !FixedArray {
        return initMode(elem, len, .value);
    }

    fn initMode(elem: Int, len: u64, mode: generic.Array.Mode) !FixedArray {
        if (elem.bits() == 0 or (elem.bits() > 64 and (mode == .value or !elem.isWordPair()))) return error.UnsupportedSignature;
        const scalar: Scalar = .{ .integer = elem };
        _ = try scalar.layout().array(len);
        return .{ .elem = scalar, .len = std.math.cast(u32, len) orelse return error.UnsupportedSignature };
    }

    fn layout(a: FixedArray) Layout {
        return a.elem.layout().array(a.len) catch unreachable;
    }

    pub fn element(a: FixedArray) Element {
        if (a.elem == .integer and a.elem.integer.isWordPair())
            return .{ .wide_integer = .{ .ty = a.elem.integer, .layout = a.elem.layout() } };
        return .{ .scalar = a.elem };
    }
};

pub const ArrayInfo = struct {
    ty: FixedArray,
    mode: generic.Array.Mode,
    sentinel: ?u64,
    alignment: ?std.mem.Alignment,
    allow_zero: bool,
};

pub const ArrayType = struct {
    ty: FixedArray,
    sentinel: ?u64,

    pub fn asField(a: ArrayType) Record.FieldType {
        return .{ .array = .{ .elem = a.ty.element(), .len = a.ty.len, .sentinel = a.sentinel } };
    }

    pub fn asRow(a: ArrayType) Element {
        return .{ .row = .{ .leaf = a.ty, .rows = null, .sentinel = a.sentinel } };
    }

    pub fn zeroBit(a: ArrayType) bool {
        return a.ty.elem.zeroBit() or (a.ty.len == 0 and a.sentinel == null);
    }
};

pub const Result = union(enum) {
    scalar: Scalar,
    wide: Int,
    extended: Inst.Ref,
    optional_wide: WidePayload,
    record: *const Record,
    tagged: *const Record.Tagged,
    optional_tagged: *const Record.Tagged,
    optional_record: *const Record,
    const_record_ptr: *const Record,
    array: ArrayPayload,
    slice: Slice,
    optional_slice: Slice,
    single: Single,
    optional_single: OptionalSingle,
    callback: *const Signature,
    optional_callback: *const Signature,
    descriptor_ptr: Element.Slice,
    error_single: struct { payload: Single, errors: ?ErrorSet },
    error_optional_single: struct { payload: OptionalSingle, errors: ?ErrorSet },
    optional_error: ?ErrorSet,
    plain_void,
    never,
    error_void: ?ErrorSet,
    error_never: ?ErrorSet,
    error_comptime: struct { payload: Inst.Ref, errors: ?ErrorSet },
    error_scalar: ErrorScalar,
    optional_union: ErrorScalar,
    bare_error: ?ErrorSet,
    // Expanded directly into the failure arm of an open error union.
    bare_status,
    error_wide: struct { payload: WidePayload, errors: ?ErrorSet },
    error_vector: struct { payload: Vector, errors: ?ErrorSet, optional: bool = false },
    error_slice: struct { payload: Slice, errors: ?ErrorSet, optional: bool = false },
    error_record: struct { payload: *const Record, errors: ?ErrorSet, wrapper: RecordWrapper = .plain },
    error_array: struct { payload: ArrayPayload, errors: ?ErrorSet, wrapper: Wrapper },
    error_tagged: struct { payload: *const Record.Tagged, errors: ?ErrorSet, optional: bool = false },

    pub const WidePayload = union(enum) {
        integer: Int,
        extended: Inst.Ref,

        pub fn child(payload: WidePayload) TypeValue {
            return switch (payload) {
                .integer => |int| .{ .layout_int = int },
                .extended => |ty| .{ .ref = ty },
            };
        }
    };

    const Wrapper = enum { plain, optional, optional_union };
    const RecordWrapper = union(enum) {
        plain,
        optional,
        optional_union,
        nested: *const Element.ErrorRecord,

        pub fn same(a: RecordWrapper, b: RecordWrapper) bool {
            if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
            return a != .nested or a.nested.errors.explicit().eql(b.nested.errors.explicit());
        }
    };
    const ErrorScalar = struct {
        payload: Scalar,
        errors: ?ErrorSet,
        // The carrier alone cannot distinguish two packed declarations.
        packed_decl: ?StructFields.Declaration = null,

        pub fn samePayload(a: ErrorScalar, b: ErrorScalar) bool {
            return std.meta.eql(a.payload, b.payload) and std.meta.eql(a.packed_decl, b.packed_decl);
        }
    };

    pub const Single = struct {
        child: Element,
        writable: bool,
        // For *[const] *[const] Record, writable controls the slot alone.
        inner_const: bool,
        is_volatile: bool,
        allow_zero: bool,
        alignment: ?std.mem.Alignment,
        array_len: ?u32,
        array_sentinel: ?u64 = null,

        pub fn scalar(child: Scalar, passing: pointer.Passing) Single {
            return init(.{ .scalar = child }, passing);
        }

        pub fn init(child: Element, passing: pointer.Passing) Single {
            assert(passing.isSingle());
            return .{ .child = child, .writable = passing.writableSingle(), .inner_const = false, .is_volatile = passing.isVolatile(), .allow_zero = passing.allowZero(), .alignment = null, .array_len = null };
        }

        pub fn typeValue(ptr: Single) TypeValue {
            if (ptr.child == .packed_record) return .{ .packed_pointer = .{
                .child = ptr.child.packed_record,
                .passing = .forSingle(ptr.writable, false),
                .alignment = ptr.alignment,
            } };
            if (ptr.array_len) |len| return .{ .array_pointer = .{
                .ty = .{ .elem = ptr.child.scalar, .len = len },
                .mode = if (ptr.writable) .writable else .read_only,
                .alignment = ptr.alignment,
                .allow_zero = ptr.allow_zero,
                .sentinel = ptr.array_sentinel,
            } };
            return .{ .single_pointer = .{
                .child = switch (ptr.child) {
                    .address => |a| .{ .address = a },
                    .incomplete => |id| .{ .incomplete = id },
                    else => .{ .scalar = ptr.child.scalar },
                },
                .writable = ptr.writable,
                .is_volatile = ptr.is_volatile,
                .allow_zero = ptr.allow_zero,
                .optional = false,
                .alignment = ptr.alignment,
            } };
        }
    };
    pub const OptionalSingle = struct {
        child: Element,
        passing: pointer.Passing,
        alignment: ?std.mem.Alignment = null,
        sentinel_bits: u64 = 0,
        nested: bool,
        // The union a pointee with captures specializes. Its declaration in
        // `child` fits every instance. Only Sema reads this.
        instance: ?*const Instance = null,

        pub const Instance = opaque {};

        pub fn sentinel(ty: OptionalSingle) ?u64 {
            return if (ty.passing.terminated()) ty.sentinel_bits else null;
        }

        pub fn rowTarget(ty: OptionalSingle) !Slice {
            if (!ty.passing.isSingle() or ty.passing.isVolatile() or ty.tagged()) return error.UnsupportedSignature;
            return .{
                .elem = ty.child.row.element(),
                .passing = if (ty.writable()) .mutable_array else .const_array,
                .alignment = ty.alignment,
                .sentinel_bits = ty.child.row.sentinel,
            };
        }

        pub fn manyInfo(ty: OptionalSingle) !pointer.Info {
            var info = try pointer.Info.fromPassing(ty.child.scalar.integer, ty.passing, ty.alignment);
            info.sentinel = ty.sentinel();
            return info;
        }

        pub fn recordPointer(record: *const Record, mutable: bool) OptionalSingle {
            return .{ .child = .{ .record = record }, .passing = .forSingle(mutable, false), .nested = false };
        }

        pub fn writable(ty: OptionalSingle) bool {
            return ty.passing.writableAddress();
        }

        pub fn tagged(ty: OptionalSingle) bool {
            return ty.passing.optionalTagged(ty.nested);
        }

        fn cResult(ty: OptionalSingle) bool {
            // Only the address crosses the boundary, never the pointee's layout.
            return !ty.tagged() and (ty.passing.isMany() or ty.passing.isSingle());
        }

        pub fn layout(ty: OptionalSingle) Layout {
            return .{ .size = if (ty.tagged()) 16 else 8, .alignment = 8 };
        }
    };
    pub const Slice = struct {
        elem: Element,
        passing: pointer.Passing,
        is_volatile: bool = false,
        alignment: ?std.mem.Alignment = null,
        sentinel_bits: ?u64 = null,

        pub fn volatileInteger(int: Int, writable: bool) !Slice {
            if (int.isWordPair() or int.bits() == 0) return error.UnsupportedSignature;
            return .{ .elem = .{ .scalar = .{ .integer = int } }, .passing = .forSlice(!writable, false), .is_volatile = true };
        }

        pub fn optionalMany(ptr: pointer.Info, is_const: bool, end: ?u64) !Slice {
            if (ptr.attrs.alignment != null or (ptr.sentinel orelse 0) != 0) return error.UnsupportedSignature;
            return .{
                .elem = .{ .address = .{ .child = .{ .integer = ptr.child }, .passing = ptr.passing(), .optional = true } },
                .passing = pointer.Passing.forSlice(is_const, end != null),
                .sentinel_bits = end,
            };
        }

        pub fn sentinel(ty: Slice) ?u64 {
            if (ty.sentinel_bits) |bits| return bits;
            if (!ty.passing.terminated()) return null;
            // Optional slices terminate in packed null, not present zero.
            return @intFromBool(ty.elem == .scalar and ty.elem.scalar == .optional);
        }
    };

    pub fn arrayPointer(ty: FixedArray, mode: generic.Array.Mode) Single {
        assert(mode != .value);
        var ptr = Single.scalar(ty.elem, if (mode == .writable) .writable else .read_only);
        ptr.array_len = ty.len;
        return ptr;
    }

    pub fn borrowsScalar(r: Result) bool {
        if (r.slicePayload()) |slice| return slice.passing.isC();
        if (r.recordPayload()) |record| return record.hasBorrow(.scalar_pointer);
        if (r.taggedPayload()) |tagged| return tagged.mayBorrowPointer();
        return r == .single or r == .error_single or r == .optional_single or r == .error_optional_single;
    }

    pub fn singlePayload(r: Result) ?Single {
        return switch (r) {
            .single => |ty| ty,
            .error_single => |ty| ty.payload,
            else => null,
        };
    }

    pub fn descriptorPayload(r: Result) ?Element.Slice {
        if (r == .descriptor_ptr) return r.descriptor_ptr;
        if (r != .error_single) return null;
        const ptr = r.error_single.payload;
        return if (ptr.array_len == null and ptr.child == .slice) ptr.child.slice else null;
    }

    fn optionalDescriptor(child: Element.Slice) Result {
        return .{ .optional_single = .{ .child = .{ .slice = child }, .passing = .writable, .nested = false } };
    }

    fn optionalScalar(child: Scalar) !Result {
        // The result carries the outer status separately from the packed inner optional.
        if (child == .optional and child.optional == .integer) {
            _ = try optionalScalarElement(child.optional);
            return .{ .scalar = .{ .optional = .{ .optional_integer = child.optional.integer } } };
        }
        return .{ .scalar = .{ .optional = try Payload.fromScalar(child) } };
    }

    pub fn fromSlice(ptr: pointer.Info) Result {
        assert(ptr.size == .slice or ptr.size == .c);
        return .{ .slice = .{ .elem = .{ .scalar = .{ .integer = ptr.child } }, .passing = ptr.passing(), .alignment = ptr.attrs.alignment, .sentinel_bits = ptr.sentinel } };
    }

    pub fn recordPayload(r: Result) ?*const Record {
        return switch (r) {
            .record, .optional_record => |ty| ty,
            .error_record => |ty| ty.payload,
            else => null,
        };
    }

    pub fn hasOptionalSlice(r: Result) bool {
        return r == .optional_slice or (r == .error_slice and r.error_slice.optional);
    }

    pub fn slicePayload(r: Result) ?Slice {
        return switch (r) {
            .slice, .optional_slice => |ty| ty,
            .error_slice => |ty| ty.payload,
            else => null,
        };
    }

    pub fn fallible(r: Result) bool {
        return r == .error_void or r == .error_never or r.hasErrorPayload();
    }

    pub fn hasErrorPayload(r: Result) bool {
        if (r == .error_comptime) return true;
        if (r == .error_array) return r.error_array.wrapper != .optional_union;
        return r == .error_scalar or r == .error_wide or r == .error_vector or r == .error_single or r == .error_optional_single or r == .error_slice or r == .error_record or r == .error_tagged;
    }

    pub fn emptyErrors(r: Result) bool {
        const set = r.errors() orelse return false;
        return set.members.len == 0;
    }

    pub const ArrayPayload = struct {
        elem: Element,
        len: u32,
        sentinel: ?u64 = null,
        optional: bool = false,
        // [N]?Record has one presence byte per element, unlike ?[N]Record.
        optional_elements: bool = false,

        pub fn fixed(a: FixedArray) ArrayPayload {
            return .{ .elem = a.element(), .len = a.len };
        }

        fn vectors(v: Vector, len: u32) !ArrayPayload {
            _ = try v.storageLane();
            _ = try (try v.layout()).array(len);
            return .{ .elem = .{ .vector = v }, .len = len };
        }

        pub fn same(a: ArrayPayload, b: ArrayPayload) bool {
            return a.optional == b.optional and a.optional_elements == b.optional_elements and a.len == b.len and a.sentinel == b.sentinel and a.elem.same(b.elem);
        }

        fn layout(a: ArrayPayload) Layout {
            const count = Array.storageCount(a.len, a.sentinel) catch unreachable;
            const stride = if (a.optional_elements) a.elem.layout().withPresence(true) catch unreachable else a.elem.layout();
            return stride.array(count) catch unreachable;
        }
    };

    pub fn arrayPayload(r: Result) ?ArrayPayload {
        return switch (r) {
            .array => |a| a,
            .error_array => |a| a.payload,
            // Private vector snapshots contain logical lanes, not ABI padding.
            .error_vector => |v| .{ .elem = v.payload.snapshotElement() catch unreachable, .len = v.payload.len },
            else => null,
        };
    }

    pub fn taggedPayload(r: Result) ?*const Record.Tagged {
        return switch (r) {
            .tagged, .optional_tagged => |t| t,
            .error_tagged => |t| t.payload,
            else => null,
        };
    }

    pub fn setCallbackErrors(r: *Result, set: ?ErrorSet) bool {
        switch (r.*) {
            inline .error_scalar, .error_single, .error_optional_single, .error_wide, .error_slice, .error_record, .error_array, .error_vector, .error_tagged => |*payload| payload.errors = set,
            .error_void => r.error_void = set,
            .error_never => r.error_never = set,
            .bare_error => r.bare_error = set,
            else => return false,
        }
        return true;
    }

    pub fn errors(r: Result) ?ErrorSet {
        return switch (r) {
            .error_comptime => |ty| ty.errors,
            .error_scalar, .optional_union => |ty| ty.errors,
            .error_wide => |ty| ty.errors,
            .error_vector => |ty| ty.errors,
            .error_single => |ty| ty.errors,
            .error_optional_single => |ty| ty.errors,
            .error_slice => |ty| ty.errors,
            .error_record => |ty| ty.errors,
            .error_array => |ty| ty.errors,
            .error_tagged => |ty| ty.errors,
            .error_void, .error_never, .bare_error, .optional_error => |set| set,
            else => null,
        };
    }

    // Forwarding a stored payload cannot perform the lane conversions
    // allowed for a standalone value. Error sets are checked separately.
    pub fn sameSequencePayload(a: Result, b: Result) bool {
        return switch (a) {
            .error_vector => |v| b == .error_vector and v.optional == b.error_vector.optional and std.meta.eql(v.payload, b.error_vector.payload),
            .error_array => |v| b == .error_array and v.wrapper == b.error_array.wrapper and v.payload.same(b.error_array.payload),
            else => false,
        };
    }

    pub fn same(a: Result, b: Result) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        if (a == .scalar) return std.meta.eql(a.scalar, b.scalar);
        if (a == .wide) return a.wide == b.wide;
        if (a == .extended) return a.extended == b.extended;
        if (a == .optional_wide) return std.meta.eql(a.optional_wide, b.optional_wide);
        if (a == .error_wide and !std.meta.eql(a.error_wide.payload, b.error_wide.payload)) return false;
        if ((a == .error_vector or a == .error_array) and !a.sameSequencePayload(b)) return false;
        if (a == .array) return a.array.same(b.array);
        if (a == .error_record and !a.error_record.wrapper.same(b.error_record.wrapper)) return false;
        if (a == .error_tagged and a.error_tagged.optional != b.error_tagged.optional) return false;
        if (a.singlePayload()) |ty| if (!std.meta.eql(ty, b.singlePayload().?)) return false;
        if (a == .descriptor_ptr) return std.meta.eql(a.descriptor_ptr, b.descriptor_ptr);
        if (a == .const_record_ptr) return a.const_record_ptr.same(b.const_record_ptr);
        if (a == .optional_single) return std.meta.eql(a.optional_single, b.optional_single);
        if (a == .callback) return a.callback.eql(b.callback);
        if (a == .optional_callback) return a.optional_callback.eql(b.optional_callback);
        if (a == .error_optional_single and !std.meta.eql(a.error_optional_single.payload, b.error_optional_single.payload)) return false;
        if (a.recordPayload()) |record| if (!record.same(b.recordPayload().?)) return false;
        if (a.slicePayload()) |x| {
            const y = b.slicePayload().?;
            if (a.hasOptionalSlice() != b.hasOptionalSlice()) return false;
            if (x.passing != y.passing or x.is_volatile != y.is_volatile or x.alignment != y.alignment or x.sentinel() != y.sentinel() or !x.elem.same(y.elem)) return false;
        }
        if (a == .error_scalar and !a.error_scalar.samePayload(b.error_scalar)) return false;
        if (a == .optional_union and !a.optional_union.samePayload(b.optional_union)) return false;
        if (a.taggedPayload()) |t| if (!Record.FieldType.same(.{ .tagged = t }, .{ .tagged = b.taggedPayload().? })) return false;
        const x = a.errors() orelse return b.errors() == null;
        const y = b.errors() orelse return false;
        return x.members.len == y.members.len and x.missing(y) == null;
    }

    pub fn wideOptional(r: Result) bool {
        return r == .scalar and r.scalar.wideOptional();
    }

    pub fn errorIdentityInSlot(r: Result) bool {
        return (r == .error_single or r == .error_tagged) and r.errors() == null;
    }

    // Private calls take a final pointer to caller-owned storage for
    // the part of the result that cannot fit in the return register.
    pub fn indirectLayout(r: Result) ?Layout {
        if (r == .optional_single and r.optional_single.tagged()) return .{ .size = 8, .alignment = 8 };
        if (r.wideOptional()) return .{ .size = 1, .alignment = 1 };
        if (r == .record and r.record.fields.len == 0) return null;
        if (r.recordPayload()) |record| return record.layout;
        return switch (r) {
            .wide => |int| .{ .size = if (int.isWordPair()) 8 else wordBytes(int), .alignment = 8 },
            .extended => .{ .size = 8, .alignment = 8 }, // high word
            .optional_wide => |payload| .{ .size = @intCast(payload.child().indirectStride()), .alignment = 8 },
            .error_wide => |e| .{ .size = @intCast(e.payload.child().indirectStride()), .alignment = 8 },
            .error_single => .{ .size = 8, .alignment = 8 },
            .error_optional_single => |ty| ty.payload.layout(),
            .array => |a| a.layout(),
            .error_array, .error_vector => r.arrayPayload().?.layout(),
            .slice, .optional_slice => |ty| if (ty.passing.isMany()) null else .{ .size = 8, .alignment = 8 }, // length
            .error_slice => |ty| .{ .size = if (ty.payload.passing.isMany()) 8 else 16, .alignment = 8 },
            .tagged, .optional_tagged => |ty| ty.layout,
            // An inferred producer can be called through a closed callback.
            // Both signatures must reserve room for the failure identity.
            .error_tagged => |ty| .{
                .size = @max(8, ty.payload.layout.size),
                .alignment = @max(8, ty.payload.layout.alignment),
            },
            // The private error return passes the SSA carrier, not a Zig object.
            .error_scalar => |ty| if (ty.payload.wideOptional()) .{ .size = 16, .alignment = 8 } else if (ty.payload.storage() == .qword) .{ .size = 8, .alignment = 8 } else null,
            else => null,
        };
    }

    pub fn errorVector(payload: Vector, set: ?ErrorSet) !Result {
        _ = try payload.snapshotElement();
        return .{ .error_vector = .{ .payload = payload, .errors = set } };
    }

    pub fn errorScalar(payload: Scalar, set: ?ErrorSet) !Result {
        if (payload == .optional) return error.UnsupportedSignature;
        return .{ .error_scalar = .{ .payload = payload, .errors = set } };
    }

    pub fn storage(r: Result) ir.Width {
        return switch (r) {
            .never, .plain_void, .bare_status, .error_void, .error_never, .error_comptime, .optional_wide, .error_wide, .error_single, .error_optional_single, .error_slice => .byte,
            .error_tagged => |t| if (t.optional) .qword else .byte,
            .error_vector => |v| if (v.optional) .qword else .byte,
            .error_record => |rty| if (rty.wrapper == .plain) .byte else .qword,
            .error_array => |a| if (a.wrapper == .plain) .byte else .qword,
            .scalar => |ty| ty.storage(),
            // Records, unions and arrays return the caller's address, slices the borrowed pointer.
            // An absent optional returns zero without initializing the payload.
            .wide, .extended, .record, .tagged, .optional_tagged, .optional_record, .const_record_ptr, .array, .slice, .optional_slice, .single, .optional_single, .callback, .optional_callback, .descriptor_ptr, .bare_error, .optional_error, .optional_union => .qword,
            // Only narrow payloads fit above the low status byte.
            .error_scalar => if (r.indirectLayout() != null) .byte else .qword,
        };
    }
};

pub fn wordBytes(int: Int) u32 {
    return @divCeil(@as(u32, int.bits()), 64) * 8;
}

pub const Lane = union(enum) {
    ref: Inst.Ref,
    small: Int,
    layout_int: Int,
    single_pointer: TypeValue.SinglePointer,
    pointer: pointer.Info,

    pub fn isPointer(lane: Lane) bool {
        return lane == .single_pointer or lane == .pointer;
    }

    pub fn child(lane: Lane) TypeValue {
        return switch (lane) {
            inline else => |value, kind| @unionInit(TypeValue, @tagName(kind), value),
        };
    }

    pub fn bits(lane: Lane) !u16 {
        return switch (lane) {
            .single_pointer, .pointer => 64,
            .small, .layout_int => |int| int.bits(),
            .ref => |ref| switch (ref) {
                .bool_type => 1,
                .f16_type => 16,
                .f32_type => 32,
                .f64_type => 64,
                .f80_type, .c_longdouble_type => 80,
                .f128_type => 128,
                else => (try intType(ref)).bits(),
            },
        };
    }
};

pub const Vector = struct {
    len: u32,
    lane: Lane,

    // Pointer children cannot embed Lane, which can itself contain a pointer.
    pub const Numeric = struct {
        len: u32,
        lane: Scalar,

        pub fn expand(v: Numeric) Vector {
            return .{ .len = v.len, .lane = switch (v.lane) {
                .integer => |int| if (intRef(int)) |ref| .{ .ref = ref } else |_| .{ .small = int },
                .float => |width| .{ .ref = switch (width) {
                    .word => .f16_type,
                    .dword => .f32_type,
                    .qword => .f64_type,
                    .byte => unreachable,
                } },
                else => unreachable,
            } };
        }
    };

    // Bound SSA expansion independently of the source-controlled branch quota.
    pub const max_lanes = 256;

    pub fn indirect(v: Vector) bool {
        return v.len != 0 and (v.lane.isPointer() or v.lane == .layout_int or v.lane.child().is(.bool_type) or v.lane.child().extendedFloat());
    }

    pub fn layout(v: Vector) !Layout {
        return Layout.vector(v.len, if (v.lane.child().is(.bool_type)) .boolean else .{ .numeric = try v.lane.bits() });
    }

    pub fn snapshotElement(v: Vector) !Element {
        if (v.len > max_lanes) return error.UnsupportedSignature;
        if (v.lane == .single_pointer) return .{ .address = try v.lane.single_pointer.addressElement() };
        if (v.lane.child().is(.bool_type)) return .{ .scalar = .boolean };
        if (v.len == 0) return .{ .scalar = try v.lane.child().scalar() };
        return .{ .scalar = try v.storageLane() };
    }

    // Parameters and array elements need addressable lanes. Bool vectors pack bits.
    pub fn storageLane(v: Vector) !Scalar {
        const lane = try v.lane.child().scalar();
        if (lane != .integer and lane != .float) return error.UnsupportedSignature;
        if (v.len == 0 or v.len > max_lanes or lane.zeroBit() or try v.lane.bits() > 64) return error.UnsupportedSignature;
        return lane;
    }
};

pub fn literalVector(p: *const Program, i: Inst.Index) !Vector {
    const args = p.storeOperands(i);
    const len = std.math.cast(u32, try p.integer(args.lhs)) orelse return error.UnsupportedSignature;
    return .{ .len = len, .lane = try p.typeValue(args.rhs).vectorLane() };
}

fn parameterVector(p: *const Program, i: Inst.Index, resolver: anytype) !Vector {
    if (@TypeOf(resolver) == @TypeOf(null)) return p.literalVector(i);
    const args = p.storeOperands(i);
    const dim = args.lhs.toIndex() orelse return p.literalVector(i);
    if (!p.namedSignatureType(dim)) return p.literalVector(i);
    const len = std.math.cast(u32, try resolver.namedDimension(args.lhs)) orelse return error.UnsupportedSignature;
    return .{ .len = len, .lane = try p.typeValue(args.rhs).vectorLane() };
}

const CallbackType = struct { sig: *const Signature, symbol: ?[]const u8 = null };

// A padded integer or vector may be an instruction in the caller.
// Keep its identity, never that file's instruction index, across replay.
pub const TypeValue = union(enum) {
    ref: Inst.Ref,
    // Tuple fields keep their nominal identity within this file revision.
    tuple_enum: *const Enum,
    tuple_error_set: error_sets.Set,
    tuple_callback: CallbackType,
    tuple_prototype: *const Argument.FrozenPrototype,
    nested_struct: *const StructFields,
    tuple_record: struct {
        file: []const u8,
        inst: Inst.Index,
        layout: ?Layout,
        factory: ?*const Factory = null,
        // The declaration alone cannot recover a specialized union's payloads.
        tagged: ?*const Record.Tagged = null,
    },
    tuple_optional_record: *const Record,
    tuple_record_slice: RecordSlice,
    tuple_pointer: struct { file: []const u8, inst: Inst.Index, mutable: bool, alignment: ?std.mem.Alignment, specialization: ?*const Argument.RecordType = null, enumeration: ?*const Enum = null },
    optional_comptime_int,
    // Reflection can inspect an optional without a runtime payload layout.
    optional_schema: struct { file: *const Files.File, owner: ?Inst.Index, child: Inst.Ref },
    optional: Payload,
    optional_wide: WideChild,
    small: Int,
    layout_int: Int,
    vector: Vector,
    pointer: pointer.Info,
    const_slice_table: @FieldType(Element.Slice, "child"),
    optional_slice: pointer.Info,
    optional_many: pointer.Info,
    many_address: Element.Address,
    single_pointer: SinglePointer,
    array: ArrayType,
    address_array: AddressArray,
    vector_array: VectorArray,
    enum_row: @FieldType(Element, "enum_row"),
    record_array: struct { file: []const u8, inst: Inst.Index, len: u32, record: ?*const Record = null },
    array_pointer: ArrayInfo,
    packed_pointer: PackedPointer,

    pub const RecordSlice = struct {
        record: *const Record,
        mutable: bool,

        pub fn slice(r: RecordSlice) Result.Slice {
            return .{ .elem = .{ .record = r.record }, .passing = .forSlice(!r.mutable, false) };
        }

        pub fn sameType(a: RecordSlice, b: RecordSlice) bool {
            return a.mutable == b.mutable and a.record.sameType(b.record);
        }
    };

    pub const PackedPointer = struct {
        child: @FieldType(Element, "packed_record"),
        passing: pointer.Passing,
        alignment: ?std.mem.Alignment,

        pub fn slice(ptr: PackedPointer) Result.Slice {
            return .{ .elem = .{ .packed_record = ptr.child }, .passing = ptr.passing, .alignment = ptr.alignment };
        }
    };

    pub const VectorArray = struct {
        len: u32,
        inner: ?u32 = null,
        vector: Vector,

        pub fn element(a: VectorArray) Element {
            if (a.inner) |n| return .{ .vector_row = .{ .len = n, .vector = a.vector } };
            return .{ .vector = a.vector };
        }
    };

    const SinglePointer = struct {
        // An incomplete identity alone cannot name a factory specialization.
        // Keep the declaring file and instruction for frozen pointer arguments.
        child: union(enum) { scalar: Scalar, vector: Vector.Numeric, array: ArrayType, empty_tuple, type_value, pointer: pointer.Info, address: Element.Address, incomplete: ?*const Inst.Data, declared: StructFields.Declaration, factory: struct { identity: *const Inst.Data, scope: *const Enclosing } },
        writable: bool,
        is_volatile: bool,
        allow_zero: bool = false,
        optional: bool,
        alignment: ?std.mem.Alignment,

        pub fn address(ptr: SinglePointer) !Element.Address {
            if (ptr.optional) return error.UnsupportedSignature;
            return ptr.addressElement();
        }

        pub fn optionalSingle(ptr: SinglePointer) !?Result.OptionalSingle {
            if (!ptr.optional or (ptr.child != .scalar and ptr.child != .address and ptr.child != .incomplete)) return null;
            const a = try ptr.addressElement();
            return .{ .child = a.pointee(), .passing = a.passing, .nested = false };
        }

        // A slice of ?*T holds the same elements whether T was captured or
        // named, so both spellings need one element type.
        pub fn sliceElement(ptr: SinglePointer) !Element {
            const item = try ptr.addressElement();
            if (ptr.optional and ptr.child == .incomplete and ptr.child.incomplete == null)
                return .{ .scalar = .{ .optional_context = ptr.writable } };
            if (item.optional) if (item.identity) |id|
                return .{ .optional_address = .{ .identity = id, .passing = item.passing, .slot = false } };
            return .{ .address = item };
        }

        pub fn addressElement(ptr: SinglePointer) !Element.Address {
            if (ptr.is_volatile or ptr.allow_zero or ptr.alignment != null) return error.UnsupportedSignature;
            const passing: pointer.Passing = .forSingle(ptr.writable, false);
            return switch (ptr.child) {
                .address => |a| a.wrap(passing, ptr.optional),
                .vector => |v| .fromVector(v.expand(), passing, ptr.optional),
                .array => |a| .{ .child = a.ty.elem, .passing = passing, .optional = ptr.optional, .layers = 3, .sequence = .array, .len = a.ty.len, .sentinel = a.sentinel },
                .pointer => |p| if (p.size == .slice and p.sentinel == null and !p.attrs.is_volatile and !p.attrs.allow_zero and p.attrs.alignment == null)
                    .{ .child = .{ .integer = p.child }, .passing = passing, .optional = ptr.optional, .layers = 3, .sequence = if (p.attrs.is_const) .slice else .mutable_slice }
                else
                    error.UnsupportedSignature,
                .scalar => |s| .fromScalar(s, passing, ptr.optional),
                .declared => |d| .{ .child = null, .identity = &d.file.program.zir.instructions.items(.data)[@backingInt(d.inst)], .passing = passing, .optional = ptr.optional },
                .incomplete => |id| .{ .child = null, .identity = id, .passing = passing, .optional = ptr.optional },
                .factory => |f| .{ .child = null, .identity = f.identity, .passing = passing, .optional = ptr.optional },
                else => error.UnsupportedSignature,
            };
        }
    };

    pub const AddressArray = struct { len: u32, elem: Element.Address };

    pub const WideChild = union(enum) {
        layout_int: Int,
        ref: Inst.Ref,
        vector: Vector,
        array: ArrayType,

        pub fn child(ty: WideChild) TypeValue {
            return switch (ty) {
                inline else => |value, kind| @unionInit(TypeValue, @tagName(kind), value),
            };
        }
    };

    pub fn tupleRecord(record: *const Record) TypeValue {
        return .{ .tuple_record = .{ .file = record.file, .inst = record.inst, .layout = record.layout } };
    }

    pub fn nestedTuple(ty: TypeValue) ?*const Record {
        if (ty != .nested_struct or ty.nested_struct.* != .record) return null;
        return ty.nested_struct.record.ty;
    }

    pub fn vectorLane(ty: TypeValue) !Lane {
        if (ty == .pointer and ty.pointer.size == .slice) return error.UnsupportedSignature;
        if (ty == .single_pointer and ty.single_pointer.optional and ty.single_pointer.allow_zero) return error.UnsupportedSignature;
        const lane: Lane = switch (ty) {
            .const_slice_table, .optional_slice, .many_address => return error.UnsupportedSignature,
            .nested_struct, .tuple_enum, .tuple_error_set, .tuple_callback, .tuple_prototype, .tuple_record, .tuple_optional_record, .tuple_record_slice, .tuple_pointer, .array, .address_array, .vector_array, .enum_row, .record_array, .array_pointer, .packed_pointer, .vector, .optional_comptime_int, .optional_schema, .optional, .optional_wide, .optional_many => return error.UnsupportedSignature,
            inline else => |value, kind| @unionInit(Lane, @tagName(kind), value),
        };
        _ = try lane.bits();
        return lane;
    }

    pub fn is(ty: TypeValue, ref: Inst.Ref) bool {
        return ty == .ref and ty.ref == ref;
    }

    pub fn extendedFloat(ty: TypeValue) bool {
        return ty.is(.f80_type) or ty.is(.f128_type) or ty.is(.c_longdouble_type);
    }

    pub fn wordPair(ty: TypeValue) ?Int {
        return if (ty == .layout_int and ty.layout_int.isWordPair()) ty.layout_int else null;
    }

    pub fn indirectInt(ty: TypeValue) ?Int {
        return if (ty == .layout_int and ty.layout_int.bits() > 128) ty.layout_int else null;
    }

    // The private call representation is not the Zig memory layout.
    pub fn indirectStride(ty: TypeValue) usize {
        if (ty == .single_pointer or ty == .pointer) return 8;
        if (ty.is(.bool_type)) return 1;
        if (ty.extendedFloat()) return 16;
        if (ty == .ref) if (floatWidth(ty.ref)) |width| return @backingInt(width) / 8;
        return wordBytes(ty.layout_int);
    }

    pub fn singleton(ty: TypeValue) ?Argument.Singleton {
        if (ty.is(.null_type)) return .null;
        if (ty.is(.undefined_type)) return .undefined;
        return null;
    }

    pub fn checkBuiltin(ty: TypeValue) !void {
        assert(ty == .ref);
        if (ty.singleton() == null and !ty.is(.comptime_int_type) and !ty.is(.comptime_float_type) and !ty.is(.enum_literal_type) and !ty.is(.type_type) and !ty.is(.void_type) and !ty.is(.noreturn_type) and !ty.extendedFloat()) _ = try ty.scalar();
    }

    pub fn integer(ty: TypeValue) !Int {
        if (ty == .small) return ty.small;
        return if (ty == .ref) intType(ty.ref) else error.UnsupportedSignature;
    }

    pub fn valueScalar(ty: TypeValue) !Scalar {
        if (ty.wordPair()) |int| return .{ .integer = int };
        return ty.scalar();
    }

    pub fn scalar(ty: TypeValue) !Scalar {
        return switch (ty) {
            .ref => |ref| Scalar.fromElementRef(ref),
            .small => |int| .{ .integer = int },
            .optional => |payload| .{ .optional = payload },
            .const_slice_table, .optional_slice, .many_address => error.UnsupportedSignature,
            .single_pointer => |ptr| if (ptr.optional and ptr.child == .incomplete and ptr.child.incomplete == null and !ptr.is_volatile and !ptr.allow_zero and ptr.alignment == null)
                .{ .optional_context = ptr.writable }
            else
                error.UnsupportedSignature,
            .nested_struct, .tuple_enum, .tuple_error_set, .tuple_callback, .tuple_prototype, .tuple_record, .tuple_optional_record, .tuple_record_slice, .tuple_pointer, .pointer, .packed_pointer, .array, .address_array, .vector_array, .enum_row, .record_array, .array_pointer, .vector, .layout_int, .optional_comptime_int, .optional_schema, .optional_wide, .optional_many => error.UnsupportedSignature,
        };
    }
};

pub fn typeValue(p: *const Program, ref: Inst.Ref) TypeValue {
    if (ref == .none) return .{ .ref = ref };
    if (p.optionalComptimeInt(ref)) return .optional_comptime_int;
    if (ref == .u0_type) return .{ .small = zero_bit };
    if (p.countType(ref)) |int| return .{ .small = int };
    if (ref.toIndex()) |i| if (p.tag(i) == .int_type) {
        const t = p.data(i).int_type;
        return .{ .layout_int = Int.init(t.signedness, t.bit_count) catch return .{ .ref = ref } };
    };
    const bits: u16 = switch (ref) {
        .u80_type => 80,
        .u128_type, .i128_type => 128,
        .u256_type => 256,
        else => return .{ .ref = ref },
    };
    return .{ .layout_int = Int.init(if (ref == .i128_type) .signed else .unsigned, bits) catch unreachable };
}

/// Immutable fields in declaration order. Type fields belong to the current snapshot.
pub const Option = struct {
    name: []const u8,
    value: Value,

    pub const Value = union(enum) {
        declared: StructFields.Declaration,
        factory_type: *const Enclosing,
        null_type,
        boolean: bool,
        literal: wide_literal.Number,
        integer: struct { ty: Int, number: Int.Literal },
        tag: struct { file: []const u8, owner: []const u8, member: []const u8 },
        optional_tag: struct { file: []const u8, owner: []const u8, bits: ?u64 },
        byte_array: []const u8,
        bytes: []const u8,
        optional_bytes: ?[]const u8,
    };

    fn same(a: Option, b: Option) bool {
        if (!std.mem.eql(u8, a.name, b.name)) return false;
        return switch (a.value) {
            .literal => |n| b.value == .literal and n.order(b.value.literal) == .eq,
            .factory_type => |e| b.value == .factory_type and std.mem.eql(u8, e.prefix, b.value.factory_type.prefix),
            .tag => |t| b.value == .tag and std.mem.eql(u8, t.file, b.value.tag.file) and
                std.mem.eql(u8, t.owner, b.value.tag.owner) and std.mem.eql(u8, t.member, b.value.tag.member),
            .optional_tag => |t| b.value == .optional_tag and t.bits == b.value.optional_tag.bits and
                std.mem.eql(u8, t.file, b.value.optional_tag.file) and std.mem.eql(u8, t.owner, b.value.optional_tag.owner),
            .bytes => |v| b.value == .bytes and std.mem.eql(u8, v, b.value.bytes),
            .byte_array => |v| b.value == .byte_array and std.mem.eql(u8, v, b.value.byte_array),
            .optional_bytes => |v| b.value == .optional_bytes and sameBytes(v, b.value.optional_bytes),
            else => std.meta.eql(a.value, b.value),
        };
    }
};

fn sameBytes(a: ?[]const u8, b: ?[]const u8) bool {
    const bytes = a orelse return b == null;
    return std.mem.eql(u8, bytes, b orelse return false);
}

// Logical fields include void and comptime slots. Types survive @TypeOf's
// discarded IR, so fixed values must not contain instruction references.
pub const TupleField = struct {
    ty: TypeValue,
    fixed: ?Constant = null,

    pub const Constant = union(enum) {
        bits: Int.Literal,
        spill: wide_literal.Spill,
        bytes: []const u8,
        record: []const u64,
        type_value: TypeValue,
        function: *const Argument.Callback,

        pub fn eql(a: Constant, b: Constant) bool {
            return switch (a) {
                .function => |key| b == .function and key.same(b.function),
                .bits => |bits| b == .bits and bits == b.bits,
                .spill => |n| b == .spill and n.eql(b.spill),
                .bytes => |bytes| b == .bytes and std.mem.eql(u8, bytes, b.bytes),
                .record => |words| b == .record and std.mem.eql(u64, words, b.record),
                .type_value => |ty| b == .type_value and std.meta.eql(ty, b.type_value),
            };
        }
    };

    fn sameDefault(a: TupleField, b: TupleField) bool {
        const fixed = a.fixed orelse return b.fixed == null;
        return fixed.eql(b.fixed orelse return false);
    }

    fn sameType(a: TupleField, b: TupleField) bool {
        if (a.ty == .tuple_callback) return b.ty == .tuple_callback and a.ty.tuple_callback.sig.eql(b.ty.tuple_callback.sig);
        if (a.ty == .tuple_prototype) return b.ty == .tuple_prototype and std.mem.eql(u8, a.ty.tuple_prototype.symbol, b.ty.tuple_prototype.symbol);
        if (a.ty == .tuple_optional_record) return b.ty == .tuple_optional_record and a.ty.tuple_optional_record.sameType(b.ty.tuple_optional_record);
        if (a.ty == .tuple_record_slice) return b.ty == .tuple_record_slice and a.ty.tuple_record_slice.sameType(b.ty.tuple_record_slice);
        if (a.ty == .tuple_error_set) return b.ty == .tuple_error_set and a.ty.tuple_error_set.sameNames(b.ty.tuple_error_set);
        if (a.ty.nestedTuple()) |record| return record.sameType(b.ty.nestedTuple() orelse return false);
        return std.meta.eql(a.ty, b.ty);
    }

    pub fn same(a: []const TupleField, b: []const TupleField) bool {
        if (a.len != b.len) return false;
        for (a, b) |lhs, rhs| if (!lhs.sameType(rhs) or !lhs.sameDefault(rhs)) return false;
        return true;
    }

    pub fn arrayLike(fields: []const TupleField) bool {
        if (fields.len == 0) return true;
        for (fields[1..]) |field| if (!field.sameType(fields[0])) return false;
        return true;
    }

    pub fn layout(field: TupleField) !Layout {
        if (field.fixed != null or field.ty.is(.void_type) or (field.ty == .small and field.ty.small == zero_bit)) return .{ .size = 0, .alignment = 1 };
        if (field.ty.extendedFloat()) return Record.wide_layout;
        if (field.ty == .tuple_enum) return (Scalar{ .integer = field.ty.tuple_enum.tag }).layout();
        if (field.ty == .tuple_error_set) return ErrorSet.layout;
        if (field.ty.nestedTuple()) |record| return record.layout;
        if (field.ty == .tuple_record) return field.ty.tuple_record.layout orelse error.EmptyUnion;
        if (field.ty == .tuple_optional_record) return field.ty.tuple_optional_record.layout.withPresence(true);
        if (field.ty == .tuple_record_slice or (field.ty == .pointer and field.ty.pointer.size == .slice)) return .{ .size = 16, .alignment = 8 };
        if (field.ty == .pointer or field.ty == .single_pointer or field.ty == .array_pointer or field.ty == .tuple_pointer or field.ty == .tuple_callback or field.ty == .tuple_prototype) return .{ .size = 8, .alignment = 8 };
        return (try field.ty.scalar()).layout();
    }
};

/// The shape of an aggregate @TypeOf operand. Only a tuple that loses
/// comptime fields needs new storage, owned by the query's scratch arena.
pub const AggregatePeer = union(enum) {
    array: ArrayType,
    address_array: TypeValue.AddressArray,
    enum_array: struct { elem: *const Enum, len: u32, sentinel: ?u64 },
    slice_array: struct { elem: Element.Slice, len: u32, width: ?u32 = null },
    record_array: struct { elem: *const Record, len: u32 },
    vector: FixedArray,
    exact_vector: Vector,
    record: *const Record,
    tuple: []const TupleField,
    tuple_len: usize,

    pub fn resolve(operands: []const AggregatePeer, scratch: Allocator) !AggregatePeer {
        // An array supplies the element type even after unrelated tuples.
        // A vector takes precedence and reconciles all non-tuple lanes.
        var merged = operands[0];
        for (operands) |operand| {
            if (operand == .slice_array or operand == .enum_array) {
                for (operands) |peer| if (!std.meta.eql(operand, peer)) return error.TypeMismatch;
                return operand;
            }
            if (operand == .record_array) {
                const array = operand.record_array;
                for (operands) |peer| {
                    if (peer != .record_array or peer.record_array.len != array.len or !array.elem.sameType(peer.record_array.elem)) return error.TypeMismatch;
                }
                return operand;
            }
            if (operand == .address_array) {
                var array = operand.address_array;
                for (operands) |peer| {
                    if (peer != .address_array or peer.address_array.len != array.len) return error.TypeMismatch;
                    array.elem = try array.elem.peer(peer.address_array.elem);
                }
                return .{ .address_array = array };
            }
            if (operand == .exact_vector) {
                const v = operand.exact_vector;
                for (operands) |peer| switch (peer) {
                    .exact_vector => |other| if (!std.meta.eql(v, other)) return error.TypeMismatch,
                    .tuple => |fields| {
                        if (fields.len != v.len or !TupleField.arrayLike(fields)) return error.TypeMismatch;
                        if (v.lane == .single_pointer and v.lane.single_pointer.optional) {
                            if (fields.len != 0 and !fields[0].ty.is(.null_type)) return error.TypeMismatch;
                        } else if (!v.lane.child().extendedFloat()) return error.TypeMismatch;
                    },
                    else => return error.TypeMismatch,
                };
                return operand;
            }
            if (operand == .array or operand == .vector) merged = operand;
            if (operand == .vector) break;
        }
        if (merged == .vector or merged == .array) {
            const vector = merged == .vector;
            const len = if (vector) merged.vector.len else merged.array.ty.len;
            var vectors: scalar_peers.VectorPeers = .{};
            for (operands) |peer| {
                const shape = switch (peer) {
                    .record, .exact_vector, .address_array, .enum_array, .record_array, .slice_array => return error.TypeMismatch,
                    .tuple, .tuple_len => {
                        const count = if (peer == .tuple) peer.tuple.len else peer.tuple_len;
                        if (len != count) return error.TypeMismatch;
                        if (peer == .tuple and !TupleField.arrayLike(peer.tuple)) return error.TypeMismatch;
                        if (!vector) merged.array.sentinel = null;
                        continue;
                    },
                    .array => |a| a.ty,
                    .vector => |v| v,
                };
                if (vector) {
                    try vectors.add(shape.len, shape.elem.peer());
                } else {
                    if (!std.meta.eql(merged.array.ty, shape)) return error.TypeMismatch;
                    if (merged.array.sentinel != peer.array.sentinel) merged.array.sentinel = null;
                }
            }
            if (vector) merged.vector.elem = (try Scalar.fromPeers(vectors.lanes)).?;
            return merged;
        }
        if (merged == .record) {
            for (operands[1..]) |other| if (other != .record or !merged.record.sameType(other.record)) return error.TypeMismatch;
            return merged;
        }
        var same = true;
        for (operands) |other| {
            if (other == .record) return error.TypeMismatch;
            if (other == .tuple_len) return error.UnsupportedExpression;
            if (other.tuple.len != merged.tuple.len) return error.TypeMismatch;
            same = same and TupleField.same(merged.tuple, other.tuple);
        }
        if (same) return merged;
        const fields = try scratch.dupe(TupleField, merged.tuple);
        for (fields, 0..) |*field, i| {
            for (operands[1..]) |other| {
                if (!field.sameType(other.tuple[i])) {
                    field.* = try integerField(operands, i);
                    break;
                }
                if (!field.sameDefault(other.tuple[i])) field.fixed = null;
            }
        }
        return .{ .tuple = fields };
    }

    fn integerField(operands: []const AggregatePeer, index: usize) !TupleField {
        var peers: ScalarPeers = .empty;
        var resolved = operands[0].tuple[index];
        var common: ?Int.Literal = null;
        for (operands, 0..) |operand, i| {
            const field = operand.tuple[index];
            const int = if (field.ty.is(.comptime_int_type)) null else field.ty.integer() catch return error.TypeMismatch;
            const previous = peers.widest;
            try peers.add(if (int) |ty| .{ .integer = ty } else .int_literal, field.fixed != null);
            if (peers.widest != previous) resolved.ty = field.ty;
            // Compare mathematical values, not differently sized sign extensions.
            if (field.fixed) |fixed| if (fixed == .spill) return error.OutOfRange;
            const value = if (field.fixed) |fixed| if (int != null and int.?.signedness() == .signed)
                storageWidth(int.?).signedValue(@intCast(fixed.bits))
            else
                fixed.bits else null;
            if (i == 0) common = value else if (common != value) common = null;
        }
        const dest = (try peers.result()).integer;
        resolved.fixed = if (common != null and dest.fits(common.?)) .{ .bits = common.? & storageWidth(dest).mask() } else null;
        return resolved;
    }
};

pub const Anonymous = struct {
    labels: []const []const u8,
    fields: ?[]const TupleField = null,
    site: ?StructFields.Declaration = null,

    pub fn sameType(a: Anonymous, b: Anonymous) !bool {
        // The initializer fixes the names and order, but each evaluation
        // can infer different field types and comptime values.
        const lhs = a.site orelse return error.UnsupportedExpression;
        const rhs = b.site orelse return error.UnsupportedExpression;
        if (!std.meta.eql(lhs, rhs)) return false;
        return TupleField.same(a.fields orelse return error.UnsupportedExpression, b.fields orelse return error.UnsupportedExpression);
    }

    pub fn index(a: Anonymous, name: []const u8) !usize {
        return aggregate.Assignment.namedIndex(a.labels, name);
    }
};

// Names-only projections (including generic tuples) have no type identity.
pub const StructFields = union(enum) {
    tuple: struct {
        count: usize,
        fields: ?[]const TupleField = null,
        // Runtime arguments retain field types even when their comptime
        // defaults (and therefore tuple type identity) have been erased.
        types_only: ?[]const TupleField = null,
    },
    anonymous: Anonymous,
    record: struct { file: *const Files.File, ty: *const Record, symbol: ?[]const u8 = null },
    declared: Declaration,
    reified: *const Reified,

    pub fn recordIdentity(fields: StructFields) ?*const Record {
        return switch (fields) {
            .record => |r| r.ty,
            .reified => |r| if (r.storage == .record) r.storage.record else null,
            else => null,
        };
    }

    pub fn comptimeElement(fields: StructFields) ?Element {
        if (fields != .declared) return null;
        const d = fields.declared;
        if (d.schema().captures.len != 0 or !d.file.program.hasComptimeField(d.inst)) return null;
        return .{ .comptime_record = d };
    }

    pub const Reified = struct {
        site: Declaration,
        fields: []const Field,
        // Packed structs expose their integer carrier, never byte-addressed fields.
        storage: union(enum) { record: *const Record, backing: Int },

        pub const Field = struct {
            name: []const u8,
            ty: union(enum) { scalar: TypeValue, optional_enum: *const Enum, slice: pointer.Reflection, optional_slice: pointer.Reflection, record: *const Record, type_fields: *const Anonymous },
            alignment: ?std.mem.Alignment = null,
            default: ?Int.Literal = null,
            bytes_default: ?[]const u8 = null,
            // The type of an anonymous literal holds its comptime-known values.
            fixed: bool = false,
        };

        pub fn sameType(a: *const Reified, b: *const Reified) bool {
            if (a == b) return true;
            if (!std.meta.eql(a.site, b.site) or a.fields.len != b.fields.len) return false;
            for (a.fields, b.fields) |x, y| {
                if (!std.mem.eql(u8, x.name, y.name) or x.alignment != y.alignment or x.default != y.default or x.fixed != y.fixed) return false;
                if (x.bytes_default) |bytes| {
                    if (!std.mem.eql(u8, bytes, y.bytes_default orelse return false)) return false;
                } else if (y.bytes_default != null) return false;
                if (x.ty == .type_fields) {
                    if (y.ty != .type_fields or !(x.ty.type_fields.sameType(y.ty.type_fields.*) catch false)) return false;
                } else if (x.ty == .optional_enum) {
                    if (y.ty != .optional_enum or !x.ty.optional_enum.sameType(y.ty.optional_enum)) return false;
                } else if (!std.meta.eql(x.ty, y.ty)) return false;
            }
            return true;
        }
    };

    pub const Declaration = struct {
        file: *const Files.File,
        inst: Inst.Index,
        packed_scope: ?*const Enclosing = null,

        pub fn schema(d: Declaration) Zir.UnwrappedStructDecl {
            return d.file.program.zir.getStructDecl(d.inst);
        }

        pub fn fieldName(d: Declaration, index: usize) []const u8 {
            return d.file.program.zir.nullTerminatedString(d.schema().field_names[index]);
        }
    };

    pub fn declaration(fields: StructFields) ?Declaration {
        return switch (fields) {
            .record => |r| .{ .file = r.file, .inst = r.ty.inst },
            .declared => |d| d,
            else => null,
        };
    }

    pub fn len(fields: StructFields) usize {
        return switch (fields) {
            .tuple => |t| t.count,
            .record, .declared => fields.declaration().?.schema().field_names.len,
            .anonymous => |a| a.labels.len,
            .reified => |r| r.fields.len,
        };
    }
};

pub const Enclosing = struct {
    // AstGen can fold captured constants into the method body.
    source: ?[]const u8,
    prefix: []const u8,
    owner: Inst.Index,
    local_record: ?*const Record = null,
    parent: ?Inst.Index = null,
    factory: ?*Factory,
    factory_file: ?*const Files.File = null,
    factory_parent: ?*const Enclosing = null,
    element_owner: ?*const Factory = null,

    pub fn container(e: Enclosing) names.Container {
        return .{ .owner = e.owner, .scope = if (e.factory) |f| f.scope else if (e.source == null) .file else .checked };
    }

    // A nested union's own name is declared in its parent.
    pub fn nestedUnionSelf(e: Enclosing, p: *const Program, name: []const u8) bool {
        const parent = e.parent orelse return false;
        if (e.source != null or e.factory != null or p.data(e.owner).extended.opcode != .union_decl) return false;
        const self = namespace.declaringName(&p.zir, p.zir.typeDecls(parent), e.owner) orelse return false;
        return std.mem.eql(u8, p.zir.nullTerminatedString(self), name);
    }

    pub fn capturedRecord(e: Enclosing, p: *const Program, slot: u16) !?*const Record {
        const captures = namespace.captures(&p.zir, e.owner);
        if (slot >= captures.len) return null;
        if (e.factory) |f| {
            const arg = try f.capture(p, slot);
            return if (arg == .record_type) arg.record_type.record else null;
        }
        const capture = captures[slot].unwrap();
        if (capture != .instruction) return null;
        return p.recordType(namespace.structIndex(&p.zir, capture.instruction.toRef()) orelse return null);
    }

    pub fn factoryMember(e: Enclosing, arena: Allocator, record: *const Record) !Argument.RecordType {
        if (e.factory != record.factory.?.parent) return error.UnsupportedSignature;
        return .{ .record = record, .symbol = try e.memberSymbol(arena, record.name) };
    }

    pub fn memberSymbol(e: Enclosing, arena: Allocator, name: []const u8) ![]const u8 {
        return arena.print(":member:{d}:{s}:{s}", .{ e.prefix.len, e.prefix, name });
    }

    pub fn siblingRecord(e: Enclosing, arena: Allocator, p: *const Program, idx: Inst.Index, platform: backend.Platform, resolver: anytype) !?Argument.RecordType {
        const first = p.zir.getDeclaration(idx);
        if (e.factory) |f| {
            const record = try f.memberRecordAt(arena, p, idx, .demand, resolver) orelse return null;
            const member = try e.factoryMember(arena, record);
            return member;
        }
        const decl = if (e.source != null and first.kind == .@"const" and first.type_body == null and first.linkage == .normal)
            try p.nestedAlias(.checked, p.zir.typeDecls(e.owner), first, platform)
        else
            first;
        const name = p.zir.nullTerminatedString(decl.name);
        const child = try Factory.structDecl(p, decl, .demand) orelse return null;
        if (std.mem.findScalar(u8, name, ':') != null) return error.UnsupportedName;
        const cache = p.local_records;
        if (e.parent != null and p.zir.getStructDecl(child).captures.len != 0 and !cache.types.contains(child)) {
            try cache.types.put(cache.arena, child, null);
            const record = try p.makeRecord(cache.arena, "", child, null, resolver);
            cache.types.getPtr(child).?.* = record;
        }
        // A switch can select another child on the next request. Replay
        // the local instruction, never a shared entry under the alias.
        if (first.value_body.?[0] != child) _ = try p.recordType(child);
        if (cache.types.get(child)) |r| {
            const record = r orelse return error.UnsupportedSignature;
            // A qualified use can cache the layout before a sibling needs
            // its symbol. Only file scopes already include the file path.
            if (record.name.len == 0) return .{
                .record = record,
                .symbol = if (e.source == null) try arena.print("{s}:{s}", .{ e.prefix, name }) else try arena.print("{s}:{s}:{s}", .{ p.file_path, e.prefix, name }),
            };
            return cache.nested.get(record.name);
        }
        const prefix = if (e.source != null) e.prefix else e.prefix[p.file_path.len + 1 ..];
        const ty = try p.nestedRecord(try cache.arena.print("{s}:{s}", .{ prefix, name }), child);
        return ty;
    }
};

pub const IntVector = struct {
    lane: Int,
    refs: []const ir.Ref,
    undefined_lanes: ?*const Mask = null,

    pub const Mask = std.bit_set.Static(Vector.max_lanes);
};
pub const Wide = struct { ty: Int, lo: ir.Ref, hi: ir.Ref };
// A splat stores one pair so expanding a call or mapping a unary operation
// does not emit the same two-word computation once per logical lane.
pub const WideVector = struct { len: u32, lanes: []const Wide };

// An inline argument borrows the caller's SSA pairs. Keep the source
// element type: f128 and u128 use the same carrier.
pub const PairLanes = struct { lane: Lane, lanes: []const Wide };

// A typed undefined argument has specialization identity but no readable bits.
pub const ScalarArgument = struct {
    ty: Scalar,
    value: union(enum) { undef, null_value, bits: u64 },

    pub fn integerBits(arg: ScalarArgument) !u64 {
        if (arg.ty != .integer) return error.TypeMismatch;
        return if (arg.value == .bits) arg.value.bits else error.Uninitialized;
    }
};

// These constants never occupy a runtime scalar slot.
pub const ExtendedFloat = union(enum) {
    binary80: f80,
    long_double: f80,
    binary128: f128,

    pub fn carrier(target: Inst.Ref) Int {
        return Int.init(.unsigned, if (target == .f128_type) 128 else 80) catch unreachable;
    }

    pub fn ref(x: ExtendedFloat) Inst.Ref {
        return switch (x) {
            .binary80 => .f80_type,
            .long_double => .c_longdouble_type,
            .binary128 => .f128_type,
        };
    }

    pub fn bits(x: ExtendedFloat) u128 {
        return switch (x) {
            .binary80, .long_double => |v| @as(u80, @bitCast(v)),
            .binary128 => |v| @bitCast(v),
        };
    }

    pub fn fromBits(ty: Inst.Ref, n: Int.Literal) ExtendedFloat {
        return switch (ty) {
            .f80_type => .{ .binary80 = @bitCast(@as(i80, @truncate(n))) },
            .c_longdouble_type => .{ .long_double = @bitCast(@as(i80, @truncate(n))) },
            .f128_type => .{ .binary128 = @bitCast(@as(i128, @truncate(n))) },
            else => unreachable,
        };
    }

    pub fn widen(x: ExtendedFloat) f128 {
        return switch (x) {
            inline else => |v| v,
        };
    }
};

/// Payload refs crossing a folded call still belong to the declaring file.
pub const UnionInfo = struct {
    tag: ?*const Enum,
    backing: ?Int,
    names: []const []const u8,
    alignments: []const ?std.mem.Alignment,
    file: *const Files.File,
    origin: union(enum) {
        declared: Inst.Index,
        reified: struct { layout: std.lang.Type.ContainerLayout, node: Ast.Node.Index },
    },
    types: []const Inst.Ref,
    payload_owners: []const PayloadOwner,

    pub const Frozen = struct {
        info: UnionInfo,
        owner: Inst.Index,
        symbol: []const u8,
        tag_only: bool,
        comptime_payload: bool,
    };

    // File-local refs can collide. Reified declarations occupy a field
    // position, with generic_poison_type in types so operand probes see
    // no instruction and cannot decode a foreign ref in the union's file.
    pub const PayloadOwner = union(enum) {
        scope: ?names.Container,
        declared: StructFields.Declaration,
        specialized: Argument.RecordType,

        pub fn at(owners: []const PayloadOwner, index: usize) PayloadOwner {
            return if (owners.len == 0) .{ .scope = null } else owners[index];
        }
    };
};

pub const SourceLocation = struct {
    module: []const u8,
    file: []const u8,
    fn_name: []const u8,
    line: u32,
    column: u32,

    pub fn clone(loc: SourceLocation, arena: Allocator) !*const SourceLocation {
        const copy = try arena.create(SourceLocation);
        copy.* = loc;
        copy.module = try arena.dupe(u8, loc.module);
        copy.file = try arena.dupe(u8, loc.file);
        copy.fn_name = try arena.dupe(u8, loc.fn_name);
        return copy;
    }
};

// One entry per source parameter.
pub const Argument = union(enum) {
    pub const FrozenPrototype = struct {
        params: []const TypeValue,
        errors: ErrorSet,
        payload: *const UnionInfo.Frozen,
        symbol: []const u8,
    };

    fixed,
    // The only CPU value currently constructible is the compilation target.
    target_cpu,
    source_location: *const SourceLocation,
    type_arg: TypeValue,
    record_type: RecordType,
    type_address: RecordType,
    value_arg: ScalarArgument,
    union_arg: UnionArg,
    undef_arg: TypeValue,
    extended_float: ExtendedFloat,
    vector_arg: VectorArg,
    partial_vector: PartialVector,
    wide_int: WideInt,
    spill: Spill,
    void_value,
    singleton: Singleton,
    function: *const Callback,
    string: String,
    optional_bytes: ?[]const u8,
    record_slice: RecordSlice,
    frozen_records: *const FrozenRecords,
    function_table: []const FunctionField,
    // A T or present ?T with T an optional many pointer. The outer null is .singleton.
    many_payload: union(enum) { address: u64, literal: []const u8 },
    array_arg: struct { ty: FixedArray, bytes: []const u8 },
    vector_array_arg: struct { ty: TypeValue.VectorArray, bytes: []const u8 },
    enum_table: struct { param: usize, len: usize, bytes: []const u8 },
    captured_enum: struct { owner: []const u8, member: []const u8, unnamed: ?Int.Literal = null },
    tuple_layout: struct { layout: Layout, record: ?*const Record = null },
    options: struct { schema: []const u8, fields: []const Option, borrowed: bool = false },
    // Expanded tuple arguments borrow the caller's fields. A reference
    // additionally retains the address, even for a zero-bit tuple.
    inline_tuple: ?ir.Ref,
    inline_local,
    inline_struct: StructFields,
    inline_enum: *const Enum,
    // A factory captures the declaration. Expanded calls forwarding its
    // element type also need the payload layout resolved by that factory.
    inline_union: struct { file: *const Files.File, index: Inst.Index, storage: ?*const Element.UnionStorage = null, scope: ?Inst.Index = null },
    frozen_union: *const UnionInfo.Frozen,
    frozen_prototype: *const FrozenPrototype,
    union_slice_type: struct { file: *const Files.File, index: Inst.Index, optional: bool, alignment: ?std.mem.Alignment },
    factory_type: *const Enclosing,
    inferred_error_void: struct { file: *const Files.File, func: Inst.Index, decl: ?*const Files.Decl },
    explicit_error_void: ErrorSet,
    explicit_error_integer: struct { payload: Int, errors: ErrorSet },
    explicit_error_record: struct { symbol: []const u8, elem: *const Element.ErrorRecord },
    inline_callback_type: CallbackType,
    function_proto: Prototype,
    inline_error: struct { status: ir.Ref, names: *error_flow.Capture },
    inline_mask: ir.Ref,
    inline_optional: *const InlineOptional,
    inline_vector: union(enum) {
        empty: Vector,
        small: IntVector,
        boolean: []const ir.Ref,
        wide: WideVector,
        array: PairLanes,
        float: struct { width: ir.Width, refs: []const ir.Ref },
    },
    enum_arg: []const u8,
    unnamed_enum: Int.Literal,
    null_enum,
    tuple: []const Field,
    literal: Int.Literal,
    float_literal: u128,
    inferred: Scalar,
    inferred_extended: Inst.Ref,
    inferred_vector: Vector,
    inferred_record: InferredRecord,
    inferred_union: struct { file: *const Files.File, index: Inst.Index, scope: ?Inst.Index = null, passing: pointer.Passing = .value, alignment: ?std.mem.Alignment = null },
    record_pointer_type: InferredRecord,
    inferred_array: ArrayInfo,
    inferred_pointer: pointer.Info,
    inferred_single: Result.Single,
    inferred_packed_pointer: PackedPointer,

    // Only expanded calls need the wide payload. Keep it out of the
    // instance array retained for every specialized runtime function.
    pub const InlineOptional = struct { child: TypeValue, value: ?union(enum) { integer: wide_literal.Number, float: ExtendedFloat } };
    pub const InferredRecord = struct {
        ty: RecordType,
        passing: pointer.Passing,
        optional: bool,
        alignment: ?std.mem.Alignment = null,
        slice_rows: bool = false,

        pub fn element(r: InferredRecord) Element {
            if (r.slice_rows) return .{ .slice = .{ .child = .{ .record = r.ty.record }, .writable = false, .optional = false } };
            return .{ .record = r.ty.record };
        }
    };
    pub const Singleton = enum { null, undefined };
    pub const PackedPointer = struct { carrier: Int, child: Int, offset: u16, in_host: bool, alignment: ?std.mem.Alignment };
    pub const RecordType = struct { record: *const Record, symbol: []const u8 };
    pub const FunctionField = struct { name: []const u8, key: *const Callback };
    pub const FrozenRecords = struct { ty: RecordType, len: u32, table: constant_data.Table };
    pub const RecordSlice = struct { ty: RecordType, owner: Inst.Index, symbol: []const u8, len: usize };
    pub const String = struct {
        base: []const u8,
        start: usize,
        len: usize,
        captured_slice: enum { none, plain, sentinel } = .none,

        pub fn whole(bytes: []const u8) String {
            return .{ .base = bytes, .start = 0, .len = bytes.len };
        }

        pub fn view(str: String) []const u8 {
            return str.base[str.start..][0..str.len];
        }
    };
    // The named parameter fixes the nominal type. Keep the field name, not
    // its ordinal or storage bytes: even an extern union has an active field.
    pub const UnionArg = struct {
        member: []const u8,
        payload: union(enum) { empty, scalar: ScalarArgument, string: String, type_value: TypeValue, enum_arg: []const u8, nested: *const UnionArg },
        // A captured @This() refers to the union, not the returned namespace.
        self_owner: ?Inst.Index = null,

        fn same(a: UnionArg, b: UnionArg) bool {
            if (a.self_owner != b.self_owner or !std.mem.eql(u8, a.member, b.member)) return false;
            return switch (a.payload) {
                .nested => |child| b.payload == .nested and child.same(b.payload.nested.*),
                .enum_arg => |name| b.payload == .enum_arg and std.mem.eql(u8, name, b.payload.enum_arg),
                .string => |str| b.payload == .string and Argument.sameCapture(.{ .string = str }, .{ .string = b.payload.string }),
                else => std.meta.eql(a.payload, b.payload),
            };
        }
    };

    // Keep the declared type and mathematical value without an IR carrier.
    pub const WideInt = struct { ty: Int, number: Int.Literal };
    pub const Spill = struct { ty: ?Int, number: wide_literal.Spill };
    pub const VectorArg = struct { ty: Vector, lanes: []const wide_literal.Number };
    // Keep holes out of VectorArg: its arithmetic consumers require numbers.
    pub const PartialVector = struct {
        ty: Vector,
        lanes: []const ?wide_literal.Number,

        fn same(a: PartialVector, b: PartialVector) bool {
            if (!std.meta.eql(a.ty, b.ty)) return false;
            for (a.lanes, b.lanes) |x, y| {
                if ((x == null) != (y == null)) return false;
                if (x) |n| if (n.order(y.?) != .eq) return false;
            }
            return true;
        }

        fn clone(v: PartialVector, arena: Allocator) !PartialVector {
            const lanes = try arena.dupe(?wide_literal.Number, v.lanes);
            for (lanes) |*lane| if (lane.*) |*n| {
                if (n.* == .spill) n.spill = try n.spill.clone(arena);
            };
            return .{ .ty = v.ty, .lanes = lanes };
        }
    };
    pub const Field = union(CallLayout.Field) {
        void_value,
        literal: Int.Literal,
        runtime: Scalar,
        captured_error: ErrorSet,
        indirect: TypeValue,
        slice: pointer.Info,
        array_ptr: ArrayInfo,
        // The value belongs to the tuple's type, so it selects the
        // specialization and takes no argument word.
        constant: struct { ty: TypeValue, bits: Int.Literal },

        fn same(a: Field, b: Field) bool {
            if (a == .captured_error) return b == .captured_error and a.captured_error.explicit().sameNames(b.captured_error.explicit());
            return std.meta.eql(a, b);
        }
    };

    pub fn packedDeclaration(arg: Argument) bool {
        return arg == .inline_struct and arg.inline_struct == .declared and arg.inline_struct.declared.schema().layout == .@"packed";
    }

    // Only type and scalar arguments, so replay can copy the bindings
    // and re-read the returned member from this revision's ZIR.
    pub const Callback = struct {
        file: []const u8,
        name: []const u8,
        factory_args: ?[]const Argument,
        local: ?*const Enclosing,
        view: ?*const View = null,

        // The source still owns the body and comptime flags. Only the
        // exposed slots change when a generic function is coerced.
        pub const View = struct {
            // Null keeps the original slot, including its nominal identity.
            params: []const ?TypeValue,
            result: ?TypeValue,
            errors: ?error_sets.Set,

            fn same(a: View, b: View) bool {
                if (a.params.len != b.params.len or !std.meta.eql(a.result, b.result)) return false;
                for (a.params, b.params) |x, y| if (!std.meta.eql(x, y)) return false;
                if (a.errors) |set| return set.eql(b.errors orelse return false);
                return b.errors == null;
            }
        };

        pub fn same(x: *const Callback, y: *const Callback) bool {
            if (x.view) |view| {
                if (!view.same((y.view orelse return false).*)) return false;
            } else if (y.view != null) return false;
            if (!std.mem.eql(u8, x.file, y.file) or !std.mem.eql(u8, x.name, y.name)) return false;
            if (x.local != y.local) {
                const lhs = x.local orelse return false;
                const rhs = y.local orelse return false;
                // A file-level factory can be evaluated in different callers.
                // Its expansion prefix belongs to the caller, not the method.
                if (lhs.owner != rhs.owner or lhs.factory_parent != null or rhs.factory_parent != null) return false;
                const first = lhs.factory orelse return false;
                const second = rhs.factory orelse return false;
                if (first.origin != .file or second.origin != .file or first.origin.file != second.origin.file) return false;
                if (first.parent != null or second.parent != null or !first.sameNominal(second)) return false;
                if (first.args.len != second.args.len) return false;
                for (first.args, second.args) |l, r| if (!l.sameCapture(r)) return false;
            }
            const a = x.factory_args orelse return y.factory_args == null;
            const b = y.factory_args orelse return false;
            if (a.len != b.len) return false;
            for (a, b) |left, right| if (!left.sameCapture(right)) return false;
            return true;
        }
    };

    pub fn errorField(arg: Argument, arena: Allocator) !?@FieldType(Record.FieldType, "error_union") {
        const storage = switch (arg) {
            .explicit_error_integer => |i| try Layout.errorUnion((Scalar{ .integer = i.payload }).layout(), ErrorSet.layout),
            .explicit_error_record => |r| if (r.elem.payload.hasBorrow(.any)) return error.UnsupportedSignature else r.elem.storage,
            else => return null,
        };
        const is_int = arg == .explicit_error_integer;
        const errors = if (is_int) arg.explicit_error_integer.errors else arg.explicit_error_record.elem.errors;
        return .{
            .codes = try errors.fieldCodes(arena),
            .layout = storage.layout,
            .error_offset = storage.error_offset,
            .integer = if (is_int) arg.explicit_error_integer.payload else null,
            .record = if (is_int) null else arg.explicit_error_record.elem.payload,
        };
    }

    pub const Prototype = struct { file: *const Files.File, block: Inst.Index };

    pub fn sameCapture(a: Argument, b: Argument) bool {
        return switch (a) {
            .type_arg => |ty| blk: {
                if (b != .type_arg) return false;
                if (ty != .single_pointer or ty.single_pointer.child != .factory) return std.meta.eql(ty, b.type_arg);
                if (b.type_arg != .single_pointer or b.type_arg.single_pointer.child != .factory) return false;
                // Separate evaluations allocate fresh scopes for the same specialization.
                var ptr = b.type_arg.single_pointer;
                const scope = ty.single_pointer.child.factory.scope;
                if (!std.mem.eql(u8, scope.prefix, ptr.child.factory.scope.prefix)) return false;
                ptr.child.factory.scope = scope;
                break :blk std.meta.eql(ty.single_pointer, ptr);
            },
            .factory_type => |e| b == .factory_type and std.mem.eql(u8, e.prefix, b.factory_type.prefix),
            .inline_callback_type => |cb| b == .inline_callback_type and std.mem.eql(u8, cb.symbol orelse return false, b.inline_callback_type.symbol orelse return false),
            .inferred_error_void => |u| b == .inferred_error_void and u.file == b.inferred_error_void.file and u.func == b.inferred_error_void.func,
            .explicit_error_void => |set| b == .explicit_error_void and set.explicit().eql(b.explicit_error_void.explicit()),
            .explicit_error_integer => |i| b == .explicit_error_integer and i.payload == b.explicit_error_integer.payload and i.errors.explicit().eql(b.explicit_error_integer.errors.explicit()),
            .explicit_error_record => |r| b == .explicit_error_record and std.mem.eql(u8, r.symbol, b.explicit_error_record.symbol) and r.elem.errors.explicit().eql(b.explicit_error_record.elem.errors.explicit()),
            .string => |x| b == .string and x.captured_slice == b.string.captured_slice and x.start == b.string.start and x.len == b.string.len and std.mem.eql(u8, x.base, b.string.base),
            .optional_bytes => |x| b == .optional_bytes and sameBytes(x, b.optional_bytes),
            .record_slice => |x| b == .record_slice and x.len == b.record_slice.len and std.mem.eql(u8, x.symbol, b.record_slice.symbol) and std.mem.eql(u8, x.ty.symbol, b.record_slice.ty.symbol),
            .many_payload => |ptr| b == .many_payload and switch (ptr) {
                .literal => |str| b.many_payload == .literal and std.mem.eql(u8, str, b.many_payload.literal),
                .address => std.meta.eql(ptr, b.many_payload),
            },
            .source_location => |x| b == .source_location and x.line == b.source_location.line and x.column == b.source_location.column and
                std.mem.eql(u8, x.module, b.source_location.module) and std.mem.eql(u8, x.file, b.source_location.file) and std.mem.eql(u8, x.fn_name, b.source_location.fn_name),
            .partial_vector => |x| b == .partial_vector and x.same(b.partial_vector),
            .vector_arg => |x| blk: {
                if (b != .vector_arg or !std.meta.eql(x.ty, b.vector_arg.ty)) return false;
                for (x.lanes, b.vector_arg.lanes) |lhs, rhs| if (lhs.order(rhs) != .eq) return false;
                break :blk true;
            },
            .array_arg => |x| b == .array_arg and std.meta.eql(x.ty, b.array_arg.ty) and std.mem.eql(u8, x.bytes, b.array_arg.bytes),
            .vector_array_arg => |x| b == .vector_array_arg and std.meta.eql(x.ty, b.vector_array_arg.ty) and std.mem.eql(u8, x.bytes, b.vector_array_arg.bytes),
            .enum_table => |x| b == .enum_table and x.param == b.enum_table.param and x.len == b.enum_table.len and std.mem.eql(u8, x.bytes, b.enum_table.bytes),
            .enum_arg => b == .enum_arg and std.mem.eql(u8, a.enum_arg, b.enum_arg),
            .captured_enum => |t| b == .captured_enum and t.unnamed == b.captured_enum.unnamed and std.mem.eql(u8, t.owner, b.captured_enum.owner) and std.mem.eql(u8, t.member, b.captured_enum.member),
            .inline_enum => |e| b == .inline_enum and e.sameType(b.inline_enum),
            .frozen_union => |u| b == .frozen_union and std.mem.eql(u8, u.symbol, b.frozen_union.symbol),
            .frozen_prototype => |f| b == .frozen_prototype and std.mem.eql(u8, f.symbol, b.frozen_prototype.symbol),
            .union_slice_type => |u| b == .union_slice_type and std.meta.eql(u, b.union_slice_type),
            .union_arg => |u| b == .union_arg and u.same(b.union_arg),
            .inline_optional => |opt| b == .inline_optional and std.meta.eql(opt.*, b.inline_optional.*),
            .options => a.sameOptions(b),
            .function_table => |fields| blk: {
                if (b != .function_table or fields.len != b.function_table.len) return false;
                for (fields, b.function_table) |x, y| if (!std.mem.eql(u8, x.name, y.name) or !x.key.same(y.key)) return false;
                break :blk true;
            },
            .frozen_records => |x| blk: {
                if (b != .frozen_records) return false;
                const y = b.frozen_records;
                if (x.len != y.len or !std.mem.eql(u8, x.ty.symbol, y.ty.symbol) or !std.mem.eql(u8, x.table.bytes, y.table.bytes) or x.table.slots.len != y.table.slots.len) return false;
                for (x.table.slots, y.table.slots) |lhs, rhs| {
                    if (lhs.target == .evaluated) {
                        if (rhs.target != .evaluated or lhs.offset != rhs.offset or !std.mem.eql(u8, lhs.target.evaluated, rhs.target.evaluated)) return false;
                    } else if (!std.meta.eql(lhs, rhs)) return false;
                }
                break :blk true;
            },
            .function => a.sameFunction(b),
            .record_type, .type_address => a.sameRecordType(b),
            else => std.meta.eql(a, b),
        };
    }

    // Field layout can capture a declaration before its record exists.
    // The ZIR index is meaningful only within this snapshot, never in replay.
    fn declaresRecord(a: Argument, b: Argument) bool {
        const decl, const record = if (a == .inline_struct and a.inline_struct == .declared and b == .record_type)
            .{ a.inline_struct.declared, b.record_type.record }
        else if (a == .type_arg and a.type_arg == .optional_schema and b == .type_arg and b.type_arg == .tuple_optional_record)
            .{ Factory.optionalDeclaration(a.type_arg.optional_schema) catch return false, b.type_arg.tuple_optional_record }
        else
            return false;
        return record.factory == null and record.reified == null and record.inst == decl.inst and std.mem.eql(u8, record.file, decl.file.path);
    }

    fn sameRecordType(a: Argument, b: Argument) bool {
        if (a == .type_address) return b == .type_address and std.mem.eql(u8, a.type_address.symbol, b.type_address.symbol);
        if (b != .record_type) return false;
        if (std.mem.eql(u8, a.record_type.symbol, b.record_type.symbol)) return true;
        // Freezing replaces a call-site prefix with a specialization symbol.
        // Compare the enum capture itself across those two views.
        const x = a.record_type.record.factory orelse return false;
        const y = b.record_type.record.factory orelse return false;
        if (x.origin != .file or y.origin != .file or x.origin.file != y.origin.file) return false;
        // A wrapper's signature may retain declarations where the caller
        // captured their concrete record types. Check all arguments, not just layout.
        if (x.args.len != y.args.len) return false;
        for (x.args, y.args) |lhs, rhs| {
            if (lhs.declaresRecord(rhs) or rhs.declaresRecord(lhs)) return a.record_type.record.sameType(b.record_type.record);
        }
        if (x.owned_enums == y.owned_enums) return false;
        if (x.args.len != 1 or x.args[0] != .inline_enum or y.args.len != 1 or y.args[0] != .inline_enum) return false;
        return a.record_type.record.sameType(b.record_type.record);
    }

    fn sameFunction(a: Argument, b: Argument) bool {
        return b == .function and a.function.same(b.function);
    }

    fn sameOptions(a: Argument, b: Argument) bool {
        if (b != .options or a.options.fields.len != b.options.fields.len) return false;
        for (a.options.fields, b.options.fields) |x, y| if (!x.same(y)) return false;
        return true;
    }

    fn isLiteral(arg: Argument) bool {
        return arg == .literal or (arg == .spill and arg.spill.ty == null);
    }

    // A queued body outlives the caller's scratch arena, but not its files.
    // Preserve shared enum identities and borrow field names from the ZIR.
    pub fn forCall(arena: Allocator, args: []const Argument) ![]Argument {
        const copy = try arena.dupe(Argument, args);
        for (copy, 0..) |*arg, i| if (arg.* == .inline_enum) {
            const e = arg.inline_enum;
            if (!e.canQueue()) return error.UnsupportedSignature;
            for (copy[0..i]) |prev| {
                if (prev == .inline_enum and std.meta.eql(prev.inline_enum.key, e.key)) {
                    arg.* = prev;
                    break;
                }
            } else {
                const saved = try arena.create(Enum);
                saved.* = e.*;
                saved.fields = try e.fields.clone(arena);
                if (e.name) |name| saved.name = try arena.dupe(u8, name);
                arg.inline_enum = saved;
            }
        };
        return copy;
    }

    // Named records borrow their file; replay rebinds them in the new
    // snapshot. Local symbols and generated layouts borrow the evaluation arena.
    pub fn clone(arena: Allocator, args: []const Argument) ![]Argument {
        return cloneForQuery(arena, args, null);
    }

    pub fn cloneForQuery(arena: Allocator, args: []const Argument, owner: ?*const Program) ![]Argument {
        return cloneArgs(arena, args, owner, false);
    }

    pub fn cloneArgs(arena: Allocator, args: []const Argument, owner: ?*const Program, snapshot_factory: bool) ![]Argument {
        const copy = try arena.dupe(Argument, args);
        for (copy) |*arg| {
            if (arg.* == .inline_callback_type) return error.UnsupportedSignature;
            if (arg.* == .inline_enum or arg.* == .inline_union or arg.* == .frozen_union or arg.* == .frozen_prototype or arg.* == .union_slice_type or arg.* == .factory_type or arg.* == .explicit_error_record or arg.* == .inferred_union) return error.UnsupportedSignature;
            if (arg.* == .record_type and !arg.record_type.record.fileOwned()) {
                const r = arg.record_type.record;
                if (r.kind != .tuple or r.factory != null or r.reified != null or r.tuple_schema != null or r.literal.len != 0) return error.UnsupportedSignature;
                const fields = try arena.dupe(Record.Field, r.fields);
                for (fields) |*field| {
                    if (field.fixed or field.default_body != null or field.ty != .slice or field.ty.slice.elem != .scalar) return error.UnsupportedSignature;
                    field.name = try arena.dupe(u8, field.name);
                }
                const record = try arena.create(Record);
                record.* = r.*;
                record.file = try arena.dupe(u8, r.file);
                record.fields = fields;
                arg.record_type = .{ .record = record, .symbol = try arena.dupe(u8, arg.record_type.symbol) };
            }
            if (arg.* == .record_pointer_type and !arg.record_pointer_type.ty.record.fileOwned()) return error.UnsupportedSignature;
            if (arg.* == .inferred_record and !arg.inferred_record.ty.record.fileOwned()) {
                // A queued query may borrow a local layout cached by this file,
                // never one synthesized in the temporary evaluation graph.
                const p = owner orelse return error.UnsupportedSignature;
                const ty = &arg.inferred_record.ty;
                if ((p.local_records.types.get(ty.record.inst) orelse null) != ty.record) return error.UnsupportedSignature;
                ty.symbol = try arena.dupe(u8, ty.symbol);
            }
            if (arg.* == .spill) arg.spill.number = try arg.spill.number.clone(arena);
            if (arg.* == .partial_vector) arg.partial_vector = try arg.partial_vector.clone(arena);
            if (arg.* == .vector_arg) {
                const lanes = try arena.dupe(wide_literal.Number, arg.vector_arg.lanes);
                for (lanes) |*lane| if (lane.* == .spill) {
                    lane.spill = try lane.spill.clone(arena);
                };
                arg.vector_arg.lanes = lanes;
            }
            if (arg.* == .function) {
                // Local scopes and coerced slots belong to the original
                // analysis. Rebind them rather than replaying stale types.
                if (arg.function.view != null) return error.UnsupportedSignature;
                const local = if (arg.function.local) |scope| blk: {
                    if (!snapshot_factory or scope.source != null or scope.factory != null) return error.UnsupportedSignature;
                    const saved = try arena.create(Enclosing);
                    saved.* = .{ .source = null, .factory = null, .owner = scope.owner, .prefix = try arena.dupe(u8, scope.prefix) };
                    break :blk saved;
                } else null;
                const key = try arena.create(Callback);
                key.* = .{
                    .file = try arena.dupe(u8, arg.function.file),
                    .name = try arena.dupe(u8, arg.function.name),
                    .factory_args = if (arg.function.factory_args) |bindings| try cloneArgs(arena, bindings, owner, snapshot_factory) else null,
                    .local = local,
                };
                arg.function = key;
            }
            if (arg.* == .source_location) arg.source_location = try arg.source_location.clone(arena);
            if (arg.* == .string) arg.string.base = try arena.dupe(u8, arg.string.base);
            if (arg.* == .optional_bytes) if (arg.optional_bytes) |bytes| {
                arg.optional_bytes = try arena.dupe(u8, bytes);
            };
            if (arg.* == .record_slice) return error.UnsupportedSignature;
            if (arg.* == .many_payload and arg.many_payload == .literal) arg.many_payload.literal = try arena.dupe(u8, arg.many_payload.literal);
            if (arg.* == .array_arg) arg.array_arg.bytes = try arena.dupe(u8, arg.array_arg.bytes);
            if (arg.* == .vector_array_arg) arg.vector_array_arg.bytes = try arena.dupe(u8, arg.vector_array_arg.bytes);
            if (arg.* == .captured_enum) {
                arg.captured_enum.owner = try arena.dupe(u8, arg.captured_enum.owner);
                arg.captured_enum.member = try arena.dupe(u8, arg.captured_enum.member);
            }
            if (arg.* == .enum_arg) arg.enum_arg = try arena.dupe(u8, arg.enum_arg);
            if (arg.* == .explicit_error_void) try arg.explicit_error_void.copyMembers(arena);
            if (arg.* == .explicit_error_integer) try arg.explicit_error_integer.errors.copyMembers(arena);
            if (arg.* == .union_arg) {
                var u = &arg.union_arg;
                while (true) {
                    u.member = try arena.dupe(u8, u.member);
                    if (u.payload != .nested) break;
                    const child = try arena.create(UnionArg);
                    child.* = u.payload.nested.*;
                    u.payload.nested = child;
                    u = child;
                }
                if (u.payload == .enum_arg) u.payload.enum_arg = try arena.dupe(u8, u.payload.enum_arg);
                if (u.payload == .string) u.payload.string.base = try arena.dupe(u8, u.payload.string.base);
            }
            if (arg.* == .options) {
                arg.options.schema = try arena.dupe(u8, arg.options.schema);
                const fields = try arena.dupe(Option, arg.options.fields);
                for (fields) |*field| {
                    field.name = try arena.dupe(u8, field.name);
                    switch (field.value) {
                        .declared, .factory_type => return error.UnsupportedSignature,
                        .literal => |n| field.value.literal = try n.clone(arena),
                        .tag => |*t| {
                            t.file = try arena.dupe(u8, t.file);
                            t.owner = try arena.dupe(u8, t.owner);
                            t.member = try arena.dupe(u8, t.member);
                        },
                        .optional_tag => |*t| {
                            t.file = try arena.dupe(u8, t.file);
                            t.owner = try arena.dupe(u8, t.owner);
                        },
                        .bytes => |v| field.value.bytes = try arena.dupe(u8, v),
                        .byte_array => |v| field.value.byte_array = try arena.dupe(u8, v),
                        .optional_bytes => |v| if (v) |bytes| {
                            field.value.optional_bytes = try arena.dupe(u8, bytes);
                        },
                        else => {},
                    }
                }
                arg.options.fields = fields;
            }
            if (arg.* == .tuple) {
                const fields = try arena.dupe(Field, arg.tuple);
                for (fields) |*field| if (field.* == .captured_error) {
                    try field.captured_error.copyMembers(arena);
                };
                arg.tuple = fields;
            }
        }
        return copy;
    }
};

pub fn comptimeRecord(p: *const Program, ref: Inst.Ref, enclosing: ?Enclosing) bool {
    const i = ref.toIndex() orelse return false;
    if (p.tag(i) != .decl_val and !names.isThis(&p.zir, ref)) return generic.comptimeTuple(p.zir, i);
    return p.comptimeRecordOwner(ref, enclosing) != null;
}

pub fn comptimeRecordOwner(p: *const Program, ref: Inst.Ref, enclosing: ?Enclosing) ?Inst.Index {
    if (names.isThis(&p.zir, ref)) {
        const owner = (enclosing orelse return null).owner;
        return if (namespace.structIndex(&p.zir, owner.toRef()) != null and p.hasComptimeField(owner)) owner else null;
    }
    const name = p.declName(ref) catch return null;
    const decl = p.decls.get(name) orelse return null;
    const owner = if (p.thisAliasDecl(decl) catch return null) Inst.Index.main_struct_inst else p.recordDecl(decl) catch return null;
    return if (p.hasComptimeField(owner)) owner else null;
}

pub fn hasComptimeField(p: *const Program, owner: Inst.Index) bool {
    return p.comptimeFieldPath(owner, null) != 0;
}

pub fn comptimeFieldPath(p: *const Program, owner: Inst.Index, path: ?*FieldPath) usize {
    var remaining: usize = 1024;
    return p.findComptimeField(owner, path, 0, &remaining);
}

pub const FieldPath = [64]struct { owner: Inst.Index, index: usize, ty: Inst.Ref };

// Follow by-value fields only. Leave cycles and computed types to layout
// resolution. The caller can request the same path for diagnostic notes.
fn findComptimeField(p: *const Program, owner: Inst.Index, path: ?*FieldPath, depth: usize, remaining: *usize) usize {
    if (depth == @typeInfo(FieldPath).array.len or remaining.* == 0) return 0;
    remaining.* -= 1;
    var it = p.zir.getStructDecl(owner).iterateFields();
    while (it.next()) |field| {
        if (field.is_comptime) continue;
        var ty = p.result(field.type_body) catch continue;
        while (ty.toIndex()) |i| {
            if (p.tag(i) != .optional_type) break;
            ty = p.data(i).un_node.operand;
        }
        if (path) |out| out[depth] = .{ .owner = owner, .index = field.idx, .ty = ty };
        if (ty == .type_type or ty == .comptime_int_type or ty == .enum_literal_type or p.isPrototype(ty)) return depth + 1;
        if (ty.toIndex()) |i| if (p.tag(i) == .array_type and p.storeOperands(i).rhs == .type_type) return depth + 1;
        const decl = p.decls.get(p.declName(ty) catch continue) orelse continue;
        const child = p.recordDecl(decl) catch continue;
        const len = p.findComptimeField(child, path, depth + 1, remaining);
        if (len != 0) return len;
    }
    return 0;
}

pub fn callbackInitializer(p: *const Program, decl: Decl) !bool {
    if (decl.kind != .@"const" or decl.type_body != null) return false;
    const body = decl.value_body orelse return false;
    const ref = try p.result(body);
    if (p.tag(ref.toIndex() orelse return false) != .call) return false;
    const call = generic.directCall(p.zir, body[0 .. body.len - 1], ref, &.{}) catch return false;
    const target = p.decls.get(call.name) orelse return false;
    if (!p.isFunctionDecl(target)) return false;
    const info = p.zir.getFnInfo((try p.result(target.value_body.?)).toIndex().?);
    return info.ret_ty_body.len != 0 and p.isPrototype(try p.result(info.ret_ty_body));
}

fn isPrototype(p: *const Program, ref: Inst.Ref) bool {
    const block = ref.toIndex() orelse return false;
    if (p.tag(block) != .block_inline) return false;
    const proto = (p.result(p.blockBody(block)) catch return false).toIndex() orelse return false;
    return (p.tag(proto) == .func or p.tag(proto) == .func_fancy) and p.zir.getFnInfo(proto).body.len == 0;
}

// All signature probes share the lexical lookup (including misses), never
// the type computed from a specialization's arguments.
pub fn signatureMember(p: *const Program, scope: names.Container, ref: Inst.Ref) !?Inst.Index {
    const cache = p.local_records;
    const key: LocalRecords.SignatureMember = .{ .owner = scope.owner, .scope = scope.scope, .ref = ref };
    if (cache.signature_members.get(key)) |member| return member;
    const member = try names.findMember(&p.zir, scope.scope, p.zir.typeDecls(scope.owner), try p.declName(ref));
    try cache.signature_members.put(cache.arena, key, member);
    return member;
}

pub const PrototypeForm = enum { bare, optional };

fn parameterPrototype(p: *const Program, ref: Inst.Ref, enclosing: ?Enclosing) !?generic.Prototype {
    if (p.tag(ref.toIndex() orelse return null) != .decl_val) return null;
    if (enclosing) |scope| if (try p.signatureMember(scope.container(), ref)) |index|
        return p.prototypeDecl(p.zir.getDeclaration(index), .bare);
    return p.prototypeDecl(p.decls.get(try p.declName(ref)) orelse return null, .bare);
}

pub fn prototypeAlias(p: *const Program, ref: Inst.Ref, enclosing: ?Enclosing, comptime form: PrototypeForm) !?generic.Prototype {
    const scope = (enclosing orelse return null).container();
    if (p.tag(ref.toIndex() orelse return null) != .decl_val) return null;
    const index = try p.signatureMember(scope, ref) orelse return null;
    return p.prototypeDecl(p.zir.getDeclaration(index), form);
}

pub fn prototypeDecl(p: *const Program, decl: Decl, comptime form: PrototypeForm) !?generic.Prototype {
    if (decl.kind != .@"const" or decl.type_body != null) return null;
    const body = decl.value_body orelse return null;
    if (body.len != (if (form == .optional) 3 else 2) or !p.isPrototype(body[0].toRef())) return null;
    if (form == .optional and (p.tag(body[1]) != .optional_type or p.data(body[1]).un_node.operand != body[0].toRef())) return null;
    if (try p.result(body) != body[body.len - 2].toRef()) return null;
    try p.checkDecl(decl);
    return .{ .func = (try p.result(p.blockBody(body[0]))).toIndex().?, .outer = &.{} };
}

pub fn genericSignature(p: *const Program, decl: Decl, scratch: Allocator, resolver: anytype, context: ?Context, site: *generic.Site) !?generic.Signature {
    if (decl.linkage != .normal or p.tree.nodeTag(decl.src_node) != .fn_decl) return null;
    const func = (try p.result(decl.value_body.?)).toIndex() orelse return error.ExpectedFunction;
    if (!generic.isRegular(p.zir, func) and !generic.isInline(p.zir, func)) return null;
    const info = p.zir.getFnInfo(func);
    if (info.total_params_len > max_parameters) return error.UnsupportedSignature;
    // A comptime-only return forces expansion even without generic parameters.
    const result_ref = if (info.ret_ty_body.len == 0) info.ret_ty_ref else try p.result(info.ret_ty_body);
    const comptime_result = generic.comptimeOnly(p.zir, result_ref);
    const enclosing = if (@TypeOf(resolver) == @TypeOf(null)) null else resolver.enclosing;
    const alias = if (!info.inferred_error_set and info.ret_ty_body.len == 2) try p.prototypeAlias(result_ref, enclosing, .bare) else null;
    const folded = comptime_result or alias != null or p.isPrototype(result_ref) or (info.ret_ty_body.len >= 2 and p.comptimeRecord(result_ref, enclosing));
    const captures = if (context != null and context.?.factory.parent != null) namespace.captures(&p.zir, context.?.factory.owner) else &.{};
    if (folded or (info.ret_ty_body.len == 2 and p.optionalComptimeInt(info.ret_ty_body[0].toRef()))) {
        const buf = try scratch.alloc(generic.Parameter, info.total_params_len);
        var signature = try generic.decodeAt(p.zir, func, buf, site, captures);
        if (alias) |proto| signature.result = .{ .prototype = proto };
        if (folded and !(comptime_result and generic.isInline(p.zir, func))) for (buf[0..info.total_params_len], info.param_body[0..info.total_params_len]) |*param, inst| {
            if (p.tag(inst) == .param) param.is_comptime = true;
        };
        return signature;
    }
    // A named vector result needs the same expansion for fixed and generic calls.
    if (@TypeOf(resolver) != @TypeOf(null) and !info.inferred_error_set and info.ret_ty_body.len == 2 and p.tag(info.ret_ty_body[0]) == .decl_val) vector: {
        const name = try p.declName(result_ref);
        if (enclosing) |scope| {
            if (scope.source != null or scope.factory != null) break :vector;
            resolver.vector_result = try p.lexicalVector(scope.owner, name);
        } else {
            const alias_decl = p.decls.get(name) orelse break :vector;
            const init = (try p.result(alias_decl.value_body orelse break :vector)).toIndex() orelse break :vector;
            if (p.tag(init) != .vector_type) break :vector;
            const ty = try resolver.signatureType(result_ref);
            if (ty == .vector) resolver.vector_result = ty.vector;
        }
    }
    for (info.param_body[0..info.total_params_len]) |param| {
        // Both implicit comptime parameters and @TypeOf dependencies can
        // appear in an otherwise ordinary parameter list.
        if (p.tag(param) == .param) {
            const ty = p.zir.extraData(Inst.Param, p.data(param).pl_tok.payload_index);
            if (!ty.data.type.is_generic) {
                var ref = p.result(p.zir.bodySlice(ty.end, ty.data.type.body_len)) catch continue;
                if (context) |c| if (ref.toIndex()) |i| if (generic.captureSlot(p.zir, i)) |slot| {
                    if (generic.capturedName(p.zir, captures, i) != null) continue;
                    const arg = try c.factory.capture(p, slot);
                    if (arg == .type_arg and arg.type_arg == .ref) ref = arg.type_arg.ref;
                };
                if (!generic.comptimeOnly(p.zir, ref) and !p.cpuType(ref) and !p.isPrototype(ref) and p.comptimeRecordOwner(ref, enclosing) == null and try p.parameterPrototype(ref, enclosing) == null) {
                    const i = ref.toIndex() orelse continue;
                    if (p.tag(i) != .ptr_type) continue;
                    const ptr = p.data(i).ptr_type;
                    const elem = p.zir.extraData(Inst.PtrType, ptr.payload_index).data.elem_type;
                    if (ptr.size != .slice and !(ptr.size == .one and elem == .comptime_int_type)) continue;
                    if (elem != .comptime_int_type and elem != .type_type) continue;
                }
            }
        }
        const buf = try scratch.alloc(generic.Parameter, info.total_params_len);
        var signature = try generic.decodeAt(p.zir, func, buf, site, captures);
        for (buf) |*arg| if (arg.ty == .ref and !arg.optional) {
            if (try p.parameterPrototype(arg.ty.ref, enclosing)) |proto| arg.ty = .{ .prototype = proto };
        };
        // Keep nominal captures for the named resolver. Their integer carrier
        // alone cannot distinguish enums with the same backing type.
        if (context) |c| if (c.factory.nominal == null) {
            for (buf[0..info.total_params_len], 0..) |*arg, index| {
                if (arg.ty != .ref) continue;
                if (try c.factory.selectedParameter(p, arg.ty.ref)) |selected| arg.ty.ref = selected;
                const i = arg.ty.ref.toIndex() orelse continue;
                if (generic.capturedName(p.zir, captures, i) != null) continue;
                errdefer site.* = .{ .parameter = index };
                if (generic.captureSlot(p.zir, i)) |slot| {
                    const capture = try c.factory.capture(p, slot);
                    if (capture == .record_type or capture == .inline_struct) continue;
                }
                if (try c.factory.typeCapture(p, i)) |ref| arg.ty.ref = ref;
            }
        };
        errdefer site.* = .result;
        if (context) |c| if (c.factory.nominal == null and c.factory.pointee == null) {
            if (signature.wrapper == .optional and signature.result == .ref and signature.result.ref.toIndex() != null) {
                const i = signature.result.ref.toIndex().?;
                if (try c.factory.typeCapture(p, i)) |ref| signature.result = .{ .ref = ref };
            } else if (try c.factory.capturedType(p, info.ret_ty_body)) |ref| {
                signature.result = .{ .ref = ref };
            }
        };
        if (signature.result == .type_call and signature.wrapper != .optional and p.tag(signature.result.type_call.inst) == .call) {
            // A hoisted parameter address needs the instantiated record layout.
            if (p.tag(info.ret_ty_body[0]) == .ref) return signature;
            // A local method's siblings are visible to Sema, not to file lookup.
            if (context == null) {
                const file_decl = p.decls.get(p.zir.nullTerminatedString(decl.name)) orelse return signature;
                if (file_decl.src_node != decl.src_node) return signature;
            }
            var budget: usize = 16;
            signature.result = try p.helperResult(signature, resolver, if (context) |c| c.factory else null, signature.result.type_call, null, &budget) orelse signature.result;
        }
        return signature;
    }
    // Literal vectors and @Tuple results expand even with fixed parameters.
    // A result peer query also needs the placed parameters to resolve.
    const body = info.ret_ty_body;
    if (body.len >= 2) {
        const last = body[body.len - 2];
        const peer = info.ret_ty_is_generic and body.len == 2;
        const expand = switch (p.tag(last)) {
            .vector_type => !info.inferred_error_set,
            // Ordinary arguments can determine a result length only while
            // interpreting the call, even if a runtime site passes literals.
            .array_type => info.ret_ty_is_generic and @TypeOf(resolver) != @TypeOf(null) and resolver.sema.evaluation.depth != 0,
            .decl_val => @TypeOf(resolver) != @TypeOf(null) and resolver.vector_result != null,
            .typeof_builtin, .block => peer,
            .extended => switch (p.data(last).extended.opcode) {
                .reify_tuple => true,
                .typeof_peer => peer,
                else => false,
            },
            else => false,
        };
        if (expand) {
            const buf = try scratch.alloc(generic.Parameter, info.total_params_len);
            const signature = try generic.decodeAt(p.zir, func, buf, site, captures);
            if (signature.result == .array) {
                const array = signature.result.array;
                const root = array.len.toIndex() orelse return signature;
                if (p.tag(root) == .mul or p.tag(root) == .add or p.tag(root) == .sub) {
                    const bin = p.zir.extraData(Inst.Bin, p.data(root).pl_node.payload_index).data;
                    for (array.params, buf) |param, *slot| {
                        if (bin.lhs == param.toRef() or bin.rhs == param.toRef()) slot.is_comptime = true;
                    }
                }
            }
            return signature;
        }
    }
    return null;
}

// Keep every substitution relative to the original signature. In particular,
// a forwarded @TypeOf still names the caller's parameter, not the helper's.
fn helperResult(p: *const Program, signature: generic.Signature, resolver: anytype, scope: ?*const Factory, call: generic.Call, bindings: ?[]const generic.Type, budget: *usize) anyerror!?generic.Type {
    if (budget.* == 0) return error.UnsupportedSignature;
    budget.* -= 1;
    var args: [max_parameters]generic.Type = undefined;
    var buf: [max_parameters]generic.Parameter = undefined;
    if (call.count > buf.len) return error.UnsupportedSignature;
    // Siblings share the enclosing source read. Once the chain enters
    // a file declaration, further names resolve only in that file.
    const ns: ?names.Container = if (scope) |f| .{ .owner = f.owner, .scope = f.scope } else null;
    const binding = try names.lookup(&p.zir, &p.decls, ns, call.name);
    const helper = switch (binding) {
        .sibling => |member| (namespace.method(&p.zir, member) orelse return error.UnsupportedSignature).decl,
        .file => |position| blk: {
            if (@TypeOf(resolver) != @TypeOf(null)) try resolver.observeHelper(position);
            break :blk p.decls.values()[position];
        },
        .missing => return error.UnsupportedSignature,
    };
    if (helper.linkage != .normal) return error.UnsupportedSignature;
    // Sema can follow a file alias once the method's anytype arguments are known.
    if (p.tree.nodeTag(helper.src_node) != .fn_decl) return if (scope == null or
        (binding == .file and call.inst == signature.result.type_call.inst and helper.kind == .@"const")) null else error.UnsupportedSignature;
    try p.checkDecl(helper);
    const index = (try p.result(helper.value_body.?)).toIndex() orelse return error.UnsupportedSignature;
    const output = generic.typeFunction(p.zir, index, buf[0..call.count]) catch |err| {
        // A helper with a body needs the concrete argument type. Leave
        // the original call intact for Sema after argument inference.
        const original = signature.result.type_call;
        if (call.inst == original.inst and generic.isInline(p.zir, index)) return null;
        // Substitution cannot evaluate a helper that takes comptime values.
        if (call.inst == original.inst and generic.isRegular(p.zir, index)) values: {
            const params = buf[0..call.count];
            generic.comptimeParameters(p.zir, index, params) catch break :values;
            for (params) |param| if (!param.isTypeArgument()) return null;
        }
        if (scope == null and call.inst == original.inst and generic.isRegular(p.zir, index) and returnedOwner(p, p.zir.getFnInfo(index)) != null) return null;
        // A method can pass its own type parameter to a file-level factory.
        if (binding == .file and original.count > 0) switch (try original.typeArgument(p.zir, 0)) {
            .type_of, .peers, .type_call => return null,
            .parameter => |slot| if (signature.params[slot].isTypeArgument() and generic.isRegular(p.zir, index)) {
                if (bindings != null) return null;
                if (original.count != 1) generic.comptimeParameters(p.zir, index, buf[0..call.count]) catch return err;
                if (p.zir.getFnInfo(index).total_params_len == call.count) return null;
            },
            else => {},
        };
        return err;
    };
    const current = args[0..call.count];
    for (current, 0..) |*arg, i| {
        if (scope) |f| if (try f.capturedType(p, call.argument(p.zir, i))) |ref| {
            arg.* = .{ .ref = ref };
            continue;
        };
        // A switch in a forwarding helper needs the concrete argument.
        // Leave the original call for Sema instead of substituting types.
        if (bindings != null and scope == null) {
            const body = call.argument(p.zir, i);
            if (body.len >= 2 and p.tag(body[body.len - 2]) == .switch_block) return null;
        }
        const ty = try call.typeArgument(p.zir, i);
        arg.* = switch (ty) {
            .parameter => |slot| blk: {
                if (bindings) |bound| break :blk bound[slot];
                if (!signature.params[slot].isTypeArgument()) return error.UnsupportedSignature;
                break :blk ty;
            },
            .type_call => |inner| try p.helperResult(signature, resolver, scope, inner, bindings, budget) orelse return null,
            .type_of => if (bindings == null) ty else return error.UnsupportedSignature,
            .ref => |ref| blk: {
                _ = try p.typeValue(ref).scalar();
                break :blk ty;
            },
            .slice => |slice| if (slice.parameter == null) ty else return error.UnsupportedSignature,
            else => return error.UnsupportedSignature,
        };
    }
    return switch (output) {
        .type_call => |next| p.helperResult(signature, resolver, if (binding == .sibling) scope else null, next, current, budget),
        .parameter => |i| current[i],
        else => output,
    };
}

pub const Factory = struct {
    pub const Nominal = struct { file: []const u8, inst: Inst.Index };
    // A sibling field can specialize a second factory with a type declared
    // inside the first. Its declaration index alone then misses the captures.
    field_scope: ?struct { prefix: []const u8, owner: ?*const Factory = null } = null,
    // Layout uses the integer carrier, but constructors still take the declared type.
    nominal: ?Nominal = null,
    // The pointer identity in args belongs to this snapshot. Method symbols
    // need the declaring file and container instead of that address.
    pointee: ?*const Files.Namespace = null,
    optional_element: ?struct { index: usize, child: *const Record } = null,
    // Layout queries may own the receiver even when its arguments are stable.
    scratch_receiver: bool = false,
    // Argument.forCall copied these enum declarations into the snapshot.
    owned_enums: bool = false,
    origin: Origin,
    owner: Inst.Index,
    params: []const Inst.Index,
    args: []const Argument,
    // The snapshot owns this layout. Different specializations share a ZIR
    // instruction, so the file's local-record cache cannot identify it.
    record: ?*const Record,
    parent: ?*const Factory,
    members: std.StringHashMapUnmanaged(*const Record),
    scope: names.Scope,
    selected: bool = false,

    // A method or test has no file declaration index. Its lexical owner
    // supplies both the specialized symbol and the source replay must check.
    pub const Origin = union(enum) {
        file: usize,
        local: struct {
            prefix: []const u8,
            source: []const u8,
            enclosing: ?*const Enclosing = null,
            method: ?*const Decl = null,
            // The result follows the last parameter. Rebind by slot, not ZIR index.
            signature_slot: ?usize = null,
        },
    };

    pub fn init(origin: Origin, owner: Inst.Index, params: []const Inst.Index, args: []const Argument) Factory {
        return .{
            .origin = origin,
            .owner = owner,
            .params = params,
            .args = args,
            .record = null,
            .parent = null,
            .members = .empty,
            .scope = .local,
        };
    }

    pub fn memberStruct(f: *const Factory, p: *const Program, name: []const u8) !?Inst.Index {
        const idx = try names.findMember(&p.zir, f.scope, p.zir.typeDecls(f.owner), name) orelse return null;
        return structDecl(p, p.zir.getDeclaration(idx), .probe);
    }

    pub fn memberPointerField(f: *const Factory, p: *const Program, ptr: pointer.Type) !?Record.FieldType {
        if (ptr.passing != .read_only and ptr.passing != .writable) return null;
        const name = try p.declName(ptr.elem);
        _ = try f.memberStruct(p, name) orelse return null;
        return .{ .record_pointer = .{ .target = .decl(name), .writable = ptr.passing == .writable } };
    }

    pub fn signatureMember(f: *const Factory, p: *const Program, ref: Inst.Ref) !?Inst.Index {
        return p.signatureMember(.{ .owner = f.owner, .scope = f.scope }, ref);
    }

    // Only Sema's sibling lookup can demand checks in the child's scope.
    pub const Use = enum { demand, probe, layout_only };

    pub fn structDecl(p: *const Program, decl: Decl, use: Use) !?Inst.Index {
        try p.checkDecl(decl);
        if (decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null) return null;
        const body = decl.value_body orelse return null;
        if (body.len != 2 or try p.result(body) != body[0].toRef() or p.tag(body[0]) != .extended or p.data(body[0]).extended.opcode != .struct_decl) return null;
        for (p.zir.getStructDecl(body[0]).decls) |i| {
            const member = p.zir.getDeclaration(i);
            if (member.linkage == .@"export") return error.UnsupportedDeclaration;
            if (member.kind == .@"comptime") switch (use) {
                .demand => {},
                .probe => return null,
                .layout_only => return error.UnsupportedDeclaration,
            };
        }
        return body[0];
    }

    /// In `const Elem = T; items: []const Elem`, Elem names the argument, not a declaration.
    pub fn aliasedSlice(f: *const Factory, p: *const Program, ptr: pointer.Type) !?Record.FieldType {
        if (ptr.passing != .slice and ptr.passing != .mutable_slice) return null;
        const idx = try f.signatureMember(p, ptr.elem) orelse return null;
        const arg = try f.capturedAlias(p, idx) orelse return null;
        if (arg != .inline_enum and arg != .type_arg) return null;
        return .{ .slice = .{ .elem = try capturedElement(arg), .writable = ptr.passing == .mutable_slice } };
    }

    pub fn capturedAlias(f: *const Factory, p: *const Program, idx: Inst.Index) !?Argument {
        if (try memberInitializer(p, idx)) |rhs| if (generic.captureSlot(p.zir, rhs)) |slot| {
            if (namespace.captures(&p.zir, f.owner)[slot].unwrap() == .instruction) {
                const argument = try f.capture(p, slot);
                return argument;
            }
        };
        return null;
    }

    pub fn memberRecord(f: *Factory, arena: Allocator, p: *const Program, name: []const u8, resolver: anytype) anyerror!?*const Record {
        const idx = try names.findMember(&p.zir, f.scope, p.zir.typeDecls(f.owner), name) orelse return null;
        if (try f.capturedAlias(p, idx)) |arg| return Factory.resultRecord(arg, resolver);
        return f.memberRecordAt(arena, p, idx, .layout_only, resolver);
    }

    fn memberRecordAt(f: *Factory, arena: Allocator, p: *const Program, idx: Inst.Index, use: Use, resolver: anytype) !?*const Record {
        // During replay the lookup key belongs to the previous file.
        const name = p.zir.nullTerminatedString(p.zir.getDeclaration(idx).name);
        const inst = try structDecl(p, p.zir.getDeclaration(idx), use) orelse return null;
        if (f.members.get(name)) |r| return r;
        const r = try f.childRecord(arena, p, inst, name, resolver);
        try f.members.put(arena, name, r);
        return r;
    }

    pub fn siblingRecord(f: *const Factory, arena: Allocator, p: *const Program, slot: u32, resolver: anytype) !?*const Record {
        const parent = f.parent orelse return null;
        const item = namespace.captures(&p.zir, f.owner)[slot].unwrap();
        if (item != .decl_val) return null;
        const name = p.zir.nullTerminatedString(item.decl_val);
        const inst = try parent.memberStruct(p, name) orelse {
            if (@TypeOf(resolver) == @TypeOf(null)) return null;
            return resolver.siblingFieldRecord(parent, name);
        };
        const record = try parent.childRecord(arena, p, inst, name, resolver);
        return record;
    }

    pub fn childRecord(f: *const Factory, arena: Allocator, p: *const Program, inst: Inst.Index, name: []const u8, resolver: anytype) !*const Record {
        // The child has its own capture indices, but nested slots refer to this specialization.
        const child = try arena.create(Factory);
        child.* = .init(f.origin, inst, &.{}, &.{});
        child.parent = f;
        const r = try p.makeRecord(arena, name, inst, child, resolver) orelse return error.UnsupportedSignature;
        child.record = r;
        return r;
    }

    pub fn enumArm(f: *const Factory, p: *const Program, arena: Allocator, block: Zir.UnwrappedSwitchBlock, slot: u16) !?switch_cases.Selection {
        const binding = try f.captureBinding(p, slot);
        if (binding.arg != .enum_arg) return null;
        const ref = try p.parameterType(binding.param);
        if (ref.toIndex() == null or p.tag(ref.toIndex().?) != .decl_val) return null;
        return p.selectCapturedEnum(arena, block, p, (try p.enumDecl(ref)).inst, binding.arg.enum_arg);
    }

    // A factory can receive ?T as a declaration or as an already resolved record.
    fn optionalRecordArgument(arg: Argument, resolver: anytype) !?*const Record {
        if (arg != .type_arg) return null;
        return switch (arg.type_arg) {
            .tuple_optional_record => |record| record,
            .optional_schema => |schema| if (@TypeOf(resolver) == @TypeOf(null)) error.UnsupportedSignature else try optionalPayloadRecord(schema, resolver),
            else => null,
        };
    }

    fn optionalDeclaration(schema: @FieldType(TypeValue, "optional_schema")) !StructFields.Declaration {
        if (schema.owner != null) return error.UnsupportedSignature;
        const child = namespace.structIndex(&schema.file.program.zir, schema.child) orelse return error.UnsupportedSignature;
        return .{ .file = schema.file, .inst = child };
    }

    fn capturedSlice(f: *const Factory, p: *const Program, elem: Inst.Index, ref: Inst.Ref, resolver: anytype) !Result.Slice {
        const ty = try f.capturedPointer(p, elem, ref, resolver);
        return if (ty == .slice) ty.slice else error.UnsupportedSignature;
    }

    pub fn resultRecord(arg: Argument, resolver: anytype) !?*const Record {
        if (arg == .record_type) return arg.record_type.record;
        if (@TypeOf(resolver) != @TypeOf(null) and arg == .factory_type) {
            const scope = arg.factory_type;
            if (namespace.structIndex(&scope.factory_file.?.program.zir, scope.owner.toRef()) == null) return null;
            const record = try resolver.sema.factoryLayout(scope);
            return record;
        }
        if (@TypeOf(resolver) != @TypeOf(null) and arg == .inline_struct and arg.inline_struct == .declared) {
            const record = try resolver.declaredRecord(arg.inline_struct.declared);
            return record;
        }
        return null;
    }

    // The capture an element type names, directly or through a member such
    // as `const Elem = T`.
    fn elementSlot(f: *const Factory, p: *const Program, elem: Inst.Index) !?u16 {
        if (generic.captureSlot(p.zir, elem)) |slot| return slot;
        if (p.tag(elem) != .decl_val) return null;
        const member = try f.signatureMember(p, elem.toRef()) orelse return null;
        const slot = generic.captureSlot(p.zir, try memberInitializer(p, member) orelse return null) orelse return null;
        return if (namespace.captures(&p.zir, f.owner)[slot].unwrap() == .instruction) slot else null;
    }

    fn capturedArgument(f: *const Factory, p: *const Program, elem: Inst.Index) !TypeValue {
        const arg = try f.capture(p, try f.elementSlot(p, elem) orelse return error.UnsupportedSignature);
        if (arg != .type_arg) return error.UnsupportedSignature;
        return arg.type_arg;
    }

    fn capturedArray(f: *const Factory, p: *const Program, ref: Inst.Ref) !?Element {
        const slot = generic.captureSlot(p.zir, ref.toIndex() orelse return null) orelse return null;
        if (namespace.captures(&p.zir, f.owner)[slot].unwrap() == .decl_val) return null;
        const arg = try f.capture(p, slot);
        if (arg != .type_arg or arg.type_arg != .array or arg.type_arg.array.sentinel != null) return null;
        return arg.type_arg.array.asRow();
    }

    fn optionalPayloadRecord(schema: @FieldType(TypeValue, "optional_schema"), resolver: anytype) !*const Record {
        return resolver.declaredRecord(try optionalDeclaration(schema));
    }

    pub fn capturedElement(arg: Argument) !Element {
        return switch (arg) {
            .inline_callback_type => |cb| .{ .callback = cb.sig },
            .inline_enum => |e| .{ .enumeration = e },
            .record_type => |r| .{ .record = r.record },
            .record_pointer_type => |ptr| if ((ptr.passing == .slice or ptr.passing == .mutable_slice) and !ptr.slice_rows) .{ .slice = .{
                .child = .{ .record = ptr.ty.record },
                .writable = ptr.passing == .mutable_slice,
                .optional = ptr.optional,
                .alignment = ptr.alignment,
            } } else error.UnsupportedSignature,
            .type_arg => |ty| switch (ty) {
                .pointer => |ptr| .{ .slice = try .fromInfo(ptr) },
                .optional_slice => |ptr| blk: {
                    var slice = try Element.Slice.fromInfo(ptr);
                    slice.optional = true;
                    break :blk .{ .slice = slice };
                },
                .const_slice_table => |child| .{ .slice = .{ .child = child, .writable = false, .optional = false } },
                .tuple_record_slice => |v| .{ .slice = .{ .child = .{ .record = v.record }, .writable = v.mutable, .optional = false } },
                .record_array => |a| .{ .record_row = .{ .record = a.record orelse return error.UnsupportedSignature, .len = a.len } },
                .array => |array| array.asRow(),
                .tuple_optional_record => |record| .{ .optional_record = record },
                else => if (ty.is(.type_type)) .type_value else .{ .scalar = if (ty.is(.void_type)) .void_value else try ty.scalar() },
            },
            else => error.UnsupportedSignature,
        };
    }

    fn capturedPointer(f: *const Factory, p: *const Program, elem: Inst.Index, ref: Inst.Ref, resolver: anytype) !Result {
        const ptr = try pointer.decode(&p.zir, ref) orelse return error.UnsupportedSignature;
        if (ptr.elem != elem.toRef()) return error.UnsupportedSignature;
        return f.capturedPointerType(p, elem, ptr, resolver);
    }

    fn capturedPointerType(f: *const Factory, p: *const Program, elem: Inst.Index, ptr: pointer.Type, resolver: anytype) !Result {
        const arg: Argument = blk: {
            if (@TypeOf(resolver) != @TypeOf(null)) if (f.parent) |parent| {
                if (generic.capturedName(p.zir, namespace.captures(&p.zir, f.owner), elem)) |name|
                    break :blk try resolver.factoryAliasArgument(parent, name);
            };
            break :blk try f.capture(p, try f.elementSlot(p, elem) orelse return error.UnsupportedSignature);
        };
        if (ptr.passing == .many or ptr.passing == .mutable_many) {
            if (@TypeOf(resolver) != @TypeOf(null) and arg == .type_arg and arg.type_arg == .optional_schema) {
                const record = try optionalPayloadRecord(arg.type_arg.optional_schema, resolver);
                _ = try record.layout.withPresence(true);
                return .{ .slice = .{ .elem = .{ .optional_record = record }, .passing = ptr.passing } };
            }
            if (arg == .type_arg and arg.type_arg == .single_pointer and !arg.type_arg.single_pointer.optional)
                return .{ .slice = .{ .elem = .{ .address = try arg.type_arg.single_pointer.address() }, .passing = ptr.passing } };
            const child: Element = if (try Factory.resultRecord(arg, resolver)) |record| .{ .record = record } else try capturedElement(arg);
            return .{ .slice = .{ .elem = child, .passing = ptr.passing } };
        }
        if (try optionalRecordArgument(arg, resolver)) |record| {
            const child: Element = .{ .optional_record = record };
            return switch (ptr.passing) {
                .writable, .read_only => .{ .single = .init(child, ptr.passing) },
                .slice, .mutable_slice => .{ .slice = .{ .elem = child, .passing = ptr.passing } },
                else => error.UnsupportedSignature,
            };
        }
        if (ptr.passing == .writable or ptr.passing == .read_only) {
            if (arg == .record_type) return .{ .single = .init(.{ .record = arg.record_type.record }, ptr.passing) };
            if (arg == .inline_enum or arg == .inline_callback_type) return .{ .single = .init(try capturedElement(arg), ptr.passing) };
            if (arg == .record_pointer_type and ptr.passing == .writable) return .{ .descriptor_ptr = (try capturedElement(arg)).slice };
            if (arg == .inline_union) {
                const u = arg.inline_union;
                if (@TypeOf(resolver) != @TypeOf(null))
                    return .{ .single = .init(try resolver.capturedPointee(.{ .file = u.file, .inst = u.index }), ptr.passing) };
                const key = &u.file.program.zir.instructions.items(.data)[@backingInt(u.index)];
                return .{ .single = .init(.{ .incomplete = key }, ptr.passing) };
            }
            if (@TypeOf(resolver) != @TypeOf(null) and arg == .inline_struct and arg.inline_struct == .declared) {
                const t = arg.inline_struct.declared;
                const child = if (arg.packedDeclaration()) try resolver.capturedPackedElement(t) else try resolver.capturedStruct(t.file, t.inst);
                return .{ .single = .init(child, ptr.passing) };
            }
        }
        if (ptr.passing == .slice or ptr.passing == .mutable_slice) {
            if (arg == .explicit_error_record) return .{ .slice = .{ .elem = .{ .error_record = arg.explicit_error_record.elem }, .passing = ptr.passing } };
            if (arg == .record_type or arg == .record_pointer_type or arg == .inline_enum or arg == .inline_callback_type)
                return .{ .slice = .{ .elem = try capturedElement(arg), .passing = ptr.passing } };
            if (arg == .inline_union or (arg == .inline_struct and arg.inline_struct == .declared)) {
                // Only the slice descriptor has storage here. Keep its nominal
                // element identity without demanding the payload's layout.
                const file, const inst = if (arg == .inline_union)
                    .{ arg.inline_union.file, arg.inline_union.index }
                else
                    .{ arg.inline_struct.declared.file, arg.inline_struct.declared.inst };
                const key = &file.program.zir.instructions.items(.data)[@backingInt(inst)];
                return .{ .slice = .{ .elem = .{ .incomplete = key }, .passing = ptr.passing } };
            }
        }
        if (arg == .record_pointer_type and ptr.passing == .writable) return .{ .descriptor_ptr = (try capturedElement(arg)).slice };
        if (arg != .type_arg) return error.UnsupportedSignature;
        const ty = arg.type_arg;
        if (ty == .pointer or ty == .optional_slice or ty == .const_slice_table) {
            if (ptr.passing == .writable) return .{ .descriptor_ptr = (try capturedElement(arg)).slice };
            if (ptr.passing.isSlice() and !ptr.passing.terminated()) return .{ .slice = .{ .elem = try capturedElement(arg), .passing = ptr.passing } };
        }
        if (ty == .single_pointer and (ptr.passing == .writable or ptr.passing == .read_only))
            return .{ .single = .init(.{ .address = try ty.single_pointer.addressElement() }, ptr.passing) };
        if (ty == .record_array and (ptr.passing == .writable or ptr.passing == .read_only)) {
            const row = (try capturedElement(arg)).record_row;
            var single = Result.Single.init(.{ .record = row.record }, ptr.passing);
            single.array_len = row.len;
            return .{ .single = single };
        }
        if (ty == .array and (ptr.passing == .writable or ptr.passing == .read_only)) {
            var single = Result.Single.scalar(ty.array.ty.elem, ptr.passing);
            single.array_len = ty.array.ty.len;
            return .{ .single = single };
        }
        if (ptr.passing.isSingle()) {
            const child: Scalar = switch (ty) {
                .ref => |r| if (r == .void_type) .void_value else try Scalar.fromElementRef(r),
                .small => |int| .{ .integer = int },
                .optional => |payload| (try optionalScalarElement(payload)).scalar,
                else => return error.UnsupportedSignature,
            };
            return .{ .single = .scalar(child, ptr.passing) };
        }
        if (!ptr.passing.isSlice()) return error.UnsupportedSignature;
        if ((ty == .array or ty == .record_array) and !ptr.passing.terminated()) return .{ .slice = .{ .elem = try capturedElement(arg), .passing = ptr.passing } };
        if (ty == .single_pointer and !ptr.passing.terminated()) {
            const a = ty.single_pointer;
            const address = try a.addressElement();
            if (!a.optional and (a.child == .incomplete or a.child == .declared or a.child == .factory)) {
                if (address.identity) |id| return .{ .slice = .{ .elem = .{ .named_address = .{ .identity = id, .writable = a.writable } }, .passing = ptr.passing } };
            }
            return .{ .slice = .{ .elem = .{ .address = address }, .passing = ptr.passing } };
        }
        if (ty == .vector and !ptr.passing.terminated()) return .{ .slice = .{ .elem = .{ .vector = ty.vector }, .passing = ptr.passing } };
        if (ty.extendedFloat() and !ptr.passing.terminated()) return .{ .slice = .{ .elem = .{ .extended = ty.ref }, .passing = ptr.passing } };
        if (ty.is(.type_type) and !ptr.passing.terminated()) return .{ .slice = .{ .elem = .type_value, .passing = ptr.passing } };
        if (ty == .optional and !ptr.passing.terminated()) return .{ .slice = .{ .elem = try optionalStorageElement(ty.optional), .passing = ptr.passing } };
        const scalar: Scalar = if (ptr.passing.terminated()) try ty.scalar() else if (ty.is(.void_type)) .void_value else try ty.valueScalar();
        return .{ .slice = .{ .elem = .{ .scalar = scalar }, .passing = ptr.passing } };
    }

    pub fn capturedEnumField(e: *const Enum) !Record.FieldType {
        if (e.tag != zero_bit) _ = try e.runtimeTag();
        return .{ .tag = .{ .file = e.key.file.path, .name = "", .inst = e.key.index, .ty = e.tag, .captured = e } };
    }

    fn aliasField(f: *const Factory, name: []const u8, resolver: anytype) !Record.FieldType {
        const arg = try resolver.factoryAliasArgument(f, name);
        if (arg == .inline_enum) return capturedEnumField(arg.inline_enum);
        const ty = arg.type_arg;
        if (ty.wordPair()) |int| return .{ .wide = int };
        return if (ty.is(.void_type)) .void_value else .{ .scalar = try ty.scalar() };
    }

    fn fieldType(f: *Factory, p: *const Program, arena: Allocator, field: aggregate.Field, resolver: anytype) anyerror!Record.FieldType {
        const body = field.type_body;
        if (@TypeOf(resolver) != @TypeOf(null) and field.ty.toIndex() != null and p.tag(field.ty.toIndex().?) == .reify_int)
            return .{ .scalar = try resolver.factoryScalar(f, try p.scalarBody(body)) };
        if (@TypeOf(resolver) != @TypeOf(null) and body.len >= 4 and field.ty == body[body.len - 2].toRef() and p.tag(body[body.len - 2]) == .ptr_type and p.tag(body[body.len - 3]) == .field_ptr_load) {
            const ptr = try pointer.decode(&p.zir, field.ty) orelse return error.UnsupportedSignature;
            if ((ptr.passing == .slice or ptr.passing == .mutable_slice) and ptr.elem == body[body.len - 3].toRef()) {
                try Files.checkAlias(p, body[0 .. body.len - 2], ptr.elem);
                return .{ .slice = .{ .elem = try resolver.mutableSliceElement(ptr.elem), .writable = ptr.passing == .mutable_slice } };
            }
        }
        const optional_ptr = body.len == 6 and p.tag(body[4]) == .optional_type and field.ty == body[4].toRef() and p.data(body[4]).un_node.operand == body[3].toRef();
        if (optional_ptr or (body.len == 5 and field.ty == body[3].toRef() and p.tag(body[3]) == .ptr_type)) {
            const ptr = try pointer.decode(&p.zir, body[3].toRef()) orelse return error.UnsupportedSignature;
            if (ptr.passing == .read_only or ptr.passing == .writable) {
                if (!optional_ptr and ptr.elem == body[2].toRef() and p.tag(body[2]) == .field_ptr_load) {
                    try Files.checkAlias(p, body[0..3], ptr.elem);
                    return p.namedPointerField(arena, f.owner, ptr);
                }
                const target = if (optional_ptr) f else f.parent;
                if (target) |t| if (try f.forwardsCall(t, p, body[0..3], ptr.elem))
                    return .{ .record_pointer = .{
                        .target = null,
                        .captured = if (optional_ptr) null else t.record orelse return error.UnsupportedSignature,
                        .writable = ptr.passing == .writable,
                        .optional = optional_ptr,
                    } };
            }
            if (@TypeOf(resolver) == @TypeOf(null) or ptr.elem != body[2].toRef() or
                p.tag(body[1]) != .dbg_stmt or
                (p.tag(body[2]) != .field_call and p.tag(body[2]) != .call) or
                (ptr.passing != .read_only and ptr.passing != .writable and (optional_ptr or ptr.passing != .slice))) return error.UnsupportedSignature;
            const child = switch (f.origin) {
                // Only the forwarding check above proves that a writable
                // back-pointer names this exact enclosing specialization.
                .file => |index| if (ptr.passing != .writable) try resolver.generatedRecord(p.decls.values()[index], body[2], f, null) else return error.UnsupportedSignature,
                .local => |local| if (local.signature_slot != null) try resolver.signaturePointee(body[2]) else return error.UnsupportedSignature,
            };
            if (ptr.passing == .slice) return .{ .slice = .{ .elem = .{ .record = child }, .writable = false } };
            return .{ .record_pointer = .{ .target = null, .captured = child, .writable = ptr.passing == .writable, .optional = optional_ptr } };
        }
        if (@TypeOf(resolver) != @TypeOf(null) and body.len == 2 and field.ty == body[0].toRef()) {
            if (generic.captureSlot(p.zir, body[0])) |slot| {
                // A method's result can capture a declaration through its enclosing type.
                var scope: *const Factory = f;
                var item = namespace.captures(&p.zir, scope.owner)[slot].unwrap();
                while (item == .nested) {
                    scope = scope.parent orelse return error.UnsupportedCapture;
                    item = namespace.captures(&p.zir, scope.owner)[item.nested].unwrap();
                }
                if (item == .decl_val) {
                    const name = p.zir.nullTerminatedString(item.decl_val);
                    if (scope.origin == .local) if (try resolver.localSibling(arena, name)) |record| return .{ .record = record };
                    if (scope.parent) |parent| {
                        if (try resolver.siblingFieldRecord(parent, name)) |record| return .{ .record = record };
                        return parent.aliasField(name, resolver);
                    }
                }
            }
        }
        if (try f.memberSlice(p, body, resolver)) |slice| {
            if (slice.passing.allowZero()) return error.UnsupportedSignature;
            if (slice.sentinel()) |end| {
                if (end != 0 or !slice.passing.terminated() or !slice.elem.same(.byte) or slice.alignment != null) return error.UnsupportedSignature;
                return .{ .sentinel_slice = .{ .optional = false, .end = .zero_byte, .passing = slice.passing } };
            }
            return .{ .slice = .{ .elem = slice.elem, .writable = slice.passing == .mutable_slice, .alignment = slice.alignment } };
        }
        if (body.len == 4 and p.tag(body[1]) == .dbg_stmt and p.tag(body[2]) == .switch_block and field.ty == body[2].toRef()) {
            const block = p.zir.getSwitchBlock(body[2]);
            if (block.main_operand != body[0].toRef()) return error.UnsupportedSignature;
            const slot = generic.captureSlot(p.zir, body[0]) orelse return error.UnsupportedSignature;
            const selected = try f.enumArm(p, arena, block, slot) orelse return error.UnsupportedSignature;
            const arm = selected.body;
            if (arm.len != 3 and arm.len != 4) return error.UnsupportedSignature;
            const as = arm[arm.len - 2];
            if (p.tag(as) != .as_node or try p.breakTarget(arm[arm.len - 1]) != body[2] or try p.result(arm) != as.toRef()) return error.UnsupportedSignature;
            const cast = p.zir.extraData(Inst.As, p.data(as).pl_node.payload_index).data;
            if (cast.dest_type != .type_type or cast.operand != arm[arm.len - 3].toRef()) return error.UnsupportedSignature;
            if (arm.len == 4) return f.sliceField(p, arm[0], cast.operand, null);
            const value = try f.capture(p, generic.captureSlot(p.zir, arm[0]) orelse return error.UnsupportedSignature);
            if (value != .type_arg) return error.UnsupportedSignature;
            return .{ .scalar = try value.type_arg.scalar() };
        }
        if (body.len == 2) {
            if (p.tag(body[0]) == .extended and p.data(body[0]).extended.opcode == .enum_decl and field.ty == body[0].toRef())
                return p.enumField("", body[0]);
            if (p.tag(body[0]) == .extended and p.data(body[0]).extended.opcode == .union_decl and field.ty == body[0].toRef()) {
                const owner = body[0];
                const decl = p.zir.getUnionDecl(owner);
                if (@TypeOf(resolver) != @TypeOf(null) and decl.kind == .tagged_enum)
                    return .{ .tagged = try resolver.specializedTagged("", owner, f) };
                if (decl.kind != .auto or decl.field_names.len != 1 or decl.decls.len != 0 or decl.captures.len != 1) return error.UnsupportedSignature;
                var union_fields = try union_decl.read(&p.zir, owner);
                const variant = (try union_fields.next()).?;
                if (variant.value != null) return error.UnsupportedSignature;
                var child: Factory = .init(f.origin, owner, &.{}, &.{});
                child.parent = f;
                const ty = try child.typeCapture(p, variant.payload.toIndex() orelse return error.UnsupportedSignature) orelse return error.UnsupportedSignature;
                return p.singleVariant(arena, owner, variant.name, ty, (try Scalar.fromRef(ty)).layout());
            }
            if (generic.captureSlot(p.zir, body[0])) |slot| {
                const arg = try f.capture(p, slot);
                if (@TypeOf(resolver) != @TypeOf(null) and field.ty == body[0].toRef() and arg == .inline_struct and arg.inline_struct == .declared) {
                    const child = arg.inline_struct.declared;
                    if (child.schema().layout == .@"packed") return resolver.packedFieldIn(child.file, child.inst);
                }
                if (field.ty == body[0].toRef()) if (try Factory.resultRecord(arg, resolver)) |record| return .{ .record = record };
                if (field.ty == body[0].toRef() and field.default_body == null)
                    if (try arg.errorField(arena)) |eu| return .{ .error_union = eu };
                if (@TypeOf(resolver) != @TypeOf(null) and arg == .inline_union and field.ty == body[0].toRef()) {
                    const u = arg.inline_union;
                    return .{ .tagged = try resolver.declaredTagged(u.file, "", u.index) };
                }
                if (@TypeOf(resolver) != @TypeOf(null) and arg == .factory_type and field.ty == body[0].toRef()) {
                    const scope = arg.factory_type;
                    const file = scope.factory_file.?;
                    if (file.program.data(scope.owner).extended.opcode != .union_decl) return error.UnsupportedSignature;
                    var nested: @TypeOf(resolver.*) = .{ .sema = resolver.sema, .file = file, .enclosing = scope.* };
                    return .{ .tagged = try nested.factoryTagged("", scope.factory.?) };
                }
                if (@TypeOf(resolver) != @TypeOf(null) and arg == .frozen_union and field.ty == body[0].toRef() and field.default_body == null)
                    return resolver.reifiedUnionField(arg.frozen_union);
                if (arg == .type_arg and field.ty == body[0].toRef() and arg.type_arg == .array) return arg.type_arg.array.asField();
                if (arg == .record_pointer_type and field.ty == body[0].toRef() and field.default_body == null) {
                    const slice = (try capturedElement(arg)).slice;
                    return .{ .slice = .{ .elem = slice.element(), .writable = slice.writable, .alignment = slice.alignment, .optional = slice.optional } };
                }
                if (arg == .type_arg and field.ty == body[0].toRef() and field.default_body == null) {
                    if (arg.type_arg == .small) return .{ .scalar = try arg.type_arg.scalar() };
                    if (arg.type_arg == .optional) return .{ .optional = arg.type_arg.optional };
                    if (arg.type_arg == .const_slice_table) return .{ .slice = .{
                        .elem = (try capturedElement(arg)).slice.element(),
                        .writable = false,
                    } };
                    if (@TypeOf(resolver) != @TypeOf(null) and arg.type_arg == .optional_schema) {
                        return .{ .optional_record = try optionalPayloadRecord(arg.type_arg.optional_schema, resolver) };
                    }
                    if (arg.type_arg == .optional_slice or (arg.type_arg == .pointer and arg.type_arg.pointer.size == .slice)) {
                        const optional = arg.type_arg == .optional_slice;
                        const ptr = if (optional) arg.type_arg.optional_slice else arg.type_arg.pointer;
                        if (ptr.passing() != .slice and ptr.passing() != .mutable_slice) return error.UnsupportedSignature;
                        return .{ .slice = .{ .elem = .{ .scalar = .{ .integer = ptr.child } }, .writable = ptr.passing() == .mutable_slice, .alignment = ptr.attrs.alignment, .optional = optional } };
                    }
                    if (arg.type_arg == .pointer and arg.type_arg.pointer.size == .many) {
                        const ptr = arg.type_arg.pointer;
                        return .{ .many = .{ .elem = .{ .scalar = .{ .integer = ptr.child } }, .passing = ptr.passing(), .alignment = ptr.attrs.alignment, .sentinel_bits = ptr.sentinel } };
                    }
                    if (arg.type_arg.extendedFloat()) return .{ .extended = arg.type_arg.ref };
                    if (arg.type_arg == .vector) {
                        const v = arg.type_arg.vector;
                        if (v.lane.child().extendedFloat()) {
                            if (v.len == 0 or v.len > Vector.max_lanes) return error.UnsupportedSignature;
                        } else _ = try v.storageLane();
                        return .{ .vector = v };
                    }
                    if (arg.type_arg.wordPair()) |int| return .{ .wide = int };
                }
                if (arg == .inline_enum and field.ty == body[0].toRef()) return capturedEnumField(arg.inline_enum);
                // A pointer to an unfinished container needs no pointee layout.
                if (arg == .type_arg and arg.type_arg == .single_pointer and field.ty == body[0].toRef()) {
                    const ptr = arg.type_arg.single_pointer;
                    if (ptr.child == .declared) {
                        if (ptr.optional or ptr.is_volatile or ptr.allow_zero or ptr.alignment != null) return .layout_only;
                        return .{ .record_pointer = .{ .target = null, .captured_decl = ptr.child.declared, .writable = ptr.writable } };
                    }
                    if (ptr.child == .incomplete and (ptr.optional or ptr.child.incomplete != null)) return .layout_only;
                    if (ptr.child == .incomplete and !ptr.is_volatile and !ptr.allow_zero and ptr.alignment == null) return .{ .context = ptr.writable };
                    if (ptr.child == .factory) {
                        const record = ptr.child.factory.scope.factory.?.record orelse return .layout_only;
                        return .{ .record_pointer = .{ .target = null, .captured = record, .writable = ptr.writable, .optional = ptr.optional } };
                    }
                    if (ptr.child == .scalar and field.default_body == null) {
                        if (try ptr.optionalSingle()) |ty| return .{ .optional_single = ty };
                        const addr = try ptr.address();
                        return .{ .single = .{ .child = ptr.child.scalar, .passing = addr.passing } };
                    }
                }
            }
            if (try f.capturedFieldType(p, body)) |ty| {
                if (ty.wordPair()) |int| return .{ .wide = int };
                return if (ty.is(.void_type)) .void_value else .{ .scalar = try ty.scalar() };
            }
            if (p.tag(body[0]) == .optional_type) return p.autoField(arena, field, f.owner, "", null);
            if (@TypeOf(resolver) != @TypeOf(null) and p.tag(body[0]) == .decl_val and field.ty == body[0].toRef()) {
                const name = try p.declName(field.ty);
                const decls = p.zir.getStructDecl(f.owner).decls;
                const idx = try names.findMember(&p.zir, f.scope, decls, name) orelse {
                    if (f.origin == .local and f.origin.local.signature_slot != null) {
                        if (try resolver.siblingResult(field.ty)) |ty| return switch (ty) {
                            .record => .{ .record = ty.record },
                            .enum_type => capturedEnumField(ty.enum_type),
                            .array => .{ .array = .{ .elem = ty.array.element(), .len = ty.array.len } },
                            .integer => if (ty.integer.bits() > 64) .{ .wide = ty.integer } else .{ .scalar = .{ .integer = ty.integer } },
                            else => error.UnsupportedSignature,
                        };
                    }
                    if (try resolver.fileRecord(field.ty, .value)) |r| return .{ .record = r };
                    if (field.default_body == null) if (p.decls.get(name)) |alias| {
                        if (alias.kind == .@"const" and alias.linkage == .normal and alias.type_body == null) if (alias.value_body) |init_body| {
                            if (try p.fileCallbackField(init_body)) |ty| {
                                try p.checkDecl(alias);
                                return ty;
                            }
                        };
                    };
                    return resolver.namedField(arena, field);
                };
                if (f.selected) return resolver.selectedAlias(f, p.zir.getDeclaration(idx));
                const decl = try p.nestedAlias(f.scope, decls, p.zir.getDeclaration(idx), resolver.sema.files.platform());
                const expr = decl.value_body.?;
                if (expr.len == 1) return .{ .scalar = try Scalar.fromRef(try p.result(expr)) };
                if (expr.len == 2 and generic.captureSlot(p.zir, expr[0]) != null and try p.result(expr) == expr[0].toRef()) {
                    var direct = field;
                    direct.type_body = expr;
                    direct.ty = expr[0].toRef();
                    return f.fieldType(p, arena, direct, resolver);
                }
                if (try resolver.memberSignatureType(f, field.ty, .field)) |ty| {
                    if (ty == .array) return ty.array.asField();
                    if (ty.wordPair()) |int| return .{ .wide = int };
                    return .{ .scalar = .{ .integer = try ty.integer() } };
                }
                const key = p.zir.nullTerminatedString(decl.name);
                if (f.members.get(key)) |r| return .{ .record = r };
                if (try f.memberRecord(arena, p, key, resolver)) |r| return .{ .record = r };
                const rhs = try p.result(expr);
                if (expr.len == 2 and rhs == expr[0].toRef() and p.tag(expr[0]) == .extended and
                    p.data(expr[0]).extended.opcode == .union_decl and p.zir.getUnionDecl(expr[0]).kind == .tagged_enum)
                    return .{ .tagged = try resolver.specializedTagged(key, expr[0], f) };
                const record = if (expr.len == 3 and rhs == expr[1].toRef() and p.tag(expr[1]) == .field_ptr_load)
                    try resolver.projectedMemberRecord(f, rhs) orelse return error.UnsupportedSignature
                else if (expr.len == 2 and rhs == expr[0].toRef() and p.tag(expr[0]) == .block) blk: {
                    const selected = try resolver.conditionalMemberField(f, decl);
                    if (selected != .record) return selected;
                    break :blk selected.record;
                } else blk: {
                    const call = try generic.factoryCall(p.zir, expr[0 .. expr.len - 1], rhs);
                    break :blk try resolver.generatedRecord(decl, call.inst, f, null);
                };
                try f.members.put(arena, key, record);
                return .{ .record = record };
            }
        }
        if (field.ty != body[body.len - 2].toRef()) return error.UnsupportedSignature;
        if (@TypeOf(resolver) != @TypeOf(null) and body.len >= 4 and p.tag(body[body.len - 2]) == .optional_type and p.tag(body[body.len - 3]) == .field_ptr_load) {
            const child = body[body.len - 3];
            if (p.data(body[body.len - 2]).un_node.operand != child.toRef()) return error.UnsupportedSignature;
            try p.checkSelector(body[0 .. body.len - 1], child);
            if (try resolver.fileRecord(child.toRef(), .value)) |record| return .{ .optional_record = record };
        }
        if (body.len == 5 and p.tag(body[3]) == .optional_type and p.tag(body[1]) == .field_ptr_load)
            return try p.optionalRecordPointer(arena, field, f.owner, resolver) orelse error.UnsupportedSignature;
        if (body.len == 4 and p.tag(body[1]) == .ptr_type and p.tag(body[2]) == .ptr_type) {
            const outer = try pointer.decode(&p.zir, field.ty) orelse return error.UnsupportedSignature;
            const inner = try pointer.decode(&p.zir, body[1].toRef()) orelse return error.UnsupportedSignature;
            if (outer.elem != body[1].toRef() or inner.elem != body[0].toRef() or
                (outer.passing != .slice and outer.passing != .mutable_slice) or
                (inner.passing != .many and inner.passing != .mutable_many)) return error.UnsupportedSignature;
            const arg = try f.capture(p, generic.captureSlot(p.zir, body[0]) orelse return error.UnsupportedSignature);
            const address: Element.Address = switch (arg) {
                .type_arg => |ty| try .fromScalar(try ty.scalar(), inner.passing, false),
                .inline_struct, .record_type => blk: {
                    const d: StructFields.Declaration = if (arg == .inline_struct)
                        arg.inline_struct.declaration() orelse return error.UnsupportedSignature
                    else if (@TypeOf(resolver) != @TypeOf(null) and arg.record_type.record.factory == null and arg.record_type.record.reified == null)
                        .{ .file = resolver.sema.files.by_path.get(arg.record_type.record.file) orelse return error.MissingFile, .inst = arg.record_type.record.inst }
                    else
                        return error.UnsupportedSignature;
                    if (d.packed_scope != null or namespace.captures(&d.file.program.zir, d.inst).len != 0) return error.UnsupportedSignature;
                    const key = &d.file.program.zir.instructions.items(.data)[@backingInt(d.inst)];
                    break :blk .{ .child = null, .identity = key, .passing = inner.passing, .optional = false };
                },
                else => return error.UnsupportedSignature,
            };
            return .{ .slice = .{ .elem = .{ .address = address }, .writable = outer.passing == .mutable_slice } };
        }
        if ((body.len == 3 or body.len == 4) and p.tag(body[body.len - 2]) == .ptr_type) {
            const ty = p.data(body[body.len - 2]).ptr_type;
            if (@TypeOf(resolver) != @TypeOf(null) and body.len == 3 and ty.size == .one and field.default_body == null) {
                if (generic.captureSlot(p.zir, body[0])) |slot| probe: {
                    const binding = f.captureBinding(p, slot) catch break :probe;
                    if (binding.arg == .function_proto) {
                        const ptr = try pointer.decode(&p.zir, field.ty) orelse return error.UnsupportedSignature;
                        if (ptr.passing != .read_only or ptr.elem != body[0].toRef()) return error.UnsupportedSignature;
                        const sig = try resolver.capturedPrototype(binding.arg.function_proto);
                        return .{ .callback = .{ .known = .{ .signature = sig, .default_name = "" } } };
                    }
                }
            }
            if (ty.size == .slice and ty.flags.has_align) {
                const ptr = try pointer.aligned(&p.zir, ty);
                if (ptr.allow_zero or field.default_body != null) return error.UnsupportedSignature;
                const child = ptr.child.toIndex() orelse return error.UnsupportedSignature;
                const slot = generic.captureSlot(p.zir, child) orelse return error.UnsupportedSignature;
                const arg = try f.capture(p, slot);
                if (arg != .record_type) return error.UnsupportedSignature;
                const alignment = try pointer.byteAlignment(try p.integer(ptr.alignment));
                return .{ .slice = .{ .elem = .{ .record = arg.record_type.record }, .writable = !ptr.is_const, .alignment = alignment } };
            }
        }
        if (body.len >= 3 and p.tag(body[body.len - 2]) == .optional_type and p.tag(body[body.len - 3]) == .array_type)
            return p.autoField(arena, field, f.owner, "", null);
        if (body.len == 3 and p.tag(body[1]) == .optional_type and p.data(body[1]).un_node.operand == body[0].toRef()) {
            if (p.tag(body[0]) == .ptr_type or p.tag(body[0]) == .int_type) return p.autoField(arena, field, f.owner, "", resolver);
            // In `const Value = T; value: ?Value`, Value names the argument.
            const renamed = if (p.tag(body[0]) == .decl_val) if (try f.signatureMember(p, body[0].toRef())) |member| try f.capturedAlias(p, member) else null else null;
            if (@TypeOf(resolver) != @TypeOf(null) and renamed == null and p.tag(body[0]) == .decl_val) {
                const child = if (try f.signatureMember(p, body[0].toRef())) |member| blk: {
                    const arg = try resolver.projectedArgument(f, p.zir.getDeclaration(member)) orelse return error.UnsupportedSignature;
                    break :blk try Factory.resultRecord(arg, resolver) orelse return error.UnsupportedSignature;
                } else blk: {
                    if (try p.callbackAlias(body[0].toRef()) != null) {
                        const alias = p.decls.get(try p.declName(body[0].toRef())).?;
                        const ptr = (try p.result(alias.value_body.?)).toIndex().?;
                        return .{ .callback = .{ .optional = ptr } };
                    }
                    break :blk try resolver.fileRecord(body[0].toRef(), .value) orelse return error.UnsupportedSignature;
                };
                if (child.hasBorrow(.any)) return error.UnsupportedSignature;
                return .{ .optional_record = child };
            }
            const slot = generic.captureSlot(p.zir, body[0]);
            if (renamed orelse if (slot) |n| try f.capture(p, n) else null) |arg| {
                if (try Factory.resultRecord(arg, resolver)) |record| return .{ .optional_record = record };
                // The capture retains identity. An uninhabited payload needs no presence bit.
                if (arg == .frozen_union and arg.frozen_union.info.types.len == 0) return .{ .optional = .never };
                if (@TypeOf(resolver) != @TypeOf(null) and arg == .frozen_union) {
                    const u = (try resolver.reifiedUnionField(arg.frozen_union)).reified_union;
                    return .{ .optional_storage = .{
                        .layout = try u.storage.layout.withPresence(true),
                        .presence = u.storage.layout.size,
                        .reified = u.schema,
                        .has_slice = u.borrows,
                    } };
                }
                if (arg == .inline_enum and arg.inline_enum.tag == zero_bit) return .{ .optional = .{ .zero_enum = arg.inline_enum } };
                if (arg == .inline_enum) return .{ .optional_tag = (try capturedEnumField(arg.inline_enum)).tag };
            }
            const child = if (renamed) |arg| if (arg == .type_arg) arg.type_arg else return error.UnsupportedSignature else try f.capturedArgument(p, body[0]);
            if (child == .const_slice_table and child.const_slice_table == .nested) {
                const elem: Element = .{ .slice = .{ .child = .{ .integer = child.const_slice_table.nested }, .writable = false, .optional = false } };
                return .{ .slice = .{ .elem = elem, .writable = false, .optional = true } };
            }
            if (child.is(.void_type)) return .{ .optional = .void_value };
            if (child.is(.noreturn_type)) return .{ .optional = .never };
            if (child.is(.bool_type)) return .{ .optional = .boolean };
            if (child == .optional and child.optional == .void_value) return .{ .optional = .optional_void };
            if (child == .optional and child.optional == .integer) {
                _ = try optionalScalarElement(child.optional);
                return .{ .optional = .{ .optional_integer = child.optional.integer } };
            }
            if (child == .optional_many and child.optional_many.size == .slice and !child.optional_many.attrs.allow_zero) {
                // The inner optional uses a null pointer, so the outer one needs a tag.
                const payload: Layout = .{ .size = 16, .alignment = 8 };
                return .{ .optional_storage = .{ .layout = try payload.withPresence(true), .presence = payload.size, .has_slice = true } };
            }
            if (child == .pointer and child.pointer.size == .slice) {
                const ptr = child.pointer;
                if (ptr.attrs.is_volatile or ptr.attrs.allow_zero or ptr.sentinel != null) return error.UnsupportedSignature;
                return .{ .slice = .{ .elem = .{ .scalar = .{ .integer = ptr.child } }, .writable = !ptr.attrs.is_const, .alignment = ptr.attrs.alignment, .optional = true } };
            }
            return .{ .optional = .{ .integer = try child.integer() } };
        }
        if (body.len == 4 and p.tag(body[2]) == .optional_type and p.data(body[2]).un_node.operand == body[1].toRef()) {
            const ptr = try pointer.decode(&p.zir, body[1].toRef()) orelse return error.UnsupportedSignature;
            if (field.default_body) |default| if (default.len != 1 or try p.result(default) != .null_value) return error.UnsupportedSignature;
            if ((ptr.passing == .writable or ptr.passing == .read_only) and ptr.elem == body[0].toRef() and try f.isSelf(p, ptr.elem))
                return .{ .record_pointer = .{ .target = null, .writable = ptr.passing == .writable, .optional = true } };
            if ((ptr.passing == .writable or ptr.passing == .read_only) and ptr.elem == body[0].toRef() and p.tag(body[0]) == .decl_val) {
                const name = try p.declName(ptr.elem);
                if (try f.memberStruct(p, name) != null) return .{ .record_pointer = .{ .target = .decl(name), .writable = ptr.passing == .writable, .optional = true } };
            }
            if (try p.optionalRecordPointer(arena, field, f.owner, resolver)) |ty| return ty;
            if (!ptr.passing.isMany() or ptr.passing.terminated() or ptr.elem != body[0].toRef()) return error.UnsupportedSignature;
            const child = try f.memberStruct(p, try p.declName(ptr.elem)) orelse return error.UnsupportedSignature;
            return .{ .optional_many = .{ .child = child, .passing = ptr.passing } };
        }
        if (body.len == 3 and p.tag(body[0]) == .block_inline and p.tag(body[1]) == .ptr_type)
            return p.autoField(arena, field, f.owner, "", resolver);
        if (body.len == 3 and p.tag(body[0]) == .decl_val) alias: {
            const ptr = try pointer.decode(&p.zir, field.ty) orelse return error.UnsupportedSignature;
            if (ptr.elem != body[0].toRef()) return error.UnsupportedSignature;
            if (try f.aliasedSlice(p, ptr)) |ty| return ty;
            if (ptr.passing == .slice and try f.elementSlot(p, body[0]) != null) break :alias;
            if (@TypeOf(resolver) != @TypeOf(null) and ptr.passing == .mutable_slice)
                return .{ .slice = .{ .elem = try resolver.mutableSliceElement(ptr.elem), .writable = true } };
            return try f.memberPointerField(p, ptr) orelse p.namedPointerField(arena, f.owner, ptr);
        }
        if (body.len == 3) {
            const ptr = try pointer.decode(&p.zir, field.ty) orelse return error.UnsupportedSignature;
            if (ptr.elem != body[0].toRef()) return error.UnsupportedSignature;
            // A method-local struct captures declarations from the method's
            // enclosing specialization, without being a nested factory.
            const enclosing = if (f.origin == .local) f.origin.local.enclosing else null;
            const declaring = f.parent orelse if (enclosing) |scope| scope.factory else null;
            if (declaring) |parent| if (generic.capturedName(p.zir, namespace.captures(&p.zir, f.owner), body[0])) |name| {
                if (@TypeOf(resolver) != @TypeOf(null) and (ptr.passing == .many or ptr.passing == .mutable_many)) {
                    const child = try parent.memberStruct(p, name) orelse return error.UnsupportedSignature;
                    return .{ .many = .{ .elem = try resolver.packedChild(child, parent), .passing = ptr.passing } };
                }
                if (ptr.passing == .writable or ptr.passing == .read_only) {
                    const member = try names.findMember(&p.zir, parent.scope, p.zir.typeDecls(parent.owner), name) orelse return error.MissingMember;
                    if (try p.isThisAlias(member)) return .{ .record_pointer = .{
                        .target = null,
                        .captured = parent.record orelse return error.UnsupportedSignature,
                        .writable = ptr.passing == .writable,
                    } };
                    if (try structDecl(p, p.zir.getDeclaration(member), .probe)) |child| return .{ .record_pointer = .{
                        .target = null,
                        .local_child = child,
                        .writable = ptr.passing == .writable,
                    } };
                }
            };
            if (ptr.passing == .writable or ptr.passing == .read_only) {
                if (try f.capturedArray(p, ptr.elem)) |row| return .{ .record_pointer = .{
                    .target = null,
                    .writable = ptr.passing == .writable,
                    .array_len = row.row.leaf.len,
                    .array_scalar = row.row.leaf.elem,
                } };
                if (@TypeOf(resolver) != @TypeOf(null)) if (generic.captureSlot(p.zir, body[0])) |slot| {
                    if (namespace.captures(&p.zir, f.owner)[slot].unwrap() != .decl_val) {
                        const arg = try f.capture(p, slot);
                        if (arg == .type_arg and arg.type_arg == .optional_schema) {
                            const child = try optionalDeclaration(arg.type_arg.optional_schema);
                            return .{ .record_pointer = .{
                                .target = null,
                                .writable = ptr.passing == .writable,
                                .optional_child = child.inst,
                                .captured = try resolver.declaredRecord(child),
                            } };
                        }
                    }
                };
                const ty = try f.capturedPointer(p, body[0], field.ty, resolver);
                if (ty == .descriptor_ptr) return .{ .descriptor_ptr = ty.descriptor_ptr };
                if (ty != .single) return error.UnsupportedSignature;
                return switch (ty.single.child) {
                    .scalar => |scalar| .{ .single = .{ .child = scalar, .passing = ptr.passing } },
                    .address => |inner| .{ .address_ptr = try inner.wrap(ptr.passing, false) },
                    .enumeration => |e| blk: {
                        // The record can outlive this lowering. Resolve the declaration again on use.
                        const owner = &e.key.file.program;
                        if (owner.tag(e.key.index) != .extended or owner.data(e.key.index).extended.opcode != .enum_decl) return error.UnsupportedSignature;
                        // A type function's enum lives with the scope it captured.
                        if (e.key.capture != null and e.key.scope() == null) return error.UnsupportedSignature;
                        break :blk .{ .enum_pointer = .{ .file = e.key.file.path, .inst = e.key.index, .mutable = ty.single.writable, .alignment = ty.single.alignment, .enumeration = if (e.key.capture == null) null else e } };
                    },
                    .record => |record| .{ .record_pointer = .{ .target = null, .captured = record, .writable = ty.single.writable } },
                    .packed_record => |r| .{ .record_pointer = .{ .target = null, .captured_decl = r.decl, .writable = ty.single.writable } },
                    .incomplete => blk: {
                        const arg = try f.capture(p, generic.captureSlot(p.zir, body[0]).?);
                        if (arg != .inline_union) return error.UnsupportedSignature;
                        const u = arg.inline_union;
                        if (namespace.captures(&u.file.program.zir, u.index).len != 0) return error.UnsupportedSignature;
                        break :blk .{ .record_pointer = .{ .target = null, .captured_decl = .{ .file = u.file, .inst = u.index }, .writable = ty.single.writable } };
                    },
                    else => error.UnsupportedSignature,
                };
            }
            const many = ptr.passing == .many or ptr.passing == .mutable_many;
            if (many or ptr.passing == .slice or ptr.passing == .mutable_slice) {
                const slot = try f.elementSlot(p, body[0]) orelse return error.UnsupportedSignature;
                const arg = try f.capture(p, slot);
                const elem: Element = switch (arg) {
                    .inline_callback_type => |cb| .{ .callback = cb.sig },
                    .frozen_prototype => |proto| .{ .prototype = proto },
                    .record_pointer_type => try capturedElement(arg),
                    .inline_enum, .record_type, .type_arg => {
                        if (many) return .{ .many = try f.capturedSlice(p, body[0], field.ty, resolver) };
                        return f.sliceField(p, body[0], field.ty, resolver);
                    },
                    .inline_union => |u| if (@TypeOf(resolver) == @TypeOf(null))
                        return error.UnsupportedSignature
                    else
                        try resolver.capturedUnionSlice(u.file, u.index),
                    .inline_struct => |t| if (@TypeOf(resolver) != @TypeOf(null) and arg.packedDeclaration())
                        try resolver.capturedPackedElement(t.declared)
                    else if (t.comptimeElement()) |child|
                        // A many pointer can name an empty array without a runtime
                        // layout. Slices must still borrow the interpreter's slots.
                        if (many) child else return error.UnsupportedSignature
                    else
                        .{ .record = try Factory.resultRecord(arg, resolver) orelse return error.UnsupportedSignature },
                    else => return error.UnsupportedSignature,
                };
                if (many) return .{ .many = .{ .elem = elem, .passing = ptr.passing } };
                return .{ .slice = .{ .elem = elem, .writable = ptr.passing == .mutable_slice } };
            }
            return f.sliceField(p, body[0], field.ty, resolver);
        }
        if (body.len != 2 or p.tag(body[0]) != .typeof_builtin) return error.UnsupportedSignature;
        if (f.origin != .local) {
            if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
            return resolver.factoryQuery(f, field);
        }
        return switch (try f.capturedParameter(p, body) orelse return error.UnsupportedSignature) {
            .void_value => .void_value,
            .inline_enum => |e| capturedEnumField(e),
            .inferred => |ty| .{ .scalar = ty },
            .tuple_layout => |tuple| .{ .record = tuple.record orelse return error.UnsupportedSignature },
            .type_arg => |ty| if (ty == .array and field.default_body == null) ty.array.asField() else error.UnsupportedSignature,
            .record_type => |ty| .{ .record = ty.record },
            .inferred_record => |slice| .{ .slice = .{
                .elem = .{ .record = slice.ty.record },
                .writable = slice.passing == .mutable_slice,
                .alignment = slice.alignment,
            } },
            .inferred_pointer => |ptr| blk: {
                const slice = try Element.Slice.fromInfo(ptr);
                break :blk .{ .slice = .{ .elem = slice.element(), .writable = slice.writable, .alignment = slice.alignment } };
            },
            else => error.UnsupportedSignature,
        };
    }

    pub fn sliceField(f: *const Factory, p: *const Program, elem: Inst.Index, ref: Inst.Ref, resolver: anytype) !Record.FieldType {
        const slice = try f.capturedSlice(p, elem, ref, resolver);
        return .{ .slice = .{ .elem = slice.elem, .writable = slice.passing == .mutable_slice } };
    }

    pub fn layout(f: *Factory, arena: Allocator, p: *const Program) !*const Record {
        return f.resolveLayout(arena, p, null);
    }

    pub fn sameArguments(a: ?*const Factory, b: ?*const Factory) bool {
        var left = a;
        var right = b;
        while (left != right) {
            const x = left orelse return false;
            const y = right orelse return false;
            if (x.owner != y.owner or !x.sameNominal(y) or x.args.len != y.args.len) return false;
            for (x.args, y.args) |l, r| if (!l.sameCapture(r)) return false;
            left = x.parent;
            right = y.parent;
        }
        return true;
    }

    pub fn resolveLayout(f: *Factory, arena: Allocator, p: *const Program, resolver: anytype) !*const Record {
        if (p.data(f.owner).extended.opcode == .opaque_decl) return error.TypeMismatch;
        if (p.data(f.owner).extended.opcode == .union_decl) return error.UnsupportedSignature;
        if (f.record == null) {
            const member = if (f.parent) |parent| namespace.declaringName(&p.zir, p.zir.typeDecls(parent.owner), f.owner) else null;
            const name = if (member) |id| p.zir.nullTerminatedString(id) else "";
            f.record = try p.makeRecord(arena, name, f.owner, f, resolver) orelse return error.UnsupportedSignature;
        }
        return f.record.?;
    }

    // A nested record has its own capture slots. Compare the original
    // parameter identities in the target factory, not the slot numbers.
    fn forwardsCall(f: *const Factory, target: *const Factory, p: *const Program, body: []const Inst.Index, ref: Inst.Ref) !bool {
        if (target.origin != .file or target.parent != null or p.tag(body[2]) != .call) return false;
        const call = try generic.directCall(p.zir, body, ref, &.{});
        if (p.decls.getIndex(call.name) != target.origin.file or call.count != target.params.len) return false;
        if (try names.findMember(&p.zir, f.scope, p.zir.typeDecls(f.owner), call.name) != null) return false;
        if (target != f and try names.findMember(&p.zir, target.scope, p.zir.typeDecls(target.owner), call.name) != null) return false;
        for (target.params, 0..) |param, i| {
            const arg = call.argument(p.zir, i);
            if (arg.len != 2 or try p.result(arg) != arg[0].toRef()) return false;
            const slot = generic.captureSlot(p.zir, arg[0]) orelse return false;
            if ((try f.captureBinding(p, slot)).param != param) return false;
        }
        return true;
    }

    pub fn isSelf(f: *const Factory, p: *const Program, operand: Inst.Ref) !bool {
        const ref = try p.typeOperand(operand);
        const i = ref.toIndex() orelse return false;
        if (f.parent) |parent| if (generic.captureSlot(p.zir, i)) |slot|
            return namespace.capturedSelf(&p.zir, p.zir.typeDecls(parent.owner), f.owner, slot);
        if (p.tag(i) == .decl_val) {
            const alias = try f.signatureMember(p, ref) orelse return false;
            return p.isThisAlias(alias);
        }
        return p.tag(i) == .extended and p.data(i).extended.opcode == .this;
    }

    fn packedCarrier(f: *const Factory, p: *const Program) bool {
        if (p.data(f.owner).extended.opcode != .struct_decl or p.zir.getStructDecl(f.owner).layout != .@"packed") return false;
        // A wide single-field wrapper passes by address, not in one word.
        return f.record == null or f.record.?.layout.size <= 8;
    }

    pub fn selfType(f: *Factory, arena: Allocator, p: *const Program, operand: Inst.Ref, resolver: anytype) !?*const Record {
        if (p.data(f.owner).extended.opcode == .enum_decl or !try f.isSelf(p, operand)) return null;
        // makeRecord handles single-carrier wrappers. Multiple fields need
        // the bit offsets computed by the packed signature resolver.
        if (p.data(f.owner).extended.opcode == .struct_decl) {
            const container = p.zir.getStructDecl(f.owner);
            if (container.layout == .@"packed" and container.field_names.len > 1) return null;
        }
        const record = try f.resolveLayout(arena, p, resolver);
        return record;
    }

    pub fn memberSlice(f: *const Factory, p: *const Program, body: []const Inst.Index, resolver: anytype) !?Result.Slice {
        const alias = try f.memberPointer(p, body, resolver, .slice) orelse return null;
        return if (alias == .slice) alias.slice else null;
    }

    pub const PointerUse = enum { slice, result };

    fn memberPointer(f: *const Factory, p: *const Program, body: []const Inst.Index, resolver: anytype, comptime use: PointerUse) !?Result {
        if (body.len != 2 or try p.result(body) != body[0].toRef()) return null;
        if (generic.captureSlot(p.zir, body[0])) |slot| {
            const arg = try f.capture(p, slot);
            if (arg == .type_arg and arg.type_arg == .pointer and arg.type_arg.pointer.size == .slice) return Result.fromSlice(arg.type_arg.pointer);
            if (arg == .record_pointer_type) {
                const ptr = arg.record_pointer_type;
                if (ptr.passing == .slice and !ptr.optional) return .{ .slice = .{
                    .elem = .{ .record = ptr.ty.record },
                    .passing = ptr.passing,
                    .alignment = ptr.alignment,
                } };
            }
        }
        return f.pointerAlias(p, body[0].toRef(), resolver, use);
    }

    pub fn pointerAlias(f: *const Factory, p: *const Program, ref: Inst.Ref, resolver: anytype, comptime use: PointerUse) !?Result {
        if (p.tag(ref.toIndex() orelse return null) != .decl_val) return null;
        const idx = try f.signatureMember(p, ref) orelse return null;
        const decl = p.zir.getDeclaration(idx);
        if (decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null) return null;
        var expr = decl.value_body orelse return null;
        if (expr.len == 2 and try p.result(expr) == expr[0].toRef()) if (generic.captureSlot(p.zir, expr[0])) |slot| {
            if (generic.capturedName(p.zir, namespace.captures(&p.zir, f.owner), expr[0]) != null) return null;
            const arg = try f.capture(p, slot);
            if (arg != .type_arg or arg.type_arg != .pointer or arg.type_arg.pointer.size != .slice) return null;
            try p.checkDecl(decl);
            return Result.fromSlice(arg.type_arg.pointer);
        };
        if (expr.len == 2 and p.tag(expr[0]) == .block and try p.result(expr) == expr[0].toRef()) {
            const block = expr[0];
            const seq = p.blockBody(block);
            if (seq.len != 3 or p.tag(seq[1]) != .is_non_null or p.data(seq[1]).un_node.operand != seq[0].toRef()) return null;
            const branch = try p.conditional(block);
            if (branch.condition != seq[1].toRef()) return null;
            const arg = try f.capture(p, generic.captureSlot(p.zir, seq[0]) orelse return null);
            expr = switch (arg) {
                .null_enum => branch.no,
                .enum_arg, .unnamed_enum => branch.yes,
                else => return null,
            };
            if (expr.len == 0 or try p.breakTarget(expr[expr.len - 1]) != block) return null;
        }
        if (expr.len < 3) return null;
        const last = expr[expr.len - 2];
        if (p.tag(last) != .ptr_type or try p.result(expr) != last.toRef()) return null;
        try p.checkDecl(decl);
        const ty = p.data(last).ptr_type;
        if (!ty.flags.has_align) {
            if (expr.len != 3) return null;
            const captured = try f.capturedPointer(p, expr[0], last.toRef(), resolver);
            return captured;
        }
        const ptr = try pointer.aligned(&p.zir, ty);
        if (ptr.allow_zero or (ptr.size != .slice and (use == .slice or ptr.size != .one))) return null;
        const child = ptr.child.toIndex() orelse return null;
        const slot = generic.captureSlot(p.zir, child) orelse return null;
        for (expr[0 .. expr.len - 2]) |step| switch (p.tag(step)) {
            .optional_payload_unsafe, .ref, .decl_ref, .field_ptr, .dbg_stmt => {},
            .field_call, .int => if (step.toRef() != ptr.alignment) return null,
            else => if (step != child) return null,
        };
        const alignment = if (p.simpleAlignment(ptr.alignment)) |a|
            try a.get()
        else if (@TypeOf(resolver) != @TypeOf(null))
            try resolver.sema.aliasAlignment(resolver.file, f, decl, last)
        else
            return error.UnsupportedSignature;
        if (use == .result and ptr.size == .one) {
            var alias = try f.capturedPointerType(p, child, .{ .elem = ptr.child, .passing = ptr.passing() }, resolver);
            if (alias != .single) return error.UnsupportedSignature;
            alias.single.alignment = alignment;
            return alias;
        }
        return .{ .slice = .{ .elem = try capturedElement(try f.capture(p, slot)), .passing = ptr.passing(), .alignment = alignment } };
    }

    fn capturedOptionalRecord(f: *const Factory, p: *const Program, body: []const Inst.Index) !?*const Record {
        const opt = f.optional_element orelse return null;
        if (body.len != 2 or try p.result(body) != body[0].toRef()) return null;
        var inst = body[0];
        if (p.tag(inst) == .decl_val) {
            const member = try f.signatureMember(p, inst.toRef()) orelse return null;
            inst = try memberInitializer(p, member) orelse return null;
        }
        const slot = generic.captureSlot(p.zir, inst) orelse return null;
        const binding = try f.captureBinding(p, slot);
        return if (binding.param == f.params[opt.index]) opt.child else null;
    }

    fn capturedType(f: *const Factory, p: *const Program, body: []const Inst.Index) !?Inst.Ref {
        const ty = try f.capturedFieldType(p, body) orelse return null;
        return portableRef(ty);
    }

    // Nonbuiltin widths have no portable ZIR reference. The named
    // signature resolver consumes the full type in that case.
    fn portableRef(ty: TypeValue) ?Inst.Ref {
        if (ty.wordPair()) |int| if (int.bits() == 128) return if (int.signedness() == .signed) .i128_type else .u128_type;
        return if (ty == .ref) ty.ref else null;
    }

    fn capturedFieldType(f: *const Factory, p: *const Program, body: []const Inst.Index) !?TypeValue {
        if (body.len != 2 or try p.result(body) != body[0].toRef()) return null;
        if (p.tag(body[0]) == .decl_val) {
            const member = try f.signatureMember(p, body[0].toRef()) orelse return null;
            return f.memberType(p, member);
        }
        return f.capturedValueType(p, body[0]);
    }

    pub fn memberType(f: *const Factory, p: *const Program, idx: Inst.Index) !?TypeValue {
        const init_inst = try memberInitializer(p, idx) orelse return null;
        if (p.tag(init_inst) == .block) return f.boundType(p, init_inst);
        return f.capturedValueType(p, init_inst);
    }

    pub fn canAliasType(p: *const Program, decl: Decl) !bool {
        if (decl.kind != .@"const" or decl.linkage != .normal) return false;
        const annotation = decl.type_body orelse return true;
        return annotation.len == 1 and try p.result(annotation) == .type_type;
    }

    pub fn memberInitializer(p: *const Program, idx: Inst.Index) !?Inst.Index {
        const decl = p.zir.getDeclaration(idx);
        if (!try canAliasType(p, decl)) return null;
        const body = decl.value_body orelse return null;
        if (body.len != 2 or try p.result(body) != body[0].toRef()) return null;
        try p.checkDecl(decl);
        return body[0];
    }

    pub fn capturedProjection(p: *const Program, body: []const Inst.Index) !?struct { slot: u16, name: []const u8 } {
        if (body.len != 4 or p.tag(body[1]) != .ref or p.tag(body[2]) != .field_ptr_load) return null;
        const slot = generic.captureSlot(p.zir, body[0]) orelse return null;
        const field = p.zir.extraData(Inst.Field, p.data(body[2]).pl_node.payload_index).data;
        if (p.data(body[1]).un_tok.operand != body[0].toRef() or field.lhs != body[1].toRef() or try p.result(body) != body[2].toRef()) return null;
        return .{ .slot = slot, .name = p.zir.nullTerminatedString(field.field_name_start) };
    }

    pub fn boundFunction(f: *const Factory, p: *const Program, idx: Inst.Index) !?*const Argument.Callback {
        const value = try memberInitializer(p, idx) orelse return null;
        const slot = generic.captureSlot(p.zir, value) orelse return null;
        const arg = try f.capture(p, slot);
        return if (arg == .function) arg.function else error.ExpectedFunction;
    }

    fn capturedValueType(f: *const Factory, p: *const Program, inst: Inst.Index) !?TypeValue {
        const slot = generic.captureSlot(p.zir, inst) orelse return null;
        if (generic.capturedName(p.zir, namespace.captures(&p.zir, f.owner), inst) != null) return null;
        const arg = try f.capture(p, slot);
        if (arg != .type_arg or f.pointee != null or arg.type_arg == .pointer) return null;
        return arg.type_arg;
    }

    fn boundType(f: *const Factory, p: *const Program, block: Inst.Index) !?TypeValue {
        // Only fold a pure width comparison. No other work in the condition
        // or selected arm may disappear when resolving a signature.
        const seq = p.blockBody(block);
        if (seq.len != 4 and seq.len != 5) return null;
        if (p.tag(seq[seq.len - 1]) != .condbr) return null;
        const branch = try p.conditional(block);
        const cmp = seq[seq.len - 2];
        if (branch.condition != cmp.toRef() or p.tag(seq[1]) != .bit_size_of or p.data(seq[1]).un_node.operand != seq[0].toRef()) return null;
        const op = comparisonOp(p.tag(cmp)) orelse return null;
        const bin = p.storeOperands(cmp);
        if (bin.lhs != seq[1].toRef()) return null;
        if (seq.len == 5) {
            if (p.tag(seq[2]) != .int or bin.rhs != seq[2].toRef()) return null;
        } else if (bin.rhs.toIndex() != null) return null;
        const ty = try f.capturedValueType(p, seq[0]) orelse return null;
        const bits = (ty.wordPair() orelse try ty.integer()).bits();
        const arm = if (std.math.compare(@as(i128, bits), op, try p.integer(bin.rhs))) branch.yes else branch.no;
        if (try p.breakTarget(arm[arm.len - 1]) != block) return error.UnsupportedSignature;
        const ref = try p.result(arm);
        if (arm.len == 1 and ref.toIndex() == null) {
            _ = try Scalar.fromRef(ref);
            return p.typeValue(ref);
        }
        if (arm.len != 2 or ref != arm[0].toRef()) return null;
        return f.capturedValueType(p, arm[0]);
    }

    fn typeCapture(f: *const Factory, p: *const Program, inst: Inst.Index) !?Inst.Ref {
        return portableRef(try f.capturedValueType(p, inst) orelse return null);
    }

    // A sibling alias may erase a context parameter. Keep the selected
    // capture intact so the ordinary and generic paths see its exact type.
    fn selectedParameter(f: *const Factory, p: *const Program, ref: Inst.Ref) !?Inst.Ref {
        if (p.tag(ref.toIndex() orelse return null) != .decl_val) return null;
        const member = try f.signatureMember(p, ref) orelse return null;
        const block = try memberInitializer(p, member) orelse return null;
        // Keep a pointer alias's passing mode, alignment and sentinel.
        if (generic.captureSlot(p.zir, block)) |slot| {
            if (generic.capturedName(p.zir, namespace.captures(&p.zir, f.owner), block) != null) return null;
            const alias = try f.capture(p, slot);
            return if (alias == .type_arg and alias.type_arg == .pointer) block.toRef() else null;
        }
        if (p.tag(block) != .block) return null;
        const seq = p.blockBody(block);
        if (seq.len != 2 or p.tag(seq[1]) != .condbr) return null;
        const branch = try p.conditional(block);
        if (branch.condition != seq[0].toRef()) return null;
        const flag = try f.capture(p, generic.captureSlot(p.zir, seq[0]) orelse return null);
        if (flag != .value_arg or flag.value_arg.ty != .boolean or flag.value_arg.value != .bits) return null;
        const arm = if (flag.value_arg.value.bits != 0) branch.yes else branch.no;
        if (try p.breakTarget(arm[arm.len - 1]) != block) return null;
        const selected = try p.result(arm);
        if (arm.len == 1 and selected == .void_type) return selected;
        if (arm.len != 2 or selected != arm[0].toRef() or generic.captureSlot(p.zir, arm[0]) == null) return null;
        return selected;
    }

    pub fn capturedParameter(f: *const Factory, p: *const Program, body: []const Inst.Index) !?Argument {
        if (body.len != 2 or try p.result(body) != body[0].toRef()) return null;
        const selected = try f.selectedParameter(p, body[0].toRef()) orelse body[0].toRef();
        if (selected == .void_type) return .void_value;
        const ty = selected.toIndex().?;
        if (generic.captureSlot(p.zir, ty)) |slot| {
            const arg = try f.capture(p, slot);
            if (arg == .inline_struct and arg.inline_struct == .declared) return arg;
            if (arg == .tuple_layout and arg.tuple_layout.record != null) return arg;
            if (arg == .explicit_error_record) return arg;
            if (arg == .record_pointer_type and (arg.record_pointer_type.passing == .slice or arg.record_pointer_type.passing == .mutable_slice)) return arg;
            if (arg != .type_arg and arg != .record_type and arg != .factory_type and arg != .inline_union and arg != .inline_enum) return error.UnsupportedSignature;
            return arg;
        }
        if (p.tag(body[0]) != .typeof_builtin) return null;
        const query = p.blockBody(body[0]);
        if (query.len != 2 or try p.result(query) != query[0].toRef()) return null;
        const slot = generic.captureSlot(p.zir, query[0]) orelse return null;
        const arg = try f.capture(p, slot);
        return switch (arg) {
            .void_value, .inferred, .inferred_pointer, .tuple_layout, .inline_enum => arg,
            .inferred_array => |a| if (a.mode == .value and a.sentinel == null) .{ .type_arg = .{ .array = .{ .ty = a.ty, .sentinel = null } } } else error.UnsupportedSignature,
            .inferred_record => |r| if (r.passing == .value) .{ .record_type = r.ty } else if (r.passing.isSlice()) arg else error.UnsupportedSignature,
            .value_arg => |v| .{ .inferred = v.ty },
            else => error.UnsupportedSignature,
        };
    }

    fn fieldOwnerPrefix(f: *const Factory) []const u8 {
        const scope = f.field_scope orelse return "";
        const owner = scope.owner orelse return "";
        return owner.field_scope.?.prefix;
    }

    fn sameNominal(a: *const Factory, b: *const Factory) bool {
        if (!std.mem.eql(u8, a.fieldOwnerPrefix(), b.fieldOwnerPrefix())) return false;
        const x = a.nominal orelse return b.nominal == null;
        const y = b.nominal orelse return false;
        return x.inst == y.inst and std.mem.eql(u8, x.file, y.file);
    }

    // Within one file snapshot the declaration and its actual captures
    // identify the type. Uncaptured call arguments only specialize the call.
    pub fn sameType(a: *const Factory, b: *const Factory, p: *const Program) !bool {
        if (a == b) return true;
        if (a.owner != b.owner or !a.sameNominal(b)) return false;
        for (namespace.captures(&p.zir, a.owner), 0..) |capture_slot, i| {
            // A declaration capture (including the child's own name) belongs
            // to the specialized parent. A nested parameter only captures its value.
            if (a.parent) |parent| if (capture_slot.tag == .decl_val or capture_slot.tag == .decl_ref) {
                if (!try parent.sameType(b.parent orelse return false, p)) return false;
                continue;
            };
            const x = try a.capture(p, @intCast(i));
            const y = try b.capture(p, @intCast(i));
            if (x == .fixed or y == .fixed) {
                // A local call may return an opaque function. Its result is
                // fixed by the same declaration and identical type inputs.
                if (a.origin != .file or b.origin != .file or a.origin.file != b.origin.file or
                    a.parent != null or b.parent != null or !std.mem.eql(Inst.Index, a.params, b.params)) return error.UnsupportedCapture;
                for (a.params, a.args, b.args) |param, lhs, rhs| {
                    if (lhs == .fixed and rhs == .fixed and p.tag(param) == .call) continue;
                    if (lhs == .fixed or !lhs.sameCapture(rhs)) return error.UnsupportedCapture;
                }
                return true;
            }
            if (!x.sameCapture(y)) return false;
        }
        return true;
    }

    pub fn capturedErrorRecord(f: *const Factory, p: *const Program, ref: Inst.Ref) ?*const Element.ErrorRecord {
        const slot = generic.captureSlot(p.zir, ref.toIndex() orelse return null) orelse return null;
        const arg = f.capture(p, slot) catch return null;
        return if (arg == .explicit_error_record) arg.explicit_error_record.elem else null;
    }

    pub fn capture(f: *const Factory, p: *const Program, slot: u16) !Argument {
        // A returned namespace can close over both the slice and the
        // sibling declaration naming its element. Only the former is a
        // formal parameter, but both participate in type identity.
        const item = namespace.captures(&p.zir, f.owner)[slot].unwrap();
        if (item == .decl_val) for (f.args) |arg| {
            if (arg != .record_slice) continue;
            const slice = arg.record_slice;
            const member = try names.findMember(&p.zir, .checked, p.zir.typeDecls(slice.owner), p.zir.nullTerminatedString(item.decl_val)) orelse continue;
            if (namespace.container(&p.zir, p.zir.getDeclaration(member)) == slice.ty.record.inst) return .{ .record_type = slice.ty };
        };
        return (try f.captureBinding(p, slot)).arg;
    }

    pub fn captureBinding(f: *const Factory, p: *const Program, slot: u16) !struct { param: Inst.Index, arg: Argument } {
        const item = namespace.captures(&p.zir, f.owner)[slot].unwrap();
        if (item == .nested) return (f.parent orelse return error.UnsupportedCapture).captureBinding(p, item.nested);
        const param = switch (item) {
            .instruction, .instruction_load => |i| i,
            else => return error.UnsupportedCapture,
        };
        const index = std.mem.findScalar(Inst.Index, f.params, param) orelse return error.UnsupportedCapture;
        if (item == .instruction_load and f.args[index] != .vector_array_arg) return error.UnsupportedCapture;
        return .{ .param = param, .arg = f.args[index] };
    }
};

pub fn optionalTypeParameter(p: *const Program, param: Inst.Index) !bool {
    if (p.tag(param) != .param_comptime) return false;
    const ty = (try p.parameterType(param)).toIndex() orelse return false;
    return p.tag(ty) == .optional_type and p.data(ty).un_node.operand == .type_type;
}

pub fn parameterType(p: *const Program, param: Inst.Index) !Inst.Ref {
    const ty = p.zir.extraData(Inst.Param, p.data(param).pl_tok.payload_index);
    return p.result(p.zir.bodySlice(ty.end, ty.data.type.body_len));
}

// The enum and switch can belong to different files, each with its own ZIR.
pub fn selectCapturedEnum(p: *const Program, arena: Allocator, block: Zir.UnwrappedSwitchBlock, owner: *const Program, inst: Inst.Index, member: []const u8) !?switch_cases.Selection {
    const e = owner.zir.getEnumDecl(inst);
    if (e.nonexhaustive and (block.has_continue or switch_cases.hasCapture(block))) return null;
    var fields: switch_cases.UnionFields = .empty;
    for (e.field_names) |name| try fields.put(arena, owner.zir.nullTerminatedString(name), .void_type);
    const active = fields.getIndex(member) orelse return error.MissingMember;
    const selected = if (e.nonexhaustive)
        try switch_cases.selectOpenEnumTag(arena, p.zir, block, &fields, active)
    else
        try switch_cases.selectUnion(arena, p.zir, block, &fields, active, null);
    return selected;
}

// Bind Config(T) in the factory's file. Only a direct struct return is
// safe to inspect without evaluating the helper's body.
fn factoryOptions(p: *const Program, arena: Allocator, schema: generic.Call, args: []const Argument, caller: *const Program, call: Inst.Index, expr: []const Inst.Index) !Argument {
    if (schema.count != 1) return error.UnsupportedSignature;
    const source = try schema.typeArgument(p.zir, 0);
    if (source != .parameter or args[source.parameter] != .type_arg) return error.UnsupportedSignature;
    const index = p.decls.getIndex(schema.name) orelse return error.UnknownFunction;
    const decl = p.decls.values()[index];
    try p.checkDecl(decl);
    var site: generic.Site = .declaration;
    const spec = try p.genericSignature(decl, arena, null, null, &site) orelse return error.UnsupportedSignature;
    if (spec.params.len != 1 or !spec.params[0].isTypeArgument()) return error.UnsupportedSignature;
    var config = try p.returnedStruct(index, args[source.parameter..][0..1]) orelse return error.UnsupportedSignature;
    const record = try config.layout(arena, p);
    return caller.literalOptions(arena, p, record, call, expr);
}

pub fn literalOptions(caller: *const Program, arena: Allocator, callee: *const Program, record: *const Record, call: Inst.Index, expr: []const Inst.Index) !Argument {
    const init = (try caller.result(expr)).toIndex() orelse return error.TypeMismatch;
    for (expr[0 .. expr.len - 1]) |i| {
        if (i == init) continue;
        switch (caller.tag(i)) {
            .validate_struct_init_result_ty, .struct_init_field_type, .str, .int, .int_big, .negate => {},
            else => return error.UnsupportedExpression,
        }
    }
    return caller.recordOptions(arena, callee, record, record.literal, call, init);
}

pub fn recordOptions(caller: *const Program, arena: Allocator, callee: *const Program, record: *const Record, schema: []const u8, call: Inst.Index, init: Inst.Index) !Argument {
    if (caller.tag(init) == .struct_init_empty_result) return error.MissingMember;
    const literal = aggregate.structInit(&caller.zir, init, try arena.alloc(aggregate.InitField, record.fields.len)) catch |err| switch (err) {
        error.NoSpaceLeft => return error.MissingMember,
        else => return err,
    };
    if (literal.ty != call.toRef()) return error.TypeMismatch;
    // Serialize in declaration order, independent of initializer order.
    const fields = try arena.alloc(Option, record.fields.len);
    var initialized: usize = 0;
    for (record.fields, fields) |field, *dest| {
        const body = field.default_body orelse continue;
        if (body.len != 1) return error.UnsupportedSignature;
        dest.* = .{ .name = field.name, .value = try literalOption(callee, field.ty, try callee.result(body)) };
        initialized += 1;
    }
    for (literal.fields, 0..) |item, i| {
        const field = try record.initField(literal.fields, i);
        if (field.default_body == null) initialized += 1;
        const value: Option.Value = switch (field.ty) {
            .slice => |slice| blk: {
                if (slice.optional or slice.writable or !slice.elem.same(.byte)) return error.UnsupportedSignature;
                const str = item.operand.toIndex() orelse return error.TypeMismatch;
                if (caller.tag(str) != .str) return error.TypeMismatch;
                break :blk .{ .bytes = caller.data(str).str.get(caller.zir) };
            },
            .scalar, .optional_tag => try literalOption(caller, field.ty, item.operand),
            .wide => |ty| blk: {
                const n = try caller.integerLiteral(arena, item.operand);
                if (!n.fits(ty)) return error.OutOfRange;
                break :blk .{ .integer = .{ .ty = ty, .number = n.small } };
            },
            else => return error.UnsupportedSignature,
        };
        fields[try record.fieldIndex(item.name)] = .{ .name = field.name, .value = value };
    }
    if (initialized != fields.len) return error.MissingMember;
    return .{ .options = .{ .schema = schema, .fields = fields } };
}

fn literalOption(p: *const Program, ty: Record.FieldType, ref: Inst.Ref) !Option.Value {
    if (ty == .scalar) return p.scalarOption(ty.scalar, ref);
    if (ty != .optional_tag or ref != .null_value) return error.UnsupportedSignature;
    const backing = ty.optional_tag;
    if (backing.captured != null or backing.name.len == 0) return error.UnsupportedSignature;
    return .{ .optional_tag = .{ .file = backing.file, .owner = backing.name, .bits = null } };
}

pub fn scalarOption(p: *const Program, ty: Scalar, ref: Inst.Ref) !Option.Value {
    if (ty == .boolean) return switch (ref) {
        .bool_true, .bool_false => .{ .boolean = ref == .bool_true },
        else => error.TypeMismatch,
    };
    if (ty != .integer) return error.UnsupportedSignature;
    if (ref == .bool_true or ref == .bool_false) return error.TypeMismatch;
    const n = try p.integer(ref);
    if (!ty.integer.fits(n)) return error.OutOfRange;
    return .{ .integer = .{ .ty = ty.integer, .number = n } };
}

const AlignedPointer = struct { ty: pointer.Aligned, alignment: std.mem.Alignment };

fn alignedPointer(p: *const Program, body: []const Inst.Index, ref: Inst.Ref, resolver: anytype) !?AlignedPointer {
    if (body.len < 2) return null;
    const last = body[body.len - 2];
    if (ref != last.toRef() or p.tag(last) != .ptr_type or !p.data(last).ptr_type.flags.has_align) return null;
    const ptr = try pointer.aligned(&p.zir, p.data(last).ptr_type);
    if (ptr.size == .one) if (ptr.child.toIndex()) |child| if (p.tag(child) == .field_ptr_load) {
        const tail = try names.setPrefix(&p.zir, body[0 .. body.len - 2], ptr.child);
        if (tail.len != 0 and (tail.len != 1 or tail[0].toRef() != ptr.alignment)) return error.UnsupportedSignature;
        return .{ .ty = ptr, .alignment = try p.signatureAlignment(ptr.alignment, resolver) };
    };
    var prefix = body[0 .. body.len - 2];
    if (ptr.alignment.toIndex()) |a| {
        if (p.tag(a) == .field_ptr_load) prefix = try names.setPrefix(&p.zir, prefix, ptr.alignment);
    }
    if (prefix.len > 2) return null;
    for (prefix) |i| {
        if (ptr.alignment == i.toRef()) continue;
        if (p.tag(i) == .decl_val) if (ptr.alignment.toIndex()) |a| {
            if (p.tag(a) == .align_of and p.data(a).un_node.operand == i.toRef()) continue;
        };
        if (ptr.child == i.toRef() and ptr.size == .one and p.tag(i) == .ptr_type and p.data(i).ptr_type.size == .slice) continue;
        if (ptr.child == i.toRef() and ptr.size == .one and p.tag(i) == .error_union_type) continue;
        if (ptr.child == i.toRef() and ptr.size == .slice and generic.captureSlot(p.zir, i) != null) continue;
        if (ptr.child != i.toRef() or (p.tag(i) != .optional_type and !names.isThis(&p.zir, ptr.child) and p.tag(i) != .decl_val)) return error.UnsupportedSignature;
    }
    return .{ .ty = ptr, .alignment = try p.signatureAlignment(ptr.alignment, resolver) };
}

fn factoryArrayOperands(p: *const Program, expected: FixedArray, ref: Inst.Ref) ![]const Inst.Ref {
    const decl = p.decls.get(try p.declName(ref)) orelse return error.UnknownNamespace;
    if (decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null) return error.TypeMismatch;
    try p.checkDecl(decl);
    const body = decl.value_body orelse return error.TypeMismatch;
    const array = try p.constantArray(decl) orelse return error.TypeMismatch;
    if (array.pointer or array.init.operands.len != expected.len) return error.TypeMismatch;
    const alias = p.decls.get(try p.declName(array.init.ty)) orelse return error.UnknownNamespace;
    const actual = try Signature.arrayAlias(p, alias) orelse return error.TypeMismatch;
    if (!std.meta.eql(actual, expected)) return error.TypeMismatch;
    for (body[0 .. body.len - 1]) |i| switch (p.tag(i)) {
        .decl_val, .validate_array_init_ty, .array_init_elem_type, .int, .negate, .array_init => {},
        else => return error.UnsupportedExpression,
    };
    return array.init.operands;
}

pub fn optionalByteArgument(p: *const Program, body: []const Inst.Index, ref: Inst.Ref, outer: ?*const Factory) !?Argument {
    if (body.len == 1 and ref == .null_value) return .{ .optional_bytes = null };
    if (body.len != 2 or ref != body[0].toRef()) return null;
    if (p.tag(body[0]) == .str) return .{ .optional_bytes = p.data(body[0]).str.get(p.zir) };
    const factory_scope = outer orelse return null;
    const slot = generic.captureSlot(p.zir, body[0]) orelse return null;
    const arg = try factory_scope.capture(p, slot);
    if (arg != .optional_bytes) return error.TypeMismatch;
    return arg;
}

pub fn scalarFactory(callee: *const Program, index: usize, file: *const Files.File, arena: Allocator, call: generic.Call, files: *Files, reached: *std.ArrayList(Files.Namespace)) !?Factory {
    const p = &file.program;
    var site: generic.Site = .declaration;
    const spec = try callee.genericSignature(callee.decls.values()[index], arena, null, null, &site) orelse return null;
    const args = try arena.alloc(Argument, spec.params.len);
    const result_factory = try callee.returnedStruct(index, args) orelse return null;
    if (call.count != args.len) return error.ArgumentCount;
    for (spec.params, args, 0..) |param, *arg, pos| {
        const expr = call.argument(p.zir, pos);
        const ref = try p.result(expr);
        if (param.isTypeArgument()) {
            arg.* = try files.factoryType(arena, file, expr, ref, reached) orelse return null;
            continue;
        }
        if (param.optional and param.isStringArgument()) {
            arg.* = try p.optionalByteArgument(expr, ref, null) orelse return null;
            continue;
        }
        if (!param.is_comptime or param.optional or param.ty != .ref) return error.UnsupportedSignature;
        if (Signature.namedComptime(callee, param)) {
            if (try p.factoryEnumLiteral(expr, call.inst)) |literal| {
                arg.* = literal;
                continue;
            }
            if (expr.len != 2 or expr[0].toRef() != ref or p.tag(expr[0]) != .decl_val) return null;
            const alias = callee.decls.get(try callee.declName(param.ty.ref)) orelse return error.UnknownNamespace;
            const array = try Signature.arrayAlias(callee, alias) orelse return error.UnsupportedSignature;
            // Scalar projections check every element but never intern the returned type.
            for (try p.factoryArrayOperands(array, ref)) |item| _ = try p.scalarOption(array.elem, item);
            arg.* = .{ .inferred_array = .{ .ty = array, .mode = .value, .sentinel = null, .alignment = null, .allow_zero = false } };
            continue;
        }
        if (expr.len != 1 and (expr.len != 2 or p.tag(expr[0]) != .int or ref != expr[0].toRef())) return null;
        arg.* = try p.scalarArgument(callee.typeValue(param.ty.ref), ref);
    }
    return result_factory;
}

fn scalarArgument(p: *const Program, target: TypeValue, ref: Inst.Ref) !Argument {
    if (target.is(.comptime_int_type)) return .{ .literal = try p.integer(ref) };
    const ty = try target.scalar();
    const bits: u64 = switch (try p.scalarOption(ty, ref)) {
        .boolean => |b| @intFromBool(b),
        .integer => |v| @intCast(v.number & ty.storage().mask()),
        .literal, .tag, .optional_tag, .bytes, .byte_array, .optional_bytes, .declared, .factory_type, .null_type => unreachable,
    };
    return .{ .value_arg = .{ .ty = ty, .value = .{ .bits = bits } } };
}

/// A direct call with constant arguments and an unconditional struct return.
/// Check whole bodies for effects before binding a value or function name.
pub fn factory(callee: *const Program, index: usize, file: *const Files.File, arena: Allocator, call: generic.Call, files: *Files, reached: *std.ArrayList(Files.Namespace)) !?Factory {
    const decl = callee.decls.values()[index];
    var site: generic.Site = .declaration;
    const spec = try callee.genericSignature(decl, arena, null, null, &site) orelse return null;
    const args = try arena.alloc(Argument, spec.params.len);
    const result_factory = try callee.returnedStruct(index, args) orelse return null;
    try callee.factoryArguments(spec, args, file, arena, call, files, reached) orelse return null;
    return result_factory;
}

// Sema validates the name and all computed tags in the parameter's scope.
pub fn factoryEnumLiteral(p: *const Program, expr: []const Inst.Index, call: Inst.Index) !?Argument {
    if (expr.len != 2 or p.tag(expr[0]) != .decl_literal or try p.result(expr) != expr[0].toRef()) return null;
    const field = p.zir.extraData(Inst.Field, p.data(expr[0]).pl_node.payload_index).data;
    if (field.lhs != call.toRef()) return null;
    return .{ .enum_arg = p.zir.nullTerminatedString(field.field_name_start) };
}

pub fn factoryArguments(callee: *const Program, spec: generic.Signature, args: []Argument, file: *const Files.File, arena: Allocator, call: generic.Call, files: *Files, reached: *std.ArrayList(Files.Namespace)) !?void {
    const p = &file.program;
    if (call.count != spec.params.len) return error.ArgumentCount;
    for (spec.params, args, 0..) |param, *arg, pos| {
        const expr = call.argument(p.zir, pos);
        if (param.optional and param.isStringArgument()) {
            arg.* = try p.optionalByteArgument(expr, try p.result(expr), null) orelse return null;
            continue;
        }
        if (param.isEnumLiteralArgument() or Signature.namedComptime(callee, param)) {
            // Only platform switches can be selected here. Leave ordinary
            // comptime switches to Sema with the other computed arguments.
            const arm = p.selectedSwitch(expr, files.platform()) catch |err| switch (err) {
                error.UnsupportedExpression => return null,
                else => return err,
            };
            if (param.optional and arm.len == 1 and try p.result(arm) == .null_value) {
                arg.* = .null_enum;
                continue;
            }
            const init = (try p.result(arm)).toIndex() orelse return null;
            if (p.tag(init) == .struct_init and !param.optional and !param.isEnumLiteralArgument() and callee.tag(param.ty.ref.toIndex().?) == .decl_val) {
                const record = try callee.argumentRecord(try callee.declName(param.ty.ref)) orelse return null;
                arg.* = p.literalOptions(arena, callee, record, call.inst, arm) catch |err| switch (err) {
                    error.OutOfMemory => return err,
                    else => return null,
                };
                continue;
            }
            if (arm.len != 2 or init != arm[0]) return null;
            if (param.isEnumLiteralArgument() and p.tag(arm[0]) == .decl_val) {
                const constant = p.decls.get(try p.declName(arm[0].toRef())) orelse return null;
                arg.* = .{ .enum_arg = try p.constantEnumLiteral(constant) orelse return null };
                continue;
            }
            if (p.tag(arm[0]) == .decl_val) {
                if (param.optional or callee.tag(param.ty.ref.toIndex().?) != .decl_val) return null;
                const alias = callee.decls.get(try callee.declName(param.ty.ref)) orelse return null;
                const array = try Signature.arrayAlias(callee, alias) orelse return null;
                const operands = try p.factoryArrayOperands(array, arm[0].toRef());
                const bytes = try arena.alloc(u8, array.layout().size);
                const stride = array.elem.layout().size;
                for (operands, 0..) |item, i| {
                    if (item == .undef) return error.UnsupportedExpression;
                    try constant_data.write(p, bytes[i * stride ..][0..stride], array.elem, item);
                }
                arg.* = .{ .array_arg = .{ .ty = array, .bytes = bytes } };
                continue;
            }
            arg.* = try p.factoryEnumLiteral(arm, call.inst) orelse return null;
            continue;
        }
        if (!param.is_comptime) return null;
        if (param.ty == .any_type or (param.ty == .prototype and !param.optional)) {
            const callback = files.factoryCallback(arena, file, expr, reached) catch |err| switch (err) {
                error.MissingFile, error.OutOfMemory => return err,
                else => return if (param.ty == .any_type) null else err,
            };
            arg.* = .{ .function = callback };
            continue;
        }
        const ref = try p.result(expr);
        if (param.ty == .type_call) {
            arg.* = try callee.factoryOptions(arena, param.ty.type_call, args[0..pos], p, call.inst, expr);
            continue;
        }
        if (param.isTypeArgument()) {
            if (try p.alignedPointer(expr, ref, null)) |ptr| {
                if (ptr.ty.size != .slice) return error.UnsupportedSignature;
                arg.* = .{ .type_arg = .{ .pointer = try ptr.ty.resolve(try intType(ptr.ty.child), ptr.alignment) } };
                continue;
            }
            if (try files.factoryType(arena, file, expr, ref, reached)) |ty| {
                arg.* = ty;
                continue;
            }
            if (expr.len == 2 and ref == expr[0].toRef()) if (try p.optionalPayload(ref)) |payload| {
                arg.* = .{ .type_arg = .{ .optional = payload } };
                continue;
            };
            if (expr.len == 1 or (expr.len == 2 and ref == expr[0].toRef())) if (try pointer.decode(&p.zir, ref)) |ptr| {
                if (!ptr.passing.isSlice()) return error.UnsupportedSignature;
                arg.* = .{ .type_arg = .{ .pointer = try pointer.Info.fromPassing(try intType(ptr.elem), ptr.passing, null) } };
                continue;
            };
            if (expr.len != 1 and (expr.len != 2 or p.tag(expr[0]) != .int_type or ref != expr[0].toRef())) return null;
            const ty = p.typeValue(ref);
            if (!ty.is(.void_type)) _ = try ty.valueScalar();
            arg.* = .{ .type_arg = ty };
        } else {
            const ty = switch (param.ty) {
                .parameter => |i| if (args[i] == .type_arg) args[i].type_arg else return null,
                .ref => |ty| callee.typeValue(ty),
                else => return null,
            };
            if (expr.len != 1) {
                if (expr.len != 2 or ref != expr[0].toRef()) return null;
                switch (p.tag(expr[0])) {
                    .int => {},
                    .int_big => if (ty.wordPair() == null) return null,
                    else => return null,
                }
            }
            if (ty.wordPair()) |int| {
                const n = try p.integerLiteral(arena, ref);
                if (!n.fits(int)) return error.ArgumentOutOfRange;
                arg.* = switch (n) {
                    .small => |v| .{ .wide_int = .{ .ty = int, .number = v } },
                    .spill => |v| .{ .spill = .{ .ty = int, .number = v } },
                };
            } else arg.* = try p.scalarArgument(ty, ref);
        }
    }
    return {};
}

pub fn returnedStruct(p: *const Program, index: usize, args: []const Argument) !?Factory {
    const decl = p.decls.values()[index];
    const info = p.zir.getFnInfo((try p.result(decl.value_body.?)).toIndex().?);
    return .init(.{ .file = index }, p.returnedOwner(info) orelse return null, info.param_body[0..args.len], args);
}

pub fn returnedOwner(p: *const Program, info: Zir.FnInfo) ?Inst.Index {
    return p.returnedContainer(info, .struct_decl);
}

pub fn returnedContainer(p: *const Program, info: Zir.FnInfo, comptime kind: Inst.Extended) ?Inst.Index {
    const b = info.body;
    if (info.ret_ty_ref != .type_type or info.inferred_error_set or b.len != 5 or p.tag(b[0]) != .dbg_stmt or
        p.tag(b[2]) != .restore_err_ret_index_unconditional or p.tag(b[3]) != .dbg_stmt or
        p.tag(b[4]) != .ret_node or p.data(b[4]).un_node.operand != b[1].toRef() or
        p.tag(b[1]) != .extended or p.data(b[1]).extended.opcode != kind) return null;
    return b[1];
}

fn reifiedInt(p: *const Program, ty: generic.Type, sig: *const Signature) !Int {
    const query = ty.reify_int;
    const bin = p.storeOperands(query.inst);
    const lhs = bin.lhs.toIndex() orelse return error.UnsupportedSignature;
    const sign = switch (p.tag(lhs)) {
        .field_ptr_load => (try Signature.infoInt(sig.instance, p, query.params, lhs, "signedness")).signedness(),
        .decl_literal => sign: {
            const field = p.zir.extraData(Inst.Field, p.data(lhs).pl_node.payload_index).data;
            break :sign std.meta.stringToEnum(std.lang.Signedness, p.zir.nullTerminatedString(field.field_name_start)) orelse return error.TypeMismatch;
        },
        else => return error.UnsupportedSignature,
    };
    const bits = try Signature.dimension(sig.instance, p, query.params, bin.rhs, 0);
    if (bits > std.math.maxInt(u16) or (sign == .signed and bits == 0)) return error.UnsupportedSignature;
    return Int.init(sign, @intCast(bits));
}

fn resolveType(p: *const Program, ty: generic.Type, sig: *const Signature) !Scalar {
    const scalar = try p.resolveValueType(ty, sig);
    if (scalar == .integer and scalar.integer.isWordPair()) return error.UnsupportedSignature;
    return scalar;
}

fn resolveValueType(p: *const Program, ty: generic.Type, sig: *const Signature) !Scalar {
    const args = sig.instance;
    return switch (ty) {
        .ref => |ref| p.typeValue(ref).valueScalar(),
        .vector_child => (sig.boundType(p, ty) orelse return error.TypeMismatch).valueScalar(),
        .reify_int => blk: {
            const int = try p.reifiedInt(ty, sig);
            if (int.bits() > 128) return error.UnsupportedSignature;
            break :blk .{ .integer = int };
        },
        .parameter => |i| switch (args[i]) {
            .type_arg => |arg| arg.valueScalar(),
            .inline_enum => |e| .{ .integer = try e.runtimeTag() },
            else => error.UnsupportedSignature,
        },
        .type_of => |i| switch (args[i]) {
            .record_pointer_type, .inferred_union, .inferred_error_void, .explicit_error_void, .explicit_error_integer, .explicit_error_record, .factory_type, .partial_vector => error.UnsupportedSignature,
            .source_location, .target_cpu, .type_arg, .record_type, .type_address, .literal, .float_literal, .extended_float, .wide_int, .spill, .vector_arg, .undef_arg, .string, .optional_bytes, .options, .inline_tuple, .inline_local, .inline_struct, .inline_enum, .inline_union, .inline_callback_type, .inline_error, .inline_mask, .inline_optional, .inline_vector, .enum_arg, .unnamed_enum, .union_arg, .null_enum, .tuple, .void_value, .singleton, .function, .inferred_record => error.UnsupportedSignature,
            .many_payload, .function_proto => error.UnsupportedSignature,
            else => sig.scalarParameter(i),
        },
        .peers => |query| blk: {
            var it = query;
            var peers: ScalarPeers = .empty;
            while (it.next()) |i| switch (args[i]) {
                .float_literal => try peers.add(.float_literal, true),
                .literal, .spill => if (args[i].isLiteral()) try peers.add(.int_literal, true) else return error.UnsupportedSignature,
                .fixed, .inferred, .value_arg => try peers.add((try sig.scalarParameter(i)).peer(), args[i] == .value_arg),
                else => return error.UnsupportedSignature,
            };
            break :blk try Scalar.fromPeers(peers) orelse error.UnsupportedSignature;
        },
        .any_type, .anyerror_payload, .slice, .computed_slice, .array, .pointer, .prototype, .callback, .struct_decl, .enum_decl, .type_call, .tag_member, .choice => error.UnsupportedSignature,
    };
}

pub fn backingQuery(p: *const Program, i: Inst.Index) ?struct { ty: Inst.Ref, overlay: bool } {
    if (p.tag(i) != .optional_payload_safe and p.tag(i) != .optional_payload_unsafe) return null;
    const load = p.data(i).un_node.operand.toIndex() orelse return null;
    if (p.tag(load) != .field_ptr_load) return null;
    const field = p.zir.extraData(Inst.Field, p.data(load).pl_node.payload_index).data;
    if (!std.mem.eql(u8, p.zir.nullTerminatedString(field.field_name_start), "backing_integer")) return null;
    const ptr = field.lhs.toIndex() orelse return null;
    if (p.tag(ptr) != .field_ptr) return null;
    const info = p.zir.extraData(Inst.Field, p.data(ptr).pl_node.payload_index).data;
    const name = p.zir.nullTerminatedString(info.field_name_start);
    const overlay = std.mem.eql(u8, name, "union");
    if (!overlay and !std.mem.eql(u8, name, "struct")) return null;
    return .{ .ty = generic.typeInfoOperand(p.zir, info) orelse return null, .overlay = overlay };
}

/// @field(object, name) wraps the name in a comptime block
/// outside comptime contexts. Never skip statements in that block.
pub fn namedField(p: *const Program, i: Inst.Index) !struct { object: Inst.Ref, name: Inst.Index } {
    const field = p.zir.extraData(Inst.FieldNamed, p.data(i).pl_node.payload_index).data;
    const original = field.field_name.toIndex() orelse return error.UnsupportedExpression;
    var name = original;
    if (p.tag(name) == .block_comptime) {
        const block = p.zir.extraData(Inst.BlockComptime, p.data(name).pl_node.payload_index);
        const body = p.zir.bodySlice(block.end, block.data.body_len);
        if (body.len == 0) return error.UnsupportedExpression;
        name = (try p.result(body)).toIndex() orelse return error.UnsupportedExpression;
        // A captured name needs only the break carrying its outer reference.
        if (body.len == 1) return .{ .object = field.lhs, .name = name };
        // For &name AstGen can reuse the outer reference and emit only
        // the expected slice type check. Sema coerces the name to []const u8.
        if (body.len == 2 and p.tag(name) == .ref and p.tag(body[0]) == .validate_ref_ty and
            p.data(body[0]).un_tok.operand == .slice_const_u8_type) return .{ .object = field.lhs, .name = name };
        if (body[body.len - 2] != name) return error.UnsupportedExpression;
        // &[_]u8{...} builds a typed array before the reference coercion.
        if (p.tag(name) == .ref and p.tag(body[0]) == .validate_ref_ty and p.data(body[0]).un_tok.operand == .slice_const_u8_type) {
            for (body[1 .. body.len - 2]) |inst| switch (p.tag(inst)) {
                .int, .array_type, .array_init, .coerce_ptr_elem_ty => {},
                else => return error.UnsupportedExpression,
            };
            return .{ .object = field.lhs, .name = name };
        }
        var keep_block = false;
        for (body[0 .. body.len - 2]) |inst| switch (p.tag(inst)) {
            .ref, .int, .dbg_stmt, .str, .array_cat => {},
            .validate_ref_ty, .validate_array_init_ref_ty, .array_init_elem_type => if (p.tag(name) != .array_init_ref) return error.UnsupportedExpression,
            .elem_ptr_load => {
                const operands = try aggregate.referenceOperands(&p.zir, name) orelse return error.UnsupportedExpression;
                if (std.mem.findScalar(Inst.Ref, operands, inst.toRef()) == null) return error.UnsupportedExpression;
            },
            .decl_val => if (p.tag(name) != .call or p.zir.extraData(Inst.Call, p.data(name).pl_node.payload_index).data.callee != inst.toRef()) return error.UnsupportedExpression,
            .field_ptr_load => if (p.tag(name) != .tag_name or p.data(name).un_node.operand != inst.toRef()) return error.UnsupportedExpression,
            .extended => {
                if (generic.captureSlot(p.zir, inst) == null or p.tag(name) != .tag_name) return error.UnsupportedExpression;
                const member = p.data(name).un_node.operand.toIndex() orelse return error.UnsupportedExpression;
                if (p.tag(member) != .field_ptr_load) return error.UnsupportedExpression;
                const lhs = p.zir.extraData(Inst.Field, p.data(member).pl_node.payload_index).data.lhs;
                const base = lhs.toIndex() orelse return error.UnsupportedExpression;
                if (base != inst and !(p.tag(base) == .ref and p.data(base).un_tok.operand == inst.toRef())) return error.UnsupportedExpression;
            },
            .field_call => {
                if (p.tag(name) != .tag_name or p.data(name).un_node.operand != inst.toRef()) return error.UnsupportedExpression;
                // stringView needs the comptime context to evaluate the method.
                keep_block = true;
            },
            .field_ptr => switch (p.tag(name)) {
                .elem_ptr_load => if (p.storeOperands(name).lhs != inst.toRef()) return error.UnsupportedExpression,
                .field_call => if (p.callBodies(name).?.receiver != inst.toRef()) return error.UnsupportedExpression,
                else => return error.UnsupportedExpression,
            },
            else => return error.UnsupportedExpression,
        };
        if (keep_block) name = original;
    }
    return .{ .object = field.lhs, .name = name };
}

pub const Alignment = union(enum) {
    valid: std.mem.Alignment,
    invalid: Reason,

    pub fn resolve(n: Int.Literal) Alignment {
        const a = declaredAlignment(n) catch |err| return .{ .invalid = switch (err) {
            error.ZeroAlignment => .{ .lowering = "alignment must be >= 1" },
            error.NonPowerOfTwo => .{ .non_power_alignment = @intCast(n) },
            error.OutOfRange => .{ .out_of_range = .{ .value = n, .bits = 29 } },
        } };
        return .{ .valid = a };
    }

    pub fn get(a: Alignment) !std.mem.Alignment {
        return if (a == .valid) a.valid else error.OutOfRange;
    }
};

// The terminating break identifies the body even for shared refs like zero.
// Only closed expressions can be shared across generic instantiations.
pub fn closedAlignment(p: *const Program, body: []const Inst.Index) !?Alignment {
    const key = body[body.len - 1];
    const cache = p.local_records;
    if (cache.alignments.get(key)) |a| return a;
    const a = p.codeAlignment(body[0 .. body.len - 1], try p.result(body)) catch return null;
    try cache.alignments.put(cache.arena, key, a);
    return a;
}

pub const AlignmentIssue = struct { node: Ast.Node.Index, reason: Reason };

pub fn alignmentIssue(p: *const Program, decl: Decl) !?AlignmentIssue {
    const body = decl.align_body orelse return null;
    const a = try p.closedAlignment(body) orelse return null;
    if (a == .valid) return null;
    var buf: [1]Ast.Node.Index = undefined;
    const node = if (p.tree.fullFnProto(&buf, decl.src_node)) |proto|
        proto.ast.align_expr
    else
        p.tree.fullVarDecl(decl.src_node).?.ast.align_node;
    return .{ .node = node.unwrap().?, .reason = a.invalid };
}

pub fn declAlignment(p: *const Program, decl: Decl) !?std.mem.Alignment {
    const body = decl.align_body orelse return null;
    const a = try p.closedAlignment(body) orelse return error.UnsupportedAlignment;
    const alignment = try a.get();
    return alignment;
}

pub fn simpleAlignment(p: *const Program, value: Inst.Ref) ?Alignment {
    if (value == .bool_true or value == .bool_false) return .{ .invalid = .{ .found_bool = .{ .bits = 29 } } };
    if (value.toIndex()) |i| if (p.tag(i) == .decl_val) {
        const decl = p.decls.get(p.data(i).str_tok.get(p.zir)) orelse return null;
        if (decl.kind == .@"var") return .{ .invalid = .runtime_alignment };
    };
    return .resolve(p.integer(value) catch return null);
}

fn codeAlignment(p: *const Program, body: []const Inst.Index, ref: Inst.Ref) !Alignment {
    const inner = p.comptimeBody(ref);
    if (inner != null and body.len > 1) return error.UnsupportedAlignment;
    const steps = if (inner) |b| b[0 .. b.len - 1] else body;
    for (steps) |i| switch (p.tag(i)) {
        .decl_val, .int, .negate, .size_of, .bit_size_of, .mul, .add, .div_exact => {},
        else => return error.UnsupportedAlignment,
    };
    const value = if (inner) |b| try p.result(b) else ref;
    if (p.simpleAlignment(value)) |a| return a;
    return .resolve(try Signature.dimension(&.{}, p, &.{}, value, 0));
}

pub const Signature = struct {
    // Every cached call retains this column. Fixed array lengths and
    // dependent slice sentinels share the record slot for scalar children.
    const Named = struct {
        file: []const u8,
        ref: Inst.Ref,
        identity: ?*const Inst.Data = null,
        error_set: ?Inst.Ref = null,

        fn create(arena: Allocator, value: Named) !*const Named {
            const named = try arena.create(Named);
            named.* = value;
            return named;
        }
    };
    // Share resolved shapes across calls and retries without widening every slot.
    const NestedArray = struct {
        len: u32,
        elem: Element,
        sentinel: ?u64 = null,

        fn intern(shape: NestedArray, cache: *LocalRecords) !*const NestedArray {
            if (cache.arrays.get(shape)) |saved| return saved;
            if (shape.elem == .row) try shape.elem.row.validate();
            _ = try shape.elem.layout().array(try Array.storageCount(shape.len, shape.sentinel));
            const saved = try cache.arena.create(NestedArray);
            saved.* = shape;
            try cache.arrays.put(cache.arena, shape, saved);
            return saved;
        }
    };
    const AggregateInfo = extern union { record: ?*const Record, packed_record: *const Element.PackedElement, const_indirect: *const Element.ConstIndirect, union_storage: *const Element.UnionStorage, error_record: *const Element.ErrorRecord, enumeration: *const Enum, incomplete: ?*const Inst.Data, address: extern struct { passing: u8, flags: Element.Address.Flags, layers: u16, len: u32, leaf: extern union { identity: ?*const Inst.Data, sentinel: u64 } }, array_len: u32, nested_array: *const NestedArray, sentinel: u64, callback: *const Signature, named: *const Named, error_type: ?*const Result };
    aggregate_info: []AggregateInfo,
    nested_arrays: std.bit_set.Static(max_parameters),
    sentinel_slices: std.bit_set.Static(max_parameters),
    volatile_slices: std.bit_set.Static(max_parameters) = .empty,
    incomplete: std.bit_set.Static(max_parameters),
    address_params: std.bit_set.Static(max_parameters),
    indirect_records: std.bit_set.Static(max_parameters),
    named_params: std.bit_set.Static(max_parameters),
    named_result: ?*const Named = null,
    callbacks: std.bit_set.Static(max_parameters),
    scalars: []Scalar,
    passing: []pointer.Passing,
    alignments: []?std.mem.Alignment,
    child_alignments: []?std.mem.Alignment,
    void_params: std.bit_set.Static(max_parameters),
    error_params: std.bit_set.Static(max_parameters),
    va_lists: std.bit_set.Static(max_parameters),
    optional_pointers: std.bit_set.Static(max_parameters),
    // For *?*T, passing describes the slot and writable_children the pointer in it.
    optional_pointer_slots: std.bit_set.Static(max_parameters),
    nested_optional_pointers: std.bit_set.Static(max_parameters),
    optional_records: std.bit_set.Static(max_parameters),
    discarded: std.bit_set.Static(max_parameters),
    type_slices: std.bit_set.Static(max_parameters),
    enum_slices: std.bit_set.Static(max_parameters),
    union_slices: std.bit_set.Static(max_parameters),
    error_record_slices: std.bit_set.Static(max_parameters),
    optional_record_children: std.bit_set.Static(max_parameters),
    nested_slices: std.bit_set.Static(max_parameters),
    optional_descriptors: std.bit_set.Static(max_parameters),
    slice_tables: std.bit_set.Static(max_parameters),
    packed_tables: std.bit_set.Static(max_parameters),
    union_tables: std.bit_set.Static(max_parameters),
    writable_children: std.bit_set.Static(max_parameters),
    floats: ir.FloatAbi,
    // Two integer slots carry the bits, never an integer source type.
    extended: []Inst.Ref,
    // Source positions, before erasure and multi-word expansion. scalars holds the lane.
    vector_lens: []u16,
    // Immutable addresses occupy one slot. Retain the integer type in
    // scalars and the vector's source type argument here for replay.
    indirect_ints: std.bit_set.Static(max_parameters),
    indirect_vectors: []?u8,
    count: u8,
    variadic: bool,
    c_abi: bool,
    naked: bool,
    // Supported C signatures have one slot per argument. For by-value
    // records, aggregate_info holds the source type. Only register records
    // have a scalar carrier; MEMORY slots retain the snapshot pointer.
    record_slots: std.bit_set.Static(max_parameters),
    record_result: ?ir.Width,
    result: Result,
    instance: []const Argument,
    // Explicit align(1) and the x86 default are distinct pointer types
    // with the same guarantee. Neither changes the bare fn type.
    code_alignment: ?std.mem.Alignment = null,

    pub fn codeAlignmentBytes(sig: *const Signature) usize {
        return if (sig.code_alignment) |a| a.toByteUnits() else 1;
    }

    pub fn checkCSlot(ty: Scalar) !void {
        if (ty == .boolean or ty == .float) return;
        if (ty != .integer or !sysv.integerSlot(ty.integer.bits())) return error.UnsupportedSignature;
    }

    pub fn cRecordScalar(record: *const Record) !Scalar {
        const size = record.layout.size;
        if (record.kind == .@"extern" and record.fields.len == 1) {
            const field = record.fields[0];
            if (field.ty == .scalar and field.ty.scalar == .integer and
                sysv.integerRecord(size, record.layout.alignment, field.offset, field.ty.scalar.integer.bits())) return field.ty.scalar;
        }
        if (size > 8 or !sysv.integerSlot(@intCast(size * 8)) or !integerRecord(record)) return error.UnsupportedSignature;
        return .{ .integer = try Int.init(.unsigned, @intCast(size * 8)) };
    }

    // Transfer whole eightbytes only when natural INTEGER fields cover every
    // byte. A Point has alignment four even though its carrier is a qword.
    fn integerRecord(record: *const Record) bool {
        if (record.kind != .@"extern") return false;
        var offset: u32 = 0;
        var alignment: u32 = 1;
        for (record.fields) |field| {
            const scalar = switch (field.ty) {
                .scalar => |ty| ty,
                .array => |a| if (a.elem == .scalar) a.elem.scalar else return false,
                else => return false,
            };
            if (scalar != .integer or !sysv.integerSlot(scalar.integer.bits())) return false;
            const bytes = scalar.integer.bits() / 8;
            if (field.offset != offset or offset % bytes != 0) return false;
            alignment = @max(alignment, bytes);
            offset += bytes * if (field.ty == .array) field.ty.array.count() else @as(u32, 1);
        }
        return offset == record.layout.size and alignment == record.layout.alignment;
    }

    fn integerPair(record: *const Record) bool {
        return ir.recordHigh(record.layout.size) != null and integerRecord(record);
    }

    // More than two eightbytes without a vector carrier is SysV MEMORY.
    // Keep the accepted fields to natural integers, their arrays and pointers.
    fn memoryRecord(record: *const Record) bool {
        if (record.kind != .@"extern" or record.layout.size <= 16) return false;
        for (record.fields) |field| {
            const scalar = switch (field.ty) {
                .scalar => |ty| ty,
                .array => |a| if (a.elem == .scalar) a.elem.scalar else return false,
                .context, .optional_context, .record_pointer, .single => continue,
                else => return false,
            };
            if (scalar != .integer or !sysv.integerSlot(scalar.integer.bits())) return false;
        }
        return true;
    }

    fn checkFixedSlot(sig: *const Signature, ty: Scalar) !void {
        if (!sig.variadic) return checkCSlot(ty);
        // The variadic lowering supports only full-width scalar slots.
        switch (ty) {
            .integer => |int| _ = try varArgInt(int),
            .float => |width| if (width != .dword and width != .qword) return error.UnsupportedSignature,
            else => return error.UnsupportedSignature,
        }
    }

    pub fn checkCScalars(sig: *const Signature) !void {
        for (0..sig.count) |i| {
            if (sig.record_slots.isSet(i)) continue;
            if (sig.void_params.isSet(i) or sig.named_params.isSet(i)) return error.UnsupportedSignature;
            // A callback occupies one INTEGER slot. Its prototype checks its own slots.
            if (sig.callbacks.isSet(i)) {
                if (!sig.aggregate_info[i].callback.c_abi) return error.UnsupportedSignature;
                continue;
            }
            // Pointers occupy one INTEGER slot unless an optional adds a tag.
            const passing = sig.passing[i];
            if ((passing.isSingle() or passing.isMany() or passing == .const_array or passing == .mutable_array) and !sig.parameter(i).tagged_optional) continue;
            try sig.checkFixedSlot(try sig.callbackScalarParameter(i));
        }
        if (sig.record_result != null) return;
        switch (sig.result) {
            .plain_void, .never => {},
            .scalar => |ty| try sig.checkFixedSlot(ty),
            .slice => |ty| if (!ty.passing.isMany()) return error.UnsupportedSignature,
            .single => |ptr| if (!ptr.child.isOpaque()) return error.UnsupportedSignature,
            .optional_single => |ptr| if (!ptr.cResult()) return error.UnsupportedSignature,
            else => return error.UnsupportedSignature,
        }
    }

    pub fn useCConvention(sig: *Signature) void {
        sig.c_abi = true;
        sig.floats.result = sig.result == .scalar and sig.result.scalar == .float;
    }

    // Copies share the parameter columns after resolution. Use mutableCopy
    // to move them from lowering scratch to a retained call signature.
    pub fn init(arena: Allocator, count: usize, result_type: Result, instance: []const Argument) !Signature {
        if (count > max_parameters) return error.UnsupportedSignature;
        const sig: Signature = .{
            .aggregate_info = try arena.alloc(AggregateInfo, count),
            .nested_arrays = .empty,
            .sentinel_slices = .empty,
            .incomplete = .empty,
            .address_params = .empty,
            .indirect_records = .empty,
            .named_params = .empty,
            .callbacks = .empty,
            .scalars = try arena.alloc(Scalar, count),
            .passing = try arena.alloc(pointer.Passing, count),
            .alignments = try arena.alloc(?std.mem.Alignment, count),
            .child_alignments = try arena.alloc(?std.mem.Alignment, count),
            .void_params = .empty,
            .error_params = .empty,
            .va_lists = .empty,
            .optional_pointers = .empty,
            .optional_pointer_slots = .empty,
            .nested_optional_pointers = .empty,
            .optional_records = .empty,
            .discarded = .empty,
            .type_slices = .empty,
            .enum_slices = .empty,
            .union_slices = .empty,
            .error_record_slices = .empty,
            .optional_record_children = .empty,
            .nested_slices = .empty,
            .optional_descriptors = .empty,
            .slice_tables = .empty,
            .packed_tables = .empty,
            .union_tables = .empty,
            .writable_children = .empty,
            .floats = .empty,
            .extended = try arena.alloc(Inst.Ref, count),
            .vector_lens = try arena.alloc(u16, count),
            .indirect_ints = .empty,
            .indirect_vectors = try arena.alloc(?u8, count),
            .count = @intCast(count),
            .variadic = false,
            .c_abi = false,
            .naked = false,
            .record_slots = .empty,
            .record_result = null,
            .result = result_type,
            .instance = instance,
        };
        @memset(sig.alignments, null);
        @memset(sig.extended, .none);
        @memset(sig.vector_lens, 0);
        @memset(sig.indirect_vectors, null);
        return sig;
    }

    pub fn mutableCopy(sig: *const Signature, arena: Allocator) !Signature {
        var copy = sig.*;
        inline for (.{ "aggregate_info", "scalars", "passing", "alignments", "child_alignments", "extended", "vector_lens", "indirect_vectors" }) |name| {
            const column = @field(sig, name);
            @field(copy, name) = try arena.dupe(std.meta.Elem(@TypeOf(column)), column);
        }
        return copy;
    }

    pub fn comptimeInt(sig: *const Signature, ty: generic.Type) bool {
        return switch (ty) {
            .ref => |ref| ref == .comptime_int_type,
            .parameter => |i| sig.instance[i] == .type_arg and sig.instance[i].type_arg.is(.comptime_int_type),
            .type_of => |i| sig.instance[i].isLiteral(),
            .peers => |query| blk: {
                var it = query;
                while (it.next()) |i| if (!sig.instance[i].isLiteral()) break :blk false;
                break :blk true;
            },
            .any_type, .anyerror_payload, .slice, .computed_slice, .array, .pointer, .prototype, .callback, .struct_decl, .enum_decl, .type_call, .tag_member, .choice, .reify_int, .vector_child => false,
        };
    }

    pub fn singleton(sig: *const Signature, ty: generic.Type) ?Argument.Singleton {
        return switch (ty) {
            .ref => |ref| (TypeValue{ .ref = ref }).singleton(),
            .parameter => |i| if (sig.instance[i] == .type_arg) sig.instance[i].type_arg.singleton() else null,
            .type_of => |i| if (sig.instance[i] == .singleton) sig.instance[i].singleton else null,
            else => null,
        };
    }

    pub fn isVoid(sig: *const Signature, ty: generic.Type) bool {
        return switch (ty) {
            .ref => |ref| ref == .void_type,
            .parameter => |i| sig.instance[i] == .type_arg and sig.instance[i].type_arg.is(.void_type),
            .type_of => |i| sig.instance[i] == .void_value,
            else => false,
        };
    }

    pub fn checkCallbackParams(sig: *const Signature, p: *const Program, decl: Decl, proto: generic.Prototype, resolved: anytype, resolver: anytype) !void {
        const actual = &resolved.signature;
        const zir = p.zir;
        const info = zir.getFnInfo(proto.func);
        // The prototype decoder accepts only the default convention and .c.
        const c_convention = !generic.isRegular(zir, proto.func);
        if (actual.naked or actual.c_abi != c_convention or actual.variadic or info.total_params_len != actual.count) return error.TypeMismatch;
        for (info.param_body[0..actual.count], 0..) |param, i| {
            const ty = try proto.parameter(zir, param);
            if (sig.isVoid(ty) != actual.void_params.isSet(i)) return error.TypeMismatch;
            if (actual.void_params.isSet(i)) continue;
            if (actual.callbacks.isSet(i)) return error.TypeMismatch;
            // A union and a usize share a carrier, not a source type.
            if (try resolver.checkCallbackUnion(sig, ty, resolved.unions[i], actual.parameter(i))) continue;
            if (ty == .parameter and sig.instance[ty.parameter] == .factory_type) {
                const scope = sig.instance[ty.parameter].factory_type;
                const got = actual.parameter(i);
                if (got.passing != .value or got.elem != .union_storage) return error.TypeMismatch;
                const tagged = got.elem.union_storage.tagged orelse return error.TypeMismatch;
                if (!tagged.declaredBy(scope.factory_file.?.path, scope.owner) or
                    !try (tagged.factory orelse return error.TypeMismatch).sameType(scope.factory.?, &scope.factory_file.?.program)) return error.TypeMismatch;
                continue;
            }
            if (ty == .parameter and sig.instance[ty.parameter].packedDeclaration()) {
                const expected = sig.instance[ty.parameter].inline_struct.declared;
                const got = resolved.records[i] orelse return error.TypeMismatch;
                if (actual.passing[i] != .value or got.* != .record or got.record.specialization != null or
                    got.record.def.file != expected.file or got.record.def.ref != expected.inst.toRef()) return error.TypeMismatch;
                continue;
            }
            if (try resolver.callbackSlice(sig, ty)) |expected| {
                const passing = actual.passing[i];
                if (passing != expected.passing and !(expected.passing == .mutable_slice and passing == .slice)) return error.TypeMismatch;
                const got = actual.parameter(i);
                if (actual.optional_pointers.isSet(i) or got.alignment != expected.alignment or got.volatile_slice != expected.is_volatile or
                    got.sequenceType().sentinel() != expected.sentinel() or !got.elem.same(expected.elem)) return error.TypeMismatch;
                continue;
            }
            if (ty == .parameter and sig.instance[ty.parameter] == .inline_local) {
                const elem = try resolver.inlineSliceElement(ty.parameter);
                if (elem != .named_address or actual.optional_pointers.isSet(i)) return error.TypeMismatch;
                try resolver.checkCallbackPointer(resolved, i, .{ .incomplete = elem.named_address.identity }, elem.named_address.writable, null);
                continue;
            }
            if (ty == .parameter and sig.instance[ty.parameter] == .type_arg and sig.instance[ty.parameter].type_arg == .single_pointer) {
                const expected = try sig.instance[ty.parameter].type_arg.single_pointer.address();
                const got = actual.parameter(i);
                if (actual.optional_pointers.isSet(i) or got.passing != expected.passing or got.alignment != null or
                    !got.elem.same(expected.pointee())) return error.TypeMismatch;
                continue;
            }
            const record: ?*const Record = switch (ty) {
                .type_call => |call| blk: {
                    const computed = try resolver.computedResult(decl, call, sig.instance[0..proto.outer.len]);
                    if (computed != .record) return error.UnsupportedSignature;
                    break :blk computed.record;
                },
                .ref => |ref| try p.resultRecord(ref, resolver, null),
                .parameter => |n| if (sig.instance[n] == .record_type) sig.instance[n].record_type.record else null,
                .type_of => |n| if (sig.instance[n] == .inferred_record and sig.instance[n].inferred_record.passing == .value) sig.instance[n].inferred_record.ty.record else null,
                else => null,
            };
            if (record) |expected| {
                if (actual.passing[i] != .value or actual.optional_records.isSet(i)) return error.TypeMismatch;
                const elem = actual.parameter(i).elem;
                if (elem != .record or !elem.record.sameType(expected)) return error.TypeMismatch;
                continue;
            }
            if (ty == .pointer) {
                const ptr = ty.pointer;
                if (ptr.many) return error.UnsupportedSignature;
                const child: Element = switch (ptr.child) {
                    .type_of => |n| .{ .scalar = try p.resolveType(.{ .type_of = n }, sig) },
                    .parameter => |n| switch (sig.instance[n]) {
                        .record_type => |r| .{ .record = r.record },
                        .inline_struct => |r| .{ .record = try resolver.runtimeStruct(r) },
                        .inline_union, .inline_local => try resolver.callbackUnionPointer(n, sig.instance[n]),
                        else => .{ .scalar = try p.resolveType(.{ .parameter = n }, sig) },
                    },
                    .ref => |ref| .{ .scalar = try p.resolveType(.{ .ref = ref }, sig) },
                    .named => |n| try resolver.fileRecord(n.toRef(), .callback) orelse return error.UnsupportedSignature,
                    .capture, .computed => return error.UnsupportedSignature,
                };
                try resolver.checkCallbackPointer(resolved, i, child, ptr.writable, null);
                continue;
            }
            if (ty == .slice) {
                const got = actual.parameter(i);
                const slice = ty.slice;
                const expected: Result.Slice = if (slice.namedChild() and !slice.is_volatile and slice.sentinel == null) .{
                    .elem = .{ .record = try p.sliceParameterRecord(slice.elem, resolver, null) orelse return error.UnsupportedSignature },
                    .passing = .forSlice(!slice.writable, false),
                } else try sig.resolveSlice(slice);
                if (got.passing != expected.passing or got.alignment != null or got.sequenceType().sentinel() != expected.sentinel() or
                    !got.elem.same(expected.elem)) return error.TypeMismatch;
                continue;
            }
            if (try resolver.callbackArray(sig, ty)) |expected| {
                // The callback may read a mutable context through a const pointer.
                const passing = actual.passing[i];
                if (passing != expected.passing and !(expected.passing == .mutable_array and passing == .const_array)) return error.TypeMismatch;
                const got = actual.parameter(i);
                if (actual.optional_pointers.isSet(i) or got.alignment != expected.alignment or
                    got.array_len != expected.array_len or got.sentinel_bits != expected.sentinel_bits or
                    !got.elem.same(expected.elem)) return error.TypeMismatch;
                continue;
            }
            if (ty == .type_of and sig.instance[ty.type_of] == .inferred_single) {
                const expected = sig.instance[ty.type_of].inferred_single;
                if (expected.is_volatile or expected.allow_zero) return error.UnsupportedSignature;
                try resolver.checkCallbackPointer(resolved, i, expected.child, expected.writable, expected.alignment);
                continue;
            }
            if (ty == .type_of and sig.instance[ty.type_of] == .inferred_record) {
                const expected = sig.instance[ty.type_of].inferred_record;
                if (!expected.passing.isSingle()) return error.UnsupportedSignature;
                try resolver.checkCallbackPointer(resolved, i, .{ .record = expected.ty.record }, expected.passing == .writable, expected.alignment);
                continue;
            }
            if (sig.boundPointer(ty)) |expected| {
                if (expected.size != .slice) return error.TypeMismatch;
                const got = actual.parameter(i);
                const passing = expected.passing();
                if (got.passing != passing and !(passing == .mutable_slice and got.passing == .slice)) return error.TypeMismatch;
                if (got.alignment != expected.attrs.alignment or got.sequenceType().sentinel() != expected.sentinel or
                    !got.elem.same(.{ .scalar = .{ .integer = expected.child } })) return error.TypeMismatch;
                continue;
            }
            if (ty == .parameter and sig.instance[ty.parameter] == .inline_enum) {
                const got = resolved.enums[i] orelse return error.TypeMismatch;
                if (!got.sameType(sig.instance[ty.parameter].inline_enum)) return error.TypeMismatch;
            }
            if (actual.error_params.isSet(i) or actual.passing[i] != .value or actual.aggregate_info[i].record != null or
                !std.meta.eql(try p.resolveType(ty, sig), actual.scalars[i])) return error.TypeMismatch;
        }
    }

    pub fn checkCallback(sig: *const Signature, p: *const Program, decl: Decl, proto: generic.Prototype, resolved: anytype, resolver: anytype, source: ?Files.Decl) !void {
        try sig.checkCallbackParams(p, decl, proto, resolved, resolver);
        const actual = &resolved.signature;
        const zir = p.zir;
        const info = zir.getFnInfo(proto.func);
        if (info.ret_ty_ref.toIndex()) |i| if (p.tag(i) == .error_union_type) {
            const bin = p.storeOperands(i);
            const expected: Result = expected: {
                for (proto.outer, 0..) |param, slot| if (bin.rhs == param.toRef() and sig.instance[slot] == .inline_enum) {
                    const ty = resolved.result_enum orelse return error.TypeMismatch;
                    if (!ty.sameType(sig.instance[slot].inline_enum)) return error.TypeMismatch;
                    break :expected try Result.errorScalar(.{ .integer = try ty.runtimeTag() }, try p.errorSet(bin.lhs, resolver));
                };
                if (resolved.result_enum != null) return error.UnsupportedSignature;
                if (bin.rhs == .void_type) {
                    for (proto.outer, 0..) |param, slot| if (bin.lhs == param.toRef()) {
                        break :expected .{ .error_void = try resolver.parameterSet(slot, sig.instance[slot]) };
                    };
                }
                for (proto.outer, 0..) |param, slot| if (bin.rhs == param.toRef() and sig.instance[slot] == .type_arg) {
                    break :expected try Result.errorScalar(try sig.instance[slot].type_arg.scalar(), try p.errorSet(bin.lhs, resolver));
                };
                break :expected try p.callbackResult(info.ret_ty_ref, resolver, null, &.{}, null);
            };
            // A comptime callback is called directly, so widening the error
            // set doesn't require matching indirect-call status codes.
            if (expected == .error_void and actual.result == .error_void) {
                const dest = expected.error_void orelse return;
                const set = actual.result.error_void orelse try resolver.callbackErrors(source orelse return error.TypeMismatch);
                if (dest.missing(set) != null) return error.TypeMismatch;
                return;
            }
            if (!expected.same(actual.result)) return error.TypeMismatch;
            return;
        };
        if (resolved.result_enum != null) return error.UnsupportedSignature;
        if (try p.callbackRecord(info.ret_ty_ref, resolver, null)) |record| {
            if (actual.result != .record or !actual.result.record.sameType(record)) return error.TypeMismatch;
            return;
        }
        const ret = try proto.result(zir);
        const expected: Result = if (ret == .ref and ret.ref == .noreturn_type) .never else if (sig.isVoid(ret)) .plain_void else .{ .scalar = try p.resolveType(ret, sig) };
        if (!std.meta.eql(expected, actual.result)) return error.TypeMismatch;
    }

    fn arrayTypeValue(instance: []const Argument, p: *const Program, params: []const Inst.Index, ref: Inst.Ref) !TypeValue {
        if (ref.toIndex()) |i| if (p.tag(i) == .typeof_builtin) {
            const arg = instance[try generic.typeOfParameter(p.zir, i, params)];
            const ty = switch (arg) {
                .inferred => |scalar| scalar,
                .value_arg => |value| value.ty,
                else => return error.UnsupportedSignature,
            };
            if (ty != .integer) return error.UnsupportedSignature;
            return if (ty.integer.isWordPair()) .{ .layout_int = ty.integer } else .{ .small = ty.integer };
        };
        if (ref.toIndex()) |i| if (std.mem.findScalar(Inst.Index, params, i)) |index| {
            const arg = instance[index];
            if (arg != .type_arg) return error.UnsupportedSignature;
            return arg.type_arg;
        };
        return p.typeValue(ref);
    }

    fn infoInt(instance: []const Argument, p: *const Program, params: []const Inst.Index, i: Inst.Index, name: []const u8) !Int {
        const ref = generic.typeInfoMember(p.zir, i, "int", name) orelse return error.UnsupportedSignature;
        if (ref.toIndex()) |query| if (p.tag(query) == .typeof_builtin) {
            const body = p.blockBody(query);
            if (body.len != 1) return error.UnsupportedSignature;
            const param = (try generic.operand(p.zir, query, body[0])).toIndex() orelse return error.UnsupportedSignature;
            const arg = instance[std.mem.findScalar(Inst.Index, params, param) orelse return error.UnsupportedSignature];
            if (arg != .inferred or arg.inferred != .integer) return error.UnsupportedSignature;
            return arg.inferred.integer;
        };
        const ty = try arrayTypeValue(instance, p, params, ref);
        return if (ty == .layout_int) ty.layout_int else ty.integer();
    }

    fn dimension(instance: []const Argument, p: *const Program, params: []const Inst.Index, ref: Inst.Ref, depth: u32) !u64 {
        return resolvedDimension(instance, p, params, ref, depth, null);
    }

    fn resolvedDimension(instance: []const Argument, p: *const Program, params: []const Inst.Index, ref: Inst.Ref, depth: u32, resolver: anytype) !u64 {
        if (depth >= 64) return error.UnsupportedSignature;
        if (ref.toIndex()) |i| switch (p.tag(i)) {
            .param_comptime => {
                const arg = instance[std.mem.findScalar(Inst.Index, params, i) orelse return error.UnsupportedSignature];
                if (arg == .literal) return std.math.cast(u64, arg.literal) orelse error.OutOfRange;
                if (arg != .value_arg or arg.value_arg.ty != .integer or arg.value_arg.ty.integer.signedness() != .unsigned) return error.UnsupportedSignature;
                return arg.value_arg.integerBits();
            },
            .size_of, .bit_size_of => {
                const operand = p.data(i).un_node.operand;
                // Only the size query sees the tag. Array elements retain enum identity.
                if (p.tag(i) == .bit_size_of) if (operand.toIndex()) |param| {
                    if (std.mem.findScalar(Inst.Index, params, param)) |slot| {
                        if (instance[slot] == .inline_enum) return instance[slot].inline_enum.tag.bits();
                    }
                };
                const value = try arrayTypeValue(instance, p, params, operand);
                if (value == .layout_int and p.tag(i) == .bit_size_of) return value.layout_int.bits();
                const ty = try value.integer();
                return if (p.tag(i) == .bit_size_of) ty.bits() else if (ty == zero_bit) 0 else (Scalar{ .integer = ty }).layout().size;
            },
            .shl => {
                const bin = p.storeOperands(i);
                // A typed left operand can discard high bits at its own width.
                const lhs = std.math.cast(u64, try p.integer(bin.lhs)) orelse return error.OutOfRange;
                var count = bin.rhs;
                if (count.toIndex()) |rhs| if (p.tag(rhs) == .as_shift_operand) {
                    count = p.zir.extraData(Inst.As, p.data(rhs).pl_node.payload_index).data.operand;
                };
                const shift = try resolvedDimension(instance, p, params, count, depth + 1, resolver);
                return std.math.shlExact(u64, lhs, std.math.cast(u6, shift) orelse return error.Overflow);
            },
            .div, .div_exact, .div_ceil, .add, .sub, .mul => {
                const bin = p.storeOperands(i);
                const lhs = try resolvedDimension(instance, p, params, bin.lhs, depth + 1, resolver);
                const rhs = try resolvedDimension(instance, p, params, bin.rhs, depth + 1, resolver);
                if (p.tag(i) == .add) return std.math.add(u64, lhs, rhs);
                if (p.tag(i) == .sub) return std.math.sub(u64, lhs, rhs);
                if (p.tag(i) == .mul) return std.math.mul(u64, lhs, rhs);
                if (rhs == 0 or (p.tag(i) == .div_exact and lhs % rhs != 0)) return error.UnsupportedSignature;
                if (p.tag(i) == .div_ceil) return @divCeil(lhs, rhs);
                return lhs / rhs;
            },
            .field_ptr_load => {
                const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
                if (@TypeOf(resolver) != @TypeOf(null)) if (field.lhs.toIndex()) |ptr| if (p.tag(ptr) == .ref) {
                    const param = p.data(ptr).un_tok.operand.toIndex() orelse return error.UnsupportedSignature;
                    const arg = instance[std.mem.findScalar(Inst.Index, params, param) orelse return error.UnsupportedSignature];
                    switch (arg) {
                        .factory_type, .record_type, .inline_struct => return resolver.memberDimension(arg, p.zir.nullTerminatedString(field.field_name_start)),
                        else => {},
                    }
                };
                if (std.mem.eql(u8, p.zir.nullTerminatedString(field.field_name_start), "len")) {
                    const owner = field.lhs.toIndex() orelse return error.UnsupportedSignature;
                    if (p.tag(owner) == .field_ptr) {
                        const member = p.zir.extraData(Inst.Field, p.data(owner).pl_node.payload_index).data;
                        const ty = generic.typeInfoField(p.zir, member, "struct", "field_names") orelse return error.UnsupportedSignature;
                        const param = ty.toIndex() orelse return error.UnsupportedSignature;
                        const arg = instance[std.mem.findScalar(Inst.Index, params, param) orelse return error.UnsupportedSignature];
                        return switch (arg) {
                            .record_type => |r| r.record.fields.len,
                            .inline_struct => |fields| fields.len(),
                            else => error.UnsupportedSignature,
                        };
                    }
                    if (p.tag(owner) != .ref) return error.UnsupportedSignature;
                    const param = p.data(owner).un_tok.operand.toIndex() orelse return error.UnsupportedSignature;
                    const slot = std.mem.findScalar(Inst.Index, params, param) orelse return error.UnsupportedSignature;
                    const arg = instance[slot];
                    if (@TypeOf(resolver) != @TypeOf(null) and arg == .inline_local) return resolver.inlineArrayLength(slot, p.tag(param) == .param_comptime);
                    if (@TypeOf(resolver) != @TypeOf(null) and arg == .inline_tuple and arg.inline_tuple == null) return resolver.inlineTupleLength(slot);
                    if (arg == .tuple) return arg.tuple.len;
                    if (arg == .string) return arg.string.len;
                    if (arg != .inferred_array) return error.UnsupportedSignature;
                    return arg.inferred_array.ty.len;
                }
                return (try infoInt(instance, p, params, i, "bits")).bits();
            },
            else => {},
        };
        return std.math.cast(u64, try p.integer(ref)) orelse error.OutOfRange;
    }

    pub fn arrayAlias(p: *const Program, decl: Decl) !?FixedArray {
        if (decl.kind != .@"const" or decl.type_body != null) return null;
        const body = decl.value_body orelse return null;
        const ref = try p.result(body);
        if (p.tag(ref.toIndex() orelse return null) != .array_type) return null;
        try p.checkDecl(decl);
        const array = try generic.fixedArray(p.zir, body[0 .. body.len - 1], ref, &.{}) orelse return null;
        const fixed = try fixedArray(&.{}, p, array);
        return fixed;
    }

    fn fixedArray(instance: []const Argument, p: *const Program, array: generic.Array) !FixedArray {
        return fixedArrayLen(instance, p, array, try dimension(instance, p, array.params, array.len, 0), null);
    }

    fn arrayElement(instance: []const Argument, p: *const Program, params: []const Inst.Index, child: Inst.Ref, resolver: anytype) !Element {
        if (child.toIndex()) |i| if (std.mem.findScalar(Inst.Index, params, i)) |index| {
            if (instance[index] == .record_type) return .{ .record = instance[index].record_type.record };
            if (instance[index] == .inline_local and @TypeOf(resolver) != @TypeOf(null)) return resolver.inlineSliceElement(index);
        };
        var elem = try arrayTypeValue(instance, p, params, child);
        if (@TypeOf(resolver) != @TypeOf(null) and elem == .ref) if (resolver.enclosing) |scope| if (scope.factory) |f| {
            if (elem.ref.toIndex()) |i| elem = try f.capturedValueType(p, i) orelse elem;
        };
        if (elem == .pointer and elem.pointer.size == .slice and !elem.pointer.attrs.is_volatile)
            return .{ .slice = try .fromInfo(elem.pointer) };
        if (elem == .vector) return .{ .vector = elem.vector };
        if (elem == .ref) if (elem.ref.toIndex()) |i| {
            if (p.tag(i) == .ptr_type) if (try pointer.decode(&p.zir, elem.ref)) |ptr| {
                if (@TypeOf(resolver) != @TypeOf(null)) if (try resolver.enumSliceRow(ptr)) |row| return row;
                return Element.sliceType(ptr);
            };
            if (p.tag(i) == .vector_type) {
                const bin = p.storeOperands(i);
                const count = try dimension(instance, p, params, bin.lhs, 0);
                const lane = try arrayTypeValue(instance, p, params, bin.rhs);
                return .{ .vector = .{ .len = std.math.cast(u32, count) orelse return error.UnsupportedSignature, .lane = try lane.vectorLane() } };
            }
            if (@TypeOf(resolver) != @TypeOf(null) and (p.namedSignatureType(i) or generic.captureSlot(p.zir, i) != null)) {
                const record = switch (try resolver.signatureType(child)) {
                    .vector => |v| return .{ .vector = v },
                    .integer => |int| return .{ .scalar = try .fromElementRef(try intRef(int)) },
                    .record => |r| r,
                    .file_record => try resolver.fileRecord(child, .value) orelse return error.UnsupportedSignature,
                    else => return error.UnsupportedSignature,
                };
                return .{ .record = record };
            }
        };
        return .{ .scalar = if (elem.is(.void_type)) .void_value else try elem.scalar() };
    }

    fn arrayResult(instance: []const Argument, p: *const Program, array: generic.Array, len: u64, resolver: anytype, decl: Decl) !Result.ArrayPayload {
        if (array.elem.toIndex()) |i| if (p.tag(i) == .optional_type) {
            const child = p.data(i).un_node.operand;
            if (child.toIndex()) |idx| if (p.tag(idx) == .decl_val) {
                const elem = try arrayElement(instance, p, array.params, child, resolver);
                if (elem != .record or elem.record.hasBorrow(.any)) return error.UnsupportedSignature;
                _ = try (try elem.layout().withPresence(true)).array(len);
                return .{ .elem = elem, .len = std.math.cast(u32, len) orelse return error.UnsupportedSignature, .optional_elements = true };
            };
        };
        const elem: Element = elem: {
            if (array.elem_call) |call| {
                if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                break :elem switch (try resolver.computedResult(decl, call, instance)) {
                    .record => |record| .{ .record = record },
                    .scalar => |scalar| .{ .scalar = scalar },
                    else => return error.UnsupportedSignature,
                };
            }
            if (array.elem.toIndex()) |i| if (p.tag(i) == .array_type) {
                const row = try p.arrayType(array.elem);
                const width = try dimension(instance, p, array.params, row.len, 0);
                const scalar = try (try arrayTypeValue(instance, p, array.params, row.elem_type)).scalar();
                const leaf: FixedArray = switch (scalar) {
                    .integer => |int| try .init(int, width),
                    .float => .{ .elem = scalar, .len = std.math.cast(u32, width) orelse return error.UnsupportedSignature },
                    else => return error.UnsupportedSignature,
                };
                break :elem .{ .row = .{ .leaf = leaf, .rows = null } };
            };
            if (@TypeOf(resolver) != @TypeOf(null)) if (try resolver.siblingArray(array.elem)) |ty| {
                if (ty == .array) break :elem .{ .row = .{ .leaf = ty.array.ty, .rows = null, .sentinel = ty.array.sentinel } };
            };
            break :elem try arrayElement(instance, p, array.params, array.elem, resolver);
        };
        if (elem == .vector) return .vectors(elem.vector, std.math.cast(u32, len) orelse return error.UnsupportedSignature);
        if (elem == .scalar) switch (elem.scalar) {
            .integer => |int| return .fixed(try .init(int, len)),
            .boolean, .float => {},
            else => return error.UnsupportedSignature,
        };
        if (elem == .row) try elem.row.validate();
        _ = try elem.layout().array(len);
        return .{ .elem = elem, .len = std.math.cast(u32, len) orelse return error.UnsupportedSignature };
    }

    fn fixedArrayLen(instance: []const Argument, p: *const Program, array: generic.Array, len: u64, resolver: anytype) !FixedArray {
        if (@TypeOf(resolver) != @TypeOf(null)) if (array.elem.toIndex()) |i| if (generic.captureSlot(p.zir, i)) |slot| {
            const elem = try resolver.capturedSliceElement(slot);
            if (elem == .scalar and elem.scalar == .float) {
                _ = try elem.layout().array(len);
                return .{ .elem = elem.scalar, .len = std.math.cast(u32, len) orelse return error.UnsupportedSignature };
            }
            if (elem != .scalar or elem.scalar != .integer) return error.UnsupportedSignature;
            return .initMode(elem.scalar.integer, len, array.mode);
        };
        const elem = if (@TypeOf(resolver) != @TypeOf(null) and array.elem.toIndex() != null and p.namedSignatureType(array.elem.toIndex().?)) blk: {
            const ty = try resolver.signatureType(array.elem);
            if (ty != .integer) return error.UnsupportedSignature;
            break :blk ty.integer;
        } else blk: {
            const ty = try arrayTypeValue(instance, p, array.params, array.elem);
            break :blk ty.wordPair() orelse try ty.integer();
        };
        return .initMode(elem, len, array.mode);
    }

    /// An array type as the element of a pointer to an array or of a slice.
    fn rowElement(p: *const Program, array: generic.Array, count: u64, resolver: anytype) !Element {
        const len = std.math.cast(u32, count) orelse return error.UnsupportedSignature;
        var rows: ?u32 = null;
        var leaf = array;
        var width = count;
        if (array.elem.toIndex()) |i| if (p.tag(i) == .array_type) {
            const row = try p.arrayType(array.elem);
            if (row.sentinel != .none) return error.UnsupportedSignature;
            rows = len;
            leaf.elem = row.elem_type;
            width = try resolvedDimension(&.{}, p, array.params, row.len, 0, resolver);
        };
        if (leaf.elem == .bool_type) {
            const row: Element.Row = .{ .leaf = .{ .elem = .boolean, .len = std.math.cast(u32, width) orelse return error.UnsupportedSignature }, .rows = rows };
            try row.validate();
            return .{ .row = row };
        }
        if (@TypeOf(resolver) != @TypeOf(null)) if (leaf.elem.toIndex()) |i| if (p.namedSignatureType(i)) {
            const ty = try resolver.signatureType(leaf.elem);
            if (ty == .enum_type) {
                const inner = std.math.cast(u32, width) orelse return error.UnsupportedSignature;
                return .{ .enum_row = if (rows) |n| try .init(ty.enum_type, n, inner) else try .init(ty.enum_type, inner, null) };
            }
        };
        const row: Element.Row = .{ .leaf = try fixedArrayLen(&.{}, p, leaf, width, resolver), .rows = rows };
        try row.validate();
        return .{ .row = row };
    }

    fn arrayDimension(instance: []const Argument, p: *const Program, array: generic.Array, resolver: anytype) !u64 {
        const captured = if (array.len.toIndex()) |i| generic.captureSlot(p.zir, i) != null else false;
        if (array.named_len or captured) {
            if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
            return resolver.namedDimension(array.len);
        }
        return resolvedDimension(instance, p, array.params, array.len, 0, resolver);
    }

    fn aggregateArrayParameter(sig: *Signature, index: usize, elem: Element, count: u64, mode: generic.Array.Mode, resolver: anytype) !void {
        // A by-value argument snapshots the elements, not their pointees.
        if (mode != .value and (elem != .record or elem.record.hasBorrow(.any))) return error.UnsupportedSignature;
        const len = std.math.cast(u32, count) orelse return error.UnsupportedSignature;
        _ = try elem.layout().array(count);
        const shape = try resolver.sema.symbols.create(NestedArray);
        shape.* = .{ .elem = elem, .len = len };
        sig.nested_arrays.set(index);
        sig.aggregate_info[index] = .{ .nested_array = shape };
        sig.passing[index] = arrayPassing(mode);
    }

    fn optionalArrayParameter(sig: *Signature, index: usize, p: *const Program, array: generic.Array, resolver: anytype) !void {
        try sig.fixedArrayParameter(index, p, array, resolver);
        if (sig.nested_arrays.isSet(index)) return error.UnsupportedSignature;
        sig.optional_pointers.set(index);
    }

    fn fixedArrayParameter(sig: *Signature, index: usize, p: *const Program, array: generic.Array, resolver: anytype) !void {
        const count = if (@TypeOf(resolver) != @TypeOf(null) and array.named_len)
            try resolver.signatureDimension(array.len, array.params, sig.instance)
        else
            try arrayDimension(sig.instance, p, array, resolver);
        const len = std.math.cast(u32, count) orelse return error.UnsupportedSignature;
        if (array.mode != .value and array.elem == .bool_type) return sig.arrayParameter(index, .{ .elem = .boolean, .len = len }, array.mode);
        if (try pointer.decode(&p.zir, array.elem)) |ptr| {
            if (ptr.passing.isSlice()) {
                const shape: NestedArray = .{ .len = len, .elem = try Element.sliceElement(p, ptr) };
                sig.passing[index] = arrayPassing(array.mode);
                sig.nested_arrays.set(index);
                sig.aggregate_info[index] = .{ .nested_array = try shape.intern(p.local_records) };
                return;
            }
            if (array.mode != .value) return error.UnsupportedSignature;
            return sig.addressArrayParameter(index, p, .{ .len = len, .elem = try .decode(ptr) }, .value);
        }
        if (array.elem.toIndex()) |i| if (p.tag(i) == .optional_type) {
            const elem = try p.optionalElement(array.elem) orelse return error.UnsupportedSignature;
            _ = try elem.layout().array(len);
            if (elem == .scalar and elem.scalar == .optional) return sig.arrayParameter(index, .{ .len = len, .elem = elem.scalar }, array.mode);
            if (elem != .wide_optional or array.mode != .value) return error.UnsupportedSignature;
            const shape: NestedArray = .{ .len = len, .elem = elem };
            sig.arrayParameter(index, .{ .len = len, .elem = elem.wide_optional.scalar() }, .value);
            sig.nested_arrays.set(index);
            sig.aggregate_info[index] = .{ .nested_array = try shape.intern(p.local_records) };
            return;
        };
        if (@TypeOf(resolver) != @TypeOf(null)) if (array.elem.toIndex()) |i| if (p.namedSignatureType(i)) {
            const ty = try resolver.signatureTypeFor(array.elem, .parameter);
            if (ty == .record or ty == .file_record) {
                const record = if (ty == .record) ty.record else try resolver.fileRecord(array.elem, .value) orelse return error.UnsupportedSignature;
                return sig.aggregateArrayParameter(index, .{ .record = record }, len, array.mode, resolver);
            }
            if (ty == .union_type and ty.union_type.kind == .tagged and !ty.union_type.comptime_payload) {
                const elem = try resolver.unionElementType(ty.union_type.file, ty.union_type.owner);
                return sig.aggregateArrayParameter(index, elem, len, array.mode, resolver);
            }
            if (ty == .integer) return sig.arrayParameter(index, try .initMode(ty.integer, len, array.mode), array.mode);
            if (ty == .parameter_scalar and ty.parameter_scalar == .optional) {
                const elem = try optionalScalarElement(ty.parameter_scalar.optional);
                _ = try elem.layout().array(len);
                return sig.arrayParameter(index, .{ .len = len, .elem = elem.scalar }, array.mode);
            }
            if (ty == .array) {
                const shape: NestedArray = .{ .len = len, .elem = .{ .row = .{ .leaf = ty.array, .rows = null } } };
                sig.arrayParameter(index, .{ .elem = ty.array.elem, .len = len }, array.mode);
                sig.nested_arrays.set(index);
                sig.aggregate_info[index] = .{ .nested_array = try shape.intern(p.local_records) };
                return;
            }
            if (ty == .vector) return sig.vectorArrayParameter(index, p, .{ .len = len, .inner = null, .vector = ty.vector }, array.mode);
            if (ty != .enum_type) return error.UnsupportedSignature;
            const backing = try ty.enum_type.runtimeTag();
            const elem: Element = .{ .enumeration = ty.enum_type };
            _ = try elem.layout().array(len);
            sig.arrayParameter(index, .{ .elem = .{ .integer = backing }, .len = len }, array.mode);
            const shape = try resolver.sema.symbols.create(NestedArray);
            shape.* = .{ .elem = elem, .len = len };
            sig.nested_arrays.set(index);
            sig.aggregate_info[index] = .{ .nested_array = shape };
            return;
        };
        var child = array.elem;
        if (array.mode != .value) {
            const nested = if (child.toIndex()) |i| switch (p.tag(i)) {
                .array_type, .vector_type => true,
                .param_comptime => (try arrayTypeValue(sig.instance, p, array.params, child)) == .vector,
                else => false,
            } else false;
            if (!nested) return sig.arrayParameter(index, try fixedArrayLen(sig.instance, p, array, count, resolver), array.mode);
        }
        var leaf: ?u32 = null;
        var rows: ?u32 = null;
        var planes: ?u32 = null;
        while (child.toIndex()) |i| {
            if (p.tag(i) != .array_type) break;
            const row = try p.arrayType(child);
            if (planes != null) return error.UnsupportedSignature;
            planes = rows;
            rows = leaf;
            leaf = std.math.cast(u32, try dimension(sig.instance, p, array.params, row.len, 0)) orelse return error.UnsupportedSignature;
            if (leaf == 0) return error.UnsupportedSignature;
            child = row.elem_type;
        }
        const elem = try arrayElement(sig.instance, p, array.params, child, resolver);
        if (elem == .vector and rows == null) return sig.vectorArrayParameter(index, p, .{ .len = len, .inner = leaf, .vector = elem.vector }, array.mode);
        if (array.mode != .value or elem != .scalar) return error.UnsupportedSignature;
        const scalar = elem.scalar;
        if (scalar == .optional) return error.UnsupportedSignature;
        sig.arrayParameter(index, .{ .elem = scalar, .len = len }, .value);
        if (leaf) |n| {
            const shape: NestedArray = .{
                .len = len,
                .elem = .{ .row = .{ .leaf = .{ .elem = scalar, .len = n }, .rows = rows, .planes = planes } },
            };
            sig.nested_arrays.set(index);
            sig.aggregate_info[index] = .{ .nested_array = try shape.intern(p.local_records) };
        } else _ = try scalar.layout().array(len);
    }

    fn siblingArrayParameter(sig: *Signature, index: usize, p: *const Program, ref: Inst.Ref, passing: pointer.Passing, resolver: anytype) !bool {
        const mode: generic.Array.Mode = switch (passing) {
            .value => .value,
            .read_only => .read_only,
            .writable => .writable,
            else => return false,
        };
        const ty = try resolver.siblingArray(ref) orelse return false;
        switch (ty) {
            .array => |a| sig.arrayParameter(index, a.ty, mode),
            .vector_array => |a| try sig.vectorArrayParameter(index, p, a, mode),
            else => return error.UnsupportedSignature,
        }
        return true;
    }

    fn addressArrayParameter(sig: *Signature, index: usize, p: *const Program, array: TypeValue.AddressArray, mode: generic.Array.Mode) !void {
        const shape: NestedArray = .{ .len = array.len, .elem = .{ .address = array.elem } };
        sig.arrayParameter(index, .{ .len = array.len, .elem = .{ .integer = .usize } }, mode);
        sig.nested_arrays.set(index);
        sig.aggregate_info[index] = .{ .nested_array = try shape.intern(p.local_records) };
    }

    fn vectorArrayParameter(sig: *Signature, index: usize, p: *const Program, a: TypeValue.VectorArray, mode: generic.Array.Mode) !void {
        const shape: NestedArray = .{ .len = a.len, .elem = a.element() };
        sig.arrayParameter(index, .{ .elem = try a.vector.storageLane(), .len = a.len }, mode);
        sig.nested_arrays.set(index);
        sig.aggregate_info[index] = .{ .nested_array = try shape.intern(p.local_records) };
    }

    fn arrayPassing(mode: generic.Array.Mode) pointer.Passing {
        return switch (mode) {
            .value => .array_value,
            .read_only => .const_array,
            .writable => .mutable_array,
        };
    }

    fn arrayParameter(sig: *Signature, index: usize, ty: FixedArray, mode: generic.Array.Mode) void {
        sig.aggregate_info[index] = .{ .array_len = ty.len };
        sig.passing[index] = arrayPassing(mode);
        sig.scalars[index] = ty.elem;
    }

    fn arrayPointerParameter(sig: *Signature, index: usize, p: *const Program, ty: FixedArray, mode: generic.Array.Mode, sentinel: ?u64) !void {
        sig.arrayParameter(index, ty, mode);
        if (sentinel) |end| {
            const shape: NestedArray = .{ .len = ty.len, .elem = .{ .scalar = ty.elem }, .sentinel = end };
            sig.nested_arrays.set(index);
            sig.aggregate_info[index] = .{ .nested_array = try shape.intern(p.local_records) };
        }
    }

    pub fn namedComptime(p: *const Program, param: generic.Parameter) bool {
        if (!param.is_comptime or param.ty != .ref) return false;
        const i = param.ty.ref.toIndex() orelse return false;
        return param.optional or p.tag(i) == .decl_val or (p.tag(i) == .field_ptr_load and !p.pointerSizeType(param.ty.ref));
    }

    pub fn comptimeEnumReceiver(p: *const Program, param: generic.Parameter) bool {
        return namedComptime(p, param) or (param.is_comptime and !param.optional and param.ty == .ref and names.isThis(&p.zir, param.ty.ref));
    }

    fn errorParameter(sig: *Signature, index: usize) Scalar {
        sig.error_params.set(index);
        sig.aggregate_info[index] = .{ .error_type = null };
        return .{ .integer = .usize };
    }

    pub fn dependentVector(sig: *const Signature, p: *const Program, decl: Decl, param: generic.Parameter, index: usize) !?Vector {
        if (param.is_comptime or param.ty != .ref or param.optional) return null;
        const i = param.ty.ref.toIndex() orelse return null;
        if (p.tag(i) != .vector_type) return null;
        const args = p.storeOperands(i);
        const func = (try p.result(decl.value_body.?)).toIndex().?;
        const params = p.zir.getFnInfo(func).param_body[0..index];
        for (params) |param_inst| {
            if (args.lhs == param_inst.toRef() or args.rhs == param_inst.toRef()) break;
        } else return null;
        const instance = sig.instance[0..index];
        const len = try dimension(instance, p, params, args.lhs, 0);
        const child = try arrayTypeValue(instance, p, params, args.rhs);
        return .{ .len = std.math.cast(u32, len) orelse return error.OutOfRange, .lane = try child.vectorLane() };
    }

    pub fn vectorLane(sig: *Signature, index: usize, v: Vector) !Scalar {
        // Private calls snapshot logical lanes, just like a coercion to [N]bool.
        const lane: Scalar = if (v.lane.child().is(.bool_type) and v.len > 0 and v.len <= Vector.max_lanes) .boolean else try v.storageLane();
        sig.vector_lens[index] = @intCast(v.len);
        return lane;
    }

    fn vectorPointee(sig: *Signature, index: usize, v: Vector) !Element {
        const lane = try v.storageLane();
        if (sig.c_abi or try v.lane.bits() != lane.layout().size * 8) return error.UnsupportedSignature;
        return .{ .scalar = try sig.vectorLane(index, v) };
    }

    fn vectorParameter(sig: *Signature, index: usize, source: usize, v: Vector) !Scalar {
        if (v.indirect()) {
            sig.indirect_vectors[index] = @intCast(source);
            return .{ .integer = .usize };
        }
        return sig.vectorLane(index, v);
    }

    fn parameterVector(sig: *const Signature, param: generic.Parameter) ?Vector {
        if (param.ty != .parameter) return null;
        const arg = sig.instance[param.ty.parameter];
        return if (arg == .type_arg and arg.type_arg == .vector) arg.type_arg.vector else null;
    }

    pub fn zeroSizeVector(sig: *const Signature, param: generic.Parameter) ?Vector {
        const v = sig.parameterVector(param) orelse return null;
        if (param.optional) return null;
        return if (v.len == 0 or (v.lane.bits() catch return null) == 0) v else null;
    }

    pub fn comptimeVector(sig: *const Signature, param: generic.Parameter) ?Vector {
        if (!param.is_comptime) return null;
        const v = sig.parameterVector(param) orelse return null;
        const child = v.lane.child();
        if (child != .layout_int and !child.extendedFloat()) _ = child.scalar() catch return null;
        return v;
    }

    fn boundType(sig: *const Signature, p: *const Program, ty: generic.Type) ?TypeValue {
        return switch (ty) {
            .ref => |ref| p.typeValue(ref),
            .parameter => |i| if (sig.instance[i] == .type_arg) sig.instance[i].type_arg else return null,
            .vector_child => |i| if (sig.instance[i] == .type_arg and sig.instance[i].type_arg == .vector) sig.instance[i].type_arg.vector.lane.child() else null,
            .type_of => |i| sig.indirectType(i),
            else => return null,
        };
    }

    pub fn constantFloatType(sig: *const Signature, p: *const Program, spec: generic.Type) ?Inst.Ref {
        if (spec == .peers) {
            var it = spec.peers;
            var widest: ?Inst.Ref = null;
            while (it.next()) |i| {
                const arg = sig.instance[i];
                const ref = switch (arg) {
                    .extended_float => |v| v.ref(),
                    .inferred_extended => |ref| ref,
                    .float_literal => Inst.Ref.comptime_float_type,
                    else => if (arg.isLiteral()) continue else return null,
                };
                if (widest == null or widest == .comptime_float_type or ref == .f128_type) widest = ref;
            }
            return widest;
        }
        if (spec == .type_of) return switch (sig.instance[spec.type_of]) {
            .extended_float => |v| v.ref(),
            .inferred_extended => |ref| ref,
            .float_literal => .comptime_float_type,
            else => null,
        };
        const ty = sig.boundType(p, spec) orelse return null;
        return if (ty.extendedFloat() or ty.is(.comptime_float_type)) ty.ref else null;
    }

    pub fn wideInt(sig: *const Signature, p: *const Program, param: generic.Parameter) ?Int {
        if (!param.is_comptime) return null;
        const ty = sig.boundType(p, param.ty) orelse return null;
        return if (ty == .layout_int) ty.layout_int else null;
    }

    pub fn nonScalarComptime(sig: *const Signature, p: *const Program, param: generic.Parameter) ?TypeValue {
        if (!param.is_comptime) return null;
        const ty = sig.boundType(p, param.ty) orelse return null;
        return if (ty == .layout_int or ty.extendedFloat() or sig.comptimeVector(param) != null) ty else null;
    }

    pub fn comptimeMany(sig: *const Signature, param: generic.Parameter) ?pointer.Info {
        if (param.ty != .parameter or !param.is_comptime) return null;
        const arg = sig.instance[param.ty.parameter];
        if (arg != .type_arg or arg.type_arg != .optional_many) return null;
        return arg.type_arg.optional_many;
    }

    pub fn boundTuple(sig: *const Signature, param: generic.Parameter) ?[]const TupleField {
        if (param.ty != .parameter or param.is_comptime or param.optional) return null;
        const arg = sig.instance[param.ty.parameter];
        if (arg != .inline_struct or arg.inline_struct != .tuple) return null;
        return arg.inline_struct.tuple.fields;
    }

    fn boundPointer(sig: *const Signature, ty: generic.Type) ?pointer.Info {
        return switch (ty) {
            .parameter => |index| if (sig.instance[index] == .type_arg and sig.instance[index].type_arg == .pointer) sig.instance[index].type_arg.pointer else null,
            .type_of => |index| if (sig.instance[index] == .inferred_pointer) sig.instance[index].inferred_pointer else null,
            else => null,
        };
    }

    pub fn boundOptionalScalarPointer(sig: *const Signature, param: generic.Parameter) ?Lane {
        if (param.ty != .parameter or param.is_comptime or param.optional) return null;
        const arg = sig.instance[param.ty.parameter];
        if (arg != .type_arg or arg.type_arg != .single_pointer) return null;
        const ptr = arg.type_arg.single_pointer;
        return if (ptr.optional and ptr.child == .scalar and !ptr.is_volatile) .{ .single_pointer = ptr } else null;
    }

    pub fn boundArray(sig: *const Signature, param: generic.Parameter) ?ArrayInfo {
        if (param.is_comptime or param.optional) return null;
        return sig.boundArrayType(param.ty);
    }

    pub fn boundArrayType(sig: *const Signature, ty: generic.Type) ?ArrayInfo {
        if (ty == .type_of) {
            const source = sig.instance[ty.type_of];
            return if (source == .inferred_array) source.inferred_array else null;
        }
        if (ty != .parameter) return null;
        const arg = sig.instance[ty.parameter];
        if (arg != .type_arg) return null;
        if (arg.type_arg == .array_pointer) return arg.type_arg.array_pointer;
        if (arg.type_arg != .array) return null;
        const array = arg.type_arg.array;
        return .{ .ty = array.ty, .mode = .value, .sentinel = array.sentinel, .alignment = null, .allow_zero = false };
    }

    // Resolve from left to right, both while emitting arguments and when
    // replaying their saved type choices against a new declaration.
    pub fn specialize(sig: *Signature, p: *const Program, decl: Decl, param: generic.Parameter, index: usize, resolver: anytype) !void {
        const arg = sig.instance[index];
        if (arg == .many_payload or (param.is_comptime and param.optional and param.ty == .parameter)) {
            const ptr = sig.comptimeMany(param) orelse return error.UnsupportedSignature;
            if (arg == .singleton and arg.singleton == .null) return;
            if (arg != .many_payload) return error.UnsupportedSignature;
            switch (arg.many_payload) {
                .literal => if (ptr.child != ir.Width.byte.integer() or !ptr.attrs.is_const or ptr.alignment() != 1 or (ptr.sentinel orelse 0) != 0) return error.TypeMismatch,
                .address => |address| if (address % ptr.alignment() != 0) return error.TypeMismatch,
            }
            return;
        }
        if (arg == .undef_arg) {
            const ty = sig.nonScalarComptime(p, param) orelse return error.UnsupportedSignature;
            if (!std.meta.eql(ty, arg.undef_arg)) return error.UnsupportedSignature;
            return;
        }
        if (arg == .extended_float or arg == .float_literal) {
            if (arg == .extended_float and !param.is_comptime) return error.UnsupportedSignature;
            const ty: Inst.Ref = if (arg == .extended_float) arg.extended_float.ref() else .comptime_float_type;
            if (param.ty != .any_type and sig.constantFloatType(p, param.ty) != ty) return error.UnsupportedSignature;
            return;
        }
        if (arg == .vector_arg or arg == .partial_vector) {
            if (param.is_comptime and param.ty == .any_type) return;
            if (@TypeOf(resolver) != @TypeOf(null) and param.is_comptime and param.ty == .type_call)
                return resolver.computedParameter(sig, index, decl, param);
            const ty = sig.comptimeVector(param) orelse return error.UnsupportedSignature;
            if (!std.meta.eql(ty, if (arg == .vector_arg) arg.vector_arg.ty else arg.partial_vector.ty)) return error.UnsupportedSignature;
            return;
        }
        if (arg == .wide_int or (arg == .spill and arg.spill.ty != null)) {
            const ty = if (arg == .wide_int) arg.wide_int.ty else arg.spill.ty.?;
            if (@TypeOf(resolver) != @TypeOf(null)) if (try resolver.comptimeMemberInteger(param)) |member| {
                if (member != .layout_int or member.layout_int != ty) return error.UnsupportedSignature;
                return;
            };
            if (sig.wideInt(p, param) != ty) return error.UnsupportedSignature;
            return;
        }
        if (arg == .null_enum) {
            if (!param.optional) return error.UnsupportedSignature;
            return;
        }
        if (arg == .union_arg) {
            if (param.optional or !param.is_comptime or param.ty != .ref) return error.UnsupportedSignature;
            if (!namedComptime(p, param) and !names.isThis(&p.zir, param.ty.ref)) return error.UnsupportedSignature;
            return;
        }
        if (arg == .unnamed_enum) {
            if (!comptimeEnumReceiver(p, param)) return error.UnsupportedSignature;
            return;
        }
        if (arg == .array_arg) {
            if (param.is_comptime and !param.optional and param.ty == .array and param.ty.array.mode == .value and param.ty.array.sentinel == null) {
                const expected = try fixedArray(sig.instance[0..index], p, param.ty.array);
                if (!std.meta.eql(expected, arg.array_arg.ty)) return error.TypeMismatch;
                return;
            }
            if (@TypeOf(resolver) == @TypeOf(null) or param.optional or !namedComptime(p, param)) return error.UnsupportedSignature;
            const ty = try resolver.namedComptimeType(param.ty.ref);
            if (ty != .value or ty.value != .array or !std.meta.eql(ty.value.array, arg.array_arg.ty)) return error.TypeMismatch;
            return;
        }
        if (arg == .enum_arg) {
            if (param.isEnumLiteralArgument()) return;
            if (p.pointerSizeParameter(param)) {
                _ = std.meta.stringToEnum(pointer.Size, arg.enum_arg) orelse return error.MissingMember;
                return;
            }
            // Named enums are resolved and observed when binding the instance.
            if (comptimeEnumReceiver(p, param)) return;
            if (!param.is_comptime or param.ty != .enum_decl) return error.UnsupportedSignature;
            // A saved name survives reordering, but removal must recheck the call site.
            for (p.zir.getEnumDecl(param.ty.enum_decl).field_names) |field| {
                if (std.mem.eql(u8, p.zir.nullTerminatedString(field), arg.enum_arg)) return;
            }
            return error.MissingMember;
        }
        if (arg == .source_location) {
            if (param.ty == .any_type) return;
            if (@TypeOf(resolver) == @TypeOf(null) or param.optional or !namedComptime(p, param)) return error.UnsupportedSignature;
            if (try resolver.namedComptimeType(param.ty.ref) != .source_location) return error.TypeMismatch;
            return;
        }
        if (arg == .target_cpu) {
            if (!p.cpuParameter(param)) return error.UnsupportedSignature;
            return;
        }
        if (arg == .options) {
            if (!param.is_comptime or param.ty != .struct_decl) return error.UnsupportedSignature;
            // A parameter rename can rebind a capture without changing the struct text.
            const container = p.zir.getStructDecl(param.ty.struct_decl);
            const schema = p.tree.getNodeSource(if (container.captures.len == 0) container.src_node else decl.src_node);
            if (!std.mem.eql(u8, arg.options.schema, schema)) return error.UnsupportedSignature;
            return;
        }
        if (arg == .function) {
            if (param.is_comptime and param.ty == .callback) return;
            if (@TypeOf(resolver) != @TypeOf(null) and param.is_comptime and param.ty == .ref and try p.prototypeAlias(param.ty.ref, resolver.enclosing, .optional) != null) return;
            if (param.ty != .any_type and param.ty != .prototype) return error.UnsupportedSignature;
            return;
        }
        if (arg == .singleton) {
            if (param.optional and (param.ty == .callback or param.ty == .prototype or param.isTypeArgument()) and arg.singleton == .null) return;
            if (param.ty != .any_type and sig.singleton(param.ty) != arg.singleton) return error.UnsupportedSignature;
            return;
        }
        if (arg == .void_value) {
            if (param.ty != .any_type and !sig.isVoid(param.ty)) return error.UnsupportedSignature;
            sig.void_params.set(index);
            return;
        }
        if (arg == .tuple) {
            if (param.is_comptime) return error.UnsupportedSignature;
            if (param.ty == .type_of) {
                const peer = sig.instance[param.ty.type_of];
                if (peer != .tuple or peer.tuple.len != arg.tuple.len) return error.TypeMismatch;
                for (peer.tuple, arg.tuple) |a, b| if (!a.same(b)) return error.TypeMismatch;
            } else if (param.ty != .any_type) return error.UnsupportedSignature;
            return;
        }
        if (arg == .type_address) {
            if (param.ty != .any_type) return error.UnsupportedSignature;
            return;
        }
        if (param.optional and param.isStringArgument()) {
            if (arg != .optional_bytes) return error.UnsupportedSignature;
            return;
        }
        if (arg == .string) {
            if (!param.isStringArgument() and !(param.is_comptime and param.ty == .any_type)) return error.UnsupportedSignature;
            return;
        }
        // A comptime number has no scalar storage. Replay must infer again
        // if the declaration now supplies a concrete parameter type.
        if (arg.isLiteral()) {
            if (param.ty != .any_type and !sig.comptimeInt(param.ty)) return error.UnsupportedSignature;
            return;
        }
        if (sig.typeArgument(param) or (param.ty == .any_type and (arg == .type_arg or arg == .record_type))) {
            if (arg == .record_type or arg == .record_pointer_type or arg == .inline_enum or arg == .inline_union or (arg == .inline_struct and arg.inline_struct == .declared)) return;
            if (arg != .type_arg) return error.UnsupportedSignature;
            if (arg.type_arg == .ref) try arg.type_arg.checkBuiltin();
            return;
        }
        sig.aggregate_info[index] = .{ .record = null };
        sig.passing[index] = .value;
        if (param.ty == .struct_decl) {
            if (@TypeOf(resolver) == @TypeOf(null) or param.is_comptime or arg != .fixed) return error.UnsupportedSignature;
            sig.aggregate_info[index] = .{ .record = try resolver.signatureRecord(decl, param.ty.struct_decl, sig.instance[0..index]) };
            return;
        }
        if (arg == .inferred_single) {
            if (param.ty != .any_type or param.is_comptime) return error.UnsupportedSignature;
            return sig.singleParameter(index, arg.inferred_single);
        }
        if (arg == .inferred_packed_pointer) {
            if (param.ty != .any_type or param.is_comptime) return error.UnsupportedSignature;
            sig.passing[index] = .writable;
            sig.scalars[index] = .{ .integer = arg.inferred_packed_pointer.child };
            return;
        }
        if (arg == .inferred_extended) {
            if (param.ty != .any_type or param.is_comptime) return error.UnsupportedSignature;
            sig.scalars[index] = sig.extendedParameter(index, arg.inferred_extended);
            return;
        }
        if (arg == .inferred_vector) {
            if (param.ty != .any_type or param.is_comptime) return error.UnsupportedSignature;
            sig.scalars[index] = try sig.vectorParameter(index, index, arg.inferred_vector);
            return;
        }
        if (arg == .inferred_pointer) {
            if (param.ty != .any_type or param.is_comptime) return error.UnsupportedSignature;
            sig.pointerParameter(index, arg.inferred_pointer);
            return;
        }
        if (param.ty == .computed_slice) {
            if (@TypeOf(resolver) == @TypeOf(null) or param.is_comptime or arg != .fixed) return error.UnsupportedSignature;
            const slice = try resolver.computedSlice(decl, param.ty.computed_slice, sig.instance[0..index]);
            sig.passing[index] = slice.passing;
            return sig.sliceElement(index, p, slice.elem);
        }
        if (param.ty == .slice) {
            if (param.ty.slice.is_volatile) {
                if (param.is_comptime or arg != .fixed) return error.UnsupportedSignature;
                return sig.scalarSliceParameter(index, try sig.resolveSlice(param.ty.slice));
            }
            if (param.ty.slice.namedChild()) {
                const elem = if (try pointer.decode(&p.zir, param.ty.slice.elem)) |inner|
                    try sig.sliceChild(p, decl, index, inner, resolver)
                else if (generic.captureSlot(p.zir, param.ty.slice.elem.toIndex().?)) |slot|
                    if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature else try resolver.capturedSliceElement(slot)
                else if (try p.factorySliceInteger(param.ty.slice.elem, resolver)) |integer_elem|
                    integer_elem
                else if (try p.sliceParameterRecord(param.ty.slice.elem, resolver, null)) |record|
                    Element{ .record = record }
                else if (@TypeOf(resolver) == @TypeOf(null) or param.is_comptime)
                    return error.UnsupportedSignature
                else if (param.ty.slice.writable)
                    try resolver.mutableSliceElement(param.ty.slice.elem)
                else
                    try resolver.namedSliceParameter(index, param.ty.slice.elem);
                if (param.ty.slice.sentinel != null) {
                    if (param.is_comptime or arg != .fixed or elem != .scalar) return error.UnsupportedSignature;
                    return sig.scalarSliceParameter(index, try sig.scalarSlice(param.ty.slice, elem.scalar));
                }
                if (param.is_comptime) {
                    if (elem != .record or arg != .record_slice or param.ty.slice.writable or !elem.record.sameType(arg.record_slice.ty.record)) return error.TypeMismatch;
                    return;
                }
                if (arg != .fixed) return error.UnsupportedSignature;
                sig.passing[index] = if (param.ty.slice.writable) .mutable_slice else .slice;
                if (elem == .prototype or elem == .callback) {
                    // A captured prototype belongs to this revision, not the file cache.
                    if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                    return sig.prototypeElement(index, resolver.sema.symbols, elem);
                }
                return sig.sliceElement(index, p, elem);
            }
            if (param.is_comptime or arg != .fixed) return error.UnsupportedSignature;
            if (param.ty.slice.aligned) |inst| {
                const ptr = try pointer.aligned(&p.zir, p.data(inst).ptr_type);
                const alignment = try p.parameterAlignment(decl, inst, ptr.alignment, sig.instance[0..index], resolver);
                if (param.ty.slice.parameter) |i| {
                    const ty = sig.instance[i];
                    if (ptr.size != .slice or ptr.allow_zero) return error.UnsupportedSignature;
                    if (ty == .type_arg) return sig.pointerParameter(index, try ptr.resolve(try ty.type_arg.integer(), alignment));
                    if (ty != .record_type) return error.UnsupportedSignature;
                    sig.alignments[index] = alignment;
                    sig.passing[index] = ptr.passing();
                    return sig.setElement(index, .{ .record = ty.record_type.record });
                }
                return sig.pointerParameter(index, try ptr.resolve(try intType(ptr.child), alignment));
            }
            if (sig.boundToType(param.ty.slice.parameter)) {
                if (param.ty.slice.writable or param.ty.slice.sentinel != null) return error.UnsupportedSignature;
                sig.passing[index] = .slice;
                sig.type_slices.set(index);
                return;
            }
            if (param.optional) {
                const ty = sig.instance[param.ty.slice.parameter orelse return error.UnsupportedSignature];
                if (param.ty.slice.sentinel != null or (boundRecord(ty) == null and (ty != .type_arg or (ty.type_arg != .ref and ty.type_arg != .small)))) return error.UnsupportedSignature;
                sig.optional_pointers.set(index);
            }
            if (param.ty.slice.parameter) |i| {
                const ty = sig.instance[i];
                if (@TypeOf(resolver) != @TypeOf(null) and param.ty.slice.sentinel == null) {
                    if (ty == .inline_callback_type) {
                        sig.passing[index] = if (param.ty.slice.writable) .mutable_slice else .slice;
                        return sig.prototypeElement(index, resolver.sema.symbols, .{ .callback = ty.inline_callback_type.sig });
                    }
                    if (ty == .inline_local) {
                        sig.passing[index] = if (param.ty.slice.writable) .mutable_slice else .slice;
                        return sig.sliceElement(index, p, try resolver.inlineSliceElement(i));
                    }
                    if (ty.packedDeclaration()) {
                        sig.passing[index] = if (param.ty.slice.writable) .mutable_slice else .slice;
                        return sig.sliceElement(index, p, try resolver.capturedPackedElement(ty.inline_struct.declared));
                    }
                    if (try resolver.taggedArgument(i, ty)) |tagged| {
                        sig.passing[index] = if (param.ty.slice.writable) .mutable_slice else .slice;
                        return sig.setElement(index, try resolver.taggedElement(tagged));
                    }
                }
                if (ty == .inline_enum and param.ty.slice.sentinel == null) {
                    sig.passing[index] = if (param.ty.slice.writable) .mutable_slice else .slice;
                    return sig.setElement(index, .{ .enumeration = ty.inline_enum });
                }
                const record = boundRecord(ty);
                if (record != null and param.ty.slice.sentinel == null) {
                    sig.passing[index] = if (param.ty.slice.writable) .mutable_slice else .slice;
                    return sig.setElement(index, .{ .record = record.? });
                }
                if (ty == .type_arg and ty.type_arg.extendedFloat() and param.ty.slice.sentinel == null) {
                    sig.passing[index] = if (param.ty.slice.writable) .mutable_slice else .slice;
                    sig.extended[index] = ty.type_arg.ref;
                    return;
                }
                if (ty == .type_arg and ty.type_arg == .pointer and param.ty.slice.sentinel == null) {
                    sig.passing[index] = if (param.ty.slice.writable) .mutable_slice else .slice;
                    return sig.setElement(index, try Element.fromPointerInfo(ty.type_arg.pointer));
                }
                if (ty == .type_arg and ty.type_arg == .array and param.ty.slice.sentinel == null) {
                    sig.passing[index] = if (param.ty.slice.writable) .mutable_slice else .slice;
                    return sig.sliceElement(index, p, ty.type_arg.array.asRow());
                }
                if (ty == .type_arg and ty.type_arg == .vector and param.ty.slice.sentinel == null) {
                    sig.passing[index] = if (param.ty.slice.writable) .mutable_slice else .slice;
                    return sig.sliceElement(index, p, .{ .vector = ty.type_arg.vector });
                }
                if (ty == .type_arg and ty.type_arg == .single_pointer and param.ty.slice.sentinel == null) {
                    sig.passing[index] = if (param.ty.slice.writable) .mutable_slice else .slice;
                    return sig.sliceElement(index, p, try ty.type_arg.single_pointer.sliceElement());
                }
            }
            return sig.scalarSliceParameter(index, try sig.resolveSlice(param.ty.slice));
        }
        if (arg == .inferred_array) {
            const array = arg.inferred_array;
            if (param.is_comptime) return error.UnsupportedSignature;
            if (param.ty != .any_type) {
                const expected = sig.boundArray(param) orelse return error.UnsupportedSignature;
                if (!std.meta.eql(array, expected)) return error.UnsupportedSignature;
            }
            sig.alignments[index] = array.alignment;
            return sig.arrayParameter(index, array.ty, array.mode);
        }
        if (arg == .inferred_union) {
            if (@TypeOf(resolver) == @TypeOf(null) or param.ty != .any_type or param.is_comptime) return error.UnsupportedSignature;
            const u = arg.inferred_union;
            if (u.passing != .value) {
                sig.passing[index] = u.passing;
                sig.alignments[index] = u.alignment;
                return sig.setElement(index, try resolver.capturedPointee(.{ .file = u.file, .inst = u.index }));
            }
            return sig.setElement(index, try resolver.inferredUnion(index, u.file, u.index));
        }
        if (arg == .inferred_record) {
            if (param.ty != .any_type or param.is_comptime) return error.UnsupportedSignature;
            if (arg.inferred_record.optional) sig.optional_pointers.set(index);
            sig.aggregate_info[index] = .{ .record = arg.inferred_record.ty.record };
            sig.passing[index] = arg.inferred_record.passing;
            sig.alignments[index] = arg.inferred_record.alignment;
            return;
        }
        if (param.ty == .array) {
            if (param.is_comptime or arg != .fixed) return error.UnsupportedSignature;
            const array = param.ty.array;
            if (param.optional) return sig.optionalArrayParameter(index, p, array, resolver);
            if (array.computed) |root| {
                if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                const len = try resolver.resultDimension(decl, root, sig.instance[0..index]);
                const ty = try fixedArrayLen(sig.instance, p, array, len, resolver);
                return sig.arrayPointerParameter(index, p, ty, array.mode, array.sentinel);
            }
            return sig.fixedArrayParameter(index, p, array, resolver);
        }
        if (param.ty == .callback) {
            if (param.is_comptime or arg != .fixed or @TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
            const callback = try sig.specializeCallback(p, param.ty, resolver);
            sig.callbacks.set(index);
            sig.aggregate_info[index] = .{ .callback = callback };
            sig.passing[index] = .value;
            return;
        }
        if (param.ty == .pointer) {
            const ptr = param.ty.pointer;
            if (param.is_comptime or arg != .fixed) return error.UnsupportedSignature;
            sig.passing[index] = if (ptr.many) .forMany(!ptr.writable, ptr.many_sentinel != null) else .forSingle(ptr.writable, false);
            if (param.optional) sig.optional_pointers.set(index);
            if (ptr.child == .ref and !param.optional and !ptr.many and ptr.aligned == null and !sig.c_abi) if (ptr.child.ref.toIndex()) |i| if (p.tag(i) == .ptr_type) {
                const inner = try pointer.decode(&p.zir, ptr.child.ref) orelse return error.UnsupportedSignature;
                const elem = try p.recordSliceElement(inner, resolver, null);
                return sig.nestedSlice(index, elem.slice);
            };
            if (ptr.child == .ref) if (ptr.child.ref.toIndex()) |i| if (p.tag(i) == .optional_type) {
                if (param.optional or ptr.many or ptr.aligned != null or sig.c_abi) return error.UnsupportedSignature;
                const saved = try p.errorParameterType(i, resolver) orelse return error.UnsupportedSignature;
                sig.scalars[index] = sig.errorParameter(index);
                sig.aggregate_info[index] = .{ .error_type = saved };
                return;
            };
            if (ptr.aligned) |inst| sig.alignments[index] = blk: {
                const a = (try pointer.aligned(&p.zir, p.data(inst).ptr_type)).alignment;
                // The many-pointer query depends only on the factory capture,
                // so it needs no values from earlier parameters of this method.
                if (ptr.many) {
                    if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                    break :blk try resolver.resultAlignment(decl, inst, &.{});
                }
                break :blk try p.parameterAlignment(decl, inst, a, sig.instance[0..index], resolver);
            };
            if (ptr.child == .computed) {
                if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                if (!param.optional and !ptr.many) return sig.setElement(index, try resolver.computedPointee(index, decl, ptr.child.computed, sig.instance[0..index]));
                const ty = try resolver.computedResult(decl, ptr.child.computed, sig.instance[0..index]);
                if (ty != .record) return error.UnsupportedSignature;
                return sig.setElement(index, .{ .record = ty.record });
            }
            if (@TypeOf(resolver) != @TypeOf(null)) if (try resolver.enumPointer(index, ptr.child)) |elem| return sig.setElement(index, elem);
            if (ptr.child == .capture) {
                if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                sig.aggregate_info[index] = .{ .record = try resolver.capturedRecord(ptr.child.capture) orelse return error.UnsupportedSignature };
                return;
            }
            if (ptr.child == .named) {
                const i = ptr.child.named;
                if (@TypeOf(resolver) != @TypeOf(null) and (p.tag(i) == .call or p.tag(i) == .field_call))
                    return sig.setElement(index, try resolver.factoryPointee(i));
                if (@TypeOf(resolver) != @TypeOf(null) and !param.optional and try sig.siblingArrayParameter(index, p, i.toRef(), sig.passing[index], resolver)) return;
                if (p.tag(i) != .field_ptr_load) {
                    if (@TypeOf(resolver) != @TypeOf(null)) {
                        if (try resolver.selfType(i.toRef(), index == 0)) |record| return sig.setElement(index, .{ .record = record });
                        // A nested receiver can have a nominal identity before
                        // its sibling field types have a file-local layout.
                        if (!ptr.many) if (try resolver.nestedSelfPointer(i.toRef())) |elem| return sig.setElement(index, elem);
                    }
                    if (try p.recordType(i)) |record| return sig.setElement(index, .{ .record = record });
                }
                if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                const elem = try resolver.fileRecord(i.toRef(), .pointer_param) orelse return error.UnsupportedSignature;
                if (elem == .vector) {
                    if (ptr.many or param.optional or ptr.aligned != null) return error.UnsupportedSignature;
                    return sig.setElement(index, try sig.vectorPointee(index, elem.vector));
                }
                if (ptr.many and elem == .row) return error.UnsupportedSignature;
                return sig.setElement(index, elem);
            }
            if (ptr.child == .type_of) {
                const scalar = try p.resolveType(.{ .type_of = ptr.child.type_of }, sig);
                if (scalar != .integer) return error.UnsupportedSignature;
                sig.scalars[index] = scalar;
                return;
            }
            const child = if (ptr.child == .ref) ptr.child.ref else blk: {
                const arg_type = sig.instance[ptr.child.parameter];
                if (arg_type == .inline_enum and !ptr.many) {
                    if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                    resolver.enums[index] = arg_type.inline_enum;
                    sig.scalars[index] = .{ .integer = try arg_type.inline_enum.runtimeTag() };
                    return;
                }
                if (arg_type == .record_type and !ptr.many) return sig.setElement(index, .{ .record = arg_type.record_type.record });
                if (arg_type == .inline_callback_type and !ptr.many and !param.optional and @TypeOf(resolver) != @TypeOf(null))
                    return sig.prototypeElement(index, resolver.sema.symbols, .{ .callback = arg_type.inline_callback_type.sig });
                if (arg_type == .inline_struct and !ptr.many and @TypeOf(resolver) != @TypeOf(null))
                    return sig.setElement(index, try resolver.structPointee(index, ptr.child.parameter, sig.instance, param.optional));
                if (arg_type == .inline_local and !ptr.many and @TypeOf(resolver) != @TypeOf(null)) {
                    if (param.optional) {
                        if (try resolver.optionalPointee(ptr.child.parameter)) |elem| return sig.setElement(index, elem);
                    } else if (try resolver.inlinePointee(sig, index, ptr.child.parameter)) |elem| {
                        if (elem == .prototype or elem == .callback) return sig.prototypeElement(index, resolver.sema.symbols, elem);
                        return sig.setElement(index, elem);
                    }
                    var child_slice = try Element.Slice.fromInfo(try resolver.optionalSliceInfo(ptr.child.parameter));
                    child_slice.optional = true;
                    return sig.nestedSlice(index, child_slice);
                }
                if (@TypeOf(resolver) != @TypeOf(null) and arg_type == .inline_union and arg_type.inline_union.storage == null and !ptr.many)
                    return sig.setElement(index, try resolver.capturedPointee(.{ .file = arg_type.inline_union.file, .inst = arg_type.inline_union.index }));
                if (arg_type == .inline_union and !ptr.many and !param.optional)
                    return sig.setElement(index, .{ .union_storage = arg_type.inline_union.storage orelse return error.UnsupportedSignature });
                if (arg_type != .type_arg) return error.UnsupportedSignature;
                if (arg_type.type_arg.is(.type_type) and !ptr.many and !param.optional and sig.passing[index] == .writable) return sig.setElement(index, .type_value);
                if ((arg_type.type_arg == .optional or arg_type.type_arg == .small) and !ptr.many)
                    return sig.setElement(index, .{ .scalar = try arg_type.type_arg.scalar() });
                if (arg_type.type_arg.is(.void_type) and !ptr.many) {
                    sig.scalars[index] = .void_value;
                    return;
                }
                if (arg_type.type_arg == .pointer and !ptr.many)
                    return sig.nestedSlice(index, try Element.Slice.fromInfo(arg_type.type_arg.pointer));
                if (arg_type.type_arg == .single_pointer and !ptr.many and !param.optional)
                    return sig.setElement(index, .{ .address = try arg_type.type_arg.single_pointer.addressElement() });
                if (arg_type.type_arg == .address_array and !ptr.many and !param.optional)
                    return sig.addressArrayParameter(index, p, arg_type.type_arg.address_array, if (ptr.writable) .writable else .read_only);
                if (arg_type.type_arg == .array and !ptr.many and !param.optional) {
                    const array = arg_type.type_arg.array;
                    return sig.arrayPointerParameter(index, p, array.ty, if (ptr.writable) .writable else .read_only, array.sentinel);
                }
                if (!ptr.many and !param.optional and arg_type.type_arg.extendedFloat()) {
                    sig.extended[index] = arg_type.type_arg.ref;
                    return;
                }
                if (!ptr.many and !param.optional) if (arg_type.type_arg.wordPair()) |int| {
                    sig.scalars[index] = .{ .integer = int };
                    return;
                };
                if (arg_type.type_arg != .ref) return error.UnsupportedSignature;
                break :blk arg_type.type_arg.ref;
            };
            if (child == .anyopaque_type and !ptr.many and !param.optional) return sig.setElement(index, .{ .incomplete = null });
            sig.scalars[index] = if (ptr.many) .{ .integer = try intType(child) } else try Scalar.fromElementRef(child);
            if (ptr.many_sentinel) |source| {
                const bits = if (source == .parameter) blk: {
                    const end = sig.instance[source.parameter];
                    if (end != .value_arg or !std.meta.eql(end.value_arg.ty, sig.scalars[index])) return error.TypeMismatch;
                    break :blk try end.value_arg.integerBits();
                } else 0;
                sig.sentinel_slices.set(index);
                sig.aggregate_info[index] = .{ .sentinel = bits };
            }
            return;
        }
        if (@TypeOf(resolver) != @TypeOf(null)) if (try resolver.enumOf(param.ty, sig.instance)) |e| {
            if (param.is_comptime) return error.UnsupportedSignature;
            resolver.enums[index] = e;
        };
        if (param.is_comptime) {
            if (arg != .value_arg) return error.UnsupportedSignature;
        } else if (param.ty == .any_type) {
            if (arg == .value_arg and arg.value_arg.value == .undef) {
                sig.scalars[index] = arg.value_arg.ty;
                return;
            }
            if (arg != .inferred) return error.UnsupportedSignature;
        } else {
            if (arg != .fixed) return error.UnsupportedSignature;
            if (p.zir.extraData(Inst.Param, p.data(param.inst).pl_tok.payload_index).data.name == .empty) sig.discarded.set(index);
        }
        if (param.optional and param.ty == .parameter) {
            const child = sig.instance[param.ty.parameter];
            if (@TypeOf(resolver) != @TypeOf(null)) if (child == .inline_union)
                return sig.setElement(index, try resolver.optionalUnion(index, child.inline_union.file, child.inline_union.index));
            if (child != .type_arg) return error.UnsupportedSignature;
            if (@TypeOf(resolver) != @TypeOf(null) and child.type_arg == .single_pointer and child.type_arg.single_pointer.child == .declared and !child.type_arg.single_pointer.optional) {
                const ptr = child.type_arg.single_pointer;
                sig.optional_pointers.set(index);
                sig.passing[index] = .forSingle(ptr.writable, false);
                sig.alignments[index] = ptr.alignment;
                return sig.setElement(index, try resolver.declaredPointee(ptr.child.declared));
            }
            sig.scalars[index] = .{ .optional = try Payload.fromScalar(try child.type_arg.scalar()) };
            return;
        }
        if (@TypeOf(resolver) != @TypeOf(null) and param.ty == .type_call)
            return resolver.computedParameter(sig, index, decl, param);
        if (@TypeOf(resolver) != @TypeOf(null) and param.ty == .tag_member)
            return resolver.tagMemberParameter(sig, index, param.ty.tag_member);
        sig.scalars[index] = if (param.is_comptime) blk: {
            if (param.ty == .any_type) break :blk arg.value_arg.ty;
            if (@TypeOf(resolver) != @TypeOf(null)) if (try resolver.comptimeMemberInteger(param)) |ty| break :blk .{ .integer = try ty.integer() };
            if (param.ty == .ref) if (param.ty.ref.toIndex()) |i| {
                if (p.tag(i) == .optional_type) {
                    const child = try p.resolveType(.{ .ref = p.data(i).un_node.operand }, sig);
                    break :blk .{ .optional = try Payload.fromScalar(child) };
                }
                if (@TypeOf(resolver) != @TypeOf(null)) if (generic.captureSlot(p.zir, i)) |slot| {
                    const elem = try resolver.capturedSliceElement(slot);
                    if (elem != .scalar) return error.UnsupportedSignature;
                    break :blk elem.scalar;
                };
            };
            break :blk try p.resolveType(param.ty, sig);
        } else if (param.ty == .any_type or param.ty == .reify_int) blk: {
            const ty: Scalar = if (param.ty == .any_type) arg.inferred else .{ .integer = try p.reifiedInt(param.ty, sig) };
            if (ty == .integer and ty.integer.bits() > 128) break :blk sig.indirectInteger(index, ty.integer);
            break :blk ty;
        } else blk: {
            if (@TypeOf(resolver) != @TypeOf(null) and param.ty == .enum_decl)
                break :blk try resolver.anonymousEnum(index, param.ty.enum_decl);
            if (sig.boundType(p, param.ty)) |ty| if (ty.indirectInt()) |int| break :blk sig.indirectInteger(index, int);
            if (param.ty == .type_of) {
                const i = param.ty.type_of;
                const source = sig.instance[i];
                if (sig.error_params.isSet(i) and sig.passing[i] == .value and !param.optional) {
                    sig.error_params.set(index);
                    sig.aggregate_info[index] = sig.aggregate_info[i];
                    break :blk sig.scalars[i];
                }
                if (source == .inferred_pointer and !param.optional) return sig.pointerParameter(index, source.inferred_pointer);
                if (@TypeOf(resolver) != @TypeOf(null) and source == .inferred_union and !param.optional) {
                    const u = source.inferred_union;
                    if (u.passing == .value) return sig.setElement(index, try resolver.inferredUnion(index, u.file, u.index));
                    sig.passing[index] = u.passing;
                    sig.alignments[index] = u.alignment;
                    return sig.setElement(index, try resolver.capturedPointee(.{ .file = u.file, .inst = u.index }));
                }
                if (source == .inferred_single and !param.optional) return sig.singleParameter(index, source.inferred_single);
                if (source == .inferred_record and sig.passing[i].isSingle() and !param.optional) {
                    sig.passing[index] = sig.passing[i];
                    sig.alignments[index] = sig.alignments[i];
                    if (source.inferred_record.optional) sig.optional_pointers.set(index);
                    return sig.setElement(index, .{ .record = source.inferred_record.ty.record });
                }
                if (source == .inferred_vector) break :blk try sig.vectorParameter(index, i, source.inferred_vector);
                if ((source == .fixed or source == .inferred_record) and sig.passing[i] == .value and !sig.callbacks.isSet(i) and !sig.named_params.isSet(i)) {
                    const elem = sig.parameter(i).elem;
                    if (elem == .record) {
                        if (param.optional or sig.optional_records.isSet(i)) return error.UnsupportedSignature;
                        return sig.setElement(index, elem);
                    }
                }
            }
            if (sig.constantFloatType(p, param.ty)) |ref| {
                if (ref == .comptime_float_type or param.optional) return error.UnsupportedSignature;
                break :blk sig.extendedParameter(index, ref);
            }
            if (param.ty == .parameter) {
                const ty = sig.instance[param.ty.parameter];
                if (@TypeOf(resolver) != @TypeOf(null) and ty.packedDeclaration() and !param.optional and !param.is_comptime)
                    return sig.setElement(index, try resolver.capturedPackedParameter(index, ty.inline_struct.declared));
                if (@TypeOf(resolver) != @TypeOf(null) and ty == .inline_union and !param.optional and !param.is_comptime)
                    return sig.setElement(index, try resolver.inferredUnion(index, ty.inline_union.file, ty.inline_union.index));
                if (!param.optional) if (boundRecord(ty)) |record| return sig.setElement(index, .{ .record = record });
                if (@TypeOf(resolver) != @TypeOf(null) and ty == .inline_struct and ty.inline_struct == .declared and !param.optional and !param.is_comptime) {
                    const d = ty.inline_struct.declared;
                    return sig.setElement(index, try resolver.capturedStruct(d.file, d.inst));
                }
                if (ty == .record_pointer_type and !param.optional) {
                    const ptr = ty.record_pointer_type;
                    if (ptr.optional) sig.optional_pointers.set(index);
                    sig.passing[index] = ptr.passing;
                    sig.alignments[index] = ptr.alignment;
                    return sig.setElement(index, ptr.element());
                }
                if (ty == .type_arg and ty.type_arg == .vector) {
                    break :blk try sig.vectorParameter(index, param.ty.parameter, ty.type_arg.vector);
                }
                if (ty == .type_arg and ty.type_arg == .single_pointer and !param.optional) {
                    const ptr = ty.type_arg.single_pointer;
                    if (@TypeOf(resolver) != @TypeOf(null) and ptr.child == .declared and !param.is_comptime) {
                        if (ptr.optional) sig.optional_pointers.set(index);
                        sig.passing[index] = .forSingle(ptr.writable, false);
                        sig.alignments[index] = ptr.alignment;
                        return sig.setElement(index, try resolver.declaredPointee(ptr.child.declared));
                    }
                    if (ptr.child == .scalar or (ptr.child == .incomplete and ptr.child.incomplete == null and !ptr.optional)) {
                        if (ptr.optional) sig.optional_pointers.set(index);
                        return sig.singleParameter(index, ptr);
                    }
                }
                if (ty == .type_arg and ty.type_arg == .pointer) {
                    sig.pointerParameter(index, ty.type_arg.pointer);
                    return;
                }
            }
            if (param.ty == .ref) if (param.ty.ref.toIndex()) |i| if (p.tag(i) == .vector_type) {
                const v = try sig.dependentVector(p, decl, param, index) orelse try p.parameterVector(i, resolver);
                break :blk try sig.vectorLane(index, v);
            };
            if (param.ty == .ref) if (param.ty.ref.toIndex()) |i| if (p.tag(i) == .ptr_type and !sig.c_abi) {
                const shape = try p.indirectRecord(param.ty.ref, resolver, null) orelse return error.UnsupportedSignature;
                const arena = if (@TypeOf(resolver) == @TypeOf(null)) p.local_records.arena else resolver.sema.symbols;
                return sig.indirectParameter(arena, index, shape, param.optional);
            };
            if (param.ty == .ref and param.ty.ref == .anyerror_type) break :blk sig.errorParameter(index);
            if (@TypeOf(resolver) != @TypeOf(null) and param.ty == .ref and !sig.c_abi) {
                const child = try p.optionalName(param.ty.ref) orelse param.ty.ref;
                if (child.toIndex()) |i| if (p.tag(i) == .field_ptr_load) {
                    if (try resolver.namedCallback(&.{}, child)) |cb| {
                        if (param.optional or child != param.ty.ref) sig.optional_pointers.set(index);
                        sig.callbacks.set(index);
                        sig.aggregate_info[index] = .{ .callback = cb };
                        sig.passing[index] = .value;
                        return;
                    }
                };
            }
            if (param.ty == .ref) if (param.ty.ref.toIndex()) |i| if (p.tag(i) == .error_set_decl or p.tag(i) == .optional_type) {
                if (p.tag(i) == .optional_type) if (p.data(i).un_node.operand.toIndex()) |child| if (p.tag(child) == .ptr_type) {
                    if (p.data(child).ptr_type.size == .one) {
                        const opt = try p.decodeOptionalPointer(param.ty.ref, resolver, index, &.{}) orelse return error.UnsupportedSignature;
                        if (opt != .optional_single) return error.UnsupportedSignature;
                        sig.optional_pointers.set(index);
                        return sig.optionalSingleParameter(index, p, opt.optional_single);
                    }
                    const slice = try p.optionalSlice(param.ty.ref) orelse return error.UnsupportedSignature;
                    sig.optional_pointers.set(index);
                    return sig.scalarSliceParameter(index, slice);
                };
                if (try p.errorParameterType(i, resolver)) |saved| {
                    const scalar = sig.errorParameter(index);
                    sig.aggregate_info[index] = .{ .error_type = saved };
                    break :blk scalar;
                }
                if (p.tag(i) == .optional_type) if (try p.resultRecord(p.data(i).un_node.operand, resolver, null)) |record| {
                    sig.optional_records.set(index);
                    return sig.setElement(index, .{ .record = record });
                };
                if (@TypeOf(resolver) != @TypeOf(null)) if (try p.optionalName(param.ty.ref)) |child|
                    return sig.setElement(index, try resolver.optionalParameter(index, child));
                if (try p.optionalPayload(param.ty.ref)) |payload| break :blk .{ .optional = payload };
            };
            if (@TypeOf(resolver) != @TypeOf(null) and param.ty == .ref) {
                if (!param.optional and !param.is_comptime and arg == .fixed) {
                    const scope = if (resolver.enclosing) |e| e.container() else null;
                    if (try p.scopedCallbackAlias(param.ty.ref, scope, resolver)) |callback| {
                        sig.callbacks.set(index);
                        sig.aggregate_info[index] = .{ .callback = callback };
                        sig.passing[index] = .value;
                        return;
                    }
                }
                if (!param.optional) if (try p.tupleParameter(param.ty.ref, resolver)) |tuple|
                    return sig.setElement(index, .{ .record = tuple });
                if (param.ty.ref.toIndex()) |i| if (p.tag(i) == .decl_val or p.tag(i) == .field_ptr_load or p.tag(i) == .field_type_ref or names.isThis(&p.zir, param.ty.ref) or generic.captureSlot(p.zir, i) != null) {
                    if (!param.optional and try sig.siblingArrayParameter(index, p, param.ty.ref, .value, resolver)) return;
                    if (!param.optional) if (try resolver.selfType(param.ty.ref, index == 0)) |record|
                        return sig.setElement(index, .{ .record = record });
                    if (try resolver.capturedOptionalPointer(i)) |ptr| {
                        sig.optional_pointers.set(index);
                        sig.passing[index] = ptr.passing;
                        sig.setElement(index, ptr.child);
                        return;
                    }
                    if (!param.optional) if (generic.captureSlot(p.zir, i)) |slot| if (resolver.enclosing) |scope| if (scope.factory) |f| {
                        const captured = try f.capture(p, slot);
                        if (captured == .type_arg and captured.type_arg == .pointer) return sig.pointerParameter(index, captured.type_arg.pointer);
                        if (captured == .inline_union) {
                            const u = captured.inline_union;
                            return sig.setElement(index, try resolver.capturedUnionParameter(index, u.file, u.index));
                        }
                        if (captured == .inline_enum) {
                            resolver.enums[index] = captured.inline_enum;
                            break :blk .{ .integer = try captured.inline_enum.runtimeTag() };
                        }
                        if (f.nominal == null and f.pointee == null and captured == .type_arg and captured.type_arg == .small)
                            break :blk try captured.type_arg.scalar();
                        if (captured == .inline_struct and captured.inline_struct == .declared) {
                            const t = captured.inline_struct.declared;
                            if (captured.packedDeclaration()) return sig.setElement(index, try resolver.capturedPackedParameter(index, t));
                            return sig.setElement(index, try resolver.capturedStruct(t.file, t.inst));
                        }
                    };
                    const elem = try resolver.resolve(sig, index, param.ty.ref, &sig.passing[index]);
                    if (elem == .row and param.optional) return error.UnsupportedSignature;
                    if (elem == .record or elem == .row) return sig.setElement(index, elem);
                    break :blk elem.scalar;
                };
            }
            break :blk try p.resolveValueType(param.ty, sig);
        };
    }

    fn boundToType(sig: *const Signature, index: ?usize) bool {
        const arg = sig.instance[index orelse return false];
        return arg == .type_arg and arg.type_arg.is(.type_type);
    }

    pub fn typeArgument(sig: *const Signature, param: generic.Parameter) bool {
        if (param.ty == .type_of and !param.optional) return switch (sig.instance[param.ty.type_of]) {
            .type_arg, .record_type, .record_pointer_type, .inline_struct, .inline_enum, .inline_union, .factory_type, .inline_callback_type => true,
            else => false,
        };
        return param.isTypeArgument() or (param.ty == .parameter and sig.boundToType(param.ty.parameter));
    }

    fn indirectParameter(sig: *Signature, arena: Allocator, index: usize, shape: Element.ConstIndirect, optional: bool) !void {
        const saved = try arena.create(Element.ConstIndirect);
        saved.* = shape;
        sig.indirect_records.set(index);
        sig.optional_pointers.setValue(index, optional);
        sig.aggregate_info[index] = .{ .const_indirect = saved };
        sig.passing[index] = if (shape.writable) .writable else .read_only;
    }

    fn optionalSingleParameter(sig: *Signature, index: usize, p: *const Program, single: Result.OptionalSingle) !void {
        if (single.nested) sig.nested_optional_pointers.set(index);
        sig.passing[index] = single.passing;
        sig.alignments[index] = single.alignment;
        if (single.child == .optional_address) return sig.sliceElement(index, p, single.child);
        sig.setElement(index, single.child);
    }

    fn singleParameter(sig: *Signature, index: usize, ptr: anytype) !void {
        sig.passing[index] = try pointer.Passing.forSingle(ptr.writable, ptr.is_volatile).qualified(ptr.allow_zero);
        sig.alignments[index] = ptr.alignment;
        if (@TypeOf(ptr) == Result.Single) return sig.setElement(index, ptr.child);
        if (ptr.child == .incomplete) return sig.setElement(index, .{ .incomplete = null });
        sig.scalars[index] = ptr.child.scalar;
    }

    fn scalarSliceParameter(sig: *Signature, index: usize, slice: Result.Slice) void {
        sig.passing[index] = slice.passing;
        sig.setElement(index, slice.elem);
        if (slice.is_volatile) sig.volatile_slices.set(index);
        if (slice.sentinel_bits) |bits| {
            sig.sentinel_slices.set(index);
            sig.aggregate_info[index] = .{ .sentinel = bits };
        }
    }

    fn pointerParameter(sig: *Signature, index: usize, ptr: pointer.Info) void {
        sig.alignments[index] = ptr.attrs.alignment;
        sig.passing[index] = ptr.passing();
        sig.scalars[index] = .{ .integer = ptr.child };
        if (ptr.sentinel) |bits| {
            sig.sentinel_slices.set(index);
            sig.aggregate_info[index] = .{ .sentinel = bits };
        }
    }

    fn boundRecord(arg: Argument) ?*const Record {
        return switch (arg) {
            .record_type => |r| r.record,
            .inline_struct => |fields| fields.recordIdentity(),
            else => null,
        };
    }

    fn sliceChild(sig: *const Signature, p: *const Program, decl: Decl, count: usize, inner: pointer.Type, resolver: anytype) !Element {
        const child = inner.elem.toIndex() orelse return Element.sliceType(inner);
        if (@TypeOf(resolver) != @TypeOf(null) and (inner.passing == .read_only or inner.passing == .writable))
            return try namedPointerElement(inner, false, resolver) orelse error.UnsupportedSignature;
        if (inner.passing != .slice and inner.passing != .mutable_slice) return error.UnsupportedSignature;
        const func = (try p.result(decl.value_body.?)).toIndex().?;
        const params = p.zir.getFnInfo(func).param_body[0..count];
        const slot = std.mem.findScalar(Inst.Index, params, child) orelse return p.recordSliceElement(inner, resolver, null);
        const arg = sig.instance[slot];
        if (arg != .type_arg) return error.UnsupportedSignature;
        return .{ .slice = .{
            .child = .{ .integer = try arg.type_arg.integer() },
            .writable = inner.passing.isMutableSlice(),
            .optional = false,
        } };
    }

    fn resolveSliceResult(sig: *const Signature, spec: generic.Signature, resolver: anytype) !Result.Slice {
        const slice = spec.result.slice;
        if (slice.is_volatile) return sig.resolveSlice(slice);
        const elem = sig.instance[slice.parameter orelse return sig.resolveSlice(slice)];
        if (@TypeOf(resolver) != @TypeOf(null) and slice.sentinel == null and elem.packedDeclaration()) return .{
            .elem = try resolver.capturedPackedElement(elem.inline_struct.declared),
            .passing = .forSlice(!slice.writable, false),
        };
        if (slice.sentinel == null and elem == .inline_enum) return .{
            .elem = .{ .enumeration = elem.inline_enum },
            .passing = .forSlice(!slice.writable, false),
        };
        if (slice.sentinel == null and elem == .inline_union) return .{
            .elem = .{ .union_storage = elem.inline_union.storage orelse return error.UnsupportedSignature },
            .passing = .forSlice(!slice.writable, false),
        };
        if (slice.sentinel == null) if (boundRecord(elem)) |record| return .{
            .elem = .{ .record = record },
            .passing = .forSlice(!slice.writable, false),
        };
        if (slice.sentinel == null and elem == .type_arg and elem.type_arg == .array) return .{
            .elem = elem.type_arg.array.asRow(),
            .passing = .forSlice(!slice.writable, false),
        };
        if (slice.sentinel == null and elem == .type_arg and (elem.type_arg == .pointer or elem.type_arg == .optional_slice or elem.type_arg == .const_slice_table or elem.type_arg == .record_array or elem.type_arg == .tuple_optional_record)) return .{
            .elem = try Factory.capturedElement(elem),
            .passing = .forSlice(!slice.writable, false),
        };
        if (slice.sentinel == null and elem == .type_arg and elem.type_arg == .single_pointer) return .{
            .elem = try elem.type_arg.single_pointer.sliceElement(),
            .passing = .forSlice(!slice.writable, false),
        };
        if (elem != .type_arg or elem.type_arg != .optional_many) return sig.resolveSlice(slice);
        const ptr = elem.type_arg.optional_many;
        const sentinel = slice.sentinel orelse return .optionalMany(ptr, !slice.writable, null);
        const i = sentinel.parameter;
        const end = sig.instance[i];
        if (spec.params[i].optional or end != .many_payload) return error.TypeMismatch;
        if (end.many_payload != .address) return error.UnsupportedSignature;
        try pointer.checkOptionalMany(sig.comptimeMany(spec.params[i]) orelse return error.UnsupportedSignature, ptr);
        return .optionalMany(ptr, !slice.writable, end.many_payload.address);
    }

    fn resolveSlice(sig: *const Signature, slice: generic.Slice) !Result.Slice {
        if (slice.is_volatile) {
            if (slice.parameter) |i| if (boundRecord(sig.instance[i])) |record| {
                if (record.hasBorrow(.any)) return error.UnsupportedSignature;
                return .{ .elem = .{ .record = record }, .passing = .forSlice(!slice.writable, false), .is_volatile = true };
            };
            const int = if (slice.parameter) |i| switch (sig.instance[i]) {
                .type_arg => |ty| try ty.integer(),
                else => return error.UnsupportedSignature,
            } else try intType(slice.elem);
            return .volatileInteger(int, slice.writable);
        }
        const child = if (slice.parameter) |i| blk: {
            const elem = sig.instance[i];
            if (elem == .type_arg and slice.sentinel == null) {
                if (elem.type_arg == .optional) break :blk (try optionalScalarElement(elem.type_arg.optional)).scalar;
                if (elem.type_arg.wordPair()) |int| break :blk Scalar{ .integer = int };
                if (elem.type_arg.extendedFloat()) return .{ .elem = .{ .extended = elem.type_arg.ref }, .passing = pointer.Passing.forSlice(!slice.writable, false) };
            }
            if (elem != .type_arg or (elem.type_arg != .ref and elem.type_arg != .small)) return error.UnsupportedSignature;
            if (elem.type_arg.is(.void_type)) break :blk Scalar.void_value;
            break :blk try elem.type_arg.scalar();
        } else if (slice.elem == .void_type) Scalar.void_value else try Scalar.fromElementRef(slice.elem);
        return sig.scalarSlice(slice, child);
    }

    fn scalarSlice(sig: *const Signature, slice: generic.Slice, child: Scalar) !Result.Slice {
        const bits: ?u64 = if (slice.sentinel) |sentinel| blk: {
            if (sentinel == .zero) break :blk 0;
            const end = sig.instance[sentinel.parameter];
            if (end != .value_arg or !std.meta.eql(end.value_arg.ty, child)) return error.TypeMismatch;
            break :blk switch (end.value_arg.value) {
                .bits => |bits| bits,
                .undef => return error.Uninitialized,
                .null_value => return error.UnsupportedSignature,
            };
        } else null;
        return .{ .elem = .{ .scalar = child }, .passing = pointer.Passing.forSlice(!slice.writable, bits != null), .sentinel_bits = bits };
    }

    // The same ZIR can produce a different ABI in each instance.
    pub fn specializeCallback(sig: *const Signature, p: *const Program, ty: generic.Type, resolver: anytype) !*const Signature {
        const cb = ty.callback;
        var bindings: [max_parameters]generic.Callback.Binding = undefined;
        var count: usize = 0;
        for (cb.outer, sig.instance[0..cb.outer.len]) |inst, value| {
            if (value != .type_arg or value.type_arg != .ref) continue;
            bindings[count] = .{ .param = inst, .ty = value.type_arg.ref };
            count += 1;
        }
        var params: [max_parameters]generic.Callback.Parameter = undefined;
        const proto = (generic.Callback.decodePointer(p.zir, cb.ptr, &params, bindings[0..count]) catch return error.UnsupportedSignature) orelse return error.UnsupportedSignature;
        return p.finishCallback(proto, resolver, resolver.sema.symbols, null, 0);
    }

    fn capturedSlice(sig: *const Signature, p: *const Program, block: Inst.Index, params: []const generic.Parameter, decl: Decl, resolver: anytype) !Result.Slice {
        const branch = try iteration.Branch.read(p.zir, block);
        const test_inst = p.blockBody(block)[0];
        if (branch.condition != test_inst.toRef() or p.tag(test_inst) != .is_non_null) return error.UnsupportedSignature;
        const operand = p.data(test_inst).un_node.operand;
        const arg = for (params, sig.instance) |param, value| {
            if (param.inst.toRef() == operand and param.is_comptime and value == .value_arg and value.value_arg.ty == .optional) break value.value_arg;
        } else return error.UnsupportedSignature;
        const sentinel = switch (arg.value) {
            .bits => |bits| bits,
            .null_value => null,
            .undef => return error.Uninitialized,
        };
        const arm = if (sentinel != null) branch.yes else branch.no;
        if (arm.len < 3 or try p.breakTarget(arm[arm.len - 1]) != block) return error.UnsupportedSignature;
        const cast = arm[arm.len - 2];
        const index = arm[arm.len - 3];
        if (try p.result(arm) != cast.toRef() or p.tag(cast) != .as_node or p.tag(index) != .ptr_type) return error.UnsupportedSignature;
        const as = p.zir.extraData(Inst.As, p.data(cast).pl_node.payload_index).data;
        if (as.dest_type != .type_type or as.operand != index.toRef()) return error.UnsupportedSignature;
        const ptr = p.data(index).ptr_type;
        if (ptr.size != .slice or ptr.flags.is_allowzero or ptr.flags.is_volatile or ptr.flags.has_addrspace or ptr.flags.has_bit_range or ptr.flags.has_sentinel != (sentinel != null)) return error.UnsupportedSignature;
        const extra = p.zir.extraData(Inst.PtrType, ptr.payload_index);
        const elem = try Scalar.fromElementRef(extra.data.elem_type);
        if (elem != .integer) return error.UnsupportedSignature;
        var prefix = arm[0 .. arm.len - 3];
        if (sentinel != null) {
            if (prefix.len < 2 or p.tag(prefix[0]) != .optional_payload_unsafe or p.data(prefix[0]).un_node.operand != operand or p.tag(prefix[1]) != .as_node) return error.UnsupportedSignature;
            const end = p.zir.extraData(Inst.As, p.data(prefix[1]).pl_node.payload_index).data;
            if (end.dest_type != extra.data.elem_type or end.operand != prefix[0].toRef() or p.zir.refSlice(extra.end, 1)[0] != prefix[1].toRef()) return error.UnsupportedSignature;
            if (!std.meta.eql(elem, arg.ty.optional.scalar())) return error.UnsupportedSignature;
            prefix = prefix[2..];
        }
        for (prefix) |step| switch (p.tag(step)) {
            .dbg_stmt => {},
            .field_call, .int => if (!ptr.flags.has_align or step.toRef() != p.zir.refSlice(extra.end + @as(usize, @intFromBool(ptr.flags.has_sentinel)), 1)[0]) return error.UnsupportedSignature,
            else => return error.UnsupportedSignature,
        };
        return .{
            .elem = .{ .scalar = elem },
            .passing = .forSlice(!ptr.flags.is_mutable, sentinel != null),
            .sentinel_bits = sentinel,
            .alignment = if (ptr.flags.has_align) try resolver.resultAlignment(decl, index, sig.instance) else null,
        };
    }

    pub fn specializeResult(sig: *Signature, p: *const Program, decl: Decl, spec: generic.Signature, resolver: anytype, context: ?Context) !void {
        if (@TypeOf(resolver) != @TypeOf(null) and spec.wrapper == .plain and spec.result == .parameter and sig.instance[spec.result.parameter] == .record_type) {
            if (try resolver.packedArgumentDecl(sig.instance[spec.result.parameter])) |d| {
                sig.result = try resolver.capturedPackedResult(d);
                return;
            }
        }
        if (@TypeOf(resolver) != @TypeOf(null) and spec.wrapper == .plain and spec.result == .parameter and sig.instance[spec.result.parameter] == .inline_struct) {
            const arg = sig.instance[spec.result.parameter];
            sig.result = if (arg.packedDeclaration())
                try resolver.packedTypeResult(spec.result, sig.instance)
            else
                .{ .record = try resolver.runtimeStruct(arg.inline_struct) };
            return;
        }
        if (spec.wrapper == .optional and spec.result == .pointer and spec.result.pointer.child == .capture) {
            const ptr = spec.result.pointer;
            if (ptr.many or ptr.aligned != null) return error.UnsupportedSignature;
            const arg = try (context orelse return error.UnsupportedSignature).factory.capture(p, ptr.child.capture);
            if (try Factory.resultRecord(arg, resolver)) |record| {
                sig.result = .{ .optional_single = .recordPointer(record, ptr.writable) };
                return;
            }
            // Only many pointers carry a nominal enum's identity through indexing.
            if (arg != .type_arg or (arg.type_arg == .array and arg.type_arg.array.sentinel != null)) return error.UnsupportedSignature;
            sig.result = .{ .optional_single = .{
                .child = try Factory.capturedElement(arg),
                .passing = if (ptr.writable) .writable else .read_only,
                .nested = false,
            } };
            return;
        }
        if (spec.wrapper != .fallible and spec.result == .callback) {
            if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
            const callback = try sig.specializeCallback(p, spec.result, resolver);
            sig.result = if (spec.wrapper == .optional) .{ .optional_callback = callback } else .{ .callback = callback };
            return;
        }
        if (spec.wrapper != .fallible and spec.result == .parameter and sig.instance[spec.result.parameter] == .inline_callback_type) {
            const callback = sig.instance[spec.result.parameter].inline_callback_type.sig;
            sig.result = if (spec.wrapper == .optional) .{ .optional_callback = callback } else .{ .callback = callback };
            return;
        }
        if (spec.wrapper != .fallible) if (sig.constantFloatType(p, spec.result)) |ref| {
            if (ref == .comptime_float_type) return error.UnsupportedSignature;
            sig.result = if (spec.wrapper == .optional) .{ .optional_wide = .{ .extended = ref } } else .{ .extended = ref };
            return;
        };
        const set = if (spec.error_parameter) |slot| blk: {
            if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
            const i = spec.error_set.toIndex().?;
            if (p.tag(i) == .field_ptr_load) {
                const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
                break :blk try resolver.pointeeSet(sig.instance[slot], p.zir.nullTerminatedString(field.field_name_start));
            }
            if (p.tag(i) == .switch_block) {
                const arg = sig.instance[slot];
                if (arg != .enum_arg) return error.UnsupportedSignature;
                const owner = try p.enumDecl(spec.params[slot].ty.ref);
                const sel = try p.selectCapturedEnum(resolver.sema.arena, p.zir.getSwitchBlock(i), p, owner.inst, arg.enum_arg) orelse return error.UnsupportedSignature;
                if (sel.capture != .none or try p.breakTarget(sel.body[sel.body.len - 1]) != i) return error.UnsupportedSignature;
                var expr = try p.result(sel.body);
                var prefix = sel.body[0 .. sel.body.len - 1];
                if (expr.toIndex()) |cast| if (p.tag(cast) == .as_node) {
                    const as = p.zir.extraData(Inst.As, p.data(cast).pl_node.payload_index).data;
                    if (as.dest_type != .type_type or prefix.len == 0 or prefix[prefix.len - 1] != cast) return error.UnsupportedSignature;
                    expr = as.operand;
                    prefix = prefix[0 .. prefix.len - 1];
                };
                if ((try names.setPrefix(&p.zir, prefix, expr)).len != 0) return error.UnsupportedSignature;
                break :blk try p.errorSet(expr, resolver);
            }
            break :blk try resolver.parameterSet(slot, sig.instance[slot]);
        } else if (@TypeOf(resolver) != @TypeOf(null) and spec.error_set != .none and spec.error_set.toIndex() != null and
            (p.tag(spec.error_set.toIndex().?) == .call or p.tag(spec.error_set.toIndex().?) == .field_call))
        blk: {
            break :blk try resolver.specializedSet(spec.error_set, spec.params, sig.instance);
        } else try p.errorSet(spec.error_set, resolver);
        if (spec.result == .struct_decl) {
            if (@TypeOf(resolver) == @TypeOf(null) or spec.wrapper == .optional or spec.optional_payload) return error.UnsupportedSignature;
            const record = try resolver.signatureRecord(decl, spec.result.struct_decl, sig.instance);
            sig.result = if (spec.wrapper == .fallible)
                .{ .error_record = .{ .payload = record, .errors = set } }
            else
                .{ .record = record };
            return;
        }
        if (spec.wrapper == .fallible) {
            const number: ?Inst.Ref = if (sig.comptimeInt(spec.result)) .comptime_int_type else sig.constantFloatType(p, spec.result);
            if (number) |ref| {
                if (spec.optional_payload) return error.UnsupportedSignature;
                sig.result = if (ref == .comptime_int_type or ref == .comptime_float_type)
                    .{ .error_comptime = .{ .payload = ref, .errors = set } }
                else
                    .{ .error_wide = .{ .payload = .{ .extended = ref }, .errors = set } };
                return;
            }
        }
        if (@TypeOf(resolver) != @TypeOf(null) and spec.wrapper == .fallible and resolver.packed_result != null) {
            if (spec.optional_payload) return error.UnsupportedSignature;
            sig.result = try resolver.falliblePackedResult(set);
            return;
        }
        if (@TypeOf(resolver) != @TypeOf(null) and spec.wrapper == .fallible and spec.result == .ref) {
            if (spec.result.ref.toIndex()) |block| if (p.tag(block) == .block) {
                const slice = try sig.capturedSlice(p, block, spec.params, decl, resolver);
                sig.result = .{ .error_slice = .{ .payload = slice, .errors = set, .optional = false } };
                return;
            };
        }
        if (spec.optional_payload and spec.result == .ref) {
            sig.result = try p.namedErrorResult(spec.result.ref, set, resolver, context) orelse return error.UnsupportedSignature;
            switch (sig.result) {
                .error_tagged => |*r| r.optional = true,
                .error_record => |*r| if (r.wrapper == .plain) {
                    r.wrapper = .optional;
                } else return error.UnsupportedSignature,
                else => return error.UnsupportedSignature,
            }
            return;
        }
        if (spec.wrapper == .plain and spec.result == .pointer and spec.result.pointer.child == .computed) {
            if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
            const ptr = spec.result.pointer;
            const child = try resolver.computedResult(decl, ptr.child.computed, sig.instance);
            if (child != .scalar) return error.UnsupportedSignature;
            sig.result = .{ .single = .scalar(child.scalar, .forSingle(ptr.writable, false)) };
            return;
        }
        if (spec.result == .pointer and (spec.result.pointer.child == .parameter or spec.result.pointer.child == .named)) {
            const ptr = spec.result.pointer;
            if (ptr.many) return error.UnsupportedSignature;
            const passing: pointer.Passing = .forSingle(ptr.writable, false);
            var single = if (ptr.child == .named) blk: {
                const i = ptr.child.named;
                if (spec.wrapper == .optional or spec.optional_payload) break :blk Result.Single.init(try p.optionalChild(i.toRef(), resolver), passing);
                if (p.tag(i) == .decl_val) if (try p.recordType(i)) |record| break :blk Result.Single.init(.{ .record = record }, passing);
                if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                break :blk Result.Single.init(try resolver.fileRecord(i.toRef(), .pointer) orelse return error.UnsupportedSignature, passing);
            } else switch (sig.instance[ptr.child.parameter]) {
                .record_type => |ty| Result.Single.init(.{ .record = ty.record }, passing),
                .inline_enum => |ty| Result.Single.init(.{ .enumeration = ty }, passing),
                .inline_union => |u| if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature else Result.Single.init(try resolver.capturedPointee(.{ .file = u.file, .inst = u.index }), passing),
                .inline_struct => |fields| blk: {
                    if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                    if (fields == .declared and fields.declared.schema().layout == .@"packed")
                        break :blk Result.Single.init(try resolver.capturedPointee(fields.declared), passing);
                    const record = if (fields == .tuple)
                        try resolver.parameterTuple(spec.params[ptr.child.parameter].inst, decl.src_node, fields.tuple.fields orelse return error.UnsupportedSignature)
                    else
                        try resolver.runtimeStruct(fields);
                    break :blk Result.Single.init(.{ .record = record }, passing);
                },
                .inline_local => if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature else try resolver.inlinePointerResult(ptr.child.parameter, passing),
                .type_arg => |ty| if (ty == .array) blk: {
                    var array = Result.arrayPointer(ty.array.ty, if (ptr.writable) .writable else .read_only);
                    array.array_sentinel = ty.array.sentinel;
                    break :blk array;
                } else if (ty == .single_pointer)
                    Result.Single.init(.{ .address = try ty.single_pointer.addressElement() }, passing)
                else if (ty == .pointer and ptr.writable and spec.wrapper == .fallible and !ty.pointer.attrs.is_volatile)
                    Result.Single.init(.{ .slice = try Element.Slice.fromInfo(ty.pointer) }, passing)
                else if (ty == .vector and ptr.writable and spec.wrapper == .fallible) blk: {
                    _ = try ty.vector.storageLane();
                    break :blk Result.Single.init(.{ .vector = ty.vector }, passing);
                } else if (ty == .optional)
                    Result.Single.init(try optionalScalarElement(ty.optional), passing)
                else
                    Result.Single.scalar(try ty.scalar(), passing),
                else => return error.UnsupportedSignature,
            };
            if (ptr.aligned) |inst| {
                if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                single.alignment = try resolver.resultAlignment(decl, inst, sig.instance);
            }
            if (spec.wrapper == .optional or spec.optional_payload) {
                if (single.child != .record and single.child != .incomplete) return error.UnsupportedSignature;
                const opt: Result.OptionalSingle = .{ .child = single.child, .passing = passing, .alignment = single.alignment, .nested = false };
                sig.result = if (spec.optional_payload) .{ .error_optional_single = .{ .payload = opt, .errors = set } } else .{ .optional_single = opt };
            } else {
                sig.result = if (spec.wrapper == .fallible) .{ .error_single = .{ .payload = single, .errors = set } } else .{ .single = single };
            }
            return;
        }
        if (@TypeOf(resolver) != @TypeOf(null) and spec.result == .parameter and spec.wrapper == .fallible) {
            const slot = spec.result.parameter;
            if (try resolver.sliceArgument(slot, sig.instance[slot])) |slice| {
                sig.result = .{ .error_slice = .{ .payload = slice, .errors = set, .optional = spec.optional_payload } };
                return;
            }
            if (try resolver.optionalTaggedArgument(slot, sig.instance[slot])) |tagged| {
                if (spec.optional_payload) return error.UnsupportedSignature;
                sig.result = .{ .error_tagged = .{ .payload = tagged, .errors = set, .optional = true } };
                return;
            }
            if (try resolver.taggedArgument(slot, sig.instance[slot])) |tagged| {
                sig.result = .{ .error_tagged = .{ .payload = tagged, .errors = set, .optional = spec.optional_payload } };
                return;
            }
        }
        if (spec.result == .parameter and sig.instance[spec.result.parameter] == .record_type) {
            const record = sig.instance[spec.result.parameter].record_type.record;
            sig.result = switch (spec.wrapper) {
                .plain => .{ .record = record },
                .fallible => .{ .error_record = .{
                    .payload = record,
                    .errors = set,
                    .wrapper = if (spec.optional_payload) .optional else .plain,
                } },
                .optional => .{ .optional_record = record },
            };
            return;
        }
        if (spec.result == .array) {
            const array = spec.result.array;
            const len = if (array.computed) |root| blk: {
                if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                break :blk try resolver.resultDimension(decl, root, sig.instance);
            } else if (@TypeOf(resolver) != @TypeOf(null) and array.named_len)
                try resolver.signatureDimension(array.len, array.params, sig.instance)
            else
                try arrayDimension(sig.instance, p, array, resolver);
            if (array.mode == .value) {
                const payload = try arrayResult(sig.instance, p, array, len, resolver, decl);
                sig.result = switch (spec.wrapper) {
                    .plain => .{ .array = payload },
                    .fallible => .{ .error_array = .{ .payload = payload, .errors = set, .wrapper = if (spec.optional_payload) .optional else .plain } },
                    .optional => return error.UnsupportedSignature,
                };
            } else {
                const ty = try fixedArrayLen(sig.instance, p, array, len, resolver);
                var ptr = Result.arrayPointer(ty, array.mode);
                ptr.array_sentinel = array.sentinel;
                sig.result = switch (spec.wrapper) {
                    .plain => .{ .single = ptr },
                    .fallible => .{ .error_single = .{ .payload = ptr, .errors = set } },
                    .optional => return error.UnsupportedSignature,
                };
            }
            return;
        }
        if (spec.wrapper == .fallible and spec.result == .parameter) payload: {
            const ty = sig.boundType(p, spec.result) orelse break :payload;
            switch (ty) {
                .vector => |v| {
                    sig.result = try Result.errorVector(v, set);
                    sig.result.error_vector.optional = spec.optional_payload;
                },
                .array, .optional_wide => {
                    const a = if (ty == .array) ty.array else if (ty.optional_wide == .array and !spec.optional_payload) ty.optional_wide.array else break :payload;
                    sig.result = .{ .error_array = .{
                        .payload = .{ .elem = a.ty.element(), .len = a.ty.len, .sentinel = a.sentinel },
                        .errors = set,
                        .wrapper = if (spec.optional_payload or ty == .optional_wide) .optional else .plain,
                    } };
                },
                else => break :payload,
            }
            return;
        }
        const result_ptr = sig.boundPointer(spec.result);
        const bound_payload = if (@TypeOf(resolver) != @TypeOf(null))
            try resolver.boundPayload(decl.src_node, spec, sig.instance)
        else
            null;
        if (spec.result == .type_call or result_ptr != null or bound_payload != null) {
            const payload: Result = bound_payload orelse if (spec.result == .type_call) blk: {
                if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                break :blk try resolver.computedResult(decl, spec.result.type_call, sig.instance);
            } else blk: {
                const ptr = result_ptr.?;
                if (ptr.size == .slice or (ptr.size == .c and spec.wrapper == .plain)) break :blk .fromSlice(ptr);
                if (ptr.size != .many or spec.wrapper != .optional or (ptr.sentinel orelse 0) != 0) return error.UnsupportedSignature;
                sig.result = .{ .optional_single = .{
                    .child = .{ .scalar = .{ .integer = ptr.child } },
                    .passing = ptr.passing(),
                    .alignment = ptr.attrs.alignment,
                    .nested = false,
                } };
                return;
            };
            sig.result = switch (spec.wrapper) {
                .plain => payload,
                .fallible => switch (payload) {
                    .scalar => |ty| if (!spec.optional_payload) .{ .error_scalar = .{ .payload = ty, .errors = set } } else return error.UnsupportedSignature,
                    .plain_void => if (!spec.optional_payload) .{ .error_void = set } else return error.UnsupportedSignature,
                    .tagged => |tagged| .{ .error_tagged = .{ .payload = tagged, .errors = set, .optional = spec.optional_payload } },
                    .single => |ptr| if (spec.optional_payload) return error.UnsupportedSignature else .{ .error_single = .{ .payload = ptr, .errors = set } },
                    .optional_single => |ptr| if (spec.optional_payload) return error.UnsupportedSignature else .{ .error_optional_single = .{ .payload = ptr, .errors = set } },
                    .array => |a| if (spec.optional_payload) return error.UnsupportedSignature else .{ .error_array = .{ .payload = a, .errors = set, .wrapper = .plain } },
                    .optional_slice => |slice| if (spec.optional_payload) return error.UnsupportedSignature else .{ .error_slice = .{ .payload = slice, .errors = set, .optional = true } },
                    .slice => .{ .error_slice = .{ .payload = payload.slice, .errors = set, .optional = spec.optional_payload } },
                    .optional_record => |record| if (spec.optional_payload) return error.UnsupportedSignature else .{ .error_record = .{ .payload = record, .errors = set, .wrapper = .optional } },
                    .optional_tagged => |tagged| if (spec.optional_payload) return error.UnsupportedSignature else .{ .error_tagged = .{ .payload = tagged, .errors = set, .optional = true } },
                    .record => .{ .error_record = .{ .payload = payload.record, .errors = set, .wrapper = if (spec.optional_payload) .optional else .plain } },
                    else => return error.UnsupportedSignature,
                },
                .optional => switch (payload) {
                    .slice => |slice| if (slice.passing.isMany())
                        .{ .optional_single = .{ .child = slice.elem, .passing = slice.passing, .alignment = slice.alignment, .nested = false } }
                    else
                        .{ .optional_slice = slice },
                    .record => .{ .optional_record = payload.record },
                    .scalar => try Result.optionalScalar(payload.scalar),
                    .tagged => |tagged| .{ .optional_tagged = tagged },
                    .single => |one| if (one.allow_zero or one.is_volatile or one.array_len != null) return error.UnsupportedSignature else .{ .optional_single = .{
                        .child = one.child,
                        .passing = .forSingle(one.writable, false),
                        .alignment = one.alignment,
                        .nested = false,
                    } },
                    else => return error.UnsupportedSignature,
                },
            };
            return;
        }
        if (spec.optional_payload and spec.result == .parameter) return error.UnsupportedSignature;
        if (@TypeOf(resolver) != @TypeOf(null)) if (if (spec.result == .enum_decl) try resolver.anonymousEnumType(spec.result.enum_decl) else try resolver.enumOf(spec.result, sig.instance)) |e| {
            if (spec.optional_payload) return error.UnsupportedSignature;
            if (spec.wrapper == .fallible and e.tag.isWordPair()) return error.UnsupportedSignature;
            const payload = try resolver.enumResult(e, spec.wrapper == .optional);
            sig.result = if (spec.wrapper == .fallible) try Result.errorScalar(payload.scalar, set) else payload;
            return;
        };
        if (spec.result == .ref) {
            if (@TypeOf(resolver) != @TypeOf(null) and spec.wrapper == .plain) {
                const scope = if (resolver.enclosing) |e| e.container() else null;
                if (try p.scopedCallbackAlias(spec.result.ref, scope, resolver)) |cb| {
                    sig.result = .{ .callback = cb };
                    return;
                }
            }
            if (spec.wrapper == .plain and spec.result.ref == .anyerror_type) {
                sig.result = .{ .bare_error = null };
                return;
            }
            if (spec.wrapper == .plain) if (spec.result.ref.toIndex()) |i| if (p.tag(i) == .error_set_decl) {
                sig.result = .{ .bare_error = try ErrorSet.literal(p, i) };
                return;
            };
            if (@TypeOf(resolver) != @TypeOf(null)) if (spec.result.ref.toIndex()) |i| if (p.isTupleDecl(i)) {
                const tuple = try resolver.tupleResult(i, decl, spec.params, sig.instance);
                sig.result = switch (spec.wrapper) {
                    .plain => .{ .record = tuple },
                    .optional => .{ .optional_record = tuple },
                    .fallible => .{ .error_record = .{ .payload = tuple, .errors = set, .wrapper = .plain } },
                };
                return;
            };
            if (spec.result.ref.toIndex()) |i| if (p.tag(i) == .switch_block or p.isTypeQuery(i) or p.tag(i) == .optional_payload_safe or p.tag(i) == .array_type or p.isTypeParameterMember(i, spec.params)) {
                if (@TypeOf(resolver) != @TypeOf(null) and spec.wrapper == .fallible and p.tag(i) == .optional_payload_safe) {
                    const ty = try resolver.queryResult(decl, i, spec.params, sig.instance, false);
                    if (ty != .record) return error.UnsupportedSignature;
                    sig.result = .{ .error_record = .{ .payload = ty.record, .errors = set } };
                    return;
                }
                if (@TypeOf(resolver) == @TypeOf(null) or spec.wrapper != .plain) return error.UnsupportedSignature;
                sig.result = if (p.tag(i) == .switch_block)
                    try resolver.switchResult(decl, i)
                else
                    try resolver.queryResult(decl, i, spec.params, sig.instance, false);
                return;
            };
            if (spec.wrapper == .fallible) {
                if (try p.namedErrorResult(spec.result.ref, set, resolver, context)) |ty| {
                    sig.result = ty;
                    return;
                }
            } else if (try p.namedResult(spec.result.ref, spec.wrapper, resolver, context)) |ty| {
                sig.result = ty;
                return;
            }
        }
        if (spec.result == .slice or spec.result == .computed_slice) {
            var slice: Result.Slice = if (spec.result == .computed_slice) blk: {
                if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                break :blk try resolver.computedSlice(decl, spec.result.computed_slice, sig.instance);
            } else blk: {
                const child = spec.result.slice;
                if (child.is_volatile) {
                    if (spec.wrapper != .plain) return error.UnsupportedSignature;
                    break :blk try sig.resolveSlice(child);
                }
                if (@TypeOf(resolver) != @TypeOf(null) and child.sentinel == null) if (child.parameter) |param| {
                    const arg = sig.instance[param];
                    if (arg == .inline_local) break :blk .{
                        .elem = try resolver.inlineSliceElement(param),
                        .passing = .forSlice(!child.writable, false),
                    };
                    if (arg.packedDeclaration()) break :blk .{
                        .elem = try resolver.capturedPackedElement(arg.inline_struct.declared),
                        .passing = .forSlice(!child.writable, false),
                    };
                };
                if (@TypeOf(resolver) != @TypeOf(null) and child.namedChild() and child.sentinel != null) {
                    const slot = generic.captureSlot(p.zir, child.elem.toIndex().?) orelse return error.UnsupportedSignature;
                    const elem = try resolver.capturedSliceElement(slot);
                    if (elem != .scalar) return error.UnsupportedSignature;
                    break :blk try sig.scalarSlice(child, elem.scalar);
                }
                if (child.parameter == null and child.sentinel == null) {
                    if (child.elem.toIndex() == null) if (try pointer.decode(&p.zir, child.elem)) |inner| {
                        if (inner.passing.isSlice()) break :blk .{
                            .elem = try Element.sliceType(inner),
                            .passing = .forSlice(!child.writable, false),
                        };
                    };
                    if (child.elem.toIndex()) |i| if (p.tag(i) == .ptr_type) {
                        if (p.data(i).ptr_type.size == .slice or (p.data(i).ptr_type.size == .one and (child.writable or spec.wrapper == .fallible))) break :blk .{
                            .elem = try sig.sliceChild(p, decl, spec.params.len, (try pointer.decode(&p.zir, child.elem)).?, resolver),
                            .passing = .forSlice(!child.writable, false),
                        };
                        if (!child.writable and spec.wrapper == .plain and p.data(i).ptr_type.size == .one) {
                            const func = (try p.result(decl.value_body.?)).toIndex().?;
                            sig.result = try p.functionResult(decl, p.zir.getFnInfo(func), resolver, context, false);
                            return;
                        }
                    };
                    if (@TypeOf(resolver) != @TypeOf(null)) if (child.elem.toIndex()) |i| if (p.tag(i) == .field_ptr_load) {
                        const ty = try resolver.signatureType(child.elem);
                        if (ty == .enum_type) {
                            _ = try ty.enum_type.runtimeTag();
                            break :blk .{ .elem = .{ .enumeration = ty.enum_type }, .passing = .forSlice(!child.writable, false) };
                        }
                    };
                    if (try p.resultRecord(child.elem, resolver, context)) |record|
                        break :blk .{ .elem = .{ .record = record }, .passing = .forSlice(!child.writable, false) };
                }
                break :blk try sig.resolveSliceResult(spec, resolver);
            };
            if (spec.result == .slice) if (spec.result.slice.aligned) |index| {
                if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                const size = p.data(index).ptr_type.size;
                slice.alignment = try resolver.resultAlignment(decl, index, sig.instance);
                if (size != .slice) {
                    if (slice.elem != .scalar or slice.elem.scalar != .integer) return error.UnsupportedSignature;
                    const info = try pointer.Info.init(slice.elem.scalar.integer, size, .{ .is_const = !spec.result.slice.writable, .is_volatile = false, .allow_zero = false, .alignment = slice.alignment }, slice.sentinel());
                    slice.passing = info.passing();
                }
            };
            sig.result = switch (spec.wrapper) {
                .plain => .{ .slice = slice },
                .optional => if (slice.passing.isMany()) return error.UnsupportedSignature else .{ .optional_slice = slice },
                .fallible => .{ .error_slice = .{ .payload = slice, .errors = set, .optional = spec.optional_payload } },
            };
            return;
        }
        if (spec.wrapper == .plain and spec.result == .ref and spec.result.ref == .noreturn_type) {
            sig.result = .never;
            return;
        }
        if (sig.isVoid(spec.result)) {
            sig.result = switch (spec.wrapper) {
                .plain => .plain_void,
                .fallible => .{ .error_void = set },
                .optional => .{ .scalar = .{ .optional = .void_value } },
            };
            return;
        }
        if (sig.boundType(p, spec.result)) |bound| {
            if (@TypeOf(resolver) != @TypeOf(null) and spec.wrapper == .plain and bound == .record_array) {
                sig.result = .{ .array = try resolver.recordArrayResult(bound.record_array) };
                return;
            }
            if (spec.wrapper == .plain and bound == .array) {
                sig.result = .{ .array = .fixed(bound.array.ty) };
                sig.result.array.sentinel = bound.array.sentinel;
                return;
            }
            if (spec.wrapper == .plain and bound == .single_pointer and bound.single_pointer.optional and bound.single_pointer.child == .scalar) {
                const ptr = bound.single_pointer;
                sig.result = .{ .optional_single = .{
                    .child = .{ .scalar = ptr.child.scalar },
                    .passing = try pointer.Passing.forSingle(ptr.writable, ptr.is_volatile).qualified(ptr.allow_zero),
                    .alignment = ptr.alignment,
                    .nested = false,
                } };
                return;
            }
            if (bound.indirectInt()) |int| {
                sig.result = switch (spec.wrapper) {
                    .plain => .{ .wide = int },
                    .fallible => .{ .error_wide = .{ .payload = .{ .integer = int }, .errors = set } },
                    .optional => .{ .optional_wide = .{ .integer = int } },
                };
                return;
            }
        }
        if (spec.wrapper == .plain and spec.result == .reify_int) {
            const int = try p.reifiedInt(spec.result, sig);
            sig.result = if (int.bits() > 64) .{ .wide = int } else .{ .scalar = .{ .integer = int } };
            return;
        }
        if (spec.result == .type_of and spec.wrapper != .optional) {
            if (sig.valueRecord(spec.result.type_of)) |r| {
                sig.result = if (spec.wrapper == .fallible) .{ .error_record = .{ .payload = r, .errors = set } } else .{ .record = r };
                return;
            }
        }
        if (spec.wrapper == .plain and spec.result == .peers) {
            var it = spec.result.peers;
            var record: ?*const Record = null;
            while (it.next()) |i| {
                const next = sig.valueRecord(i) orelse break;
                if (record) |r| if (!r.sameType(next)) return error.TypeMismatch;
                record = next;
            } else if (record) |r| {
                sig.result = .{ .record = r };
                return;
            }
        }
        const ty = try p.resolveValueType(spec.result, sig);
        if (ty == .integer and ty.integer.isWordPair()) {
            const int = ty.integer;
            sig.result = switch (spec.wrapper) {
                .plain => .{ .wide = int },
                .fallible => .{ .error_wide = .{ .payload = .{ .integer = int }, .errors = set } },
                .optional => .{ .optional_wide = .{ .integer = int } },
            };
            return;
        }
        sig.result = switch (spec.wrapper) {
            .plain => .{ .scalar = ty },
            .fallible => .{ .error_scalar = .{ .payload = ty, .errors = set } },
            .optional => try Result.optionalScalar(ty),
        };
    }

    pub fn place(sig: *const Signature, layout: *CallLayout, index: usize) !CallLayout.Span {
        if (sig.instance.len != 0 and sig.instance[index] == .tuple) {
            var next = layout.*;
            for (sig.instance[index].tuple) |field| _ = try next.field(field);
            const start = layout.count;
            layout.* = next;
            return .{ .start = start, .len = next.count - start };
        }
        if (!sig.runtime(index)) return layout.place(.erased);
        // Both C formats use one snapshot. Only binary128 can use an XMM slot.
        if (sig.c_abi and sig.extended[index] != .none)
            return layout.place(if (sig.extended[index] == .f128_type) .vector else .x87);
        // Only full-width SIMD values cross the call in an SSE slot. Other
        // private vectors pass one address to a snapshot of the logical lanes.
        const len = sig.vector_lens[index];
        if (len != 0) {
            if (sig.passing[index].isSingle()) return layout.place(.{ .passing = sig.passing[index] });
            const lane = sig.scalars[index];
            if (lane != .boolean and len * lane.layout().size == 16 and (lane != .integer or lane.integer.bits() == @backingInt(lane.storage()))) return layout.place(.vector);
            return layout.place(.{ .passing = .read_only });
        }
        if (sig.callbacks.isSet(index)) return layout.place(.callback);
        // The nullable snapshot address carries presence even for struct {}.
        if (sig.optional_records.isSet(index)) return layout.place(.{ .passing = .value });
        return layout.place(sig.parameter(index).shape());
    }

    pub fn recordValueSlot(sig: *const Signature, slot: usize) bool {
        var layout: CallLayout = .empty;
        for (sig.passing, 0..) |passing, i| {
            if (sig.named_params.isSet(i)) return false;
            const span = sig.place(&layout, i) catch return false;
            if (span.start != slot or span.len != 1) continue;
            return passing == .value and sig.runtime(i) and !sig.callbacks.isSet(i) and sig.parameter(i).elem == .record;
        }
        return false;
    }

    pub fn runtime(sig: *const Signature, index: usize) bool {
        if (sig.void_params.isSet(index)) return false;
        return sig.instance.len == 0 or switch (sig.instance[index]) {
            .frozen_records, .function_table, .frozen_union, .frozen_prototype, .union_slice_type, .function_proto => false,
            .array_arg, .vector_array_arg, .partial_vector, .enum_table, .captured_enum, .record_slice, .record_pointer_type, .many_payload, .tuple_layout, .inferred_error_void, .explicit_error_void, .explicit_error_integer, .explicit_error_record, .factory_type => false,
            .fixed, .inferred, .inferred_extended, .inferred_vector, .inferred_pointer, .inferred_single, .inferred_packed_pointer, .inferred_array, .inferred_record, .inferred_union => true,
            .source_location, .target_cpu, .type_arg, .record_type, .type_address, .literal, .float_literal, .value_arg, .undef_arg, .extended_float, .wide_int, .spill, .vector_arg, .string, .optional_bytes, .options, .inline_tuple, .inline_local, .inline_struct, .inline_enum, .inline_union, .inline_callback_type, .inline_error, .inline_mask, .inline_optional, .inline_vector, .enum_arg, .unnamed_enum, .union_arg, .null_enum, .tuple, .void_value, .singleton, .function => false,
        };
    }

    fn nestedSlice(sig: *Signature, index: usize, child: Element.Slice) void {
        sig.nested_slices.set(index);
        sig.optional_descriptors.setValue(index, child.optional);
        sig.slice_tables.setValue(index, child.child == .nested);
        sig.writable_children.setValue(index, child.writable);
        sig.child_alignments[index] = child.alignment;
        sig.aggregate_info[index] = .{ .record = if (child.child == .record) child.child.record else null };
        switch (child.child) {
            .integer, .nested => |int| sig.scalars[index] = .{ .integer = int },
            .record => {},
            .packed_record => |r| {
                sig.packed_tables.set(index);
                sig.aggregate_info[index] = .{ .packed_record = r };
            },
            .enumeration => |e| sig.setElement(index, .{ .enumeration = e }),
            .incomplete => |id| {
                sig.incomplete.set(index);
                sig.aggregate_info[index] = .{ .incomplete = id };
            },
            .union_storage => |u| {
                sig.union_tables.set(index);
                sig.aggregate_info[index] = .{ .union_storage = u };
            },
        }
        if (child.sentinel) |bits| {
            assert(child.child == .integer);
            sig.sentinel_slices.set(index);
            sig.aggregate_info[index] = .{ .sentinel = bits };
        }
    }

    fn prototypeElement(sig: *Signature, index: usize, arena: Allocator, elem: Element) !void {
        const shape = try arena.create(NestedArray);
        shape.* = .{ .elem = elem, .len = 0 };
        sig.nested_arrays.set(index);
        sig.aggregate_info[index] = .{ .nested_array = shape };
    }

    pub fn sliceElement(sig: *Signature, index: usize, p: *const Program, elem: Element) !void {
        if (elem != .row and elem != .enum_row and elem != .record_row and elem != .packed_record and elem != .vector and elem != .named_address and elem != .optional_address and elem != .optional_tagged and elem != .wide_optional) return sig.setElement(index, elem);
        const shape: NestedArray = .{ .len = 0, .elem = elem };
        sig.nested_arrays.set(index);
        sig.aggregate_info[index] = .{ .nested_array = try shape.intern(p.local_records) };
    }

    pub fn setElement(sig: *Signature, index: usize, elem: Element) void {
        if (elem == .type_value) return sig.type_slices.set(index);
        if (sig.c_abi and sig.passing[index] == .value and elem == .scalar and elem.scalar == .float) sig.floats.setScalar(index);
        // An array alias has the same signature as [N]T, by value or by pointer.
        if (elem == .row) {
            assert(elem.row.rows == null);
            if (sig.passing[index] == .value) return sig.arrayParameter(index, elem.row.leaf, .value);
            assert(sig.passing[index].isSingle());
            return sig.arrayParameter(index, elem.row.leaf, if (sig.passing[index].writableSingle()) .writable else .read_only);
        }
        if (elem == .incomplete) {
            sig.incomplete.set(index);
            sig.aggregate_info[index] = .{ .incomplete = elem.incomplete };
            return;
        }
        if (elem == .enumeration) {
            sig.enum_slices.set(index);
            sig.aggregate_info[index] = .{ .enumeration = elem.enumeration };
            return;
        }
        if (elem == .union_storage) {
            sig.union_slices.set(index);
            sig.aggregate_info[index] = .{ .union_storage = elem.union_storage };
            return;
        }
        if (elem == .error_record) {
            sig.error_record_slices.set(index);
            sig.aggregate_info[index] = .{ .error_record = elem.error_record };
            return;
        }
        if (elem == .optional_record) {
            sig.optional_record_children.set(index);
            sig.aggregate_info[index] = .{ .record = elem.optional_record };
            return;
        }
        if (elem == .address) {
            sig.address_params.set(index);
            if (elem.address.child) |scalar| sig.scalars[index] = scalar else sig.incomplete.set(index);
            // The outer passing mode describes the table, not its entries.
            const a = elem.address;
            sig.aggregate_info[index] = .{ .address = .{
                .passing = @backingInt(a.passing),
                .flags = .{ .optional = a.optional, .sequence = a.sequence, .has_sentinel = a.sentinel != null },
                .layers = a.layers,
                .len = a.len,
                .leaf = if (a.sentinel) |n| .{ .sentinel = n } else .{ .identity = a.identity },
            } };
            return;
        }
        sig.aggregate_info[index] = .{ .record = if (elem == .record) elem.record else null };
        if (elem == .scalar) sig.scalars[index] = elem.scalar;
        if (elem == .slice) sig.nestedSlice(index, elem.slice);
    }

    pub fn indirectInteger(sig: *Signature, index: usize, int: Int) Scalar {
        sig.indirect_ints.set(index);
        return .{ .integer = int };
    }

    pub fn indirectType(sig: *const Signature, index: usize) ?TypeValue {
        if (sig.indirect_ints.isSet(index)) return .{ .layout_int = sig.scalars[index].integer };
        const source = sig.indirect_vectors[index] orelse return null;
        if (sig.instance[source] == .inferred_vector) return .{ .vector = sig.instance[source].inferred_vector };
        return sig.instance[source].type_arg;
    }

    pub const UndefinedInput = union(enum) { word: Scalar, pair, snapshot: usize };

    pub fn undefinedInput(sig: *const Signature, index: usize, ty: TypeValue) !UndefinedInput {
        if (sig.indirectType(index) != null) {
            if (ty == .vector) {
                if (ty.vector.len > Vector.max_lanes) return error.UnsupportedSignature;
                return .{ .snapshot = ty.vector.len * ty.vector.lane.child().indirectStride() };
            }
            return .{ .snapshot = ty.indirectStride() };
        }
        if (sig.vector_lens[index] != 0) return .{ .snapshot = sig.vector_lens[index] * sig.scalars[index].layout().size };
        if (ty.wordPair() != null or ty.extendedFloat()) return .pair;
        const scalar = try ty.scalar();
        if (scalar != .integer and scalar != .float and scalar != .boolean) return error.UnsupportedSignature;
        return .{ .word = scalar };
    }

    pub fn callbackScalarParameter(sig: *const Signature, index: usize) !Scalar {
        if (sig.named_params.isSet(index) or sig.void_params.isSet(index) or sig.callbacks.isSet(index)) return error.UnsupportedSignature;
        if (sig.parameter(index).elem != .scalar) return error.UnsupportedSignature;
        return sig.scalarParameter(index);
    }

    fn valueRecord(sig: *const Signature, i: usize) ?*const Record {
        if (!sig.runtime(i) or sig.named_params.isSet(i) or sig.callbacks.isSet(i) or sig.error_params.isSet(i)) return null;
        const param = sig.parameter(i);
        return if (param.passing == .value and param.elem == .record) param.elem.record else null;
    }

    fn scalarParameter(sig: *const Signature, index: usize) !Scalar {
        if (sig.extended[index] != .none) return error.UnsupportedSignature;
        if (sig.passing[index] != .value or sig.callbacks.isSet(index) or sig.error_params.isSet(index) or sig.vector_lens[index] != 0 or sig.indirectType(index) != null) return error.UnsupportedSignature;
        if (sig.named_params.isSet(index) or sig.void_params.isSet(index) or sig.aggregate_info[index].record != null) return error.UnsupportedSignature;
        return sig.scalars[index];
    }

    pub fn extendedParameter(sig: *Signature, index: usize, ref: Inst.Ref) Scalar {
        sig.extended[index] = ref;
        return .{ .integer = ExtendedFloat.carrier(ref) };
    }

    pub fn parameter(sig: *const Signature, index: usize) Parameter {
        assert(sig.runtime(index) or sig.instance[index] == .value_arg);
        assert(!sig.callbacks.isSet(index));
        assert(!sig.named_params.isSet(index));
        if (sig.extended[index] != .none and (sig.passing[index].isSlice() or sig.passing[index].isSingle())) return .{ .elem = .{ .extended = sig.extended[index] }, .passing = sig.passing[index], .alignment = sig.alignments[index], .array_len = 0, .tagged_optional = false };
        if (sig.type_slices.isSet(index)) return .{ .elem = .type_value, .passing = sig.passing[index], .array_len = 0, .tagged_optional = false };
        if (sig.enum_slices.isSet(index) and !sig.nested_slices.isSet(index)) return .{ .elem = .{ .enumeration = sig.aggregate_info[index].enumeration }, .passing = sig.passing[index], .array_len = 0, .tagged_optional = false };
        if (sig.union_slices.isSet(index)) return .{ .elem = .{ .union_storage = sig.aggregate_info[index].union_storage }, .passing = sig.passing[index], .array_len = 0, .tagged_optional = false };
        if (sig.error_record_slices.isSet(index)) return .{ .elem = .{ .error_record = sig.aggregate_info[index].error_record }, .passing = sig.passing[index], .array_len = 0, .tagged_optional = false };
        if (sig.optional_record_children.isSet(index)) return .{ .elem = .{ .optional_record = sig.aggregate_info[index].record.? }, .passing = sig.passing[index], .array_len = 0, .tagged_optional = false };
        if (sig.nested_slices.isSet(index)) return .{
            .elem = .{ .slice = .{
                .child = if (sig.slice_tables.isSet(index))
                    .{ .nested = sig.scalars[index].integer }
                else if (sig.packed_tables.isSet(index))
                    .{ .packed_record = sig.aggregate_info[index].packed_record }
                else if (sig.incomplete.isSet(index))
                    .{ .incomplete = sig.aggregate_info[index].incomplete.? }
                else if (sig.enum_slices.isSet(index))
                    .{ .enumeration = sig.aggregate_info[index].enumeration }
                else if (sig.union_tables.isSet(index))
                    .{ .union_storage = sig.aggregate_info[index].union_storage }
                else if (!sig.sentinel_slices.isSet(index) and sig.aggregate_info[index].record != null)
                    .{ .record = sig.aggregate_info[index].record.? }
                else
                    .{ .integer = sig.scalars[index].integer },
                .writable = sig.writable_children.isSet(index),
                .alignment = sig.child_alignments[index],
                .optional = sig.optional_descriptors.isSet(index),
                .sentinel = if (sig.sentinel_slices.isSet(index)) sig.aggregate_info[index].sentinel else null,
            } },
            .passing = sig.passing[index],
            .alignment = sig.alignments[index],
            .array_len = 0,
            .tagged_optional = false,
        };
        const info = sig.aggregate_info[index];
        if (sig.indirect_records.isSet(index)) return .{
            .elem = .{ .const_indirect = info.const_indirect },
            .passing = sig.passing[index],
            .array_len = 0,
            .tagged_optional = false,
        };
        if (sig.address_params.isSet(index)) return .{
            .elem = .{ .address = .{
                .child = if (sig.incomplete.isSet(index)) null else sig.scalars[index],
                .passing = @fromBackingInt(@intCast(info.address.passing)),
                .optional = info.address.flags.optional,
                .sequence = info.address.flags.sequence,
                .layers = info.address.layers,
                .len = info.address.len,
                .identity = if (info.address.flags.has_sentinel) null else info.address.leaf.identity,
                .sentinel = if (info.address.flags.has_sentinel) info.address.leaf.sentinel else null,
            } },
            .passing = sig.passing[index],
            .alignment = sig.alignments[index],
            .tagged_optional = false,
            .array_len = 0,
        };
        if (sig.sentinel_slices.isSet(index)) return .{
            .elem = .{ .scalar = sig.scalars[index] },
            .passing = sig.passing[index],
            .tagged_optional = false,
            .array_len = 0,
            .sentinel_bits = info.sentinel,
            .alignment = sig.alignments[index],
        };
        if (sig.nested_arrays.isSet(index)) return .{
            .elem = info.nested_array.elem,
            .passing = sig.passing[index],
            .alignment = sig.alignments[index],
            .tagged_optional = false,
            .array_len = info.nested_array.len,
            .sentinel_bits = info.nested_array.sentinel,
        };
        if (sig.passing[index].isArray()) return .{
            .elem = .{ .scalar = sig.scalars[index] },
            .passing = sig.passing[index],
            .tagged_optional = sig.passing[index] == .array_value and sig.optional_pointers.isSet(index),
            .array_len = info.array_len,
            .alignment = sig.alignments[index],
            .sentinel_bits = if (sig.instance.len != 0 and sig.instance[index] == .inferred_array) sig.instance[index].inferred_array.sentinel else null,
        };
        return .{
            .elem = if (sig.error_params.isSet(index)) .{ .scalar = sig.scalars[index] } else if (sig.incomplete.isSet(index)) .{ .incomplete = info.incomplete } else if (info.record) |r| .{ .record = r } else .{ .scalar = sig.scalars[index] },
            .passing = sig.passing[index],
            .volatile_slice = sig.volatile_slices.isSet(index),
            .tagged_optional = sig.nested_optional_pointers.isSet(index) or (sig.optional_pointers.isSet(index) and sig.passing[index].acceptsZero()),
            .alignment = sig.alignments[index],
            .array_len = 0,
        };
    }

    pub fn sharedCallbackErrors(sig: *const Signature) bool {
        return !sig.c_abi and (sig.result.fallible() or sig.result == .bare_error);
    }

    pub fn acceptsCallback(expected: *const Signature, actual: *const Signature) !bool {
        if (!expected.sameParameters(actual, .callback)) return false;
        // Zig permits representation-identical integers such as u64 and
        // usize here. Keep their identities distinct for dependency replay.
        var adjusted = actual.result;
        if (expected.result == .optional_single and adjusted == .optional_single and
            expected.result.optional_single.passing == .many and adjusted.optional_single.passing == .mutable_many)
            adjusted.optional_single.passing = .many;
        if (expected.result == .error_scalar and adjusted == .error_scalar) {
            const a = expected.result.error_scalar.payload;
            const b = adjusted.error_scalar.payload;
            if (a == .integer and b == .integer and a.integer.bits() == b.integer.bits() and a.integer.signedness() == b.integer.signedness())
                adjusted.error_scalar.payload = a;
        }
        if (expected.result.same(adjusted)) return true;
        const dest = expected.result.errors();
        const src = adjusted.errors() orelse return false;
        if (!adjusted.setCallbackErrors(dest)) return false;
        if (!expected.result.same(adjusted)) return false;
        const set = dest orelse return src.members.len == 0 or expected.sharedCallbackErrors();
        if (set.missing(src) != null) return false;
        if (expected.sharedCallbackErrors()) return true;
        for (src.members) |name| {
            if (try src.status(name) != try set.status(name)) return error.UnsupportedSignature;
        }
        return true;
    }

    pub fn eql(a: *const Signature, b: *const Signature) bool {
        return a.code_alignment == b.code_alignment and a.result.same(b.result) and a.sameParameters(b, .replay);
    }

    fn sameParameters(a: *const Signature, b: *const Signature, comptime mode: enum { replay, callback }) bool {
        if (a == b) return true;
        if (a.named_result != null or b.named_result != null or !a.named_params.eql(b.named_params)) return false;
        // Even a direct call observes whether it must supply a trace.
        if (a.naked != b.naked or a.c_abi != b.c_abi) return false;
        if (a.record_result != b.record_result or !a.record_slots.eql(b.record_slots)) return false;
        if (a.variadic != b.variadic or a.count != b.count or a.instance.len != b.instance.len) return false;
        if (!a.void_params.eql(b.void_params)) return false;
        if (!a.error_params.eql(b.error_params)) return false;
        if (!a.va_lists.eql(b.va_lists)) return false;
        if (!a.volatile_slices.eql(b.volatile_slices)) return false;
        if (!a.optional_pointers.eql(b.optional_pointers)) return false;
        if (!a.optional_pointer_slots.eql(b.optional_pointer_slots) or !a.writable_children.eql(b.writable_children)) return false;
        if (!a.nested_optional_pointers.eql(b.nested_optional_pointers)) return false;
        if (!a.optional_records.eql(b.optional_records)) return false;
        if (!a.callbacks.eql(b.callbacks)) return false;
        if (!a.discarded.eql(b.discarded)) return false;
        if (!std.mem.eql(u16, a.vector_lens, b.vector_lens)) return false;
        if (!std.mem.eql(Inst.Ref, a.extended, b.extended)) return false;
        if (!a.indirect_ints.eql(b.indirect_ints)) return false;
        if (!std.mem.eql(?u8, a.indirect_vectors, b.indirect_vectors)) return false;
        if (a.floats.result != b.floats.result or !a.floats.args.eql(b.floats.args)) return false;
        for (0..a.count) |index| {
            if (a.void_params.isSet(index)) continue;
            if (a.named_params.isSet(index)) {
                const identity = a.aggregate_info[index].named.identity orelse return false;
                if (identity != b.aggregate_info[index].named.identity) return false;
                continue;
            }
            if (a.error_params.isSet(index)) {
                if (a.passing[index] != b.passing[index]) return false;
                const x = a.aggregate_info[index].error_type;
                const y = b.aggregate_info[index].error_type;
                if ((x == null) != (y == null) or (x != null and !x.?.same(y.?.*))) return false;
                if (a.passing[index].isSingle() and x != null and x.?.* == .optional_error) {
                    if (x.?.optional_error) |set| if (!set.sameCodes(y.?.optional_error.?.members)) return false;
                }
                continue;
            }
            if (a.callbacks.isSet(index)) {
                if (!a.aggregate_info[index].callback.eql(b.aggregate_info[index].callback)) return false;
                continue;
            }
            if (!a.runtime(index) or !b.runtime(index)) {
                if (a.instance[index] == .spill) {
                    const x = a.instance[index].spill;
                    if (b.instance[index] != .spill or x.ty != b.instance[index].spill.ty or !x.number.eql(b.instance[index].spill.number)) return false;
                } else if (a.instance[index] == .tuple) {
                    const fields = a.instance[index].tuple;
                    if (b.instance[index] != .tuple or fields.len != b.instance[index].tuple.len) return false;
                    for (fields, b.instance[index].tuple) |x, y| if (!x.same(y)) return false;
                } else if (!a.instance[index].sameCapture(b.instance[index])) return false;
                continue;
            }
            const x = a.parameter(index);
            const y = b.parameter(index);
            if (mode == .callback and (x.elem == .record or x.elem == .incomplete)) {
                // A callback may read a writable argument, never the reverse.
                if (x.passing != y.passing and !(x.passing == .writable and y.passing == .read_only) and
                    !(x.passing == .mutable_slice and y.passing == .slice)) return false;
                if (x.elem == .record) {
                    if (y.elem != .record or !x.elem.record.sameType(y.elem.record)) return false;
                } else if (!std.meta.eql(x.elem, y.elem)) return false;
                continue;
            }
            if (x.passing != y.passing or x.alignment != y.alignment or x.array_len != y.array_len or x.sequenceType().sentinel() != y.sequenceType().sentinel() or !x.elem.same(y.elem)) return false;
        }
        return true;
    }
};

pub fn conventionLiteral(p: *const Program, value: Inst.Index) !Inst.Index {
    const arm = switch (p.tag(value)) {
        .block => try p.conventionBlock(value),
        .decl_val => blk: {
            const decl = p.decls.get(try p.declName(value.toRef())) orelse return error.UnsupportedSignature;
            if (decl.kind != .@"const" or decl.linkage != .normal) return error.UnsupportedSignature;
            try p.checkDecl(decl);
            const ty = try p.unalias(try p.result(decl.type_body orelse return error.UnsupportedCallConv), null);
            if (!p.stdPath(ty, &.{ "builtin", "CallingConvention" }) and !p.stdPath(ty, &.{ "lang", "CallingConvention" })) return error.UnsupportedCallConv;
            break :blk try p.selectedSwitch(decl.value_body orelse return error.UnsupportedCallConv, null);
        },
        else => return error.UnsupportedSignature,
    };
    if (arm.len != 2 or try p.result(arm) != arm[0].toRef() or p.tag(arm[0]) != .decl_literal) return error.UnsupportedCallConv;
    return arm[0];
}

fn conventionBlock(p: *const Program, block: Inst.Index) ![]const Inst.Index {
    const body = p.blockBody(block);
    if (body.len == 0) return error.UnsupportedCallConv;
    return if (p.tag(body[body.len - 1]) == .@"break") blk: {
        const sw = (try p.result(body)).toIndex() orelse return error.UnsupportedCallConv;
        if (body.len < 4 or sw != body[body.len - 2] or p.tag(sw) != .switch_block or p.tag(body[body.len - 3]) != .dbg_stmt) return error.UnsupportedCallConv;
        const cases = p.zir.getSwitchBlock(sw);
        const key = try p.constantField(body[0 .. body.len - 3], cases.main_operand);
        break :blk try switch_cases.selectInteger(p.zir, sw, cases, key);
    } else blk: {
        const cond = try p.conditional(block);
        const i = cond.condition.toIndex() orelse return error.UnsupportedCallConv;
        try p.checkSelector(body, i);
        const query = backend.query(&p.zir, i) orelse return error.UnsupportedCallConv;
        const cmp = query.bind(&p.zir, null) orelse return error.UnsupportedCallConv;
        if (!p.builtinNamespace(cmp.namespace)) return error.UnsupportedCallConv;
        break :blk if (try cmp.resolve(.builtin) orelse return error.UnsupportedCallConv) cond.yes else cond.no;
    };
}

fn constantField(p: *const Program, body: []const Inst.Index, ref: Inst.Ref) !i128 {
    if (body.len < 6 or p.tag(body[0]) != .extended or p.data(body[0]).extended.opcode != .struct_decl or p.tag(body[1]) != .alloc) return error.UnsupportedCallConv;
    const load = body[body.len - 1];
    const validation = body[body.len - 3];
    if (ref != load.toRef() or p.tag(load) != .field_ptr_load or p.tag(validation) != .validate_ptr_struct_init) return error.UnsupportedCallConv;
    const binding = try aggregate.Stores.constantBinding(&p.zir, validation, body[body.len - 2 ..]);
    const field = p.zir.extraData(Inst.Field, p.data(load).pl_node.payload_index).data;
    if (binding.ty != body[0].toRef() or field.lhs != binding.ref) return error.UnsupportedCallConv;
    var stores: aggregate.Stores = .empty;
    for (body[2 .. body.len - 3]) |step| switch (p.tag(step)) {
        .opt_eu_base_ptr_init, .struct_init_field_ptr, .decl_val, .int, .negate => {},
        .store_node => if (!try stores.collect(p.local_records.arena, &p.zir, step)) return error.UnsupportedCallConv,
        else => return error.UnsupportedCallConv,
    };
    const record = try p.recordType(body[0]) orelse return error.UnsupportedCallConv;
    var buf: [1]aggregate.InitField = undefined;
    const fields = try stores.record(&p.zir, validation, &buf);
    if (record.fields.len != 1 or fields.len != 1 or !std.mem.eql(u8, fields[0].name, p.zir.nullTerminatedString(field.field_name_start))) return error.UnsupportedCallConv;
    const ty = (try record.initField(fields, 0)).ty;
    const value = try p.integer(try p.unalias(fields[0].operand, null));
    if (ty != .scalar or ty.scalar != .integer or !ty.scalar.integer.fits(value)) return error.TypeMismatch;
    return value;
}

fn checkPrototype(p: *const Program, decl: Decl, i: Inst.Index) !struct { c: bool, variadic: bool, naked: bool } {
    const fancy = p.zir.extraData(Inst.FuncFancy, p.data(i).pl_node.payload_index);
    var c = true;
    var buf: [1]Ast.Node.Index = undefined;
    const proto = p.tree.fullFnProto(&buf, decl.src_node).?;
    if (proto.ast.callconv_expr.unwrap()) |cc| {
        if (p.tree.nodeTag(cc) != .enum_literal) {
            if (!fancy.data.bits.has_cc_body) return error.UnsupportedSignature;
            const body = p.zir.bodySlice(fancy.end + 1, p.zir.extra[fancy.end]);
            if (body.len != 3 or try p.result(body) != body[1].toRef()) return error.UnsupportedSignature;
            const literal = try p.conventionLiteral(body[1]);
            const field = p.zir.extraData(Inst.Field, p.data(literal).pl_node.payload_index).data;
            const name = p.zir.nullTerminatedString(field.field_name_start);
            c = std.mem.eql(u8, name, "c");
            if (!c and (decl.linkage != .normal or fancy.data.bits.is_var_args or !std.mem.eql(u8, name, "auto"))) return error.UnsupportedSignature;
        } else {
            const name = p.tree.tokenSlice(p.tree.nodeMainToken(cc));
            if (std.mem.eql(u8, name, "naked") and !fancy.data.bits.is_var_args and decl.linkage != .@"extern")
                return .{ .c = false, .variadic = false, .naked = true };
            if (!std.mem.eql(u8, name, "c")) return error.UnsupportedSignature;
        }
    } else if (decl.linkage == .normal) return error.UnsupportedSignature;
    return .{ .c = c, .variadic = fancy.data.bits.is_var_args, .naked = false };
}

// AstGen puts an extern prototype in a type block rather than a value body.
pub fn externPrototype(p: *const Program, decl: Decl) !Inst.Index {
    const block = (try p.result(decl.type_body.?)).toIndex().?;
    return (try p.result(p.blockBody(block))).toIndex().?;
}

pub fn inlineBody(p: *const Program, decl: Decl) ?Zir.FnInfo {
    if (decl.linkage != .normal or p.tree.nodeTag(decl.src_node) != .fn_decl) return null;
    const func = (p.result(decl.value_body.?) catch return null).toIndex() orelse return null;
    return if (generic.isInline(p.zir, func)) p.zir.getFnInfo(func) else null;
}

pub const Function = struct { signature: Signature, params: []const Inst.Index, body: []const Inst.Index };

fn optionalComptimeInt(p: *const Program, ref: Inst.Ref) bool {
    const i = ref.toIndex() orelse return false;
    return p.tag(i) == .optional_type and p.data(i).un_node.operand == .comptime_int_type;
}

fn namedTableElement(p: *const Program, body: []const Inst.Index, ptr: pointer.Type, resolver: anytype) !?Element {
    if (@TypeOf(resolver) == @TypeOf(null) or (ptr.passing != .slice and ptr.passing != .mutable_slice) or body.len < 4) return null;
    const elem_inst = body[body.len - 3];
    if (ptr.elem != elem_inst.toRef()) return null;
    const optional = p.tag(elem_inst) == .optional_type;
    const pos = body.len - 3 - @intFromBool(optional);
    if (pos == 0 or (optional and p.data(elem_inst).un_node.operand != body[pos].toRef())) return null;
    const inner = try pointer.decode(&p.zir, body[pos].toRef()) orelse return null;
    if (inner.passing != .read_only and inner.passing != .writable) return null;
    const child = body[pos - 1];
    if (inner.elem != child.toRef() or (p.tag(child) != .decl_val and p.tag(child) != .field_ptr_load)) return null;
    _ = try names.setPrefix(&p.zir, body, inner.elem);
    return namedPointerElement(inner, optional, resolver);
}

fn namedPointerElement(inner: pointer.Type, optional: bool, resolver: anytype) !?Element {
    const elem = try resolver.nestedSelfPointer(inner.elem) orelse try resolver.pointerIdentity(inner.elem);
    if (elem != .incomplete or elem.incomplete == null) return null;
    if (optional) return .{ .optional_address = .{ .identity = elem.incomplete.?, .passing = inner.passing, .slot = false } };
    return .{ .named_address = .{ .identity = elem.incomplete.?, .writable = inner.passing == .writable } };
}

fn namedSlicePointer(p: *const Program, ptr: pointer.Type, resolver: anytype) !?Element {
    if (@TypeOf(resolver) == @TypeOf(null) or ptr.passing != .slice) return null;
    const inner = try pointer.decode(&p.zir, ptr.elem) orelse return null;
    if (inner.passing != .read_only and inner.passing != .writable) return null;
    const leaf = try p.typeOperand(inner.elem);
    if (!p.namedSignatureType(leaf.toIndex() orelse return null)) return null;
    return namedPointerElement(.{ .elem = leaf, .passing = inner.passing }, false, resolver);
}

fn tableElement(p: *const Program, ptr: pointer.Type) !?Element {
    if (!ptr.passing.isSlice() or ptr.passing.allowZero()) return null;
    if (ptr.elem.toIndex()) |i| if (p.tag(i) == .optional_type) {
        if (try p.optionalName(ptr.elem) != null) return null;
        const elem = try p.optionalElement(ptr.elem) orelse return null;
        return if (elem == .address or elem == .wide_optional or (elem == .scalar and elem.scalar == .optional)) elem else null;
    };
    if (ptr.passing.terminated()) return null;
    const child = try pointer.decode(&p.zir, ptr.elem) orelse return null;
    return switch (child.passing) {
        .writable, .read_only, .many, .mutable_many => .{ .address = try .decode(child) },
        else => null,
    };
}

pub fn optionalElement(p: *const Program, ref: Inst.Ref) !?Element {
    if (ref.toIndex()) |i| if (p.tag(i) == .optional_type) {
        if (try pointer.decode(&p.zir, p.data(i).un_node.operand)) |ptr| {
            if (ptr.passing.isSlice()) {
                var elem = try Element.sliceElement(p, ptr);
                elem.slice.optional = true;
                return elem;
            }
            const single = ptr.passing == .writable or ptr.passing == .read_only;
            if ((ptr.passing.isMany() and !ptr.passing.acceptsZero()) or (single and ptr.elem != .anyopaque_type)) {
                var address = try Element.Address.decode(ptr);
                address.optional = true;
                return .{ .address = address };
            }
            if (ptr.elem != .anyopaque_type or !single) return error.UnsupportedSignature;
            return .{ .scalar = .{ .optional_context = ptr.passing == .writable } };
        }
    };
    const payload = try p.optionalPayload(ref) orelse return null;
    const elem = try optionalStorageElement(payload);
    return elem;
}

pub fn optionalStorageElement(payload: Payload) !Element {
    if (payload == .integer and payload.integer.bits() > 64) return error.UnsupportedSignature;
    if (payload == .integer and payload.scalar().storage() == .qword) return .{ .wide_optional = payload };
    return optionalScalarElement(payload);
}

pub fn optionalScalarElement(payload: Payload) !Element {
    // The packed carrier needs room for both the payload and its tag.
    if (payload.scalar().storage() == .qword) return error.UnsupportedSignature;
    return .{ .scalar = .{ .optional = payload } };
}

pub fn optionalPayload(p: *const Program, ref: Inst.Ref) !?Payload {
    if (ref == .none) return null;
    const i = ref.toIndex() orelse return null;
    if (p.tag(i) != .optional_type) return null;
    const child = p.data(i).un_node.operand;
    if (child == .noreturn_type) return .never;
    if (child == .u0_type) return .{ .integer = zero_bit };
    if (child == .void_type) return .void_value;
    const payload = try Payload.fromScalar(try p.typeValue(child).scalar());
    return payload;
}

pub fn floatWidth(ref: Inst.Ref) ?ir.Width {
    return switch (ref) {
        .f16_type => .word,
        .f32_type => .dword,
        .f64_type => .qword,
        else => null,
    };
}

pub fn privateScalar(p: *const Program, ref: Inst.Ref) !?Scalar {
    if (floatWidth(ref)) |width| return .{ .float = width };
    if (ref == .u0_type) return .{ .integer = zero_bit };
    if (p.countType(ref)) |count| return .{ .integer = count };
    if (try p.optionalPayload(ref)) |payload| return .{ .optional = payload };
    return null;
}

pub fn function(p: *const Program, decl: Decl, instance: []const Argument) !Function {
    var site: generic.Site = .declaration;
    return p.resolveFunction(p.local_records.arena, decl, instance, null, null, null, &site);
}

pub fn externRecord(p: *const Program, name: []const u8) !*const Record {
    const record = p.records.get(name) orelse return error.UnsupportedSignature;
    if (p.zir.getStructDecl(record.inst).layout != .@"extern") return error.UnsupportedSignature;
    for (record.fields) |field| if (field.ty != .scalar or field.ty.scalar != .integer) return error.UnsupportedSignature;
    return record;
}

// Follow translate-c's bare typedef aliases up to a primitive or a named tag.
fn externType(p: *const Program, operand: Inst.Ref, passing: pointer.Passing) !Element {
    var ref = operand;
    var remaining = p.decls.count();
    while (ref.toIndex()) |i| {
        if (p.tag(i) != .decl_val) break;
        if (remaining == 0) return error.UnsupportedSignature;
        remaining -= 1;
        const name = try p.declName(ref);
        const decl = p.decls.get(name) orelse return error.UnsupportedSignature;
        try p.checkDecl(decl);
        if (decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null) return error.UnsupportedSignature;
        if (p.records.contains(name)) {
            if (passing != .value and passing != .read_only and passing != .writable and !passing.isC()) return error.UnsupportedSignature;
            return .{ .record = try p.externRecord(name) };
        }
        const body = decl.value_body orelse return error.UnsupportedSignature;
        ref = try p.result(body);
        if (body.len != 1 and !(body.len == 2 and ref == body[0].toRef())) return error.UnsupportedSignature;
    }
    if (passing == .value) {
        if (floatWidth(ref)) |width| return .{ .scalar = .{ .float = width } };
        return .{ .scalar = try Scalar.fromRef(ref) };
    }
    return .{ .scalar = .{ .integer = try intType(ref) } };
}

pub const Context = struct { arena: Allocator, factory: *Factory };

// The caller owns the parameter columns. Resolving the body needs them only
// during lowering, while a call dependency keeps them through replay.
pub fn resolveFunction(p: *const Program, columns: Allocator, decl: Decl, instance: []const Argument, expansion: ?Zir.FnInfo, resolver: anytype, context: ?Context, site: *generic.Site) !Function {
    const external = decl.linkage == .@"extern";
    var noalias_bits: u32 = 0;
    var variadic = false;
    var naked = false;
    var c_convention = decl.linkage != .normal;
    const info = if (external) blk: {
        const func = try p.externPrototype(decl);
        variadic = (try p.checkPrototype(decl, func)).variadic;
        const info = p.zir.getFnInfo(func);
        noalias_bits = generic.noaliasBits(p.zir, func, info);
        break :blk info;
    } else blk: {
        if (p.tree.nodeTag(decl.src_node) != .fn_decl) return error.ExpectedFunction;
        const func = (try p.result(decl.value_body.?)).toIndex() orelse return error.ExpectedFunction;
        if (expansion == null and !generic.isRegular(p.zir, func)) {
            if (p.tag(func) != .func_fancy or instance.len != 0) return error.UnsupportedSignature;
            const proto = try p.checkPrototype(decl, func);
            variadic = proto.variadic;
            c_convention = proto.c;
            naked = proto.naked;
        }
        const info = expansion orelse p.zir.getFnInfo(func);
        if (instance.len == 0) noalias_bits = generic.noaliasBits(p.zir, func, info);
        break :blk info;
    };
    if (info.total_params_len > max_parameters) return error.UnsupportedSignature;
    if (c_convention and @TypeOf(resolver) != @TypeOf(null)) try resolver.checkCSignature(decl, info);
    const params = info.param_body[0..info.total_params_len];
    if (instance.len != 0) {
        const scratch = if (@TypeOf(resolver) == @TypeOf(null)) p.local_records.arena else resolver.sema.arena;
        const spec = try p.genericSignature(decl, scratch, resolver, context, site) orelse return error.UnsupportedSignature;
        if (params.len != instance.len) return error.UnsupportedSignature;
        var sig: Signature = try .init(columns, params.len, undefined, instance);
        sig.code_alignment = try p.declAlignment(decl);
        var layout: CallLayout = .empty;
        for (spec.params, instance, 0..) |param, arg, index| {
            errdefer site.* = .{ .parameter = index };
            try sig.specialize(p, decl, param, index, resolver);
            _ = try sig.place(&layout, index);
            // A changed parameter type requires coercing the original expression again.
            if (arg == .value_arg and !std.meta.eql(arg.value_arg.ty, sig.scalars[index])) return error.UnsupportedSignature;
        }
        errdefer site.* = .result;
        try sig.specializeResult(p, decl, spec, resolver, context);
        if (sig.result.indirectLayout() != null) _ = try layout.hiddenReturn();
        return .{ .body = info.body, .params = params, .signature = sig };
    }
    if (naked and info.total_params_len != 0) return error.UnsupportedSignature;
    var function_info = p.parameters(columns, decl, info, noalias_bits, variadic, c_convention, resolver, context, site) catch |err| {
        if (@TypeOf(resolver) != @TypeOf(null) and err == error.UnsupportedSignature) try resolver.checkInvalidSlot(decl, info, site.*);
        return err;
    };
    if (naked) {
        switch (function_info.signature.result) {
            .never, .plain_void => {},
            .scalar => |ty| if (ty != .integer or !sysv.integerSlot(ty.integer.bits())) return error.UnsupportedSignature,
            else => return error.UnsupportedSignature,
        }
        function_info.signature.naked = true;
    }
    // The fixed prefix and result of a variadic function use the ordinary C ABI.
    // Default promotions apply only to arguments supplied after that prefix.
    if (c_convention and (decl.linkage == .normal or variadic)) try function_info.signature.checkCScalars();
    return function_info;
}

/// Only already-promoted integers occupying one GP slot.
pub fn varArgInt(ty: Int) !Int {
    if (ty.bits() != 32 and ty.bits() != 64) return error.UnsupportedSignature;
    return ty;
}

pub const Main = struct { param: Inst.Index, ty: Inst.Ref, result: Result, body: []const Inst.Index };

// The startup caller can supply a value that ordinary calls cannot yet pass.
pub fn mainParameter(p: *const Program, decl: Decl) !?Main {
    if (p.tree.nodeTag(decl.src_node) != .fn_decl) return error.ExpectedFunction;
    const func = (try p.result(decl.value_body.?)).toIndex() orelse return error.ExpectedFunction;
    if (!generic.isRegular(p.zir, func)) return error.UnsupportedEntry;
    const info = p.zir.getFnInfo(func);
    if (info.total_params_len == 0) return null;
    if (info.total_params_len != 1 or p.tag(func) == .func_fancy) return error.UnsupportedEntry;
    const param = info.param_body[0];
    if (p.tag(param) != .param) return error.UnsupportedEntry;
    const ty = p.zir.extraData(Inst.Param, p.data(param).pl_tok.payload_index);
    const body = p.zir.bodySlice(ty.end, ty.data.type.body_len);
    return .{ .param = param, .ty = try p.result(body), .result = try p.functionResult(decl, info, null, null, false), .body = info.body };
}

fn taggedResult(p: *const Program, ref: Inst.Ref, resolver: anytype) !?*const Record.Tagged {
    var i = ref.toIndex() orelse return null;
    if (@TypeOf(resolver) != @TypeOf(null)) if (resolver.enclosing) |e| if (e.factory) |f| {
        if (p.data(f.owner).extended.opcode == .union_decl and try f.isSelf(p, ref)) {
            const tagged = try resolver.factoryTagged(e.prefix, f);
            return tagged;
        }
    };
    if (@TypeOf(resolver) != @TypeOf(null) and names.isThis(&p.zir, ref)) if (resolver.enclosing) |e| {
        if (p.data(e.owner).extended.opcode == .union_decl and e.factory == null) {
            const tagged = try resolver.declaredTagged(resolver.file, "", e.owner);
            return tagged;
        }
    };
    if (p.tag(i) == .extended and p.data(i).extended.opcode == .union_decl) {
        const tagged = try p.taggedField("", i);
        return tagged;
    }
    if (p.tag(i) == .decl_val) {
        const name = try p.declName(ref);
        if (@TypeOf(resolver) != @TypeOf(null)) if (resolver.enclosing) |e| {
            if (e.nestedUnionSelf(p, name)) {
                const tagged = try resolver.declaredTagged(resolver.file, name, e.owner);
                return tagged;
            }
            if (try names.findMember(&p.zir, e.container().scope, p.zir.typeDecls(e.owner), name)) |member| {
                const child = namespace.container(&p.zir, p.zir.getDeclaration(member)) orelse return null;
                if (p.data(child).extended.opcode != .union_decl) return null;
                if (e.factory) |outer| if (namespace.captures(&p.zir, child).len != 0) {
                    const specialized = try resolver.specializedTagged(name, child, outer);
                    return specialized;
                };
                const tagged = try resolver.declaredTagged(resolver.file, name, child);
                return tagged;
            }
        };
        const index = p.decls.getIndex(name) orelse return null;
        const decl = p.decls.values()[index];
        const body = decl.value_body orelse return null;
        i = (try p.result(body)).toIndex() orelse return null;
        if (@TypeOf(resolver) != @TypeOf(null) and p.tag(i) == .extended and p.data(i).extended.opcode == .reify_union and
            aggregate.reifiedDeclaration(&p.zir, body)) return resolver.taggedResult(ref);
        if (body.len == 2 and body[0] == i and p.tag(i) == .extended and p.data(i).extended.opcode == .union_decl) {
            _ = try p.fieldBody(decl);
            // The producer embeds tag ordinals even when the layout stays the same.
            if (@TypeOf(resolver) != @TypeOf(null)) try resolver.observeHelper(index);
            const tagged = if (@TypeOf(resolver) == @TypeOf(null)) try p.taggedField(name, i) else try resolver.declaredTagged(resolver.file, name, i);
            return tagged;
        }
    }
    if (@TypeOf(resolver) == @TypeOf(null) or (p.tag(i) != .decl_val and p.tag(i) != .field_ptr_load and p.tag(i) != .block)) return null;
    return resolver.taggedResult(ref);
}

fn computedRecord(decl: Decl, call: generic.Call, instance: []const Argument, resolver: anytype) !*const Record {
    const payload = try resolver.computedResult(decl, call, instance);
    return if (payload == .record) payload.record else error.UnsupportedSignature;
}

fn factoryRecordExpr(p: *const Program, decl: Decl, expr: []const Inst.Index, ref: Inst.Ref, resolver: anytype) !?*const Record {
    const payload = try p.factoryResultExpr(decl, expr, ref, resolver) orelse return null;
    return if (payload == .record) payload.record else error.UnsupportedSignature;
}

fn factoryResultExpr(p: *const Program, decl: Decl, expr: []const Inst.Index, ref: Inst.Ref, resolver: anytype) !?Result {
    if (expr.len < 3) return null;
    const last = expr[expr.len - 1];
    if (last.toRef() != ref or (p.tag(last) != .call and p.tag(last) != .field_call)) return null;
    const call = try generic.factoryCall(p.zir, expr, ref);
    const payload: Result = try resolver.computedResult(decl, call, &.{});
    return payload;
}

fn sliceParameterRecord(p: *const Program, ref: Inst.Ref, resolver: anytype, context: ?Context) !?*const Record {
    // A slice borrows its elements. Their fields need not be returnable.
    if (@TypeOf(resolver) != @TypeOf(null) and context == null) if (ref.toIndex()) |i| {
        if (p.tag(i) == .decl_val) if (try resolver.siblingType(ref, .parameter)) |sibling|
            return if (sibling == .record) sibling.record else null;
    };
    return p.resultRecord(ref, resolver, context);
}

// The slice behind *[]T or *?[]T when T is a record or a union.
fn sliceDescriptor(p: *const Program, ptr: pointer.Type, resolver: anytype, context: ?Context) !?Element.Slice {
    if (ptr.passing != .slice and ptr.passing != .mutable_slice) return null;
    const child: @FieldType(Element.Slice, "child") = if (try p.resultRecord(ptr.elem, resolver, context)) |record|
        .{ .record = record }
    else if (@TypeOf(resolver) != @TypeOf(null) and context == null) blk: {
        const elem = try resolver.descriptorUnion(ptr.elem) orelse return null;
        break :blk .{ .union_storage = elem.union_storage };
    } else return null;
    return .{ .child = child, .writable = ptr.passing == .mutable_slice, .optional = false };
}

fn resultRecord(p: *const Program, ref: Inst.Ref, resolver: anytype, context: ?Context) !?*const Record {
    const i = ref.toIndex() orelse return null;
    switch (p.tag(i)) {
        .extended => {
            if (p.data(i).extended.opcode == .struct_decl) return p.recordType(i);
            if (p.data(i).extended.opcode != .this) return null;
            if (context) |c| return c.factory.selfType(c.arena, p, ref, resolver);
            if (@TypeOf(resolver) != @TypeOf(null)) return resolver.selfType(ref, false);
            return null;
        },
        .decl_val => {
            if (context) |c| {
                if (try c.factory.selfType(c.arena, p, ref, resolver)) |r| return r;
                if (try c.factory.memberRecord(c.arena, p, try p.declName(ref), resolver)) |r| return r;
            }
            if (@TypeOf(resolver) != @TypeOf(null)) {
                if (try resolver.siblingResult(ref)) |ty| return if (ty == .record) ty.record else null;
                if (context == null) if (try resolver.selfType(ref, false)) |r| return r;
            }
            if (try p.recordType(i)) |r| return r;
            if (try p.tupleParameter(ref, resolver)) |tuple| return tuple;
            if (@TypeOf(resolver) != @TypeOf(null)) if (try resolver.factoryResult(ref)) |r| return r;
        },
        .field_ptr_load => if (generic.typeInfoMember(p.zir, i, "enum", "tag_type") != null) return null,
        .import => {},
        else => return null,
    }
    if (@TypeOf(resolver) == @TypeOf(null)) return null;
    return resolver.fileRecord(ref, .value);
}

// Resolve sibling integers with the method's captures before resultRecord
// falls back to looking for the element name at file scope.
fn factorySliceInteger(p: *const Program, ref: Inst.Ref, resolver: anytype) !?Element {
    if (@TypeOf(resolver) == @TypeOf(null) or p.tag(ref.toIndex().?) != .decl_val) return null;
    const scope = resolver.enclosing orelse return null;
    const f = scope.factory orelse return null;
    const int = try resolver.memberInteger(f, ref) orelse return null;
    if (int.bits() > 64) return error.UnsupportedSignature;
    return .{ .scalar = .{ .integer = int } };
}

fn namedMany(p: *const Program, passing: pointer.Passing, child: Inst.Ref) bool {
    return (passing == .many or passing == .mutable_many) and p.namedSignatureType(child.toIndex() orelse return false);
}

pub fn recordAddressElement(p: *const Program, ref: Inst.Ref, resolver: anytype, context: ?Context) !?Element {
    const ptr = try pointer.decode(&p.zir, ref) orelse return null;
    if (ptr.passing != .writable) return null;
    const child = try p.typeOperand(ptr.elem);
    const i = child.toIndex() orelse return null;
    if (@TypeOf(resolver) != @TypeOf(null)) if (generic.captureSlot(p.zir, i)) |slot|
        return .{ .record_address = try resolver.capturedRecord(slot) orelse return null };
    if (p.tag(i) != .decl_val) return null;
    return .{ .record_address = try p.resultRecord(child, resolver, context) orelse return null };
}

fn namedSignatureType(p: *const Program, i: Inst.Index) bool {
    return switch (p.tag(i)) {
        .decl_val, .field_ptr_load, .import => true,
        .extended => p.data(i).extended.opcode == .this,
        else => false,
    };
}

fn arrayScalarRef(p: *const Program, ref: Inst.Ref, resolver: anytype) !Inst.Ref {
    if (@TypeOf(resolver) == @TypeOf(null) or !p.namedSignatureType(ref.toIndex() orelse return ref)) return ref;
    const elem = try resolver.signatureType(ref);
    if (elem != .integer) return error.UnsupportedSignature;
    return intRef(elem.integer);
}

fn namedErrorResult(p: *const Program, ref: Inst.Ref, set: ?ErrorSet, resolver: anytype, context: ?Context) !?Result {
    if (context) |c| if (c.factory.nominal == null) if (ref.toIndex()) |i| if (generic.captureSlot(p.zir, i)) |slot| {
        if (try c.factory.siblingRecord(c.arena, p, slot, resolver)) |record|
            return .{ .error_record = .{ .payload = record, .errors = set } };
        const arg = try c.factory.capture(p, slot);
        if (try Factory.resultRecord(arg, resolver)) |record|
            return .{ .error_record = .{ .payload = record, .errors = set } };
        if (@TypeOf(resolver) != @TypeOf(null) and arg == .inline_union)
            return .{ .error_tagged = .{ .payload = try capturedTaggedResult(arg.inline_union, resolver), .errors = set } };
        if (@TypeOf(resolver) != @TypeOf(null) and arg == .frozen_union)
            return .{ .error_tagged = .{ .payload = try resolver.reifiedUnionResult(arg.frozen_union), .errors = set } };
        if (arg == .type_arg and (arg.type_arg == .ref or arg.type_arg == .small)) {
            if (arg.type_arg.is(.void_type)) return .{ .error_void = set };
            const scalar_result = try Result.errorScalar(try arg.type_arg.scalar(), set);
            return scalar_result;
        }
    };
    if (context) |c| if (c.factory.capturedErrorRecord(p, ref)) |inner|
        return .{ .error_record = .{ .payload = inner.payload, .errors = set, .wrapper = .{ .nested = inner } } };
    if (try p.taggedResult(ref, resolver)) |tagged| return .{ .error_tagged = .{ .payload = tagged, .errors = set } };
    const payload = try p.namedResult(ref, .fallible, resolver, context) orelse return null;
    return switch (payload) {
        .tagged => |tagged| .{ .error_tagged = .{ .payload = tagged, .errors = set } },
        .array => |array| .{ .error_array = .{ .payload = array, .errors = set, .wrapper = .plain } },
        .record => |record| .{ .error_record = .{ .payload = record, .errors = set } },
        .error_scalar => |v| .{ .error_scalar = .{ .payload = v.payload, .packed_decl = v.packed_decl, .errors = set } },
        .error_vector => |v| .{ .error_vector = .{ .payload = v.payload, .errors = set } },
        .scalar => |scalar| try Result.errorScalar(scalar, set),
        .wide => |int| .{ .error_wide = .{ .payload = .{ .integer = int }, .errors = set } },
        .extended => |ty| .{ .error_wide = .{ .payload = .{ .extended = ty }, .errors = set } },
        else => error.UnsupportedSignature,
    };
}

fn optionalFactoryPointer(p: *const Program, decl: Decl, body: []const Inst.Index, child: Inst.Ref, resolver: anytype) !?Result {
    if (body.len < 6 or child != body[body.len - 3].toRef()) return null;
    const ptr = try p.factoryPointerResult(decl, body[0 .. body.len - 2], resolver) orelse return null;
    if (ptr.single.child != .record) return error.UnsupportedSignature;
    return .{ .optional_single = .recordPointer(ptr.single.child.record, ptr.single.writable) };
}

fn factoryPointerResult(p: *const Program, decl: Decl, expr: []const Inst.Index, resolver: anytype) !?Result {
    var prefix = expr;
    var levels: [2]pointer.Passing = undefined;
    var count: usize = 0;
    while (prefix.len > 1 and count < levels.len and p.tag(prefix[prefix.len - 1]) == .ptr_type) {
        const ptr = try pointer.decode(&p.zir, prefix[prefix.len - 1].toRef()) orelse return null;
        prefix = prefix[0 .. prefix.len - 1];
        if (ptr.elem != prefix[prefix.len - 1].toRef() or (ptr.passing != .writable and ptr.passing != .read_only)) return null;
        levels[count] = ptr.passing;
        count += 1;
    }
    if (count == 0) return null;
    const record = try p.factoryRecordExpr(decl, prefix, prefix[prefix.len - 1].toRef(), resolver) orelse return null;
    if (count == 1) return .{ .single = .init(.{ .record = record }, levels[0]) };
    var slot = Result.Single.init(.{ .record_address = record }, levels[0]);
    slot.inner_const = levels[1] == .read_only;
    return .{ .single = slot };
}

fn capturedOptionalResult(arg: Argument, resolver: anytype) !?Result {
    if (arg == .type_arg and arg.type_arg == .array) {
        const a = arg.type_arg.array;
        return .{ .array = .{ .elem = a.ty.element(), .len = a.ty.len, .sentinel = a.sentinel, .optional = true } };
    }
    if (arg == .type_arg and arg.type_arg == .optional) {
        const optional_scalar = try Result.optionalScalar(try arg.type_arg.scalar());
        return optional_scalar;
    }
    if (arg == .type_arg and arg.type_arg == .single_pointer) {
        const ptr = arg.type_arg.single_pointer;
        if (ptr.allow_zero or ptr.is_volatile) return null;
        const child: Element = switch (ptr.child) {
            .scalar => |scalar| .{ .scalar = scalar },
            .declared => |d| if (@TypeOf(resolver) != @TypeOf(null)) try resolver.capturedPointee(d) else return null,
            else => return null,
        };
        return .{ .optional_single = .{ .child = child, .passing = .forSingle(ptr.writable, false), .alignment = ptr.alignment, .nested = ptr.optional } };
    }
    if (@TypeOf(resolver) == @TypeOf(null)) return null;
    if (arg == .inline_enum) {
        const optional_enum = try resolver.enumResult(arg.inline_enum, true);
        return optional_enum;
    }
    if (arg == .inline_struct) {
        // A struct with comptime-only fields has no layout to return.
        const record = Factory.resultRecord(arg, resolver) catch |err| if (err == error.UnsupportedSignature) return null else return err;
        return if (record) |r| .{ .optional_record = r } else null;
    }
    if (arg != .inline_union) return null;
    return .{ .optional_tagged = try capturedTaggedResult(arg.inline_union, resolver) };
}

pub fn capturedTaggedResult(u: @FieldType(Argument, "inline_union"), resolver: anytype) !*const Record.Tagged {
    return try resolver.capturedTagged(u.file, u.index) orelse
        (try resolver.unionElementType(u.file, u.index)).union_storage.tagged orelse return error.UnsupportedSignature;
}

fn namedResult(p: *const Program, ref: Inst.Ref, wrapper: @FieldType(generic.Signature, "wrapper"), resolver: anytype, context: ?Context) !?Result {
    const optional = wrapper == .optional;
    const i = ref.toIndex() orelse return null;
    if (wrapper == .fallible and @TypeOf(resolver) != @TypeOf(null)) if (context) |c| if (generic.captureSlot(p.zir, i)) |slot| {
        const arg = try c.factory.capture(p, slot);
        if (arg == .inline_union) return .{ .tagged = try capturedTaggedResult(arg.inline_union, resolver) };
        if (arg == .inline_enum) {
            const enum_result = try resolver.enumResult(arg.inline_enum, false);
            return enum_result;
        }
    };
    if (optional) if (context) |c| if (generic.captureSlot(p.zir, i)) |slot| {
        const arg = try c.factory.capture(p, slot);
        if (try Factory.resultRecord(arg, resolver)) |record| return .{ .optional_record = record };
        if (try capturedOptionalResult(arg, resolver)) |ty| return ty;
        if (c.factory.nominal == null and c.factory.pointee == null and arg == .type_arg and (arg.type_arg == .small or arg.type_arg == .ref))
            return .{ .scalar = .{ .optional = try Payload.fromScalar(try arg.type_arg.scalar()) } };
        if (arg == .type_arg and arg.type_arg == .pointer and arg.type_arg.pointer.size == .slice)
            return .{ .optional_slice = Result.fromSlice(arg.type_arg.pointer).slice };
    };
    if (wrapper == .plain) if (context) |c| if (generic.captureSlot(p.zir, i)) |slot| {
        if (try Factory.optionalRecordArgument(try c.factory.capture(p, slot), resolver)) |record| return .{ .optional_record = record };
    };
    if (@TypeOf(resolver) != @TypeOf(null) and generic.captureSlot(p.zir, i) != null) {
        const captured = try resolver.resolveResult(ref, wrapper);
        return captured;
    }
    if (!p.namedSignatureType(i) and namespace.structIndex(&p.zir, ref) == null) return null;
    if (@TypeOf(resolver) != @TypeOf(null) and context != null and p.tag(i) == .decl_val) {
        if (optional) if (try context.?.factory.pointerAlias(p, ref, resolver, .slice)) |alias| {
            if (alias == .slice and alias.slice.passing.isSlice()) return .{ .optional_slice = alias.slice };
        };
        if (wrapper == .plain) if (try p.taggedResult(ref, resolver)) |tagged| return .{ .tagged = tagged };
        if (try resolver.memberSignatureType(context.?.factory, ref, .result)) |ty| {
            if (ty == .vector_array) {
                const a = ty.vector_array;
                if (wrapper != .plain or a.inner != null) return error.UnsupportedSignature;
                return .{ .array = try .vectors(a.vector, a.len) };
            }
            if (ty == .array) {
                const a = ty.array.ty;
                if (wrapper != .plain or a.elem != .integer) return error.UnsupportedSignature;
                return .{ .array = .fixed(try .init(a.elem.integer, a.len)) };
            }
            if (wrapper == .plain and ty == .layout_int and ty.layout_int.bits() > 64) return .{ .wide = ty.layout_int };
            if (wrapper == .plain and ty == .single_pointer and !ty.single_pointer.writable and ty.single_pointer.child != .factory) {
                const address = try ty.single_pointer.address();
                if (address.identity != null) return .{ .single = .init(address.pointee(), address.passing) };
            }
            const int = try ty.integer();
            return .{ .scalar = if (optional) .{ .optional = .{ .integer = int } } else .{ .integer = int } };
        }
    }
    // Record and factory probes only understand target predicates. Let
    // resolveResult evaluate selectors that need declaration values.
    const record = p.resultRecord(ref, resolver, context) catch |err| switch (err) {
        error.UnsupportedExpression => if (@TypeOf(resolver) != @TypeOf(null)) null else return err,
        else => return err,
    };
    if (record) |r| return if (optional) .{ .optional_record = r } else .{ .record = r };
    if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
    const resolved = resolver.resolveResult(ref, wrapper) catch |err| {
        // A result slot can use the producer's variant layouts even when a
        // payload's type expression cannot be interpreted in the caller.
        if (err == error.UnsupportedUnionType and wrapper == .plain and p.tag(i) == .decl_val)
            if (try p.taggedResult(ref, resolver)) |tagged| return .{ .tagged = tagged };
        return err;
    };
    return resolved;
}

// An optional pointer needs the child's identity, not its layout. In
// particular a struct can point back to itself before its layout exists.
fn optionalChild(p: *const Program, ref: Inst.Ref, resolver: anytype) !Element {
    if (floatWidth(ref)) |width| return .{ .scalar = .{ .float = width } };
    if (p.countType(ref)) |int| return .{ .scalar = .{ .integer = int } };
    const i = ref.toIndex() orelse return p.pointerElement(ref);
    if (@TypeOf(resolver) != @TypeOf(null)) {
        if (generic.captureSlot(p.zir, i)) |slot| {
            if (try resolver.capturedUnionPointee(slot)) |elem| return elem;
            return .{ .record = try resolver.capturedRecord(slot) orelse return error.UnsupportedSignature };
        }
        if (p.tag(i) == .param_comptime) if (try resolver.boundPointee(ref)) |elem| return elem;
        if (p.tag(i) == .decl_val) {
            // Only the pointer crosses the frame, not a copy of the sibling record.
            if (try resolver.siblingType(ref, .parameter)) |ty| return switch (ty) {
                .record => .{ .record = ty.record },
                .union_type => resolver.pointerIdentity(ref),
                .packed_type => try resolver.nestedSelfPointer(ref) orelse error.UnsupportedSignature,
                else => error.UnsupportedSignature,
            };
            return resolver.pointerIdentity(ref);
        }
    }
    const ty = if (p.tag(i) == .decl_val)
        try p.result(try p.fieldBody(p.decls.get(try p.declName(ref)) orelse return error.UnsupportedSignature))
    else
        ref;
    const owner = namespace.containerIndex(&p.zir, ty) orelse {
        if (!p.namedSignatureType(i)) return error.UnsupportedSignature;
        if (@TypeOf(resolver) == @TypeOf(null)) return error.IncompleteResult;
        return resolver.pointerIdentity(ref);
    };
    switch (p.data(owner).extended.opcode) {
        .struct_decl, .opaque_decl => {},
        else => return error.UnsupportedSignature,
    }
    return .{ .incomplete = &p.zir.instructions.items(.data)[@backingInt(owner)] };
}

pub fn optionalPointer(p: *const Program, ref: Inst.Ref) !?Result {
    return p.decodeOptionalPointer(ref, null, null, &.{});
}

fn parameterAlignment(p: *const Program, decl: Decl, inst: Inst.Index, a: Inst.Ref, instance: []const Argument, resolver: anytype) !std.mem.Alignment {
    if (@TypeOf(resolver) != @TypeOf(null) and instance.len != 0 and a.toIndex() != null and p.tag(a.toIndex().?) == .field_call)
        return resolver.resultAlignment(decl, inst, instance);
    return p.signatureAlignment(a, resolver);
}

fn signatureAlignment(p: *const Program, operand: Inst.Ref, resolver: anytype) !std.mem.Alignment {
    const ref = try p.typeOperand(operand);
    if (ref.toIndex()) |i| switch (p.tag(i)) {
        .align_of => {
            const target = p.data(i).un_node.operand;
            if (@TypeOf(resolver) != @TypeOf(null)) if (target.toIndex()) |child| {
                if (p.tag(child) == .decl_val) return resolver.namedAlignment(target);
            };
            const elem = try p.element(target);
            return pointer.byteAlignment(elem.layout().alignment);
        },
        .decl_val, .field_ptr_load => if (@TypeOf(resolver) != @TypeOf(null)) return pointer.byteAlignment(try resolver.namedDimension(ref)) else return error.IncompleteResult,
        else => {},
    };
    return pointer.byteAlignment(try p.integer(ref));
}

pub fn decodeOptionalPointer(p: *const Program, ref: Inst.Ref, resolver: anytype, parameter: ?usize, outer: []const generic.Callback.Binding) !?Result {
    const i = ref.toIndex() orelse return null;
    if (p.tag(i) != .optional_type) return null;
    var child = p.data(i).un_node.operand;
    const nested = if (child.toIndex()) |idx| p.tag(idx) == .optional_type else false;
    if (nested) child = p.data(child.toIndex().?).un_node.operand;
    var alignment: ?std.mem.Alignment = null;
    const ptr: pointer.Type = blk: {
        if (child.toIndex()) |index| if (p.tag(index) == .ptr_type and p.data(index).ptr_type.flags.has_align) {
            const aligned = try pointer.aligned(&p.zir, p.data(index).ptr_type);
            alignment = try p.signatureAlignment(aligned.alignment, resolver);
            break :blk .{ .elem = aligned.child, .passing = aligned.passing() };
        };
        break :blk try pointer.decode(&p.zir, child) orelse return null;
    };
    // Only a niche-encoded inner optional fits in the address word.
    if (nested and (ptr.passing.isSlice() or ptr.passing.acceptsZero())) return error.UnsupportedSignature;
    if (ptr.passing.isSlice()) {
        // Only the private parameter ABI carries a separate presence word.
        if (ptr.passing.allowZero() and parameter == null) return error.UnsupportedSignature;
        const elem: Element = if (ptr.elem.toIndex() != null) blk: {
            if (try p.namedSlicePointer(ptr, resolver)) |named| break :blk named;
            if (try pointer.decode(&p.zir, ptr.elem)) |inner| break :blk try Element.sliceType(inner);
            if (p.tag(ptr.elem.toIndex().?) == .array_type) {
                const row = try p.arrayType(ptr.elem);
                const len = std.math.cast(u64, try p.integer(row.len)) orelse return error.UnsupportedSignature;
                break :blk .{ .row = .{ .leaf = try .init(try intType(row.elem_type), len), .rows = null } };
            }
            if (parameter == null) {
                const child_type = try p.typeOperand(ptr.elem);
                const index = child_type.toIndex() orelse return error.UnsupportedSignature;
                if (@TypeOf(resolver) != @TypeOf(null) and p.tag(index) == .optional_type) {
                    const inner = try pointer.decode(&p.zir, p.data(index).un_node.operand) orelse return error.UnsupportedSignature;
                    if (inner.elem.toIndex() == null) return error.UnsupportedSignature;
                    break :blk try resolver.optionalAddress(inner, false);
                }
                if (@TypeOf(resolver) == @TypeOf(null) or !p.namedSignatureType(index)) return error.UnsupportedSignature;
                if (ptr.passing != .slice and ptr.passing != .mutable_slice) return error.UnsupportedSignature;
                if (try p.resultRecord(child_type, resolver, null)) |record| break :blk .{ .record = record };
                if (ptr.passing == .mutable_slice) break :blk try resolver.mutableSliceElement(child_type);
                const ty = try resolver.signatureType(child_type);
                if (ty == .union_type) break :blk try resolver.unionElementType(ty.union_type.file, ty.union_type.owner);
                if (ty != .enum_type) return error.UnsupportedSignature;
                _ = try ty.enum_type.runtimeTag();
                break :blk .{ .enumeration = ty.enum_type };
            }
            const child_type = try p.typeOperand(ptr.elem);
            const item = try p.optionalChild(child_type, resolver);
            // Unlike a single pointer, a slice needs the declared stride.
            if (@TypeOf(resolver) != @TypeOf(null) and item == .incomplete) {
                if (try p.resultRecord(child_type, resolver, null)) |record| break :blk .{ .record = record };
                if (ptr.passing == .mutable_slice) break :blk try resolver.mutableSliceElement(child_type);
            }
            if (item != .record and !(item == .scalar and item.scalar == .integer)) return error.UnsupportedSignature;
            break :blk item;
        } else try p.element(ptr.elem);
        return .{ .optional_slice = .{ .elem = elem, .passing = ptr.passing, .alignment = alignment } };
    }
    if (ptr.passing.isVolatile()) return error.UnsupportedSignature;
    const pointee = try p.typeOperand(generic.Callback.Binding.substitute(outer, ptr.elem));
    if (@TypeOf(resolver) != @TypeOf(null) and parameter != null and !nested and alignment == null and ptr.passing.isSingle()) {
        if (pointee.toIndex()) |idx| if (p.tag(idx) == .optional_type) {
            if (try pointer.decode(&p.zir, p.data(idx).un_node.operand)) |inner| {
                if (inner.passing != .writable and inner.passing != .read_only) return error.UnsupportedSignature;
                const leaf = try p.optionalChild(try p.typeOperand(inner.elem), resolver);
                if (leaf != .incomplete or leaf.incomplete == null) return error.UnsupportedSignature;
                const slot: Element = .{ .optional_address = .{ .identity = leaf.incomplete.?, .passing = inner.passing, .slot = false } };
                return .{ .optional_single = .{ .child = slot, .passing = ptr.passing, .nested = false } };
            }
            if (try p.resultRecord(p.data(idx).un_node.operand, resolver, null)) |record|
                return .{ .optional_single = .{ .child = .{ .optional_record = record }, .passing = ptr.passing, .nested = false } };
        };
    }
    if (parameter == null and !nested and alignment == null and ptr.passing == .read_only) {
        if (try pointer.decode(&p.zir, pointee)) |inner| if (inner.passing == .read_only or inner.passing == .writable) {
            return .{ .optional_single = .{ .child = .{ .address = try .decode(inner) }, .passing = ptr.passing, .nested = false } };
        };
    }
    if (parameter == null and !nested and alignment == null and ptr.passing == .writable) {
        if (try pointer.decode(&p.zir, pointee)) |inner| if (inner.passing.isSlice())
            return .optionalDescriptor((try Element.sliceType(inner)).slice);
    }
    const elem: Element = if (p.namedMany(ptr.passing, pointee)) blk: {
        // Indexing the unwrapped pointer needs the record's stride, not just its identity.
        if (@TypeOf(resolver) == @TypeOf(null)) return error.IncompleteResult;
        if (try p.resultRecord(pointee, resolver, null)) |record| break :blk .{ .record = record };
        break :blk try resolver.manyElement(pointee);
    } else if (ptr.passing.isMany() or ptr.passing.allowZero()) blk: {
        if (@TypeOf(resolver) != @TypeOf(null) and !nested and (ptr.passing == .many or ptr.passing == .mutable_many)) {
            if (pointee.toIndex()) |opt| if (p.tag(opt) == .optional_type) {
                const inner = try pointer.decode(&p.zir, p.data(opt).un_node.operand) orelse return error.UnsupportedSignature;
                if (inner.elem.toIndex() == null) return error.UnsupportedSignature;
                break :blk try resolver.optionalAddress(inner, false);
            };
        }
        break :blk .{ .scalar = .{ .integer = try intType(ptr.elem) } };
    } else blk: {
        if (@TypeOf(resolver) != @TypeOf(null) and parameter != null and !nested and ptr.passing == .writable) {
            if (pointee.toIndex()) |opt| if (p.tag(opt) == .optional_type) {
                const payload = try p.typeOperand(p.data(opt).un_node.operand);
                if (try p.taggedResult(payload, resolver)) |tagged| {
                    if (tagged.has_slice or tagged.mayBorrowPointer()) return error.UnsupportedSignature;
                    break :blk try resolver.taggedElement(tagged);
                }
            };
        }
        if (@TypeOf(resolver) != @TypeOf(null) and parameter == 0) {
            if (try resolver.selfType(pointee, true)) |record| break :blk .{ .record = record };
        }
        break :blk try p.optionalChild(pointee, resolver);
    };
    if (nested and elem == .row) return error.UnsupportedSignature;
    return .{ .optional_single = .{ .child = elem, .passing = ptr.passing, .alignment = alignment, .nested = nested } };
}

pub fn optionalSlice(p: *const Program, ref: Inst.Ref) !?Result.Slice {
    const ty = try p.optionalPointer(ref) orelse return null;
    if (ty != .optional_slice) return error.UnsupportedSignature;
    return ty.optional_slice;
}

fn optionalError(p: *const Program, i: Inst.Index, resolver: anytype) !?Result {
    var child = p.data(i).un_node.operand;
    if (child == .anyerror_type) return .{ .optional_error = null };
    const idx = child.toIndex() orelse return null;
    if (@TypeOf(resolver) != @TypeOf(null)) if (generic.captureSlot(p.zir, idx)) |slot| {
        const scope = resolver.enclosing orelse return null;
        if (scope.factory != null) return null;
        const cap = namespace.captures(&p.zir, scope.owner)[slot].unwrap();
        if (cap != .instruction) return null;
        child = cap.instruction.toRef();
    };
    const set = p.errorSet(child, null) catch |err| switch (err) {
        error.UnsupportedSignature => return null,
        else => return err,
    };
    return .{ .optional_error = set };
}

fn checkTupleResultPrefix(p: *const Program, prefix: []const Inst.Index) !void {
    for (prefix) |step| switch (p.tag(step)) {
        .decl_val, .decl_ref, .field_ptr, .field_ptr_load, .error_set_decl, .merge_error_sets, .optional_type, .ptr_type => {},
        else => return error.UnsupportedSignature,
    };
}

fn optionalResult(p: *const Program, i: Inst.Index, resolver: anytype, context: ?Context) !Result {
    if (try p.optionalError(i, resolver)) |ty| return ty;
    if (try p.decodeOptionalPointer(i.toRef(), resolver, null, &.{})) |ty| return ty;
    const child = p.data(i).un_node.operand;
    if (p.typeValue(child).extendedFloat()) return .{ .optional_wide = .{ .extended = child } };
    if (p.typeValue(child).wordPair()) |int| return .{ .optional_wide = .{ .integer = int } };
    if (try p.namedResult(child, .optional, resolver, context)) |ty| return ty;
    return .{ .scalar = .{ .optional = (try p.optionalPayload(i.toRef())).? } };
}

const ArrayPointer = struct {
    payload: Result.ArrayPayload,
    passing: pointer.Passing,
    alignment: ?std.mem.Alignment,

    fn single(ptr: ArrayPointer) !Result.Single {
        if (!ptr.passing.isSingle()) return error.UnsupportedSignature;
        var one = Result.Single.init(ptr.payload.elem, ptr.passing);
        one.array_len = ptr.payload.len;
        one.alignment = ptr.alignment;
        return one;
    }
};

fn arrayPointerSignature(p: *const Program, body: []const Inst.Index, ref: Inst.Ref, resolver: anytype, context: ?Context, position: enum { parameter, result }) !?ArrayPointer {
    if (body.len < 2) return null;
    const last = body[body.len - 1];
    if (ref != last.toRef() or p.tag(last) != .ptr_type) return null;
    const ty = p.data(last).ptr_type;
    if (ty.size != .one and ty.size != .many) return null;
    const child = p.zir.extraData(Inst.PtrType, ty.payload_index).data.elem_type;
    if (p.tag(child.toIndex() orelse return null) != .array_type) return null;
    if (ty.flags.is_allowzero or ty.flags.is_volatile or ty.flags.has_sentinel) return null;
    var steps = body[0 .. body.len - 1];
    var alignment: ?std.mem.Alignment = null;
    const passing = if (ty.flags.has_align) blk: {
        const aligned = try pointer.aligned(&p.zir, ty);
        // AstGen emits a non-builtin alignment literal after the array type.
        if (steps[steps.len - 1].toRef() == aligned.alignment) steps = steps[0 .. steps.len - 1];
        alignment = try p.signatureAlignment(aligned.alignment, resolver);
        break :blk aligned.passing();
    } else (try pointer.decode(&p.zir, ref)).?.passing;
    if (alignment == null and ty.size == .one and (try p.arrayType(child)).elem_type.toIndex() == null) return null;
    var array = try generic.fixedArray(p.zir, steps, child, &.{}) orelse return null;
    if (ty.size == .one) array.mode = if (ty.flags.is_mutable) .writable else .read_only;
    if (array.elem.toIndex()) |i| if (p.tag(i) == .array_type) {
        const row = try p.arrayType(array.elem);
        if (row.sentinel != .none) return error.UnsupportedSignature;
        var inner = array;
        inner.elem = row.elem_type;
        inner.len = row.len;
        const elem = try Signature.rowElement(p, inner, try Signature.dimension(&.{}, p, array.params, row.len, 0), resolver);
        const len = try Signature.dimension(&.{}, p, array.params, array.len, 0);
        _ = try elem.layout().array(len);
        return .{
            .payload = .{ .elem = elem, .len = std.math.cast(u32, len) orelse return error.UnsupportedSignature },
            .passing = passing,
            .alignment = alignment,
        };
    };
    const record = try p.resultRecord(array.elem, resolver, context);
    if (record == null and alignment == null and ty.size == .one) return null;
    if (record) |r| if (r.hasBorrow(.any) and (position != .parameter or !r.readOnlyBytes())) return error.UnsupportedSignature;
    return .{ .payload = try p.arrayPayload(array, record, resolver), .passing = passing, .alignment = alignment };
}

// *[N:s]T, whose sentinel is part of the pointee's type.
fn terminatedArray(p: *const Program, body: []const Inst.Index, ref: Inst.Ref, resolver: anytype) !?struct { pointer.Passing, Signature.NestedArray } {
    if (body.len < 2 or ref != body[body.len - 1].toRef() or p.tag(body[body.len - 2]) != .array_type_sentinel) return null;
    const ptr = try pointer.decode(&p.zir, ref) orelse return error.UnsupportedSignature;
    if ((ptr.passing != .read_only and ptr.passing != .writable) or ptr.elem != body[body.len - 2].toRef()) return error.UnsupportedSignature;
    const a = try p.arrayType(ptr.elem);
    var prefix = body[0 .. body.len - 2];
    const len = len: {
        if (@TypeOf(resolver) != @TypeOf(null) and prefix.len != 0 and prefix[0].toRef() == a.len and p.tag(prefix[0]) == .decl_val) {
            prefix = prefix[1..];
            break :len try resolver.namedDimension(a.len);
        }
        break :len try p.integer(a.len);
    };
    return .{ ptr.passing, .{
        .elem = .{ .scalar = .{ .integer = try intType(a.elem_type) } },
        .len = std.math.cast(u32, len) orelse return error.UnsupportedSignature,
        .sentinel = try p.literalSentinel(prefix, a.elem_type, a.sentinel),
    } };
}

// Signature literals may include AstGen's coercion to the element type.
// Never skip a computation in the type body to recover a literal endpoint.
fn literalSentinel(p: *const Program, prefix: []const Inst.Index, elem: Inst.Ref, sentinel: Inst.Ref) !u64 {
    var ref = sentinel;
    for (prefix) |step| switch (p.tag(step)) {
        .int => {},
        .as_node => {
            if (step.toRef() != sentinel) return error.UnsupportedSignature;
            const cast = p.zir.extraData(Inst.As, p.data(step).pl_node.payload_index).data;
            if (cast.dest_type != elem) return error.UnsupportedSignature;
            ref = cast.operand;
        },
        else => return error.UnsupportedSignature,
    };
    const int = try intType(elem);
    const end = try p.integer(ref);
    if (!int.fits(end)) return error.OutOfRange;
    return std.math.cast(u64, end) orelse error.UnsupportedSignature;
}

// Layout can use the error carrier before the function body determines its members.
pub fn reflectedInferredSet(p: *const Program, ref: Inst.Ref, scope: ?names.Container) !?struct { index: usize, func: Inst.Index } {
    if (p.tag(ref.toIndex() orelse return null) != .decl_val) return null;
    const name = try p.declName(ref);
    if (try namespace.siblingDecl(&p.zir, scope, .decl(name)) != null) return null;
    const alias = p.decls.get(name) orelse return null;
    if (alias.kind != .@"const" or alias.type_body != null or alias.linkage != .normal) return null;
    const body = alias.value_body orelse return null;
    if (body.len != 11 or p.tag(body[0]) != .typeof_builtin or try p.result(body) != body[9].toRef()) return null;
    const ret = generic.typeInfoMember(p.zir, body[9], "error_union", "error_set") orelse return null;
    if (ret != body[5].toRef() or p.tag(body[5]) != .optional_payload_safe or p.data(body[5]).un_node.operand != body[4].toRef()) return null;
    if ((generic.typeInfoMember(p.zir, body[4], "fn", "return_type") orelse return null) != body[0].toRef()) return null;
    const query = p.blockBody(body[0]);
    const function_name = if (query.len == 2 and p.tag(query[0]) == .decl_val and try p.result(query) == query[0].toRef())
        try p.declName(query[0].toRef())
    else blk: {
        if (query.len != 4 or p.tag(query[0]) != .decl_ref or p.tag(query[1]) != .dbg_stmt or p.tag(query[2]) != .field_ptr_load or try p.result(query) != query[2].toRef()) return null;
        const member = p.zir.extraData(Inst.Field, p.data(query[2]).pl_node.payload_index).data;
        if (member.lhs != query[0].toRef() or !try p.thisAliasDecl(p.decls.get(try p.declName(member.lhs)) orelse return null)) return null;
        break :blk p.zir.nullTerminatedString(member.field_name_start);
    };
    const index = p.decls.getIndex(function_name) orelse return null;
    const decl = p.decls.values()[index];
    if (!p.isFunctionDecl(decl)) return null;
    const func = (try p.result(decl.value_body orelse return null)).toIndex() orelse return null;
    if (!generic.isRegular(p.zir, func) or generic.hasGenericParameters(p.zir, func)) return null;
    try p.checkDecl(alias);
    try p.checkDecl(decl);
    if (!p.zir.getFnInfo(func).inferred_error_set) return null;
    return .{ .index = index, .func = func };
}

pub fn reflectedUnionTag(p: *const Program, body: []const Inst.Index) !?Inst.Ref {
    if (body.len != 7 or p.tag(body[5]) != .optional_payload_safe or try p.result(body) != body[5].toRef()) return null;
    if (p.data(body[5]).un_node.operand != body[4].toRef()) return null;
    const target = generic.typeInfoMember(p.zir, body[4], "union", "tag_type") orelse return null;
    if (target != body[0].toRef() or p.tag(body[0]) != .decl_val) return null;
    return target;
}

fn volatileSlice(p: *const Program, i: Inst.Index) !?Result.Slice {
    if (p.tag(i) != .ptr_type) return null;
    const ptr = p.data(i).ptr_type;
    if (ptr.size != .slice or !ptr.flags.is_volatile) return null;
    var flags = ptr.flags;
    flags.is_volatile = false;
    flags.is_mutable = false;
    if (@as(u8, @bitCast(flags)) != 0) return error.UnsupportedSignature;
    const child = p.zir.extraData(Inst.PtrType, ptr.payload_index).data.elem_type;
    const slice = try Result.Slice.volatileInteger(try intType(child), ptr.flags.is_mutable);
    return slice;
}

fn recordSliceElement(p: *const Program, inner: pointer.Type, resolver: anytype, context: ?Context) !Element {
    if (inner.passing != .slice and inner.passing != .mutable_slice) return error.UnsupportedSignature;
    if (try pointer.decode(&p.zir, inner.elem) != null) return Element.sliceElement(p, inner);
    return .{ .slice = .{
        .child = .{ .record = try p.resultRecord(inner.elem, resolver, context) orelse return error.UnsupportedSignature },
        .writable = inner.passing.isMutableSlice(),
        .optional = false,
    } };
}

fn functionResult(p: *const Program, decl: Decl, original: Zir.FnInfo, resolver: anytype, context: ?Context, c_abi: bool) !Result {
    var info = original;
    if (@TypeOf(resolver) != @TypeOf(null) and !c_abi and decl.linkage == .normal and info.inferred_error_set and info.ret_ty_is_generic) {
        if (try resolver.pointeeMemberResult(info)) |result_type| return result_type;
    }
    if (decl.linkage == .normal and !info.inferred_error_set and !info.ret_ty_is_generic and info.ret_ty_body.len == 2 and
        try p.result(info.ret_ty_body) == info.ret_ty_body[0].toRef())
    {
        const i = info.ret_ty_body[0];
        if (!c_abi) if (try p.volatileSlice(i)) |slice| return .{ .slice = slice };
        if (!c_abi and @TypeOf(resolver) != @TypeOf(null)) if (context) |c| {
            if (c.factory.packedCarrier(p) and try c.factory.isSelf(p, i.toRef()))
                return resolver.capturedPackedResult(.{ .file = resolver.file, .inst = c.factory.owner, .packed_scope = &resolver.enclosing.? });
        };
        if (context) |c| if (generic.captureSlot(p.zir, i)) |slot| {
            if (!c_abi and @TypeOf(resolver) != @TypeOf(null)) if (try resolver.parentSelf(i.toRef())) |r| return .{ .record = r };
            const arg = blk: {
                const f = c.factory;
                if (!c_abi and @TypeOf(resolver) != @TypeOf(null)) if (f.parent) |parent| {
                    if (p.data(f.owner).extended.opcode == .enum_decl and try f.isSelf(p, i.toRef()))
                        return resolver.enumResult(try resolver.selfEnum(resolver.enclosing.?), false);
                    if (generic.capturedName(p.zir, namespace.captures(&p.zir, f.owner), i)) |name| {
                        if (try f.siblingRecord(c.arena, p, slot, resolver)) |r| return .{ .record = r };
                        const alias = try resolver.factoryAliasArgument(parent, name);
                        if (alias == .type_arg and alias.type_arg == .ref) return .{ .scalar = try alias.type_arg.scalar() };
                        break :blk alias;
                    }
                };
                break :blk try f.capture(p, slot);
            };
            if (!c_abi and @TypeOf(resolver) != @TypeOf(null) and arg == .inline_enum) return resolver.enumResult(arg.inline_enum, false);
            if (!c_abi and @TypeOf(resolver) != @TypeOf(null)) if (try resolver.packedArgumentDecl(arg)) |d|
                return resolver.capturedPackedResult(d);
            if (arg == .type_arg and arg.type_arg == .small) return .{ .scalar = try arg.type_arg.scalar() };
            if (!c_abi and arg == .type_arg) if (arg.type_arg.wordPair()) |int| return .{ .wide = int };
            if (!c_abi) if (try Factory.resultRecord(arg, resolver)) |r| return .{ .record = r };
        };
        // Decode a file alias like an inline error union so the payload
        // keeps its nominal declaration alongside the error set.
        if (@TypeOf(resolver) != @TypeOf(null) and resolver.enclosing == null and p.tag(i) == .decl_val) {
            if (p.decls.get(try p.declName(i.toRef()))) |alias| if (alias.value_body) |init| {
                if (alias.kind == .@"const" and alias.linkage == .normal and alias.type_body == null and
                    init.len >= 2 and p.tag(init[init.len - 2]) == .error_union_type)
                {
                    try p.checkDecl(alias);
                    info.ret_ty_body = init;
                }
            };
        }
    }
    if (context) |c| if (!info.inferred_error_set and !c_abi) {
        if (try c.factory.capturedOptionalRecord(p, info.ret_ty_body)) |record| return .{ .optional_record = record };
    };
    if (context) |c| if (c.factory.nominal == null) if (try c.factory.capturedType(p, info.ret_ty_body)) |ref| {
        info.ret_ty_ref = ref;
        info.ret_ty_body = &.{};
    };
    // AstGen emits a type instruction and a break for ?T and non-builtin integers.
    const body = info.ret_ty_body;
    if (@TypeOf(resolver) != @TypeOf(null) and decl.linkage == .normal and !info.inferred_error_set and !info.ret_ty_is_generic and body.len == 3 and p.tag(body[1]) == .ptr_type) {
        if (try p.resolveCallback(body[0], body, resolver, resolver.sema.symbols, null)) |callback| return .{ .callback = callback };
    }
    if (@TypeOf(resolver) != @TypeOf(null) and decl.linkage == .normal and !info.inferred_error_set and !info.ret_ty_is_generic) {
        if (try p.optionalCallbackBody(body)) |ptr|
            if (try p.resolveCallback(ptr, null, resolver, resolver.sema.symbols, null)) |callback| return .{ .optional_callback = callback };
    }
    if (context) |c| if (!info.inferred_error_set) if (try c.factory.memberSlice(p, body, resolver)) |slice| {
        if (decl.linkage != .normal or info.ret_ty_is_generic) return error.UnsupportedSignature;
        return .{ .slice = slice };
    };
    if (context) |c| if (!info.inferred_error_set and body.len == 3 and generic.captureSlot(p.zir, body[0]) != null and try p.result(body) == body[1].toRef()) {
        if (decl.linkage != .normal or info.ret_ty_is_generic) return error.UnsupportedSignature;
        if (p.tag(body[1]) == .optional_type and p.data(body[1]).un_node.operand == body[0].toRef()) {
            const slot = generic.captureSlot(p.zir, body[0]).?;
            if (try c.factory.siblingRecord(c.arena, p, slot, resolver)) |record| return .{ .optional_record = record };
            if (@TypeOf(resolver) != @TypeOf(null)) if (c.factory.parent) |parent| {
                const captures = namespace.captures(&p.zir, c.factory.owner);
                if (generic.capturedName(p.zir, captures, body[0])) |name| {
                    if (try names.findMember(&p.zir, parent.scope, p.zir.typeDecls(parent.owner), name)) |member| {
                        if (try resolver.projectedArgument(parent, p.zir.getDeclaration(member))) |arg|
                            if (try capturedOptionalResult(arg, resolver)) |ty| return ty;
                    }
                }
            };
            const arg = try c.factory.capture(p, slot);
            if (try capturedOptionalResult(arg, resolver)) |ty| return ty;
            if (!c_abi and arg == .inline_callback_type) return .{ .optional_callback = arg.inline_callback_type.sig };
            if (!c_abi and @TypeOf(resolver) != @TypeOf(null) and arg == .frozen_prototype)
                return .{ .optional_callback = try resolver.prototypeSignature(arg.frozen_prototype) };
            if (!c_abi and @TypeOf(resolver) != @TypeOf(null) and arg == .inline_struct) {
                if (arg.inline_struct.comptimeElement()) |elem| return resolver.optionalMetadataResult(elem.comptime_record);
            }
            if (try Factory.resultRecord(arg, resolver)) |r| return .{ .optional_record = r };
            if (arg != .type_arg) return error.UnsupportedSignature;
            const elem = arg.type_arg;
            if (elem == .pointer and elem.pointer.size == .slice) return .{ .optional_slice = Result.fromSlice(elem.pointer).slice };
            if (elem == .single_pointer and !elem.single_pointer.optional) {
                const ptr = try elem.single_pointer.address();
                return .{ .optional_single = .{ .child = ptr.pointee(), .passing = ptr.passing, .nested = false } };
            }
            if (elem.is(.type_type) and !c_abi and @TypeOf(resolver) != @TypeOf(null)) return resolver.optionalTypeResult();
            return .{ .scalar = .{ .optional = if (elem.is(.void_type)) .void_value else try Payload.fromScalar(try elem.scalar()) } };
        }
        if (p.tag(body[1]) != .array_type) return c.factory.capturedPointer(p, body[0], body[1].toRef(), resolver);
    };
    if (context) |c| if (body.len == 4 and generic.captureSlot(p.zir, body[0]) != null and p.tag(body[2]) == .optional_type and try p.result(body) == body[2].toRef()) {
        if (decl.linkage != .normal or info.inferred_error_set or info.ret_ty_is_generic or p.data(body[2]).un_node.operand != body[1].toRef()) return error.UnsupportedSignature;
        if (try pointer.decode(&p.zir, body[1].toRef())) |one| {
            if (one.elem == body[0].toRef() and (one.passing == .writable or one.passing == .read_only)) {
                const slot = generic.captureSlot(p.zir, body[0]).?;
                if (try c.factory.siblingRecord(c.arena, p, slot, resolver)) |record|
                    return .{ .optional_single = .recordPointer(record, one.passing == .writable) };
                if (try c.factory.capturedArray(p, one.elem)) |row|
                    return .{ .optional_single = .{ .child = row, .passing = one.passing, .nested = false } };
            }
        }
        const ptr = try c.factory.capturedPointer(p, body[0], body[1].toRef(), resolver);
        return switch (ptr) {
            .single => |one| if (!one.allow_zero and !one.is_volatile)
                .{ .optional_single = .{ .child = one.child, .passing = .forSingle(one.writable, false), .nested = false } }
            else
                error.UnsupportedSignature,
            .slice => |slice| if (slice.passing.isSlice()) .{ .optional_slice = slice } else error.UnsupportedSignature,
            .descriptor_ptr => |child| .optionalDescriptor(child),
            else => error.UnsupportedSignature,
        };
    };
    if (body.len >= 2 and !info.inferred_error_set) {
        if (!info.ret_ty_is_generic) if (try pointer.terminated(&p.zir, try p.result(body))) |ptr| {
            if ((!c_abi or ptr.passing.isMany()) and ptr.elem.toIndex() == null and ptr.alignment == null) return .{ .slice = .{
                .elem = .{ .scalar = .{ .integer = try intType(ptr.elem) } },
                .passing = ptr.passing,
                .sentinel_bits = try p.literalSentinel(body[0 .. body.len - 2], ptr.elem, ptr.sentinel),
            } };
        };
        if (decl.linkage == .normal and !info.ret_ty_is_generic and try p.isConstSelfPointer(body)) {
            return .{ .const_record_ptr = try p.resultRecord(body[0].toRef(), resolver, context) orelse return error.UnsupportedSignature };
        }
        if (@TypeOf(resolver) != @TypeOf(null) and decl.linkage == .normal and !info.ret_ty_is_generic and body.len == 3 and try p.result(body) == body[1].toRef()) {
            if (generic.captureSlot(p.zir, body[0])) |slot| if (try pointer.decode(&p.zir, body[1].toRef())) |ptr| {
                if (ptr.elem == body[0].toRef() and (ptr.passing == .writable or ptr.passing == .read_only)) {
                    const record = try resolver.capturedRecord(slot) orelse return error.UnsupportedSignature;
                    return .{ .single = .init(.{ .record = record }, ptr.passing) };
                }
            };
        }
        if (decl.linkage == .normal and !info.ret_ty_is_generic) if (try p.arrayPointerSignature(body[0 .. body.len - 1], try p.result(body), resolver, context, .result)) |ptr| {
            return .{ .single = try ptr.single() };
        };
        if (decl.linkage == .normal and !info.ret_ty_is_generic) if (try p.terminatedArray(body[0 .. body.len - 1], try p.result(body), resolver)) |array| {
            const passing, const shape = array;
            var one = Result.Single.init(shape.elem, passing);
            one.array_len = shape.len;
            one.array_sentinel = shape.sentinel;
            return .{ .single = one };
        };
        const last = body[body.len - 2];
        const result_ref = try p.result(body);
        const optional_array = p.tag(last) == .optional_type and result_ref == last.toRef() and body.len >= 3 and
            p.data(last).un_node.operand == body[body.len - 3].toRef() and p.tag(body[body.len - 3]) == .array_type;
        const array_end = body.len - 1 - @as(usize, @intFromBool(optional_array));
        if (try generic.signatureArray(p.zir, body[0..array_end], if (optional_array) p.data(last).un_node.operand else result_ref)) |array| {
            if (decl.linkage != .normal or info.ret_ty_is_generic) return error.UnsupportedSignature;
            const len = len: {
                if (array.computed) |root| {
                    if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                    break :len try resolver.resultDimension(decl, root, &.{});
                }
                if (@TypeOf(resolver) != @TypeOf(null) and array.named_len) break :len try resolver.namedDimension(array.len);
                if (@TypeOf(resolver) != @TypeOf(null) and context != null) if (array.len.toIndex()) |root| {
                    if (generic.captureSlot(p.zir, root) != null) break :len try resolver.resultDimension(decl, root, &.{});
                };
                break :len try Signature.dimension(&.{}, p, array.params, array.len, 0);
            };
            if (array.mode == .value) {
                var payload = try Signature.arrayResult(&.{}, p, array, len, resolver, decl);
                payload.optional = optional_array;
                return .{ .array = payload };
            }
            const ty = try Signature.fixedArrayLen(&.{}, p, array, len, null);
            return .{ .single = Result.arrayPointer(ty, array.mode) };
        }
        if (@TypeOf(resolver) != @TypeOf(null) and context != null and !c_abi and !info.ret_ty_is_generic and
            body.len >= 5 and p.tag(last) == .ptr_type and p.data(last).ptr_type.flags.has_align and
            p.tag(body[body.len - 3]) == .field_call and try p.result(body) == last.toRef())
        {
            const ptr = try pointer.aligned(&p.zir, p.data(last).ptr_type);
            if (ptr.size != .slice or ptr.alignment != body[body.len - 3].toRef()) return error.UnsupportedSignature;
            for (body[0 .. body.len - 3]) |step| switch (p.tag(step)) {
                .decl_ref, .field_ptr, .dbg_stmt => {},
                else => return error.UnsupportedSignature,
            };
            const alignment = try resolver.resultAlignment(decl, last, &.{});
            return Result.fromSlice(try ptr.resolve(try intType(ptr.child), alignment));
        }
        if (try p.alignedPointer(body, try p.result(body), resolver)) |ptr| {
            if (decl.linkage != .normal or info.ret_ty_is_generic) return error.UnsupportedSignature;
            if (ptr.ty.child == .void_type and ptr.ty.size == .slice and !ptr.ty.allow_zero)
                return .{ .slice = .{ .elem = .{ .scalar = .void_value }, .passing = ptr.ty.passing(), .alignment = ptr.alignment } };
            const child = try intType(ptr.ty.child);
            if (ptr.ty.size == .one) {
                var single = Result.Single.scalar(.{ .integer = child }, ptr.ty.passing());
                single.alignment = ptr.alignment;
                return .{ .single = single };
            }
            const view = try ptr.ty.resolve(child, ptr.alignment);
            return .{ .slice = .{ .elem = .{ .scalar = .{ .integer = child } }, .passing = view.passing(), .alignment = ptr.alignment } };
        }
        if (p.tag(last) == .optional_type and try p.result(body) == last.toRef() and
            (body.len == 2 or p.tag(body[body.len - 3]) != .error_union_type))
        {
            if (info.ret_ty_is_generic) return error.UnsupportedSignature;
            if (decl.linkage != .normal) {
                if (info.inferred_error_set) return error.UnsupportedSignature;
                const opt = try p.optionalCPointer(last.toRef(), resolver) orelse return error.UnsupportedSignature;
                try error_flow.optionalChild(p.zir, body[0 .. body.len - 2], p.data(last).un_node.operand);
                return opt;
            }
            if (@TypeOf(resolver) != @TypeOf(null) and body.len >= 3) {
                const tuple = body[body.len - 3];
                if (p.data(last).un_node.operand == tuple.toRef() and p.isTupleDecl(tuple)) {
                    try p.checkTupleResultPrefix(body[0 .. body.len - 3]);
                    return .{ .optional_record = try resolver.tupleResult(tuple, null, &.{}, &.{}) };
                }
            }
            if (@TypeOf(resolver) != @TypeOf(null) and !c_abi) {
                const child = p.data(last).un_node.operand;
                if (!info.inferred_error_set) if (try p.factoryResultExpr(decl, body[0 .. body.len - 2], child, resolver)) |payload| return switch (payload) {
                    .record => |record| .{ .optional_record = record },
                    .tagged => |tagged| .{ .optional_tagged = tagged },
                    else => error.UnsupportedSignature,
                };
                if (body.len == 3 and child == body[0].toRef()) {
                    const scope: ?names.Container = if (context) |ctx| .{ .owner = ctx.factory.owner, .scope = ctx.factory.scope } else null;
                    if (try p.scopedCallbackAlias(child, scope, resolver)) |cb| return .{ .optional_callback = cb };
                }
                if (try p.optionalFactoryPointer(decl, body, child, resolver)) |ptr| return ptr;
                if (body.len >= 5 and child == body[body.len - 3].toRef()) {
                    if (try pointer.decode(&p.zir, child)) |ptr| {
                        if (try p.namedTableElement(body[0 .. body.len - 1], ptr, resolver)) |elem|
                            return .{ .optional_slice = .{ .elem = elem, .passing = ptr.passing } };
                    }
                }
            }
            if (@TypeOf(resolver) != @TypeOf(null)) if (try p.resultQuery(body[0 .. body.len - 1], p.data(last).un_node.operand)) |query|
                return resolver.queryResult(decl, query, &.{}, &.{}, true);
            const ty = try p.optionalResult(last, resolver, context);
            if (ty == .optional_single or ty == .optional_slice) {
                var prefix = body[0 .. body.len - 2];
                var child = p.data(last).un_node.operand;
                if (ty == .optional_single and (ty.optional_single.nested or ty.optional_single.child == .slice)) {
                    if (prefix.len == 0 or prefix[prefix.len - 1].toRef() != child) return error.UnsupportedSignature;
                    child = if (ty.optional_single.nested) p.data(prefix[prefix.len - 1]).un_node.operand else (try pointer.decode(&p.zir, child)).?.elem;
                    prefix = prefix[0 .. prefix.len - 1];
                }
                try error_flow.optionalChild(p.zir, prefix, child);
            }
            return ty;
        }
    }
    if (decl.linkage != .normal and !info.inferred_error_set and !info.ret_ty_is_generic) {
        const ref = if (body.len == 0) info.ret_ty_ref else try p.result(body);
        // Extern prototypes reference the optional directly, without a return body.
        if (body.len == 0) if (try p.optionalCPointer(ref, resolver)) |opt| return opt;
        if (try pointer.decode(&p.zir, ref)) |ptr| {
            if (ptr.passing == .read_only or ptr.passing == .writable) {
                if ((body.len == 0 or (body.len == 2 and ref == body[0].toRef())) and ptr.elem == .anyopaque_type)
                    return .{ .single = .init(.{ .incomplete = null }, ptr.passing) };
                // An extern prototype can reference its pointee outside the return body.
                const named = if (decl.linkage == .@"extern")
                    p.namedSignatureType(ptr.elem.toIndex() orelse return .{ .single = .scalar(.{ .integer = try intType(ptr.elem) }, ptr.passing) })
                else
                    body.len == 3 and ref == body[1].toRef() and ptr.elem == body[0].toRef() and p.tag(body[0]) == .decl_val;
                if (@TypeOf(resolver) != @TypeOf(null) and named) {
                    const child = try resolver.pointerIdentity(ptr.elem);
                    if (child.isOpaque() or (decl.linkage == .@"extern" and child == .scalar and child.scalar == .integer))
                        return .{ .single = .init(child, ptr.passing) };
                    if (decl.linkage == .@"export" and child == .incomplete) {
                        if (try p.resultRecord(ptr.elem, resolver, context)) |record|
                            return .{ .single = .init(.{ .record = record }, ptr.passing) };
                    }
                }
            }
            if (!ptr.passing.isMany()) return error.UnsupportedSignature;
            if (body.len == 0 or (body.len == 2 or (body.len == 3 and ptr.elem == body[0].toRef())) and ref == body[body.len - 2].toRef())
                return .{ .slice = .{ .elem = try p.externType(ptr.elem, ptr.passing), .passing = ptr.passing } };
        }
    }
    // []const u8 has a builtin ref; other inner slices precede the outer pointer.
    const nested = body.len == 3 and p.tag(body[0]) == .ptr_type and p.tag(body[1]) == .ptr_type;
    var result_ref = if ((body.len == 2 or nested) and try p.result(body) == body[body.len - 2].toRef())
        body[body.len - 2].toRef()
    else
        info.ret_ty_ref;
    if (@TypeOf(resolver) != @TypeOf(null) and decl.linkage == .@"extern") if (result_ref.toIndexAllowNone()) |i| switch (p.tag(i)) {
        // A libc prototype can pick its type per OS, as recv's c_int or isize.
        .block, .block_inline => result_ref = try resolver.selectedType(i),
        else => {},
    };
    if (decl.linkage == .@"extern" or (decl.linkage == .@"export" and !info.inferred_error_set and
        result_ref.toIndexAllowNone() != null and p.tag(result_ref.toIndex().?) == .decl_val))
    {
        if (result_ref == .void_type) return .plain_void;
        if (result_ref == .noreturn_type) return .never;
        if (decl.linkage == .@"extern") if (try p.externOptionalCallback(result_ref)) |sig| return .{ .optional_callback = sig };
        const elem = p.externType(result_ref, .value) catch |err| {
            if (@TypeOf(resolver) == @TypeOf(null) or err != error.UnsupportedSignature or
                !p.namedSignatureType(result_ref.toIndexAllowNone() orelse return err)) return err;
            return resolver.externNamedResult(result_ref);
        };
        return switch (elem) {
            .scalar => |ty| .{ .scalar = ty },
            .record => |r| .{ .record = r },
            else => unreachable,
        };
    }
    if (decl.linkage == .normal and !info.inferred_error_set and !info.ret_ty_is_generic) {
        if (result_ref == .anyerror_type) return .{ .bare_error = null };
        const ty = p.typeValue(result_ref);
        if (ty == .layout_int and ty.layout_int.bits() > 64) return .{ .wide = ty.layout_int };
        if (ty.extendedFloat()) return .{ .extended = result_ref };
    }
    if (body.len >= 2 and decl.linkage == .normal and !info.inferred_error_set and !info.ret_ty_is_generic) {
        const last = body[body.len - 2];
        if (try p.result(body) == last.toRef()) {
            if (p.tag(last) == .error_set_decl) return .{ .bare_error = try ErrorSet.literal(p, last) };
            if (!c_abi and body.len == 2 and p.tag(last) == .extended and p.data(last).extended.opcode == .enum_decl) {
                if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                return resolver.enumResult(try resolver.anonymousEnumType(last), false);
            }
            if (!c_abi and body.len == 2 and p.tag(last) == .extended and p.data(last).extended.opcode == .struct_decl) {
                if (@TypeOf(resolver) == @TypeOf(null) or p.zir.getStructDecl(last).captures.len == 0)
                    if (try p.recordType(last)) |record| return .{ .record = record };
                if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                return .{ .record = try resolver.signatureRecord(decl, last, &.{}) };
            }
            if (@TypeOf(resolver) != @TypeOf(null) and p.tag(last) == .extended and p.data(last).extended.opcode == .tuple_decl) {
                try p.checkTupleResultPrefix(body[0 .. body.len - 2]);
                return .{ .record = try resolver.tupleResult(last, null, &.{}, &.{}) };
            }
            if (@TypeOf(resolver) != @TypeOf(null) and p.tag(last) == .merge_error_sets) {
                const ref = try generic.Callback.checkType(p.zir, body[0 .. body.len - 1], last.toRef(), &.{});
                return resolver.resolveResult(ref, .plain);
            }
            if (p.tag(last) == .ptr_type) if (try pointer.decode(&p.zir, last.toRef())) |ptr| {
                if (!c_abi and (ptr.passing == .slice or ptr.passing == .mutable_slice) and body.len >= 4 and
                    ptr.elem == body[body.len - 3].toRef() and p.tag(body[body.len - 3]) == .ptr_type)
                {
                    const inner = (try pointer.decode(&p.zir, ptr.elem)).?;
                    const child = body[body.len - 4];
                    if (inner.elem == child.toRef() and body.len == 4 and inner.passing == .writable) {
                        if (try p.recordAddressElement(ptr.elem, resolver, context)) |elem|
                            return .{ .slice = .{ .elem = elem, .passing = ptr.passing } };
                    }
                    if (ptr.passing == .slice and inner.passing == .read_only)
                        if (try p.namedTableElement(body, ptr, resolver)) |elem| return .{ .slice = .{ .elem = elem, .passing = .slice } };
                }
                const named = body.len == 3 and p.tag(body[0]) == .decl_val and ptr.elem == body[0].toRef();
                const qualified = body.len >= 4 and ptr.elem == body[body.len - 3].toRef() and p.tag(body[body.len - 3]) == .field_ptr_load;
                if (@TypeOf(resolver) != @TypeOf(null) and named and ptr.passing == .mutable_slice and !c_abi) {
                    if (try resolver.packedElement(ptr.elem)) |elem|
                        return .{ .slice = .{ .elem = elem, .passing = ptr.passing } };
                }
                if (!c_abi and (ptr.passing.isSlice() or ptr.passing.isC()) and (named or qualified)) {
                    _ = try names.setPrefix(&p.zir, body, ptr.elem);
                    if (try p.resultRecord(ptr.elem, resolver, context)) |r|
                        return .{ .slice = .{ .elem = .{ .record = r }, .passing = ptr.passing } };
                }
                if (@TypeOf(resolver) != @TypeOf(null) and !c_abi and (named or qualified) and (ptr.passing == .slice or ptr.passing == .mutable_slice)) {
                    const child = resolver.signatureType(ptr.elem) catch |err| {
                        if (err != error.UnsupportedSignature or ptr.passing != .mutable_slice) return err;
                        const elem = try resolver.mutableSliceElement(ptr.elem);
                        return .{ .slice = .{ .elem = elem, .passing = ptr.passing } };
                    };
                    if (child == .integer and child.integer.bits() <= 64)
                        return .{ .slice = .{ .elem = .{ .scalar = .{ .integer = child.integer } }, .passing = ptr.passing } };
                    if (child == .array)
                        return .{ .slice = .{ .elem = .{ .row = .{ .leaf = child.array, .rows = null } }, .passing = ptr.passing } };
                    if (child == .enum_type) {
                        _ = try child.enum_type.runtimeTag();
                        return .{ .slice = .{ .elem = .{ .enumeration = child.enum_type }, .passing = ptr.passing } };
                    }
                    if (ptr.passing != .slice or child != .union_type) return error.UnsupportedSignature;
                    const elem = try resolver.unionElementType(child.union_type.file, child.union_type.owner);
                    return .{ .slice = .{ .elem = elem, .passing = .slice } };
                }
                if ((ptr.passing == .read_only or ptr.passing == .writable) and (named or qualified or (body.len == 2 and ptr.elem == .anyopaque_type))) {
                    if (qualified) _ = try names.setPrefix(&p.zir, body, ptr.elem);
                    if (named) if (context) |c| {
                        if (try c.factory.signatureMember(p, ptr.elem)) |idx| {
                            if (try c.factory.memberType(p, idx)) |ty| return .{ .single = .scalar(try ty.scalar(), ptr.passing) };
                        }
                        // A namespace alone cannot distinguish two specializations.
                        const name = try p.declName(ptr.elem);
                        if (try c.factory.memberStruct(p, name)) |inst| {
                            const member = p.zir.getStructDecl(inst);
                            if (member.layout == .auto and member.captures.len != 0) {
                                const child = try c.factory.memberRecord(c.arena, p, name, resolver) orelse return error.UnsupportedSignature;
                                return .{ .single = .init(.{ .record = child }, ptr.passing) };
                            }
                        }
                    };
                    if ((named or qualified) and @TypeOf(resolver) != @TypeOf(null)) {
                        const elem = try resolver.nestedSelfPointer(ptr.elem) orelse try resolver.pointerIdentity(ptr.elem);
                        if (elem == .incomplete or elem == .enumeration) return .{ .single = .init(elem, ptr.passing) };
                        if (elem == .enum_row) {
                            var array: Result.Single = .init(.{ .enumeration = elem.enum_row.elem }, ptr.passing);
                            array.array_len = elem.enum_row.len;
                            return .{ .single = array };
                        }
                    }
                    const child = try p.optionalChild(ptr.elem, resolver);
                    if (child.isOpaque()) return .{ .single = .init(child, ptr.passing) };
                }
            };
            if (@TypeOf(resolver) != @TypeOf(null) and p.tag(last) == .field_call and p.tag(body[0]) == .import)
                return resolver.computedResult(decl, try generic.importedCall(p.zir, body[0 .. body.len - 1]), &.{});
            if (@TypeOf(resolver) != @TypeOf(null) and p.tag(last) == .field_call and p.tag(body[0]) == .decl_ref) {
                const field = p.zir.extraData(Inst.FieldCall, p.data(last).pl_node.payload_index);
                if (body.len < 4 or p.tag(body[body.len - 3]) != .dbg_stmt or field.data.obj_ptr != body[body.len - 4].toRef()) return error.UnsupportedSignature;
                for (body[1 .. body.len - 3]) |step| if (p.tag(step) != .field_ptr) return error.UnsupportedSignature;
                return resolver.computedResult(decl, .{ .name = p.zir.nullTerminatedString(field.data.field_name_start), .inst = last, .start = field.end, .count = field.data.flags.args_len, .params = &.{} }, &.{});
            }
            if (@TypeOf(resolver) != @TypeOf(null) and p.tag(last) == .call) {
                const call = try generic.directCall(p.zir, body[0 .. body.len - 1], last.toRef(), &.{});
                return resolver.computedResult(decl, call, &.{});
            }
            if (@TypeOf(resolver) != @TypeOf(null) and p.tag(last) == .ptr_type and body.len >= 5) {
                if (try p.factoryPointerResult(decl, body[0 .. body.len - 1], resolver)) |ty| return ty;
            }
            if (@TypeOf(resolver) != @TypeOf(null)) if (try p.resultQuery(body, last.toRef())) |query|
                return resolver.queryResult(decl, query, &.{}, &.{}, false);
            if (@TypeOf(resolver) != @TypeOf(null) and !c_abi) if (try p.reflectedUnionTag(body)) |target| {
                const ty = try resolver.signatureType(target);
                if (ty != .union_type) return error.TypeMismatch;
                return resolver.enumResult(ty.union_type.tag orelse return error.UnsupportedUnionTag, false);
            };
            if (@TypeOf(resolver) != @TypeOf(null) and !c_abi and body.len == 2) if (resolver.enclosing) |scope| {
                if (try resolver.unionSelfResult(last.toRef())) |ty| return ty;
                if (try p.selfUnionResult(scope.owner, last.toRef())) |ty| return ty;
                if (try resolver.localTaggedResult(last.toRef())) |tagged| return .{ .tagged = tagged };
            };
            if (@TypeOf(resolver) != @TypeOf(null) and decl.linkage == .normal and (body.len == 2 or p.tag(last) == .field_ptr_load)) {
                if (try resolver.unionResult(last.toRef(), c_abi)) |ty| return ty;
            }
            if (try p.namedResult(last.toRef(), .plain, resolver, context)) |ty| return ty;
        }
    }
    if (@TypeOf(resolver) != @TypeOf(null) and !c_abi and decl.linkage == .normal and info.inferred_error_set and !info.ret_ty_is_generic and body.len >= 4) {
        const payload = try p.result(body);
        const expr = body[0 .. body.len - 1];
        if (try p.factoryResultExpr(decl, expr, payload, resolver)) |value| return switch (value) {
            .record => |record| .{ .error_record = .{ .payload = record, .errors = null } },
            .tagged => |tagged| .{ .error_tagged = .{ .payload = tagged, .errors = null } },
            else => error.UnsupportedSignature,
        };
        const child = expr[0 .. expr.len - 1];
        const last = expr[expr.len - 1];
        const child_tag = p.tag(child[child.len - 1]);
        if (last.toRef() == payload and (child_tag == .call or child_tag == .field_call)) switch (p.tag(last)) {
            .optional_type => if (try p.factoryRecordExpr(decl, child, p.data(last).un_node.operand, resolver)) |record|
                return .{ .error_record = .{ .payload = record, .errors = null, .wrapper = .optional } },
            .ptr_type => if (try pointer.decode(&p.zir, payload)) |ptr| {
                if (ptr.passing.isSlice()) if (try p.factoryRecordExpr(decl, child, ptr.elem, resolver)) |record|
                    return .{ .error_slice = .{ .payload = .{ .elem = .{ .record = record }, .passing = ptr.passing }, .errors = null } };
            },
            else => {},
        };
    }
    if (@TypeOf(resolver) != @TypeOf(null) and !c_abi and decl.linkage == .normal and !info.inferred_error_set and !info.ret_ty_is_generic and body.len >= 5) {
        const last = body[body.len - 2];
        if (p.tag(last) == .error_union_type and last.toRef() == try p.result(body)) {
            const bin = p.zir.extraData(Inst.Bin, p.data(last).pl_node.payload_index).data;
            if (bin.rhs.toIndex()) |i| if (p.tag(i) == .call or p.tag(i) == .field_call) {
                const expr = try names.setPrefix(&p.zir, body[0 .. body.len - 2], bin.lhs);
                if (expr.len >= 3 and expr[expr.len - 1] == i) {
                    const call = try generic.factoryCall(p.zir, expr, bin.rhs);
                    const payload = try resolver.computedResult(decl, call, &.{});
                    const errors = try p.errorSet(bin.lhs, resolver);
                    return switch (payload) {
                        .record => |r| .{ .error_record = .{ .payload = r, .errors = errors } },
                        .optional_record => |r| .{ .error_record = .{ .payload = r, .errors = errors, .wrapper = .optional } },
                        .slice, .optional_slice => |slice| .{ .error_slice = .{ .payload = slice, .errors = errors, .optional = payload == .optional_slice } },
                        .tagged => |u| .{ .error_tagged = .{ .payload = u, .errors = errors } },
                        .optional_tagged => |u| .{ .error_tagged = .{ .payload = u, .errors = errors, .optional = true } },
                        else => error.UnsupportedSignature,
                    };
                }
            };
        }
    }
    const plain = if (info.inferred_error_set) null else try p.privateScalar(result_ref);
    return if (plain) |scalar| blk: {
        if ((decl.linkage != .normal and scalar != .float) or info.ret_ty_is_generic) return error.UnsupportedSignature;
        break :blk .{ .scalar = scalar };
    } else if (if (info.inferred_error_set) null else try pointer.decode(&p.zir, result_ref)) |ptr| blk: {
        if (decl.linkage != .normal or info.ret_ty_is_generic) return error.UnsupportedSignature;
        if (ptr.passing.isMany()) break :blk .{ .slice = .{ .elem = .{ .scalar = .{ .integer = try intType(ptr.elem) } }, .passing = ptr.passing } };
        if (ptr.passing.isSingle()) break :blk .{ .single = .scalar(try singleChild(ptr.elem, ptr.passing), ptr.passing) };
        if (!ptr.passing.isSlice()) return error.UnsupportedSignature;
        if (nested and ptr.elem != body[0].toRef()) return error.UnsupportedSignature;
        const elem = if (try pointer.decode(&p.zir, ptr.elem)) |child| try Element.sliceType(child) else try p.element(ptr.elem);
        break :blk .{ .slice = .{ .elem = elem, .passing = ptr.passing } };
    } else if (try error_flow.returnType(p.zir, info)) |ty| blk: {
        if (decl.linkage != .normal) return error.UnsupportedSignature;
        const set = try p.errorSet(ty.error_set, resolver);
        if (ty.array_body.len != 0) {
            const last = ty.array_body[ty.array_body.len - 1];
            if (@TypeOf(resolver) != @TypeOf(null) and context != null and !ty.optional and p.tag(last) == .ptr_type and p.data(last).ptr_type.flags.has_align) {
                const ptr = try pointer.aligned(&p.zir, p.data(last).ptr_type);
                if (ptr.size != .one or ptr.allow_zero) return error.UnsupportedSignature;
                const child = ptr.child.toIndex() orelse return error.UnsupportedSignature;
                const end = (std.mem.findScalar(Inst.Index, ty.array_body, child) orelse return error.UnsupportedSignature) + 1;
                const array = try generic.fixedArray(p.zir, ty.array_body[0..end], ptr.child, &.{}) orelse return error.UnsupportedSignature;
                for (ty.array_body[end .. ty.array_body.len - 1]) |step| switch (p.tag(step)) {
                    .decl_ref, .field_ptr, .dbg_stmt => {},
                    .field_call, .int, .decl_val => if (step.toRef() != ptr.alignment) return error.UnsupportedSignature,
                    else => return error.UnsupportedSignature,
                };
                const len = try resolver.resultDimension(decl, child, &.{});
                const fixed = try Signature.fixedArrayLen(&.{}, p, array, len, resolver);
                var single = Result.arrayPointer(fixed, if (ptr.passing() == .writable) .writable else .read_only);
                single.alignment = try resolver.resultAlignment(decl, last, &.{});
                break :blk .{ .error_single = .{ .payload = single, .errors = set } };
            }
            if (!ty.optional) if (try p.arrayPointerSignature(ty.array_body, ty.payload, resolver, context, .result)) |ptr|
                break :blk .{ .error_single = .{ .payload = try ptr.single(), .errors = set } };
            var array = try generic.fixedArray(p.zir, ty.array_body, ty.payload, &.{}) orelse return error.UnsupportedSignature;
            if (array.mode == .value) {
                const record = try p.resultRecord(array.elem, resolver, context);
                if (record == null) array.elem = try p.arrayScalarRef(array.elem, resolver);
                return p.errorArray(array, record, set, ty.optional, resolver);
            }
            if (ty.optional) return error.UnsupportedSignature;
            const fixed = try Signature.fixedArray(&.{}, p, array);
            break :blk .{ .error_single = .{ .payload = Result.arrayPointer(fixed, array.mode), .errors = set } };
        }
        if (ty.optional) {
            // The optional tag, error code and payload share the return register.
            const payload = try p.typeValue(ty.payload).scalar();
            if (payload != .integer or payload.storage() == .qword) return error.UnsupportedSignature;
            break :blk .{ .optional_union = .{ .payload = payload, .errors = set } };
        }
        if (ty.payload == .void_type) break :blk .{ .error_void = set };
        if (@TypeOf(resolver) != @TypeOf(null)) if (try resolver.localTaggedResult(ty.payload)) |tagged|
            break :blk .{ .error_tagged = .{ .payload = tagged, .errors = set } };
        if (ty.payload == .noreturn_type) break :blk .{ .error_never = set };
        if (ty.payload.toIndex()) |i| if (p.tag(i) == .vector_type) break :blk try Result.errorVector(try p.literalVector(i), set);
        if (p.typeValue(ty.payload).extendedFloat()) break :blk .{ .error_wide = .{ .payload = .{ .extended = ty.payload }, .errors = set } };
        const payload_type = p.typeValue(ty.payload);
        if (payload_type == .layout_int and payload_type.layout_int.bits() > 64) break :blk .{ .error_wide = .{ .payload = .{ .integer = payload_type.layout_int }, .errors = set } };
        if (ty.nested_payload) |inner| {
            const record = try p.resultRecord(inner, resolver, context) orelse return error.UnsupportedSignature;
            break :blk .{ .error_record = .{ .payload = record, .errors = set, .wrapper = .optional_union } };
        }
        if (ty.payload.toIndex()) |outer| {
            const optional = p.tag(outer) == .optional_type;
            const bare = if (optional) p.data(outer).un_node.operand else ty.payload;
            if (bare.toIndex()) |i| if (p.tag(i) == .extended) switch (p.data(i).extended.opcode) {
                .tuple_decl => {
                    const tuple = if (@TypeOf(resolver) != @TypeOf(null)) try resolver.tupleResult(i, null, &.{}, &.{}) else try p.tupleLayout(i, null, decl.src_node, 0);
                    break :blk .{ .error_record = .{ .payload = tuple, .errors = set, .wrapper = if (optional) .optional else .plain } };
                },
                .struct_decl => {
                    const record = if (@TypeOf(resolver) != @TypeOf(null)) try resolver.signatureRecord(decl, i, &.{}) else try p.namedRecord("", i) orelse return error.UnsupportedSignature;
                    break :blk .{ .error_record = .{ .payload = record, .errors = set, .wrapper = if (optional) .optional else .plain } };
                },
                else => {},
            };
        }
        if (ty.payload.toIndex()) |i| if (p.tag(i) == .optional_type) {
            const child = p.data(i).un_node.operand;
            if (ty.sentinel_body.len != 0) {
                const ptr = try p.literalSentinelSlice(ty.sentinel_body, child) orelse return error.UnsupportedSignature;
                break :blk .{ .error_slice = .{ .payload = Result.fromSlice(ptr).slice, .errors = set, .optional = true } };
            }
            if (child.toIndex()) |idx| if (p.tag(idx) == .decl_val or p.tag(idx) == .field_ptr_load) {
                if (try p.taggedResult(child, resolver)) |tagged|
                    break :blk .{ .error_tagged = .{ .payload = tagged, .errors = set, .optional = true } };
            };
            switch (try p.optionalResult(i, resolver, context)) {
                .optional_record => |record| break :blk .{ .error_record = .{ .payload = record, .errors = set, .wrapper = .optional } },
                .scalar => |scalar| break :blk .{ .error_scalar = .{ .payload = scalar, .errors = set } },
                .optional_slice => |slice| break :blk .{ .error_slice = .{ .payload = slice, .errors = set, .optional = true } },
                .optional_single => |ptr| break :blk .{ .error_optional_single = .{ .payload = ptr, .errors = set } },
                .optional_tagged => |tagged| break :blk .{ .error_tagged = .{ .payload = tagged, .errors = set, .optional = true } },
                else => return error.UnsupportedSignature,
            }
        };
        if (context) |c| if (try c.factory.pointerAlias(p, ty.payload, resolver, .result)) |alias| {
            break :blk switch (alias) {
                .slice => |slice| .{ .error_slice = .{ .payload = slice, .errors = set } },
                .single => |single| .{ .error_single = .{ .payload = single, .errors = set } },
                else => error.UnsupportedSignature,
            };
        };
        if (try p.namedErrorResult(ty.payload, set, resolver, context)) |named| break :blk named;
        if (ty.payload.toIndex()) |i| if (p.tag(i) == .ptr_type and p.data(i).ptr_type.flags.has_align) {
            const ptr = try pointer.aligned(&p.zir, p.data(i).ptr_type);
            const alignment = try p.signatureAlignment(ptr.alignment, resolver);
            if (ptr.size == .one) {
                const child = try p.optionalChild(ptr.child, resolver);
                if (child != .scalar and (child != .incomplete or ptr.allow_zero)) return error.UnsupportedSignature;
                var single = Result.Single.init(child, ptr.passing());
                single.alignment = alignment;
                break :blk .{ .error_single = .{ .payload = single, .errors = set } };
            }
            if (ptr.size != .slice) return error.UnsupportedSignature;
            const view = try ptr.resolve(try intType(ptr.child), alignment);
            break :blk .{ .error_slice = .{ .payload = Result.fromSlice(view).slice, .errors = set } };
        };
        if (try pointer.decode(&p.zir, ty.payload)) |ptr| {
            if (ptr.passing.isSingle()) {
                if (ptr.elem.toIndex()) |elem| if (generic.captureSlot(p.zir, elem) != null) {
                    const payload = try (context orelse return error.UnsupportedSignature).factory.capturedPointer(p, elem, ty.payload, resolver);
                    const single: Result.Single = switch (payload) {
                        .single => |single| single,
                        .descriptor_ptr => |child| .init(.{ .slice = child }, ptr.passing),
                        else => return error.UnsupportedSignature,
                    };
                    break :blk .{ .error_single = .{ .payload = single, .errors = set } };
                };
                break :blk try p.errorSingle(ptr, set, resolver, null);
            }
            if (!ptr.passing.isSlice() and !ptr.passing.isMany()) return error.UnsupportedSignature;
            if (try p.namedSlicePointer(ptr, resolver)) |elem|
                break :blk .{ .error_slice = .{ .payload = .{ .elem = elem, .passing = ptr.passing }, .errors = set } };
            const payload_body = if (info.inferred_error_set) body else try names.setPrefix(&p.zir, body[0 .. body.len - 1], ty.error_set);
            if (try p.namedTableElement(payload_body, ptr, resolver) orelse try p.tableElement(ptr)) |elem|
                break :blk .{ .error_slice = .{ .payload = .{ .elem = elem, .passing = ptr.passing }, .errors = set } };
            if (ptr.passing.isSlice()) if (try pointer.decode(&p.zir, ptr.elem)) |child| {
                const elem = if (child.elem.toIndex() != null) try p.recordSliceElement(child, resolver, context) else try Element.sliceType(child);
                break :blk .{ .error_slice = .{ .payload = .{ .elem = elem, .passing = ptr.passing }, .errors = set } };
            };
            const slice: Result.Slice = if (ptr.elem.toIndex()) |elem| slice: {
                if (ptr.passing.isSlice() and generic.captureSlot(p.zir, elem) != null)
                    break :slice try (context orelse return error.UnsupportedSignature).factory.capturedSlice(p, elem, ty.payload, resolver);
                if (@TypeOf(resolver) == @TypeOf(null) or (ptr.passing != .slice and ptr.passing != .mutable_slice)) return error.UnsupportedSignature;
                const child = try resolver.pointerIdentity(ptr.elem);
                if (child != .incomplete and child != .enumeration and child != .scalar) return error.UnsupportedSignature;
                break :slice .{ .elem = child, .passing = ptr.passing };
            } else .{ .elem = try p.element(ptr.elem), .passing = ptr.passing };
            break :blk .{ .error_slice = .{ .payload = slice, .errors = set } };
        }
        break :blk try Result.errorScalar(try p.typeValue(ty.payload).scalar(), set);
    } else switch (info.ret_ty_ref) {
        .void_type => .plain_void,
        .noreturn_type => .never,
        else => |ref| .{ .scalar = try Scalar.fromRef(ref) },
    };
}

fn errorSingle(p: *const Program, ptr: pointer.Type, set: ?ErrorSet, resolver: anytype, owner: ?Inst.Index) !Result {
    return .{ .error_single = .{ .payload = try p.singleResult(ptr, resolver, owner), .errors = set } };
}

fn singleResult(p: *const Program, ptr: pointer.Type, resolver: anytype, owner: ?Inst.Index) !Result.Single {
    const child: Element = child: {
        if (ptr.passing == .read_only or ptr.passing == .writable) if (ptr.elem.toIndex()) |elem| {
            if (generic.captureSlot(p.zir, elem)) |slot| {
                const container = owner orelse return error.UnsupportedSignature;
                if (@TypeOf(resolver) == @TypeOf(null)) return error.IncompleteResult;
                if (resolver.file != resolver.sema.file or !resolver.sema.capturedSelf(container, slot)) return error.UnsupportedSignature;
                break :child try p.optionalChild(container.toRef(), resolver);
            }
            // A returned pointer can be a method receiver. Register its namespace
            // for file declarations as well as siblings of the callee.
            if (@TypeOf(resolver) != @TypeOf(null) and p.tag(elem) == .decl_val) {
                if (try resolver.nestedSelfPointer(ptr.elem)) |self| break :child self;
                break :child try resolver.pointerIdentity(ptr.elem);
            }
            break :child try p.optionalChild(ptr.elem, resolver);
        };
        break :child .{ .scalar = try singleChild(ptr.elem, ptr.passing) };
    };
    return .init(child, ptr.passing);
}

pub fn singleChild(ref: Inst.Ref, passing: pointer.Passing) !Scalar {
    if (passing == .read_only or passing == .writable) return if (ref == .void_type) .void_value else Scalar.fromElementRef(ref);
    return .{ .integer = try intType(ref) };
}

fn parameterScalar(p: *const Program, ref: Inst.Ref) !?Scalar {
    if (p.typeValue(ref).wordPair()) |int| return .{ .integer = int };
    return p.privateScalar(ref);
}

pub fn optionalName(p: *const Program, ref: Inst.Ref) !?Inst.Ref {
    const i = ref.toIndex() orelse return null;
    if (p.tag(i) != .optional_type) return null;
    const child = try p.typeOperand(p.data(i).un_node.operand);
    return if (p.namedSignatureType(child.toIndex() orelse return null)) child else null;
}

pub fn callbackScalar(p: *const Program, ref: Inst.Ref, comptime position: enum { parameter, result }) !Scalar {
    const private = if (position == .parameter) try p.parameterScalar(ref) else try p.privateScalar(ref);
    const scalar = private orelse try Scalar.fromRef(ref);
    if (position == .result and scalar == .optional) return error.UnsupportedSignature;
    return scalar;
}

fn pointerElement(p: *const Program, ref: Inst.Ref) !Element {
    if (ref == .void_type) return .{ .scalar = .void_value };
    if (ref == .anyopaque_type) return .{ .incomplete = null };
    if (ref.toIndex()) |i| {
        if (p.tag(i) != .decl_val) return error.UnsupportedSignature;
        return .{ .record = try p.pointedRecord(ref) };
    }
    return .{ .scalar = .{ .integer = try intType(ref) } };
}

fn callbackRecord(p: *const Program, ref: Inst.Ref, resolver: anytype, owner: ?Inst.Index) !?*const Record {
    const i = ref.toIndex() orelse return null;
    if (!p.namedSignatureType(i)) return null;
    // A field needs only the pointer layout. Resolve its result in the
    // defining file at use, after the owner and imports are available.
    if (owner) |container| {
        if (@TypeOf(resolver) == @TypeOf(null)) return error.IncompleteResult;
        if (p.tag(i) == .decl_val) {
            const member = try names.findMember(&p.zir, .local, p.zir.typeDecls(container), try p.declName(ref));
            if (member != null and try p.isThisAlias(member.?)) return p.recordType(container);
        }
    }
    return p.resultRecord(ref, resolver, null);
}

fn arrayPayload(p: *const Program, array: generic.Array, record: ?*const Record, resolver: anytype) !Result.ArrayPayload {
    const len = try Signature.arrayDimension(&.{}, p, array, resolver);
    if (try pointer.decode(&p.zir, array.elem)) |ptr| if (ptr.passing.isSlice()) {
        const elem = try Element.sliceElement(p, ptr);
        _ = try elem.layout().array(len);
        return .{ .elem = elem, .len = std.math.cast(u32, len) orelse return error.UnsupportedSignature };
    };
    if (record) |r| {
        _ = try r.layout.array(len);
        return .{ .elem = .{ .record = r }, .len = std.math.cast(u32, len) orelse return error.UnsupportedSignature };
    }
    return .fixed(try Signature.fixedArrayLen(&.{}, p, array, len, null));
}

fn errorArray(p: *const Program, array: generic.Array, record: ?*const Record, set: ?ErrorSet, optional: bool, resolver: anytype) !Result {
    return .{ .error_array = .{ .payload = try p.arrayPayload(array, record, resolver), .errors = set, .wrapper = if (optional) .optional_union else .plain } };
}

fn selfUnionResult(p: *const Program, owner: Inst.Index, ref: Inst.Ref) !?Result {
    if (p.data(owner).extended.opcode != .union_decl or p.tag(ref.toIndex() orelse return null) != .decl_val) return null;
    const name = try p.declName(ref);
    const member = try names.findMember(&p.zir, .local, p.zir.typeDecls(owner), name) orelse return null;
    if (!try p.isThisAlias(member)) return null;
    return .{ .tagged = try p.taggedField(name, owner) };
}

fn callbackResult(p: *const Program, ref: Inst.Ref, resolver: anytype, owner: ?Inst.Index, outer: []const generic.Callback.Binding, named: ?*?Signature.Named) !Result {
    if (named) |deferred| {
        if (ref == .anyerror_type) return .{ .bare_error = null };
        if (ref.toIndex()) |i| {
            if (p.tag(i) == .error_set_decl) return .{ .bare_error = try ErrorSet.literal(p, i) };
            if (p.namedSignatureType(i) or p.tag(i) == .merge_error_sets) {
                if (owner) |container| if (try p.selfUnionResult(container, ref)) |ty| return ty;
                if (try p.callbackRecord(ref, resolver, owner)) |r| return .{ .record = r };
                deferred.* = .{ .file = p.file_path, .ref = ref };
                return .plain_void;
            }
        }
    }
    if (ref == .void_type) return .plain_void;
    if (try pointer.decode(&p.zir, ref)) |ptr| {
        if (ptr.passing.isSingle()) return .{ .single = try p.singleResult(ptr, resolver, owner) };
        if (!ptr.passing.isSlice()) return error.UnsupportedSignature;
        return .fromSlice(try pointer.Info.fromPassing(try intType(ptr.elem), ptr.passing, null));
    }
    if (try p.decodeOptionalPointer(ref, resolver, null, outer)) |ty| {
        if (ty == .optional_slice and named != null) return ty;
        if (ty == .optional_single and !ty.optional_single.tagged()) return ty;
        return error.UnsupportedSignature;
    }
    if (ref.toIndex()) |opt| if (p.tag(opt) == .optional_type) {
        const child = generic.Callback.Binding.substitute(outer, p.data(opt).un_node.operand);
        if (try p.callbackRecord(child, resolver, owner)) |record| return .{ .optional_record = record };
    };
    if (try p.optionalPayload(ref)) |payload| return .{ .scalar = .{ .optional = payload } };
    if (ref.toIndex()) |i| if (p.tag(i) == .error_union_type) {
        var bin = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data;
        const payload = generic.Callback.Binding.substitute(outer, try p.typeOperand(bin.rhs));
        if (p.comptimeBody(bin.lhs)) |body| if (body.len == 2) {
            bin.lhs = try p.result(body);
        };
        if (@TypeOf(resolver) == @TypeOf(null)) if (bin.lhs.toIndex()) |set| {
            if (p.tag(set) == .field_ptr_load) return error.IncompleteResult;
        };
        if (p.comptimeBody(bin.lhs) != null or p.comptimeBody(bin.rhs) != null) {
            if (@TypeOf(resolver) == @TypeOf(null)) return error.IncompleteResult;
            const set = if (p.comptimeBody(bin.lhs) != null) try resolver.localCallbackSet(try p.typeOperand(bin.lhs)) else try p.errorSet(bin.lhs, resolver);
            return resolver.localCallbackResult(payload, set);
        }
        if (payload.toIndex()) |opt| if (p.tag(opt) == .optional_type) {
            const child = generic.Callback.Binding.substitute(outer, p.data(opt).un_node.operand);
            if (try p.taggedResult(child, resolver)) |tagged|
                return .{ .error_tagged = .{ .payload = tagged, .errors = try p.errorSet(bin.lhs, resolver), .optional = true } };
            const record = try p.callbackRecord(child, resolver, owner) orelse return error.UnsupportedSignature;
            return .{ .error_record = .{ .payload = record, .errors = try p.errorSet(bin.lhs, resolver), .wrapper = .optional } };
        };
        if (payload.toIndex()) |a| if (p.tag(a) == .array_type) {
            const array = p.storeOperands(a);
            const elem = generic.Callback.Binding.substitute(outer, array.rhs);
            const child = try p.callbackRecord(elem, resolver, owner);
            return p.errorArray(.{ .mode = .value, .params = &.{}, .len = array.lhs, .named_len = false, .elem = elem }, child, try p.errorSet(bin.lhs, resolver), false, null);
        };
        const record = try p.callbackRecord(payload, resolver, owner);
        // Cache the spelling of both sides, never an imported set or enum.
        if (payload.toIndex()) |index| if (record == null and p.namedSignatureType(index)) {
            if (try p.taggedResult(payload, resolver)) |tagged| return .{ .error_tagged = .{ .payload = tagged, .errors = try p.errorSet(bin.lhs, resolver) } };
            const deferred = named orelse return error.UnsupportedSignature;
            deferred.* = .{ .file = p.file_path, .ref = payload, .error_set = bin.lhs };
            return .plain_void;
        };
        const set = try p.errorSet(bin.lhs, resolver);
        if (payload == .void_type) return .{ .error_void = set };
        if (try pointer.decode(&p.zir, payload)) |ptr| {
            if (ptr.passing.isSingle()) return p.errorSingle(ptr, set, resolver, owner);
            if (ptr.passing.isSlice()) {
                const elem = if (ptr.elem.toIndex()) |idx| blk: {
                    if (!p.namedSignatureType(idx)) break :blk try p.element(ptr.elem);
                    if (@TypeOf(resolver) == @TypeOf(null)) return error.IncompleteResult;
                    break :blk try resolver.pointerIdentity(ptr.elem);
                } else try p.element(ptr.elem);
                return .{ .error_slice = .{ .payload = .{ .elem = elem, .passing = ptr.passing }, .errors = set } };
            }
        }
        if (record) |r| return .{ .error_record = .{ .payload = r, .errors = set } };
        return Result.errorScalar(try p.callbackScalar(payload, .result), set);
    };
    return .{ .scalar = try p.callbackScalar(ref, .result) };
}

// Cache the syntax of named arguments, never an imported declaration
// that can change while this file's ZIR survives.
pub fn callbackType(p: *const Program, key: Inst.Index, body: ?[]const Inst.Index) !?*const Signature {
    return p.resolveCallback(key, body, null, p.local_records.arena, null);
}

pub fn callbackAlias(p: *const Program, ref: Inst.Ref) !?*const Signature {
    return p.scopedCallbackAlias(ref, null, null);
}

/// A nullable C pointer is one word, with zero for null.
fn optionalCPointer(p: *const Program, ref: Inst.Ref, resolver: anytype) !?Result {
    const ty = try p.decodeOptionalPointer(ref, resolver, null, &.{}) orelse return null;
    if (ty != .optional_single or !ty.optional_single.cResult()) return error.UnsupportedSignature;
    return ty;
}

/// translate-c names the function type itself, then points at the name.
fn pointedCallback(p: *const Program, ref: Inst.Ref, resolver: anytype) !?struct { signature: *const Signature, optional: bool } {
    if (@TypeOf(resolver) == @TypeOf(null)) return null;
    const i = ref.toIndexAllowNone() orelse return null;
    const optional = p.tag(i) == .optional_type;
    const ptr = (pointer.decode(&p.zir, if (optional) p.data(i).un_node.operand else ref) catch null) orelse return null;
    if (ptr.passing != .read_only or p.tag(ptr.elem.toIndex() orelse return null) != .decl_val) return null;
    const decl = p.decls.get(try p.declName(ptr.elem)) orelse return null;
    if (decl.kind != .@"const" or decl.type_body != null or decl.linkage != .normal) return null;
    const body = decl.value_body orelse return null;
    if (body.len != 2 or p.tag(body[0]) != .block_inline or try p.result(body) != body[0].toRef()) return null;
    const sig = try p.functionCallback(body[0], resolver, resolver.sema.symbols, null) orelse return null;
    try p.checkDecl(decl);
    return .{ .signature = sig, .optional = optional };
}

fn externOptionalCallback(p: *const Program, ref: Inst.Ref) !?*const Signature {
    if (p.tag(ref.toIndexAllowNone() orelse return null) != .decl_val) return null;
    const decl = p.decls.get(try p.declName(ref)) orelse return null;
    const ptr = try p.optionalCallbackDecl(decl) orelse return null;
    const sig = try p.callbackType(ptr, null) orelse return error.UnsupportedSignature;
    if (!sig.c_abi) return error.UnsupportedSignature;
    return sig;
}

fn scopedCallbackAlias(p: *const Program, ref: Inst.Ref, scope: ?names.Container, resolver: anytype) !?*const Signature {
    const i = ref.toIndex() orelse return null;
    if (p.tag(i) != .decl_val) return null;
    const decl = p.decls.get(try p.declName(ref)) orelse return null;
    if (decl.kind != .@"const" or decl.type_body != null or decl.linkage != .normal) return null;
    if (scope) |ns| if (try p.signatureMember(ns, ref) != null) return null;
    const sig = (p.callbackType(i, decl.value_body) catch |err| resolved: {
        if (@TypeOf(resolver) == @TypeOf(null) or (err != error.IncompleteResult and err != error.UnsupportedSignature)) return err;
        break :resolved try p.resolveCallback(i, decl.value_body, resolver, resolver.sema.symbols, null);
    }) orelse return null;
    try p.checkDecl(decl);
    return sig;
}

pub fn functionCallback(p: *const Program, block: Inst.Index, resolver: anytype, arena: Allocator, owner: ?Inst.Index) !?*const Signature {
    var params: [max_parameters]generic.Callback.Parameter = undefined;
    const proto = generic.Callback.decodeFunction(p, block, &params, &.{}) catch |err| switch (err) {
        error.NoSpaceLeft => return error.UnsupportedSignature,
        else => return err,
    } orelse return null;
    const sig = try p.finishCallback(proto, resolver, arena, owner, 0);
    return sig;
}

pub fn resolveCallback(p: *const Program, key: Inst.Index, body: ?[]const Inst.Index, resolver: anytype, arena: Allocator, owner: ?Inst.Index) !?*const Signature {
    if (body) |b| if (b.len < 3 or p.tag(b[0]) != .block_inline) return null;
    const cache = p.local_records;
    if (cache.callbacks.get(key)) |sig| return sig;
    var params: [max_parameters]generic.Callback.Parameter = undefined;
    const decoded = if (body) |b| generic.Callback.decode(p, b, &params) else generic.Callback.decodePointer(p, key, &params, &.{});
    const proto = decoded catch |err| switch (err) {
        error.NoSpaceLeft => return error.UnsupportedSignature,
        else => return err,
    } orelse return null;
    const saved = try p.finishCallback(proto, resolver, arena, owner, 0);
    if (@TypeOf(resolver) == @TypeOf(null)) try cache.callbacks.put(arena, key, saved);
    return saved;
}

fn finishCallback(p: *const Program, proto: generic.Callback, resolver: anytype, arena: Allocator, owner: ?Inst.Index, depth: u32) anyerror!*const Signature {
    if (depth >= 64 or proto.noalias_bits != 0) return error.UnsupportedSignature;
    var named_result: ?Signature.Named = null;
    const defer_result = !proto.c_convention or (proto.result.toIndex() != null and p.tag(proto.result.toIndex().?) == .decl_val);
    const result_type = try p.callbackResult(proto.result, resolver, owner, proto.outer, if (defer_result) &named_result else null);
    var sig: Signature = try .init(arena, proto.params.len, result_type, &.{});
    if (named_result) |named| sig.named_result = try Signature.Named.create(arena, named);
    if (proto.c_convention) sig.useCConvention();
    if (proto.alignment) |ref| sig.code_alignment = try (try p.codeAlignment(proto.alignment_body, ref)).get();
    var layout: CallLayout = .empty;
    for (proto.params, 0..) |param, i| {
        if (param == .callback) {
            var params: [max_parameters]generic.Callback.Parameter = undefined;
            const nested = generic.Callback.decode(p.zir, param.callback, &params) catch |err| switch (err) {
                error.NoSpaceLeft => return error.UnsupportedSignature,
                else => return err,
            } orelse return error.UnsupportedSignature;
            sig.callbacks.set(i);
            sig.aggregate_info[i] = .{ .callback = try p.finishCallback(nested, resolver, arena, owner, depth + 1) };
            sig.passing[i] = .value;
            _ = try sig.place(&layout, i);
            continue;
        }
        if (param == .array) {
            if (param.array.mode != .value) return error.UnsupportedSignature;
            try sig.fixedArrayParameter(i, p, param.array, resolver);
            _ = try sig.place(&layout, i);
            continue;
        }
        const ref = param.ref;
        if (ref.toIndex()) |idx| if (p.tag(idx) == .param_comptime) {
            if (@TypeOf(resolver) == @TypeOf(null)) return error.IncompleteResult;
            sig.passing[i] = .value;
            sig.setElement(i, try resolver.localCallbackParameter(ref, &sig.passing[i]));
            _ = try sig.place(&layout, i);
            continue;
        };
        const optional = if (ref.toIndex()) |idx| p.tag(idx) == .optional_type else false;
        const base = if (optional) try p.typeOperand(p.data(ref.toIndex().?).un_node.operand) else ref;
        const ptr = try pointer.decode(&p.zir, ref);
        const operand = if (ptr) |ty| ty.elem else ref;
        const candidate = if (ptr != null and ptr.?.passing.isSingle()) operand else base;
        const self = names.isThis(&p.zir, candidate) or blk: {
            const container = owner orelse break :blk false;
            if (p.tag(candidate.toIndex() orelse break :blk false) != .decl_val) break :blk false;
            const member = try names.findMember(&p.zir, .local, p.zir.typeDecls(container), try p.declName(candidate)) orelse break :blk false;
            break :blk try p.isThisAlias(member);
        };
        if (self or namespace.structIndex(&p.zir, base) != null) {
            const child = namespace.structIndex(&p.zir, base) orelse owner orelse return error.UnsupportedSignature;
            if (namespace.structIndex(&p.zir, child.toRef()) == null) return error.UnsupportedSignature;
            // Comparing a prototype needs its nominal parameter, not the
            // record's layout. Only callbackParams places it for a call.
            if (optional) sig.optional_records.set(i);
            sig.passing[i] = if (ptr) |ty| ty.passing else .value;
            if (ptr != null) _ = try layout.place(.{ .passing = sig.passing[i] });
            sig.named_params.set(i);
            sig.aggregate_info[i] = .{ .named = try Signature.Named.create(arena, .{
                .file = p.file_path,
                .ref = child.toRef(),
                .identity = &p.zir.instructions.items(.data)[@backingInt(child)],
            }) };
            continue;
        }
        if (ref == .void_type) {
            sig.void_params.set(i);
            continue;
        }
        if (ref.toIndex()) |idx| if (generic.captureSlot(p.zir, idx)) |slot| {
            const container = owner orelse return error.UnsupportedSignature;
            if (@TypeOf(resolver) == @TypeOf(null)) return error.IncompleteResult;
            if (resolver.file != resolver.sema.file or !resolver.sema.capturedSelf(container, slot)) return error.UnsupportedSignature;
            sig.passing[i] = .value;
            sig.setElement(i, .{ .record = try p.recordType(container) orelse return error.UnsupportedSignature });
            _ = try sig.place(&layout, i);
            continue;
        };
        if (try p.decodeOptionalPointer(ref, resolver, i, proto.outer)) |opt| {
            if (opt != .optional_single or opt.optional_single.tagged()) return error.UnsupportedSignature;
            sig.optional_pointers.set(i);
            sig.passing[i] = opt.optional_single.passing;
            sig.alignments[i] = opt.optional_single.alignment;
            sig.setElement(i, opt.optional_single.child);
            _ = try sig.place(&layout, i);
            continue;
        }
        sig.passing[i] = if (ptr) |ty| ty.passing else .value;
        if (!proto.c_convention and ref == .anyerror_type) {
            sig.scalars[i] = sig.errorParameter(i);
            _ = try sig.place(&layout, i);
            continue;
        }
        if (!proto.c_convention and sig.passing[i] == .writable) if (try p.optionalErrorPointer(operand, resolver)) |saved| {
            sig.scalars[i] = sig.errorParameter(i);
            sig.aggregate_info[i] = .{ .error_type = saved };
            _ = try sig.place(&layout, i);
            continue;
        };
        if (owner) |container| if (sig.passing[i].isSingle()) if (try p.siblingOpaque(container, operand)) |child| {
            sig.setElement(i, .{ .incomplete = &p.zir.instructions.items(.data)[@backingInt(child)] });
            _ = try sig.place(&layout, i);
            continue;
        };
        const is_named = if (operand.toIndex()) |index| switch (p.tag(index)) {
            .decl_val, .field_ptr_load, .import, .call, .field_call => true,
            else => false,
        } else false;
        const elem: ?Element = switch (sig.passing[i]) {
            .read_only, .writable, .many, .mutable_many => p.pointerElement(operand) catch |err| switch (err) {
                error.UnsupportedSignature => if (is_named) null else return err,
                else => return err,
            },
            .slice, .mutable_slice, .slice_z, .mutable_slice_z => if (try pointer.decode(&p.zir, operand)) |child|
                try Element.sliceType(child)
            else if (is_named)
                null
            else
                .{ .scalar = try Scalar.fromRef(operand) },
            .c, .mutable_c => if (try pointer.decode(&p.zir, operand)) |child|
                .{ .address = try .decode(child) }
            else
                try p.externType(operand, sig.passing[i]),
            .value => if (is_named or try p.optionalName(ref) != null) null else .{ .scalar = try p.callbackScalar(ref, .parameter) },
            else => return error.UnsupportedSignature,
        };
        sig.setElement(i, elem orelse {
            sig.named_params.set(i);
            sig.aggregate_info[i] = .{ .named = try Signature.Named.create(arena, .{ .file = p.file_path, .ref = operand }) };
            // A named value may be an empty record. Charge its actual
            // width when the indirect call resolves the prototype.
            if (sig.passing[i] != .value) _ = try layout.place(.{ .passing = sig.passing[i] });
            continue;
        });
        _ = try sig.place(&layout, i);
    }
    if (result_type.indirectLayout() != null) _ = try layout.hiddenReturn();
    // Sema checks named parameters once it resolves their ABI carriers.
    if (proto.c_convention and sig.named_params.count() == 0) try sig.checkCScalars();
    const saved = try arena.create(Signature);
    saved.* = sig;
    return saved;
}

fn optionalErrorPointer(p: *const Program, ref: Inst.Ref, resolver: anytype) !?*const Result {
    const i = ref.toIndex() orelse return null;
    if (p.tag(i) != .optional_type) return null;
    if (@TypeOf(resolver) == @TypeOf(null)) {
        // A qualified error set needs the caller's import dependencies.
        if (p.data(i).un_node.operand.toIndex()) |child| if (p.tag(child) == .field_ptr_load) return error.IncompleteResult;
    }
    return p.errorParameterType(i, resolver);
}

// Only file-local types can live in the source arena. Replaying a call
// must not allocate another descriptor in an unchanged producer's file.
fn errorParameterType(p: *const Program, i: Inst.Index, resolver: anytype) !?*const Result {
    const cache = p.local_records;
    if (cache.error_params.get(i)) |saved| return saved;
    const ty: Result = switch (p.tag(i)) {
        .error_set_decl => .{ .bare_error = try ErrorSet.literal(p, i) },
        .decl_val, .field_ptr_load, .optional_type => blk: {
            const optional = p.tag(i) == .optional_type;
            const ref = if (optional) p.data(i).un_node.operand else i.toRef();
            if (optional and (ref.toIndex() == null or (p.tag(ref.toIndex().?) != .decl_val and p.tag(ref.toIndex().?) != .field_ptr_load)))
                break :blk try p.optionalError(i, resolver) orelse return null;
            const set = (p.errorSet(ref, resolver) catch |err| switch (err) {
                error.UnsupportedSignature => return null,
                // A projected parameter can instead name a reflected type
                // or a member of a captured factory namespace.
                error.ExpectedName, error.UnknownNamespace, error.ExpectedNamespace, error.MissingMember => if (p.tag(i) == .field_ptr_load) return null else return err,
                else => return err,
            }) orelse return null;
            const parameter: Result = if (optional) .{ .optional_error = set } else .{ .bare_error = set };
            // A qualified set depends on other files. Keep its members and
            // import reads with this resolution, outside the file cache.
            if (@TypeOf(resolver) != @TypeOf(null) and set.owners.len == 0) {
                const saved = try resolver.sema.symbols.create(Result);
                saved.* = parameter;
                return saved;
            }
            break :blk parameter;
        },
        .error_union_type => blk: {
            const bin = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data;
            var lhs = bin.lhs;
            if (@TypeOf(resolver) != @TypeOf(null)) if (lhs.toIndex()) |idx| {
                if (p.tag(idx) == .extended and p.data(idx).extended.opcode == .closure_get) {
                    const scope = resolver.enclosing orelse return error.UnsupportedSignature;
                    const capture = namespace.captures(&p.zir, scope.owner)[p.data(idx).extended.small].unwrap();
                    if (capture != .instruction or p.tag(capture.instruction) != .error_set_decl) return error.UnsupportedSignature;
                    lhs = capture.instruction.toRef();
                }
            };
            const errors = try p.errorSet(lhs, null);
            if (@TypeOf(resolver) != @TypeOf(null)) if (try p.resultRecord(try p.typeOperand(bin.rhs), resolver, null)) |record| {
                if (record.hasBorrow(.any)) return error.UnsupportedSignature;
                // The payload can depend on the enclosing factory, unlike a cached scalar.
                const saved = try resolver.sema.symbols.create(Result);
                saved.* = .{ .error_record = .{ .payload = record, .errors = errors } };
                return saved;
            };
            if (try p.typeOperand(bin.rhs) == .void_type) break :blk .{ .error_void = errors };
            const payload = try p.typeValue(bin.rhs).scalar();
            break :blk try Result.errorScalar(payload, errors);
        },
        else => return null,
    };
    const saved = try cache.arena.create(Result);
    saved.* = ty;
    try cache.error_params.put(cache.arena, i, saved);
    return saved;
}

fn indirectRecord(p: *const Program, ref: Inst.Ref, resolver: anytype, context: ?Context) !?Element.ConstIndirect {
    var child = ref;
    var depth: u8 = 0;
    var writable = false;
    while (pointer.decode(&p.zir, child) catch return null) |ptr| {
        if (depth == 0) writable = ptr.passing == .writable;
        if (ptr.passing != (if (writable) pointer.Passing.writable else .read_only)) return null;
        depth = std.math.add(u8, depth, 1) catch return error.UnsupportedSignature;
        child = ptr.elem;
    }
    if (depth < 2 or (writable and depth != 2)) return null;
    const record = try p.resultRecord(child, resolver, context) orelse return null;
    return .{ .record = record, .depth = depth - 1, .writable = writable };
}

fn parameters(p: *const Program, columns: Allocator, decl: Decl, info: Zir.FnInfo, bits: u32, variadic: bool, c_abi: bool, resolver: anytype, context: ?Context, site: *generic.Site) !Function {
    const external = decl.linkage == .@"extern";
    var noalias_bits = bits;
    const params = info.param_body[0..info.total_params_len];
    const result_type = p.functionResult(decl, info, resolver, context, c_abi) catch |err| result: {
        site.* = .result;
        if (@TypeOf(resolver) != @TypeOf(null) and err == error.UnsupportedSignature and decl.linkage == .@"export") {
            if (info.ret_ty_body.len == 0) {
                if (info.ret_ty_ref != .u0_type or !resolver.deferAbi(.result)) return err;
                break :result Result{ .scalar = .{ .integer = zero_bit } };
            }
            if (try p.vectorField(try p.result(info.ret_ty_body))) |field| {
                if (!resolver.deferAbi(.result)) return err;
                const v = field.vector;
                break :result Result{ .array = .fixed(.{ .elem = try v.storageLane(), .len = v.len }) };
            }
        }
        return err;
    };
    var sig: Signature = try .init(columns, info.total_params_len, result_type, &.{});
    sig.code_alignment = try p.declAlignment(decl);
    sig.variadic = variadic;
    if (c_abi) sig.useCConvention();
    if (c_abi and result_type == .record) {
        errdefer site.* = .result;
        if (external and !variadic and Signature.integerPair(result_type.record)) {
            sig.record_result = .qword;
        } else if (!external or variadic or !Signature.memoryRecord(result_type.record))
            sig.record_result = (try Signature.cRecordScalar(result_type.record)).storage();
    }
    var layout: CallLayout = .empty;
    for (params, 0..) |param, index| {
        errdefer site.* = .{ .parameter = index };
        if (p.tag(param) != .param) return error.UnsupportedSignature;
        const ty = p.zir.extraData(Inst.Param, p.data(param).pl_tok.payload_index);
        const param_body = p.zir.bodySlice(ty.end, ty.data.type.body_len);
        var ref = try p.result(param_body);
        if (!c_abi and decl.linkage == .normal and param_body.len == 2 and ref == param_body[0].toRef()) {
            if (try p.volatileSlice(param_body[0])) |slice| {
                sig.scalarSliceParameter(index, slice);
                if (ty.data.name == .empty) sig.discarded.set(index);
                _ = try sig.place(&layout, index);
                continue;
            }
        }
        if (context) |c| if (!c_abi and decl.linkage == .normal) {
            const f = c.factory;
            // A nested struct captures both its own name and sibling types from the parent.
            const direct = if (f.parent != null and p.data(f.owner).extended.opcode == .struct_decl and
                param_body.len == 2 and ref == param_body[0].toRef())
            blk: {
                const slot = generic.captureSlot(p.zir, param_body[0]) orelse break :blk null;
                if (try f.isSelf(p, ref)) break :blk try f.selfType(c.arena, p, ref, resolver);
                break :blk try f.siblingRecord(c.arena, p, slot, resolver);
            } else null;
            if (direct orelse try f.capturedOptionalRecord(p, param_body)) |record| {
                if (direct == null) sig.optional_records.set(index);
                sig.passing[index] = .value;
                sig.setElement(index, .{ .record = record });
                if (ty.data.name == .empty) sig.discarded.set(index);
                _ = try sig.place(&layout, index);
                continue;
            }
        };
        if (context) |c| if (c.factory.nominal == null) if (arg: {
            const f = c.factory;
            // A nested container captures its own declaration by name, not by parameter slot.
            if (@TypeOf(resolver) != @TypeOf(null) and f.parent != null) switch (p.data(f.owner).extended.opcode) {
                .union_decl => if (try f.isSelf(p, ref)) break :arg Argument{ .inline_union = .{ .file = resolver.file, .index = f.owner } },
                .enum_decl => if (try f.isSelf(p, ref)) break :arg Argument{ .inline_enum = try resolver.selfEnum(resolver.enclosing.?) },
                else => {},
            };
            if (@TypeOf(resolver) != @TypeOf(null) and !c_abi and decl.linkage == .normal and param_body.len == 2 and ref == param_body[0].toRef()) {
                if (f.parent) |parent| if (generic.capturedName(p.zir, namespace.captures(&p.zir, f.owner), param_body[0])) |name|
                    break :arg Argument{ .type_arg = try resolver.factoryAlias(parent, name) };
            }
            break :arg try f.capturedParameter(p, param_body);
        }) |arg| {
            if (arg == .void_value or (arg == .type_arg and arg.type_arg.is(.void_type))) {
                sig.void_params.set(index);
                continue;
            }
            sig.aggregate_info[index] = .{ .record = null };
            if (arg == .explicit_error_record) {
                if (@TypeOf(resolver) == @TypeOf(null) or decl.linkage != .normal or c_abi) return error.UnsupportedSignature;
                const elem = arg.explicit_error_record.elem;
                if (elem.payload.hasBorrow(.any)) return error.UnsupportedSignature;
                const saved = try resolver.sema.symbols.create(Result);
                saved.* = .{ .error_record = .{ .payload = elem.payload, .errors = elem.errors } };
                sig.passing[index] = .value;
                sig.scalars[index] = sig.errorParameter(index);
                sig.aggregate_info[index] = .{ .error_type = saved };
            } else if (arg == .inline_union or arg == .inline_enum or arg == .inline_struct) {
                if (@TypeOf(resolver) == @TypeOf(null) or decl.linkage != .normal or c_abi) return error.UnsupportedSignature;
                sig.passing[index] = .value;
                sig.setElement(index, switch (arg) {
                    .inline_enum => |e| try resolver.enumElement(index, e),
                    .inline_union => |u| try resolver.capturedUnionParameter(index, u.file, u.index),
                    .inline_struct => |t| if (arg.packedDeclaration()) try resolver.capturedPackedParameter(index, t.declared) else try resolver.capturedStruct(t.declared.file, t.declared.inst),
                    else => unreachable,
                });
            } else if (arg == .inferred_record or arg == .record_pointer_type) {
                if (decl.linkage != .normal or c_abi) return error.UnsupportedSignature;
                const slice = if (arg == .inferred_record) arg.inferred_record else arg.record_pointer_type;
                if (slice.optional) sig.optional_pointers.set(index);
                sig.passing[index] = slice.passing;
                sig.alignments[index] = slice.alignment;
                try sig.sliceElement(index, p, .{ .record = slice.ty.record });
            } else if (arg == .record_type or arg == .factory_type or arg == .tuple_layout) {
                if (decl.linkage != .normal) return error.UnsupportedSignature;
                sig.passing[index] = .value;
                sig.setElement(index, blk: {
                    if (@TypeOf(resolver) != @TypeOf(null) and !c_abi) if (try resolver.packedArgumentDecl(arg)) |d|
                        break :blk try resolver.capturedPackedParameter(index, d);
                    const record = if (arg == .tuple_layout) arg.tuple_layout.record.? else try Factory.resultRecord(arg, resolver) orelse return error.UnsupportedSignature;
                    break :blk .{ .record = record };
                });
            } else if (try Factory.optionalRecordArgument(arg, resolver)) |record| {
                if (decl.linkage != .normal or c_abi) return error.UnsupportedSignature;
                sig.passing[index] = .value;
                sig.optional_records.set(index);
                sig.setElement(index, .{ .record = record });
            } else if (arg == .type_arg and arg.type_arg == .record_array) {
                if (@TypeOf(resolver) == @TypeOf(null) or c_abi) return error.UnsupportedSignature;
                const row = (try Factory.capturedElement(arg)).record_row;
                try sig.aggregateArrayParameter(index, .{ .record = row.record }, row.len, .value, resolver);
            } else if (arg == .type_arg and arg.type_arg == .array and arg.type_arg.array.sentinel == null) {
                sig.arrayParameter(index, arg.type_arg.array.ty, .value);
            } else if (arg == .type_arg and arg.type_arg == .vector) {
                if (decl.linkage != .normal) return error.UnsupportedSignature;
                sig.passing[index] = .value;
                sig.scalars[index] = try sig.vectorLane(index, arg.type_arg.vector);
            } else if (arg == .type_arg and arg.type_arg == .vector_array) {
                if (decl.linkage != .normal) return error.UnsupportedSignature;
                try sig.vectorArrayParameter(index, p, arg.type_arg.vector_array, .value);
            } else if (arg == .type_arg and arg.type_arg == .single_pointer and arg.type_arg.single_pointer.child == .declared) {
                if (@TypeOf(resolver) == @TypeOf(null) or decl.linkage != .normal or c_abi) return error.UnsupportedSignature;
                const ptr = arg.type_arg.single_pointer;
                if (ptr.optional) sig.optional_pointers.set(index);
                sig.alignments[index] = ptr.alignment;
                sig.passing[index] = .forSingle(ptr.writable, false);
                sig.setElement(index, try resolver.capturedPointee(ptr.child.declared));
            } else if (arg == .type_arg and arg.type_arg == .single_pointer and
                (arg.type_arg.single_pointer.child == .scalar or
                    (arg.type_arg.single_pointer.child == .incomplete and arg.type_arg.single_pointer.child.incomplete == null)))
            {
                const ptr = arg.type_arg.single_pointer;
                if (ptr.optional) sig.optional_pointers.set(index);
                try sig.singleParameter(index, ptr);
            } else if (arg == .type_arg and arg.type_arg == .const_slice_table) {
                sig.passing[index] = .slice;
                try sig.sliceElement(index, p, (try Factory.capturedElement(arg)).slice.element());
            } else if (@TypeOf(resolver) != @TypeOf(null) and arg == .type_arg and arg.type_arg == .optional_schema) {
                if (decl.linkage != .normal or c_abi) return error.UnsupportedSignature;
                sig.passing[index] = .value;
                sig.optional_records.set(index);
                sig.setElement(index, .{ .record = try Factory.optionalPayloadRecord(arg.type_arg.optional_schema, resolver) });
            } else if (arg == .type_arg and arg.type_arg == .optional_slice) {
                sig.optional_pointers.set(index);
                sig.pointerParameter(index, arg.type_arg.optional_slice);
            } else if (arg == .inferred_pointer or (arg == .type_arg and arg.type_arg == .pointer)) {
                const ptr = if (arg == .inferred_pointer) arg.inferred_pointer else arg.type_arg.pointer;
                sig.pointerParameter(index, ptr);
            } else {
                sig.passing[index] = .value;
                sig.scalars[index] = if (arg == .inferred) arg.inferred else try arg.type_arg.valueScalar();
            }
            if (ty.data.name == .empty) sig.discarded.set(index);
            _ = try sig.place(&layout, index);
            continue;
        } else if (try c.factory.capturedType(p, param_body)) |captured| {
            ref = captured;
        };
        if (@TypeOf(resolver) != @TypeOf(null) and decl.linkage == .normal and param_body.len >= 3) if (try p.arrayPointerSignature(param_body[0 .. param_body.len - 1], ref, resolver, context, .parameter)) |ptr| {
            const payload = ptr.payload;
            const shape = try resolver.sema.symbols.create(Signature.NestedArray);
            if (ptr.passing.isMany()) {
                if (payload.elem != .scalar or payload.len == 0) return error.UnsupportedSignature;
                shape.* = .{ .elem = .{ .row = .{ .leaf = .{ .elem = payload.elem.scalar, .len = payload.len }, .rows = null } }, .len = 0 };
                sig.passing[index] = ptr.passing;
            } else {
                shape.* = .{ .elem = payload.elem, .len = payload.len };
                sig.passing[index] = if (ptr.passing == .writable) .mutable_array else .const_array;
            }
            sig.nested_arrays.set(index);
            sig.aggregate_info[index] = .{ .nested_array = shape };
            sig.alignments[index] = ptr.alignment;
            _ = try sig.place(&layout, index);
            continue;
        };
        if (param_body.len >= 2) if (try pointer.terminated(&p.zir, ref)) |ptr| {
            if (ptr.passing.isMany() and ptr.elem.toIndex() == null and ptr.alignment == null) {
                var info_ptr = try pointer.Info.fromPassing(try intType(ptr.elem), ptr.passing, null);
                info_ptr.sentinel = try p.literalSentinel(param_body[0 .. param_body.len - 2], ptr.elem, ptr.sentinel);
                sig.pointerParameter(index, info_ptr);
                _ = try sig.place(&layout, index);
                continue;
            }
        };
        if (param_body.len >= 3) if (try p.terminatedArray(param_body[0 .. param_body.len - 1], ref, resolver)) |array| {
            const passing, const shape = array;
            sig.passing[index] = if (passing == .writable) .mutable_array else .const_array;
            sig.nested_arrays.set(index);
            sig.aggregate_info[index] = .{ .nested_array = try shape.intern(p.local_records) };
            _ = try sig.place(&layout, index);
            continue;
        };
        if (try generic.signatureArray(p.zir, param_body[0 .. param_body.len - 1], ref)) |array| {
            if (decl.linkage != .normal and array.mode == .value) return error.UnsupportedSignature;
            if (array.computed) |root| {
                if (@TypeOf(resolver) == @TypeOf(null)) return error.UnsupportedSignature;
                const len = try resolver.resultDimension(decl, root, &.{});
                const fixed = try Signature.fixedArrayLen(&.{}, p, array, len, resolver);
                try sig.arrayPointerParameter(index, p, fixed, array.mode, array.sentinel);
            } else try sig.fixedArrayParameter(index, p, array, resolver);
            _ = try sig.place(&layout, index);
            continue;
        }
        if (ref == .void_type and decl.linkage == .normal) {
            sig.void_params.set(index);
            continue;
        }
        // Closed errors use the same spelling-ranked codes as returns.
        if (decl.linkage == .normal) if (ref.toIndex()) |i| if (try p.errorParameterType(i, resolver)) |saved| {
            sig.passing[index] = .value;
            sig.scalars[index] = sig.errorParameter(index);
            sig.aggregate_info[index] = .{ .error_type = saved };
            if (ty.data.name == .empty) sig.discarded.set(index);
            _ = try sig.place(&layout, index);
            continue;
        };
        if (decl.linkage == .normal or external) if ((p.callbackType(param, param_body) catch |err| resolved: {
            if (@TypeOf(resolver) == @TypeOf(null) or err != error.IncompleteResult) return err;
            // Imported error sets belong to this signature, not the file's syntax cache.
            break :resolved try p.resolveCallback(param, param_body, resolver, resolver.sema.symbols, null);
        }) orelse blk: {
            if (try p.optionalCallbackBody(param_body)) |ptr| {
                const arena = if (@TypeOf(resolver) == @TypeOf(null)) p.local_records.arena else resolver.sema.symbols;
                const callback = try p.resolveCallback(ptr, null, resolver, arena, null) orelse return error.UnsupportedSignature;
                sig.optional_pointers.set(index);
                break :blk callback;
            }
            if (external) if (try p.externOptionalCallback(ref)) |callback| {
                sig.optional_pointers.set(index);
                break :blk callback;
            };
            if (external) if (try p.pointedCallback(ref, resolver)) |found| {
                sig.optional_pointers.setValue(index, found.optional);
                break :blk found.signature;
            };
            if ((external or c_abi) and @TypeOf(resolver) != @TypeOf(null)) if (try p.optionalCallbackBody(param_body)) |ptr| {
                sig.optional_pointers.set(index);
                break :blk try p.resolveCallback(ptr, null, resolver, resolver.sema.symbols, null);
            };
            if (external or param_body.len == 2) {
                const scope: ?names.Container = if (context) |ctx| .{ .owner = ctx.factory.owner, .scope = ctx.factory.scope } else null;
                break :blk try p.scopedCallbackAlias(ref, scope, resolver);
            }
            if (@TypeOf(resolver) == @TypeOf(null) or param_body.len < 3) break :blk null;
            if (!c_abi) if (try p.optionalName(ref)) |child| {
                const scope: ?names.Container = if (context) |ctx| .{ .owner = ctx.factory.owner, .scope = ctx.factory.scope } else null;
                const callback = try p.scopedCallbackAlias(child, scope, resolver) orelse
                    try resolver.namedCallback(&.{}, child) orelse break :blk null;
                sig.optional_pointers.set(index);
                break :blk callback;
            };
            break :blk try resolver.namedCallback(param_body, ref);
        }) |callback| {
            if (external and !callback.c_abi) return error.UnsupportedSignature;
            sig.callbacks.set(index);
            sig.aggregate_info[index] = .{ .callback = callback };
            sig.passing[index] = .value;
            _ = try sig.place(&layout, index);
            continue;
        };
        var passing: pointer.Passing = .value;
        var nested: ?Element = null;
        if ((decl.linkage == .normal and !c_abi) or decl.linkage == .@"export") {
            if (!c_abi) if (try p.tupleParameter(ref, resolver)) |tuple| {
                nested = .{ .record = tuple };
            };
            const optional = if (ref.toIndex()) |i| p.tag(i) == .optional_type else false;
            const child = if (optional) p.data(ref.toIndex().?).un_node.operand else ref;
            if (try p.indirectRecord(child, resolver, context)) |shape| {
                const arena = if (@TypeOf(resolver) == @TypeOf(null)) p.local_records.arena else resolver.sema.symbols;
                try sig.indirectParameter(arena, index, shape, optional);
                _ = try sig.place(&layout, index);
                continue;
            }
        }
        var optional_pointer: ?Result = null;
        if (ref.toIndex()) |i| if (p.tag(i) == .optional_type) optional: {
            const child = try p.typeOperand(p.data(i).un_node.operand);
            // An optional pointer uses a nullable address. A by-value snapshot
            // carries a separate tag, even when the array has no elements.
            if (@TypeOf(resolver) != @TypeOf(null) and param_body.len >= 2) if (try generic.fixedArray(p.zir, param_body[0 .. param_body.len - 2], child, &.{})) |array| {
                if (array.mode == .value) {
                    if (c_abi) return error.UnsupportedSignature;
                    try sig.optionalArrayParameter(index, p, array, resolver);
                } else {
                    if (try p.resultRecord(array.elem, resolver, context)) |record| {
                        const count = try Signature.arrayDimension(&.{}, p, array, resolver);
                        try sig.aggregateArrayParameter(index, .{ .record = record }, count, array.mode, resolver);
                    } else try sig.fixedArrayParameter(index, p, array, resolver);
                    sig.optional_pointers.set(index);
                }
                if (decl.linkage == .normal and ty.data.name == .empty) sig.discarded.set(index);
                _ = try sig.place(&layout, index);
                continue;
            };
            if (decl.linkage != .normal) break :optional;
            const payload = if (@TypeOf(resolver) != @TypeOf(null) and !c_abi and param_body.len >= 3 and
                (p.tag(param_body[param_body.len - 3]) == .call or p.tag(param_body[param_body.len - 3]) == .field_call))
            blk: {
                const call = try generic.factoryCall(p.zir, param_body[0 .. param_body.len - 2], child);
                break :blk try computedRecord(decl, call, &.{}, resolver);
            } else try p.resultRecord(child, resolver, context);
            if (payload) |record| {
                // The argument check rejects a frame-local borrow. A null or
                // externally backed payload needs only the usual address slot.
                sig.optional_records.set(index);
                nested = .{ .record = record };
            } else if (@TypeOf(resolver) != @TypeOf(null) and try p.optionalName(ref) != null) {
                nested = resolver.optionalParameter(index, child) catch |err| blk: {
                    if (err != error.UnsupportedSignature) return err;
                    optional_pointer = try resolver.optionalPointerAlias(child) orelse return err;
                    break :blk null;
                };
            } else if (@TypeOf(resolver) != @TypeOf(null) and !c_abi) {
                if (context) |c| if (child.toIndex()) |idx| if (generic.captureSlot(p.zir, idx)) |slot| {
                    const arg = try c.factory.capture(p, slot);
                    if (try resolver.packedArgumentDecl(arg)) |packed_decl| {
                        const elem = try resolver.capturedPackedParameter(index, packed_decl);
                        if (elem.scalar.storage() == .qword or elem.scalar.integer.bits() == 0) return error.UnsupportedSignature;
                        nested = .{ .scalar = .{ .optional = .{ .integer = elem.scalar.integer } } };
                    }
                };
                optional_pointer = try p.optionalFactoryPointer(decl, param_body, child, resolver);
            }
        };
        // An extern output slot may itself be omitted. Decode its pointee
        // exactly as for *?*T and keep the outer nullability on the parameter.
        if (external) slot: {
            const opt = ref.toIndex() orelse break :slot;
            if (p.tag(opt) != .optional_type) break :slot;
            const child = p.data(opt).un_node.operand;
            const i = child.toIndex() orelse break :slot;
            if (p.tag(i) != .ptr_type) break :slot;
            const ptr = p.data(i).ptr_type;
            if (ptr.size != .one or ptr.flags.is_allowzero or ptr.flags.has_align) break :slot;
            const pointee = p.zir.extraData(Inst.PtrType, ptr.payload_index).data.elem_type.toIndex() orelse break :slot;
            if (p.tag(pointee) != .optional_type) break :slot;
            sig.optional_pointers.set(index);
            ref = child;
        }
        if (optional_pointer orelse try p.decodeOptionalPointer(ref, resolver, index, &.{})) |opt| {
            // Only a nullable address fits the external ABI's single pointer slot.
            if (decl.linkage != .normal and (opt != .optional_single or opt.optional_single.tagged() or
                (!opt.optional_single.passing.isSingle() and !opt.optional_single.passing.isMany()))) return error.UnsupportedSignature;
            sig.optional_pointers.set(index);
            switch (opt) {
                .optional_single => |single| try sig.optionalSingleParameter(index, p, single),
                .optional_slice => |slice| {
                    sig.passing[index] = slice.passing;
                    sig.alignments[index] = slice.alignment;
                    try sig.sliceElement(index, p, slice.elem);
                },
                else => return error.UnsupportedSignature,
            }
            if (decl.linkage == .normal and ty.data.name == .empty) sig.discarded.set(index);
            _ = try sig.place(&layout, index);
            continue;
        }
        if (!external) if (context) |c| if (try c.factory.memberPointer(p, param_body, resolver, .result)) |alias| {
            switch (alias) {
                .slice => |slice| {
                    passing = slice.passing;
                    sig.alignments[index] = slice.alignment;
                    nested = slice.elem;
                },
                .single => |single| {
                    try sig.singleParameter(index, single);
                    if (ty.data.name == .empty) sig.discarded.set(index);
                    _ = try sig.place(&layout, index);
                    continue;
                },
                else => return error.UnsupportedSignature,
            }
        };
        const aligned_param: ?AlignedPointer = blk: {
            if (@TypeOf(resolver) != @TypeOf(null) and context != null and !c_abi and param_body.len == 4) {
                const last = param_body[2];
                if (ref == last.toRef() and p.tag(last) == .ptr_type and p.data(last).ptr_type.flags.has_align) {
                    const ptr = try pointer.aligned(&p.zir, p.data(last).ptr_type);
                    if (ptr.size == .many and generic.capturedAlignment(p.zir, param_body[0..2], ptr.alignment))
                        break :blk .{ .ty = ptr, .alignment = try resolver.resultAlignment(decl, last, &.{}) };
                }
            }
            break :blk try p.alignedPointer(param_body, ref, resolver);
        };
        if (aligned_param) |aligned| {
            sig.alignments[index] = aligned.alignment;
            passing = aligned.ty.passing();
            ref = aligned.ty.child;
            if (context) |c| if (aligned.ty.size == .slice and !aligned.ty.allow_zero) {
                if (ref.toIndex()) |i| if (generic.captureSlot(p.zir, i)) |slot| {
                    nested = try Factory.capturedElement(try c.factory.capture(p, slot));
                };
            };
            if (aligned.ty.size != .one and nested == null) _ = try aligned.ty.resolve(try intType(ref), aligned.alignment);
            if (try pointer.decode(&p.zir, ref)) |inner| {
                if (passing != .read_only) return error.UnsupportedSignature;
                nested = try Element.sliceType(inner);
            }
        } else if (try pointer.decode(&p.zir, ref)) |ptr| {
            passing = ptr.passing;
            ref = ptr.elem;
            if (c_abi and (passing.isMany() or passing.isSingle())) {
                if (try pointer.decode(&p.zir, ref)) |inner| {
                    if (!inner.passing.isSlice()) nested = .{
                        .address = Element.Address.decode(inner) catch |err| address: {
                            if (err != error.UnsupportedSignature or @TypeOf(resolver) == @TypeOf(null) or inner.elem.toIndex() == null) return err;
                            // A record leaf needs only its declaration, as in ffi_type **.
                            const leaf = resolver.pointerIdentity(inner.elem) catch |leaf_err| return if (leaf_err == error.ExpectedName) err else leaf_err;
                            if (leaf != .incomplete or leaf.incomplete == null) return err;
                            break :address .{ .child = null, .identity = leaf.incomplete, .passing = inner.passing, .optional = false };
                        },
                    };
                }
            }
            // Zig functions borrow the same table of record addresses.
            if (@TypeOf(resolver) != @TypeOf(null) and !c_abi and decl.linkage == .normal and context == null and (passing.isC() or passing == .many or passing == .mutable_many)) table: {
                const inner = try pointer.decode(&p.zir, ref) orelse break :table;
                const child = inner.elem.toIndex() orelse break :table;
                if ((!inner.passing.isSingle() and !inner.passing.isC()) or (p.tag(child) != .decl_val and p.tag(child) != .field_ptr_load)) break :table;
                const leaf = resolver.pointerIdentity(inner.elem) catch |err| switch (err) {
                    error.UnsupportedSignature, error.ExpectedName => break :table,
                    else => return err,
                };
                if (leaf != .incomplete or leaf.incomplete == null) break :table;
                nested = .{ .address = .{ .child = null, .identity = leaf.incomplete, .passing = inner.passing, .optional = false } };
            }
            // A pointer to a nullable record pointer borrows the address slot,
            // not the record. Both calling conventions use the same slot.
            if (passing == .writable or passing == .read_only or (external and passing.isC())) slot: {
                const i = ref.toIndex() orelse break :slot;
                if (p.tag(i) != .optional_type) break :slot;
                const inner = try pointer.decode(&p.zir, p.data(i).un_node.operand) orelse break :slot;
                if (inner.passing != .writable and inner.passing != .read_only) break :slot;
                const child = try p.optionalChild(try p.typeOperand(inner.elem), resolver);
                if (child != .record and child != .incomplete) return error.UnsupportedSignature;
                sig.optional_pointer_slots.set(index);
                sig.writable_children.setValue(index, inner.passing == .writable);
                nested = child;
            }
            if (passing == .writable and p.vaListType(ref)) {
                sig.va_lists.set(index);
                nested = .{ .incomplete = null };
            }
            if (context) |c| if ((passing == .read_only or passing == .writable) and param_body.len == 5 and param_body[3].toRef() == try p.result(param_body) and try c.factory.forwardsCall(c.factory, p, param_body[0..3], ref)) {
                nested = .{ .record = try c.factory.resolveLayout(c.arena, p, resolver) };
            };
            if ((passing == .read_only or passing == .writable or passing == .slice or passing == .mutable_slice) and decl.linkage == .normal) if (try pointer.decode(&p.zir, ref)) |inner| {
                if (passing == .read_only and (inner.passing == .read_only or inner.passing == .writable)) nested = .{ .address = try .decode(inner) };
                if (!c_abi and (inner.passing == .slice or inner.passing == .mutable_slice)) {
                    if (try p.sliceDescriptor(inner, resolver, context)) |slice| nested = .{ .slice = slice };
                }
                if (!passing.isSlice() and inner.passing.isSlice() and nested == null) nested = try Element.sliceType(inner);
            };
            if (decl.linkage == .normal) {
                const named = if (c_abi) null else try p.namedTableElement(param_body, ptr, resolver);
                if (named != null) {
                    nested = named;
                } else if (try p.tableElement(ptr)) |elem| {
                    try error_flow.optionalChild(p.zir, param_body[0 .. param_body.len - 1], try p.result(param_body));
                    nested = elem;
                }
                if ((passing == .slice or passing == .mutable_slice) and ref.toIndex() != null and p.tag(ref.toIndex().?) == .array_type) {
                    const array = try generic.fixedArray(p.zir, param_body[0 .. param_body.len - 2], ref, &.{}) orelse return error.UnsupportedSignature;
                    const len = try Signature.arrayDimension(&.{}, p, array, resolver);
                    nested = try Signature.rowElement(p, array, len, resolver);
                }
            }
            if (nested == null and passing.terminated()) nested = try p.optionalElement(ref);
            if (context) |c| if (passing.isSlice() and param_body.len == 3 and ref == param_body[0].toRef()) if (generic.captureSlot(p.zir, param_body[0])) |slot| {
                if (@TypeOf(resolver) != @TypeOf(null) and (passing == .slice or passing == .mutable_slice)) {
                    const arg = try c.factory.capture(p, slot);
                    if (arg == .inline_union) nested = try resolver.unionElementType(arg.inline_union.file, arg.inline_union.index);
                }
                if (nested == null) nested = (try c.factory.capturedSlice(p, param_body[0], param_body[1].toRef(), resolver)).elem;
            };
        }
        if (decl.linkage == .normal and !c_abi and (passing == .read_only or passing == .writable)) error_ptr: {
            const i = ref.toIndex() orelse break :error_ptr;
            const saved = if (p.tag(i) == .error_union_type) blk: {
                const err_ty = try p.errorParameterType(i, resolver) orelse return error.UnsupportedSignature;
                if (err_ty.* != .error_scalar or err_ty.error_scalar.payload != .integer or err_ty.errors() != null) return error.UnsupportedSignature;
                break :blk err_ty;
            } else if (sig.alignments[index] == null)
                try p.optionalErrorPointer(ref, resolver) orelse break :error_ptr
            else
                break :error_ptr;
            sig.passing[index] = passing;
            sig.scalars[index] = sig.errorParameter(index);
            sig.aggregate_info[index] = .{ .error_type = saved };
            if (ty.data.name == .empty) sig.discarded.set(index);
            _ = try sig.place(&layout, index);
            continue;
        }
        if (nested == null and (passing == .many or passing == .mutable_many or passing == .slice or passing == .mutable_slice) and !external) {
            if (try pointer.decode(&p.zir, ref)) |child| {
                if (child.passing.isSlice()) {
                    if (@TypeOf(resolver) != @TypeOf(null) and decl.linkage == .normal) nested = try resolver.enumSliceRow(child);
                    if (nested == null) nested = try Element.sliceElement(p, child);
                    if (nested.?.slice.child == .nested and !passing.isSlice()) return error.UnsupportedSignature;
                } else {
                    if (passing == .mutable_slice or passing == .mutable_many or child.passing != .many_z or child.elem != .u8_type) return error.UnsupportedSignature;
                    passing = if (passing == .many) .many_string else .slice_string;
                    ref = .usize_type;
                }
            }
        }
        if (decl.linkage != .normal and (passing.isSlice() or passing.allowZero())) return error.UnsupportedSignature;
        if (@TypeOf(resolver) != @TypeOf(null) and decl.linkage == .normal and try sig.siblingArrayParameter(index, p, ref, passing, resolver)) {
            _ = try sig.place(&layout, index);
            continue;
        }
        const self = if (context) |c| blk: {
            if (passing == .value and c.factory.packedCarrier(p)) break :blk null;
            if (p.data(c.factory.owner).extended.opcode == .struct_decl and p.zir.getStructDecl(c.factory.owner).layout == .@"packed") {
                if (@TypeOf(resolver) != @TypeOf(null) and passing == .slice and try c.factory.isSelf(p, ref)) {
                    nested = try resolver.namedSliceParameter(index, ref);
                    break :blk null;
                }
            }
            if (@TypeOf(resolver) != @TypeOf(null) and p.data(c.factory.owner).extended.opcode == .union_decl and
                (passing == .value or passing == .read_only or passing == .writable) and try c.factory.isSelf(p, ref))
            {
                nested = try resolver.unionSelfParameter(index);
                break :blk null;
            }
            break :blk try c.factory.selfType(c.arena, p, ref, resolver);
        } else if (@TypeOf(resolver) != @TypeOf(null))
            try resolver.selfType(ref, index == 0)
        else
            null;
        const elem: Element = nested orelse if (ref == .anyerror_type and passing == .value and decl.linkage == .normal)
            .{ .scalar = sig.errorParameter(index) }
        else if (ref == .anyopaque_type and (passing == .read_only or passing == .writable))
            .{ .incomplete = null }
        else if (passing.isC() and self != null and self.?.kind == .@"extern")
            .{ .record = self.? }
        else if (external or (decl.linkage == .@"export" and passing.isC())) p.externType(ref, passing) catch |err| blk: {
            if (@TypeOf(resolver) == @TypeOf(null) or err != error.UnsupportedSignature or
                !p.namedSignatureType(ref.toIndex() orelse return err)) return err;
            const named = resolver.signatureTypeFor(ref, .parameter) catch |failure| {
                if (failure != error.UnsupportedSignature or (passing != .writable and passing != .read_only)) return failure;
                // An opaque declaration has no by-value ABI, only a pointee identity.
                const child = try resolver.pointerIdentity(ref);
                if (child != .incomplete or child.incomplete == null or child.incomplete.?.extended.opcode != .opaque_decl) return failure;
                break :blk child;
            };
            if (named == .opaque_pointer and passing == .value) {
                passing = named.opaque_pointer.passing;
                break :blk .{ .incomplete = named.opaque_pointer.identity };
            }
            if (named == .opaque_pointer and (passing == .writable or passing == .read_only)) {
                const ptr = named.opaque_pointer;
                break :blk .{ .address = .{ .child = null, .identity = ptr.identity, .passing = ptr.passing, .optional = false } };
            }
            if (named == .packed_type and passing == .value) {
                try Signature.checkCSlot(.{ .integer = named.packed_type.externBacking() orelse return err });
                break :blk try resolver.packedParameter(index, named.packed_type);
            }
            if (named == .enum_type and (passing == .value or passing == .read_only or passing == .writable))
                break :blk try resolver.externEnumParameter(index, named.enum_type);
            if (named == .array and passing.isSingle()) break :blk .{ .row = .{ .leaf = named.array, .rows = null } };
            if (named == .file_record) {
                const record = resolver.fileRecord(ref, .value) catch |failure| switch (failure) {
                    error.UnsupportedUnionType => return err,
                    else => return failure,
                } orelse return err;
                if (record.kind != .@"extern") return err;
                break :blk .{ .record = record };
            }
            if (named == .record and named.record.kind == .@"extern") break :blk .{ .record = named.record };
            if (named != .integer) return err;
            const scalar: Scalar = .{ .integer = named.integer };
            try Signature.checkCSlot(scalar);
            break :blk .{ .scalar = scalar };
        } else if ((passing.isSlice() or (passing.isSingle() and decl.linkage == .normal)) and p.countType(ref) != null)
            .{ .scalar = .{ .integer = p.countType(ref).? } }
        else if ((ref.toIndex() != null and (passing == .slice or passing == .mutable_slice)) or p.namedMany(passing, ref)) blk: {
            if (@TypeOf(resolver) != @TypeOf(null) and !c_abi and passing.isSlice() and param_body.len >= 2)
                if (try p.factoryRecordExpr(decl, param_body[0 .. param_body.len - 2], ref, resolver)) |record| break :blk .{ .record = record };
            if (passing.isSlice()) if (try p.factorySliceInteger(ref, resolver)) |integer_elem| break :blk integer_elem;
            if (self orelse try p.sliceParameterRecord(ref, resolver, context)) |r| break :blk .{ .record = r };
            if (@TypeOf(resolver) != @TypeOf(null) and passing == .mutable_slice and decl.linkage == .normal)
                break :blk try resolver.mutableSliceElement(ref);
            if (@TypeOf(resolver) == @TypeOf(null) or passing != .slice or decl.linkage != .normal) return error.UnsupportedSignature;
            break :blk try resolver.namedSliceParameter(index, ref);
        } else if (self) |r| blk: {
            if (passing.isSlice() or passing.isMany()) return error.UnsupportedSignature;
            break :blk .{ .record = r };
        } else if (decl.linkage == .@"export" and (passing == .read_only or passing == .writable) and
            @TypeOf(resolver) != @TypeOf(null) and ref.toIndex() != null)
        blk: {
            if (try resolver.packedPointee(ref, false)) break :blk try resolver.resolve(&sig, index, ref, &passing);
            if (p.tag(ref.toIndex().?) != .decl_val) return error.UnsupportedSignature;
            const child = try resolver.pointerIdentity(ref);
            if (!child.isOpaque() and !child.isExternStruct()) return error.UnsupportedSignature;
            break :blk child;
        } else if (decl.linkage == .normal and (passing == .read_only or passing == .writable)) blk: {
            if (context) |c| if (ref.toIndex()) |i| if (generic.captureSlot(p.zir, i)) |slot| {
                if (!c_abi) if (try c.factory.siblingRecord(c.arena, p, slot, resolver)) |record|
                    break :blk .{ .record = record };
                const arg = try c.factory.capture(p, slot);
                if (arg == .type_arg) switch (arg.type_arg) {
                    .ref, .small => break :blk try Factory.capturedElement(arg),
                    .array => |a| if (a.sentinel == null) break :blk a.asRow(),
                    else => {},
                };
            };
            if (ref.toIndex()) |i| if (p.tag(i) == .optional_type) {
                if (try pointer.decode(&p.zir, p.data(i).un_node.operand)) |ptr| {
                    var slice = (if (c_abi) null else try p.sliceDescriptor(ptr, resolver, context)) orelse (try Element.sliceType(ptr)).slice;
                    slice.optional = true;
                    break :blk .{ .slice = slice };
                }
                if (!c_abi) if (try p.resultRecord(try p.typeOperand(p.data(i).un_node.operand), resolver, context)) |record| {
                    sig.optional_records.set(index);
                    break :blk .{ .record = record };
                };
            };
            if (try p.optionalPayload(ref)) |payload| {
                if (payload.scalar().zeroBit()) return error.UnsupportedSignature;
                break :blk .{ .scalar = .{ .optional = payload } };
            }
            if (ref == .bool_type or floatWidth(ref) != null) break :blk .{ .scalar = try singleChild(ref, passing) };
            if (@TypeOf(resolver) == @TypeOf(null) or ref.toIndex() == null) break :blk try p.pointerElement(ref);
            const i = ref.toIndex().?;
            if (namespace.structIndex(&p.zir, ref) != null) break :blk try resolver.resolve(&sig, index, ref, &passing);
            if (p.callBodies(i)) |call| {
                // Unary factories can defer layout for recursive pointees. Other
                // arities need the full call evaluated in the declaration's scope.
                const target = param_body[0..param_body.len -| 2];
                if (call.count != 1) {
                    if (c_abi or target.len == 0 or param_body[target.len].toRef() != try p.result(param_body)) return error.UnsupportedSignature;
                    break :blk try resolver.computedPointee(index, decl, try generic.factoryCall(p.zir, target, ref), &.{});
                }
                if (!try generic.Callback.factoryPointer(&p.zir, param_body[0 .. param_body.len - 1], try p.result(param_body))) return error.UnsupportedSignature;
                break :blk resolver.factoryPointee(i) catch |err| {
                    if ((err != error.UnsupportedSignature and err != error.ExpectedNamespace) or c_abi) return err;
                    break :blk try resolver.computedPointee(index, decl, try generic.factoryCall(p.zir, target, ref), &.{});
                };
            }
            if (try resolver.enumPointer(index, if (generic.captureSlot(p.zir, i)) |slot| .{ .capture = slot } else .{ .named = i })) |elem| break :blk elem;
            if (generic.captureSlot(p.zir, i)) |slot| if (try resolver.capturedRecord(slot)) |r| break :blk .{ .record = r };
            if (try resolver.nestedSelfPointer(ref)) |identity| {
                if (p.zir.getStructDecl(resolver.enclosing.?.owner).layout == .@"packed") break :blk try resolver.resolve(&sig, index, ref, &passing);
                break :blk identity;
            }
            if (p.tag(i) == .vector_type) break :blk try sig.vectorPointee(index, try p.literalVector(i));
            if (p.tag(i) == .decl_val) if (try resolver.siblingType(ref, .parameter)) |sibling| switch (sibling) {
                .record => break :blk .{ .record = sibling.record },
                .enum_type => |e| break :blk try resolver.enumElement(index, e),
                .union_type => break :blk try resolver.pointerIdentity(ref),
                .vector => |v| break :blk try sig.vectorPointee(index, v),
                else => {},
            };
            if (!c_abi and p.tag(i) == .decl_val) if (try resolver.unionAliasPointee(index, ref)) |elem| break :blk elem;
            if (try resolver.packedPointee(ref, index == 0 and passing == .writable))
                break :blk try resolver.resolve(&sig, index, ref, &passing);
            if (!c_abi) if (resolver.enclosing) |scope| {
                if (p.data(scope.owner).extended.opcode == .union_decl and
                    (names.isThis(&p.zir, ref) or (p.tag(i) == .decl_val and scope.nestedUnionSelf(p, try p.declName(ref)))))
                    break :blk try resolver.resolve(&sig, index, ref, &passing);
            };
            if (p.tag(i) == .decl_val or namespace.structIndex(&p.zir, ref) != null)
                if (try p.recordType(i)) |record| break :blk .{ .record = record };
            const child = try resolver.fileRecord(ref, .pointer_param) orelse return error.UnsupportedSignature;
            break :blk if (child == .vector) try sig.vectorPointee(index, child.vector) else child;
        } else if ((passing.isSlice() and ref.toIndex() == null) or
            (decl.linkage == .normal and passing.isMany() and (ref == .u0_type or ref == .void_type)))
            try p.element(ref)
        else if (passing.isSingle() or passing.isMutableSlice() or (decl.linkage == .@"export" and passing.isMany()))
            .{ .scalar = .{ .integer = try intType(ref) } }
        else if (passing == .value and decl.linkage == .normal and p.typeValue(ref).extendedFloat())
            .{ .scalar = sig.extendedParameter(index, ref) }
        else if (p.typeValue(ref).indirectInt()) |int| blk: {
            if (decl.linkage != .normal or passing != .value) return error.UnsupportedSignature;
            break :blk .{ .scalar = sig.indirectInteger(index, int) };
        } else if (try p.parameterScalar(ref)) |scalar| blk: {
            if (!c_abi and scalar == .optional and (passing == .many or passing == .mutable_many))
                break :blk try optionalScalarElement(scalar.optional);
            if (passing != .value or (decl.linkage != .normal and scalar != .float)) return error.UnsupportedSignature;
            break :blk .{ .scalar = scalar };
        } else p.element(ref) catch |err| blk: {
            if (@TypeOf(resolver) == @TypeOf(null)) return err;
            const i = ref.toIndex() orelse return err;
            // recordType rejects fields that need the resolver, such as [*c][*c]T.
            if (passing.isC() and (p.tag(i) == .decl_val or p.tag(i) == .field_ptr_load)) {
                const record = try resolver.fileRecord(ref, .value) orelse return err;
                if (record.kind != .@"extern") return err;
                break :blk .{ .record = record };
            }
            if (passing != .value) return err;
            if (decl.linkage != .normal) {
                if (decl.linkage != .@"export") return err;
                if (p.tag(i) == .decl_val) {
                    _ = p.enumDecl(ref) catch break :blk try resolver.deferredUnionParam(index, ref);
                } else if (p.tag(i) != .vector_type) return err;
                if (!resolver.deferAbi(.{ .parameter = index })) return err;
            }
            if (!c_abi and (p.tag(i) == .call or p.tag(i) == .field_call)) {
                const call = try generic.factoryCall(p.zir, param_body[0 .. param_body.len - 1], ref);
                break :blk try resolver.computedElement(&sig, index, decl, call);
            }
            if (p.tag(i) == .vector_type) {
                const v = try p.parameterVector(i, resolver);
                if (c_abi and v.indirect()) return error.UnsupportedSignature;
                break :blk .{ .scalar = try sig.vectorLane(index, v) };
            }
            if (p.tag(i) == .extended and p.data(i).extended.opcode == .enum_decl)
                break :blk .{ .scalar = try resolver.anonymousEnum(index, i) };
            if (!c_abi and p.tag(i) == .extended and (p.data(i).extended.opcode == .union_decl or p.data(i).extended.opcode == .struct_decl))
                break :blk try resolver.resolve(&sig, index, ref, &passing);
            if (!p.namedSignatureType(i) and p.tag(i) != .field_type_ref and !(p.tag(i) == .extended and p.data(i).extended.opcode == .closure_get) and p.backingQuery(i) == null) return err;
            break :blk try resolver.resolve(&sig, index, ref, &passing);
        };
        if (c_abi and elem == .record and passing == .value) {
            if (sig.optional_records.isSet(index) or layout.count != index) return error.UnsupportedSignature;
            if (!external or variadic or elem.record.layout.alignment > 8 or
                (!Signature.memoryRecord(elem.record) and !Signature.integerPair(elem.record)))
                sig.scalars[index] = try Signature.cRecordScalar(elem.record);
            sig.record_slots.set(index);
        } else if (decl.linkage == .@"export" and elem == .record and !passing.isMany()) return error.UnsupportedSignature;
        if (decl.linkage == .normal and ty.data.name == .empty) sig.discarded.set(index);
        sig.passing[index] = passing;
        if (passing.isSlice()) try sig.sliceElement(index, p, elem) else sig.setElement(index, elem);
        _ = try sig.place(&layout, index);
    }
    if (sig.result.indirectLayout() != null) {
        errdefer site.* = .result;
        _ = try layout.hiddenReturn();
    }
    while (noalias_bits != 0) : (noalias_bits &= noalias_bits - 1) {
        const index = @ctz(noalias_bits);
        errdefer site.* = .{ .parameter = index };
        if (!sig.runtime(index) or sig.passing[index] == .value or sig.passing[index] == .array_value or sig.passing[index] == .minimal) {
            if (@TypeOf(resolver) != @TypeOf(null)) resolver.sema.reportNoalias(resolver.file, decl.src_node, params[index]);
            return error.UnsupportedSignature;
        }
    }
    return .{ .body = info.body, .params = params, .signature = sig };
}

/// Null leaves an import or longer path to Files.bind. In contrast, a
/// missing explicit member ends the search in the current namespace.
pub fn lexicalBinding(p: *const Program, ns: ?names.Container, path: names.Path) !?names.Binding {
    if (path.start != .decl or path.fields.len > 1) return null;
    const name = path.start.decl;
    if (!path.explicit_container or ns == null) {
        const root = try names.lookup(&p.zir, &p.decls, ns, name);
        if (path.fields.len == 0) return root;
        const scope = ns orelse return null;
        switch (root) {
            .sibling => |index| if (!try p.isThisAlias(index)) return error.ExpectedNamespace,
            .file => |index| {
                const decl = p.decls.values()[index];
                const body = decl.value_body orelse return null;
                if (body.len != 2 or body[0] != scope.owner or try p.result(body) != scope.owner.toRef()) return null;
                try p.checkDecl(decl);
            },
            .missing => return null,
        }
    }
    const scope = ns.?;
    const member = if (path.explicit_container) name else path.fields[0];
    return .{ .sibling = try names.findMember(&p.zir, scope.scope, p.zir.typeDecls(scope.owner), member) orelse return .missing };
}

pub fn isThisAlias(p: *const Program, index: Inst.Index) !bool {
    return p.thisAliasDecl(p.zir.getDeclaration(index));
}

fn thisAliasDecl(p: *const Program, decl: Decl) !bool {
    try p.checkDecl(decl);
    if (decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null) return false;
    return p.isThisBody(decl.value_body orelse return false);
}

pub fn isThisBody(p: *const Program, body: []const Inst.Index) !bool {
    return body.len == 2 and try p.result(body) == body[0].toRef() and names.isThis(&p.zir, body[0].toRef());
}

pub fn isConstSelfPointer(p: *const Program, body: []const Inst.Index) !bool {
    if (body.len != 3 or !names.isThis(&p.zir, body[0].toRef()) or try p.result(body) != body[1].toRef()) return false;
    const ptr = try pointer.decode(&p.zir, body[1].toRef()) orelse return false;
    return ptr.passing == .read_only and ptr.elem == body[0].toRef();
}

test "only a bare member falls back to the file inside a container" {
    const testing = std.testing;
    const gpa = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var failure: ?Diagnostic = null;
    const a = arena.allocator();
    var p = try parse(a, a, "scope.zig",
        \\const value = 1;
        \\const lib = @import("lib.zig");
        \\const Self = lib;
        \\const Other = struct { const Self = @This(); };
        \\const Box = struct { const value = 3; const Self = @This(); };
        \\const Shadow align(4) = struct { const lib = 4; const Self align(4) = @This(); };
        \\const bare = value;
        \\const direct = @This().value;
        \\const alias = Self.value;
        \\const named = Box.value;
        \\const empty = Other.value;
        \\const restricted = Shadow.value;
        \\const imported = lib.value;
        \\const literal = @import("lib.zig").value;
        \\const deep = lib.inner.value;
    , .{ .first = &failure });
    defer p.deinit();
    const box = (try p.result(p.decls.get("Box").?.value_body.?)).toIndex().?;
    const other = (try p.result(p.decls.get("Other").?.value_body.?)).toIndex().?;
    const shadow = (try p.result(p.decls.get("Shadow").?.value_body.?)).toIndex().?;
    // Replay the same spellings in scopes with and without a local value.
    // Source order gives the expected identities without using name lookup.
    const file: names.Binding = .{ .file = 0 };
    const local: names.Binding = .{ .sibling = p.zir.typeDecls(box)[0] };
    const cases = [_]struct { []const u8, ?names.Binding, ?names.Binding, ?names.Binding, anyerror!?names.Binding }{
        // spelling, file, Box, Other, Shadow. Null hands the path to Files.bind.
        .{ "bare", file, local, file, file },
        .{ "direct", file, local, .missing, .missing },
        .{ "alias", null, local, .missing, error.UnsupportedDeclaration },
        .{ "named", null, local, null, null },
        .{ "empty", null, null, .missing, null },
        .{ "restricted", null, null, null, error.UnsupportedDeclaration },
        .{ "imported", null, null, null, error.ExpectedNamespace },
        .{ "literal", null, null, null, null },
        .{ "deep", null, null, null, null },
    };
    for (cases) |case| {
        var fields: [2][]const u8 = undefined;
        const ref = try p.result(p.decls.get(case[0]).?.value_body.?);
        const path = try names.readLexical(&p.zir, ref, null, &fields);
        try testing.expectEqualDeep(case[1], try p.lexicalBinding(null, path));
        try testing.expectEqualDeep(case[2], try p.lexicalBinding(.{ .owner = box, .scope = .file }, path));
        try testing.expectEqualDeep(case[3], try p.lexicalBinding(.{ .owner = other, .scope = .file }, path));
        try testing.expectEqualDeep(case[4], p.lexicalBinding(.{ .owner = shadow, .scope = .file }, path));
    }
}

pub fn integerLiteral(p: *const Program, arena: Allocator, ref: Inst.Ref) !wide_literal.Number {
    if (ref.toIndex()) |i| {
        const negative = p.tag(i) == .negate;
        const magnitude = if (negative) p.data(i).un_node.operand.toIndex() orelse return error.UnsupportedExpression else i;
        if (p.tag(magnitude) == .int_big) {
            const str = p.data(magnitude).str;
            const bytes = p.zir.string_bytes[@backingInt(str.start)..][0 .. @as(usize, str.len) * @sizeOf(std.math.big.Limb)];
            const n = try wide_literal.Number.fromBytes(arena, bytes);
            return if (negative) n.negate(arena) else n;
        }
    }
    return .{ .small = try p.integer(ref) };
}

pub fn integer(p: *const Program, ref: Inst.Ref) !i128 {
    switch (ref) {
        .zero, .zero_usize, .zero_u8, .zero_u1 => return 0,
        .one, .one_usize, .one_u8, .one_u1 => return 1,
        .negative_one => return -1,
        else => {},
    }
    const i = ref.toIndex() orelse return error.UnsupportedExpression;
    if (p.tag(i) == .negate) {
        const magnitude = p.data(i).un_node.operand.toIndex() orelse return error.UnsupportedExpression;
        if (p.tag(magnitude) != .int) return error.UnsupportedExpression;
        return -@as(i128, p.data(magnitude).int);
    }
    if (p.tag(i) != .int) return error.UnsupportedExpression;
    return p.data(i).int;
}

fn scalarDeclType(p: *const Program, decl: Decl) !?TypeValue {
    const body = decl.type_body orelse return null;
    const ref = try p.result(body);
    if (body.len != 1 and !(body.len == 2 and ref == body[0].toRef() and p.tag(body[0]) == .int_type)) return error.UnsupportedExpression;
    const ty = p.typeValue(ref);
    if (!ty.is(.void_type) and !ty.is(.comptime_int_type) and !ty.is(.comptime_float_type)) _ = try ty.scalar();
    return ty;
}

pub fn floatOperandType(p: *const Program, ref: Inst.Ref) Inst.Ref {
    var ty = ref;
    while (ty.toIndex()) |i| {
        if (p.tag(i) != .extended) break;
        const ext = p.data(i).extended;
        if (ext.opcode != .float_op_result_ty and ext.opcode != .round_op_ty) break;
        ty = p.zir.extraData(Inst.UnNode, ext.operand).data.operand;
    }
    return ty;
}

pub fn castTargetType(p: *const Program, ref: Inst.Ref) !TypeValue {
    // A cast can take its result type from the enclosing declaration.
    const ty = p.floatOperandType(ref);
    if (ty.toIndex()) |i| if (p.tag(i) == .declaration)
        return try p.scalarDeclType(p.zir.getDeclaration(i)) orelse error.UnsupportedExpression;
    return p.typeValue(ty);
}

pub fn scalarCastType(p: *const Program, ref: Inst.Ref) !Scalar {
    return (try p.castTargetType(ref)).scalar();
}

pub const ScalarInit = struct { ty: ?TypeValue, operand: Inst.Ref };

pub fn scalarInit(p: *const Program, decl: Decl, site: ?*expression_site.Scalar) !ScalarInit {
    if (decl.kind != .@"const" or decl.linkage != .normal) return error.UnsupportedExpression;
    const ty = p.scalarDeclType(decl) catch |err| {
        if (site) |part| part.* = .annotation;
        return err;
    };
    const body = decl.value_body orelse return error.UnsupportedExpression;
    errdefer if (site) |part| {
        part.* = .initializer;
    };
    return .{ .ty = ty, .operand = try p.scalarBody(body) };
}

pub fn scalarBody(p: *const Program, body: []const Inst.Index) !Inst.Ref {
    return p.scalarResult(body, try p.result(body));
}

// The record evaluator executes blocks reached through literal elements.
// A separate statement in the initializer cannot be skipped this way.
fn literalContains(p: *const Program, ref: Inst.Ref, block: Inst.Ref, depth: u32) bool {
    if (ref == block) return true;
    if (depth >= 64) return false;
    const i = ref.toIndex() orelse return false;
    switch (p.tag(i)) {
        .struct_init => {
            const init = p.zir.extraData(Inst.StructInit, p.data(i).pl_node.payload_index);
            var cursor = init.end;
            for (0..init.data.fields_len) |_| {
                const item = p.zir.extraData(Inst.StructInit.Item, cursor);
                if (p.literalContains(item.data.init, block, depth + 1)) return true;
                cursor = item.end;
            }
        },
        .array_init, .array_init_ref => {
            const array = aggregate.arrayInit(&p.zir, i) catch return false;
            for (array.operands) |item| if (p.literalContains(item, block, depth + 1)) return true;
        },
        .ref => return p.literalContains(aggregate.pointerInitializer(&p.zir, p.data(i).un_tok.operand), block, depth + 1),
        else => {},
    }
    return false;
}

// AstGen pushes the store's element coercion into each arm of an if.
pub fn elementOperand(p: *const Program, ref: Inst.Ref) Inst.Ref {
    const idx = ref.toIndex() orelse return ref;
    if (p.tag(idx) != .as_node) return ref;
    const cast = p.zir.extraData(Inst.As, p.data(idx).pl_node.payload_index).data;
    if (p.tag(cast.dest_type.toIndex() orelse return ref) != .elem_type) return ref;
    return cast.operand;
}

pub fn scalarResult(p: *const Program, body: []const Inst.Index, ref: Inst.Ref) !Inst.Ref {
    var result_ref = ref;
    var receiver: ?Inst.Ref = null;
    // A literal result alone does not prove the initializer is pure.
    for (body[0 .. body.len - 1], 1..) |i, next| switch (p.tag(i)) {
        .as_node => {
            // AstGen pushes the declaration or field coercion into each arm.
            // Sema applies it once, after evaluating the selected arm.
            const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
            const dest = cast.dest_type.toIndex() orelse continue;
            if (p.tag(dest) != .declaration and p.tag(dest) != .struct_init_field_type) continue;
            if (result_ref != i.toRef()) return error.UnsupportedExpression;
            result_ref = cast.operand;
        },
        .block => if (result_ref != i.toRef()) {
            const consumer = result_ref.toIndex() orelse return error.UnsupportedExpression;
            switch (p.tag(consumer)) {
                .switch_block => if (p.zir.getSwitchBlock(consumer).main_operand != i.toRef()) return error.UnsupportedExpression,
                .struct_init => if (!p.literalContains(result_ref, i.toRef(), 0)) return error.UnsupportedExpression,
                .add, .sub, .mul, .bit_and, .bit_or, .xor => {
                    const bin = p.zir.extraData(Inst.Bin, p.data(consumer).pl_node.payload_index).data;
                    if (bin.lhs != i.toRef() and bin.rhs != i.toRef()) return error.UnsupportedExpression;
                },
                else => return error.UnsupportedExpression,
            }
        },
        .switch_block, .has_decl, .has_field, .field_type_ref, .slice_start, .slice_end, .enum_literal, .dbg_stmt => {},
        .load => {
            const ptr = p.data(i).un_node.operand.toIndex() orelse return error.UnsupportedExpression;
            if ((p.tag(ptr) != .alloc_comptime_mut and p.tag(ptr) != .alloc_mut) or p.data(ptr).un_node.operand != .type_type) return error.UnsupportedExpression;
        },
        .validate_struct_init_ty, .validate_struct_init_result_ty, .struct_init, .struct_init_empty, .struct_init_empty_result, .struct_init_field_type, .decl_literal, .decl_literal_no_coerce => {},
        .optional_payload_safe, .optional_payload_unsafe => if (result_ref != i.toRef()) return error.UnsupportedExpression,
        .elem_ptr_load => if (result_ref != i.toRef()) return error.UnsupportedExpression,
        .@"try" => if (result_ref != i.toRef()) {
            const cast = result_ref.toIndex() orelse return error.UnsupportedExpression;
            if (p.tag(cast) != .as_node or p.zir.extraData(Inst.As, p.data(cast).pl_node.payload_index).data.operand != i.toRef()) return error.UnsupportedExpression;
        },
        .optional_payload_safe_ptr => {
            if (receiver != null) return error.UnsupportedExpression;
            receiver = i.toRef();
        },
        .error_value, .embed_file, .ptr_cast, .deref, .elem_type, .struct_init_ref, .array_init, .validate_array_init_ty, .validate_array_init_result_ty, .coerce_ptr_elem_ty, .splat_op_result_ty, .splat => {
            const init = result_ref.toIndex() orelse return error.UnsupportedExpression;
            if (p.tag(init) != .struct_init and p.tag(init) != .struct_init_ref) return error.UnsupportedExpression;
        },
        .validate_array_init_ref_ty, .array_init_elem_type, .array_init_ref, .struct_init_empty_ref_result, .validate_ref_ty => {
            const addr = result_ref.toIndex() orelse return error.UnsupportedExpression;
            switch (p.tag(addr)) {
                .decl_ref, .field_ptr, .struct_init, .struct_init_ref, .array_init_ref, .struct_init_empty_ref_result => {},
                .as_node => if (p.tag(i) != .validate_ref_ty or p.elementOperand(result_ref) == result_ref) return error.UnsupportedExpression,
                else => return error.UnsupportedExpression,
            }
        },
        .call, .field_call => if (p.callStatement(i)) return error.UnsupportedExpression,
        .sqrt, .floor, .ceil, .trunc, .round, .min, .max, .sin, .cos, .tan, .exp, .exp2, .log, .log2, .log10, .mul_add => {},
        .extended => switch (p.data(i).extended.opcode) {
            .this, .float_op_result_ty, .round_op_ty, .round_op, .min_multi, .max_multi, .closure_get, .std_lang_value => {},
            .struct_decl => if (p.zir.getStructDecl(i).decls.len != 0) return error.UnsupportedExpression,
            .enum_decl => if (p.zir.getEnumDecl(i).decls.len != 0) return error.UnsupportedExpression,
            else => return error.UnsupportedExpression,
        },
        // The prototype in [N]*const fn (...) R has no effect of its own.
        .block_inline => {
            const array = result_ref.toIndex() orelse return error.UnsupportedExpression;
            const ptr = body[next];
            if (p.tag(array) != .array_type or (try p.arrayType(result_ref)).elem_type != ptr.toRef() or p.tag(ptr) != .ptr_type or
                p.zir.extraData(Inst.PtrType, p.data(ptr).ptr_type.payload_index).data.elem_type != i.toRef()) return error.UnsupportedExpression;
        },
        .reify_int, .type_info => {},
        .from_backing_int_arg_ty, .from_backing_int, .backing_int => {},
        .float, .float128, .bitcast, .int_cast, .truncate, .float_cast, .float_from_int, .int_from_float, .abs => {},
        .int, .int_big, .negate, .bool_not, .decl_val, .decl_ref, .import, .ref, .field_ptr, .field_ptr_load => {},
        .is_non_null => if (result_ref != i.toRef()) return error.UnsupportedExpression,
        .block_comptime => {
            if (p.tag(body[next]) == .type_info and p.data(body[next]).un_node.operand == i.toRef()) {
                const inner = p.comptimeBody(i.toRef()).?;
                if (inner.len != 1) return error.UnsupportedExpression;
                _ = try p.result(inner);
                continue;
            }
            const source = p.elementOperand(result_ref);
            if (source.toIndex()) |idx| if (p.tag(idx) == .align_of and p.data(idx).un_node.operand == i.toRef()) {
                const inner = p.comptimeBody(i.toRef()).?;
                if (inner.len != 1) return error.UnsupportedExpression;
                _ = try p.result(inner);
                continue;
            };
            if (result_ref.toIndex()) |idx| if (p.tag(idx) == .reify_int) {
                const args = p.storeOperands(idx);
                if (args.lhs != i.toRef() and args.rhs != i.toRef()) return error.UnsupportedExpression;
                _ = try generic.castTarget(p.zir, i.toRef());
                continue;
            };
            if (result_ref.toIndex()) |idx| if (p.tag(idx) == .array_type or p.tag(idx) == .vector_type) {
                if (p.tag(idx) == .array_type) {
                    const array = try p.arrayType(result_ref);
                    if (array.len != i.toRef() and array.elem_type != i.toRef()) return error.UnsupportedExpression;
                } else {
                    const vector = p.storeOperands(idx);
                    if (vector.lhs != i.toRef() and vector.rhs != i.toRef()) return error.UnsupportedExpression;
                }
                const inner = p.comptimeBody(i.toRef()).?;
                _ = try p.result(inner);
                for (inner[0 .. inner.len - 1]) |step| switch (p.tag(step)) {
                    .int, .add, .sub, .mul, .decl_val, .decl_ref, .field_ptr_load => {},
                    else => return error.UnsupportedExpression,
                };
                continue;
            };
            const ptr = try pointer.terminated(&p.zir, result_ref) orelse return error.UnsupportedExpression;
            const cast = ptr.sentinel.toIndex() orelse return error.UnsupportedExpression;
            if (p.tag(cast) != .as_node) return error.UnsupportedExpression;
            const sentinel = p.zir.extraData(Inst.As, p.data(cast).pl_node.payload_index).data;
            if (sentinel.dest_type != ptr.elem or (ptr.elem != i.toRef() and sentinel.operand != i.toRef())) return error.UnsupportedExpression;
            const inner = p.comptimeBody(i.toRef()).?;
            if (inner.len != 1 and !(inner.len == 2 and generic.captureSlot(p.zir, inner[0]) != null and try p.result(inner) == inner[0].toRef())) return error.UnsupportedExpression;
        },
        .bit_not, .clz, .ctz, .pop_count, .typeof_builtin => {},
        .shl, .shr, .shl_sat, .shl_exact, .shr_exact, .typeof_log2_int_type, .as_shift_operand => {},
        .bool_br_and, .bool_br_or, .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte => {},
        .add, .sub, .mul, .addwrap, .subwrap, .mulwrap, .add_sat, .sub_sat, .mul_sat, .bit_and, .bit_or, .xor, .div, .div_exact, .div_ceil, .div_floor, .div_trunc, .mod_rem, .mod, .rem => {},
        .size_of, .align_of, .bit_size_of, .offset_of, .bit_offset_of, .str, .array_type, .array_type_sentinel, .vector_type, .int_type, .ptr_type, .optional_type => {},
        else => return error.UnsupportedExpression,
    };
    if (receiver) |obj| {
        const call = result_ref.toIndex() orelse return error.UnsupportedExpression;
        if (p.tag(call) != .field_call or p.zir.extraData(Inst.FieldCall, p.data(call).pl_node.payload_index).data.obj_ptr != obj) return error.UnsupportedExpression;
    }
    return result_ref;
}

pub fn pointerSizeParameter(p: *const Program, param: generic.Parameter) bool {
    if (!param.is_comptime or param.ty != .ref) return false;
    return p.pointerSizeType(param.ty.ref);
}

fn vaListType(p: *const Program, ref: Inst.Ref) bool {
    var scratch: [2][]const u8 = undefined;
    const path = names.read(&p.zir, ref, null, &scratch) catch return false;
    return path.fields.len == 2 and std.mem.eql(u8, path.fields[1], "VaList") and
        (std.mem.eql(u8, path.fields[0], "builtin") or std.mem.eql(u8, path.fields[0], "lang")) and
        p.stdNamespace(path.start);
}

pub fn pointerSizeType(p: *const Program, ref: Inst.Ref) bool {
    var scratch: [4][]const u8 = undefined;
    const path = names.read(&p.zir, ref, null, &scratch) catch return false;
    if (path.fields.len != 4) return false;
    for (path.fields, [_][]const u8{ "builtin", "Type", "Pointer", "Size" }) |field, expected| {
        if (!std.mem.eql(u8, field, expected)) return false;
    }
    return p.stdNamespace(path.start);
}

pub fn stdNamespace(p: *const Program, start: @FieldType(names.Path, "start")) bool {
    return switch (start) {
        .import => |name| std.mem.eql(u8, name, "std") or (p.std_root_sibling and std.mem.eql(u8, name, "std.zig")),
        .decl => |name| p.isImport(name, "std") or (p.std_root_sibling and p.isImport(name, "std.zig")),
    };
}

/// The type operand of a field default that calls `std.mem.zeroes`.
pub fn zeroesArgument(p: *const Program, body: []const Inst.Index) !?[]const Inst.Index {
    if (body.len != 5 or p.tag(body[0]) != .decl_ref or p.tag(body[1]) != .field_ptr or p.tag(body[2]) != .dbg_stmt) return null;
    if (p.tag(body[3]) != .field_call or try p.result(body) != body[3].toRef()) return null;
    const extra = p.zir.extraData(Inst.FieldCall, p.data(body[3]).pl_node.payload_index);
    if (extra.data.flags.args_len != 1 or !std.mem.eql(u8, p.zir.nullTerminatedString(extra.data.field_name_start), "zeroes")) return null;
    var scratch: [1][]const u8 = undefined;
    const path = names.read(&p.zir, extra.data.obj_ptr, null, &scratch) catch return null;
    if (!p.stdNamespace(path.start) or path.fields.len != 1 or !std.mem.eql(u8, path.fields[0], "mem")) return null;
    return p.zir.bodySlice(extra.end + 1, p.zir.extra[extra.end] - 1);
}

pub fn cpuParameter(p: *const Program, param: generic.Parameter) bool {
    return param.ty == .ref and p.cpuType(param.ty.ref);
}

fn cpuType(p: *const Program, ref: Inst.Ref) bool {
    const value = p.unalias(ref, null) catch return false;
    if (p.tag(value.toIndex() orelse return false) != .field_ptr_load) return false;
    var scratch: [2][]const u8 = undefined;
    const path = names.read(&p.zir, value, null, &scratch) catch return false;
    if (path.fields.len != 2 or !std.mem.eql(u8, path.fields[0], "Target") or !std.mem.eql(u8, path.fields[1], "Cpu")) return false;
    return p.stdNamespace(path.start);
}

pub fn isBuiltin(p: *const Program, name: []const u8) bool {
    return p.isImport(name, "builtin");
}

pub fn builtinNamespace(p: *const Program, start: @FieldType(names.Path, "start")) bool {
    return switch (start) {
        .import => |path| std.mem.eql(u8, path, "builtin"),
        .decl => |name| p.isBuiltin(name),
    };
}

// Namespace and scalar reads replay from the original path on every edit.
// In a function body, record the declarations used to fold a target query.
pub const alias_limit = 64;

pub fn unalias(p: *const Program, operand: Inst.Ref, aliases: ?*std.ArrayList(usize)) !Inst.Ref {
    var ref = operand;
    for (0..alias_limit) |_| {
        const i = ref.toIndex() orelse return ref;
        if (p.tag(i) != .decl_val and p.tag(i) != .decl_ref) return ref;
        const index = p.decls.getIndex(p.data(i).str_tok.get(p.zir)) orelse return error.UnknownNamespace;
        const decl = p.decls.values()[index];
        // A section can itself depend on this alias. Only plain constants
        // may participate, so never recurse into section resolution here.
        if (decl.linksection_body != null) return error.UnsupportedDeclaration;
        try p.checkAttributes(decl);
        if (decl.type_body != null) return error.UnsupportedExpression;
        ref = (try p.scalarInit(decl, null)).operand;
        // A receiver can start with an address. An address in the
        // initializer itself makes the alias a pointer, not its pointee.
        if (ref.toIndex()) |init| switch (p.tag(init)) {
            .decl_ref, .field_ptr, .ref => return error.UnsupportedExpression,
            else => {},
        };
        if (aliases) |list| list.appendBounded(index) catch return error.NameTooDeep;
    }
    return error.NameTooDeep;
}

pub fn targetFieldNamespace(p: *const Program, operand: Inst.Ref, member: []const u8, scope: ?names.Container, aliases: ?*std.ArrayList(usize)) !?@FieldType(names.Path, "start") {
    var scratch: [2][]const u8 = undefined;
    // Only the initial name belongs to the use site. File aliases resolve
    // their own initializers without inheriting the caller's container.
    if (scope != null) {
        const receiver = names.read(&p.zir, operand, null, &scratch) catch return null;
        if (receiver.start == .decl and try names.lookup(&p.zir, &p.decls, scope, receiver.start.decl) != .file) return null;
    }
    const value = p.unalias(operand, aliases) catch return null;
    const path = names.read(&p.zir, value, null, &scratch) catch return null;
    if (path.fields.len == 0 or !std.mem.eql(u8, path.fields[path.fields.len - 1], member)) return null;
    if (path.fields.len == 2 and !std.mem.eql(u8, path.fields[0], "target")) return null;
    if (p.builtinNamespace(path.start)) return path.start;
    // A declaration can split the path at the target projection.
    if (path.fields.len != 1) return null;
    const field = p.zir.extraData(Inst.Field, p.data(value.toIndex().?).pl_node.payload_index).data;
    const owner = p.unalias(field.lhs, aliases) catch return null;
    const target = names.read(&p.zir, owner, null, &scratch) catch return null;
    if (target.fields.len != 1 or !std.mem.eql(u8, target.fields[0], "target")) return null;
    return if (p.builtinNamespace(target.start)) target.start else null;
}

/// A contextual SemanticVersion literal. Check every argument instruction
/// before using the fields, including those outside the initializer itself.
pub fn versionArgument(p: *const Program, call: Inst.Index, body: []const Inst.Index, aliases: ?*std.ArrayList(usize)) !std.SemanticVersion {
    const init = (try p.scalarBody(body)).toIndex() orelse return error.UnsupportedExpression;
    var fields: [3]aggregate.InitField = undefined;
    const literal = try aggregate.structInit(&p.zir, init, &fields);
    if (literal.fields.len != fields.len or literal.ty != call.toRef()) return error.TypeMismatch;
    var version: std.SemanticVersion = .{ .major = 0, .minor = 0, .patch = 0 };
    inline for (.{ "major", "minor", "patch" }) |name| {
        for (literal.fields) |field| {
            if (!std.mem.eql(u8, field.name, name)) continue;
            @field(version, name) = std.math.cast(usize, try p.integer(try p.unalias(field.operand, aliases))) orelse return error.OutOfRange;
            break;
        } else return error.MissingMember;
    }
    return version;
}

pub const VersionPredicate = struct { param: Inst.Ref, block: Inst.Index, body: []const Inst.Index };

pub fn versionPredicate(p: *const Program, decl: Decl) !VersionPredicate {
    const info = p.inlineBody(decl) orelse return error.UnsupportedExpression;
    if (info.total_params_len != 1 or info.ret_ty_ref != .bool_type or p.tag(info.param_body[0]) != .param_comptime) return error.UnsupportedSignature;
    const param = p.zir.extraData(Inst.Param, p.data(info.param_body[0]).pl_tok.payload_index);
    const ty = try p.scalarBody(p.zir.bodySlice(param.end, param.data.type.body_len));
    var fields: [1][]const u8 = undefined;
    const arg = try names.read(&p.zir, ty, null, &fields);
    if (!p.stdNamespace(arg.start) or arg.fields.len != 1 or !std.mem.eql(u8, arg.fields[0], "SemanticVersion")) return error.UnsupportedSignature;
    const ret = info.body[info.body.len - 1];
    if (p.tag(ret) != .ret_node) return error.UnsupportedExpression;
    const value = p.data(ret).un_node.operand;
    const body = p.comptimeBody(value) orelse return error.UnsupportedExpression;
    for (info.body[0 .. info.body.len - 1]) |inst| {
        if (inst.toRef() == value) continue;
        switch (p.tag(inst)) {
            .dbg_stmt, .restore_err_ret_index_fn_entry, .ref => {},
            else => return error.UnsupportedExpression,
        }
    }
    return .{ .param = info.param_body[0].toRef(), .block = value.toIndex().?, .body = body };
}

/// Follow the data flow from the target's version range to a switch on
/// SemanticVersion.order. The source determines the answer for each order.
pub fn versionResult(p: *const Program, arm: []const Inst.Index, param: Inst.Ref, actual: std.SemanticVersion, minimum: std.SemanticVersion) !Inst.Ref {
    const result_ref = try p.result(arm);
    const choice = result_ref.toIndex() orelse return p.scalarBody(arm);
    if (p.tag(choice) != .switch_block) return p.scalarBody(arm);
    const block = p.zir.getSwitchBlock(choice);
    if (block.has_continue or switch_cases.hasCapture(block)) return error.UnsupportedExpression;
    var receiver = block.main_operand;
    var calls: [3]Inst.Index = undefined;
    for (&calls, [_][]const u8{ "order", "gnuLibCVersion", "versionRange" }, 0..) |*step, name, n| {
        step.* = receiver.toIndex() orelse return error.UnsupportedExpression;
        if (p.tag(step.*) != .field_call) return error.UnsupportedExpression;
        const call = p.zir.extraData(Inst.FieldCall, p.data(step.*).pl_node.payload_index);
        if (call.data.flags.args_len != @intFromBool(n == 0) or !std.mem.eql(u8, p.zir.nullTerminatedString(call.data.field_name_start), name)) return error.UnsupportedExpression;
        if (n == 0 and try p.scalarBody(p.argumentBody(call.end, 1, 0)) != param) return error.UnsupportedExpression;
        receiver = call.data.obj_ptr;
        if (n == 2) break;
        const ptr = receiver.toIndex() orelse return error.UnsupportedExpression;
        if (p.tag(ptr) != .ref) return error.UnsupportedExpression;
        receiver = p.data(ptr).un_tok.operand;
        if (n == 0) {
            const unwrap = receiver.toIndex() orelse return error.UnsupportedExpression;
            if (p.tag(unwrap) != .optional_payload_safe) return error.UnsupportedExpression;
            receiver = p.data(unwrap).un_node.operand;
        }
    }
    if (try p.targetFieldNamespace(receiver, "os", null, null) == null) return error.UnsupportedExpression;
    for (arm[0 .. arm.len - 1]) |inst| switch (p.tag(inst)) {
        .decl_ref, .import, .field_ptr, .ref, .dbg_stmt, .optional_payload_safe, .validate_const, .save_err_ret_index => {},
        .field_call => if (std.mem.findScalar(Inst.Index, &calls, inst) == null) return error.UnsupportedExpression,
        .switch_block => if (inst != choice) return error.UnsupportedExpression,
        else => return error.UnsupportedExpression,
    };
    const selected = (try switch_cases.selectEnum(p.zir, block, actual.order(minimum))).body;
    if (try p.breakTarget(selected[selected.len - 1]) != choice) return error.UnsupportedExpression;
    return p.scalarBody(selected);
}

pub fn osVersion(p: *const Program, ref: Inst.Ref, range: std.SemanticVersion.Range) !?bool {
    const i = ref.toIndex() orelse return error.UnsupportedExpression;
    if (p.tag(i) != .field_call) return error.UnsupportedExpression;
    const call = p.zir.extraData(Inst.FieldCall, p.data(i).pl_node.payload_index);
    if (call.data.flags.args_len != 2 or !std.mem.eql(u8, p.zir.nullTerminatedString(call.data.field_name_start), "isAtLeast")) return error.UnsupportedExpression;
    var scratch: [2][]const u8 = undefined;
    const path = try names.read(&p.zir, try p.unalias(call.data.obj_ptr, null), null, &scratch);
    if (!p.builtinNamespace(path.start) or path.fields.len == 0 or !std.mem.eql(u8, path.fields[path.fields.len - 1], "os")) return error.UnsupportedExpression;
    if (path.fields.len == 2 and !std.mem.eql(u8, path.fields[0], "target")) return error.UnsupportedExpression;
    const end = p.zir.extra[call.end];
    const literal = try p.scalarBody(p.zir.bodySlice(call.end + 2, end - 2));
    const os = std.meta.stringToEnum(std.Target.Os.Tag, try CpuQuery.literal(p, literal)) orelse return error.InvalidBackendMember;
    switch (os.versionRangeTag()) {
        .linux, .semver, .hurd => {},
        else => return error.UnsupportedExpression,
    }
    const version = try p.versionArgument(i, p.zir.bodySlice(call.end + end, p.zir.extra[call.end + 1] - end), null);
    return if (os == .linux) range.isAtLeast(version) else false;
}

pub const CpuQuery = struct {
    receiver: Inst.Ref,
    method: enum { has, hasAll, hasAny },
    start: usize,

    fn literal(p: *const Program, ref: Inst.Ref) ![]const u8 {
        const i = ref.toIndex() orelse return error.UnsupportedExpression;
        if (p.tag(i) != .decl_literal) return error.UnsupportedExpression;
        const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
        return p.zir.nullTerminatedString(field.field_name_start);
    }

    pub fn resolve(q: CpuQuery, p: *const Program, cpu: *const std.Target.Cpu) !bool {
        var buf: [max_parameters]Inst.Ref = undefined;
        const args = try p.arguments(q.start, 2, &buf);
        const family = std.meta.stringToEnum(std.Target.Cpu.Arch.Family, try literal(p, args[0])) orelse return error.InvalidBackendMember;
        if (q.method == .has) return backend.cpuFeature(cpu, family, try literal(p, args[1]));
        const all = q.method == .hasAll;
        var present = all and family == cpu.arch.family();
        if (try p.emptyReference(p.argumentBody(q.start, 2, 1))) return present;
        const list = args[1].toIndex() orelse return error.UnsupportedExpression;
        if (p.tag(list) != .array_init_ref) return error.UnsupportedExpression;
        const array = try aggregate.arrayInit(&p.zir, list);
        if (p.tag(array.ty.toIndex() orelse return error.UnsupportedExpression) != .validate_array_init_ref_ty) return error.UnsupportedExpression;
        // Check every member even after the reduction is decided.
        for (array.operands) |item| {
            const enabled = try backend.cpuFeature(cpu, family, try literal(p, item));
            if (enabled != all) present = !all;
        }
        return present;
    }
};

pub fn cpuQuery(p: *const Program, i: Inst.Index) ?CpuQuery {
    if (p.tag(i) != .field_call) return null;
    const call = p.zir.extraData(Inst.FieldCall, p.data(i).pl_node.payload_index);
    if (call.data.flags.args_len != 2) return null;
    const method = p.zir.nullTerminatedString(call.data.field_name_start);
    return .{
        .receiver = call.data.obj_ptr,
        .method = std.meta.stringToEnum(@FieldType(CpuQuery, "method"), method) orelse return null,
        .start = call.end,
    };
}

pub fn fileCpuQuery(p: *const Program, i: Inst.Index, scope: ?names.Container) !?CpuQuery {
    const query = p.cpuQuery(i) orelse return null;
    if (try p.targetFieldNamespace(query.receiver, "cpu", scope, null) == null) return null;
    return query;
}

pub fn platformOperand(p: *const Program, platform: ?backend.Platform, subject: Inst.Ref, aliases: ?*std.ArrayList(usize)) !?backend.Operand {
    var ref = try p.unalias(subject, aliases);
    if (p.comptimeBody(ref)) |body| {
        // Only unwrap a bare platform query. Other comptime work must run.
        ref = try p.result(body);
        if (body.len < 2 or body[body.len - 2].toRef() != ref or p.tag(body[body.len - 2]) != .field_call) return null;
        for (body[0 .. body.len - 2]) |step| switch (p.tag(step)) {
            .decl_ref, .decl_val, .import, .ref, .field_ptr, .dbg_stmt => {},
            else => return null,
        };
    }
    const operand = backend.readEnum(&p.zir, ref, platform) orelse blk: {
        const i = ref.toIndex() orelse return null;
        if (p.tag(i) != .field_call) return null;
        const call = p.zir.extraData(Inst.FieldCall, p.data(i).pl_node.payload_index).data;
        if (call.flags.args_len != 0 or !std.mem.eql(u8, p.zir.nullTerminatedString(call.field_name_start), "endian")) return null;
        const receiver = try p.unalias(call.obj_ptr, aliases);
        const cpu = backend.readEnum(&p.zir, receiver, platform) orelse return null;
        if (cpu.field != .arch) return null;
        break :blk backend.Operand{ .namespace = cpu.namespace, .field = .{ .endian = cpu.field.arch.endian() } };
    };
    return if (p.builtinNamespace(operand.namespace)) operand else null;
}

fn targetPath(p: *const Program, ref: Inst.Ref, expected: []const []const u8) bool {
    var fields: [3][]const u8 = undefined;
    const path = names.read(&p.zir, ref, null, &fields) catch return false;
    if (!p.stdNamespace(path.start) or path.fields.len != expected.len + 1 or !std.mem.eql(u8, path.fields[0], "Target")) return false;
    for (path.fields[1..], expected) |field, name| if (!std.mem.eql(u8, field, name)) return false;
    return true;
}

fn boolExit(p: *const Program, body: []const Inst.Index, owner: Inst.Index) !?bool {
    if (body.len != 2 or p.tag(body[0]) != .as_node or p.tag(body[1]) != .@"break" or
        try p.breakTarget(body[1]) != owner or try p.result(body) != body[0].toRef()) return null;
    const cast = p.zir.extraData(Inst.As, p.data(body[0]).pl_node.payload_index).data;
    const dest = cast.dest_type.toIndex() orelse return null;
    if (p.tag(dest) != .declaration) return null;
    const annotation = p.zir.getDeclaration(dest).type_body orelse return null;
    if (annotation.len != 1 or try p.result(annotation) != .bool_type) return null;
    return switch (cast.operand) {
        .bool_true => true,
        .bool_false => false,
        else => null,
    };
}

// Fold a search over a target-selected enum slice without materializing
// the array. Validate every literal, even those after the first match.
pub fn targetMembership(p: *const Program, platform: backend.Platform, owner: Inst.Index, baseline: Ast.Node.Index, statements: []const Ast.Node.Index) !?bool {
    if (statements.len != 3 or p.tree.fullVarDecl(statements[0]) == null) return null;
    const syntax = p.tree.fullFor(statements[1]) orelse return null;
    if (syntax.ast.inputs.len != 1 or syntax.ast.else_expr != .none) return null;
    const body = p.blockBody(owner);
    if (body.len < 10) return null;
    const tail = body[body.len - 10 ..];
    const tags = [_]Inst.Tag{ .switch_block, .validate_const, .save_err_ret_index, .alloc, .store_node, .for_len, .loop, .ensure_result_used, .as_node, .@"break" };
    for (tail, tags) |i, expected| if (p.tag(i) != expected) return null;
    const fallback = try p.boolExit(tail[8..], owner) orelse return null;
    if (!iteration.isCounter(p.zir, p.storeOperands(tail[4]))) return null;
    var buf: [2]Ast.Node.Index = undefined;
    var inputs: [1]iteration.Input = undefined;
    const loop = iteration.decode(p.tree, p.zir, syntax, baseline, tail[6], &buf, &inputs) catch return null;
    const input = inputs[0];
    if (input.source != .element or input.source.element.by_ref or input.source.element.iterable != tail[0].toRef()) return null;
    if (loop.body.len != 3 or p.tag(loop.body[0]) != .block or p.tag(loop.body[1]) != .ensure_result_used or
        p.tag(loop.body[2]) != .extended or p.data(loop.body[2]).extended.opcode != .dbg_empty_stmt) return null;
    const guard = loop.body[0];
    const branch = p.conditional(guard) catch return null;
    if (branch.no.len != 1 or try p.voidTarget(branch.no[0]) != guard) return null;
    const hit = try p.boolExit(branch.yes, owner) orelse return null;
    const cmp = branch.condition.toIndex() orelse return null;
    if (p.tag(cmp) != .cmp_eq) return null;
    try p.checkSelector(p.blockBody(guard), cmp);
    const pair = p.storeOperands(cmp);
    const needle = if (pair.rhs == input.capture) pair.lhs else if (pair.lhs == input.capture) pair.rhs else return null;
    const key = try p.platformOperand(platform, needle, null) orelse return null;
    var slice: ?pointer.Type = null;
    for (body[0 .. body.len - tail.len]) |i| switch (p.tag(i)) {
        .decl_ref, .field_ptr, .field_ptr_load, .dbg_stmt => {},
        .ptr_type => if (slice == null) {
            slice = try pointer.decode(&p.zir, i.toRef());
        } else return null,
        else => return null,
    };
    const ty = slice orelse return null;
    if (ty.passing != .slice) return null;
    switch (key.field) {
        .arch => if (!p.targetPath(ty.elem, &.{ "Cpu", "Arch" })) return null,
        .os => if (!p.targetPath(ty.elem, &.{ "Os", "Tag" })) return null,
        else => return null,
    }
    const arm = try p.targetArm(platform, tail[0]);
    if (arm.len < 3 or try p.breakTarget(arm[arm.len - 1]) != tail[0]) return null;
    const cast_idx = arm[arm.len - 2];
    if (p.tag(cast_idx) != .as_node or try p.result(arm) != cast_idx.toRef()) return null;
    const cast = p.zir.extraData(Inst.As, p.data(cast_idx).pl_node.payload_index).data;
    for (arm[0 .. arm.len - 2]) |i| switch (p.tag(i)) {
        .validate_ref_ty, .validate_array_init_ref_ty, .array_init_elem_type, .decl_literal, .array_init_ref => {},
        else => return null,
    };
    const items = try aggregate.referenceOperands(&p.zir, cast.operand.toIndex() orelse return null) orelse return null;
    var found = false;
    for (items) |item| {
        const name = try CpuQuery.literal(p, item);
        const matches = switch (key.field) {
            inline .arch, .os => |value| value == (std.meta.stringToEnum(@TypeOf(value), name) orelse return error.InvalidBackendMember),
            else => unreachable,
        };
        found = found or matches;
    }
    return if (found) hit else fallback;
}

// A type selector may take the target enums as parameters. Follow only a
// pure return-switch chain, leaving the chosen import in its defining file.
pub fn targetTypeCall(p: *const Program, platform: backend.Platform, body: []const Inst.Index) !?struct { body: []const Inst.Index, ref: Inst.Ref } {
    const call = generic.directCall(p.zir, body[0 .. body.len - 1], try p.result(body), &.{}) catch return null;
    const decl = p.decls.get(call.name) orelse return null;
    if (!p.isFunctionDecl(decl) or decl.linkage != .normal or call.count == 0 or call.count > 2) return null;
    const func = (try p.result(decl.value_body orelse return null)).toIndex() orelse return null;
    if (p.tag(func) != .func) return null;
    const info = p.zir.getFnInfo(func);
    const b = info.body;
    if (info.ret_ty_ref != .type_type or info.total_params_len != call.count or b.len < 4 or p.tag(b[b.len - 1]) != .ret_node) return null;
    var root = p.data(b[b.len - 1]).un_node.operand.toIndex() orelse return null;
    if (p.tag(root) != .switch_block) return null;
    try p.checkDecl(decl);
    var args: [2]backend.Operand = undefined;
    for (info.param_body[0..call.count], 0..) |param, n| {
        if (p.tag(param) != .param) return null;
        const arg = call.argument(p.zir, n);
        const operand = p.platformOperand(platform, try p.scalarBody(arg), null) catch return null;
        args[n] = operand orelse return null;
        const ty = try p.parameterType(param);
        switch (args[n].field) {
            .os => if (!p.targetPath(ty, &.{ "Os", "Tag" })) return null,
            .arch => if (!p.targetPath(ty, &.{ "Cpu", "Arch" })) return null,
            else => return null,
        }
    }
    const subject = p.zir.getSwitchBlock(root).main_operand.toIndex() orelse return null;
    for (b[0 .. b.len - 1]) |i| switch (p.tag(i)) {
        .dbg_stmt, .restore_err_ret_index_fn_entry, .restore_err_ret_index_unconditional, .decl_ref, .field_ptr => {},
        .field_call => if (i != subject) return null,
        .switch_block => if (i != root) return null,
        else => return null,
    };
    for (0..64) |_| {
        const block = p.zir.getSwitchBlock(root);
        if (block.has_continue or switch_cases.hasCapture(block)) return null;
        const key = block.main_operand.toIndex() orelse return null;
        const arm = if (std.mem.findScalar(Inst.Index, info.param_body[0..call.count], key)) |slot|
            try switch_cases.selectEnumField(p.zir, block, args[slot].field)
        else blk: {
            if (key != subject or p.tag(key) != .field_call) return null;
            const method = p.zir.extraData(Inst.FieldCall, p.data(key).pl_node.payload_index);
            if (method.data.flags.args_len != 2 or !p.targetPath(method.data.obj_ptr, &.{"ObjectFormat"}) or
                !std.mem.eql(u8, p.zir.nullTerminatedString(method.data.field_name_start), "default")) return null;
            const inner: generic.Call = .{ .name = "default", .inst = key, .start = method.end, .count = 2, .params = &.{} };
            var inputs: [2]backend.Operand = undefined;
            for (&inputs, 0..) |*input, n| {
                const arg = inner.argument(p.zir, n);
                if (arg.len != 1) return null;
                const param = (try generic.operand(p.zir, key, arg[0])).toIndex() orelse return null;
                input.* = args[std.mem.findScalar(Inst.Index, info.param_body[0..call.count], param) orelse return null];
            }
            if (inputs[0].field != .os or inputs[1].field != .arch) return error.TypeMismatch;
            break :blk try switch_cases.selectEnum(p.zir, block, std.Target.ObjectFormat.default(inputs[0].field.os, inputs[1].field.arch));
        };
        var selected = arm.body;
        while (selected.len > 1 and p.tag(selected[0]) == .dbg_stmt) selected = selected[1..];
        if (try p.breakTarget(selected[selected.len - 1]) != root) return null;
        var result_ref = try p.result(selected);
        var steps = selected[0 .. selected.len - 1];
        if (result_ref.toIndex()) |i| if (p.tag(i) == .as_node) {
            if (steps.len == 0 or steps[steps.len - 1] != i) return null;
            const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
            if (cast.dest_type != .type_type) return null;
            result_ref = cast.operand;
            steps = steps[0 .. steps.len - 1];
        };
        if (steps.len == 0 and result_ref == .void_type) return .{ .body = selected, .ref = result_ref };
        if (steps.len != 1 or result_ref != steps[0].toRef()) return null;
        root = selected[0];
        if (p.tag(root) == .import) return .{ .body = selected, .ref = result_ref };
        if (p.tag(root) != .switch_block) return null;
    }
    return error.ExpressionTooDeep;
}

// Resolve the tag in the constant's file and the prongs in the switch's file.
pub fn constantEnumArm(p: *const Program, arena: Allocator, platform: backend.Platform, i: Inst.Index, source: *const Program, decl: Decl) !?[]const Inst.Index {
    const block = p.zir.getSwitchBlock(i);
    const ty = decl.type_body orelse return null;
    const init = decl.value_body orelse return null;
    if (decl.kind != .@"const" or decl.linkage != .normal or decl.linksection_body != null or ty.len != 2 or try source.result(ty) != ty[0].toRef()) return null;
    const inner = (try source.result(init)).toIndex() orelse return null;
    if (source.tag(inner) != .switch_block and source.tag(inner) != .decl_literal) return null;
    try source.checkAttributes(decl);
    const owner = try source.enumDecl(ty[0].toRef());
    var e = try enum_decl.read(&source.zir, owner.inst);
    if (e.has_checks or block.has_continue or switch_cases.hasCapture(block)) return error.UnsupportedExpression;
    if (e.tag_body) |tag_body| {
        const backing = source.typeValue(try enum_decl.result(&source.zir, tag_body));
        var tags = enum_tags.Assignment.init(try backing.integer(), @intCast(e.fields.names.len));
        const values = try arena.alloc(Int.Literal, e.fields.names.len);
        for (values) |*value| {
            const item = e.fields.next().?;
            value.* = try tags.assign(if (item.value_body) |v| try source.integer(try enum_decl.result(&source.zir, v)) else null);
        }
        if (try tags.finish(arena, values, e.nonexhaustive)) |problem| return switch (problem) {
            .overflow => error.OutOfRange,
            .duplicate => error.DuplicateEnumTag,
            .no_holes => error.InvalidEnumTag,
        };
    }
    const body = try source.selectedSwitch(init, platform);
    if (body.len != 2 or source.tag(body[0]) != .decl_literal or try source.result(body) != body[0].toRef()) return error.UnsupportedExpression;
    const field = source.zir.extraData(Inst.Field, source.data(body[0]).pl_node.payload_index).data;
    const member = source.zir.nullTerminatedString(field.field_name_start);
    const selected = try p.selectCapturedEnum(arena, block, source, owner.inst, member) orelse return error.UnsupportedExpression;
    return selected.body;
}

pub fn targetArm(p: *const Program, platform: ?backend.Platform, i: Inst.Index) ![]const Inst.Index {
    const block = p.zir.getSwitchBlock(i);
    if (block.main_operand.toIndex()) |inst| switch (p.tag(inst)) {
        .size_of, .bit_size_of => {
            const key = try Signature.dimension(&.{}, p, &.{}, block.main_operand, 0);
            return switch_cases.selectInteger(p.zir, i, block, key);
        },
        else => {},
    };
    const operand = try p.platformOperand(platform, block.main_operand, null) orelse return error.UnsupportedExpression;
    return (try switch_cases.selectEnumField(p.zir, block, operand.field)).body;
}

pub fn stdPath(p: *const Program, ref: Inst.Ref, expected: []const []const u8) bool {
    var fields: [names.max_fields][]const u8 = undefined;
    const path = names.read(&p.zir, ref, null, &fields) catch return false;
    if (!p.stdNamespace(path.start) or path.fields.len != expected.len) return false;
    for (path.fields, expected) |field, name| if (!std.mem.eql(u8, field, name)) return false;
    return true;
}

fn targetEnumType(p: *const Program, ref: Inst.Ref, operand: backend.Operand) bool {
    return switch (operand.field) {
        .os => p.stdPath(ref, &.{ "Target", "Os", "Tag" }),
        .arch => p.stdPath(ref, &.{ "Target", "Cpu", "Arch" }),
        else => false,
    };
}

// A contextual &.{ ... } is fully typed before the first iteration, even
// when the loop exits on its first element. Other switch arms stay lazy.
pub fn targetListContains(p: *const Program, search: TargetSearch, arm: []const Inst.Index, needle: backend.Operand) !bool {
    const ty = search.ty;
    const slice = try pointer.decode(&p.zir, ty) orelse return error.UnsupportedExpression;
    if (slice.passing != .slice or !p.targetEnumType(try p.unalias(slice.elem, null), needle)) return error.TypeMismatch;
    if (arm.len < 4 or try p.breakTarget(arm[arm.len - 1]) != search.sw) return error.UnsupportedExpression;
    const cast = arm[arm.len - 2];
    if (p.tag(cast) != .as_node or try p.result(arm) != cast.toRef()) return error.UnsupportedExpression;
    const as = p.zir.extraData(Inst.As, p.data(cast).pl_node.payload_index).data;
    if (as.dest_type != ty or as.operand != arm[arm.len - 3].toRef()) return error.UnsupportedExpression;
    const items = try aggregate.referenceOperands(&p.zir, arm[arm.len - 3]) orelse return error.UnsupportedExpression;
    if (p.tag(arm[0]) != .validate_ref_ty or p.data(arm[0]).un_tok.operand != ty) return error.UnsupportedExpression;
    if (items.len == 0) return if (arm.len == 4) false else error.UnsupportedExpression;
    if (arm.len != 5 + items.len * 2 or p.tag(arm[1]) != .validate_array_init_ref_ty) return error.UnsupportedExpression;
    var found = false;
    for (items, 0..) |item, n| {
        const elem = arm[2 + n * 2];
        if (p.tag(elem) != .array_init_elem_type or item != arm[3 + n * 2].toRef()) return error.UnsupportedExpression;
        const name = try CpuQuery.literal(p, item);
        const cmp: backend.Comparison = .{ .namespace = needle.namespace, .kind = .{ .member = .{ .field = needle.field, .name = name, .unequal = false } } };
        if ((try cmp.resolve(.builtin)).?) found = true;
    }
    return found;
}

pub const TargetSearch = struct {
    ty: Inst.Ref,
    sw: Inst.Index,
    subject: Inst.Ref,
    found: []const Inst.Index,
    exhausted: []const Inst.Index,
};

// Recognize a single for over a switch-selected slice with a guarded
// labeled exit. The ordinary loop decoder checks the induction and capture.
pub fn targetSearch(p: *const Program, baseline: Ast.Node.Index, outer: Inst.Index, body: []const Inst.Index, statements: []const Ast.Node.Index) !?TargetSearch {
    if (statements.len != 3 or body.len < 12) return null;
    const syntax = p.tree.fullFor(statements[1]) orelse return null;
    const tail = body[body.len - 10 ..];
    const sw = tail[0];
    const loop = tail[6];
    if (p.tag(sw) != .switch_block or p.tag(loop) != .loop or syntax.ast.inputs.len != 1 or syntax.ast.else_expr != .none) return null;
    if (p.tag(tail[1]) != .validate_const or p.data(tail[1]).un_node.operand != sw.toRef() or
        p.tag(tail[2]) != .save_err_ret_index or p.tag(tail[3]) != .alloc or p.tag(tail[4]) != .store_node or p.tag(tail[5]) != .for_len or
        p.tag(tail[7]) != .ensure_result_used or p.data(tail[7]).un_node.operand != loop.toRef()) return error.UnsupportedExpression;
    const init = p.storeOperands(tail[4]);
    if (init.lhs != tail[3].toRef() or init.rhs != .zero_usize) return error.UnsupportedExpression;
    var ty: Inst.Ref = .none;
    for (body[0 .. body.len - tail.len]) |step| switch (p.tag(step)) {
        .decl_ref, .decl_val, .field_ptr, .field_ptr_load, .dbg_stmt, .import, .ref => {},
        .ptr_type => if (ty == .none) {
            ty = step.toRef();
        } else return error.UnsupportedExpression,
        else => return error.UnsupportedExpression,
    };
    if (ty == .none) return null;
    var buf: [2]Ast.Node.Index = undefined;
    var inputs: [1]iteration.Input = undefined;
    const each = try iteration.decode(p.tree, p.zir, syntax, baseline, loop, &buf, &inputs);
    const input = inputs[0];
    if (input.source != .element or input.source.element.iterable != sw.toRef() or input.source.element.by_ref or input.capture == .none) return error.UnsupportedExpression;
    const steps = each.body;
    if (steps.len == 3 and (p.tag(steps[2]) != .extended or p.data(steps[2]).extended.opcode != .dbg_empty_stmt)) return error.UnsupportedExpression;
    if ((steps.len != 2 and steps.len != 3) or p.tag(steps[0]) != .block or p.tag(steps[1]) != .ensure_result_used or p.data(steps[1]).un_node.operand != steps[0].toRef()) return error.UnsupportedExpression;
    const cond = try iteration.Branch.read(p.zir, steps[0]);
    if (cond.no.len != 1 or try p.voidTarget(cond.no[0]) != steps[0] or try p.breakTarget(cond.yes[cond.yes.len - 1]) != outer) return error.UnsupportedExpression;
    const eq = cond.condition.toIndex() orelse return error.UnsupportedExpression;
    if (p.tag(eq) != .cmp_eq) return error.UnsupportedExpression;
    try p.checkSelector(p.blockBody(steps[0]), eq);
    const bin = p.storeOperands(eq);
    const subject = if (bin.lhs == input.capture) bin.rhs else if (bin.rhs == input.capture) bin.lhs else return error.UnsupportedExpression;
    return .{ .ty = ty, .sw = sw, .subject = subject, .found = cond.yes, .exhausted = tail[8..] };
}

fn targetFormat(p: *const Program, subject: Inst.Index, params: []const Inst.Index, args: [2]backend.Operand) ?std.Target.ObjectFormat {
    if (p.tag(subject) != .field_call or args[0].field != .os or args[1].field != .arch) return null;
    const method = p.zir.extraData(Inst.FieldCall, p.data(subject).pl_node.payload_index);
    const name = p.zir.nullTerminatedString(method.data.field_name_start);
    if (method.data.flags.args_len != 2 or !std.mem.eql(u8, name, "default") or
        !p.stdPath(method.data.obj_ptr, &.{ "Target", "ObjectFormat" })) return null;
    const inner: generic.Call = .{ .inst = subject, .name = name, .start = method.end, .count = 2, .params = params };
    for (params, 0..) |param, n| {
        const arg = inner.argument(p.zir, n);
        if (arg.len != 1 or (generic.operand(p.zir, subject, arg[0]) catch return null) != param.toRef()) return null;
    }
    return .default(args[0].field.os, args[1].field.arch);
}

// A type function can select a namespace before Sema has a signature.
// Bind target arguments by parameter identity and inspect only the chosen arm.
pub fn targetTypeBody(p: *const Program, platform: backend.Platform, steps: []const Inst.Index, result_ref: Inst.Ref) ?struct { body: []const Inst.Index, ref: Inst.Ref } {
    const call = generic.directCall(p.zir, steps, result_ref, &.{}) catch return null;
    if (call.count != 2) return null;
    const decl = p.decls.get(call.name) orelse return null;
    if (decl.linkage != .normal or p.tree.nodeTag(decl.src_node) != .fn_decl) return null;
    p.checkDecl(decl) catch return null;
    const func = (p.result(decl.value_body.?) catch return null).toIndex() orelse return null;
    const info = p.zir.getFnInfo(func);
    if (info.total_params_len != 2 or info.ret_ty_ref != .type_type) return null;
    const params = info.param_body[0..2];
    var args: [2]backend.Operand = undefined;
    for (params, 0..) |param, n| {
        if (p.tag(param) != .param and p.tag(param) != .param_comptime) return null;
        const ty = p.zir.extraData(Inst.Param, p.data(param).pl_tok.payload_index);
        const ref = p.scalarBody(p.zir.bodySlice(ty.end, ty.data.type.body_len)) catch return null;
        const arg = call.argument(p.zir, n);
        const value = generic.operand(p.zir, call.inst, arg[arg.len - 1]) catch return null;
        p.checkSelector(arg, call.inst) catch return null;
        args[n] = (p.platformOperand(platform, value, null) catch return null) orelse return null;
        if (!p.targetEnumType(ref, args[n])) return null;
    }
    const end = info.body.len;
    if (end < 3 or p.tag(info.body[end - 1]) != .ret_node or p.tag(info.body[end - 2]) != .restore_err_ret_index_fn_entry) return null;
    var value = p.data(info.body[end - 1]).un_node.operand;
    var body = info.body[0 .. end - 2];
    for (0..64) |_| {
        const i = value.toIndex() orelse return null;
        if (p.tag(i) != .switch_block) return null;
        const block = p.zir.getSwitchBlock(i);
        const subject = block.main_operand.toIndex() orelse return null;
        for (body) |step| switch (p.tag(step)) {
            .dbg_stmt, .decl_ref, .field_ptr, .import => {},
            .field_call => if (step != subject) return null,
            .switch_block => if (step != i) return null,
            else => return null,
        };
        const selection = if (std.mem.findScalar(Inst.Index, params, subject)) |n|
            switch_cases.selectEnumField(p.zir, block, args[n].field) catch return null
        else
            switch_cases.selectEnum(p.zir, block, p.targetFormat(subject, params, args) orelse return null) catch return null;
        const arm = selection.body;
        if ((p.breakTarget(arm[arm.len - 1]) catch return null) != i) return null;
        value = p.result(arm) catch return null;
        body = arm[0 .. arm.len - 1];
        const exit = value.toIndex() orelse return null;
        if (p.tag(exit) == .switch_block) continue;
        if (body.len == 0 or body[body.len - 1] != exit or p.tag(exit) != .as_node) return null;
        const cast = p.zir.extraData(Inst.As, p.data(exit).pl_node.payload_index).data;
        if (cast.dest_type != .type_type) return null;
        return .{ .body = arm, .ref = cast.operand };
    }
    return null;
}

pub fn checkSelector(p: *const Program, body: []const Inst.Index, selected: Inst.Index) !void {
    for (body[0 .. body.len - 1]) |inst| {
        if (inst == selected) continue;
        switch (p.tag(inst)) {
            .int, .str, .has_decl, .bool_not, .bool_br_and, .bool_br_or => {},
            .decl_val, .decl_ref, .ref, .import, .field_ptr, .field_ptr_load, .enum_literal, .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte, .bit_size_of, .dbg_stmt => {},
            .size_of => if (p.tag(selected) != .switch_block or p.zir.getSwitchBlock(selected).main_operand != inst.toRef()) return error.UnsupportedExpression,
            .field_call => if (p.callStatement(inst)) return error.UnsupportedExpression,
            .load => {
                switch (p.tag(selected)) {
                    .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte => {},
                    else => return error.UnsupportedExpression,
                }
                const cmp = p.storeOperands(selected);
                if (cmp.lhs != inst.toRef() and cmp.rhs != inst.toRef()) return error.UnsupportedExpression;
            },
            else => return error.UnsupportedExpression,
        }
    }
}

// Only a chain of plain const bindings can stand in for an imported
// namespace. Do not discard an initializer's effects or an explicit type.
pub fn isImport(p: *const Program, name: []const u8, module: []const u8) bool {
    var current = name;
    for (0..64) |_| {
        const decl = p.decls.get(current) orelse return false;
        if (decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null or decl.linksection_body != null) return false;
        p.checkDecl(decl) catch return false;
        const body = decl.value_body orelse return false;
        if (body.len != 2 or (p.result(body) catch return false) != body[0].toRef()) return false;
        switch (p.tag(body[0])) {
            .decl_val => current = p.data(body[0]).str_tok.get(p.zir),
            .import => {
                const imp = p.zir.extraData(Inst.Import, p.data(body[0]).pl_tok.payload_index).data;
                return std.mem.eql(u8, p.zir.nullTerminatedString(imp.path), module);
            },
            else => return false,
        }
    }
    return false;
}

pub const Read = struct {
    owner: []const u8,
    name: []const u8,
    fact: union(enum) { record: *const Record, builtin, decl_source, local_section },

    // Earlier declarations can move every instruction in an unchanged body.
    local_offset: ?i64 = null,
    // A captured record belongs to the factory's caller, not this body.
    factory_slot: ?usize = null,

    fn anchor(decl: Decl) i64 {
        const body = decl.value_body.?;
        return @backingInt(body[body.len - 1]);
    }

    pub fn layout(record: *const Record, caller: Decl) Read {
        return .{
            .owner = record.name,
            .name = "",
            .fact = .{ .record = record },
            .local_offset = if (record.name.len == 0 and record.inst != .main_struct_inst) @as(i64, @backingInt(record.inst)) - anchor(caller) else null,
        };
    }

    // Borrow the whole definition: even an unreferenced field can change
    // implicit numbering, tag width or set membership.
    pub fn declSource(p: *const Program, index: usize) Read {
        const source = p.tree.getNodeSource(p.decls.values()[index].src_node);
        return .{ .owner = p.decls.keys()[index], .name = source, .fact = .decl_source };
    }

    pub fn localSection(index: Inst.Index, caller: Decl) Read {
        return .{ .owner = "", .name = "", .fact = .local_section, .local_offset = @as(i64, @backingInt(index)) - anchor(caller) };
    }

    pub fn rebind(r: *Read, p: *const Program, caller: Decl, context: ?Context) !bool {
        if (r.fact == .local_section) {
            const n = std.math.cast(u32, anchor(caller) + r.local_offset.?) orelse return false;
            if (n >= p.zir.instructions.len or p.tag(@fromBackingInt(n)) != .declaration) return false;
            p.checkDecl(p.zir.getDeclaration(@fromBackingInt(n))) catch return false;
            return true;
        }
        if (r.fact == .builtin) return p.isBuiltin(r.name);
        if (r.fact == .decl_source) {
            const current = declSource(p, p.decls.getIndex(r.owner) orelse return false);
            if (!std.mem.eql(u8, r.name, current.name)) return false;
            r.* = current;
            return true;
        }
        // Local captures belong to one instantiation in this snapshot.
        if (r.fact.record.local() != null) return false;
        const record = if (r.fact.record.factory != null) blk: {
            const c = context orelse return false;
            if (r.owner.len != 0) break :blk try c.factory.memberRecord(c.arena, p, r.owner, null) orelse return false;
            break :blk try c.factory.layout(c.arena, p);
        } else if (r.local_offset) |offset| blk: {
            const n = std.math.cast(u32, anchor(caller) + offset) orelse return false;
            if (n >= p.zir.instructions.len or p.tag(@fromBackingInt(n)) != .extended) return false;
            break :blk try p.recordType(@fromBackingInt(n)) orelse return false;
        } else if (r.fact.record.inst == .main_struct_inst)
            try p.recordType(.main_struct_inst) orelse return false
        else
            try p.argumentRecord(r.owner) orelse (p.local_records.nested.get(r.owner) orelse return false).record;
        if (!r.fact.record.same(record)) return false;
        r.* = layout(record, caller);
        return true;
    }
};

pub fn declName(p: *const Program, ref: Inst.Ref) ![]const u8 {
    const i = ref.toIndex() orelse return error.ExpectedName;
    return switch (p.tag(i)) {
        .decl_val, .decl_ref => p.data(i).str_tok.get(p.zir),
        else => error.ExpectedName,
    };
}

pub fn blockBody(p: *const Program, i: Inst.Index) []const Inst.Index {
    const block = p.zir.extraData(Inst.Block, p.data(i).pl_node.payload_index);
    return p.zir.bodySlice(block.end, block.data.body_len);
}

pub fn storeOperands(p: *const Program, inst: Inst.Index) Inst.Bin {
    return p.zir.extraData(Inst.Bin, p.data(inst).pl_node.payload_index).data;
}

pub fn callStatement(p: *const Program, inst: Inst.Index) bool {
    return iteration.callStatement(p.zir, inst);
}

pub fn voidTarget(p: *const Program, inst: Inst.Index) !Inst.Index {
    const target = try p.breakTarget(inst);
    if (p.data(inst).@"break".operand != .void_value) return error.UnsupportedBody;
    return target;
}

pub fn breakTarget(p: *const Program, inst: Inst.Index) !Inst.Index {
    return p.exitTarget(inst, .@"break");
}

pub fn exitTarget(p: *const Program, inst: Inst.Index, expected: Inst.Tag) !Inst.Index {
    if (p.tag(inst) != expected) return error.UnsupportedBody;
    const br = p.data(inst).@"break";
    return p.zir.extraData(Inst.Break, br.payload_index).data.block_inst;
}

pub const IfStatement = struct { condition: Inst.Ref, action: Inst.Index, yes: []const Inst.Index };

/// Only a break to the if's own block rejoins after an assignment.
pub fn ifStatement(p: *const Program, inst: Inst.Index) !IfStatement {
    const block = (try p.typeOperand(p.data(inst).un_node.operand)).toIndex() orelse return error.UnsupportedBody;
    return p.ifBlock(block);
}

/// A bare comptime break targets the surrounding runtime label. Keep the
/// guard in the caller and reject any cleanup or effect we would skip.
pub fn comptimeBreak(p: *const Program, block: Inst.Index, node: Ast.Node.Index, baseline: Ast.Node.Index) !IfStatement {
    if (p.tag(block) != .block) return error.UnsupportedBody;
    const cond = try p.conditional(block);
    if (cond.no.len != 1 or try p.voidTarget(cond.no[0]) != block) return error.UnsupportedBody;
    var yes = cond.yes;
    if (p.tag(yes[0]) == .dbg_stmt) yes = yes[1..];
    if (yes.len < 2 or p.tag(yes[0]) != .block_comptime or p.data(yes[0]).pl_node.src_node.toAbsolute(baseline) != node) return error.UnsupportedBody;
    if (yes.len == 3) {
        if (p.tag(yes[1]) != .ensure_result_used or p.data(yes[1]).un_node.operand != yes[0].toRef() or try p.voidTarget(yes[2]) != block) return error.UnsupportedBody;
    } else if (yes.len != 2 or try p.breakTarget(yes[1]) != block or p.data(yes[1]).@"break".operand != yes[0].toRef()) return error.UnsupportedBody;
    const body = p.comptimeBody(yes[0].toRef()).?;
    for (body[0 .. body.len - 1]) |part| switch (p.tag(part)) {
        .dbg_stmt, .restore_err_ret_index_unconditional => {},
        else => return error.UnsupportedBody,
    };
    return .{ .condition = cond.condition, .action = body[body.len - 1], .yes = body };
}

pub fn ifBlock(p: *const Program, block: Inst.Index) !IfStatement {
    if (p.tag(block) != .block) return error.UnsupportedBody;
    const cond = try p.conditional(block);
    if (cond.no.len != 1 or try p.result(cond.no) != .void_value or cond.yes.len == 0) return error.UnsupportedBody;
    var action = cond.yes[cond.yes.len - 1];
    if (p.tag(action) == .@"break" and try p.breakTarget(action) == block) {
        if (p.data(action).@"break".operand != .void_value) return error.UnsupportedBody;
        if (cond.yes.len < 2) return error.UnsupportedBody;
        action = cond.yes[cond.yes.len - 2];
        if (p.tag(action) != .store_node) return error.UnsupportedBody;
    }
    return .{ .condition = cond.condition, .action = action, .yes = cond.yes };
}

pub fn loopOrTry(p: *const Program, inst: Inst.Index) ?Inst.Index {
    if (p.tag(inst) != .ensure_result_used) return null;
    const operand = p.data(inst).un_node.operand.toIndex() orelse return null;
    return switch (p.tag(operand)) {
        .loop, .block_inline, .@"try", .try_ptr => operand,
        else => null,
    };
}

pub const LoopUpdates = struct {
    block: Inst.Index,
    continue_block: Inst.Index,
    parts: [2][]const Inst.Index,
    /// Start of the terminal return (including result-slot stores) or unreachable.
    return_start: ?usize = null,
    ends_break: bool,
    outer_target: ?Inst.Index,
    condition_ref: Inst.Ref,
    produces_value: bool,
    fallback: ?Inst.Ref,
    /// Statement arm after the last failed test, outside the back edge.
    exhaustion: []const Inst.Index,
    poll: ?iteration.ErrorLoop,
};

/// Index of the result slot in a loop body ending in a return through it.
pub fn resultReturn(p: *const Program, body: []const Inst.Index) !?usize {
    if (body.len == 0) return null;
    const last = body[body.len - 1];
    const terminal = if (p.tag(last) == .condbr) (cleanups.conditionalReturn(p.zir, last) catch return null).inst else last;
    if (p.tag(terminal) != .ret_load) return null;
    const slot = p.data(terminal).un_node.operand.toIndex() orelse return error.UnsupportedBody;
    return std.mem.findScalar(Inst.Index, body, slot) orelse error.UnsupportedBody;
}

pub fn loopUpdates(p: *const Program, i: Inst.Index, stmt: Ast.Node.Index, baseline: Ast.Node.Index, produces_value: bool) !LoopUpdates {
    const loop = p.tree.fullWhile(stmt) orelse return error.UnsupportedBody;
    if (loop.inline_token != null and (loop.payload_token != null or loop.error_token != null)) return error.UnsupportedBody;
    const unroll = loop.inline_token != null;
    const block_tag: Inst.Tag = if (unroll) .block_inline else .block;
    const repeat_tag: Inst.Tag = if (unroll) .repeat_inline else .repeat;
    const exit_tag: Inst.Tag = if (unroll) .break_inline else .@"break";
    var buf: [2]Ast.Node.Index = undefined;
    const expr = loop.ast.then_expr;
    const cont = loop.ast.cont_expr.unwrap();
    const stmts = p.tree.blockStatements(&buf, expr) orelse &.{expr};
    const body = p.blockBody(i);
    if (body.len < 2 or p.tag(body[0]) != block_tag or p.tag(body[body.len - 1]) != repeat_tag) return error.UnsupportedBody;
    var cond = try iteration.Branch.read(p.zir, body[0]);
    const poll = try cond.whileCaptures(p.tree, p.zir, loop, body[1 .. body.len - 1]);
    if (p.tag(cond.yes[0]) != block_tag) return error.UnsupportedBody;
    var fallback: ?Inst.Ref = null;
    var exhaustion: []const Inst.Index = &.{};
    const exit = cond.no[cond.no.len - 1];
    if (loop.ast.else_expr.unwrap()) |other| {
        if (produces_value and p.tree.nodeTag(iteration.ungroup(p.tree, other)) != .@"return" and !iteration.continuesOuter(p.tree, other)) {
            fallback = iteration.valueFallback(p.tree, p.zir, other, i, exit) orelse return error.UnsupportedBody;
        } else if (unroll and !produces_value) return error.UnsupportedBody else exhaustion = cond.no;
    } else {
        if (poll != null or try p.exitTarget(exit, exit_tag) != i) return error.UnsupportedBody;
        // A constant true poll never runs the implicit coercion. For an
        // inline poll, expansion decides whether exhaustion supplies void.
        if (!produces_value or cond.condition != .bool_true) {
            if (produces_value and !unroll) return error.UnsupportedBody;
            if (cond.no.len != 1 or try p.result(cond.no) != .void_value) return error.UnsupportedBody;
        }
    }
    // The continue expression appears before the body in source order,
    // but its instructions follow the body block on the true edge.
    var parts = [2][]const Inst.Index{ p.blockBody(cond.yes[0]), cond.yes[1..] };
    // Fallthrough and explicit continue both leave the inner block. A
    // terminal break leaves the loop instead, bypassing the step.
    const tail = try iteration.terminalExit(p.tree, p.zir, stmts, parts[0], i, cond.yes[0], produces_value);
    if (parts[0].len == 0) return error.UnsupportedBody;
    const last = parts[0][parts[0].len - 1];
    // An errdefer splits the return into success and failure cleanups.
    // Match the shared return site but leave the split intact for Sema.
    const terminal = if (p.tag(last) == .condbr) (try cleanups.conditionalReturn(p.zir, last)).inst else last;
    const return_start: ?usize = switch (p.tag(terminal)) {
        .ret_node, .ret_err_value, .@"unreachable" => parts[0].len - 1,
        else => try p.resultReturn(parts[0]),
    };
    const terminates = return_start != null or p.tag(last) == .compile_error;
    if (p.tag(terminal) == .ret_err_value) {
        if (stmts.len == 0) return error.UnsupportedBody;
        const ret = iteration.ungroup(p.tree, stmts[stmts.len - 1]);
        const tok = p.data(terminal).str_tok.src_tok.toAbsolute(p.tree.firstToken(baseline));
        if (p.tree.nodeTag(ret) != .@"return" or tok != p.tree.lastToken(ret)) return error.UnsupportedBody;
    } else if (terminates) {
        const src = if (p.tag(terminal) == .@"unreachable") p.data(terminal).@"unreachable".src_node else p.data(terminal).un_node.src_node;
        if (stmts.len == 0 or src.toAbsolute(baseline) != iteration.ungroup(p.tree, stmts[stmts.len - 1])) return error.UnsupportedBody;
    } else if (tail.statements.len == stmts.len) {
        if (try p.exitTarget(last, exit_tag) != cond.yes[0] or p.data(last).@"break".operand != .void_value) return error.UnsupportedBody;
    }
    const scope: iteration.Scope = if (unroll) .{ .inline_body = baseline } else .{ .runtime_body = baseline };
    const skip = @intFromBool(terminates);
    try iteration.validateStatements(p.tree, p.zir, parts[0][0 .. return_start orelse parts[0].len - skip], tail.statements[0 .. tail.statements.len - skip], scope);
    const step_block = if (cont) |step| p.tree.blockStatements(&buf, step) else null;
    if (step_block != null) {
        // AstGen keeps a runtime scope around the step, but emits its
        // statements directly in a comptime scope.
        for (parts[1]) |inst| {
            if (p.tag(inst) != .block or p.data(inst).pl_node.src_node.toAbsolute(baseline) != cont.?) continue;
            const inner = p.blockBody(inst);
            if (inner.len == 0 or try p.voidTarget(inner[inner.len - 1]) != inst) return error.UnsupportedBody;
            parts[1] = inner;
            break;
        }
    }
    try iteration.validateStatements(p.tree, p.zir, parts[1], step_block orelse if (cont) |step| &.{step} else &.{}, .step);
    return .{ .block = i, .condition_ref = cond.condition, .parts = parts, .return_start = return_start, .continue_block = cond.yes[0], .ends_break = tail.ends_break, .outer_target = tail.outer_target, .produces_value = produces_value, .fallback = fallback, .exhaustion = exhaustion, .poll = poll };
}

pub fn comparisonOp(op: Inst.Tag) ?std.math.CompareOperator {
    return switch (op) {
        .cmp_eq => .eq,
        .cmp_neq => .neq,
        .cmp_lt => .lt,
        .cmp_lte => .lte,
        .cmp_gt => .gt,
        .cmp_gte => .gte,
        else => null,
    };
}

// Field access can insert a reference between a projection and its debug binding.
fn captureBinding(p: *const Program, body: []const Inst.Index) !?usize {
    const ref = body[0].toRef();
    const pos: usize = if (body.len > 1 and p.tag(body[1]) == .ref and p.data(body[1]).un_tok.operand == ref) 2 else 1;
    if (pos >= body.len or p.tag(body[pos]) != .dbg_var_val) return null;
    if (p.data(body[pos]).str_op.operand != ref) return error.UnsupportedExpression;
    return pos;
}

pub fn afterCapture(p: *const Program, body: []const Inst.Index) ![]const Inst.Index {
    const rest = body[(try p.captureBinding(body) orelse 0) + 1 ..];
    if (rest.len == 0) return error.UnsupportedExpression;
    return rest;
}

pub fn conditional(p: *const Program, i: Inst.Index) !iteration.Branch {
    var cond = try iteration.Branch.read(p.zir, i);
    const yes = cond.yes;
    // A capture's debug binding isn't a source statement. Uses still
    // refer directly to the projection, including in comptime scopes
    // where AstGen omits the debug binding.
    if (yes.len >= 2 and (p.tag(yes[0]) == .optional_payload_unsafe or p.tag(yes[0]) == .optional_payload_unsafe_ptr)) {
        if (try p.captureBinding(yes)) |binding| {
            const test_inst = cond.condition.toIndex() orelse return error.UnsupportedExpression;
            const test_tag: Inst.Tag = if (p.tag(yes[0]) == .optional_payload_unsafe) .is_non_null else .is_non_null_ptr;
            if (p.tag(test_inst) != test_tag or p.data(test_inst).un_node.operand != p.data(yes[0]).un_node.operand) return error.UnsupportedExpression;
            cond.yes = yes[binding + 1 ..];
            if (cond.yes.len == 0) return error.UnsupportedExpression;
        }
    }
    return cond;
}

// A function prototype is a block, not a scalar expression. For layout
// only, verify that the block feeds the pointer and no other work is lost.
pub fn callbackPointerBody(p: *const Program, body: []const Inst.Index, ref: Inst.Ref) !bool {
    if (body.len < 3 or p.tag(body[0]) != .block_inline) return false;
    var end = body.len - 1;
    var index = ref.toIndex() orelse return false;
    if (p.tag(index) == .optional_type) {
        end -= 1;
        if (body[end] != index) return false;
        index = p.data(index).un_node.operand.toIndex() orelse return false;
    }
    if (end < 2 or body[end - 1] != index or p.tag(index) != .ptr_type) return false;
    const ptr = p.data(index).ptr_type;
    if (p.zir.extraData(Inst.PtrType, ptr.payload_index).data.elem_type != body[0].toRef()) return false;
    if (end == 2) return true;
    return end == 3 and ptr.flags.has_align and p.tag(body[1]) == .int and (try pointer.aligned(&p.zir, ptr)).alignment == body[1].toRef();
}

pub fn opaquePointerBody(p: *const Program, body: []const Inst.Index, ref: Inst.Ref) !bool {
    if (body.len != 3 or body[1].toRef() != ref or p.tag(body[1]) != .ptr_type) return false;
    if (p.tag(body[0]) != .extended or p.data(body[0]).extended.opcode != .opaque_decl) return false;
    return try pointer.plainChild(&p.zir, p.data(body[1]).ptr_type) == body[0].toRef();
}

pub fn membershipType(p: *const Program, body: []const Inst.Index, ref: Inst.Ref) !bool {
    const i = ref.toIndex() orelse return body.len == 1;
    if (p.tag(i) == .int_type) return body.len == 2 and body[0] == i;
    if (p.tag(i) == .extended) {
        if (body.len == 2 and body[0] == i) return true;
        return switch (p.data(i).extended.opcode) {
            .tuple_decl, .reify_tuple => body.len >= 2 and body[body.len - 2] == i and aggregate.Tuple.validPrefix(&p.zir, body[0 .. body.len - 2], .file),
            else => false,
        };
    }
    if (try p.callbackPointerBody(body, ref) or try p.opaquePointerBody(body, ref)) return true;
    if (p.tag(i) != .ptr_type and p.tag(i) != .array_type and p.tag(i) != .array_type_sentinel and p.tag(i) != .vector_type and p.tag(i) != .field_type_ref) return false;
    _ = try p.scalarResult(body, ref);
    return true;
}

// @TypeOf(@as(T, undefined).name) names the same type as @FieldType(T, "name").
// Return that projection when i reads one field of an undefined value.
pub fn undefinedField(p: *const Program, i: Inst.Index) ?struct { owner: Inst.Ref, name: []const u8 } {
    if (p.tag(i) != .field_ptr_load) return null;
    const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
    const ptr = field.lhs.toIndex() orelse return null;
    if (p.tag(ptr) != .ref) return null;
    const cast = p.data(ptr).un_tok.operand.toIndex() orelse return null;
    if (p.tag(cast) != .as_node) return null;
    const as = p.zir.extraData(Inst.As, p.data(cast).pl_node.payload_index).data;
    if (as.operand != .undef) return null;
    return .{ .owner = as.dest_type, .name = p.zir.nullTerminatedString(field.field_name_start) };
}

pub fn memberArgs(p: *const Program, i: Inst.Index) !struct { kind: aggregate.Query.Kind, owner: Inst.Ref, name: Inst.Ref, literal: ?[]const u8 } {
    if (p.undefinedField(i)) |field| return .{ .kind = .field_type, .owner = try p.typeOperand(field.owner), .name = .none, .literal = field.name };
    const args = if (p.tag(i) != .field_type_ref) p.storeOperands(i) else blk: {
        const ty = p.zir.extraData(Inst.FieldTypeRef, p.data(i).pl_node.payload_index).data;
        break :blk Inst.Bin{ .lhs = ty.container_type, .rhs = ty.field_name };
    };
    const name = try p.typeOperand(args.rhs);
    return .{
        .kind = switch (p.tag(i)) {
            .has_decl => .declaration,
            .has_field => .field,
            .field_type_ref => .field_type,
            else => unreachable,
        },
        .owner = try p.typeOperand(args.lhs),
        .name = name,
        .literal = try p.literalMemberName(name),
    };
}

// Scalar replay must read the same byte range without emitting IR.
fn literalMemberName(p: *const Program, ref: Inst.Ref) !?[]const u8 {
    const i = ref.toIndex() orelse return error.ExpectedName;
    if (p.tag(i) == .str) return p.data(i).str.get(p.zir);
    const op = subscript.read(&p.zir, i) orelse return null;
    const lhs, const start = switch (op) {
        inline .slice_start, .slice_end => |slice| .{ slice.lhs, slice.start },
        else => return null,
    };
    const ptr = lhs.toIndex() orelse return null;
    if (p.tag(ptr) != .ref) return null;
    const literal = p.data(ptr).un_tok.operand.toIndex() orelse return null;
    if (p.tag(literal) != .str) return null;
    const bytes = p.data(literal).str.get(p.zir);
    const lo = p.integer(start) catch return null;
    const hi = if (op == .slice_end) p.integer(op.slice_end.end) catch return null else bytes.len;
    if (lo < 0 or hi < lo or hi > bytes.len) return error.IndexOutOfBounds;
    return bytes[@intCast(lo)..@intCast(hi)];
}

pub fn callBodies(p: *const Program, i: Inst.Index) ?struct { start: usize, count: u32, receiver: ?Inst.Ref } {
    switch (p.tag(i)) {
        inline .call, .field_call => |kind| {
            const Call = if (kind == .call) Inst.Call else Inst.FieldCall;
            const call = p.zir.extraData(Call, p.data(i).pl_node.payload_index);
            return .{ .start = call.end, .count = call.data.flags.args_len, .receiver = if (kind == .field_call) call.data.obj_ptr else null };
        },
        else => return null,
    }
}

pub fn argumentBody(p: *const Program, start: usize, count: u32, index: usize) []const Inst.Index {
    const ends = p.zir.extra[start..][0..count];
    const offset = if (index == 0) count else ends[index - 1];
    return p.zir.bodySlice(start + offset, ends[index] - offset);
}

pub fn arguments(p: *const Program, start: usize, count: u32, buf: *[max_parameters]Inst.Ref) ![]const Inst.Ref {
    if (count > buf.len) return error.UnsupportedSignature;
    for (0..count) |i| buf[i] = try p.result(p.argumentBody(start, count, i));
    return buf[0..count];
}
