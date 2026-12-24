//! The LLVM IR text of one function body (see `Module`).
//!
//! Scalars, slices, and optionals and error unions of them are LLVM values.
//! Every other value is a pointer to memory that holds it and that nothing
//! writes again: a load of a struct copies it into the frame, a field of it
//! is an offset, and LLVM removes the copies that no store tells apart.

const std = @import("std");
const Io = std.Io;
const Writer = Io.Writer;
const Allocator = std.mem.Allocator;

const Ssa = @import("../codegen/Ssa.zig");
const c_abi = @import("../codegen/x86_64/c_abi.zig");
const InternPool = @import("../InternPool.zig");
const Index = InternPool.Index;
const Ir = @import("../Ir.zig");
const Inst = Ir.Inst;
const Ref = Inst.Ref;
const IrPrint = @import("../Ir/print.zig");
const Type = @import("../Type.zig");
const Module = @import("Module.zig");
const Error = Module.Error;

const FuncGen = @This();

m: *Module,
ip: *const InternPool,
ir: *const Ir,
arena: Allocator,
/// The body after the entry block, and the entry block's allocas.
w: *Writer,
allocas: *Writer,
values: std.AutoHashMapUnmanaged(Inst.Index, Value),
blocks: std.AutoHashMapUnmanaged(Inst.Index, Block),
/// The two-part values made here, by name, in the order of the body.
pairs: std.array_hash_map.String(Pair),
next: u32,
/// The label of the basic block being written.
current: []const u8,
cc: InternPool.CallingConvention,
return_type: Index,
/// Where a result returned in memory goes; empty if there is none.
return_pointer: []const u8,
/// The error return trace that this function passes on: its first
/// parameter, or what `set_err_return_trace` set.
trace: []const u8,
/// The body reads or writes address 0.
null_is_valid: bool,
scopes: std.ArrayList(Scope),
line: u32,
column: u32,
/// The current instruction's `!dbg` attachment.
location: []const u8,
/// The current instruction's: ` fast` in float operations under
/// `@setFloatMode(.optimized)`, else empty.
fast: []const u8,
/// How often each instruction is an operand of one that is `written`.
uses: []u32,
/// What gets lowered: neither sides of branches that `prove` decided, nor
/// what only they or the decided conditions used.
written: std.bit_set.Dynamic,
/// Whole stores to each `const` local.
const_stores: std.AutoHashMapUnmanaged(Inst.Index, u32),
/// The body being written, by a number of its own, and what follows the
/// current instruction in it.
body: u32,
bodies: u32,
rest: []const Inst.Index,
/// `const` locals without memory yet, and the body each is in. One
/// initialized from a value in memory is that memory.
unplaced: std.AutoHashMapUnmanaged(Inst.Index, u32),
/// Loads, and parts of them, that are still the memory they read
/// (`readInPlace`).
in_place: std.AutoHashMapUnmanaged(Inst.Index, void),
/// A local or value that a `ret` returns, and where it is in the memory for
/// the result from the start.
returned: ?Inst.Index,
returned_at: []const u8,
/// The basic block being written has ended: nothing runs until `start`.
ended: bool,
/// The labeled switches being lowered, by their loop.
dispatches: std.AutoHashMapUnmanaged(Inst.Index, Dispatch),
/// The store just lowered.
stored: ?@FieldType(Inst.Data, "bin_op"),

const Value = union(enum) {
    none,
    value: []const u8,
    memory: []const u8,
    /// `{ iN, i1 }`: the tuple of an `*_with_overflow`.
    overflow: []const u8,
};

const Block = struct {
    ty: Index,
    /// Where results held in memory are copied, if they are small.
    slot: []const u8,
    exits: u32,
    incoming: std.ArrayList(struct { text: []const u8, from: []const u8 }),
};

/// The parts of a value, and the bytes of the body that put it together.
const Pair = struct { parts: [2][]const u8, begin: usize, end: usize, unused: bool = false };

/// A function whose code is inlined here, and where; the function itself is
/// the first.
const Scope = struct { subprogram: u32, base_line: u32, call: ?u32, line: u32, column: u32 };

pub fn generate(m: *Module, ir: *const Ir) Error!void {
    var arena: std.heap.ArenaAllocator = .init(m.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var body: Writer.Allocating = .init(m.gpa);
    defer body.deinit();
    var allocas: Writer.Allocating = .init(m.gpa);
    defer allocas.deinit();
    const func = m.ip.keyPayload(.func, ir.func);
    const ty = m.ip.keyPayload(.func_type, func.ty);
    var f: FuncGen = .{
        .m = m,
        .ip = m.ip,
        .ir = ir,
        .arena = a,
        .w = &body.writer,
        .allocas = &allocas.writer,
        .values = .empty,
        .blocks = .empty,
        .pairs = .empty,
        .next = 0,
        .current = "start",
        .cc = convention(ty.cc),
        .return_type = ty.return_type,
        .return_pointer = "",
        .trace = "null",
        .null_is_valid = false,
        .scopes = .empty,
        .line = 0,
        .column = 0,
        .location = "",
        .fast = "",
        .uses = &.{},
        .written = try .initEmpty(a, ir.instructions.len),
        .const_stores = .empty,
        .body = 0,
        .bodies = 0,
        .rest = &.{},
        .unplaced = .empty,
        .in_place = .empty,
        .returned = null,
        .returned_at = "",
        .ended = false,
        .dispatches = .empty,
        .stored = null,
    };
    try f.countUses();
    const subprogram = if (m.options.debug_info) try m.subprogram(ir.func) else 0;
    try f.scopes.append(a, .{ .subprogram = subprogram, .base_line = m.baseLine(ir.func), .call = null, .line = 0, .column = 0 });
    try f.locate();
    var head: Writer.Allocating = .init(a);
    try f.signature(&head.writer, func, ty);
    if (f.returned) |i| {
        const child = if (ir.instructions.items(.tag)[@backingInt(i)] == .alloc) Type.ptrInfo(f.ip, ir.instructions.items(.data)[@backingInt(i)].ty).child else ir.typeOfIndex(i, f.ip);
        const wrapped = Type.class(f.ip, f.return_type) == .error_union and f.ip.keyPayload(.error_union_type, f.return_type).payload_type == child;
        f.returned_at = try f.offset(f.return_pointer, if (wrapped) Type.errorUnionLayout(f.ip, f.return_type).payload_offset else 0);
    }
    try f.lowerBody(ir.mainBody());
    const out = &m.functions.writer;
    try out.print("{s} unnamed_addr #{d}{s}{s}{s}{s}{s} {{\nentry:\n{s}  br label %start{s}\nstart:\n", .{
        head.written(),
        try m.attributeGroup(m.zcu.file(m.ip.getNav(func.owner_nav).file).module, ty.cc == .naked),
        if (ir.disable_intrinsics) " \"no-builtins\"" else "",
        if (f.null_is_valid) " null_pointer_is_valid" else "",
        if (ir.cold and m.options.facts.hints) " cold" else "",
        try f.functionAttributes(ty, func),
        if (m.options.debug_info) try a.print(" !dbg !{d}", .{subprogram}) else "",
        allocas.written(),
        f.location,
    });
    try f.dropUnusedPairs(body.written(), out);
    try out.writeAll("}\n");
}

fn functionAttributes(f: *FuncGen, ty: InternPool.FuncType, func: InternPool.Func) Error![]const u8 {
    const zir = &f.m.zcu.file(f.ip.getNav(func.owner_nav).file).zir;
    const i = @backingInt(func.zir_inst);
    const no_inline = zir.instructions.items(.tag)[i] == .func_fancy and
        zir.extraData(std.zig.Zir.Inst.FuncFancy, zir.instructions.items(.data)[i].pl_node.payload_index).data.bits.is_noinline;
    const nav = f.ip.getNav(func.owner_nav);
    return f.arena.print("{s}{s}{s}", .{
        if (ty.cc == .naked) " naked noinline" else if (no_inline) " noinline" else "",
        if (ty.return_type == .noreturn_type) " noreturn" else "",
        if (nav.alignment != 0) try f.arena.print(" align {d}", .{nav.alignment}) else "",
    });
}

fn unsupported(f: *FuncGen, comptime fmt: []const u8, args: anytype) Error {
    return f.m.unsupported(fmt, args);
}

// -- Text ------------------------------------------------------------------------

/// A new instruction without a result.
fn put(f: *FuncGen, comptime fmt: []const u8, args: anytype) Error!void {
    try f.w.print("  " ++ fmt, args);
    try f.w.writeAll(f.location);
    try f.w.writeByte('\n');
}

/// A new instruction's result.
fn def(f: *FuncGen, comptime fmt: []const u8, args: anytype) Error![]const u8 {
    const name = try f.newName("t");
    try f.put("{s} = " ++ fmt, .{name} ++ args);
    return name;
}

fn newName(f: *FuncGen, prefix: []const u8) Error![]const u8 {
    f.next += 1;
    return f.arena.print("%{s}{d}", .{ prefix, f.next });
}

/// Starts the basic block `label`, a `newName("l")`.
fn start(f: *FuncGen, label: []const u8) Error!void {
    try f.w.print("{s}:\n", .{label[1..]});
    f.current = label[1..];
    f.ended = false;
}

/// The last instruction of a basic block.
fn terminate(f: *FuncGen, comptime fmt: []const u8, args: anytype) Error!void {
    try f.put(fmt, args);
    f.ended = true;
}

fn slot(f: *FuncGen, size: u64, alignment: u64) Error![]const u8 {
    const s = try f.newName("s");
    try f.allocas.print("  {s} = alloca [{d} x i8], align {d}\n", .{ s, size, alignment });
    return s;
}

fn slotFor(f: *FuncGen, ty: Index) Error![]const u8 {
    return f.slot(Type.abiSize(f.ip, ty), f.m.alignOf(ty));
}

fn text(f: *FuncGen, ty: Index) Error![]const u8 {
    return f.m.typeText(ty);
}

fn offset(f: *FuncGen, base: []const u8, bytes: u64) Error![]const u8 {
    if (bytes == 0) return base;
    return f.def("getelementptr inbounds{s} i8, ptr {s}, i64 {d}", .{ if (f.m.options.facts.no_wrap) " nuw" else "", base, bytes });
}

fn locate(f: *FuncGen) Error!void {
    if (!f.m.options.debug_info) return;
    const s = f.scopes.items[f.scopes.items.len - 1];
    const id = try f.m.newMetadata();
    try f.m.metadata.writer.print("!DILocation(line: {d}, column: {d}, scope: !{d}", .{ s.base_line +% f.line + 1, f.column + 1, s.subprogram });
    if (s.call) |c| try f.m.metadata.writer.print(", inlinedAt: !{d}", .{c});
    try f.m.metadata.writer.writeAll(")\n");
    f.location = try f.arena.print(", !dbg !{d}", .{id});
}

// -- Values ------------------------------------------------------------------------

fn typeOf(f: *const FuncGen, ref: Ref) Index {
    return f.ir.typeOf(ref, f.ip);
}

fn get(f: *FuncGen, ref: Ref) Error!Value {
    if (ref.toIndex()) |i| {
        if (f.unplaced.remove(i)) try f.place(i);
        return f.values.get(i) orelse .none;
    }
    const val = ref.toInterned().?;
    const ty = f.ip.typeOf(val);
    return switch (f.m.repr(ty)) {
        .none => .none,
        .value => .{ .value = try f.m.constant(val) },
        .memory => .{ .memory = if (!f.m.options.safe and f.ip.keyTag(val) == .undef) try f.slotFor(ty) else try f.m.constantSymbol(val, 0) },
    };
}

/// Gives local `inst` memory of its own.
fn place(f: *FuncGen, inst: Inst.Index) Error!void {
    if (f.returned == inst) return f.set(inst, .{ .value = f.returned_at });
    const p = Type.ptrInfo(f.ip, f.ir.instructions.items(.data)[@backingInt(inst)].ty);
    try f.set(inst, .{ .value = try f.slot(if (Type.hasRuntimeBits(f.ip, p.child)) Type.abiSize(f.ip, p.child) else 0, f.m.pointeeAlign(p)) });
}

fn countUses(f: *FuncGen) Error!void {
    const tags = f.ir.instructions.items(.tag);
    const datas = f.ir.instructions.items(.data);
    const uses = try f.arena.alloc(u32, tags.len);
    @memset(uses, 0);
    f.uses = uses;
    const Walk = struct {
        const Self = @This();
        f: *FuncGen,
        pub fn visit(w: Self, ir: *const Ir, body: []const Inst.Index) void {
            for (body) |i| {
                w.f.written.set(@backingInt(i));
                Ssa.forEachOperand(ir, i, w);
                if (ir.instructions.items(.tag)[@backingInt(i)] == .cond_br) {
                    if (w.f.decided(ir.instructions.items(.data)[@backingInt(i)].pl_op)) |taken| {
                        w.visit(ir, taken);
                        continue;
                    }
                }
                Ssa.forEachBody(ir, i, w);
            }
        }
        pub fn use(w: Self, ref: Ref) void {
            if (ref.toIndex()) |i| w.f.uses[@backingInt(i)] += 1;
        }
    };
    Walk.visit(.{ .f = f }, f.ir, f.ir.mainBody());
    if (f.m.options.prune) {
        // Dropping one value may leave its operands without a use.
        var unused: std.ArrayList(Inst.Index) = .empty;
        const Drop = struct {
            const Self = @This();
            f: *FuncGen,
            unused: *std.ArrayList(Inst.Index),
            failed: *bool,
            pub fn use(d: Self, ref: Ref) void {
                const i = ref.toIndex() orelse return;
                d.f.uses[@backingInt(i)] -= 1;
                if (d.f.uses[@backingInt(i)] == 0) d.unused.append(d.f.arena, i) catch {
                    d.failed.* = true;
                };
            }
        };
        var failed = false;
        var it = f.written.iterator(.{});
        while (it.next()) |i| if (uses[i] == 0) try unused.append(f.arena, @fromBackingInt(@intCast(i)));
        while (unused.pop()) |i| {
            if (!f.written.isSet(@backingInt(i)) or !f.droppable(i)) continue;
            f.written.unset(@backingInt(i));
            Ssa.forEachOperand(f.ir, i, Drop{ .f = f, .unused = &unused, .failed = &failed });
            if (failed) return error.OutOfMemory;
        }
    }
    for (tags, datas, 0..) |tag, data, i| {
        if (tag != .store or !f.written.isSet(i)) continue;
        const local = data.bin_op.lhs.toIndex() orelse continue;
        if (tags[@backingInt(local)] != .alloc) continue;
        const p = Type.ptrInfo(f.ip, datas[@backingInt(local)].ty);
        if (!p.flags.is_const or p.flags.is_volatile or f.m.repr(p.child) != .memory or f.m.pointeeAlign(p) > f.m.alignOf(p.child)) continue;
        const gop = try f.const_stores.getOrPutValue(f.arena, local, 0);
        // Undefined memory is not another value's.
        gop.value_ptr.* += if (data.bin_op.rhs.toInterned()) |v| if (f.ip.keyTag(v) == .undef) 2 else 1 else 1;
    }
    if (f.m.options.in_result) f.findReturned();
}

/// Chooses what is in the memory for the result from the start: what the
/// last `ret` of a local or value in memory returns. Another `ret` copies
/// over it, and nothing reads it after that.
fn findReturned(f: *FuncGen) void {
    if (f.cc != .auto or f.m.repr(f.return_type) != .memory) return;
    const Walk = struct {
        const Self = @This();
        f: *FuncGen,
        pub fn visit(w: Self, ir: *const Ir, body: []const Inst.Index) void {
            for (body, 0..) |i, at| {
                if (!w.f.written.isSet(@backingInt(i))) continue;
                if (ir.instructions.items(.tag)[@backingInt(i)] != .ret) {
                    Ssa.forEachBody(ir, i, w);
                } else if (ir.instructions.items(.data)[@backingInt(i)].un_op.toIndex()) |value| {
                    w.f.returned = w.f.returnedBy(body[0..at], value) orelse w.f.returned;
                }
            }
        }
    };
    Walk.visit(.{ .f = f }, f.ir, f.ir.mainBody());
    // A local has its memory before its first store.
    if (f.returned) |source| _ = f.const_stores.remove(source);
}

/// Bytes that LLVM copies in a few vector registers.
const small_result = 128;

/// What a `ret` of `whole` after `before` returns: a local, or a value when
/// the local may change between loading and returning it, since that takes a
/// copy.
fn returnedBy(f: *const FuncGen, before: []const Inst.Index, whole: Inst.Index) ?Inst.Index {
    const tags = f.ir.instructions.items(.tag);
    const datas = f.ir.instructions.items(.data);
    const value = if (f.wrapsInMemory(whole)) datas[@backingInt(whole)].ty_op.operand.toIndex() orelse return null else whole;
    switch (tags[@backingInt(value)]) {
        .load => {},
        .aggregate_init, .union_init, .call => return value,
        else => return null,
    }
    const local = datas[@backingInt(value)].ty_op.operand.toIndex() orelse return value;
    if (tags[@backingInt(local)] != .alloc or datas[@backingInt(local)].ty == .none) return value;
    const p = Type.ptrInfo(f.ip, datas[@backingInt(local)].ty);
    // LLVM keeps a local's fields in registers only while the local is this
    // function's own memory, which gains more than one small copy costs.
    if (Type.abiSize(f.ip, p.child) <= small_result) return value;
    if (p.flags.is_volatile or p.child != datas[@backingInt(value)].ty_op.ty or f.m.pointeeAlign(p) > f.m.alignOf(p.child)) return value;
    var it = std.mem.reverseIterator(before);
    while (it.next()) |i| {
        if (i == value) return local;
        if (i != whole and tags[@backingInt(i)] != .dbg_stmt and f.written.isSet(@backingInt(i))) return value;
    }
    return value;
}

/// Memory for the value of `inst`.
fn slotOf(f: *FuncGen, inst: Inst.Index, ty: Index) Error![]const u8 {
    return if (f.returned == inst) f.returned_at else f.slotFor(ty);
}

/// Whether `inst` puts a value in memory into an optional or error union.
fn wrapsInMemory(f: *const FuncGen, inst: Inst.Index) bool {
    const data = f.ir.instructions.items(.data)[@backingInt(inst)];
    return switch (f.ir.instructions.items(.tag)[@backingInt(inst)]) {
        .wrap_optional => !Type.optionalReprIsPayload(f.ip, Type.childType(f.ip, data.ty_op.ty)) and f.m.repr(f.typeOf(data.ty_op.operand)) == .memory,
        .wrap_errunion_payload => f.m.repr(f.typeOf(data.ty_op.operand)) == .memory,
        else => false,
    };
}

/// The side of a branch that always runs, when `prove` decided it.
fn decided(f: *const FuncGen, data: @FieldType(Inst.Data, "pl_op")) ?[]const Inst.Index {
    if (!f.m.options.prune) return null;
    const cond = data.operand.toInterned() orelse return null;
    if (cond != .bool_true and cond != .bool_false) return null;
    const x = f.ir.extraData(Ir.CondBr, data.payload);
    const then = f.ir.bodySlice(x.end, x.data.then_body_len);
    return if (cond == .bool_true) then else f.ir.bodySlice(x.end + then.len, x.data.else_body_len);
}

/// Whether `inst` only makes a value, so that without a use it needs no
/// code.
fn droppable(f: *const FuncGen, inst: Inst.Index) bool {
    const data = f.ir.instructions.items(.data)[@backingInt(inst)];
    const tag = f.ir.instructions.items(.tag)[@backingInt(inst)];
    return onlyValue(tag) or switch (tag) {
        .load => !Type.ptrInfo(f.ip, f.typeOf(data.ty_op.operand)).flags.is_volatile,
        .add_with_overflow, .sub_with_overflow, .mul_with_overflow => true,
        .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq, .cmp_vector => true,
        .int_from_bool, .int_from_ptr, .ptr_from_int => true,
        .struct_field_ptr, .ptr_elem_ptr, .slice_elem_ptr, .slice_ptr, .slice_len, .slice, .ptr_add => true,
        .is_null, .is_non_null, .is_err, .is_non_err, .optional_payload_ptr => true,
        .unwrap_errunion_err, .unwrap_errunion_payload_ptr, .unwrap_errunion_err_ptr => true,
        .wrap_optional, .wrap_errunion_payload, .wrap_errunion_err => true,
        else => false,
    };
}

/// Whether nothing writes the memory `ptr` points to after the first load
/// through it: it is in a `const`.
fn immutable(f: *const FuncGen, ptr: Ref) bool {
    var ref = ptr;
    while (ref.toIndex()) |i| {
        const data = f.ir.instructions.items(.data)[@backingInt(i)];
        switch (f.ir.instructions.items(.tag)[@backingInt(i)]) {
            .alloc => return data.ty != .none and Type.ptrInfo(f.ip, data.ty).flags.is_const,
            .struct_field_ptr => ref = f.ir.extraData(Ir.StructField, data.ty_pl.payload).data.operand,
            else => return false,
        }
    }
    return false;
}

/// Whether all that uses the value that `load` reads, an aggregate in
/// memory, comes before anything can write that memory, so that it needs no
/// copy. Finds the uses in what follows the load in its body.
fn readInPlace(f: *FuncGen, load_inst: Inst.Index) Error!bool {
    const tags = f.ir.instructions.items(.tag);
    var parts: [8]Inst.Index = undefined;
    parts[0] = load_inst;
    var len: usize = 1;
    var pending = f.uses[@backingInt(load_inst)];
    const Hits = struct {
        const Self = @This();
        parts: []const Inst.Index,
        n: *u32,
        pub fn use(h: Self, ref: Ref) void {
            const i = ref.toIndex() orelse return;
            for (h.parts) |p| if (p == i) {
                h.n.* += 1;
            };
        }
    };
    const near = 64;
    for (f.rest[0..@min(f.rest.len, near)]) |i| {
        if (pending == 0) break;
        if (!f.written.isSet(@backingInt(i))) continue;
        var hits: u32 = 0;
        Ssa.forEachOperand(f.ir, i, Hits{ .parts = parts[0..len], .n = &hits });
        const tag = tags[@backingInt(i)];
        switch (tag) {
            .store => {
                if (hits != pending) return false;
                const local = f.ir.instructions.items(.data)[@backingInt(i)].bin_op.lhs.toIndex();
                if (local) |l| if (f.const_stores.get(l) == 1) return false;
                pending = 0;
            },
            // These copy it at once.
            .ret, .wrap_optional, .wrap_errunion_payload, .aggregate_init, .union_init => {
                if (tag == .ret and hits != pending) return false;
                pending -= hits;
            },
            .struct_field_val, .array_elem_val, .optional_payload, .unwrap_errunion_payload, .unwrap_errunion_err, .bitcast, .get_union_tag, .is_null, .is_non_null, .is_err, .is_non_err => {
                if (hits == 0) continue;
                pending -= hits;
                // A part in memory is that memory too.
                if (f.m.repr(f.ir.typeOfIndex(i, f.ip)) != .memory) continue;
                if (len == parts.len) return false;
                parts[len] = i;
                len += 1;
                pending += f.uses[@backingInt(i)];
            },
            .alloc, .dbg_stmt, .struct_field_ptr, .ptr_elem_ptr, .slice_elem_ptr, .slice_ptr, .slice_len, .slice, .ptr_add, .int_from_ptr, .ptr_from_int, .int_from_bool, .load => if (hits != 0) return false,
            .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq, .wrap_errunion_err, .optional_payload_ptr, .unwrap_errunion_payload_ptr => if (hits != 0) return false,
            else => if (hits != 0 or !onlyValue(tag)) return false,
        }
    }
    if (pending != 0) return false;
    for (parts[0..len]) |i| try f.in_place.put(f.arena, i, {});
    return true;
}

/// The text of a value held as one.
fn operand(f: *FuncGen, ref: Ref) Error![]const u8 {
    return switch (try f.get(ref)) {
        .value => |v| v,
        else => f.unsupported("a use of a '{t}' value of class '{t}' as an operand", .{ f.tagOf(ref), Type.class(f.ip, f.typeOf(ref)) }),
    };
}

/// A pointer to a value held in memory.
fn memory(f: *FuncGen, ref: Ref) Error![]const u8 {
    switch (try f.get(ref)) {
        .memory => |p| return p,
        .overflow => |v| {
            const ty = f.typeOf(ref);
            const s = try f.slotFor(ty);
            const int = Type.fieldType(f.ip, ty, 0);
            const wrapped = try f.def("extractvalue {{ {s}, i1 }} {s}, 0", .{ try f.text(int), v });
            const bit = try f.def("extractvalue {{ {s}, i1 }} {s}, 1", .{ try f.text(int), v });
            try f.store(int, .{ .value = wrapped }, s, .{ .alignment = f.m.alignOf(ty) });
            const at = Type.fieldOffset(f.ip, ty, 1);
            try f.store(.u1_type, .{ .value = bit }, try f.offset(s, at), .{ .alignment = 1 });
            return s;
        },
        else => return f.unsupported("a use of a '{t}' value of class '{t}' in memory", .{ f.tagOf(ref), Type.class(f.ip, f.typeOf(ref)) }),
    }
}

fn tagOf(f: *const FuncGen, ref: Ref) Inst.Tag {
    return f.ir.instructions.items(.tag)[@backingInt(ref.toIndex() orelse return .arg)];
}

fn set(f: *FuncGen, inst: Inst.Index, v: Value) Error!void {
    try f.values.put(f.arena, inst, v);
}

/// `v` as a pointer to memory, whichever way it is held.
fn spill(f: *FuncGen, ty: Index, v: Value) Error![]const u8 {
    if (v == .memory) return v.memory;
    const s = try f.slotFor(ty);
    try f.store(ty, v, s, .{ .alignment = f.m.alignOf(ty) });
    return s;
}

// -- Memory ------------------------------------------------------------------------

// ast-grep-ignore: public-struct-field-default -- options bag: ordinary memory
const Access = struct { alignment: u64, is_volatile: bool = false };

fn access(f: *FuncGen, ptr: Index) Error!Access {
    const p = Type.ptrInfo(f.ip, ptr);
    if (p.packed_offset.host_size != 0 or p.flags.vector_index != 0) return f.unsupported("an access through a pointer to bits", .{});
    if (p.flags.address_space != .generic) return f.unsupported("address space '{t}'", .{p.flags.address_space});
    if (p.flags.is_allowzero or p.flags.size == .c) f.null_is_valid = true;
    return .{ .alignment = f.m.pointeeAlign(p), .is_volatile = p.flags.is_volatile };
}

/// The access to a part `bytes` from the start of what `a` accesses.
fn part(a: Access, bytes: u64) Access {
    return .{ .alignment = if (bytes == 0) a.alignment else @min(a.alignment, @as(u64, 1) << @intCast(@ctz(bytes))), .is_volatile = a.is_volatile };
}

fn copy(f: *FuncGen, dst: []const u8, to: Access, src: []const u8, from: Access, size: u64) Error!void {
    if (std.mem.eql(u8, dst, src)) return;
    try f.put("call void @llvm.memcpy.p0.p0.i64(ptr align {d} {s}, ptr align {d} {s}, i64 {d}, i1 {})", .{ to.alignment, dst, from.alignment, src, size, to.is_volatile or from.is_volatile });
}

fn load(f: *FuncGen, ty: Index, ptr: []const u8, a: Access) Error!Value {
    switch (f.m.repr(ty)) {
        .none => return .none,
        .value => return .{ .value = try f.loadValue(ty, ptr, a) },
        .memory => {
            const s = try f.slotFor(ty);
            try f.copy(s, .{ .alignment = f.m.alignOf(ty) }, ptr, a, Type.abiSize(f.ip, ty));
            return .{ .memory = s };
        },
    }
}

fn volatileText(a: Access) []const u8 {
    return if (a.is_volatile) "volatile " else "";
}

fn loadValue(f: *FuncGen, ty: Index, ptr: []const u8, a: Access) Error![]const u8 {
    const ip = f.ip;
    const vol = volatileText(a);
    if (f.m.isSlice(ty)) {
        const p = try f.def("load {s}ptr, ptr {s}, align {d}", .{ vol, ptr, a.alignment });
        const len = try f.def("load {s}i64, ptr {s}, align {d}", .{ vol, try f.offset(ptr, 8), part(a, 8).alignment });
        return f.pair("{ ptr, i64 }", "ptr", p, "i64", len);
    }
    const class = Type.class(ip, ty);
    if (class == .optional and !Type.optionalReprIsPayload(ip, Type.childType(ip, ty))) {
        const child = Type.childType(ip, ty);
        const at = Type.abiSize(ip, child);
        const flag = try f.loadValue(.bool_type, try f.offset(ptr, at), part(a, at));
        if (f.m.repr(child) == .none) return flag;
        return f.pair(try f.text(ty), try f.text(child), try f.loadValue(child, ptr, a), "i1", flag);
    }
    if (class == .error_union) {
        const layout = Type.errorUnionLayout(ip, ty);
        const payload = ip.keyPayload(.error_union_type, ty).payload_type;
        const code = try f.def("load {s}i16, ptr {s}, align {d}", .{ vol, try f.offset(ptr, layout.err_offset), part(a, layout.err_offset).alignment });
        if (f.m.repr(payload) == .none) return code;
        return f.pair(try f.text(ty), try f.text(payload), try f.loadValue(payload, try f.offset(ptr, layout.payload_offset), part(a, layout.payload_offset)), "i16", code);
    }
    if (class == .vector) {
        const v = ip.keyPayload(.vector_type, ty);
        if (v.child == .bool_type) {
            const bytes = (v.len + 7) / 8;
            const bits = try f.def("load {s}i{d}, ptr {s}, align {d}", .{ vol, bytes * 8, ptr, a.alignment });
            const low = if (bytes * 8 == v.len) bits else try f.def("trunc i{d} {s} to i{d}", .{ bytes * 8, bits, v.len });
            return f.def("bitcast i{d} {s} to <{d} x i1>", .{ v.len, low, v.len });
        }
        if (isX87(ip, v.child)) {
            var whole: []const u8 = "poison";
            for (0..v.len) |i| {
                const elem = try f.loadValue(v.child, try f.offset(ptr, i * 16), part(a, i * 16));
                whole = try f.def("insertelement {s} {s}, x86_fp80 {s}, i64 {d}", .{ try f.text(ty), whole, elem, i });
            }
            return whole;
        }
    }
    const elem = Type.scalarType(ip, ty);
    const bits = f.m.intBits(elem) orelse return f.def("load {s}{s}, ptr {s}, align {d}", .{ vol, try f.text(ty), ptr, a.alignment });
    const bytes = Type.abiSize(ip, elem);
    const held = try f.heldType(ty);
    const raw = try f.def("load {s}{s}, ptr {s}, align {d}{s}", .{ vol, held, ptr, a.alignment, if (elem == .bool_type and !f.m.options.safe and f.m.options.facts.ranges) ", !range !{i8 0, i8 2}" else "" });
    if (bytes * 8 == bits) return raw;
    // Memory extends the value to whole bytes, unless it is undefined.
    const flag = if (f.m.options.safe or !f.m.options.facts.no_wrap) "" else if (f.m.isSigned(elem)) "nsw " else "nuw ";
    return f.def("trunc {s}{s} {s} to {s}", .{ flag, held, raw, try f.text(ty) });
}

/// f80 and a `c_longdouble` like it: 10 bytes in 16, which LLVM packs in a
/// vector and Zig does not.
fn isX87(ip: *const InternPool, ty: Index) bool {
    return Type.class(ip, ty) == .float and Type.floatBits(ip, ty) == 80;
}

/// The type whose memory layout LLVM and Zig agree on for integers of type
/// `ty`, or vectors of them.
fn heldType(f: *FuncGen, ty: Index) Error![]const u8 {
    const elem = Type.scalarType(f.ip, ty);
    const bits = Type.abiSize(f.ip, elem) * 8;
    if (elem == ty) return f.arena.print("i{d}", .{bits});
    return f.arena.print("<{d} x i{d}>", .{ f.ip.keyPayload(.vector_type, ty).len, bits });
}

fn store(f: *FuncGen, ty: Index, v: Value, ptr: []const u8, a: Access) Error!void {
    const ip = f.ip;
    const vol = volatileText(a);
    const value = switch (v) {
        .none => return,
        .memory => |src| return f.copy(ptr, a, src, .{ .alignment = f.m.alignOf(ty) }, Type.abiSize(ip, ty)),
        .overflow => unreachable, // `memory` spills it
        .value => |x| x,
    };
    const whole = try f.text(ty);
    if (f.m.isSlice(ty)) {
        const p = try f.extract("{ ptr, i64 }", value, 0);
        const len = try f.extract("{ ptr, i64 }", value, 1);
        try f.put("store {s}ptr {s}, ptr {s}, align {d}", .{ vol, p, ptr, a.alignment });
        return f.put("store {s}i64 {s}, ptr {s}, align {d}", .{ vol, len, try f.offset(ptr, 8), part(a, 8).alignment });
    }
    const class = Type.class(ip, ty);
    if (class == .optional and !Type.optionalReprIsPayload(ip, Type.childType(ip, ty))) {
        const child = Type.childType(ip, ty);
        const at = Type.abiSize(ip, child);
        const flag_at = try f.offset(ptr, at);
        if (f.m.repr(child) == .none) return f.store(.bool_type, v, flag_at, part(a, at));
        try f.store(child, .{ .value = try f.extract(whole, value, 0) }, ptr, a);
        return f.store(.bool_type, .{ .value = try f.extract(whole, value, 1) }, flag_at, part(a, at));
    }
    if (class == .error_union) {
        const layout = Type.errorUnionLayout(ip, ty);
        const payload = ip.keyPayload(.error_union_type, ty).payload_type;
        const code_at = try f.offset(ptr, layout.err_offset);
        const code_align = part(a, layout.err_offset).alignment;
        if (f.m.repr(payload) == .none) return f.put("store {s}i16 {s}, ptr {s}, align {d}", .{ vol, value, code_at, code_align });
        const code = try f.extract(whole, value, 1);
        try f.put("store {s}i16 {s}, ptr {s}, align {d}", .{ vol, code, code_at, code_align });
        return f.store(payload, .{ .value = try f.extract(whole, value, 0) }, try f.offset(ptr, layout.payload_offset), part(a, layout.payload_offset));
    }
    if (class == .vector) {
        const x = ip.keyPayload(.vector_type, ty);
        if (x.child == .bool_type) {
            const bytes = (x.len + 7) / 8;
            const bits = try f.def("bitcast {s} {s} to i{d}", .{ whole, value, x.len });
            const wide = if (bytes * 8 == x.len) bits else try f.def("zext i{d} {s} to i{d}", .{ x.len, bits, bytes * 8 });
            return f.put("store {s}i{d} {s}, ptr {s}, align {d}", .{ vol, bytes * 8, wide, ptr, a.alignment });
        }
        if (isX87(ip, x.child)) {
            for (0..x.len) |i| {
                const elem = try f.def("extractelement {s} {s}, i64 {d}", .{ whole, value, i });
                try f.store(x.child, .{ .value = elem }, try f.offset(ptr, i * 16), part(a, i * 16));
            }
            return;
        }
    }
    const elem = Type.scalarType(ip, ty);
    if (f.m.intBits(elem)) |bits| if (Type.abiSize(ip, elem) * 8 != bits) {
        const held = try f.heldType(ty);
        const wide = try f.def("{s} {s} {s} to {s}", .{ if (f.m.isSigned(elem)) "sext" else "zext", whole, value, held });
        return f.put("store {s}{s} {s}, ptr {s}, align {d}", .{ vol, held, wide, ptr, a.alignment });
    };
    try f.put("store {s}{s} {s}, ptr {s}, align {d}", .{ vol, whole, value, ptr, a.alignment });
}

fn pair(f: *FuncGen, whole: []const u8, first_type: []const u8, first: []const u8, second_type: []const u8, second: []const u8) Error![]const u8 {
    const begin = f.w.end;
    const one = try f.def("insertvalue {s} poison, {s} {s}, 0", .{ whole, first_type, first });
    const both = try f.def("insertvalue {s} {s}, {s} {s}, 1", .{ whole, one, second_type, second });
    try f.pairs.put(f.arena, both, .{ .parts = .{ first, second }, .begin = begin, .end = f.w.end });
    return both;
}

/// Part `i` of `v`, a value of the two-part type `whole`. A pair made here
/// is not taken apart again, so most need no code (`dropUnusedPairs`).
fn extract(f: *FuncGen, whole: []const u8, v: []const u8, i: usize) Error![]const u8 {
    if (f.partsOf(whole, v)) |parts| return parts[i];
    return f.def("extractvalue {s} {s}, {d}", .{ whole, v, i });
}

/// The types of the parts of `whole`; the second is an `i64`, `i1` or `i16`.
fn partTypes(whole: []const u8) [2][]const u8 {
    const comma = std.mem.findScalarLast(u8, whole, ',').?;
    return .{ whole[2..comma], whole[comma + 2 .. whole.len - 2] };
}

fn partsOf(f: *const FuncGen, whole: []const u8, v: []const u8) ?[2][]const u8 {
    if (v[0] == '%') return if (f.pairs.get(v)) |p| p.parts else null;
    if (std.mem.eql(u8, v, "poison") or std.mem.eql(u8, v, "undef") or std.mem.eql(u8, v, "zeroinitializer")) return .{ v, v };
    // A constant, such as `{ ptr @.c1, i64 3 }`.
    const comma = std.mem.findScalarLast(u8, v, ',') orelse return null;
    if (!std.mem.startsWith(u8, v, "{ ") or !std.mem.endsWith(u8, v, " }")) return null;
    const texts: [2][]const u8 = .{ v[2..comma], v[comma + 2 .. v.len - 2] };
    var parts: [2][]const u8 = undefined;
    for (&parts, texts, partTypes(whole)) |*p, piece, t| {
        if (piece.len <= t.len or !std.mem.startsWith(u8, piece, t) or piece[t.len] != ' ') return null;
        p.* = piece[t.len + 1 ..];
    }
    return parts;
}

/// Writes `body` without the pairs that only `extract` read.
fn dropUnusedPairs(f: *FuncGen, body: []const u8, out: *Writer) Error!void {
    if (f.pairs.count() == 0) return out.writeAll(body);
    var uses: std.StringHashMapUnmanaged(u32) = .empty;
    const count = struct {
        fn of(g: *FuncGen, map: *std.StringHashMapUnmanaged(u32), text_: []const u8, by: i32) !void {
            var rest = text_;
            while (std.mem.findScalar(u8, rest, '%')) |at| {
                rest = rest[at..];
                const end = std.mem.findAnyPos(u8, rest, 1, " ,)}]:\n") orelse rest.len;
                if (g.pairs.contains(rest[0..end])) {
                    const n = try map.getOrPutValue(g.arena, rest[0..end], 0);
                    n.value_ptr.* = @intCast(@as(i32, @intCast(n.value_ptr.*)) + by);
                }
                rest = rest[end..];
            }
        }
    }.of;
    try count(f, &uses, body, 1);
    const names = f.pairs.keys();
    const all = f.pairs.values();
    var i = names.len;
    // A pair can hold an earlier one.
    while (i > 0) {
        i -= 1;
        // Its definition is one.
        all[i].unused = uses.get(names[i]).? == 1;
        if (all[i].unused) try count(f, &uses, body[all[i].begin..all[i].end], -1);
    }
    var at: usize = 0;
    for (all) |p| if (p.unused) {
        try out.writeAll(body[at..p.begin]);
        at = p.end;
    };
    try out.writeAll(body[at..]);
}

/// The address of element `index`, a `usize`, of `child`s at `base`.
fn element(f: *FuncGen, base: []const u8, child: Index, index: Ref) Error![]const u8 {
    const size = Type.abiSize(f.ip, child);
    if (size == 0) return base;
    return f.def("getelementptr inbounds{s} [{d} x i8], ptr {s}, i64 {s}", .{ if (f.m.options.facts.no_wrap) " nuw" else "", size, base, try f.operand(index) });
}

const Pointee = struct { base: []const u8, child: Index, access: Access };

/// The elements `ref`, a slice or a pointer to an array, vector or many
/// items, points to.
fn elements(f: *FuncGen, ref: Ref) Error!Pointee {
    const ty = f.typeOf(ref);
    const p = Type.ptrInfo(f.ip, ty);
    var base = try f.operand(ref);
    if (p.flags.size == .slice) base = try f.extract("{ ptr, i64 }", base, 0);
    const child = if (p.flags.size == .one) Type.childType(f.ip, p.child) else p.child;
    var a = try f.access(ty);
    const size = Type.abiSize(f.ip, child);
    if (size != 0) a.alignment = @min(a.alignment, @as(u64, 1) << @intCast(@ctz(size)));
    return .{ .base = base, .child = child, .access = a };
}

// -- Calls -------------------------------------------------------------------------

const Passing = union(enum) {
    none,
    /// As it is held.
    value,
    slice,
    /// `.auto`: a pointer to memory nothing writes during the call. Win64
    /// and preserve_none: a pointer to a copy.
    reference,
    /// C: a copy in the argument area.
    stack,
    /// A value in memory, as the integer or float of these types.
    pieces: [2][]const u8,
};

/// Refuses a vector that C passes or returns otherwise than bs would.
/// `variadic`: an argument without a parameter.
fn checkVector(f: *FuncGen, cc: InternPool.CallingConvention, ty: Index, variadic: bool) Error!void {
    if (cc == .auto or cc == .naked) return;
    const v = f.ip.keyAs(.vector_type, ty) orelse return;
    const why = if (cc == .x86_64_win)
        if (variadic)
            "as a variadic argument"
        else if (v.len > 1 and c_abi.isX87(f.ip, v.child))
            "of f80"
        else if (v.len > 1 and c_abi.isF128Vector(f.ip, ty))
            // LLVM 23 returns them in memory, and Clang 22 in registers.
            "of f128 in the Windows calling convention"
        else
            return
    else if (cc == .x86_64_preserve_none and v.child == .bool_type and v.len > 64)
        // LLVM crashes on some functions of several, in Clang too.
        "of over 64 bools with preserve_none"
    else
        c_abi.unsupportedVector(f.ip, ty, variadic) orelse return;
    var name: Writer.Allocating = .init(f.arena);
    try IrPrint.printType(f.ip, ty, &name.writer);
    return f.unsupported("bs cannot pass or return a vector {s} as C does ('{s}'); use a pointer to it", .{ why, name.written() });
}

/// `variadic`: the argument has no parameter.
fn passing(f: *FuncGen, cc: InternPool.CallingConvention, ty: Index, regs: *c_abi.Free, variadic: bool) Error!Passing {
    const how = f.m.repr(ty);
    if (how == .none) return .none;
    const size = Type.abiSize(f.ip, ty);
    try f.checkVector(cc, ty, variadic);
    switch (cc) {
        .auto => return if (how == .memory) .reference else if (f.m.isSlice(ty)) .slice else .value,
        .x86_64_win => {
            // Clang leaves a vector to LLVM.
            if (how == .value and (size <= 8 or Type.class(f.ip, ty) == .vector)) return .value;
            return switch (size) {
                1, 2, 4, 8 => .{ .pieces = .{ try f.arena.print("i{d}", .{size * 8}), "" } },
                else => .reference,
            };
        },
        .x86_64_preserve_none => {
            const passed = try f.passing(.c, ty, regs, variadic);
            switch (passed) {
                .none, .slice, .reference => {},
                .value => try f.takeRegisters(regs, try f.text(ty)),
                .pieces => |types| for (types) |t| try f.takeRegisters(regs, t),
                // The Clang 22 of Zig 0.17.1, which compiles a build's C,
                // passes the address of an argument in memory while it has a
                // register for that. LLVM 23 always passes the argument
                // itself, given `byval`.
                .stack => {
                    const left = @popCount(regs.none);
                    if (regs.none_unsure and left == 1) return f.unsupported("bs cannot pass a value in memory as C does after 11 integers with preserve_none and this result; pass a pointer to it", .{});
                    if (left == 0) return .stack;
                    regs.takeNone(64);
                    return .reference;
                },
            }
            return passed;
        },
        .c => {
            if (c_abi.isWideVector(f.ip, ty)) {
                if (variadic or !c_abi.inWideRegister(f.ip, &f.m.zcu.cpu, ty)) return .stack;
                regs.sse -|= 1;
                return .value;
            }
            if (c_abi.isWideUnion(f.ip, &f.m.zcu.cpu, ty)) {
                if (variadic) return f.unsupported("a union in a vector register as a variadic argument", .{});
                if (regs.sse == 0) return .stack;
                regs.sse -= 1;
                return .{ .pieces = .{ try f.arena.print("<{d} x double>", .{size / 8}), "" } };
            }
            const class = c_abi.classify(f.ip, ty, false);
            switch (regs.next(f.ip, ty, class)) {
                .as_class => {},
                .memory => return .stack,
                .integer => return .{ .pieces = .{ try f.arena.print("i{d}", .{size * 8}), "" } },
            }
            return switch (class) {
                .none => .none,
                .agg => |parts| .{ .pieces = try f.pieces(ty, parts) },
                else => if (how == .value and f.inItsClass(ty, class)) .value else switch (class) {
                    .int => .{ .pieces = try f.pieces(ty, .{ .int, .none }) },
                    .int_pair => .{ .pieces = .{ "i128", "" } },
                    .sse => .{ .pieces = .{ if (size == 16) "<2 x double>" else if (size == 8) "double" else "float", "" } },
                    else => .stack,
                },
            };
        },
        else => return f.unsupported("calling convention '{t}'", .{cc}),
    }
}

/// Takes the preserve_none registers of an argument of LLVM type `name`.
fn takeRegisters(f: *FuncGen, regs: *c_abi.Free, name: []const u8) Error!void {
    const bits = if (std.mem.eql(u8, name, "ptr")) 64 else if (std.mem.startsWith(u8, name, "i")) std.fmt.parseInt(u16, name[1..], 10) catch unreachable else return;
    // LLVM 23 crashes on some of these functions, and Clang 22 too.
    const left = @popCount(regs.none);
    if (bits > 64 and (left == 1 or regs.none_unsure and left == 2)) return f.unsupported("bs cannot pass a 128-bit integer after 11 others with preserve_none; pass a pointer to it", .{});
    regs.takeNone(bits);
}

/// Whether LLVM passes `ty`, as it is held, as its class says. It has a
/// vector in vector registers, and one 128-bit integer of a vector in
/// general registers.
fn inItsClass(f: *FuncGen, ty: Index, class: c_abi.Class) bool {
    const v = f.ip.keyAs(.vector_type, ty) orelse return true;
    return class != .int and !(class == .sse and v.len == 1 and Type.isInt(f.ip, v.child));
}

/// The types of a value's words.
fn pieces(f: *FuncGen, ty: Index, parts: [2]c_abi.Eb) Error![2][]const u8 {
    var out: [2][]const u8 = .{ "", "" };
    for (parts, &out, 0..) |p, *o, i| if (p != .none) {
        const is_float = Type.abiSize(f.ip, ty) - 8 * i == 4;
        o.* = if (p == .int) try f.arena.print("i{d}", .{8 * c_abi.intWordBytes(f.ip, ty, 8 * i)}) else if (is_float) "float" else "double";
    };
    return out;
}

/// The LLVM type of a call's result, and whether it comes back through a
/// pointer passed first.
const Result = struct { text: []const u8, in_memory: bool, coerced: ?[2][]const u8 };

fn result(f: *FuncGen, cc: InternPool.CallingConvention, ty: Index) Error!Result {
    const how = f.m.repr(ty);
    if (how == .none) return .{ .text = "void", .in_memory = false, .coerced = null };
    const in_memory: Result = .{ .text = "void", .in_memory = true, .coerced = null };
    const size = Type.abiSize(f.ip, ty);
    try f.checkVector(cc, ty, false);
    const parts: [2][]const u8 = switch (cc) {
        .auto => return if (how == .memory) in_memory else .{ .text = try f.text(ty), .in_memory = false, .coerced = null },
        .naked => return .{ .text = "void", .in_memory = false, .coerced = null },
        .x86_64_win => if (how == .value and (size <= 8 or c_abi.isX87(f.ip, ty) or Type.class(f.ip, ty) == .vector and !c_abi.isF128Vector(f.ip, ty))) return .{ .text = try f.text(ty), .in_memory = false, .coerced = null } else switch (size) {
            1, 2, 4, 8 => .{ try f.arena.print("i{d}", .{size * 8}), "" },
            // LLVM 23 returns an f128 in memory, where Clang 22 has xmm0.
            else => if (how == .value and size == 16) .{ "<2 x i64>", "" } else return in_memory,
        },
        .c, .x86_64_preserve_none => if (c_abi.isWideVector(f.ip, ty))
            // LLVM chooses the registers, or a pointer that Clang does not
            // count as an argument.
            return .{ .text = try f.text(ty), .in_memory = false, .coerced = null }
        else if (c_abi.isWideUnion(f.ip, &f.m.zcu.cpu, ty))
            .{ try f.arena.print("<{d} x double>", .{size / 8}), "" }
        else switch (c_abi.classify(f.ip, ty, true)) {
            .none => unreachable, // it has runtime bits
            // Of vectors, only those of 65 to 128 bools: as the wide ones.
            .memory => return if (Type.class(f.ip, ty) == .vector) .{ .text = try f.text(ty), .in_memory = false, .coerced = null } else in_memory,
            .agg => |p| try f.pieces(ty, p),
            else => |class| if (how == .value and f.inItsClass(ty, class)) return .{ .text = try f.text(ty), .in_memory = false, .coerced = null } else .{ switch (class) {
                .int => try f.arena.print("i{d}", .{size * 8}),
                .int_pair => "i128",
                .sse => if (size == 16) "<2 x double>" else if (size == 8) "double" else "float",
                .x87 => "x86_fp80",
                else => return f.unsupported("a C result of class '{t}'", .{class}),
            }, "" },
        },
        else => return f.unsupported("calling convention '{t}'", .{cc}),
    };
    return .{ .text = if (parts[1].len == 0) parts[0] else try f.arena.print("{{ {s}, {s} }}", .{ parts[0], parts[1] }), .in_memory = false, .coerced = parts };
}

/// A pointer to an `inline` function can be called at run time.
fn convention(cc: InternPool.CallingConvention) InternPool.CallingConvention {
    return if (cc == .@"inline") .auto else cc;
}

fn conventionText(cc: InternPool.CallingConvention) []const u8 {
    return switch (cc) {
        .auto => "fastcc ",
        .x86_64_win => "win64cc ",
        .x86_64_preserve_none => "preserve_nonecc ",
        else => "",
    };
}

/// C callers and callees extend small integers to 32 bits.
fn extension(f: *FuncGen, cc: InternPool.CallingConvention, ty: Index) []const u8 {
    if (cc == .auto) return "";
    const bits = f.m.intBits(ty) orelse return "";
    return if (bits >= 32) "" else if (f.m.isSigned(ty)) " signext" else " zeroext";
}

/// What a pointer parameter's type says about it.
fn pointerAttributes(f: *FuncGen, ty: Index, no_alias: bool) Error![]const u8 {
    const facts = f.m.options.facts;
    if (Type.class(f.ip, ty) != .pointer) return "";
    const p = Type.ptrInfo(f.ip, ty);
    const alignment = f.m.pointeeAlign(p);
    return f.arena.print("{s}{s}{s}", .{
        if (facts.pointers and !p.flags.is_allowzero and p.flags.size != .c) " nonnull" else "",
        if (facts.pointers and alignment > 1) try f.arena.print(" align {d}", .{alignment}) else "",
        if (facts.no_alias and no_alias) " noalias" else "",
    });
}

/// A slice's memory is in one half of the address space.
fn lengthRange(f: *FuncGen, ty: Index) Error![]const u8 {
    const slice = if (f.ip.keyTag(ty) == .opt_type) return "" else Type.ptrInfo(f.ip, ty);
    if (!f.m.options.facts.lengths or !f.m.hasLayout(slice.child)) return "";
    const size = Type.abiSize(f.ip, slice.child);
    if (size == 0) return "";
    return f.arena.print(" range(i64 0, {d})", .{std.math.maxInt(i64) / size + 1});
}

fn referenceAttributes(f: *FuncGen, ty: Index) Error![]const u8 {
    if (!f.m.options.facts.by_ref) return f.arena.print(" align {d}", .{f.m.alignOf(ty)});
    return f.arena.print(" noalias nonnull readonly captures(none) align {d} dereferenceable({d})", .{ f.m.alignOf(ty), Type.abiSize(f.ip, ty) });
}

fn separate(w: *Writer, first: *bool) Error!void {
    if (!first.*) try w.writeAll(", ");
    first.* = false;
}

fn signature(f: *FuncGen, w: *Writer, func: InternPool.Func, ty: InternPool.FuncType) Error!void {
    _ = func;
    const cc = f.cc;
    const res = try f.result(cc, ty.return_type);
    try w.print("define internal {s}{s}{s} @.f{d}(", .{ conventionText(cc), extensionPrefix(f.extension(cc, ty.return_type)), res.text, @backingInt(f.ir.func) });
    var first = true;
    var regs: c_abi.Free = .init(f.ip, ty.return_type);
    if (cc == .auto and f.m.zcu.fe.any_error_tracing) {
        f.trace = "%trace";
        try separate(w, &first);
        try w.writeAll("ptr %trace");
    }
    if (res.in_memory) {
        f.return_pointer = "%result";
        try separate(w, &first);
        try w.print("ptr dead_on_unwind noalias nonnull{s} sret([{d} x i8]) align {d} %result", .{ if (f.m.options.facts.results) " writable" else "", Type.abiSize(f.ip, ty.return_type), f.m.alignOf(ty.return_type) });
    }
    const tags = f.ir.instructions.items(.tag);
    const datas = f.ir.instructions.items(.data);
    for (f.ir.mainBody()) |inst| {
        if (tags[@backingInt(inst)] != .arg) continue;
        const arg = datas[@backingInt(inst)].arg;
        const no_alias = arg.index < 32 and ty.noalias_bits >> @intCast(arg.index) & 1 != 0;
        const p = try f.newName("a");
        const how = try f.passing(cc, arg.ty, &regs, false);
        if (how == .none) continue;
        try separate(w, &first);
        try f.set(inst, switch (how) {
            .none => unreachable,
            .value => value: {
                try w.print("{s}{s}{s} {s}", .{ try f.text(arg.ty), f.extension(cc, arg.ty), try f.pointerAttributes(arg.ty, no_alias), p });
                break :value .{ .value = p };
            },
            .slice => slice: {
                try w.print("ptr{s} {s}, i64{s} {s}.len", .{ try f.pointerAttributes(arg.ty, no_alias), p, try f.lengthRange(arg.ty), p });
                break :slice .{ .value = try f.pair("{ ptr, i64 }", "ptr", p, "i64", try f.arena.print("{s}.len", .{p})) };
            },
            .reference => reference: {
                try w.print("ptr{s} {s}", .{ if (cc == .auto) try f.referenceAttributes(arg.ty) else "", p });
                if (cc == .x86_64_preserve_none and f.m.repr(arg.ty) == .memory) {
                    // Clang 22 passes the address of the caller's own value.
                    const s = try f.slotFor(arg.ty);
                    try f.store(arg.ty, .{ .memory = p }, s, .{ .alignment = f.m.alignOf(arg.ty) });
                    break :reference .{ .memory = s };
                }
                break :reference if (f.m.repr(arg.ty) == .memory) .{ .memory = p } else try f.load(arg.ty, p, .{ .alignment = f.m.alignOf(arg.ty) });
            },
            .stack => stack: {
                const alignment = @max(8, f.m.alignOf(arg.ty));
                try w.print("ptr byval([{d} x i8]) align {d} {s}", .{ Type.abiSize(f.ip, arg.ty), alignment, p });
                break :stack if (f.m.repr(arg.ty) == .memory) .{ .memory = p } else try f.load(arg.ty, p, .{ .alignment = alignment });
            },
            .pieces => |types| piece: {
                const s = try f.slot(std.mem.alignForward(u64, Type.abiSize(f.ip, arg.ty), 8), 16);
                for (types, 0..) |t, i| if (t.len != 0) {
                    if (i != 0) try w.writeAll(", ");
                    try w.print("{s} {s}.{d}", .{ t, p, i });
                    try f.put("store {s} {s}.{d}, ptr {s}, align 8", .{ t, p, i, try f.offset(s, 8 * i) });
                };
                break :piece if (f.m.repr(arg.ty) == .memory) .{ .memory = s } else try f.load(arg.ty, s, .{ .alignment = 16 });
            },
        });
    }
    if (ty.is_var_args) {
        try separate(w, &first);
        try w.writeAll("...");
    }
    try w.writeByte(')');
}

fn extensionPrefix(attribute: []const u8) []const u8 {
    return if (attribute.len == 0) "" else if (attribute[1] == 's') "signext " else "zeroext ";
}

fn call(f: *FuncGen, inst: Inst.Index) Error!void {
    const ip = f.ip;
    const data = f.ir.instructions.items(.data)[@backingInt(inst)].pl_op;
    const x = f.ir.extraData(Ir.Call, data.payload);
    var fn_ty = f.typeOf(data.operand);
    if (Type.class(ip, fn_ty) == .pointer) fn_ty = Type.childType(ip, fn_ty);
    const ty = ip.keyPayload(.func_type, fn_ty);
    const callee = if (data.operand.toInterned()) |c| switch (ip.keyTag(c)) {
        .func => try f.m.functionSymbol(c),
        .extern_func => symbol: {
            const e = ip.keyPayload(.extern_func, c);
            break :symbol try f.m.externSymbol(ip.stringSlice(e.name), .{ .kind = .function, .weak = e.is_weak });
        },
        else => try f.operand(data.operand),
    } else try f.operand(data.operand);
    const ret_ty = x.data.ret_ty;
    const cc = convention(ty.cc);
    const res = try f.result(cc, ret_ty);
    var out: Writer.Allocating = .init(f.arena);
    const w = &out.writer;
    var first = true;
    var regs: c_abi.Free = .init(f.ip, ret_ty);
    var slot_ptr: []const u8 = "";
    if (cc == .auto and f.m.zcu.fe.any_error_tracing) {
        try separate(w, &first);
        try w.print("ptr {s}", .{f.trace});
    }
    if (res.in_memory) {
        slot_ptr = try f.slotOf(inst, ret_ty);
        try separate(w, &first);
        try w.print("ptr dead_on_unwind noalias nonnull{s} sret([{d} x i8]) align {d} {s}", .{ if (f.m.options.facts.results) " writable" else "", Type.abiSize(ip, ret_ty), f.m.alignOf(ret_ty), slot_ptr });
    }
    for (f.ir.refSlice(x.end, x.data.args_len), 0..) |arg, i| {
        const arg_ty = f.typeOf(arg);
        const how = try f.passing(cc, arg_ty, &regs, i >= ty.param_types.len);
        if (how == .none) continue;
        const no_alias = i < 32 and ty.noalias_bits >> @intCast(i) & 1 != 0;
        try separate(w, &first);
        switch (how) {
            .none => unreachable,
            .value => try w.print("{s}{s}{s} {s}", .{ try f.text(arg_ty), f.extension(cc, arg_ty), try f.pointerAttributes(arg_ty, no_alias), try f.operand(arg) }),
            .slice => {
                const v = try f.operand(arg);
                const p = try f.extract("{ ptr, i64 }", v, 0);
                const len = try f.extract("{ ptr, i64 }", v, 1);
                try w.print("ptr{s} {s}, i64{s} {s}", .{ try f.pointerAttributes(arg_ty, no_alias), p, try f.lengthRange(arg_ty), len });
            },
            // A C callee may write to what it gets.
            .reference => if (cc != .auto) {
                const s = try f.slotFor(arg_ty);
                try f.store(arg_ty, if (f.m.repr(arg_ty) == .memory) .{ .memory = try f.memory(arg) } else try f.get(arg), s, .{ .alignment = f.m.alignOf(arg_ty) });
                try w.print("ptr {s}", .{s});
            } else try w.print("ptr{s} {s}", .{ try f.referenceAttributes(arg_ty), if (f.m.repr(arg_ty) == .memory) try f.memory(arg) else try f.spill(arg_ty, try f.get(arg)) }),
            .stack => {
                const alignment = @max(8, f.m.alignOf(arg_ty));
                const s = try f.slot(Type.abiSize(ip, arg_ty), alignment);
                try f.store(arg_ty, if (f.m.repr(arg_ty) == .memory) .{ .memory = try f.memory(arg) } else try f.get(arg), s, .{ .alignment = alignment });
                try w.print("ptr byval([{d} x i8]) align {d} {s}", .{ Type.abiSize(ip, arg_ty), alignment, s });
            },
            .pieces => |types| {
                const s = try f.wholeWords(arg_ty, if (f.m.repr(arg_ty) == .memory) .{ .memory = try f.memory(arg) } else try f.get(arg));
                for (types, 0..) |t, k| if (t.len != 0) {
                    if (k != 0) try w.writeAll(", ");
                    try w.print("{s} {s}", .{ t, try f.def("load {s}, ptr {s}, align 8", .{ t, try f.offset(s, 8 * k) }) });
                };
            },
        }
    }
    // LLVM needs the whole type of a call of a variadic function.
    const type_text = if (ty.is_var_args) variadic: {
        var params: Writer.Allocating = .init(f.arena);
        var first_param = true;
        var fixed: c_abi.Free = .init(f.ip, ret_ty);
        if (res.in_memory) {
            try separate(&params.writer, &first_param);
            try params.writer.writeAll("ptr");
        }
        for (ty.param_types) |p| switch (try f.passing(cc, p, &fixed, false)) {
            .none => {},
            .value => {
                try separate(&params.writer, &first_param);
                try params.writer.writeAll(try f.text(p));
            },
            .slice, .reference, .stack => {
                try separate(&params.writer, &first_param);
                try params.writer.writeAll("ptr");
            },
            .pieces => |types| for (types) |t| if (t.len != 0) {
                try separate(&params.writer, &first_param);
                try params.writer.writeAll(t);
            },
        };
        try separate(&params.writer, &first_param);
        break :variadic try f.arena.print("{s} ({s}...)", .{ res.text, params.written() });
    } else res.text;
    const attributes = try f.arena.print("{s}{s}", .{ if (x.data.flags.never_inline) " noinline" else "", if (ret_ty == .noreturn_type) " noreturn" else "" });
    const cc_text = conventionText(cc);
    const extend = extensionPrefix(f.extension(cc, ret_ty));
    const tail = if (x.data.flags.always_tail) "musttail " else "";
    if (std.mem.eql(u8, res.text, "void")) {
        try f.put("{s}call {s}{s} {s}({s}){s}", .{ tail, cc_text, type_text, callee, out.written(), attributes });
        if (res.in_memory) try f.setLoaded(inst, ret_ty, slot_ptr, .{ .alignment = f.m.alignOf(ret_ty) });
        if (ret_ty == .noreturn_type) try f.terminate("unreachable", .{});
        return;
    }
    const v = try f.def("{s}call {s}{s}{s} {s}({s}){s}", .{ tail, cc_text, extend, type_text, callee, out.written(), attributes });
    const types = res.coerced orelse return f.set(inst, .{ .value = v });
    const s = try f.slot(@max(16, Type.abiSize(ip, ret_ty)), 16);
    for (types, 0..) |t, i| if (t.len != 0) {
        const piece = if (types[1].len == 0) v else try f.extract(res.text, v, i);
        try f.put("store {s} {s}, ptr {s}, align 8", .{ t, piece, try f.offset(s, 8 * i) });
    };
    try f.setLoaded(inst, ret_ty, s, .{ .alignment = 16 });
}

/// Makes `ptr`, memory of the emitter's own, the value of `inst`.
fn setLoaded(f: *FuncGen, inst: Inst.Index, ty: Index, ptr: []const u8, a: Access) Error!void {
    try f.set(inst, if (f.m.repr(ty) == .memory) .{ .memory = ptr } else try f.load(ty, ptr, a));
}

/// Takes the next argument, of type `ty`, from the C `va_list` that `list`
/// points to, and returns its address. LLVM's `va_arg` knows no aggregates,
/// so this is the psABI's algorithm (3.5.7).
fn vaArg(f: *FuncGen, ty: Index, list: []const u8) Error![]const u8 {
    const size = Type.abiSize(f.ip, ty);
    const cc = f.ip.keyPayload(.func_type, f.ip.keyPayload(.func, f.ir.func).ty).cc;
    try f.checkVector(cc, ty, true);
    if (cc == .x86_64_win) {
        // An 8-byte slot, with the address of what is not 1, 2, 4 or 8 bytes.
        const at = try f.def("load ptr, ptr {s}, align 8", .{list});
        try f.put("store ptr {s}, ptr {s}, align 8", .{ try f.offset(at, 8), list });
        return if (size <= 8 and std.math.isPowerOfTwo(size)) at else f.def("load ptr, ptr {s}, align 8", .{at});
    }
    if (c_abi.isWideUnion(f.ip, &f.m.zcu.cpu, ty)) return f.unsupported("a union in a vector register as a variadic argument", .{});
    // The registers for each eightbyte.
    const words: [2]c_abi.Eb = switch (c_abi.classify(f.ip, ty, false)) {
        .int => .{ .int, .none },
        .int_pair => .{ .int, .int },
        .sse => .{ .sse, .none },
        .agg => |ebs| ebs,
        else => .{ .none, .none },
    };
    const overflow_at = try f.offset(list, 8);
    const stack = try f.newName("l");
    const done = try f.newName("l");
    var in_registers: ?struct { at: []const u8, block: []const u8 } = null;
    if (words[0] != .none or words[1] != .none) {
        const saved = try f.def("load ptr, ptr {s}, align 8", .{try f.offset(list, 16)});
        const Kind = struct { word: c_abi.Eb, field: u64, end: u64, step: u64 };
        const kinds = [_]Kind{ .{ .word = .int, .field = 0, .end = 48, .step = 8 }, .{ .word = .sse, .field = 4, .end = 176, .step = 16 } };
        var offsets: [2][]const u8 = undefined;
        for (kinds, &offsets) |k, *o| {
            const n = std.mem.countScalar(c_abi.Eb, &words, k.word);
            if (n == 0) continue;
            o.* = try f.def("load i32, ptr {s}, align 4", .{try f.offset(list, k.field)});
            const enough = try f.def("icmp ule i32 {s}, {d}", .{ o.*, k.end - n * k.step });
            const next = try f.newName("l");
            try f.terminate("br i1 {s}, label {s}, label {s}", .{ enough, next, stack });
            try f.start(next);
        }
        // A value in one register is read where it was saved; the words of
        // others are not next to each other there.
        const s = if (words[1] == .none) null else try f.slot(16, 16);
        var at: []const u8 = undefined;
        for (kinds, &offsets) |k, *o| for (words, 0..) |word, i| {
            if (word != k.word) continue;
            const wide = try f.def("zext i32 {s} to i64", .{o.*});
            at = try f.def("getelementptr inbounds i8, ptr {s}, i64 {s}", .{ saved, wide });
            if (s) |to| try f.put("store i64 {s}, ptr {s}, align 8", .{ try f.def("load i64, ptr {s}, align 8", .{at}), try f.offset(to, 8 * i) });
            o.* = try f.def("add i32 {s}, {d}", .{ o.*, k.step });
            try f.put("store i32 {s}, ptr {s}, align 4", .{ o.*, try f.offset(list, k.field) });
        };
        in_registers = .{ .at = s orelse at, .block = f.current };
        try f.terminate("br label {s}", .{done});
        try f.start(stack);
    }
    var at = try f.def("load ptr, ptr {s}, align 8", .{overflow_at});
    const alignment = f.m.alignOf(ty);
    if (alignment > 8) {
        const past = try f.def("getelementptr inbounds i8, ptr {s}, i64 {d}", .{ at, alignment - 1 });
        at = try f.def("call ptr @llvm.ptrmask.p0.i64(ptr {s}, i64 -{d})", .{ past, alignment });
    }
    try f.put("store ptr {s}, ptr {s}, align 8", .{ try f.offset(at, std.mem.alignForward(u64, size, 8)), overflow_at });
    const registers = in_registers orelse return at;
    const block_label = f.current;
    try f.terminate("br label {s}", .{done});
    try f.start(done);
    return f.def("phi ptr [ {s}, %{s} ], [ {s}, %{s} ]", .{ registers.at, registers.block, at, block_label });
}

/// A copy of `v` that can be read in whole words.
fn wholeWords(f: *FuncGen, ty: Index, v: Value) Error![]const u8 {
    const s = try f.slot(@max(16, std.mem.alignForward(u64, Type.abiSize(f.ip, ty), 8)), 16);
    try f.store(ty, v, s, .{ .alignment = 16 });
    return s;
}

fn ret(f: *FuncGen, ref: Ref) Error!void {
    const ty = f.return_type;
    const how = f.m.repr(ty);
    if (how == .none or f.cc == .naked) return f.terminate("ret void", .{});
    if (f.returned != null) if (ref.toIndex()) |i| if (f.wrapsInMemory(i) and
        std.mem.eql(u8, try f.memory(f.ir.instructions.items(.data)[@backingInt(i)].ty_op.operand), f.returned_at))
    {
        // The payload is there already.
        const is_optional = f.tagOf(ref) == .wrap_optional;
        const at = if (is_optional) Type.optionalFlagOffset(f.ip, ty) else Type.errorUnionLayout(f.ip, ty).err_offset;
        try f.put("store {s}, ptr {s}, align {d}", .{ if (is_optional) "i8 1" else "i16 0", try f.offset(f.return_pointer, at), if (is_optional) 1 else @min(2, f.m.alignOf(ty)) });
        return f.terminate("ret void", .{});
    };
    const v: Value = if (how == .memory) .{ .memory = try f.memory(ref) } else try f.get(ref);
    if (f.return_pointer.len != 0) {
        try f.store(ty, v, f.return_pointer, .{ .alignment = f.m.alignOf(ty) });
        return f.terminate("ret void", .{});
    }
    const res = try f.result(f.cc, ty);
    const types = res.coerced orelse return f.terminate("ret {s} {s}", .{ res.text, v.value });
    const s = try f.wholeWords(ty, v);
    const first = try f.def("load {s}, ptr {s}, align 8", .{ types[0], s });
    if (types[1].len == 0) return f.terminate("ret {s} {s}", .{ res.text, first });
    const second = try f.def("load {s}, ptr {s}, align 8", .{ types[1], try f.offset(s, 8) });
    try f.terminate("ret {s} {s}", .{ res.text, try f.pair(res.text, types[0], first, types[1], second) });
}

// -- Control flow --------------------------------------------------------------------

fn lowerBody(f: *FuncGen, insts: []const Inst.Index) Error!void {
    const outer = f.body;
    defer f.body = outer;
    f.bodies += 1;
    f.body = f.bodies;
    for (insts, 1..) |i, next| {
        if (f.ended) return;
        if (!f.written.isSet(@backingInt(i))) continue;
        f.rest = insts[next..];
        try f.lower(i);
    }
}

/// Results up to this size are copied where a block's exits meet, which
/// LLVM can break into registers; it cannot do that with a choice of
/// pointers.
const max_merged_copy = 128;

fn block(f: *FuncGen, inst: Inst.Index, ty: Index, insts: []const Inst.Index) Error!void {
    const how = f.m.repr(ty);
    const small = how == .memory and Type.abiSize(f.ip, ty) <= max_merged_copy;
    try f.blocks.put(f.arena, inst, .{ .ty = ty, .slot = if (small) try f.slotFor(ty) else "", .exits = 0, .incoming = .empty });
    try f.lowerBody(insts);
    const b = f.blocks.get(inst).?;
    if (b.exits == 0) return;
    try f.start(try f.arena.print("%x{d}", .{@backingInt(inst)}));
    switch (how) {
        .none => {},
        .memory => if (small) try f.set(inst, .{ .memory = b.slot }) else try f.set(inst, .{ .memory = try f.phi("ptr", &b) }),
        .value => try f.set(inst, .{ .value = try f.phi(try f.text(ty), &b) }),
    }
}

fn phi(f: *FuncGen, type_text: []const u8, b: *const Block) Error![]const u8 {
    if (type_text[0] == '{') parts: {
        const incoming = try f.arena.alloc([2][]const u8, b.incoming.items.len);
        for (b.incoming.items, incoming) |in, *parts| parts.* = f.partsOf(type_text, in.text) orelse break :parts;
        const types = partTypes(type_text);
        var phis: [2][]const u8 = undefined;
        for (&phis, types, 0..) |*p, t, k| {
            var out: Writer.Allocating = .init(f.arena);
            for (b.incoming.items, incoming, 0..) |in, parts, i| try out.writer.print("{s}[ {s}, %{s} ]", .{ if (i == 0) "" else ", ", parts[k], in.from });
            p.* = try f.def("phi {s} {s}", .{ t, out.written() });
        }
        return f.pair(type_text, types[0], phis[0], types[1], phis[1]);
    }
    var out: Writer.Allocating = .init(f.arena);
    for (b.incoming.items, 0..) |in, i| try out.writer.print("{s}[ {s}, %{s} ]", .{ if (i == 0) "" else ", ", in.text, in.from });
    return f.def("phi {s} {s}", .{ type_text, out.written() });
}

fn br(f: *FuncGen, target: Inst.Index, ref: Ref) Error!void {
    const b = f.blocks.getPtr(target).?;
    b.exits += 1;
    switch (f.m.repr(b.ty)) {
        .none => {},
        .memory => {
            const p = try f.memory(ref);
            const to = f.blocks.getPtr(target).?;
            if (to.slot.len != 0) try f.copy(to.slot, .{ .alignment = f.m.alignOf(to.ty) }, p, .{ .alignment = f.m.alignOf(to.ty) }, Type.abiSize(f.ip, to.ty)) else try to.incoming.append(f.arena, .{ .text = p, .from = f.current });
        },
        .value => try b.incoming.append(f.arena, .{ .text = try f.operand(ref), .from = f.current }),
    }
    try f.terminate("br label %x{d}", .{@backingInt(target)});
}

fn condBr(f: *FuncGen, data: @FieldType(Inst.Data, "pl_op")) Error!void {
    if (f.decided(data)) |body| return f.lowerBody(body);
    const x = f.ir.extraData(Ir.CondBr, data.payload);
    const then = f.ir.bodySlice(x.end, x.data.then_body_len);
    const other = f.ir.bodySlice(x.end + then.len, x.data.else_body_len);
    const yes = try f.newName("l");
    const no = try f.newName("l");
    const arms = x.data.arms;
    const likely = rank(arms.then_hint) - rank(arms.else_hint);
    try f.terminate("br i1 {s}, label {s}, label {s}{s}", .{
        try f.operand(data.operand),
        yes,
        no,
        if (!f.m.options.facts.hints) "" else if (likely > 0) ", !prof !6" else if (likely < 0) ", !prof !7" else if (arms.then_hint == .unpredictable) ", !unpredictable !8" else "",
    });
    const at = f.position();
    try f.start(yes);
    try f.lowerBody(then);
    try f.restore(at);
    try f.start(no);
    try f.lowerBody(other);
}

/// How often a branch is taken, by its hint.
fn rank(hint: std.lang.BranchHint) i8 {
    return switch (hint) {
        .none, .unpredictable => 0,
        .likely => 1,
        .unlikely => -1,
        .cold => -2,
    };
}

fn switchBr(f: *FuncGen, data: @FieldType(Inst.Data, "pl_op")) Error!void {
    const ty = f.typeOf(data.operand);
    if (f.m.repr(ty) == .none) {
        // The type has one value.
        var cases = f.ir.switchCases(data.payload);
        while (cases.next()) |case| if (case.items.len != 0 or case.ranges.len != 0) return f.lowerBody(case.body);
        return f.lowerBody(cases.elseBody());
    }
    const labels = try f.caseLabels(data.payload);
    try f.branchToCase(data.payload, ty, try f.operand(data.operand), labels);
    try f.caseBodies(data.payload, labels, null);
}

/// A label for each case, and the else body's last.
fn caseLabels(f: *FuncGen, payload: u32) Error![]const []const u8 {
    const labels = try f.arena.alloc([]const u8, f.ir.switchCases(payload).left + 1);
    for (labels) |*label| label.* = try f.newName("l");
    return labels;
}

/// Ends the basic block with a branch to the case that `v` selects.
fn branchToCase(f: *FuncGen, payload: u32, ty: Index, v: []const u8, labels: []const []const u8) Error!void {
    const int = try f.text(ty);
    const other = labels[labels.len - 1];
    var out: Writer.Allocating = .init(f.arena);
    var it = f.ir.switchCases(payload);
    var ranges = false;
    for (labels[0 .. labels.len - 1]) |label| {
        const case = it.next().?;
        for (case.items) |item| try out.writer.print("{s} {s}, label {s} ", .{ int, try f.operand(item), label });
        ranges = ranges or case.ranges.len != 0;
    }
    const default = if (ranges) try f.newName("l") else other;
    try f.terminate("switch {s} {s}, label {s} [ {s}]", .{ int, v, default, out.written() });
    if (ranges) {
        try f.start(default);
        const signed: u8 = if (f.m.isSigned(ty)) 's' else 'u';
        it = f.ir.switchCases(payload);
        var i: usize = 0;
        while (it.next()) |case| : (i += 1) {
            var r: usize = 0;
            while (r < case.ranges.len) : (r += 2) {
                const low = try f.def("icmp {c}ge {s} {s}, {s}", .{ signed, int, v, try f.operand(case.ranges[r]) });
                const high = try f.def("icmp {c}le {s} {s}, {s}", .{ signed, int, v, try f.operand(case.ranges[r + 1]) });
                const next = try f.newName("l");
                try f.terminate("br i1 {s}, label {s}, label {s}", .{ try f.def("and i1 {s}, {s}", .{ low, high }), labels[i], next });
                try f.start(next);
            }
        }
        try f.terminate("br label {s}", .{other});
    }
}

/// `reload` is the load of a labeled switch's operand that the bodies use.
fn caseBodies(f: *FuncGen, payload: u32, labels: []const []const u8, reload: ?Inst.Index) Error!void {
    const at = f.position();
    var it = f.ir.switchCases(payload);
    for (labels, 1..) |label, n| {
        try f.restore(at);
        try f.start(label);
        if (reload) |i| try f.lower(i);
        try f.lowerBody(if (n == labels.len) it.elseBody() else it.next().?.body);
    }
}

/// A labeled switch: a loop that loads `state` and switches on it.
/// `continue :label x`, which stores `x` there and repeats the loop,
/// branches straight to the case, as in upstream's code, so that LLVM sees
/// which case follows which.
const Dispatch = struct {
    state: Inst.Index,
    payload: u32,
    ty: Index,
    labels: []const []const u8,
    /// The address of each case from `min` on, when several places branch to
    /// a case by a value: LLVM would give each a table of its own.
    table: []const u8,
    min: u64,
    len: u64,

    /// The constant that `stored`, the instruction before, left in the
    /// state.
    fn known(d: Dispatch, stored: ?@FieldType(Inst.Data, "bin_op")) ?Index {
        const s = stored orelse return null;
        return if (s.lhs == d.state.toRef()) s.rhs.toInterned() else null;
    }
};

/// Lowers `loop` if it is a labeled switch.
fn labeledSwitch(f: *FuncGen, loop: Inst.Index, body: []const Inst.Index, stored: ?@FieldType(Inst.Data, "bin_op")) Error!bool {
    if (!f.m.options.thread) return false;
    const tags = f.ir.instructions.items(.tag);
    const datas = f.ir.instructions.items(.data);
    var load_inst: ?Inst.Index = null;
    const end = for (body) |i| switch (tags[@backingInt(i)]) {
        .dbg_stmt => {},
        .load => if (load_inst == null) {
            load_inst = i;
        } else return false,
        .switch_br => break datas[@backingInt(i)].pl_op,
        else => return false,
    } else return false;
    const read = load_inst orelse return false;
    if (end.operand != read.toRef()) return false;
    const state = datas[@backingInt(read)].ty_op.operand.toIndex() orelse return false;
    const ty = f.typeOf(end.operand);
    if (tags[@backingInt(state)] != .alloc or f.m.repr(ty) != .value) return false;

    const labels = try f.caseLabels(end.payload);
    var d: Dispatch = .{ .state = state, .payload = end.payload, .ty = ty, .labels = labels, .table = "", .min = 0, .len = 0 };
    var by_value: u32 = @intFromBool(d.known(stored) == null);
    f.countByValue(d, loop, body, &by_value);
    if (by_value > 1) try f.caseTable(&d);
    try f.dispatches.put(f.arena, loop, d);
    try f.dispatch(d, stored);
    try f.caseBodies(end.payload, labels, if (f.uses[@backingInt(read)] > 1) read else null);
    return true;
}

fn countByValue(f: *const FuncGen, d: Dispatch, loop: Inst.Index, body: []const Inst.Index, n: *u32) void {
    const Count = struct {
        const Self = @This();
        f: *const FuncGen,
        d: Dispatch,
        loop: Inst.Index,
        n: *u32,
        pub fn visit(c: Self, _: *const Ir, insts: []const Inst.Index) void {
            c.f.countByValue(c.d, c.loop, insts, c.n);
        }
    };
    var stored: ?@FieldType(Inst.Data, "bin_op") = null;
    for (body) |i| {
        const data = f.ir.instructions.items(.data)[@backingInt(i)];
        switch (f.ir.instructions.items(.tag)[@backingInt(i)]) {
            .dbg_stmt => {},
            .store => stored = data.bin_op,
            .repeat => if (data.repeat.loop_inst == loop) {
                n.* += @intFromBool(d.known(stored) == null);
            },
            else => {
                stored = null;
                Ssa.forEachBody(f.ir, i, Count{ .f = f, .d = d, .loop = loop, .n = n });
            },
        }
    }
}

/// Gives `d` a table if its cases are close together, as upstream does.
fn caseTable(f: *FuncGen, d: *Dispatch) Error!void {
    const max_len = 1024;
    const ip = f.ip;
    if (Type.class(ip, d.ty) != .int and Type.class(ip, d.ty) != .@"enum" or f.m.isSigned(d.ty)) return;
    var min: u64 = std.math.maxInt(u64);
    var max: u64 = 0;
    var it = f.ir.switchCases(d.payload);
    while (it.next()) |case| for ([_][]const Ref{ case.items, case.ranges }) |values| for (values) |value| {
        const v = f.unsignedValue(value) orelse return;
        min = @min(min, v);
        max = @max(max, v);
    };
    if (min > max or max - min >= max_len) return;
    const targets = try f.arena.alloc(u32, @intCast(max - min + 1));
    @memset(targets, @intCast(d.labels.len - 1));
    it = f.ir.switchCases(d.payload);
    var i: u32 = 0;
    while (it.next()) |case| : (i += 1) {
        for (case.items) |item| targets[@intCast(f.unsignedValue(item).? - min)] = i;
        var r: usize = 0;
        while (r < case.ranges.len) : (r += 2)
            @memset(targets[@intCast(f.unsignedValue(case.ranges[r]).? - min)..@intCast(f.unsignedValue(case.ranges[r + 1]).? - min + 1)], i);
    }
    const table = try f.m.arena.allocator().print("@.j{d}.{d}", .{ @backingInt(f.ir.func), f.dispatches.count() });
    const w = &f.m.tables.writer;
    try w.print("{s} = private unnamed_addr constant [{d} x ptr] [", .{ table, targets.len });
    for (targets, 0..) |t, k| try w.print("{s}ptr blockaddress(@.f{d}, {s})", .{ if (k == 0) "" else ", ", @backingInt(f.ir.func), d.labels[t] });
    try w.writeAll("]\n");
    d.table = table;
    d.min = min;
    d.len = targets.len;
}

fn unsignedValue(f: *const FuncGen, ref: Ref) ?u64 {
    const v = ref.toInterned() orelse return null;
    return switch (f.ip.keyTag(v)) {
        .int => f.ip.intValue(u64, v),
        .enum_tag => f.ip.intValue(u64, f.ip.keyPayload(.enum_tag, v).int),
        else => null,
    };
}

/// Ends the basic block with a branch to the case for `d`'s state.
fn dispatch(f: *FuncGen, d: Dispatch, stored: ?@FieldType(Inst.Data, "bin_op")) Error!void {
    if (d.known(stored)) |value| if (f.ip.keyTag(value) != .undef) if (f.caseOf(d, value)) |i| return f.terminate("br label {s}", .{d.labels[i]});
    const int = try f.text(d.ty);
    const v = if (stored != null and stored.?.lhs == d.state.toRef() and stored.?.rhs.toIndex() != null)
        try f.operand(stored.?.rhs)
    else
        (try f.load(d.ty, try f.operand(d.state.toRef()), .{ .alignment = f.m.alignOf(d.ty) })).value;
    if (d.table.len == 0) return f.branchToCase(d.payload, d.ty, v, d.labels);
    const from = try f.def("sub {s} {s}, {d}", .{ int, v, d.min });
    const other = d.labels[d.labels.len - 1];
    const inside = try f.newName("l");
    // A narrow type may not hold `len`; its largest index does.
    try f.terminate("br i1 {s}, label {s}, label {s}", .{ try f.def("icmp ule {s} {s}, {d}", .{ int, from, d.len - 1 }), inside, other });
    try f.start(inside);
    const bits = f.m.intBits(d.ty).?;
    const index = if (bits == 64) from else if (bits < 64) try f.def("zext {s} {s} to i64", .{ int, from }) else try f.def("trunc {s} {s} to i64", .{ int, from });
    const target = try f.def("load ptr, ptr {s}, align 8", .{try f.def("getelementptr inbounds [8 x i8], ptr {s}, i64 {s}", .{ d.table, index })});
    var out: Writer.Allocating = .init(f.arena);
    for (d.labels, 0..) |label, i| try out.writer.print("{s}label {s}", .{ if (i == 0) "" else ", ", label });
    try f.terminate("indirectbr ptr {s}, [{s}]", .{ target, out.written() });
}

/// Which label `value` selects, or null if only a comparison can tell.
fn caseOf(f: *const FuncGen, d: Dispatch, value: Index) ?usize {
    const v = f.unsignedValue(.fromInterned(value));
    var it = f.ir.switchCases(d.payload);
    var i: usize = 0;
    while (it.next()) |case| : (i += 1) {
        for (case.items) |item| if (item.toInterned() == value) return i;
        if (case.ranges.len != 0 and v == null) return null;
        var r: usize = 0;
        while (r < case.ranges.len) : (r += 2) {
            const low = f.unsignedValue(case.ranges[r]) orelse return null;
            const high = f.unsignedValue(case.ranges[r + 1]) orelse return null;
            if (v.? >= low and v.? <= high) return i;
        }
    }
    return i;
}

const Position = struct { scopes: usize, line: u32, column: u32, location: []const u8 };

/// A body that does not return can leave inline calls open.
fn position(f: *const FuncGen) Position {
    return .{ .scopes = f.scopes.items.len, .line = f.line, .column = f.column, .location = f.location };
}

fn restore(f: *FuncGen, at: Position) Error!void {
    // Only a body's own scopes are left open, on top.
    f.scopes.shrinkRetainingCapacity(at.scopes);
    f.line = at.line;
    f.column = at.column;
    f.location = at.location;
}

// -- Instructions --------------------------------------------------------------------

/// Whether an instruction does nothing but compute its result, so that one
/// without runtime bits needs no code.
fn onlyValue(tag: Inst.Tag) bool {
    return switch (tag) {
        .add_wrap, .sub_wrap, .mul_wrap, .div_trunc, .div_floor, .div_ceil, .rem, .mod => true,
        .bit_and, .bit_or, .xor, .shl, .shr, .not, .min_int, .max_int => true,
        .reduce, .select, .shuffle, .intcast, .trunc, .bitcast, .clz, .ctz, .popcount, .byte_swap, .bit_reverse => true,
        .struct_field_val, .ptr_elem_val, .slice_elem_val, .array_elem_val => true,
        .optional_payload, .unwrap_errunion_payload, .aggregate_init, .union_init, .get_union_tag => true,
        else => false,
    };
}

fn lower(f: *FuncGen, inst: Inst.Index) Error!void {
    const ip = f.ip;
    const ir = f.ir;
    const facts = f.m.options.facts;
    const data = ir.instructions.items(.data)[@backingInt(inst)];
    const tag = ir.instructions.items(.tag)[@backingInt(inst)];
    const promised = ir.instructions.items(.facts)[@backingInt(inst)];
    f.fast = if (promised.optimized) " fast" else "";
    const stored = f.stored;
    if (tag != .dbg_stmt) f.stored = null;
    if (onlyValue(tag) and f.m.repr(ir.typeOfIndex(inst, ip)) == .none) return;
    switch (tag) {
        .arg => {},
        .alloc => {
            if (data.ty == .none) return;
            if (f.m.options.forward and f.const_stores.get(inst) == 1) return f.unplaced.put(f.arena, inst, f.body);
            try f.place(inst);
        },
        .load => {
            const a = try f.access(f.typeOf(data.ty_op.operand));
            if (f.m.repr(data.ty_op.ty) == .none) return;
            if (f.m.options.forward and f.m.repr(data.ty_op.ty) == .memory and !a.is_volatile and a.alignment >= f.m.alignOf(data.ty_op.ty) and
                (f.immutable(data.ty_op.operand) or try f.readInPlace(inst)))
                return f.set(inst, .{ .memory = try f.operand(data.ty_op.operand) });
            if (f.returned == inst) {
                try f.copy(f.returned_at, .{ .alignment = f.m.alignOf(data.ty_op.ty) }, try f.operand(data.ty_op.operand), a, Type.abiSize(ip, data.ty_op.ty));
                return f.set(inst, .{ .memory = f.returned_at });
            }
            try f.set(inst, try f.load(data.ty_op.ty, try f.operand(data.ty_op.operand), a));
        },
        .store => {
            f.stored = data.bin_op;
            const ty = f.typeOf(data.bin_op.rhs);
            if (data.bin_op.lhs.toIndex()) |local| if (f.unplaced.get(local) == f.body) {
                _ = f.unplaced.remove(local);
                return f.set(local, .{ .value = try f.memory(data.bin_op.rhs) });
            };
            const a = try f.access(f.typeOf(data.bin_op.lhs));
            if (f.m.repr(ty) == .none) return;
            if (data.bin_op.rhs.toInterned()) |c| if (ip.keyTag(c) == .undef) {
                if (!f.m.options.safe) return;
                return f.put("call void @llvm.memset.p0.i64(ptr align {d} {s}, i8 u0xAA, i64 {d}, i1 {})", .{ a.alignment, try f.operand(data.bin_op.lhs), Type.abiSize(ip, ty), a.is_volatile });
            };
            if (data.bin_op.rhs.toIndex()) |v| if (f.in_place.contains(v)) {
                // The two may overlap, unless one is a new local.
                const from = try f.memory(data.bin_op.rhs);
                const to = try f.operand(data.bin_op.lhs);
                const op: []const u8 = if (f.tagOf(data.bin_op.lhs) == .alloc) "memcpy" else "memmove";
                return f.put("call void @llvm.{s}.p0.p0.i64(ptr align {d} {s}, ptr align {d} {s}, i64 {d}, i1 {})", .{ op, a.alignment, to, f.m.alignOf(ty), from, Type.abiSize(ip, ty), a.is_volatile });
            };
            try f.store(ty, if (f.m.repr(ty) == .memory) .{ .memory = try f.memory(data.bin_op.rhs) } else try f.get(data.bin_op.rhs), try f.operand(data.bin_op.lhs), a);
        },
        .add_wrap => try f.binary(inst, "add", f.fits(inst), data.bin_op),
        .sub_wrap => try f.binary(inst, "sub", f.fits(inst), data.bin_op),
        .mul_wrap => try f.binary(inst, "mul", f.fits(inst), data.bin_op),
        .bit_and => try f.binary(inst, "and", "", data.bin_op),
        .bit_or => try f.binary(inst, "or", "", data.bin_op),
        .xor => try f.binary(inst, "xor", "", data.bin_op),
        .add_float => try f.binary(inst, "fadd", f.fast, data.bin_op),
        .sub_float => try f.binary(inst, "fsub", f.fast, data.bin_op),
        .mul_float => try f.binary(inst, "fmul", f.fast, data.bin_op),
        .div_float => try f.binary(inst, "fdiv", f.fast, data.bin_op),
        .add_with_overflow, .sub_with_overflow, .mul_with_overflow => {
            const x = ir.extraData(Ir.Bin, data.ty_pl.payload).data;
            const ty = f.typeOf(x.lhs);
            const int = try f.text(ty);
            try f.set(inst, .{ .overflow = try f.def("call {{ {s}, i1 }} @llvm.{c}{s}.with.overflow.{s}({s} {s}, {s} {s})", .{
                int,
                @as(u8, if (f.m.isSigned(ty)) 's' else 'u'),
                switch (tag) {
                    .add_with_overflow => "add",
                    .sub_with_overflow => "sub",
                    else => "mul",
                },
                int,
                int,
                try f.operand(x.lhs),
                int,
                try f.operand(x.rhs),
            }) });
        },
        .div_trunc, .div_floor, .div_ceil, .rem, .mod => try f.divide(inst, tag, data.bin_op),
        .min_float, .max_float => {
            const ty = f.typeOf(data.bin_op.lhs);
            try f.set(inst, .{ .value = try f.floatCall(if (tag == .min_float) "minnum" else "maxnum", if (tag == .min_float) "fmin" else "fmax", ty, &.{ try f.operand(data.bin_op.lhs), try f.operand(data.bin_op.rhs) }) });
        },
        .min_int, .max_int => {
            const ty = f.typeOf(data.bin_op.lhs);
            const t = try f.text(ty);
            try f.set(inst, .{ .value = try f.def("call {s} @llvm.{c}{s}.{s}({s} {s}, {s} {s})", .{ t, @as(u8, if (f.m.isSigned(ty)) 's' else 'u'), if (tag == .min_int) "min" else "max", try f.suffix(ty), t, try f.operand(data.bin_op.lhs), t, try f.operand(data.bin_op.rhs) }) });
        },
        .neg_float => try f.set(inst, .{ .value = try f.def("fneg{s} {s} {s}", .{ f.fast, try f.text(f.typeOf(data.un_op)), try f.operand(data.un_op) }) }),
        .sqrt, .sin, .cos, .tan, .exp, .exp2, .log, .log2, .log10, .abs_float, .floor, .ceil, .round, .trunc_float => {
            const intrinsic, const function = switch (tag) {
                .abs_float => .{ "fabs", "fabs" },
                .trunc_float => .{ "trunc", "trunc" },
                else => .{ @tagName(tag), @tagName(tag) },
            };
            try f.set(inst, .{ .value = try f.floatCall(intrinsic, function, f.typeOf(data.un_op), &.{try f.operand(data.un_op)}) });
        },
        .mul_add => {
            const x = ir.extraData(Ir.Bin, data.pl_op.payload).data;
            try f.set(inst, .{ .value = try f.floatCall("fma", "fma", f.typeOf(x.lhs), &.{ try f.operand(x.lhs), try f.operand(x.rhs), try f.operand(data.pl_op.operand) }) });
        },
        .shl, .shr => {
            const ty = f.typeOf(data.bin_op.lhs);
            const amount = try f.resized(data.bin_op.rhs, ty);
            try f.set(inst, .{ .value = try f.def("{s}{s} {s} {s}, {s}", .{ if (tag == .shl) "shl" else if (f.m.isSigned(ty)) "ashr" else "lshr", if (tag == .shl) f.fits(inst) else f.dropsNothing(inst), try f.text(ty), try f.operand(data.bin_op.lhs), amount }) });
        },
        .not => {
            const ty = data.ty_op.ty;
            const ones: []const u8 = if (ty == .bool_type) "true" else if (Type.class(ip, ty) == .vector) try f.arena.print("splat ({s} {s})", .{ try f.text(Type.childType(ip, ty)), if (Type.childType(ip, ty) == .bool_type) "true" else "-1" }) else "-1";
            try f.set(inst, .{ .value = try f.def("xor {s} {s}, {s}", .{ try f.text(ty), try f.operand(data.ty_op.operand), ones }) });
        },
        .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq => try f.set(inst, .{ .value = try f.compare(switch (tag) {
            .cmp_lt => .lt,
            .cmp_lte => .lte,
            .cmp_eq => .eq,
            .cmp_gte => .gte,
            .cmp_gt => .gt,
            else => .neq,
        }, data.bin_op.lhs, data.bin_op.rhs) }),
        .cmp_vector => {
            const x = ir.extraData(Ir.VectorCmp, data.ty_pl.payload).data;
            try f.set(inst, .{ .value = try f.compare(x.operator(), x.lhs, x.rhs) });
        },
        .reduce => {
            const x = ir.extraData(Ir.Reduce, data.ty_pl.payload).data;
            const ty = f.typeOf(x.operand);
            const child = data.ty_pl.ty;
            const float = Type.class(ip, child) == .float;
            const op = x.operation();
            const begin: []const u8 = if (!float) "" else switch (op) {
                .add => try f.arena.print("{s} -0.0, ", .{try f.text(child)}),
                .mul => try f.arena.print("{s} 1.0, ", .{try f.text(child)}),
                else => "",
            };
            const t = try f.text(child);
            try f.set(inst, .{ .value = try f.def("call{s} {s} @llvm.vector.reduce.{s}{s}.{s}({s}{s} {s})", .{
                f.fast,
                t,
                if (float) "f" else if (op != .min and op != .max) "" else if (f.m.isSigned(child)) "s" else "u",
                @tagName(op),
                try f.suffix(ty),
                begin,
                try f.text(ty),
                try f.operand(x.operand),
            }) });
        },
        .select => {
            const x = ir.extraData(Ir.Select, data.ty_pl.payload).data;
            const t = try f.text(data.ty_pl.ty);
            try f.set(inst, .{ .value = try f.def("select {s} {s}, {s} {s}, {s} {s}", .{ try f.text(f.typeOf(x.pred)), try f.operand(x.pred), t, try f.operand(x.a), t, try f.operand(x.b) }) });
        },
        .shuffle => try f.shuffle(inst, ir.extraData(Ir.Shuffle, data.ty_pl.payload).data),
        .intcast, .trunc => try f.set(inst, .{ .value = try f.convertInt(tag, data.ty_op.operand, data.ty_op.ty) }),
        .float_cast => {
            const from = f.typeOf(data.ty_op.operand);
            const a = Type.floatBits(ip, Type.scalarType(ip, from));
            const b = Type.floatBits(ip, Type.scalarType(ip, data.ty_op.ty));
            const v = try f.operand(data.ty_op.operand);
            try f.set(inst, .{ .value = if (a == b) v else try f.def("{s} {s} {s} to {s}", .{ if (a < b) "fpext" else "fptrunc", try f.text(from), v, try f.text(data.ty_op.ty) }) });
        },
        .float_from_int, .int_from_float => {
            const from = f.typeOf(data.ty_op.operand);
            const int = if (tag == .float_from_int) from else data.ty_op.ty;
            if (f.m.repr(data.ty_op.ty) == .none) return;
            const op = if (tag == .float_from_int) (if (f.m.isSigned(int)) "sitofp" else "uitofp") else if (f.m.isSigned(int)) "fptosi" else "fptoui";
            if (f.m.repr(from) == .none) return f.set(inst, .{ .value = "zeroinitializer" });
            try f.set(inst, .{ .value = try f.def("{s} {s} {s} to {s}", .{ op, try f.text(from), try f.operand(data.ty_op.operand), try f.text(data.ty_op.ty) }) });
        },
        .bitcast => try f.bitcast(inst, data.ty_op.operand, data.ty_op.ty),
        .clz, .ctz, .popcount => {
            const ty = f.typeOf(data.ty_op.operand);
            if (f.m.repr(data.ty_op.ty) == .none) return;
            if (f.m.repr(ty) == .none) return f.set(inst, .{ .value = "zeroinitializer" });
            const t = try f.text(ty);
            const n = try f.def("call {s} @llvm.{s}.{s}({s} {s}{s})", .{
                t,
                switch (tag) {
                    .clz => "ctlz",
                    .ctz => "cttz",
                    else => "ctpop",
                },
                try f.suffix(ty),
                t,
                try f.operand(data.ty_op.operand),
                if (tag == .popcount) "" else ", i1 false",
            });
            try f.set(inst, .{ .value = try f.extendInt(n, ty, data.ty_op.ty, false) });
        },
        .byte_swap => {
            const ty = data.ty_op.ty;
            if (f.m.repr(ty) == .none) return;
            const v = try f.operand(data.ty_op.operand);
            const bits = f.m.intBits(Type.scalarType(ip, ty)).?;
            if (bits == 8) return f.set(inst, .{ .value = v });
            // LLVM swaps pairs of bytes only.
            const wide = std.mem.alignForward(u64, bits, 16);
            const t = try f.text(ty);
            const int = try f.arena.print("i{d}", .{wide});
            const lanes = if (Type.class(ip, ty) == .vector) ip.keyPayload(.vector_type, ty).len else null;
            const w = if (lanes) |n| try f.arena.print("<{d} x {s}>", .{ n, int }) else int;
            const name = if (lanes) |n| try f.arena.print("v{d}{s}", .{ n, int }) else int;
            const extended = if (wide == bits) v else try f.def("zext {s} {s} to {s}", .{ t, v, w });
            const swapped = try f.def("call {s} @llvm.bswap.{s}({s} {s})", .{ w, name, w, extended });
            if (wide == bits) return f.set(inst, .{ .value = swapped });
            const eight = if (lanes == null) "8" else try f.arena.print("splat ({s} 8)", .{int});
            const low = try f.def("lshr {s} {s}, {s}", .{ w, swapped, eight });
            try f.set(inst, .{ .value = try f.def("trunc {s} {s} to {s}", .{ w, low, t }) });
        },
        .bit_reverse => {
            const t = try f.text(data.ty_op.ty);
            try f.set(inst, .{ .value = try f.def("call {s} @llvm.bitreverse.{s}({s} {s})", .{ t, try f.suffix(data.ty_op.ty), t, try f.operand(data.ty_op.operand) }) });
        },
        .int_from_bool => try f.set(inst, try f.get(data.un_op)),
        .int_from_ptr => {
            var v = try f.operand(data.un_op);
            if (f.m.isSlice(f.typeOf(data.un_op))) v = try f.extract("{ ptr, i64 }", v, 0);
            try f.set(inst, .{ .value = try f.def("ptrtoint ptr {s} to i64", .{v}) });
        },
        .ptr_from_int => try f.set(inst, .{ .value = try f.def("inttoptr i64 {s} to ptr", .{try f.operand(data.ty_op.operand)}) }),
        .error_name => {
            f.m.uses_error_names = true;
            const code = try f.def("zext i16 {s} to i64", .{try f.operand(data.un_op)});
            const at = try f.def("getelementptr inbounds [16 x i8], ptr @.error_names, i64 {s}", .{code});
            try f.set(inst, .{ .value = try f.loadValue(.slice_const_u8_sentinel_0_type, at, .{ .alignment = 8 }) });
        },
        .cmp_lt_errors_len => {
            f.m.uses_error_count = true;
            const count = try f.def("load i32, ptr @.error_count, align 4", .{});
            const code = try f.def("zext i16 {s} to i32", .{try f.operand(data.un_op)});
            try f.set(inst, .{ .value = try f.def("icmp ult i32 {s}, {s}", .{ code, count }) });
        },
        .atomic_load => {
            const ty = data.ty_op.ty;
            const a = try f.access(f.typeOf(data.ty_op.operand));
            const t = try f.atomicType(ty);
            const v = try f.def("load atomic {s}{s}, ptr {s}{s} {t}, align {d}", .{ volatileText(a), t, try f.operand(data.ty_op.operand), f.scope(), promised.order, @max(a.alignment, Type.abiSize(ip, ty)) });
            try f.set(inst, .{ .value = try f.fromAtomic(ty, t, v) });
        },
        .atomic_store => {
            const ty = f.typeOf(data.bin_op.rhs);
            const a = try f.access(f.typeOf(data.bin_op.lhs));
            const t = try f.atomicType(ty);
            try f.put("store atomic {s}{s} {s}, ptr {s}{s} {t}, align {d}", .{ volatileText(a), t, try f.toAtomic(ty, t, data.bin_op.rhs), try f.operand(data.bin_op.lhs), f.scope(), promised.order, @max(a.alignment, Type.abiSize(ip, ty)) });
        },
        .atomic_rmw => {
            const x = ir.extraData(Ir.AtomicRmw, data.ty_pl.payload).data;
            const ty = data.ty_pl.ty;
            const a = try f.access(f.typeOf(x.ptr));
            const t = try f.atomicType(ty);
            const float = Type.class(ip, ty) == .float;
            const signed = f.m.isSigned(ty);
            const op: []const u8 = switch (x.operation()) {
                .Xchg => "xchg",
                .Add => if (float) "fadd" else "add",
                .Sub => if (float) "fsub" else "sub",
                .And => "and",
                .Nand => "nand",
                .Or => "or",
                .Xor => "xor",
                .Max => if (float) "fmax" else if (signed) "max" else "umax",
                .Min => if (float) "fmin" else if (signed) "min" else "umin",
            };
            const v = try f.def("atomicrmw {s}{s} ptr {s}, {s} {s}{s} {t}, align {d}", .{ volatileText(a), op, try f.operand(x.ptr), t, try f.toAtomic(ty, t, x.operand), f.scope(), promised.order, @max(a.alignment, Type.abiSize(ip, ty)) });
            try f.set(inst, .{ .value = try f.fromAtomic(ty, t, v) });
        },
        .cmpxchg => {
            const x = ir.extraData(Ir.Cmpxchg, data.ty_pl.payload).data;
            const ty = f.typeOf(x.expected);
            const a = try f.access(f.typeOf(x.ptr));
            const t = try f.atomicType(ty);
            const both = try f.def("cmpxchg {s}{s}ptr {s}, {s} {s}, {s} {s}{s} {t} {t}, align {d}", .{ if (x.flags.weak) "weak " else "", volatileText(a), try f.operand(x.ptr), t, try f.toAtomic(ty, t, x.expected), t, try f.toAtomic(ty, t, x.new), f.scope(), x.flags.success, x.flags.failure, @max(a.alignment, Type.abiSize(ip, ty)) });
            const old = try f.fromAtomic(ty, t, try f.def("extractvalue {{ {s}, i1 }} {s}, 0", .{ t, both }));
            const done = try f.def("extractvalue {{ {s}, i1 }} {s}, 1", .{ t, both });
            const opt = data.ty_pl.ty;
            const held = try f.text(ty);
            if (Type.optionalReprIsPayload(ip, ty)) return f.set(inst, .{ .value = try f.def("select i1 {s}, {s} zeroinitializer, {s} {s}", .{ done, held, held, old }) });
            const failed = try f.def("xor i1 {s}, true", .{done});
            try f.set(inst, .{ .value = try f.pair(try f.text(opt), held, old, "i1", failed) });
        },
        .ret_addr, .frame_addr => {
            const p = if (tag == .ret_addr) try f.def("call ptr @llvm.returnaddress(i32 0)", .{}) else try f.def("call ptr @llvm.frameaddress.p0(i32 0)", .{});
            try f.set(inst, .{ .value = try f.def("ptrtoint ptr {s} to i64", .{p}) });
        },
        .extern_ptr, .extern_pcrel, .extern_tls => {
            const symbol = ip.stringSlice(@fromBackingInt(data.ty_pl.payload));
            const weak = Type.class(ip, data.ty_pl.ty) == .optional;
            const child = Type.childType(ip, if (weak) Type.childType(ip, data.ty_pl.ty) else data.ty_pl.ty);
            const s = try f.m.externSymbol(symbol, .{ .kind = if (tag == .extern_tls) .thread_local else if (Type.class(ip, child) == .@"fn") .function else .data, .weak = weak, .hidden = tag == .extern_pcrel });
            try f.set(inst, .{ .value = if (tag == .extern_tls) try f.def("call ptr @llvm.threadlocal.address.p0(ptr {s})", .{s}) else s });
        },
        .tls_ptr => {
            const s = try f.m.navSymbol(@fromBackingInt(data.ty_pl.payload));
            try f.set(inst, .{ .value = if (f.m.zcu.single_threaded) s else try f.def("call ptr @llvm.threadlocal.address.p0(ptr {s})", .{s}) });
        },
        .err_return_trace => try f.set(inst, .{ .value = f.trace }),
        .set_err_return_trace => f.trace = try f.operand(data.un_op),
        .save_err_return_trace_index => if (data.ty_pl.ty != .none) try f.set(inst, .{
            .value = if (std.mem.eql(u8, f.trace, "null")) "0" else try f.def("load i64, ptr {s}, align 8", .{try f.offset(f.trace, Type.fieldOffset(ip, data.ty_pl.ty, data.ty_pl.payload))}),
        }),

        .block => {
            const x = ir.extraData(Ir.Block, data.ty_pl.payload);
            try f.block(inst, data.ty_pl.ty, ir.bodySlice(x.end, x.data.body_len));
        },
        .loop => {
            const x = ir.extraData(Ir.Block, data.ty_pl.payload);
            if (try f.labeledSwitch(inst, ir.bodySlice(x.end, x.data.body_len), stored)) return;
            try f.terminate("br label %x{d}", .{@backingInt(inst)});
            try f.start(try f.arena.print("%x{d}", .{@backingInt(inst)}));
            try f.lowerBody(ir.bodySlice(x.end, x.data.body_len));
        },
        .repeat => if (f.dispatches.get(data.repeat.loop_inst)) |d|
            try f.dispatch(d, stored)
        else
            try f.terminate("br label %x{d}", .{@backingInt(data.repeat.loop_inst)}),
        .br => try f.br(data.br.block_inst, data.br.operand),
        .cond_br => try f.condBr(data.pl_op),
        .switch_br => try f.switchBr(data.pl_op),
        .ret => try f.ret(data.un_op),
        .unreach => try f.terminate("unreachable", .{}),
        .trap => {
            try f.put("call void @llvm.trap()", .{});
            try f.terminate("unreachable", .{});
        },
        .breakpoint => try f.put("call void @llvm.debugtrap()", .{}),
        .c_va_start => {
            const s = try f.slot(24, 8);
            try f.put("call void @llvm.va_start.p0(ptr {s})", .{s});
            try f.set(inst, .{ .memory = s });
        },
        .c_va_arg => {
            const ty = data.ty_op.ty;
            if (f.m.repr(ty) == .none) return;
            const at = try f.vaArg(ty, try f.operand(data.ty_op.operand));
            // Callers promote a variadic f32 to f64, as C does.
            if (ty == .f32_type) return f.set(inst, .{ .value = try f.def("fptrunc double {s} to float", .{try f.def("load double, ptr {s}, align 8", .{at})}) });
            try f.set(inst, try f.load(ty, at, .{ .alignment = @min(8, f.m.alignOf(ty)) }));
        },
        .c_va_copy => {
            const s = try f.slot(24, 8);
            try f.put("call void @llvm.va_copy.p0(ptr {s}, ptr {s})", .{ s, try f.operand(data.ty_op.operand) });
            try f.set(inst, .{ .memory = s });
        },
        .call => try f.call(inst),

        .struct_field_ptr => {
            const x = ir.extraData(Ir.StructField, data.ty_pl.payload).data;
            const container = Type.childType(ip, f.typeOf(x.operand));
            try f.set(inst, .{ .value = try f.offset(try f.operand(x.operand), Type.fieldOffset(ip, container, x.index)) });
        },
        .struct_field_val => try f.fieldValue(inst, ir.extraData(Ir.StructField, data.ty_pl.payload).data, data.ty_pl.ty),
        .ptr_elem_ptr, .slice_elem_ptr => {
            const x = ir.extraData(Ir.Bin, data.ty_pl.payload).data;
            const e = try f.elements(x.lhs);
            try f.set(inst, .{ .value = try f.element(e.base, e.child, x.rhs) });
        },
        .ptr_add => {
            const x = ir.extraData(Ir.Bin, data.ty_pl.payload).data;
            const p = Type.ptrInfo(ip, f.typeOf(x.lhs));
            const child = if (p.flags.size == .one) Type.childType(ip, p.child) else p.child;
            var base = try f.operand(x.lhs);
            if (p.flags.size == .slice) base = try f.extract("{ ptr, i64 }", base, 0);
            // The addend of a subtraction is negative.
            try f.set(inst, .{ .value = try f.def("getelementptr inbounds [{d} x i8], ptr {s}, i64 {s}", .{ Type.abiSize(ip, child), base, try f.operand(x.rhs) }) });
        },
        .ptr_elem_val, .slice_elem_val => {
            const e = try f.elements(data.bin_op.lhs);
            if (f.m.repr(e.child) == .none) return;
            if (tag == .ptr_elem_val and e.child == .bool_type) {
                const child = Type.childType(ip, f.typeOf(data.bin_op.lhs));
                if (Type.class(ip, child) == .vector) {
                    const whole = try f.loadValue(child, e.base, .{ .alignment = 1, .is_volatile = e.access.is_volatile });
                    return f.set(inst, .{ .value = try f.def("extractelement {s} {s}, i64 {s}", .{ try f.text(child), whole, try f.operand(data.bin_op.rhs) }) });
                }
            }
            try f.set(inst, try f.load(e.child, try f.element(e.base, e.child, data.bin_op.rhs), e.access));
        },
        .array_elem_val => {
            const ty = f.typeOf(data.bin_op.lhs);
            const child = Type.childType(ip, ty);
            if (f.m.repr(child) == .none) return;
            if (Type.class(ip, ty) == .vector) return f.set(inst, .{ .value = try f.def("extractelement {s} {s}, i64 {s}", .{ try f.text(ty), try f.operand(data.bin_op.lhs), try f.operand(data.bin_op.rhs) }) });
            try f.setLoaded(inst, child, try f.element(try f.memory(data.bin_op.lhs), child, data.bin_op.rhs), .{ .alignment = f.m.alignOf(child) });
        },
        .vector_store_elem => {
            const x = ir.extraData(Ir.Bin, data.pl_op.payload).data;
            const ptr_ty = f.typeOf(data.pl_op.operand);
            const ty = Type.childType(ip, ptr_ty);
            const child = Type.childType(ip, ty);
            const a = try f.access(ptr_ty);
            const base = try f.operand(data.pl_op.operand);
            if (child != .bool_type) return f.store(child, try f.get(x.rhs), try f.element(base, child, x.lhs), .{ .alignment = @min(a.alignment, f.m.alignOf(child)), .is_volatile = a.is_volatile });
            const whole = try f.loadValue(ty, base, a);
            const changed = try f.def("insertelement {s} {s}, i1 {s}, i64 {s}", .{ try f.text(ty), whole, try f.operand(x.rhs), try f.operand(x.lhs) });
            try f.store(ty, .{ .value = changed }, base, a);
        },
        .slice_ptr, .slice_len => {
            const v = try f.operand(data.ty_op.operand);
            try f.set(inst, .{ .value = try f.extract("{ ptr, i64 }", v, @intFromBool(tag == .slice_len)) });
        },
        .slice => {
            const x = ir.extraData(Ir.Bin, data.ty_pl.payload).data;
            try f.set(inst, .{ .value = try f.pair("{ ptr, i64 }", "ptr", try f.operand(x.lhs), "i64", try f.operand(x.rhs)) });
        },

        .is_null, .is_non_null => {
            const ty = f.typeOf(data.un_op);
            const child = Type.childType(ip, ty);
            const flag = if (Type.class(ip, ty) == .pointer or Type.optionalReprIsPayload(ip, child)) flag: {
                var v = try f.operand(data.un_op);
                if (f.m.isSlice(ty)) v = try f.extract("{ ptr, i64 }", v, 0);
                const t = if (f.m.isSlice(ty)) "ptr" else try f.text(ty);
                break :flag try f.def("icmp ne {s} {s}, {s}", .{ t, v, if (std.mem.eql(u8, t, "ptr")) "null" else "0" });
            } else if (f.m.repr(ty) == .none) "false" else if (f.m.repr(ty) == .memory)
                try f.loadValue(.bool_type, try f.offset(try f.memory(data.un_op), Type.optionalFlagOffset(ip, ty)), .{ .alignment = 1 })
            else if (f.m.repr(child) == .none)
                try f.operand(data.un_op)
            else
                try f.extract(try f.text(ty), try f.operand(data.un_op), 1);
            try f.set(inst, .{ .value = if (tag == .is_non_null) flag else try f.def("xor i1 {s}, true", .{flag}) });
        },
        .optional_payload => {
            const ty = f.typeOf(data.ty_op.operand);
            const child = Type.childType(ip, ty);
            if (f.m.repr(child) == .none) return;
            // Also `[*c]T` as an optional.
            if (Type.class(ip, ty) == .pointer or Type.optionalReprIsPayload(ip, child) or f.m.repr(ty) == .memory) return f.set(inst, try f.get(data.ty_op.operand));
            try f.set(inst, .{ .value = try f.extract(try f.text(ty), try f.operand(data.ty_op.operand), 0) });
        },
        .optional_payload_ptr => try f.set(inst, try f.get(data.ty_op.operand)),
        .optional_payload_ptr_set => {
            const ptr_ty = f.typeOf(data.ty_op.operand);
            const ty = Type.childType(ip, ptr_ty);
            const p = try f.operand(data.ty_op.operand);
            if (Type.class(ip, ty) == .optional and !Type.optionalReprIsPayload(ip, Type.childType(ip, ty))) {
                const at = Type.optionalFlagOffset(ip, ty);
                try f.store(.bool_type, .{ .value = "true" }, try f.offset(p, at), part(try f.access(ptr_ty), at));
            }
            try f.set(inst, .{ .value = p });
        },
        .wrap_optional => {
            const ty = data.ty_op.ty;
            const child = Type.childType(ip, ty);
            if (Type.optionalReprIsPayload(ip, child)) return f.set(inst, try f.get(data.ty_op.operand));
            if (f.m.repr(child) == .none) return f.set(inst, .{ .value = "true" });
            if (f.m.repr(ty) == .value) return f.set(inst, .{ .value = try f.pair(try f.text(ty), try f.text(child), try f.operand(data.ty_op.operand), "i1", "true") });
            const s = try f.slotFor(ty);
            try f.store(child, .{ .memory = try f.memory(data.ty_op.operand) }, s, .{ .alignment = f.m.alignOf(ty) });
            try f.store(.bool_type, .{ .value = "true" }, try f.offset(s, Type.optionalFlagOffset(ip, ty)), .{ .alignment = 1 });
            try f.set(inst, .{ .memory = s });
        },
        .is_err, .is_non_err => {
            const code = try f.errorOf(data.un_op);
            try f.set(inst, .{ .value = try f.def("icmp {s} i16 {s}, 0", .{ if (tag == .is_err) "ne" else "eq", code }) });
        },
        .unwrap_errunion_err => try f.set(inst, .{ .value = try f.errorOf(data.ty_op.operand) }),
        .unwrap_errunion_payload => {
            const ty = f.typeOf(data.ty_op.operand);
            const payload = ip.keyPayload(.error_union_type, ty).payload_type;
            switch (f.m.repr(payload)) {
                .none => {},
                .value => try f.set(inst, .{ .value = try f.extract(try f.text(ty), try f.operand(data.ty_op.operand), 0) }),
                .memory => try f.set(inst, .{ .memory = try f.offset(try f.memory(data.ty_op.operand), Type.errorUnionLayout(ip, ty).payload_offset) }),
            }
        },
        .unwrap_errunion_payload_ptr, .unwrap_errunion_err_ptr, .errunion_payload_ptr_set => {
            const ptr_ty = f.typeOf(data.ty_op.operand);
            const layout = Type.errorUnionLayout(ip, Type.childType(ip, ptr_ty));
            const p = try f.operand(data.ty_op.operand);
            if (tag == .unwrap_errunion_err_ptr) {
                const at = try f.offset(p, layout.err_offset);
                // The type says whether it is the error or a pointer to it.
                return f.set(inst, .{ .value = if (Type.class(ip, data.ty_op.ty) == .pointer) at else try f.def("load i16, ptr {s}, align {d}", .{ at, part(try f.access(ptr_ty), layout.err_offset).alignment }) });
            }
            if (tag == .errunion_payload_ptr_set) try f.put("store i16 0, ptr {s}, align {d}", .{ try f.offset(p, layout.err_offset), part(try f.access(ptr_ty), layout.err_offset).alignment });
            try f.set(inst, .{ .value = try f.offset(p, layout.payload_offset) });
        },
        .wrap_errunion_payload, .wrap_errunion_err => {
            const ty = data.ty_op.ty;
            const payload = ip.keyPayload(.error_union_type, ty).payload_type;
            const layout = Type.errorUnionLayout(ip, ty);
            const is_err = tag == .wrap_errunion_err;
            const code = if (is_err) try f.operand(data.ty_op.operand) else "0";
            switch (f.m.repr(ty)) {
                .none => {},
                .value => {
                    if (f.m.repr(payload) == .none) return f.set(inst, .{ .value = code });
                    const v = if (is_err) "undef" else try f.operand(data.ty_op.operand);
                    try f.set(inst, .{ .value = try f.pair(try f.text(ty), try f.text(payload), v, "i16", code) });
                },
                .memory => {
                    const s = try f.slotFor(ty);
                    try f.put("store i16 {s}, ptr {s}, align {d}", .{ code, try f.offset(s, layout.err_offset), f.m.alignOf(ty) });
                    if (!is_err) try f.store(payload, .{ .memory = try f.memory(data.ty_op.operand) }, try f.offset(s, layout.payload_offset), .{ .alignment = f.m.alignOf(payload) });
                    try f.set(inst, .{ .memory = s });
                },
            }
        },

        .aggregate_init => try f.aggregate(inst, data.ty_pl.ty, ir.extraData(Ir.Aggregate, data.ty_pl.payload)),
        .union_init => {
            const x = ir.extraData(Ir.StructField, data.ty_pl.payload).data;
            const ty = data.ty_pl.ty;
            const from = f.typeOf(x.operand);
            if (f.m.repr(ty) == .none) return;
            if (Type.isPacked(ip, ty)) return f.bitcast(inst, x.operand, ty);
            const s = try f.slotOf(inst, ty);
            const layout = Type.unionLayout(ip, ty);
            if (layout.tag_size != 0) {
                const tag_ty = ip.structInfo(ty).tag_type;
                const bits = f.m.intBits(tag_ty).?;
                try f.store(tag_ty, .{ .value = try f.arena.print("{d}", .{Type.unionFieldTag(ip, ty, x.index) & (@as(u64, std.math.maxInt(u64)) >> @intCast(64 - @min(64, bits)))}) }, try f.offset(s, layout.tag_offset), .{ .alignment = f.m.alignOf(tag_ty) });
            }
            if (f.m.repr(from) != .none) try f.store(from, if (f.m.repr(from) == .memory) .{ .memory = try f.memory(x.operand) } else try f.get(x.operand), try f.offset(s, layout.payload_offset), .{ .alignment = f.m.alignOf(from) });
            try f.set(inst, .{ .memory = s });
        },
        .get_union_tag => {
            const ty = f.typeOf(data.ty_op.operand);
            if (f.m.repr(data.ty_op.ty) == .none) return;
            const layout = Type.unionLayout(ip, ty);
            try f.set(inst, try f.load(data.ty_op.ty, try f.offset(try f.memory(data.ty_op.operand), layout.tag_offset), .{ .alignment = f.m.alignOf(data.ty_op.ty) }));
        },
        .set_union_tag => {
            const ptr_ty = f.typeOf(data.bin_op.lhs);
            const layout = Type.unionLayout(ip, Type.childType(ip, ptr_ty));
            if (layout.tag_size == 0) return;
            try f.store(f.typeOf(data.bin_op.rhs), try f.get(data.bin_op.rhs), try f.offset(try f.operand(data.bin_op.lhs), layout.tag_offset), part(try f.access(ptr_ty), layout.tag_offset));
        },
        .memcpy, .memmove => {
            const dst = try f.elements(data.bin_op.lhs);
            const src = try f.elements(data.bin_op.rhs);
            const size = Type.abiSize(ip, dst.child);
            if (size == 0) return;
            const len = try f.lengthOf(data.bin_op.lhs, tag == .memcpy);
            const bytes = if (size == 1) len else try f.def("mul{s} i64 {s}, {d}", .{ if (facts.no_wrap) " nuw" else "", len, size });
            try f.put("call void @llvm.{s}.p0.p0.i64(ptr align {d} {s}, ptr align {d} {s}, i64 {s}, i1 {})", .{ @tagName(tag), dst.access.alignment, dst.base, src.access.alignment, src.base, bytes, dst.access.is_volatile or src.access.is_volatile });
        },
        .memset => try f.fill(data.bin_op.lhs, data.bin_op.rhs),
        .tag_name => {
            const ty = f.typeOf(data.ty_op.operand);
            if (f.m.repr(ty) == .none) return f.unsupported("@tagName of an enum with one value", .{});
            try f.m.tag_names.put(f.m.gpa, ty, {});
            try f.set(inst, .{ .value = try f.def("call fastcc {{ ptr, i64 }} @.tag_name.{d}({s} {s})", .{ @backingInt(ty), try f.text(ty), try f.operand(data.ty_op.operand) }) });
        },
        .assembly => try f.assembly(inst, data.ty_pl.ty, ir.extraData(Ir.Asm, data.ty_pl.payload)),
        .dbg_stmt, .dbg_inline_begin, .dbg_inline_end => if (f.m.options.debug_info) try f.debug(tag, data),
        .comptime_tick, .comptime_quota, .comptime_dep, .comptime_effect, .comptime_exit, .comptime_ref => unreachable, // comptime evaluator only
    }
}

fn debug(f: *FuncGen, tag: Inst.Tag, data: Inst.Data) Error!void {
    switch (tag) {
        .dbg_stmt => {
            f.line = data.dbg_stmt.line;
            f.column = data.dbg_stmt.column;
        },
        .dbg_inline_begin => {
            const x = f.ir.extraData(Ir.DbgInline, data.dbg_inline.payload).data;
            const s = f.scopes.items[f.scopes.items.len - 1];
            const subprogram = try f.m.subprogram(data.dbg_inline.func);
            const call_id = try f.m.newMetadata();
            const w = &f.m.metadata.writer;
            try w.print("distinct !DILocation(line: {d}, column: {d}, scope: !{d}", .{ s.base_line +% x.line + 1, x.column + 1, s.subprogram });
            if (s.call) |c| try w.print(", inlinedAt: !{d}", .{c});
            try w.writeAll(")\n");
            try f.scopes.append(f.arena, .{ .subprogram = subprogram, .base_line = f.m.baseLine(data.dbg_inline.func), .call = call_id, .line = f.line, .column = f.column });
            f.line = 0;
            f.column = 0;
        },
        else => {
            const s = f.scopes.pop().?;
            f.line = s.line;
            f.column = s.column;
        },
    }
    try f.locate();
}

fn binary(f: *FuncGen, inst: Inst.Index, op: []const u8, flags: []const u8, x: @FieldType(Inst.Data, "bin_op")) Error!void {
    try f.set(inst, .{ .value = try f.def("{s}{s} {s} {s}, {s}", .{ op, flags, try f.text(f.typeOf(x.lhs)), try f.operand(x.lhs), try f.operand(x.rhs) }) });
}

/// The flag of an operation whose exact result fits its type.
fn fits(f: *FuncGen, inst: Inst.Index) []const u8 {
    if (!f.m.options.facts.no_wrap or !f.ir.instructions.items(.facts)[@backingInt(inst)].exact) return "";
    return if (f.m.isSigned(f.ir.typeOfIndex(inst, f.ip))) " nsw" else " nuw";
}

/// The flag of a right shift or division that drops nothing.
fn dropsNothing(f: *FuncGen, inst: Inst.Index) []const u8 {
    return if (f.m.options.facts.no_wrap and f.ir.instructions.items(.facts)[@backingInt(inst)].exact) " exact" else "";
}

fn compare(f: *FuncGen, op: std.math.CompareOperator, lhs: Ref, rhs: Ref) Error![]const u8 {
    const ty = f.typeOf(lhs);
    const elem = Type.scalarType(f.ip, ty);
    if (f.m.repr(ty) == .none) return if (op == .eq or op == .lte or op == .gte) "true" else "false";
    const t = try f.text(ty);
    const a = try f.operand(lhs);
    const b = try f.operand(rhs);
    if (Type.class(f.ip, elem) == .float) return f.def("fcmp{s} {s} {s} {s}, {s}", .{ f.fast, switch (op) {
        .lt => "olt",
        .lte => "ole",
        .eq => "oeq",
        .gte => "oge",
        .gt => "ogt",
        .neq => "une",
    }, t, a, b });
    const signed: []const u8 = if (op == .eq or op == .neq) "" else if (f.m.isSigned(elem)) "s" else "u";
    return f.def("icmp {s}{s} {s} {s}, {s}", .{ signed, switch (op) {
        .lt => "lt",
        .lte => "le",
        .eq => "eq",
        .gte => "ge",
        .gt => "gt",
        .neq => "ne",
    }, t, a, b });
}

fn divide(f: *FuncGen, inst: Inst.Index, tag: Inst.Tag, x: @FieldType(Inst.Data, "bin_op")) Error!void {
    const ty = f.typeOf(x.lhs);
    const t = try f.text(ty);
    const a = try f.operand(x.lhs);
    const b = try f.operand(x.rhs);
    const vector = Type.class(f.ip, ty) == .vector;
    const float = Type.class(f.ip, Type.scalarType(f.ip, ty)) == .float;
    const bool_type: []const u8 = if (vector) try f.arena.print("<{d} x i1>", .{f.ip.keyPayload(.vector_type, ty).len}) else "i1";
    if (float) return f.set(inst, .{
        .value = switch (tag) {
            .rem => try f.floatRemainder(ty, a, b),
            .mod => mod: {
                // Moved into the divisor's range from below.
                const r = try f.floatRemainder(ty, a, b);
                const moved = try f.floatRemainder(ty, try f.def("fadd{s} {s} {s}, {s}", .{ f.fast, t, r, b }), b);
                const negative = try f.def("fcmp olt {s} {s}, zeroinitializer", .{ t, a });
                break :mod try f.def("select {s} {s}, {s} {s}, {s} {s}", .{ bool_type, negative, t, moved, t, r });
            },
            else => rounded: {
                const op = switch (tag) {
                    .div_trunc => "trunc",
                    .div_floor => "floor",
                    else => "ceil",
                };
                break :rounded try f.floatCall(op, op, ty, &.{try f.def("fdiv{s} {s} {s}, {s}", .{ f.fast, t, a, b })});
            },
        },
    });
    const signed: u8 = if (f.m.isSigned(ty)) 's' else 'u';
    if (tag == .rem or (tag == .mod and signed == 'u')) return f.set(inst, .{ .value = try f.def("{c}rem {s} {s}, {s}", .{ signed, t, a, b }) });
    if (tag == .div_trunc or (tag == .div_floor and signed == 'u')) return f.set(inst, .{ .value = try f.def("{c}div{s} {s} {s}, {s}", .{ signed, f.dropsNothing(inst), t, a, b }) });
    const r = try f.def("{c}rem {s} {s}, {s}", .{ signed, t, a, b });
    const inexact = try f.def("icmp ne {s} {s}, zeroinitializer", .{ t, r });
    // The quotient rounded toward zero is off by one where the remainder's
    // sign says so.
    const adjust = if (signed == 'u') inexact else adjust: {
        const signs = try f.def("xor {s} {s}, {s}", .{ t, r, b });
        const wrong = try f.def("icmp {s} {s} {s}, zeroinitializer", .{ if (tag == .div_ceil) "sge" else "slt", t, signs });
        break :adjust try f.def("and {s} {s}, {s}", .{ bool_type, inexact, wrong });
    };
    if (tag == .mod) {
        const moved = try f.def("add {s} {s}, {s}", .{ t, r, b });
        return f.set(inst, .{ .value = try f.def("select {s} {s}, {s} {s}, {s} {s}", .{ bool_type, adjust, t, moved, t, r }) });
    }
    const q = try f.def("{c}div {s} {s}, {s}", .{ signed, t, a, b });
    const one = try f.def("{s} {s} {s} to {s}", .{ if (tag == .div_ceil) "zext" else "sext", bool_type, adjust, t });
    try f.set(inst, .{ .value = try f.def("add {s} {s}, {s}", .{ t, q, one }) });
}

fn floatRemainder(f: *FuncGen, ty: Index, a: []const u8, b: []const u8) Error![]const u8 {
    if (Type.floatBits(f.ip, Type.scalarType(f.ip, ty)) == 128) return f.floatCall("", "fmod", ty, &.{ a, b });
    return f.def("frem{s} {s} {s}, {s}", .{ f.fast, try f.text(ty), a, b });
}

/// A math operation, through LLVM's intrinsic, or for the types whose
/// functions LLVM names after another C library's, compiler_rt's function.
fn floatCall(f: *FuncGen, intrinsic: []const u8, function: []const u8, ty: Index, args: []const []const u8) Error![]const u8 {
    const elem = Type.scalarType(f.ip, ty);
    const bits = Type.floatBits(f.ip, elem);
    const t = try f.text(ty);
    var list: Writer.Allocating = .init(f.arena);
    for (args, 0..) |a, i| try list.writer.print("{s}{s} {s}", .{ if (i == 0) "" else ", ", t, a });
    if ((bits != 16 and bits != 128) or std.mem.eql(u8, function, "fabs")) return f.def("call{s} {s} @llvm.{s}.{s}({s})", .{ f.fast, t, intrinsic, try f.suffix(ty), list.written() });
    if (elem != ty) {
        const n = f.ip.keyPayload(.vector_type, ty).len;
        const parts = try f.arena.alloc([]const u8, args.len);
        var whole: []const u8 = "poison";
        for (0..n) |i| {
            for (parts, args) |*p, a| p.* = try f.def("extractelement {s} {s}, i64 {d}", .{ t, a, i });
            const v = try f.floatCall(intrinsic, function, elem, parts);
            whole = try f.def("insertelement {s} {s}, {s} {s}, i64 {d}", .{ t, whole, try f.text(elem), v, i });
        }
        return whole;
    }
    const symbol = if (bits == 16) try f.arena.print("__{s}h", .{function}) else try f.arena.print("{s}f128", .{function});
    var params: Writer.Allocating = .init(f.m.arena.allocator());
    for (args, 0..) |_, i| try params.writer.print("{s}{s}", .{ if (i == 0) "" else ", ", t });
    const declaration = try f.m.arena.allocator().print("declare {s} @{s}({s}) memory(none)", .{ t, symbol, params.written() });
    const callee = try f.m.externSymbol(try f.m.arena.allocator().dupe(u8, symbol), .{ .kind = .function, .declaration = declaration });
    return f.def("call {s} {s}({s})", .{ t, callee, list.written() });
}

/// The overload suffix of an intrinsic on `ty`: `v4i32`, `f64`.
fn suffix(f: *FuncGen, ty: Index) Error![]const u8 {
    const elem = Type.scalarType(f.ip, ty);
    const scalar = if (f.m.intBits(elem)) |bits| try f.arena.print("i{d}", .{bits}) else if (Type.class(f.ip, elem) == .float) try f.arena.print("f{d}", .{Type.floatBits(f.ip, elem)}) else "p0";
    if (elem == ty) return scalar;
    return f.arena.print("v{d}{s}", .{ f.ip.keyPayload(.vector_type, ty).len, scalar });
}

/// `ref`, a shift amount, as an integer of type `ty`.
fn resized(f: *FuncGen, ref: Ref, ty: Index) Error![]const u8 {
    const from = f.typeOf(ref);
    if (f.m.repr(from) == .none) return "zeroinitializer";
    return f.extendInt(try f.operand(ref), from, ty, false);
}

fn extendInt(f: *FuncGen, v: []const u8, from: Index, to: Index, signed: bool) Error![]const u8 {
    const a = f.m.intBits(Type.scalarType(f.ip, from)).?;
    const b = f.m.intBits(Type.scalarType(f.ip, to)).?;
    if (a == b) return v;
    return f.def("{s} {s} {s} to {s}", .{ if (a > b) "trunc" else if (signed) "sext" else "zext", try f.text(from), v, try f.text(to) });
}

fn convertInt(f: *FuncGen, tag: Inst.Tag, ref: Ref, to: Index) Error![]const u8 {
    const from = f.typeOf(ref);
    if (f.m.repr(to) == .none) return "";
    if (f.m.repr(from) == .none) return "zeroinitializer";
    const signed = f.m.isSigned(from);
    const v = try f.operand(ref);
    const a = f.m.intBits(Type.scalarType(f.ip, from)).?;
    const b = f.m.intBits(Type.scalarType(f.ip, to)).?;
    // `intcast` keeps the value, so what it drops is sign bits or zeros.
    if (a > b and tag == .intcast and f.m.options.facts.no_wrap) {
        const flag = if (signed and f.m.isSigned(to)) " nsw" else if (signed) " nuw nsw" else if (f.m.isSigned(to)) " nuw" else " nuw";
        if (signed and !f.m.isSigned(to)) return f.def("trunc nuw {s} {s} to {s}", .{ try f.text(from), v, try f.text(to) });
        return f.def("trunc{s} {s} {s} to {s}", .{ flag, try f.text(from), v, try f.text(to) });
    }
    return f.extendInt(v, from, to, signed);
}

fn shuffle(f: *FuncGen, inst: Inst.Index, x: Ir.Shuffle) Error!void {
    const a_ty = f.typeOf(x.a);
    const b_ty = f.typeOf(x.b);
    const a_len = f.ip.keyPayload(.vector_type, a_ty).len;
    const b_len = f.ip.keyPayload(.vector_type, b_ty).len;
    const len = @max(a_len, b_len);
    const elem = try f.text(Type.childType(f.ip, a_ty));
    // LLVM takes two vectors of one length.
    const a = try f.widened(x.a, elem, a_len, len);
    const b = try f.widened(x.b, elem, b_len, len);
    const mask = f.ip.indexToKey(x.mask).aggregate;
    const n = f.ip.keyPayload(.vector_type, mask.ty).len;
    var out: Writer.Allocating = .init(f.arena);
    for (0..n) |i| {
        const m = switch (mask.storage) {
            .elems => |e| e[i],
            .repeated_elem => |e| e,
            .bytes => unreachable, // u8 only
        };
        if (i != 0) try out.writer.writeAll(", ");
        if (f.ip.keyTag(m) == .undef) {
            try out.writer.writeAll("i32 poison");
            continue;
        }
        const from = f.ip.intValue(i32, m).?;
        try out.writer.print("i32 {d}", .{if (from >= 0) @as(u32, @intCast(from)) else len + @as(u32, @intCast(~from))});
    }
    try f.set(inst, .{ .value = try f.def("shufflevector <{d} x {s}> {s}, <{d} x {s}> {s}, <{d} x i32> <{s}>", .{ len, elem, a, len, elem, b, n, out.written() }) });
}

fn widened(f: *FuncGen, ref: Ref, elem: []const u8, from: u32, to: u32) Error![]const u8 {
    if (from == 0) return "poison";
    const v = try f.operand(ref);
    if (from == to) return v;
    var out: Writer.Allocating = .init(f.arena);
    for (0..to) |i| {
        if (i != 0) try out.writer.writeAll(", ");
        if (i < from) try out.writer.print("i32 {d}", .{i}) else try out.writer.writeAll("i32 poison");
    }
    return f.def("shufflevector <{d} x {s}> {s}, <{d} x {s}> poison, <{d} x i32> <{s}>", .{ from, elem, v, from, elem, to, out.written() });
}

fn bitcast(f: *FuncGen, inst: Inst.Index, ref: Ref, to: Index) Error!void {
    const from = f.typeOf(ref);
    const a = f.m.repr(from);
    const b = f.m.repr(to);
    if (b == .none or a == .none) return;
    if (a == .value and b == .value) {
        const x = try f.text(from);
        const y = try f.text(to);
        const v = try f.operand(ref);
        if (std.mem.eql(u8, x, y)) return f.set(inst, .{ .value = v });
        const plain = x[0] != '{' and y[0] != '{';
        if (plain and std.mem.eql(u8, x, "ptr")) return f.set(inst, .{ .value = try f.def("ptrtoint ptr {s} to {s}", .{ v, y }) });
        if (plain and std.mem.eql(u8, y, "ptr")) return f.set(inst, .{ .value = try f.def("inttoptr {s} {s} to ptr", .{ x, v }) });
        if (plain) return f.set(inst, .{ .value = try f.def("bitcast {s} {s} to {s}", .{ x, v, y }) });
    }
    if (a == .memory and b == .memory) return f.set(inst, .{ .memory = try f.memory(ref) });
    // One of them is an array or a struct: through memory large enough for
    // either.
    const s = try f.slot(@max(Type.abiSize(f.ip, from), Type.abiSize(f.ip, to)), @max(f.m.alignOf(from), f.m.alignOf(to)));
    try f.store(from, if (a == .memory) .{ .memory = try f.memory(ref) } else try f.get(ref), s, .{ .alignment = f.m.alignOf(from) });
    try f.setLoaded(inst, to, s, .{ .alignment = f.m.alignOf(to) });
}

/// Atomics of a single-threaded program only order it with its own signal
/// handlers.
fn scope(f: *const FuncGen) []const u8 {
    return if (f.m.zcu.single_threaded) " syncscope(\"singlethread\")" else "";
}

fn atomicType(f: *FuncGen, ty: Index) Error![]const u8 {
    return if (f.m.intBits(ty) != null) f.heldType(ty) else f.text(ty);
}

fn toAtomic(f: *FuncGen, ty: Index, held: []const u8, ref: Ref) Error![]const u8 {
    const v = try f.operand(ref);
    const t = try f.text(ty);
    if (std.mem.eql(u8, held, t)) return v;
    return f.def("{s} {s} {s} to {s}", .{ if (f.m.isSigned(ty)) "sext" else "zext", t, v, held });
}

fn fromAtomic(f: *FuncGen, ty: Index, held: []const u8, v: []const u8) Error![]const u8 {
    const t = try f.text(ty);
    if (std.mem.eql(u8, held, t)) return v;
    return f.def("trunc {s} {s} to {s}", .{ held, v, t });
}

fn fieldValue(f: *FuncGen, inst: Inst.Index, x: Ir.StructField, ty: Index) Error!void {
    const container = f.typeOf(x.operand);
    if (f.m.repr(ty) == .none) return;
    switch (try f.get(x.operand)) {
        .none => return f.unsupported("a field of a value without bits", .{}),
        .overflow => |v| try f.set(inst, .{ .value = try f.def("extractvalue {{ {s}, i1 }} {s}, {d}", .{ try f.text(Type.fieldType(f.ip, container, 0)), v, x.index }) }),
        .memory => |p| try f.setLoaded(inst, ty, try f.offset(p, Type.fieldOffset(f.ip, container, x.index)), .{ .alignment = f.m.alignOf(ty) }),
        .value => |v| {
            if (f.m.isSlice(container)) return f.set(inst, .{ .value = try f.extract("{ ptr, i64 }", v, x.index) });
            return f.unsupported("a field of a packed value", .{});
        },
    }
}

/// The error code of error union `ref`.
fn errorOf(f: *FuncGen, ref: Ref) Error![]const u8 {
    const ty = f.typeOf(ref);
    const layout = Type.errorUnionLayout(f.ip, ty);
    if (f.m.repr(ty) == .memory) return f.def("load i16, ptr {s}, align {d}", .{ try f.offset(try f.memory(ref), layout.err_offset), f.m.alignOf(ty) });
    const v = try f.operand(ref);
    if (f.m.repr(f.ip.keyPayload(.error_union_type, ty).payload_type) == .none) return v;
    return f.extract(try f.text(ty), v, 1);
}

fn aggregate(f: *FuncGen, inst: Inst.Index, ty: Index, x: anytype) Error!void {
    const ip = f.ip;
    const elems = f.ir.refSlice(x.end, x.data.len);
    if (f.m.repr(ty) == .none) return;
    if (Type.class(ip, ty) == .vector) {
        const t = try f.text(ty);
        const child = try f.text(Type.childType(ip, ty));
        var whole: []const u8 = "poison";
        const splat = elems.len > 1 and for (elems[1..]) |e| {
            if (e != elems[0]) break false;
        } else true;
        for (if (splat) elems[0..1] else elems, 0..) |e, i| whole = try f.def("insertelement {s} {s}, {s} {s}, i64 {d}", .{ t, whole, child, try f.operand(e), i });
        if (splat) whole = try f.def("shufflevector {s} {s}, {s} poison, <{d} x i32> zeroinitializer", .{ t, whole, t, elems.len });
        return f.set(inst, .{ .value = whole });
    }
    if (Type.isPacked(ip, ty)) {
        // The fields' bits, each at its offset.
        const t = try f.text(ty);
        var whole: []const u8 = "0";
        for (elems, 0..) |e, i| {
            const field = f.typeOf(e);
            if (f.m.repr(field) == .none) continue;
            const field_text = try f.text(field);
            const bits = f.m.intBits(field) orelse Type.packedBits(ip, field) orelse 64;
            const v = try f.operand(e);
            const int = if (f.m.intBits(field) != null) v else if (field_text[0] == 'p') try f.def("ptrtoint ptr {s} to i64", .{v}) else try f.def("bitcast {s} {s} to i{d}", .{ field_text, v, bits });
            const wide = if (bits == f.m.intBits(ty).?) int else try f.def("zext i{d} {s} to {s}", .{ bits, int, t });
            const shifted = try f.def("shl {s} {s}, {d}", .{ t, wide, Type.packedFieldBitOffset(ip, ty, i) });
            whole = try f.def("or {s} {s}, {s}", .{ t, whole, shifted });
        }
        return f.set(inst, .{ .value = whole });
    }
    const s = try f.slotOf(inst, ty);
    const is_array = Type.class(ip, ty) == .array;
    const whole_align = f.m.alignOf(ty);
    for (elems, 0..) |e, i| {
        const field = f.typeOf(e);
        if (f.m.repr(field) == .none or (!is_array and Type.comptimeFieldValue(ip, ty, i) != .none)) continue;
        if (!f.m.options.safe) if (e.toInterned()) |c| if (ip.keyTag(c) == .undef) continue;
        const at = Type.fieldOffset(ip, ty, i);
        try f.store(field, if (f.m.repr(field) == .memory) .{ .memory = try f.memory(e) } else try f.get(e), try f.offset(s, at), part(.{ .alignment = whole_align }, at));
    }
    if (is_array) {
        const array = ip.keyPayload(.array_type, ty);
        if (array.sentinel != .none and elems.len == array.len) {
            const at = array.len * Type.abiSize(ip, array.child);
            try f.store(array.child, try f.get(.fromInterned(array.sentinel)), try f.offset(s, at), part(.{ .alignment = whole_align }, at));
        }
    }
    try f.set(inst, .{ .memory = s });
}

/// The number of elements `ref`, a slice or a pointer to an array, points
/// to. `@memcpy` leaves the sentinel alone.
fn lengthOf(f: *FuncGen, ref: Ref, _: bool) Error![]const u8 {
    const ty = f.typeOf(ref);
    const p = Type.ptrInfo(f.ip, ty);
    if (p.flags.size == .slice) return f.extract("{ ptr, i64 }", try f.operand(ref), 1);
    const len = switch (f.ip.indexToKey(p.child)) {
        .vector_type => |v| v.len,
        else => |k| k.array_type.len,
    };
    return f.arena.print("{d}", .{len});
}

fn fill(f: *FuncGen, dst: Ref, ref: Ref) Error!void {
    const ip = f.ip;
    const d = try f.elements(dst);
    const size = Type.abiSize(ip, d.child);
    if (size == 0) return;
    const len = try f.lengthOf(dst, false);
    const undefined_value = if (ref.toInterned()) |c| ip.keyTag(c) == .undef else false;
    if (undefined_value and !f.m.options.safe) return;
    const byte: ?[]const u8 = if (undefined_value) "u0xAA" else if (size == 1) byte: {
        const elem_ty = f.typeOf(ref);
        if (f.m.repr(elem_ty) != .value) break :byte try f.def("load i8, ptr {s}, align 1", .{try f.memory(ref)});
        const bits = f.m.intBits(elem_ty) orelse break :byte try f.def("load i8, ptr {s}, align 1", .{try f.spill(elem_ty, try f.get(ref))});
        const v = try f.operand(ref);
        break :byte if (bits == 8) v else try f.def("{s} i{d} {s} to i8", .{ if (f.m.isSigned(elem_ty)) "sext" else "zext", bits, v });
    } else null;
    if (byte) |b| {
        const bytes = if (size == 1) len else try f.def("mul i64 {s}, {d}", .{ len, size });
        return f.put("call void @llvm.memset.p0.i64(ptr align {d} {s}, i8 {s}, i64 {s}, i1 {})", .{ d.access.alignment, d.base, b, bytes, d.access.is_volatile });
    }
    const elem_ty = f.typeOf(ref);
    const v: Value = if (f.m.repr(elem_ty) == .memory) .{ .memory = try f.memory(ref) } else try f.get(ref);
    const from = f.current;
    const head = try f.newName("l");
    const again = try f.newName("l");
    const done = try f.newName("l");
    const next = try f.newName("t");
    try f.terminate("br label {s}", .{head});
    try f.start(head);
    const i = try f.def("phi i64 [ 0, %{s} ], [ {s}, {s} ]", .{ from, next, again });
    try f.terminate("br i1 {s}, label {s}, label {s}", .{ try f.def("icmp ult i64 {s}, {s}", .{ i, len }), again, done });
    try f.start(again);
    try f.store(elem_ty, v, try f.def("getelementptr inbounds [{d} x i8], ptr {s}, i64 {s}", .{ size, d.base, i }), d.access);
    try f.put("{s} = add nuw i64 {s}, 1", .{ next, i });
    try f.terminate("br label {s}", .{head});
    try f.start(done);
}

// -- Inline assembly -------------------------------------------------------------------

/// The constraints and template follow Zig 0.17.1's
/// src/codegen/llvm/FuncGen.zig `airAssembly` (MIT, see LICENSE-ZIG).
fn assembly(f: *FuncGen, inst: Inst.Index, ty: Index, x: anytype) Error!void {
    const ip = f.ip;
    const Output = struct { ref: Ref, indirect: bool, ty: Index, reads: bool };
    var outputs: std.ArrayList(Output) = .empty;
    var names: std.StringHashMapUnmanaged(usize) = .empty;
    var constraints: Writer.Allocating = .init(f.arena);
    var args: Writer.Allocating = .init(f.arena);
    const cw = &constraints.writer;
    const aw = &args.writer;
    var first = true;
    var at = x.end;
    const total = x.data.outputs_len + x.data.inputs_len;
    for (0..total) |i| {
        const o = f.ir.extraData(Ir.Asm.Operand, at);
        at = o.end;
        const constraint = ip.stringSlice(o.data.constraint);
        const operand_name = ip.stringSlice(o.data.name);
        if (!std.mem.eql(u8, operand_name, "_") and operand_name.len != 0) try names.put(f.arena, operand_name, i);
        if (i != 0) try cw.writeByte(',');
        const in_memory = std.mem.findScalar(u8, constraint, 'm') != null and constraint[constraint.len - 1] != '}';
        if (i < x.data.outputs_len) {
            const is_result = o.data.operand == .none;
            const out_ty = if (is_result) ty else Type.childType(ip, f.typeOf(o.data.operand));
            const indirect = !is_result and in_memory;
            try outputs.append(f.arena, .{ .ref = o.data.operand, .indirect = indirect, .ty = out_ty, .reads = constraint[0] == '+' });
            try cw.writeAll(if (indirect) "=*" else "=");
            for (constraint[1..]) |c| switch (c) {
                ',' => try cw.writeByte('|'),
                '*' => {},
                else => try cw.writeByte(c),
            };
            if (indirect) {
                try separate(aw, &first);
                try aw.print("ptr elementtype([{d} x i8]) {s}", .{ Type.abiSize(ip, out_ty), try f.operand(o.data.operand) });
            }
            continue;
        }
        const in_ty = f.typeOf(o.data.operand);
        const how = f.m.repr(in_ty);
        const only_memory = std.mem.eql(u8, constraint, "m");
        if (only_memory) try cw.writeByte('*');
        for (constraint) |c| try cw.writeByte(if (c == ',') '|' else c);
        try separate(aw, &first);
        if (only_memory) {
            const p = if (how == .memory) try f.memory(o.data.operand) else try f.spill(in_ty, try f.get(o.data.operand));
            try aw.print("ptr elementtype([{d} x i8]) {s}", .{ Type.abiSize(ip, in_ty), p });
        } else if (constraint[0] == '*') {
            try aw.print("ptr elementtype([{d} x i8]) {s}", .{ Type.abiSize(ip, Type.childType(ip, in_ty)), try f.operand(o.data.operand) });
        } else if (how == .memory) {
            const size = Type.abiSize(ip, in_ty);
            try aw.print("i{d} {s}", .{ size * 8, try f.def("load i{d}, ptr {s}, align {d}", .{ size * 8, try f.memory(o.data.operand), f.m.alignOf(in_ty) }) });
        } else if (how == .none) {
            return f.unsupported("an assembly input without bits", .{});
        } else if (in_ty == .bool_type) {
            try aw.print("i8 {s}", .{try f.def("zext i1 {s} to i8", .{try f.operand(o.data.operand)})});
        } else try aw.print("{s} {s}", .{ try f.text(in_ty), try f.operand(o.data.operand) });
    }
    for (outputs.items, 0..) |o, i| if (o.reads) {
        try cw.print(",{s}{d}", .{ if (o.indirect) "*" else "", i });
        try separate(aw, &first);
        const p = try f.operand(o.ref);
        if (o.indirect) {
            try aw.print("ptr elementtype([{d} x i8]) {s}", .{ Type.abiSize(ip, o.ty), p });
        } else {
            const t, const v = try f.asmLoad(o.ty, p, try f.access(f.typeOf(o.ref)));
            try aw.print("{s} {s}", .{ t, v });
        }
    };
    const general = [_][]const u8{ "rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi", "r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15" };
    for (general, 0..) |r, i| if (x.data.gpr_clobbers >> @intCast(i) & 1 != 0) try cw.print("{s}~{{{s}}}", .{ if (cw.end == 0) "" else ",", r });
    for (0..16) |i| if (x.data.vec_clobbers >> @intCast(i) & 1 != 0) try cw.print("{s}~{{xmm{d}}}", .{ if (cw.end == 0) "" else ",", i });
    // The IR does not say whether memory is clobbered, so it is.
    try cw.print("{s}~{{memory}},~{{dirflag}},~{{fpsr}},~{{flags}}", .{if (cw.end == 0) "" else ","});

    var results: Writer.Allocating = .init(f.arena);
    var count: usize = 0;
    var only: []const u8 = "void";
    for (outputs.items) |o| if (!o.indirect) {
        const t = try f.asmType(o.ty);
        try results.writer.print("{s}{s}", .{ if (count == 0) "" else ", ", t });
        only = t;
        count += 1;
    };
    const result_type = if (count > 1) try f.arena.print("{{ {s} }}", .{results.written()}) else only;
    var template: Writer.Allocating = .init(f.arena);
    try f.asmTemplate(&template.writer, ip.stringSlice(x.data.source), &names);
    const effect = if (x.data.is_volatile != 0) "sideeffect " else "";
    if (count == 0) return f.put("call void asm {s}\"{s}\", \"{s}\"({s})", .{ effect, template.written(), constraints.written(), args.written() });
    const v = try f.def("call {s} asm {s}\"{s}\", \"{s}\"({s})", .{ result_type, effect, template.written(), constraints.written(), args.written() });
    var k: usize = 0;
    for (outputs.items) |o| if (!o.indirect) {
        const piece = if (count == 1) v else try f.extract(result_type, v, k);
        k += 1;
        const t = try f.asmType(o.ty);
        if (o.ref == .none) {
            if (f.m.repr(o.ty) == .value and std.mem.eql(u8, t, try f.text(o.ty))) {
                try f.set(inst, .{ .value = piece });
                continue;
            }
            const s = try f.slotFor(o.ty);
            try f.put("store {s} {s}, ptr {s}, align {d}", .{ t, piece, s, f.m.alignOf(o.ty) });
            try f.setLoaded(inst, o.ty, s, .{ .alignment = f.m.alignOf(o.ty) });
        } else {
            const a = try f.access(f.typeOf(o.ref));
            try f.put("store {s}{s} {s}, ptr {s}, align {d}", .{ volatileText(a), t, piece, try f.operand(o.ref), a.alignment });
        }
    };
}

/// The type of a register that holds a `ty` in assembly.
fn asmType(f: *FuncGen, ty: Index) Error![]const u8 {
    if (f.m.repr(ty) == .none) return f.unsupported("an assembly output without bits", .{});
    if (f.m.repr(ty) == .value and f.m.intBits(ty) == null) return f.text(ty);
    return f.arena.print("i{d}", .{Type.abiSize(f.ip, ty) * 8});
}

fn asmLoad(f: *FuncGen, ty: Index, ptr: []const u8, a: Access) Error![2][]const u8 {
    const t = try f.asmType(ty);
    return .{ t, try f.def("load {s}{s}, ptr {s}, align {d}", .{ volatileText(a), t, ptr, a.alignment }) };
}

fn asmTemplate(f: *FuncGen, w: *Writer, source: []const u8, names: *const std.StringHashMapUnmanaged(usize)) Error!void {
    var i: usize = 0;
    while (i < source.len) : (i += 1) {
        if (source[i] == '$') {
            try w.writeAll("$$");
            continue;
        }
        if (source[i] != '%' or i + 1 == source.len) {
            try Module.escape(w, source[i..][0..1]);
            continue;
        }
        i += 1;
        switch (source[i]) {
            '%' => try w.writeByte('%'),
            '=' => try w.writeAll("${:uid}"),
            '[' => {
                const end = std.mem.findScalarPos(u8, source, i, ']') orelse return f.unsupported("an unclosed operand in assembly", .{});
                const inner = source[i + 1 .. end];
                const colon = std.mem.findScalar(u8, inner, ':') orelse inner.len;
                const index = names.get(inner[0..colon]) orelse return f.unsupported("assembly operand '{s}'", .{inner[0..colon]});
                try w.print("${{{d}{s}}}", .{ index, inner[colon..] });
                i = end;
            },
            else => |c| {
                try w.writeByte('%');
                try Module.escape(w, &.{c});
            },
        }
    }
}
