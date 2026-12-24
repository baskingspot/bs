//! LLVM IR text for one compilation, from bs's typed IR: what bs's release
//! modes hand to LLVM's `opt` and `llc`. An `analyzeAll` sink, like Emit:
//! each function's body is written as it is analyzed (`FuncGen`); `finish`
//! writes the data, aliases and metadata the bodies refer to.
//!
//! The module reads and runs nothing: its result is text, and the driver
//! runs the tools. What it cannot lower is an error that names the reason,
//! never a call of another compiler.
//!
//! The directory is not `llvm`: LLVM reserves symbols that start with
//! `llvm.`, which upstream Zig would name these functions.

const std = @import("std");
const Io = std.Io;
const Writer = Io.Writer;
const Allocator = std.mem.Allocator;

const forward = @import("../codegen/forward.zig");
const prove = @import("../codegen/prove.zig");
const Frontend = @import("../Frontend.zig");
const InternPool = @import("../InternPool.zig");
const Index = InternPool.Index;
const NavIndex = InternPool.NavIndex;
const Ir = @import("../Ir.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const FuncGen = @import("FuncGen.zig");
const merge = @import("merge.zig").merge;

const Module = @This();

pub const Error = error{ Unsupported, OutOfMemory, WriteFailed };

gpa: Allocator,
zcu: *Zcu,
ip: *const InternPool,
options: Options,
/// Owns names, type texts and declarations.
arena: std.heap.ArenaAllocator,
functions: Writer.Allocating,
/// The jump tables of labeled switches.
tables: Writer.Allocating,
metadata: Writer.Allocating,
metadata_len: u32,
types: std.AutoHashMapUnmanaged(Index, []const u8),
/// What the text so far refers to, defined by `finish`.
used_functions: std.array_hash_map.Auto(Index, void),
used_navs: std.array_hash_map.Auto(NavIndex, void),
/// Constants, with the alignment their users need.
used_constants: std.array_hash_map.Auto(Index, u64),
externs: std.array_hash_map.String(Extern),
/// Enums whose tag name functions `finish` writes.
tag_names: std.array_hash_map.Auto(Index, void),
uses_error_names: bool,
uses_error_count: bool,
defined: std.AutoHashMapUnmanaged(Index, void),
subprograms: std.AutoHashMapUnmanaged(Index, u32),
files: std.AutoHashMapUnmanaged(u32, u32),
/// The attribute groups that functions name, by number.
attributes: std.array_hash_map.Auto(Attributes, void),
scratch: prove.Scratch,
forward_scratch: std.ArrayList(u32),
/// Why the function being lowered cannot be.
reason: []const u8,

pub const Options = struct {
    /// Runtime safety is on by default (ReleaseSafe): undefined memory
    /// holds 0xaa and means nothing to LLVM.
    safe: bool,
    facts: Facts,
    /// The paths in debug info are relative to it.
    comp_dir: []const u8,
    /// The code is for a static executable, whose thread-locals are at a
    /// fixed offset.
    executable: bool,
    /// Line tables.
    debug_info: bool,
    unwind_tables: bool,
    /// Equal functions become one.
    merge: bool,
    /// Copies and loads whose value is at hand go (`codegen/forward.zig`),
    /// and aggregates are read in place where nothing can write them.
    forward: bool,
    /// Neither branches that `prove` decided nor what only they used.
    prune: bool,
    /// `continue :label x` branches straight to its case.
    thread: bool,
    /// A value or local that the function returns is in the memory for the result
    /// from the start.
    in_result: bool,
};

/// What a function's module says about its code.
const Attributes = packed struct(u5) { no_builtin: bool, stack_check: bool, stack_protector: bool, red_zone: bool, frame_pointer: bool };

/// The number of the attribute group for the functions of a module.
pub fn attributeGroup(m: *Module, module: Frontend.Module.Index, naked: bool) Error!usize {
    const mod = m.zcu.fe.module(module);
    const code = mod.code;
    const entry = try m.attributes.getOrPut(m.gpa, .{
        .no_builtin = mod.no_builtin,
        .stack_check = code.stack_check == true,
        .stack_protector = code.stack_protector == true,
        .red_zone = code.red_zone != false,
        // LLVM would address a naked function's locals through it.
        .frame_pointer = code.omit_frame_pointer != true and !naked,
    });
    return entry.index;
}

/// What LLVM is told about the program beyond its instructions. Each kind
/// can be left out, so that a test can compare the program with and without.
// ast-grep-ignore: public-struct-field-default -- flag set: every fact unless a test leaves it out
pub const Facts = struct {
    /// Aggregates passed by reference are immutable, unaliased and readable
    /// for their whole size.
    by_ref: bool = true,
    /// Pointers are non-null and aligned as their types say.
    pointers: bool = true,
    /// Zig's `noalias` parameters.
    no_alias: bool = true,
    /// A slice's length times its element size fits the address space.
    lengths: bool = true,
    /// Bools and enums hold declared values. Only where undefined memory
    /// has no defined contents.
    ranges: bool = true,
    /// Conversions that keep their value, and offsets that cannot wrap.
    no_wrap: bool = true,
    /// `@branchHint`.
    hints: bool = true,
    /// Checks `codegen/prove.zig` proves are gone.
    proofs: bool = true,
    /// The memory for a result is the callee's to write from the start.
    results: bool = true,

    pub const none: Facts = .{ .by_ref = false, .pointers = false, .no_alias = false, .lengths = false, .ranges = false, .no_wrap = false, .hints = false, .proofs = false, .results = false };
};

// ast-grep-ignore: public-struct-field-default -- record: strong and visible unless it says
pub const Extern = struct {
    kind: enum { function, data, thread_local },
    /// The declaration, for a function LLVM must know the type of.
    declaration: ?[]const u8 = null,
    weak: bool = false,
    hidden: bool = false,
};

pub fn init(gpa: Allocator, zcu: *Zcu, options: Options) Module {
    return .{
        .gpa = gpa,
        .zcu = zcu,
        .ip = &zcu.ip,
        .options = options,
        .arena = .init(gpa),
        .functions = .init(gpa),
        .tables = .init(gpa),
        .metadata = .init(gpa),
        // 0 is the compile unit, 1 its file, 2 every function's type, 3 to
        // 5 the module flags.
        .metadata_len = 9,
        .types = .empty,
        .used_functions = .empty,
        .used_navs = .empty,
        .used_constants = .empty,
        .externs = .empty,
        .tag_names = .empty,
        .uses_error_names = false,
        .uses_error_count = false,
        .defined = .empty,
        .subprograms = .empty,
        .files = .empty,
        .attributes = .empty,
        .scratch = .{},
        .forward_scratch = .empty,
        .reason = "",
    };
}

pub fn deinit(m: *Module) void {
    const gpa = m.gpa;
    m.arena.deinit();
    m.functions.deinit();
    m.tables.deinit();
    m.metadata.deinit();
    m.types.deinit(gpa);
    m.used_functions.deinit(gpa);
    m.used_navs.deinit(gpa);
    m.used_constants.deinit(gpa);
    m.externs.deinit(gpa);
    m.tag_names.deinit(gpa);
    m.defined.deinit(gpa);
    m.subprograms.deinit(gpa);
    m.files.deinit(gpa);
    m.attributes.deinit(gpa);
    m.scratch.deinit(gpa);
    m.forward_scratch.deinit(gpa);
    m.* = undefined;
}

/// `Zcu.analyzeAll`'s sink. A function that cannot be lowered is reported
/// where it is declared.
pub fn function(m: *Module, zcu: *Zcu, ir: *const Ir) !void {
    // Sema hands the body over; nothing else reads it.
    if (m.options.forward) _ = try forward.run(m.gpa, m.ip, @constCast(ir), &m.forward_scratch);
    if (m.options.facts.proofs) _ = try prove.run(m.gpa, m.ip, @constCast(ir), &m.scratch, false);
    const start = m.functions.written().len;
    m.reason = "";
    FuncGen.generate(m, ir) catch |err| switch (err) {
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
        error.Unsupported => {
            m.functions.shrinkRetainingCapacity(start);
            const nav = m.ip.getNav(m.ip.keyPayload(.func, ir.func).owner_nav);
            try m.fail(zcu, nav, "the release modes cannot compile '{s}' yet: {s}", .{ m.ip.stringSlice(nav.name), m.reason });
        },
    };
    try m.defined.put(m.gpa, ir.func, {});
}

fn fail(_: *Module, zcu: *Zcu, nav: *const InternPool.Nav, comptime fmt: []const u8, args: anytype) !void {
    const file = zcu.file(nav.file);
    const tree = try zcu.fe.tree(@fromBackingInt(nav.file));
    try zcu.addError(nav.file, tree.nodeToSpan(file.zir.getDeclaration(nav.zir_inst).src_node), fmt, args);
}

pub fn unsupported(m: *Module, comptime fmt: []const u8, args: anytype) Error {
    m.reason = m.arena.allocator().print(fmt, args) catch return error.OutOfMemory;
    return error.Unsupported;
}

/// The module's text, after analysis, or null if it reported an error. The
/// caller owns it.
pub fn finish(m: *Module) !?[]u8 {
    if (m.zcu.failed()) return null;
    var out: Writer.Allocating = .init(m.gpa);
    defer out.deinit();
    m.write(&out.writer) catch |err| switch (err) {
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
        error.Unsupported => {
            try m.zcu.addError(0, .{ .start = 0, .end = 0, .main = 0 }, "the release modes cannot compile this program's data yet: {s}", .{m.reason});
            return null;
        },
    };
    if (m.zcu.failed()) return null;
    // Debug info tells equal functions apart.
    const text = if (m.options.debug_info or !m.options.merge) try out.toOwnedSlice() else try merge(m.gpa, out.written());
    return text;
}

fn write(m: *Module, w: *Writer) Error!void {
    const ip = m.ip;
    const zcu = m.zcu;
    try w.writeAll(
        \\target datalayout = "e-m:e-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"
        \\target triple = "x86_64-unknown-linux-gnu"
        \\
    );
    for (zcu.global_asm.items) |a| {
        try w.writeAll("module asm \"");
        try escape(w, ip.stringSlice(a.source));
        try w.writeAll("\"\n");
    }
    // Of several exports of a name, the last strong one wins, else the
    // first, as in `Emit.userExport`.
    var exported: std.array_hash_map.String(usize) = .empty;
    defer exported.deinit(m.gpa);
    for (zcu.exports.items, 0..) |x, i| {
        const gop = try exported.getOrPut(m.gpa, ip.stringSlice(x.name));
        if (!gop.found_existing or x.linkage != .weak) gop.value_ptr.* = i;
    }
    for (exported.values()) |i| {
        const x = zcu.exports.items[i];
        const target: []const u8, const thread_local = switch (x.target) {
            .nav => |n| .{ try m.navSymbol(n), m.isThreadLocal(n) },
            .uav => |v| .{ try m.constantSymbol(v, 0), false },
        };
        try w.writeAll("@\"");
        // LLVM keeps the prefix for its intrinsics; \01 makes a plain name.
        if (std.mem.startsWith(u8, ip.stringSlice(x.name), "llvm.")) try w.writeAll("\\01");
        try escape(w, ip.stringSlice(x.name));
        try w.print("\" = {s}{s}{s}alias i8, ptr {s}\n", .{
            if (x.linkage == .strong) "" else "weak ",
            switch (x.visibility) {
                .default => "",
                .hidden => "hidden ",
                .protected => "protected ",
            },
            if (thread_local) m.threadLocal() else "",
            target,
        });
    }

    var data: Writer.Allocating = .init(m.gpa);
    defer data.deinit();
    // Defining one can use more of each.
    var navs: usize = 0;
    var constants: usize = 0;
    var tags: usize = 0;
    var bodies: std.ArrayList(struct { val: Index, text: []const u8 }) = .empty;
    defer bodies.deinit(m.gpa);
    while (true) {
        if (navs < m.used_navs.count()) {
            const nav = m.used_navs.keys()[navs];
            navs += 1;
            try m.defineNav(&data.writer, nav);
        } else if (tags < m.tag_names.count()) {
            const ty = m.tag_names.keys()[tags];
            tags += 1;
            try m.tagNameFunction(&data.writer, ty);
        } else if (constants < m.used_constants.count()) {
            const val = m.used_constants.keys()[constants];
            constants += 1;
            // A later use can raise the alignment.
            try bodies.append(m.gpa, .{ .val = val, .text = try m.initializer(val) });
        } else break;
    }
    // An error that only a constant holds has its number by now.
    if (m.uses_error_names) try m.errorNames(&data.writer);
    for (bodies.items) |b| try w.print("@.c{d} = private unnamed_addr constant {s}, align {d}\n", .{ @backingInt(b.val), b.text, m.used_constants.get(b.val).? });
    if (m.uses_error_count) try w.print("@.error_count = private unnamed_addr constant i32 {d}\n", .{ip.error_names.items.len});
    try w.writeAll(data.written());
    for (m.externs.keys(), m.externs.values()) |name, x| {
        if (exported.contains(name)) continue;
        if (x.declaration) |d| {
            try w.print("{s}\n", .{d});
            continue;
        }
        const linkage = if (x.weak) "extern_weak" else "external";
        const visibility = if (x.hidden) " hidden" else "";
        switch (x.kind) {
            .function => {
                try w.print("declare{s}{s} void @\"", .{ if (x.weak) " extern_weak" else "", visibility });
                try escape(w, name);
                try w.writeAll("\"()\n");
            },
            .data, .thread_local => {
                try w.writeAll("@\"");
                try escape(w, name);
                try w.print("\" = {s}{s} {s}global i8\n", .{ linkage, visibility, if (x.kind == .thread_local) m.threadLocal() else "" });
            },
        }
    }
    for (m.used_functions.keys()) |f| if (!m.defined.contains(f)) {
        const nav = ip.getNav(ip.keyPayload(.func, f).owner_nav);
        return m.unsupported("'{s}' is referenced but has no body", .{ip.stringSlice(nav.name)});
    };
    try w.writeAll(m.tables.written());
    try w.writeAll(m.functions.written());

    for (m.attributes.keys(), 0..) |a, i| try m.attributeText(w, i, a);
    // `@branchHint`: FuncGen's `!prof` and `!unpredictable`.
    try w.writeAll(
        \\!6 = !{!"branch_weights", i32 2000, i32 1}
        \\!7 = !{!"branch_weights", i32 1, i32 2000}
        \\!8 = !{}
        \\
    );
    if (m.options.unwind_tables) try w.writeAll("!5 = !{i32 7, !\"uwtable\", i32 2}\n");
    if (!m.options.debug_info) return if (m.options.unwind_tables) w.writeAll("!llvm.module.flags = !{!5}\n");
    try w.writeAll("!llvm.dbg.cu = !{!0}\n!llvm.module.flags = !{!3, !4, !5}\n!0 = distinct !DICompileUnit(language: DW_LANG_C99, file: !1, producer: \"bs\", isOptimized: true, runtimeVersion: 0, emissionKind: FullDebug)\n!1 = !DIFile(filename: \"");
    // Stack traces name the module by it.
    try escape(w, zcu.fe.root_name);
    try w.writeAll("\", directory: \"");
    try escape(w, m.options.comp_dir);
    try w.writeAll(
        \\")
        \\!2 = !DISubroutineType(types: !{null})
        \\!3 = !{i32 2, !"Debug Info Version", i32 3}
        \\!4 = !{i32 7, !"Dwarf Version", i32 4}
        \\
    );
    try w.writeAll(m.metadata.written());
}

fn attributeText(m: *Module, w: *Writer, number: usize, a: Attributes) Error!void {
    const zcu = m.zcu;
    try w.print("attributes #{d} = {{ nounwind{s}{s}{s}{s} \"frame-pointer\"=\"{s}\" \"target-cpu\"=\"{s}\"{s} \"target-features\"=\"", .{
        number,
        if (m.options.unwind_tables) " uwtable(async)" else "",
        if (!a.red_zone) " noredzone" else "",
        if (a.stack_check) " \"probe-stack\"=\"inline-asm\"" else "",
        // Upstream's `default_stack_protector_buffer_size`.
        if (a.stack_protector) " sspstrong \"stack-protector-buffer-size\"=\"4\"" else "",
        if (a.frame_pointer) "all" else "none",
        zcu.cpu.model.llvm_name orelse "x86-64-v2",
        if (a.no_builtin) " \"no-builtins\"" else "",
    });
    // `-mcpu` can add features to the model's and take them away. Those go
    // last: a feature that is on turns on what it needs.
    var first = true;
    for ([_]bool{ true, false }) |on| for (zcu.cpu.arch.allFeaturesList(), 0..) |feature, i| {
        if (zcu.cpu.features.isEnabled(@intCast(i)) != on) continue;
        try w.print("{s}{c}{s}", .{ if (first) "" else ",", @as(u8, if (on) '+' else '-'), feature.llvm_name orelse continue });
        first = false;
    };
    try w.writeAll("\" }\n");
}

/// `@` too, so that nothing in a string reads as a symbol (`merge`).
pub fn escape(w: *Writer, bytes: []const u8) Writer.Error!void {
    for (bytes) |b| if (b >= ' ' and b < 0x7f and b != '"' and b != '\\' and b != '@') try w.writeByte(b) else try w.print("\\{X:0>2}", .{b});
}

pub fn threadLocal(m: *const Module) []const u8 {
    return if (m.options.executable) "thread_local(localexec) " else "thread_local ";
}

fn isThreadLocal(m: *const Module, nav: NavIndex) bool {
    return m.ip.getNav(nav).is_threadlocal and !m.zcu.single_threaded;
}

// -- Symbols -----------------------------------------------------------------

pub fn functionSymbol(m: *Module, func: Index) Error![]const u8 {
    try m.used_functions.put(m.gpa, func, {});
    return m.arena.allocator().print("@.f{d}", .{@backingInt(func)});
}

/// Symbols made here start with a dot, which keeps them apart from the
/// program's exports.
pub fn navSymbol(m: *Module, index: NavIndex) Error![]const u8 {
    const nav = m.ip.getNav(index);
    // A function's value is resolved when code takes its address; a data
    // declaration's may not be until analysis ends.
    if (Type.class(m.ip, nav.ty) == .@"fn" and m.ip.keyTag(nav.val) == .func) return m.functionSymbol(nav.val);
    try m.used_navs.put(m.gpa, index, {});
    return m.arena.allocator().print("@.n{d}", .{@backingInt(index)});
}

/// `alignment` is at least that of `val`'s type if 0.
pub fn constantSymbol(m: *Module, val: Index, alignment: u64) Error![]const u8 {
    if (m.ip.keyTag(val) == .func) return m.functionSymbol(val);
    const gop = try m.used_constants.getOrPut(m.gpa, val);
    if (!gop.found_existing) gop.value_ptr.* = Type.abiAlignment(m.ip, m.ip.typeOf(val));
    gop.value_ptr.* = @max(gop.value_ptr.*, alignment);
    return m.arena.allocator().print("@.c{d}", .{@backingInt(val)});
}

pub fn externSymbol(m: *Module, name: []const u8, x: Extern) Error![]const u8 {
    const gop = try m.externs.getOrPut(m.gpa, name);
    if (!gop.found_existing) gop.value_ptr.* = x else {
        // One strong reference makes the symbol required.
        gop.value_ptr.weak = gop.value_ptr.weak and x.weak;
        gop.value_ptr.hidden = gop.value_ptr.hidden or x.hidden;
        if (gop.value_ptr.declaration == null) gop.value_ptr.declaration = x.declaration;
    }
    var out: Writer.Allocating = .init(m.arena.allocator());
    try out.writer.writeAll("@\"");
    try escape(&out.writer, name);
    try out.writer.writeByte('"');
    return out.written();
}

// -- Types -------------------------------------------------------------------

/// How the emitter holds a value of a type.
pub const Repr = enum {
    /// No runtime bits.
    none,
    /// As an LLVM value of type `typeText`.
    value,
    /// As a pointer to memory that holds it and never changes.
    memory,
};

pub fn repr(m: *Module, ty: Index) Repr {
    const ip = m.ip;
    if (!Type.hasRuntimeBits(ip, ty)) return .none;
    return switch (Type.class(ip, ty)) {
        .bool, .int, .@"enum", .error_set, .float, .pointer, .@"anyframe" => .value,
        .vector => if (Type.abiSize(ip, ty) == 0) .none else .value,
        .@"struct", .@"union" => if (Type.isPacked(ip, ty)) .value else .memory,
        .optional => if (m.repr(Type.childType(ip, ty)) == .memory) .memory else .value,
        .error_union => if (m.repr(ip.keyPayload(.error_union_type, ty).payload_type) == .memory) .memory else .value,
        else => .memory,
    };
}

pub fn isSlice(m: *const Module, ty: Index) bool {
    return switch (m.ip.keyTag(ty)) {
        .ptr_type => Type.isSlice(m.ip, ty),
        .opt_type => {
            const child = Type.childType(m.ip, ty);
            return Type.optionalReprIsPayload(m.ip, child) and Type.isSlice(m.ip, child);
        },
        else => false,
    };
}

/// The bits of an integer-like type: an integer, enum, error, bool or packed
/// container. Null for others.
pub fn intBits(m: *const Module, ty: Index) ?u16 {
    const ip = m.ip;
    return switch (Type.class(ip, ty)) {
        .bool => 1,
        .int, .@"enum", .error_set => Type.intInfo(ip, ty).bits,
        .@"struct", .@"union" => if (Type.isPacked(ip, ty)) Type.intInfo(ip, ip.structInfo(ty).tag_type).bits else null,
        .optional => if (Type.optionalReprIsPayload(ip, Type.childType(ip, ty))) m.intBits(Type.childType(ip, ty)) else null,
        else => null,
    };
}

pub fn isSigned(m: *const Module, ty: Index) bool {
    const ip = m.ip;
    return switch (Type.class(ip, ty)) {
        .int, .@"enum" => Type.intInfo(ip, ty).signedness == .signed,
        .vector => m.isSigned(Type.childType(ip, ty)),
        .@"struct", .@"union" => Type.isPacked(ip, ty) and m.isSigned(ip.structInfo(ty).tag_type),
        else => false,
    };
}

/// The LLVM type of a value held as one.
pub fn typeText(m: *Module, ty: Index) Error![]const u8 {
    if (m.types.get(ty)) |t| return t;
    const ip = m.ip;
    const a = m.arena.allocator();
    const text: []const u8 = if (m.isSlice(ty)) "{ ptr, i64 }" else if (m.intBits(ty)) |bits| try a.print("i{d}", .{bits}) else switch (Type.class(ip, ty)) {
        .float => switch (Type.floatBits(ip, ty)) {
            16 => "half",
            32 => "float",
            64 => "double",
            80 => "x86_fp80",
            else => "fp128",
        },
        .pointer, .@"anyframe" => "ptr",
        .vector => try a.print("<{d} x {s}>", .{ ip.keyPayload(.vector_type, ty).len, try m.typeText(Type.childType(ip, ty)) }),
        .optional => optional: {
            const child = Type.childType(ip, ty);
            if (Type.optionalReprIsPayload(ip, child)) break :optional try m.typeText(child);
            if (m.repr(child) == .none) break :optional "i1";
            break :optional try a.print("{{ {s}, i1 }}", .{try m.typeText(child)});
        },
        .error_union => union_type: {
            const payload = ip.keyPayload(.error_union_type, ty).payload_type;
            if (m.repr(payload) == .none) break :union_type "i16";
            break :union_type try a.print("{{ {s}, i16 }}", .{try m.typeText(payload)});
        },
        else => unreachable, // held in memory
    };
    try m.types.put(m.gpa, ty, text);
    return text;
}

pub fn alignOf(m: *const Module, ty: Index) u64 {
    return @max(1, Type.abiAlignment(m.ip, ty));
}

/// The alignment pointer type `p` promises. Sema resolves a type's layout
/// only when something needs it, so a pointer that is only passed on may
/// have a child without one: its alignment is then not known, 1.
pub fn pointeeAlign(m: *const Module, p: InternPool.PtrType) u64 {
    if (p.flags.alignment != 0) return @as(u64, 1) << @intCast(p.flags.alignment - 1);
    if (p.packed_offset.host_size != 0) return 1;
    return if (m.hasLayout(p.child)) m.alignOf(p.child) else 1;
}

pub fn hasLayout(m: *const Module, ty: Index) bool {
    const ip = m.ip;
    return switch (Type.class(ip, ty)) {
        .@"struct", .@"union" => ip.structInfo(ty).status == .have_layout,
        .@"enum" => ip.structInfo(ty).tag_type != .none,
        .array, .vector, .optional => m.hasLayout(Type.childType(ip, ty)),
        .error_union => m.hasLayout(ip.keyPayload(.error_union_type, ty).payload_type),
        .tuple => for (ip.keyPayload(.tuple_type, ty).types) |t| {
            if (!m.hasLayout(t)) break false;
        } else true,
        else => true,
    };
}

// -- Constants ---------------------------------------------------------------

/// The text, without its type, of constant `val`, whose type is held as a
/// value.
pub fn constant(m: *Module, val: Index) Error![]const u8 {
    const ip = m.ip;
    const a = m.arena.allocator();
    if (val == .bool_true) return "true";
    if (val == .bool_false) return "false";
    const ty = ip.typeOf(val);
    const key = ip.indexToKey(val);
    if (key == .undef) return m.undefinedValue(ty);
    if (m.intBits(ty)) |bits| {
        if (key == .int) switch (key.int.storage) {
            .u64 => |v| return a.print("{d}", .{v}),
            .i64 => |v| return a.print("{d}", .{v}),
            .big => {},
        };
        if (key == .enum_tag) return m.constant(key.enum_tag.int);
        if (key == .opt) return if (key.opt.val == .none) "0" else m.constant(key.opt.val);
        const bytes = try a.alloc(u8, @intCast(Type.abiSize(ip, ty)));
        try m.plainBytes(val, bytes);
        // Memory holds the value extended to whole bytes.
        const rest = bytes.len * 8 - bits;
        if (rest != 0) bytes[bytes.len - 1 - rest / 8] &= @as(u8, 0xff) >> @intCast(rest % 8);
        for (bytes[bytes.len - rest / 8 ..]) |*b| b.* = 0;
        return hex(a, bytes);
    }
    switch (key) {
        .float => {
            const bits = Type.floatBits(ip, ty);
            return a.print("bitcast (i{d} u0x{x} to {s})", .{ bits, key.float.bits(), try m.typeText(ty) });
        },
        .ptr => |p| {
            const t = try m.pointer(val);
            _ = p;
            return t;
        },
        .slice => |s| return a.print("{{ ptr {s}, i64 {s} }}", .{ try m.constant(s.ptr), try m.constant(s.len) }),
        .opt => |o| {
            const child = Type.childType(ip, ty);
            if (o.val == .none) return if (m.repr(child) == .none and !Type.optionalReprIsPayload(ip, child)) "false" else if (Type.optionalReprIsPtr(ip, child)) "null" else "zeroinitializer";
            if (Type.optionalReprIsPayload(ip, child)) return m.constant(o.val);
            if (m.repr(child) == .none) return "true";
            return a.print("{{ {s} {s}, i1 true }}", .{ try m.typeText(child), try m.constant(o.val) });
        },
        .error_union => |e| {
            const payload = ip.keyPayload(.error_union_type, ty).payload_type;
            const bare = m.repr(payload) == .none;
            switch (e.val) {
                .err_name => |name| {
                    const code = try m.errorCode(name);
                    return if (bare) a.print("{d}", .{code}) else a.print("{{ {s} undef, i16 {d} }}", .{ try m.typeText(payload), code });
                },
                .payload => |v| return if (bare) "0" else a.print("{{ {s} {s}, i16 0 }}", .{ try m.typeText(payload), try m.constant(v) }),
            }
        },
        .aggregate => |g| {
            const v = ip.keyPayload(.vector_type, ty);
            const child = try m.typeText(v.child);
            var out: Writer.Allocating = .init(a);
            const w = &out.writer;
            try w.writeByte('<');
            for (0..v.len) |i| {
                if (i != 0) try w.writeAll(", ");
                try w.print("{s} ", .{child});
                switch (g.storage) {
                    .elems => |e| try w.writeAll(try m.constant(e[i])),
                    .repeated_elem => |e| try w.writeAll(try m.constant(e)),
                    .bytes => |b| try w.print("{d}", .{ip.stringSlice(b)[i]}),
                }
            }
            try w.writeByte('>');
            return out.written();
        },
        else => return m.unsupported("a constant of kind '{t}'", .{key}),
    }
}

fn hex(a: Allocator, little_endian: []const u8) Error![]const u8 {
    var out: Writer.Allocating = .init(a);
    try out.writer.writeAll("u0x");
    var i = little_endian.len;
    while (i != 0) {
        i -= 1;
        try out.writer.print("{X:0>2}", .{little_endian[i]});
    }
    return out.written();
}

/// Undefined memory reads as 0xaa with safety on, and programs may look at
/// it. Otherwise LLVM may choose the value.
pub fn undefinedValue(m: *Module, ty: Index) Error![]const u8 {
    if (!m.options.safe) return "undef";
    const a = m.arena.allocator();
    if (m.isSlice(ty)) return "{ ptr inttoptr (i64 u0xAAAAAAAAAAAAAAAA to ptr), i64 u0xAAAAAAAAAAAAAAAA }";
    if (m.intBits(ty)) |bits| {
        const bytes = try a.alloc(u8, (bits + 7) / 8);
        @memset(bytes, 0xaa);
        if (bits % 8 != 0) bytes[bytes.len - 1] &= @as(u8, 0xff) >> @intCast(8 - bits % 8);
        return hex(a, bytes);
    }
    const ip = m.ip;
    switch (Type.class(ip, ty)) {
        .float => {
            const bits = Type.floatBits(ip, ty);
            const bytes: [16]u8 = @splat(0xaa);
            return a.print("bitcast (i{d} {s} to {s})", .{ bits, try hex(a, bytes[0 .. bits / 8]), try m.typeText(ty) });
        },
        .vector => {
            const child = Type.childType(ip, ty);
            return a.print("splat ({s} {s})", .{ try m.typeText(child), try m.undefinedValue(child) });
        },
        .optional, .error_union => {
            const child = if (Type.class(ip, ty) == .optional) Type.childType(ip, ty) else ip.keyPayload(.error_union_type, ty).payload_type;
            const flag = if (Type.class(ip, ty) == .optional) "i1 true" else "i16 u0xAAAA";
            if (Type.class(ip, ty) == .optional and Type.optionalReprIsPayload(ip, child)) return m.undefinedValue(child);
            if (m.repr(child) == .none) return flag[std.mem.findScalar(u8, flag, ' ').? + 1 ..];
            return a.print("{{ {s} {s}, {s} }}", .{ try m.typeText(child), try m.undefinedValue(child), flag });
        },
        else => return "inttoptr (i64 u0xAAAAAAAAAAAAAAAA to ptr)",
    }
}

pub fn errorCode(m: *Module, name: InternPool.String) Error!u32 {
    return m.zcu.ip.errorValue(name) catch error.OutOfMemory;
}

/// The text of comptime-known pointer `val`.
fn pointer(m: *Module, val: Index) Error![]const u8 {
    const a = m.arena.allocator();
    const t = try m.pointerTarget(val) orelse {
        // What has no bits has no address, but a pointer to it is not null,
        // and aligned.
        const alignment = m.pointeeAlign(Type.ptrInfo(m.ip, m.ip.typeOf(val)));
        return a.print("inttoptr (i64 u0x{X} to ptr)", .{std.mem.alignBackward(u64, 0xaaaaaaaaaaaaaaaa, alignment)});
    };
    if (t.symbol.len == 0) return if (t.offset == 0) "null" else try a.print("inttoptr (i64 {d} to ptr)", .{t.offset});
    if (t.offset == 0) return t.symbol;
    const text = try a.print("getelementptr (i8, ptr {s}, i64 {d})", .{ t.symbol, t.offset });
    return text;
}

/// `symbol` is empty for an address from an integer.
const PointerTarget = struct { symbol: []const u8, offset: u64 };

fn pointerTarget(m: *Module, val: Index) Error!?PointerTarget {
    const ip = m.ip;
    const p = ip.keyPayload(.ptr, val);
    var t: PointerTarget = switch (p.base) {
        .nav => |n| nav: {
            const nav = ip.getNav(n);
            if (nav.linkage == .@"extern") break :nav .{ .symbol = try m.externSymbol(ip.stringSlice(nav.name), .{ .kind = if (Type.class(ip, nav.ty) == .@"fn") .function else .data }), .offset = 0 };
            if (Type.class(ip, nav.ty) != .@"fn" and !Type.hasRuntimeBits(ip, nav.ty)) return null;
            break :nav .{ .symbol = try m.navSymbol(n), .offset = 0 };
        },
        .uav => |u| switch (ip.indexToKey(u.val)) {
            .extern_func => |x| .{ .symbol = try m.externSymbol(ip.stringSlice(x.name), .{ .kind = .function, .weak = x.is_weak }), .offset = 0 },
            .extern_var => |x| .{ .symbol = try m.externSymbol(ip.stringSlice(x.name), .{ .kind = .data }), .offset = 0 },
            .func => .{ .symbol = try m.functionSymbol(u.val), .offset = 0 },
            else => constant: {
                if (!Type.hasRuntimeBits(ip, ip.typeOf(u.val))) return null;
                // A constant declared `align(n)` keeps its alignment.
                const alignment = if (u.orig_ty == .none) 0 else Type.ptrInfo(ip, u.orig_ty).flags.alignment;
                break :constant .{ .symbol = try m.constantSymbol(u.val, if (alignment == 0) 0 else @as(u64, 1) << @intCast(alignment - 1)), .offset = 0 };
            },
        },
        .field => |f| field: {
            var parent = try m.pointerTarget(f.base) orelse return null;
            const container = Type.ptrInfo(ip, ip.typeOf(f.base)).child;
            parent.offset +%= switch (ip.keyTag(container)) {
                .opt_type => 0,
                .error_union_type => Type.errorUnionLayout(ip, container).payload_offset,
                else => Type.fieldOffset(ip, container, @intCast(f.index)),
            };
            break :field parent;
        },
        .elem => |e| elem: {
            var parent = try m.pointerTarget(e.base) orelse return null;
            const base = Type.ptrInfo(ip, ip.typeOf(e.base));
            const child = switch (ip.keyTag(base.child)) {
                .array_type, .vector_type => if (base.flags.size == .one) Type.childType(ip, base.child) else base.child,
                else => base.child,
            };
            parent.offset +%= e.index *% Type.abiSize(ip, child);
            break :elem parent;
        },
        .int => .{ .symbol = "", .offset = 0 },
        .comptime_alloc => return m.unsupported("a pointer to comptime memory", .{}),
    };
    t.offset +%= p.byte_offset;
    return t;
}

const Reloc = struct { offset: u64, text: []const u8 };

/// The bytes of a value that holds no pointer.
fn plainBytes(m: *Module, val: Index, out: []u8) Error!void {
    var relocs: std.ArrayList(Reloc) = .empty;
    defer relocs.deinit(m.gpa);
    try m.bytesOf(val, out, 0, &relocs);
    if (relocs.items.len != 0) return m.unsupported("a pointer in a packed container", .{});
}

/// Type and initializer of the memory of `val`.
fn initializer(m: *Module, val: Index) Error![]const u8 {
    const ip = m.ip;
    const a = m.arena.allocator();
    const ty = ip.typeOf(val);
    const size: usize = @intCast(Type.abiSize(ip, ty));
    if (ip.keyTag(val) == .undef and !m.options.safe) return a.print("[{d} x i8] undef", .{size});
    const bytes = try m.gpa.alloc(u8, size);
    defer m.gpa.free(bytes);
    var relocs: std.ArrayList(Reloc) = .empty;
    defer relocs.deinit(m.gpa);
    try m.bytesOf(val, bytes, 0, &relocs);
    std.mem.sortUnstable(Reloc, relocs.items, {}, struct {
        fn lessThan(_: void, x: Reloc, y: Reloc) bool {
            return x.offset < y.offset;
        }
    }.lessThan);
    var out: Writer.Allocating = .init(a);
    const w = &out.writer;
    if (relocs.items.len == 0) {
        try byteArray(w, bytes);
        return out.written();
    }
    const Kind = enum { type, value };
    for ([_]Kind{ .type, .value }) |kind| {
        try w.writeAll(if (kind == .type) "<{ " else " <{ ");
        var at: usize = 0;
        for (relocs.items, 0..) |r, i| {
            const offset: usize = @intCast(r.offset);
            if (i != 0) try w.writeAll(", ");
            if (offset != at) {
                if (kind == .type) try w.print("[{d} x i8]", .{offset - at}) else try byteArray(w, bytes[at..offset]);
                try w.writeAll(", ");
            }
            try w.writeAll("ptr");
            if (kind == .value) try w.print(" {s}", .{r.text});
            at = offset + 8;
        }
        if (at != size) {
            try w.writeAll(", ");
            if (kind == .type) try w.print("[{d} x i8]", .{size - at}) else try byteArray(w, bytes[at..]);
        }
        try w.writeAll(" }>");
    }
    return out.written();
}

fn byteArray(w: *Writer, bytes: []const u8) Error!void {
    try w.print("[{d} x i8] ", .{bytes.len});
    if (std.mem.allEqual(u8, bytes, 0)) return w.writeAll("zeroinitializer");
    try w.writeAll("c\"");
    try escape(w, bytes);
    try w.writeByte('"');
}

/// Writes the memory of `val` into `out`, its ABI size, and appends the
/// pointers in it, at `base` plus their offset.
fn bytesOf(m: *Module, val: Index, out: []u8, base: u64, relocs: *std.ArrayList(Reloc)) Error!void {
    const ip = m.ip;
    const ty = ip.typeOf(val);
    if (!Type.hasRuntimeBits(ip, ty)) return;
    switch (ip.indexToKey(val)) {
        .undef => @memset(out, 0xaa),
        .simple_value => |s| out[0] = @intFromBool(s == .true),
        .int => |int| switch (int.storage) {
            .big => {
                var space: [2]std.math.big.Limb = undefined;
                const big = ip.intToBig(val, &space);
                var managed: std.math.big.int.Managed = try .init(m.gpa);
                defer managed.deinit();
                try managed.ensureTwosCompCapacity(out.len * 8);
                var truncated = managed.toMutable();
                truncated.truncate(big, .unsigned, out.len * 8);
                truncated.toConst().writeTwosComplement(out, .little);
            },
            inline .u64, .i64 => |v| {
                @memset(out, if (v < 0) 0xff else 0);
                const n = @min(out.len, 8);
                @memcpy(out[0..n], std.mem.asBytes(&std.mem.nativeToLittle(@TypeOf(v), v))[0..n]);
            },
        },
        .float => |f| {
            @memset(out, 0);
            const bits = std.mem.nativeToLittle(u128, f.bits());
            const n = Type.floatBits(ip, ty) / 8;
            @memcpy(out[0..n], std.mem.asBytes(&bits)[0..n]);
        },
        .enum_tag => |e| try m.bytesOf(e.int, out, base, relocs),
        .err => |e| std.mem.writeInt(u16, out[0..2], @intCast(try m.errorCode(e.name)), .little),
        .un => |u| {
            @memset(out, 0);
            if (Type.isPacked(ip, ty)) {
                try m.bytesOfPacked(u.val, out);
                return Type.extendPacked(ip, ty, out);
            }
            const layout = Type.unionLayout(ip, ty);
            if (layout.tag_size != 0) {
                const tag = if (ip.keyTag(u.tag) == .enum_tag) ip.keyPayload(.enum_tag, u.tag).int else u.tag;
                try m.bytesOf(tag, out[@intCast(layout.tag_offset)..][0..@intCast(layout.tag_size)], base + layout.tag_offset, relocs);
            }
            try m.bytesOf(u.val, out[@intCast(layout.payload_offset)..][0..@intCast(Type.abiSize(ip, ip.typeOf(u.val)))], base + layout.payload_offset, relocs);
        },
        .ptr => |p| {
            if (p.base == .int) return std.mem.writeInt(u64, out[0..8], p.byte_offset, .little);
            const t = try m.pointer(val);
            @memset(out, 0);
            try relocs.append(m.gpa, .{ .offset = base, .text = t });
        },
        .slice => |s| {
            try m.bytesOf(s.ptr, out[0..8], base, relocs);
            try m.bytesOf(s.len, out[8..16], base + 8, relocs);
        },
        .opt => |o| {
            @memset(out, 0);
            if (o.val == .none) return;
            const child = Type.childType(ip, ty);
            if (Type.optionalReprIsPayload(ip, child)) return m.bytesOf(o.val, out, base, relocs);
            const size: usize = @intCast(Type.abiSize(ip, child));
            try m.bytesOf(o.val, out[0..size], base, relocs);
            out[size] = 1;
        },
        .error_union => |e| {
            @memset(out, 0);
            const layout = Type.errorUnionLayout(ip, ty);
            switch (e.val) {
                .err_name => |name| std.mem.writeInt(u16, out[@intCast(layout.err_offset)..][0..2], @intCast(try m.errorCode(name)), .little),
                .payload => |v| try m.bytesOf(v, out[@intCast(layout.payload_offset)..][0..@intCast(Type.abiSize(ip, ip.typeOf(v)))], base + layout.payload_offset, relocs),
            }
        },
        .aggregate => |g| {
            @memset(out, 0);
            switch (Type.class(ip, ty)) {
                .array => {
                    const array = ip.keyPayload(.array_type, ty);
                    const size: usize = @intCast(Type.abiSize(ip, array.child));
                    for (0..@intCast(array.lenIncludingSentinel())) |i| {
                        const elem = switch (g.storage) {
                            .bytes => |b| return @memcpy(out, ip.stringSlice(b)[0..out.len]),
                            .elems => |e| e[i],
                            .repeated_elem => |e| if (i == array.len) array.sentinel else e,
                        };
                        try m.bytesOf(elem, out[i * size ..][0..size], base + i * size, relocs);
                    }
                },
                .vector => {
                    const v = ip.keyPayload(.vector_type, ty);
                    const size: usize = @intCast(Type.abiSize(ip, v.child));
                    for (0..v.len) |i| {
                        const elem = switch (g.storage) {
                            .bytes => |b| return @memcpy(out[0..v.len], ip.stringSlice(b)[0..v.len]),
                            .elems => |e| e[i],
                            .repeated_elem => |e| e,
                        };
                        if (v.child == .bool_type) {
                            if (elem == .bool_true) out[i / 8] |= @as(u8, 1) << @intCast(i % 8);
                        } else try m.bytesOf(elem, out[i * size ..][0..size], base + i * size, relocs);
                    }
                },
                else => {
                    if (Type.isPacked(ip, ty)) {
                        try m.bytesOfPacked(val, out);
                        return Type.extendPacked(ip, ty, out);
                    }
                    // A tuple's offsets add up; asking for each is quadratic. An
                    // anonymous struct has its fields sorted by alignment.
                    const is_tuple = ip.keyTag(ty) == .tuple_type and ip.keyPayload(.tuple_type, ty).names.len == 0;
                    var end: u64 = 0;
                    for (0..Type.fieldCount(ip, ty)) |i| {
                        const field = Type.fieldType(ip, ty, i);
                        if (!Type.hasRuntimeBits(ip, field) or Type.comptimeFieldValue(ip, ty, i) != .none) continue;
                        const elem = switch (g.storage) {
                            .elems => |e| e[i],
                            .repeated_elem => |e| e,
                            .bytes => unreachable, // u8 arrays only
                        };
                        const size = Type.abiSize(ip, field);
                        const offset = if (is_tuple) std.mem.alignForward(u64, end, m.alignOf(field)) else Type.fieldOffset(ip, ty, i);
                        end = offset + size;
                        try m.bytesOf(elem, out[@intCast(offset)..][0..@intCast(size)], base + offset, relocs);
                    }
                },
            }
        },
        else => return m.unsupported("constant data of kind '{t}'", .{ip.keyTag(val)}),
    }
}

/// The backing integer of a packed container, or the bits a value has as a
/// field of one, in the low bits of zeroed `out`.
fn bytesOfPacked(m: *Module, val: Index, out: []u8) Error!void {
    const ip = m.ip;
    const ty = ip.typeOf(val);
    if (ip.keyTag(val) != .aggregate) {
        if (Type.class(ip, ty) == .@"union" and ip.keyTag(val) == .un) return m.bytesOfPacked(ip.keyPayload(.un, val).val, out);
        const bits = Type.packedBits(ip, ty) orelse return m.unsupported("a pointer in a packed container", .{});
        if (bits == 0) return;
        const bytes = try m.gpa.alloc(u8, @intCast(Type.abiSize(ip, ty)));
        defer m.gpa.free(bytes);
        try m.plainBytes(val, bytes);
        for (0..bits) |i| out[i / 8] |= (bytes[i / 8] >> @intCast(i % 8) & 1) << @intCast(i % 8);
        return;
    }
    const g = ip.keyPayload(.aggregate, val);
    const field_bytes = try m.gpa.alloc(u8, out.len);
    defer m.gpa.free(field_bytes);
    for (0..Type.fieldCount(ip, ty)) |i| {
        const elem = switch (g.storage) {
            .elems => |e| e[i],
            .repeated_elem => |e| e,
            .bytes => unreachable, // u8 arrays only
        };
        const bits = Type.packedBits(ip, Type.fieldType(ip, ty, i)) orelse return m.unsupported("a pointer in a packed container", .{});
        @memset(field_bytes, 0);
        try m.bytesOfPacked(elem, field_bytes);
        const offset = Type.packedFieldBitOffset(ip, ty, i);
        for (0..bits) |b| out[(offset + b) / 8] |= (field_bytes[b / 8] >> @intCast(b % 8) & 1) << @intCast((offset + b) % 8);
    }
}

// -- Definitions ---------------------------------------------------------------

fn defineNav(m: *Module, w: *Writer, index: NavIndex) Error!void {
    const nav = m.ip.getNav(index);
    if (nav.status != .resolved) return m.unsupported("'{s}' has no value", .{m.ip.stringSlice(nav.name)});
    const ty = m.ip.typeOf(nav.val);
    const alignment = if (nav.alignment != 0) nav.alignment else m.alignOf(ty);
    // An undefined variable is zero-filled, as LLVM places it, rather than
    // bytes in the file.
    const text = if (!nav.is_const and m.ip.keyTag(nav.val) == .undef)
        try m.arena.allocator().print("[{d} x i8] zeroinitializer", .{Type.abiSize(m.ip, ty)})
    else
        try m.initializer(nav.val);
    try w.print("@.n{d} = internal {s}{s} {s}, align {d}\n", .{
        @backingInt(index),
        if (m.isThreadLocal(index)) m.threadLocal() else "",
        if (nav.is_const) "constant" else "global",
        text,
        alignment,
    });
}

/// `@.error_names`: a slice per error code.
fn errorNames(m: *Module, w: *Writer) Error!void {
    const names = m.ip.error_names.items;
    for (names[1..], 1..) |name, code| {
        try w.print("@.error_name.{d} = private unnamed_addr constant ", .{code});
        try m.nameBytes(w, m.ip.stringSlice(name));
    }
    try w.print("@.error_names = private unnamed_addr constant [{d} x {{ ptr, i64 }}] [{{ ptr, i64 }} zeroinitializer", .{names.len});
    for (names[1..], 1..) |name, code| try w.print(", {{ ptr, i64 }} {{ ptr @.error_name.{d}, i64 {d} }}", .{ code, m.ip.stringSlice(name).len });
    try w.writeAll("]\n");
}

fn nameBytes(_: *Module, w: *Writer, name: []const u8) Error!void {
    try w.print("[{d} x i8] c\"", .{name.len + 1});
    try escape(w, name);
    try w.writeAll("\\00\"\n");
}

/// `@.tag_name.N`: the name of a value of enum type N.
fn tagNameFunction(m: *Module, w: *Writer, ty: Index) Error!void {
    const ip = m.ip;
    const info = ip.structInfo(ty);
    const id = @backingInt(ty);
    for (info.field_names, 0..) |name, i| {
        try w.print("@.tag_name.{d}.{d} = private unnamed_addr constant ", .{ id, i });
        try m.nameBytes(w, ip.stringSlice(name));
    }
    const int = try m.typeText(ty);
    try w.print("define internal fastcc {{ ptr, i64 }} @.tag_name.{d}({s} %tag) #{d} {{\n  switch {s} %tag, label %other [\n", .{ id, int, try m.attributeGroup(.root, false), int });
    for (info.field_defaults, 0..) |tag, i| try w.print("    {s} {s}, label %name{d}\n", .{ int, try m.constant(tag), i });
    try w.writeAll("  ]\n");
    for (info.field_names, 0..) |name, i| try w.print("name{d}:\n  ret {{ ptr, i64 }} {{ ptr @.tag_name.{d}.{d}, i64 {d} }}\n", .{ i, id, i, ip.stringSlice(name).len });
    try w.writeAll("other:\n  unreachable\n}\n");
}

// -- Debug info ------------------------------------------------------------------

pub fn newMetadata(m: *Module) Error!u32 {
    const id = m.metadata_len;
    m.metadata_len += 1;
    try m.metadata.writer.print("!{d} = ", .{id});
    return id;
}

/// The line, from 0, of the declaration that a function's positions are
/// relative to.
pub fn baseLine(m: *const Module, func: Index) u32 {
    const nav = m.ip.getNav(m.ip.keyPayload(.func, func).owner_nav);
    return m.zcu.file(nav.file).zir.getDeclaration(nav.zir_inst).src_line;
}

pub fn subprogram(m: *Module, func: Index) Error!u32 {
    if (m.subprograms.get(func)) |id| return id;
    const ip = m.ip;
    const f = ip.keyPayload(.func, func);
    const nav = ip.getNav(f.owner_nav);
    const file = m.files.get(nav.file) orelse file: {
        const id = try m.newMetadata();
        const w = &m.metadata.writer;
        try w.writeAll("!DIFile(filename: \"");
        try escape(w, m.zcu.file(nav.file).display_path);
        try w.writeAll("\", directory: \"");
        try escape(w, m.options.comp_dir);
        try w.writeAll("\")\n");
        try m.files.put(m.gpa, nav.file, id);
        break :file id;
    };
    const id = try m.newMetadata();
    const w = &m.metadata.writer;
    try w.writeAll("distinct !DISubprogram(name: \"");
    try escape(w, ip.stringSlice(nav.name));
    // As Emit names an instance of a generic function.
    if (f.generic_owner != .none) try w.print("__func_{x:0>8}", .{@as(u32, @truncate(ip.stableHash(func)))});
    const line = m.baseLine(func) + 1;
    try w.print("\", scope: !{d}, file: !{d}, line: {d}, type: !2, scopeLine: {d}, spFlags: DISPFlagLocalToUnit | DISPFlagDefinition | DISPFlagOptimized, unit: !0)\n", .{ file, file, line, line });
    try m.subprograms.put(m.gpa, func, id);
    return id;
}
