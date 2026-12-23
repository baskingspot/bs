//! One declaration's comptime calls share an analysis budget. Each invocation
//! owns a temporary graph and virtual memory. Only values, ordered namespace
//! visits and queried declarations escape into the caller.

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

const compile_log = @import("compile_log");
const comptime_budget = @import("comptime_budget");
const Diagnostic = @import("diagnostic").Diagnostic;
const NamespaceErrors = @import("diagnostic").NamespaceErrors;
const Ast = @import("frontend").Ast;
const Node = Ast.Node.Index;
const Inst = @import("frontend").Zir.Inst;
const ir = @import("ir");
const memory = @import("memory");
const Int = @import("types").Int;
const Literal = Int.Literal;
const Layout = @import("types").Layout;
const Number = @import("wide_literal").Number;

const constant_data = @import("constant_data.zig");
const Enum = @import("Enum.zig");
const Files = @import("Files.zig");
const pointer = @import("pointer.zig");
const Program = @import("Program.zig");
const Sema = @import("Sema.zig");

const Comptime = @This();
pub const max_values = 65536;

pub const Snapshot = union(enum) {
    integer: Layout,
    array: struct { elem: Program.Element, len: u32 },
    record: *const Program.Record,
};

// Folded literals can exceed a machine word. Only the wrapper's status
// travels through the interpreter in that case.
pub const OptionalInt = struct { ty: Int, bits: ?u64 };
// Interpreter words index this declaration's scratch table. Resolve them
// before returning to Sema, never through a program signature or atom.
pub const TypeIdentity = union(enum) {
    builtin: Inst.Ref,
    small: Int,
    nominal: struct { file: *const Files.File, index: Inst.Index },
    reified: *const Program.StructFields.Reified,
};
pub const Aggregate = struct {
    pub const Output = struct { shape: Aggregate, refs: []const ?ir.Ref };

    labels: ?[]const []const u8,
    fields: []const Program.TupleField,
    declared: ?[]const Program.TupleField,
    site: ?Program.StructFields.Declaration = null,
};
pub const Result = union(enum) {
    word: Program.Result,
    words: struct { ty: Int, bytes: []const u8 },
    packed_decl: struct { file: *const Files.File, ref: Inst.Ref },
    enumeration: struct { ty: *const Enum, optional: bool },
    literal: Number,
    float_literal: f128,
    extended_float: Program.ExtendedFloat,
    function: *const Program.Argument.Callback,
    null_value,
    undefined_value,
    optional_literal: ?Number,
    optional_int: OptionalInt,
    optional_type: ?TypeIdentity,
    optional_metadata: ?Metadata,
    optional_bytes: ?[]const u8,
    present_null_slice: Program.Result.Slice,
    string: Program.Argument.String,
    type_value: Program.TypeValue,
    reflected_pointer: pointer.Reflection,
    metadata: Metadata,
    field_names: Program.StructFields,
    labels: []const []const u8,
    field_types: []const Program.TupleField,
    aggregate: Aggregate,
    array: struct { elem: Program.Element, len: u32, sentinel: ?u64 = null, bytes: []const ?u8 },
    records: Program.Array,
    enum_slice: struct { ty: *const Enum, len: usize, bytes: []const u8 },
    table_slice: struct { elem: Program.Element, len: usize, table: constant_data.Table, start: u32 },
    extern_union: struct { owner: Inst.Index, bytes: []const u8 },
    vector: Vector,
    record: *RecordOutput,
};
pub const Metadata = struct { site: Program.StructFields.Declaration, fields: []const MetadataField };
pub const LiteralAttrs = struct {
    alignment: ?std.mem.Alignment = null,
    default: ?*const constant_data.Table = null,

    pub fn clone(attrs: LiteralAttrs, a: Allocator) !LiteralAttrs {
        const src = attrs.default orelse return attrs;
        const dst = try a.create(constant_data.Table);
        dst.* = .{
            .bytes = try a.dupe(u8, src.bytes),
            .alignment = src.alignment,
            .slots = try a.dupe(constant_data.Table.Slot, src.slots),
            .symbol = if (src.symbol) |name| try a.dupe(u8, name) else null,
        };
        return .{ .alignment = attrs.alignment, .default = dst };
    }
};
pub const MetadataField = union(enum) {
    type_value: Program.TypeValue,
    union_type: struct { site: Program.StructFields.Declaration, optional: bool },
    optional_record: Program.StructFields.Declaration,
    nominal: Program.StructFields.Declaration,
    optional_type: ?*const MetadataField,
    optional_bytes: ?[]const u8,
    enum_literal: []const u8,
    enum_type: Program.StructFields.Declaration,
    enumeration: struct { site: Program.StructFields.Declaration, bits: u64 },
    literal: Number,
    scalar: struct { ty: Program.Scalar, bits: u64 },
    record: Metadata,
    pointer_type: struct { reflection: pointer.Reflection, optional: bool },
    attrs: struct { owner: Program.StructFields.Declaration, index: usize },
    literal_attrs: LiteralAttrs,
    string: struct { bytes: []const u8, sentinel: ?u64 },
};
pub const Vector = union(enum) {
    words: struct { lane: Int, values: []const Literal },
    numbers: Program.Argument.VectorArg,

    pub fn clone(v: Vector, arena: Allocator) !Vector {
        switch (v) {
            .words => |w| return .{ .words = .{ .lane = w.lane, .values = try arena.dupe(Literal, w.values) } },
            .numbers => |n| {
                const lanes = try arena.alloc(Number, n.lanes.len);
                for (lanes, n.lanes) |*dest, src| dest.* = try src.clone(arena);
                return .{ .numbers = .{ .ty = n.ty, .lanes = lanes } };
            },
        }
    }
};
pub const Value = struct { result: Result, bits: u64, global: ?*const Sema.Binding, returned: bool, payload_enum: ?*const Enum = null, source: ?Source = null };

/// The storage a slice result points into, when the evaluation did not
/// create that storage itself.
pub const Source = struct {
    base: union(enum) { frame: struct { sema: *const Sema, ref: ir.Ref }, named: *const Sema.Binding },
    offset: u32,
};

// Borrowed only while lowering the suspended machine's callee. A parameter
// can name an immutable string without making its virtual address a constant.
pub const Inputs = struct {
    const Slots = std.bit_set.Static(ir.max_arguments);
    words: []const u64,
    strings: *const std.AutoHashMapUnmanaged(u64, []const u8),
    observed: *Slots,
    keep_integers: bool = false,
    slice_lengths: ?*Slots = null,
    scalars: ?*Slots = null,

    pub fn word(inputs: Inputs, slot: usize) u64 {
        inputs.observed.set(slot);
        return inputs.words[slot];
    }

    pub fn string(inputs: Inputs, ptr: u8, len: u8) ?Program.Argument.String {
        const bytes = inputs.strings.get(inputs.word(ptr)) orelse return null;
        const size = inputs.word(len);
        if (size >= bytes.len) return null;
        return .{ .base = bytes[0 .. bytes.len - 1], .start = 0, .len = size };
    }
};

snapshots: std.ArrayList(Snapshot),
log: compile_log.Unit = .{},
gpa: Allocator,
spares: []std.heap.ArenaAllocator,
scratch: Allocator,
symbols: Allocator,
queries: std.ArrayList(Files.Decl),
// Publish selected definitions only after the entire file check succeeds.
templates: std.ArrayList([]const u8),
function_exports: ?std.ArrayList(struct { name: []const u8, target: []const u8, weak: bool }) = null,
// True once every block has succeeded without reaching a running check again.
checked_namespaces: std.array_hash_map.String(bool),
// When each check was last not repeated. A probe does not roll this back.
skipped_checks: std.array_hash_map.String(usize) = .empty,
skip_clock: usize = 0,
namespace_errors: ?*NamespaceErrors = null,
// Comptime wrappers and the enclosing lowering compare enum types by pointer.
reified_enums: Enum.Reification.Map,
// Nested type initializers share their declaring scope across child Semas.
member_initializers: std.array_hash_map.Auto(struct { *const Files.File, Inst.Ref }, Files.Decl) = .empty,
fixed_structs: std.ArrayList(*const Program.StructFields) = .empty,
type_ids: std.array_hash_map.Auto(TypeIdentity, void) = .empty,
metadata_rows: std.ArrayList(Metadata) = .empty,
// Local hits already have their rows. Discovery hits must restore them.
receiver_tables: Sema.ReceiverTables = .empty,
receiver_contextual: bool = false,
// The current evaluation reached a check that its caller is still running, or
// took a budget that depends on the active receivers.
caller_bound: bool = false,
probing: bool = false,
active_layouts: std.ArrayList([]const u8),
overflow_sites: std.ArrayList(Sema.OverflowSite),
// Nested error-set queries share the root declaration's scratch cache.
frame_errors: std.StringHashMapUnmanaged(Files.FrameErrors),
frame_parent: ?*Comptime = null,
frame_root: ?*const Sema,
// Identities returned by the root's calls to itself, by IR reference.
frame_own: std.AutoHashMapUnmanaged(u32, void) = .empty,
// Too deeply nested to query now. The outermost query runs it next.
frame_deferred: ?Files.Decl = null,
retry: ?*Sema.Initializers = null,
memo: std.array_hash_map.String(Memo) = .empty,
next_scope: usize = 1,
depth: usize,
active_receivers: [8]?*const Inst.Data = @splat(null),
budget: comptime_budget.Budget = .{},
reads_error_codes: bool,
// The for loops being lowered as interpreter loops, outermost first.
loops: std.ArrayList(LoopKey) = .empty,
// Loops whose live calls need a comptime argument on each iteration.
unrolled: std.array_hash_map.Auto(LoopKey, void) = .empty,
unroll_request: ?struct { depth: usize, key: LoopKey } = null,
// The evaluation depth of a trial pass.
trial: ?usize = null,

pub const LoopKey = struct { file: *const Files.File, block: Inst.Index };

/// A comptime argument depends on state that the interpreter would compute.
/// Name the innermost loop: expanding it gives every iteration known values.
pub fn requestUnroll(ctx: *Comptime) void {
    if (ctx.loops.items.len != 0) ctx.unroll_request = .{ .depth = ctx.loops.items.len, .key = ctx.loops.getLast() };
}

pub const default_quota = comptime_budget.default_quota;

pub fn init(gpa: Allocator, scratch: Allocator, symbols: Allocator) Comptime {
    return .{
        .snapshots = .empty,
        .gpa = gpa,
        .spares = &.{},
        .scratch = scratch,
        .symbols = symbols,
        .queries = .empty,
        .templates = .empty,
        .checked_namespaces = .empty,
        .reified_enums = .empty,
        .active_layouts = .empty,
        .overflow_sites = .empty,
        .frame_errors = .empty,
        .frame_root = null,
        .depth = 0,
        .reads_error_codes = false,
    };
}

// One atom for the whole result. An allocation reached through two fields
// gets one offset, even if one of the fields is in a nested record.
const FrozenStorage = struct {
    // Bound the serialized bytes separately from the number of values.
    // A slice occupies two words before its backing bytes are appended.
    const max_bytes = max_values * 2 * @sizeOf(u64);

    contains_types: bool = false,
    metadata: std.ArrayList(MetadataIds) = .empty,
    offsets: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    backings: std.array_hash_map.Auto(Backing.Key, Backing) = .empty,
    views: std.ArrayList(View) = .empty,
    byte_views: std.ArrayList(ByteView) = .empty,
    // Literals with a partial view, by their offset in this table.
    split_strings: std.AutoHashMapUnmanaged(u32, void) = .empty,
    bytes: std.ArrayList(u8) = .empty,
    slots: std.ArrayList(constant_data.Table.Slot) = .empty,
    alignment: u32 = 1,

    // All views of one allocation share one copy, so that they overlap as
    // they did in the evaluation. Collect them before copying anything.
    const Backing = struct {
        // Two fields can resolve one row type separately, so `index` tells
        // apart only rows whose types really differ.
        const Key = struct { allocation: u64, kind: enum { plain, string, record }, index: u32 = 0 };

        elem: Program.Element,
        first: u64,
        last: u64,
        alignment: u32,
        // Offset of the copy of `first`, once it exists.
        target: ?u32 = null,
    };

    // Record fields keep their bytes apart from this storage.
    const ByteView = struct { ptr: u64, word: usize };

    const View = struct {
        ptr: u64,
        key: Backing.Key,
        dest: union(enum) { slot: u32, word: usize, result },
    };

    fn addView(f: *FrozenStorage, g: *Graph, parent: *Sema, ptr: u64, len: u64, elem: Program.Element, dest: @FieldType(View, "dest")) !void {
        const layout = elem.layout();
        const size = std.math.mul(u64, len, layout.size) catch return error.NoSpaceLeft;
        const end = std.math.add(u64, ptr, size) catch return error.OutOfBounds;
        if (size > max_bytes) return error.NoSpaceLeft;
        var key: Backing.Key = .{ .allocation = ptr >> 32, .kind = switch (elem) {
            .record => .record,
            .slice => .string,
            else => .plain,
        } };
        const slot = while (true) : (key.index += 1) {
            const slot = try f.backings.getOrPut(g.arena, key);
            if (!slot.found_existing or key.kind == .plain or slot.value_ptr.elem.same(elem)) break slot;
        };
        const backing = slot.value_ptr;
        if (!slot.found_existing) {
            backing.* = .{ .elem = elem, .first = ptr, .last = end, .alignment = layout.alignment };
            if (g.wholeArray(parent, ptr, elem)) |whole| backing.first, backing.last = whole;
        } else if (backing.target == null) {
            backing.first = @min(backing.first, ptr);
            backing.last = @max(backing.last, end);
            backing.alignment = @max(backing.alignment, layout.alignment);
        } else if (ptr < backing.first or end > backing.last or layout.alignment > backing.alignment) return error.UnsupportedBody;
        try f.views.append(g.arena, .{ .ptr = ptr, .key = key, .dest = dest });
    }

    // Copying a row can find views of more allocations. Return the address of
    // the result itself, when the result is a view.
    fn copyBackings(f: *FrozenStorage, g: *Graph, parent: *Sema, words: []RecordOutput.Word, remaining: *usize) !u32 {
        var i: usize = 0;
        while (i < f.backings.count()) : (i += 1) {
            const key = f.backings.keys()[i];
            const backing = f.backings.values()[i];
            const size = backing.last - backing.first;
            const target = if (g.sealedArray(parent, backing.first)) |sealed|
                try f.add(g, parent, sealed.base, .{ .many = .{ .elem = sealed.elem, .passing = .many } }, remaining) + @as(u32, @intCast(backing.first - sealed.base))
            else switch (key.kind) {
                .record => try RecordOutput.readRows(f, parent, g, backing.first, backing.elem.record, @divExact(size, backing.elem.record.layout.size), remaining),
                .string => try f.stringSlice(g, backing.first, @divExact(size, 16)),
                .plain => try f.plainBytes(g, backing.first, size, backing.alignment),
            };
            f.backings.values()[i].target = target;
        }
        var result: u32 = 0;
        for (f.views.items) |v| {
            const backing = f.backings.get(v.key).?;
            const target = backing.target.? + @as(u32, @intCast(v.ptr - backing.first));
            switch (v.dest) {
                .slot => |offset| try f.slots.append(g.arena, .{ .offset = offset, .target = .{ .interior = target } }),
                .word => |index| words[index].interior = target,
                .result => result = target,
            }
        }
        f.keepSplitStrings(words);
        return result;
    }

    // A zero-bit element has no allocation to promote or relocate.
    fn zeroAddress(ty: Program.Record.FieldType, ptr: u64) bool {
        if (ty != .many or ty.many.passing != .many) return false;
        const elem = ty.many.elem;
        if (elem != .scalar and elem != .enumeration) return false;
        const layout = elem.layout();
        return layout.size == 0 and ptr == Sema.zeroSizeAddress(layout.alignment);
    }

    fn string(f: *FrozenStorage, g: *const Graph, src: u64, offset: u32, sentinel: bool) !void {
        const ptr = try g.mem.load(src, 8);
        const len = try g.mem.load(src + 8, 8);
        if (!sentinel and len == 0 and ptr == Sema.zeroSizeAddress(1)) {
            std.mem.writeInt(u64, f.bytes.items[offset..][0..8], ptr, .little);
            return;
        }
        const target, const complete = try f.stringTarget(g, ptr, len, sentinel);
        try f.slots.append(g.arena, .{ .offset = offset, .target = .{ .interior = target }, .string_descriptor = complete });
        std.mem.writeInt(u64, f.bytes.items[offset + 8 ..][0..8], len, .little);
    }

    fn stringTarget(f: *FrozenStorage, g: *const Graph, ptr: u64, len: u64, sentinel: bool) !struct { u32, bool } {
        // A const view can refer to mutable storage. Only immutable string
        // inputs belong to this result, never stack slots or array globals.
        const input, const start = try g.stringInput(ptr);
        const view = input[start..];
        if (len > view.len or (sentinel and (len == view.len or view[len] != 0))) return error.OutOfBounds;
        const target = try f.offsets.getOrPut(g.arena, ptr - start);
        if (!target.found_existing) {
            if (input.len > max_bytes - f.bytes.items.len) return error.NoSpaceLeft;
            target.value_ptr.* = @intCast(f.bytes.items.len);
            try f.bytes.appendSlice(g.arena, input);
        }
        // Only a complete literal can be pooled by its visible bytes.
        const complete = start == 0 and len + 1 == input.len and input[len] == 0;
        if (!complete) try f.split_strings.put(g.arena, target.value_ptr.*, {});
        return .{ target.value_ptr.* + @as(u32, @intCast(start)), complete };
    }

    // Pooling can move a literal to another table. Its partial views stay
    // here, so the complete views of the same literal must stay too.
    fn keepSplitStrings(f: *FrozenStorage, words: []RecordOutput.Word) void {
        for (f.slots.items) |*slot| {
            if (slot.string_descriptor and f.split_strings.contains(slot.target.interior)) slot.string_descriptor = false;
        }
        for (words) |*word| {
            if (word.string_descriptor and f.split_strings.contains(word.interior.?)) word.string_descriptor = false;
        }
    }

    fn sealedBytes(f: *FrozenStorage, g: *Graph, parent: *Sema, ptr: u64, len: u64, remaining: *usize) anyerror!?u32 {
        const index = g.seals.types.get(ptr) orelse return null;
        const source = parent.evaluation.snapshots.items[index];
        if (source != .array or !source.array.elem.same(.byte) or source.array.len < len) return error.UnsupportedBody;
        const target = try f.add(g, parent, ptr, .{ .many = .{ .elem = .byte, .passing = .many } }, remaining);
        return target;
    }

    // Several fields can point into the same constructor result. Keep that
    // allocation together and rebase its interior links only once.
    fn forward(f: *FrozenStorage, g: *Graph, address: u64, table: constant_data.Table) !u32 {
        if (f.offsets.get(address)) |offset| return offset;
        if (!table.capturable()) return error.UnsupportedBody;
        const base = std.mem.alignForward(u32, @intCast(f.bytes.items.len), table.alignment);
        if (table.bytes.len > max_bytes -| base) return error.NoSpaceLeft;
        f.alignment = @max(f.alignment, table.alignment);
        try f.bytes.appendNTimes(g.arena, 0, base - f.bytes.items.len);
        try f.bytes.appendSlice(g.arena, table.bytes);
        for (table.slots) |slot| {
            var copy = slot;
            copy.offset += base;
            if (copy.target == .interior) copy.target.interior += base;
            try f.slots.append(g.arena, copy);
        }
        try f.offsets.put(g.arena, address, base);
        return base;
    }

    // Plain elements need no relocation, but only immutable storage can
    // escape. A canonical empty slice has no storage.
    fn plainView(f: *FrozenStorage, g: *Graph, parent: *Sema, ptr: u64, len: u64, elem: Program.Element, dest: @FieldType(View, "dest")) !bool {
        if (elem != .enumeration and (elem != .scalar or elem.scalar == .optional or elem.scalar == .optional_context)) return error.UnsupportedBody;
        if (elem.layout().size == 0 or (len == 0 and !g.mem.immutableBacking(ptr))) return false;
        if (!g.mem.immutableBacking(ptr)) return error.UnsupportedBody;
        const size = std.math.mul(u64, len, elem.layout().size) catch return error.NoSpaceLeft;
        if (try g.mem.anyUndefined(ptr, size)) return error.Uninitialized;
        try f.addView(g, parent, ptr, len, elem, dest);
        return true;
    }

    fn plainSlice(f: *FrozenStorage, g: *Graph, parent: *Sema, ptr: u64, len: u64, elem: Program.Element, offset: u32) !void {
        constant_data.writeBits(f.bytes.items[offset + 8 ..][0..8], len);
        if (!try f.plainView(g, parent, ptr, len, elem, .{ .slot = offset }))
            constant_data.writeBits(f.bytes.items[offset..][0..8], Sema.zeroSizeAddress(elem.layout().alignment));
    }

    // An element that points into a constant keeps that constant's address.
    fn sourceSlice(f: *FrozenStorage, g: *Graph, parent: *Sema, ptr: u64, len: u64, offset: u32) !bool {
        const source = try g.sliceSource(parent, ptr, len == 0) orelse return false;
        constant_data.writeBits(f.bytes.items[offset + 8 ..][0..8], len);
        try f.slots.append(g.arena, switch (source.base) {
            .frame => |frame| frame: {
                const base = parent.values.items[frame.ref].kind;
                if (base != .data) return error.UnsupportedBody;
                const order = parent.bindings.items[base.data].dependency.order;
                break :frame .{ .offset = offset, .target = .{ .sibling = .{ .order = order, .offset = source.offset, .named = true } } };
            },
            .named => |binding| .{ .offset = offset, .target = .{ .named = .{ .table = &binding.dependency.kind.literal_aggregate, .offset = source.offset } } },
        });
        return true;
    }

    fn plainBytes(f: *FrozenStorage, g: *Graph, ptr: u64, size: u64, alignment: u32) !u32 {
        // The first view can start past the strictest alignment of the others.
        const base = std.mem.alignForward(u32, @intCast(f.bytes.items.len), alignment) + @as(u32, @intCast(ptr % alignment));
        if (size > max_bytes -| base) return error.NoSpaceLeft;
        f.alignment = @max(f.alignment, alignment);
        const copy = try g.arena.alloc(?u8, size);
        if (size != 0) try g.mem.snapshot(ptr, copy);
        try f.bytes.appendNTimes(g.arena, 0, base - f.bytes.items.len);
        for (copy) |byte| try f.bytes.append(g.arena, byte orelse 0xaa);
        return base;
    }

    fn descriptors(f: *FrozenStorage, g: *Graph, len: usize) !u32 {
        const base = std.mem.alignForward(u32, @intCast(f.bytes.items.len), 8);
        if (len > (max_bytes -| base) / 16) return error.NoSpaceLeft;
        f.alignment = @max(f.alignment, 8);
        try f.bytes.appendNTimes(g.arena, 0, base + len * 16 - f.bytes.items.len);
        return base;
    }

    fn stringSlice(f: *FrozenStorage, g: *Graph, ptr: u64, len: usize) !u32 {
        const base = try f.descriptors(g, len);
        for (0..len) |index| {
            const offset: u32 = @intCast(index * 16);
            const src = try std.math.add(u64, ptr, offset);
            const address = try g.mem.load(src, 8);
            if (g.interiors.get(address)) |bytes| {
                const size = try g.mem.load(src + 8, 8);
                if (size > bytes.len) return error.OutOfBounds;
                try g.putString(address, bytes[0..size]);
            }
            try f.string(g, src, base + offset, false);
        }
        return base;
    }

    fn add(f: *FrozenStorage, g: *Graph, parent: *Sema, ptr: u64, ty: Program.Record.FieldType, remaining: *usize) !u32 {
        const index = g.seals.types.get(ptr) orelse return error.UnsupportedBody;
        const obj = parent.evaluation.snapshots.items[index];
        var metadata: ?u32 = null;
        const layout = switch (obj) {
            .integer => return error.UnsupportedBody,
            .array => |a| blk: {
                if (ty != .many or ty.many.passing != .many or !ty.many.elem.same(a.elem)) return error.UnsupportedBody;
                if (a.elem == .record) {
                    // Rows may contain string pointers and uninitialized padding.
                    if (f.offsets.get(ptr)) |base| return base;
                    const base = try RecordOutput.readRows(f, parent, g, ptr, a.elem.record, a.len, remaining);
                    try f.offsets.put(g.arena, ptr, base);
                    return base;
                }
                if (a.elem == .type_value or a.elem == .comptime_record) {
                    f.contains_types = true;
                    if (a.elem == .comptime_record) metadata = a.len;
                } else if (a.elem != .scalar and a.elem != .enumeration and a.elem != .union_storage and a.elem != .prototype and a.elem != .callback and !a.elem.same(Sema.string_element)) return error.UnsupportedBody;
                break :blk try a.elem.layout().array(a.len);
            },
            .record => |r| blk: {
                if (ty != .record_pointer or ty.record_pointer.writable) return error.UnsupportedBody;
                break :blk r.layout;
            },
        };
        const slot = try f.offsets.getOrPut(g.arena, ptr);
        if (slot.found_existing) return slot.value_ptr.*;
        const base = std.mem.alignForward(u32, @intCast(f.bytes.items.len), layout.alignment);
        slot.value_ptr.* = base;
        if (metadata) |len| try f.metadata.append(g.arena, .{ .offset = base, .len = len });
        f.alignment = @max(f.alignment, layout.alignment);
        const end = base + layout.size;
        if (end > max_bytes) return error.NoSpaceLeft;
        try f.bytes.appendNTimes(g.arena, 0, end - f.bytes.items.len);
        switch (obj) {
            .integer => unreachable,
            .array => |a| {
                if (a.elem == .prototype or a.elem == .callback) {
                    const ctx = parent.evaluation;
                    var snapshot = Sema.init(parent.arena, ctx.symbols, parent.files, parent.caller, ctx);
                    for (0..a.len) |i| {
                        const pos: u32 = @intCast(i * 8);
                        const binding = try g.freezeCallback(&snapshot, ptr + pos);
                        var target = binding.decl;
                        try ctx.queueSnapshot(&target, &parent.file.program);
                        try f.slots.append(g.arena, .{ .offset = base + pos, .target = .{ .evaluated = target.symbol } });
                    }
                    return base;
                }
                if (a.elem == .union_storage) {
                    const tagged = a.elem.union_storage.tagged orelse return error.UnsupportedBody;
                    if (tagged.mayBorrowPointer()) return error.UnsupportedBody;
                    const tag = tagged.tag_offset orelse return error.UnsupportedBody;
                    const width = @backingInt(tagged.tag_width) / 8;
                    // Padding and inactive payloads can be undefined. Relocate
                    // only the string selected by the stored discriminant.
                    for (0..a.len) |i| {
                        const pos: u32 = @intCast(i * tagged.layout.size);
                        const bits = try g.mem.load(ptr + pos + tag, width);
                        const active = tagged.tagIndex(bits) orelse return error.TypeMismatch;
                        constant_data.writeBits(f.bytes.items[base + pos + tag ..][0..width], bits);
                        const payload = pos + tagged.payloadOffset();
                        switch (tagged.variants[active].ty) {
                            .void_type => {},
                            .slice_const_u8_type => if (tagged.read_only_bytes) try f.string(g, ptr + payload, base + payload, false) else return error.UnsupportedBody,
                            else => {
                                const member = try tagged.payload(active);
                                if (member != .scalar or member.scalar == .optional_context) return error.UnsupportedBody;
                                for (0..member.scalar.layout().size) |n| f.bytes.items[base + payload + n] = @intCast(try g.mem.load(ptr + @as(u32, @intCast(payload + n)), 1));
                            },
                        }
                    }
                    return base;
                }
                if (a.elem != .slice) {
                    for (f.bytes.items[base..end], 0..) |*b, i| b.* = @intCast(try g.mem.load(ptr + i, 1));
                    return base;
                }
                for (0..a.len) |i| {
                    const pos: u32 = @intCast(i * 16);
                    const key = try g.mem.load(ptr + pos, 8);
                    const len = try g.mem.load(ptr + pos + 8, 8);
                    if (try f.sealedBytes(g, parent, key, len, remaining)) |target| {
                        try f.slots.append(g.arena, .{ .offset = base + pos, .target = .{ .interior = target } });
                        std.mem.writeInt(u64, f.bytes.items[base + pos + 8 ..][0..8], len, .little);
                        continue;
                    }
                    try f.string(g, ptr + pos, base + pos, false);
                }
            },
            .record => |r| for (r.fields) |field| {
                if (field.fixed or field.ty == .void_value) continue;
                const offset = base + field.offset;
                const src = ptr + field.offset;
                switch (field.ty) {
                    .many => {
                        const address = try g.mem.load(src, 8);
                        if (zeroAddress(field.ty, address)) {
                            std.mem.writeInt(u64, f.bytes.items[offset..][0..8], address, .little);
                            continue;
                        }
                        const target = try f.add(g, parent, address, field.ty, remaining);
                        try f.slots.append(g.arena, .{ .offset = offset, .target = .{ .interior = target } });
                    },
                    .scalar => |scalar| for (0..scalar.layout().size) |i| {
                        f.bytes.items[offset + i] = @intCast(try g.mem.load(src + i, 1));
                    },
                    else => return error.UnsupportedBody,
                }
            },
        }
        return base;
    }
};
/// Keep the snapshot symbol on the query for escaping tables and exports.
pub fn demand(ctx: *Comptime, decl: *Files.Decl, owner: *const Program) !void {
    // Captured factory caches belong to this graph, not the queued unit.
    if (decl.enclosing) |e| if (e.factory != null and e.factory.?.scope == .checked) return error.UnsupportedSignature;
    try ctx.queueSnapshot(decl, owner);
}

fn queueSnapshot(ctx: *Comptime, decl: *Files.Decl, owner: *const Program) !void {
    if (decl.enclosing) |*e| e.prefix = try ctx.symbols.dupe(u8, e.prefix);
    decl.symbol = try ctx.symbols.dupe(u8, decl.symbol);
    decl.instance = try Program.Argument.cloneForQuery(ctx.symbols, decl.instance, owner);
    try ctx.queries.append(ctx.scratch, decl.*);
}

// Consecutive words in a frozen table that index the evaluation's metadata_rows.
pub const MetadataIds = struct { offset: u32, len: u32 };

pub const RecordOutput = struct {
    pub const Word = struct {
        offset: u32,
        width: ir.Width,
        // For a relocated global this is the byte offset from its base.
        bits: u64,
        bytes: ?[]const u8,
        global: ?*const Sema.Binding = null,
        interior: ?u32 = null,
        string_descriptor: bool = false,
        poison: bool,
        borrowed_bytes: bool = false,
        // Where bytes came from, if the evaluation did not create them.
        source: ?Source = null,

        pub fn scalar(offset: u32, width: ir.Width, bits: u64) Word {
            return .{ .offset = offset, .width = width, .bits = bits, .bytes = null, .poison = false };
        }
    };

    ty: *const Program.Record,
    words: std.ArrayList(Word),
    contains_types: bool = false,
    contains_loans: bool = false,
    metadata: []const MetadataIds = &.{},
    storage: ?constant_data.Table = null,

    pub fn snapshot(out: *const RecordOutput, arena: Allocator) !*RecordOutput {
        const copy = try arena.create(RecordOutput);
        copy.* = out.*;
        copy.words = try out.words.clone(arena);
        return copy;
    }

    pub fn project(out: *const RecordOutput, arena: Allocator, base: u32, child: *const Program.Record) !?*const RecordOutput {
        const result = try arena.create(RecordOutput);
        result.* = out.*;
        result.ty = child;
        result.words = .empty;
        for (out.words.items) |word| {
            if (word.offset < base or word.offset - base >= child.layout.size) continue;
            // A poisoned subobject may have been stored as untyped chunks.
            if (word.poison) return null;
            var local = word;
            local.offset -= base;
            try result.words.append(arena, local);
        }
        return result;
    }

    pub fn wordAt(out: *const RecordOutput, offset: u32) Word {
        return out.wordPtr(offset).*;
    }

    pub fn wordPtr(out: *const RecordOutput, offset: u32) *Word {
        for (out.words.items) |*word| if (word.offset == offset) return word;
        unreachable;
    }

    // Poison is word-wide. Never discard the initialized bytes of a partial store.
    fn undefinedWord(mem: *const memory.Memory, address: u64, offset: u32, width: ir.Width) !Word {
        if (!try mem.allUndefined(address + offset, @backingInt(width) / 8)) return error.Uninitialized;
        return .{ .offset = offset, .width = width, .bits = 0, .bytes = null, .poison = true };
    }

    // Extract initialized words only, never padding or virtual addresses.
    fn read(out: *RecordOutput, arena: Allocator, parent: *Sema, graph: *Graph, address: u64) !void {
        var storage: FrozenStorage = .{};
        var remaining: usize = max_values;
        try out.readFields(arena, parent, graph, address, out.ty, 0, &storage, &remaining, null);
        _ = try storage.copyBackings(graph, parent, out.words.items, &remaining);
        try graph.shareBytes(parent, out.words.items, storage.byte_views.items);
        // A nested file receiver is also local to the enclosing evaluation.
        // Never publish declaration-local identities into a runtime initializer.
        if (storage.contains_types and ((graph.file_initializer != null and parent.evaluation.depth == 1) or graph.outputs.result != .record)) return error.RuntimeArgument;
        out.contains_types = storage.contains_types;
        out.metadata = try arena.dupe(MetadataIds, storage.metadata.items);
        if (storage.bytes.items.len != 0) out.storage = .{
            .bytes = try arena.dupe(u8, storage.bytes.items),
            .alignment = storage.alignment,
            .slots = try arena.dupe(constant_data.Table.Slot, storage.slots.items),
        };
    }

    fn readRows(storage: *FrozenStorage, parent: *Sema, graph: *Graph, ptr: u64, record: *const Program.Record, count: usize, remaining: *usize) anyerror!u32 {
        if (record.layout.size == 0) return error.UnsupportedBody;
        const base = std.mem.alignForward(u32, @intCast(storage.bytes.items.len), record.layout.alignment);
        if (count > (FrozenStorage.max_bytes -| base) / record.layout.size or count > remaining.*) return error.NoSpaceLeft;
        remaining.* -= count;
        storage.alignment = @max(storage.alignment, record.layout.alignment);
        try storage.bytes.appendNTimes(graph.arena, 0, base + count * record.layout.size - storage.bytes.items.len);
        var rows: RecordOutput = .{ .ty = record, .words = .empty };
        for (0..count) |i| {
            const offset: u32 = @intCast(i * record.layout.size);
            try rows.readFields(graph.arena, parent, graph, ptr, record, offset, storage, remaining, base);
        }
        for (rows.words.items) |word| {
            if (word.poison) return error.Uninitialized;
            constant_data.writeBits(storage.bytes.items[base + word.offset ..][0 .. @backingInt(word.width) / 8], word.bits);
        }
        return base;
    }

    fn readFields(out: *RecordOutput, arena: Allocator, parent: *Sema, graph: *Graph, address: u64, record: *const Program.Record, start: u32, storage: *FrozenStorage, remaining: *usize, rows_base: ?u32) !void {
        const mem = &graph.mem;
        // An undefined subobject, including an unused array row, has no
        // active union arm or valid pointers. Preserve its poison intact.
        const extent = record.layout.size;
        if (record != out.ty and extent != 0 and rows_base == null and try mem.allUndefined(address + start, extent)) {
            var offset: u32 = 0;
            for ([_]ir.Width{ .qword, .dword, .word, .byte }) |width| {
                const bytes = @backingInt(width) / 8;
                while (extent - offset >= bytes) : (offset += bytes) {
                    if (out.words.items.len >= max_values / 2) return error.NoSpaceLeft;
                    try out.words.append(arena, .{ .offset = start + offset, .width = width, .bits = 0, .bytes = null, .poison = true });
                }
            }
            return;
        }
        for (record.fields, 0..) |field, field_index| {
            if (field.fixed or field.ty == .void_value) continue;
            var ty = field.ty;
            var base = start + field.offset;
            if (ty == .layout_only) ty = try parent.comptimeFactoryField(record, field_index);
            if (ty == .array_storage) ty = .{ .array = try parent.recordArrayField(record, field_index) };
            const views = ty == .array and ty.array.elem.same(Sema.string_element);
            const nested = record != out.ty and ty == .slice and !ty.slice.writable and ty.slice.elem.same(.byte) and ty.slice.alignment == null and
                (!ty.slice.optional or (graph.outputs.static_slices and try mem.load(address + base, 8) != 0));
            if (graph.file_initializer != null and rows_base == null and (views or nested)) {
                const count = if (views) ty.array.count() else 1;
                if (count > remaining.*) return error.NoSpaceLeft;
                remaining.* -= count;
                for (0..count) |j| {
                    const offset = base + @as(u32, @intCast(j)) * 16;
                    const ptr = mem.load(address + offset, 8) catch |err| {
                        if (err != error.Uninitialized) return err;
                        // A sparse string table has no relocation for an unwritten slot.
                        try out.words.append(arena, try undefinedWord(mem, address, offset, .qword));
                        try out.words.append(arena, try undefinedWord(mem, address, offset + 8, .qword));
                        continue;
                    };
                    const len = try mem.load(address + offset + 8, 8);
                    const borrowed = if (graph.outputs.static_slices) try graph.staticSlice(parent, offset, ptr, len) else null;
                    var word = borrowed orelse Word.scalar(offset, .qword, 0);
                    if (borrowed == null) {
                        if (len == 0 and ptr == Sema.zeroSizeAddress(1)) {
                            word.bits = ptr;
                        } else if (try storage.sealedBytes(graph, parent, ptr, len, remaining)) |target| {
                            word.interior = target;
                        } else if (storage.stringTarget(graph, ptr, len, false)) |literal| {
                            const target, const complete = literal;
                            word.interior = target;
                            word.string_descriptor = complete;
                        } else |err| {
                            if (err != error.UnsupportedBody) return err;
                            // A byte array has a named owner even without a string terminator.
                            word.source = try graph.sliceSource(parent, ptr, len == 0) orelse return err;
                            if (len > remaining.*) return error.NoSpaceLeft;
                            remaining.* -= len;
                            word.bytes = try readBytes(arena, mem, ptr, len);
                        }
                    }
                    try out.words.append(arena, word);
                    try out.words.append(arena, .scalar(offset + 8, .qword, len));
                }
                continue;
            }
            if (ty == .array and ty.array.elem == .record) {
                const elem = ty.array.elem.record;
                const count = ty.array.count();
                if (count > remaining.*) return error.NoSpaceLeft;
                remaining.* -= count;
                for (0..count) |j| {
                    const offset = base + @as(u32, @intCast(j)) * elem.layout.size;
                    try out.readFields(arena, parent, graph, address, elem, offset, storage, remaining, rows_base);
                }
                continue;
            }
            if (ty == .error_union) {
                const offset = base + ty.error_union.error_offset;
                const status = try mem.load(address + offset, 2);
                if (status == 0) return error.UnsupportedBody;
                // The failure arm has no live payload to read or relocate.
                try out.words.append(arena, .scalar(offset, .word, status));
                continue;
            }
            if (graph.record_argument and ty == .optional_storage) if (ty.optional_storage.presence) |offset| {
                // An absent payload has no initialized bytes or pointers to freeze.
                const presence = base + offset;
                if (try mem.load(address + presence, 1) == 0) {
                    try out.words.append(arena, .scalar(presence, .byte, 0));
                    continue;
                }
            };
            if (ty == .optional_storage)
                ty = .{ .optional_record = try parent.comptimeOptionalRecord(record, field_index) };
            if ((ty == .optional_records and !ty.optional_records.wrapped) or ty == .optional_record) {
                const payload = if (ty == .optional_record) ty.optional_record else ty.optional_records.payload;
                const stride = (try payload.layout.withPresence(true)).size;
                const count = if (ty == .optional_record) 1 else blk: {
                    const n = @divExact(ty.optional_records.layout.size, stride);
                    if (n > remaining.*) return error.NoSpaceLeft;
                    remaining.* -= n;
                    break :blk n;
                };
                for (0..count) |j| {
                    const slot = base + @as(u32, @intCast(j * stride));
                    const presence = slot + payload.layout.size;
                    const present = try mem.load(address + presence, 1);
                    try out.words.append(arena, .scalar(presence, .byte, present));
                    if (present != 0) try out.readFields(arena, parent, graph, address, payload, slot, storage, remaining, rows_base);
                }
                continue;
            }
            if (ty == .record) {
                try out.readFields(arena, parent, graph, address, ty.record, base, storage, remaining, rows_base);
                continue;
            }
            while (ty == .tagged) {
                const tagged = ty.tagged;
                const tag = if (tagged.tag_offset) |pos| blk: {
                    const bits = try mem.load(address + base + pos, @backingInt(tagged.tag_width) / 8);
                    try out.words.append(arena, .scalar(base + pos, tagged.tag_width, bits));
                    break :blk tagged.tagIndex(bits) orelse return error.OutOfRange;
                } else 0;
                ty = try parent.comptimeVariantType(tagged, tag);
                if (rows_base == null and graph.file_initializer != null and tagged.has_slice and
                    (ty == .record_slice or ty == .sentinel_slice or (ty == .slice and (!ty.slice.elem.same(.byte) or ty.slice.writable)))) return error.UnsupportedBody;
                base += tagged.payloadOffset();
            }
            if (ty == .void_value) continue;
            if (ty == .record) {
                const active_payload = field.ty == .tagged and (graph.outputs.result == .record or rows_base != null);
                if (ty.record.hasBorrow(.slice) and ((!active_payload and graph.file_initializer == null) or ty.record.hasBorrow(.writable))) return error.UnsupportedBody;
                try out.readFields(arena, parent, graph, address, ty.record, base, storage, remaining, rows_base);
                continue;
            }
            // Freeze an address as a relocation. Its raw bits mean nothing here.
            if (ty == .record_slice or ty == .record_many) ty = try parent.fieldValueType(record, ty, .access);
            if (rows_base) |offset| if (graph.outputs.result != .record and
                ((ty == .slice and !ty.slice.writable) or (ty == .sentinel_slice and ty.sentinel_slice.end == .zero_byte)))
            source: {
                // Undefined and null slices have no source.
                const ptr = mem.load(address + base, 8) catch break :source;
                if (ptr == 0) break :source;
                if (try storage.sourceSlice(graph, parent, ptr, try mem.load(address + base + 8, 8), offset + base)) continue;
            };
            if (rows_base) |offset| if (ty == .record_pointer and !ty.record_pointer.writable and ty.record_pointer.array_len == null) {
                const ptr = try mem.load(address + base, 8);
                if (ptr == 0 and ty.record_pointer.optional) continue;
                if (graph.named_records.get(ptr)) |binding| {
                    const child = try Graph.freezeNamedRecord(parent, binding);
                    try storage.slots.append(graph.arena, .{ .offset = offset + base, .target = .{ .named = .{ .table = child } } });
                    continue;
                }
            };
            const nested_result = rows_base == null and graph.file_initializer == null and graph.outputs.result == .record and record != out.ty;
            if (((rows_base != null and graph.file_initializer != null) or nested_result) and
                ((ty == .many and ty.many.passing == .many) or (ty == .record_pointer and !ty.record_pointer.writable) or
                    (ty == .slice and !ty.slice.writable and !ty.slice.optional and ty.slice.elem == .record)))
            forward: {
                const ptr = graph.tableAddress(try mem.load(address + base, 8));
                const target = if (ptr >= Graph.table_base) blk: {
                    const index = (ptr - Graph.table_base) >> 32;
                    if (index >= graph.tables.items.len) return error.UnsupportedBody;
                    const source = graph.tables.items[index].binding.frozen_record orelse return error.UnsupportedBody;
                    const offset: u32 = @truncate(ptr);
                    const table = source.storage orelse return error.UnsupportedBody;
                    if (offset >= table.bytes.len or source.contains_types) return error.UnsupportedBody;
                    break :blk try storage.forward(graph, ptr - offset, table) + offset;
                } else if (graph.constants.get(ptr)) |binding| blk: {
                    if (binding.dependency.kind != .literal_aggregate) return error.UnsupportedBody;
                    const table = binding.dependency.kind.literal_aggregate;
                    break :blk try storage.forward(graph, ptr, table);
                } else blk: {
                    var it = graph.named_records.iterator();
                    while (it.next()) |entry| {
                        const origin = entry.key_ptr.*;
                        const table = entry.value_ptr.*.dependency.kind.literal_aggregate;
                        const offset = ptr -% origin;
                        if (offset < table.bytes.len) break :blk try storage.forward(graph, origin, table) + @as(u32, @intCast(offset));
                    }
                    // Inline child rows have no backing table. Copy them below.
                    if (ty == .slice or rows_base == null) break :forward;
                    return error.UnsupportedBody;
                };
                if (rows_base) |offset| {
                    try storage.slots.append(graph.arena, .{ .offset = offset + base, .target = .{ .interior = target } });
                } else {
                    var word = Word.scalar(base, .qword, 0);
                    word.interior = target;
                    try out.words.append(arena, word);
                }
                if (ty == .slice) try out.words.append(arena, .scalar(base + 8, .qword, try mem.load(address + base + 8, 8)));
                continue;
            }
            if (rows_base != null) switch (ty) {
                .scalar => if (ty.scalar == .optional_context) return error.UnsupportedBody,
                .array => if (ty.array.elem != .wide_integer and ty.array.elem != .packed_record and try ty.array.scalar() == .optional_context) return error.UnsupportedBody,
                .callback => if (graph.outputs.result != .records and graph.file_initializer == null) return error.UnsupportedBody,
                .packed_record, .tag, .optional_tag, .optional, .slice, .sentinel_slice => {},
                else => return error.UnsupportedBody,
            };
            if (ty == .callback) {
                var word: Word = .scalar(base, .qword, 0);
                word.global = try graph.freezeCallback(parent, address + base);
                if (rows_base) |offset| {
                    var target = word.global.?.decl;
                    // freezeCallback has already rebuilt the captured factory.
                    try parent.evaluation.queueSnapshot(&target, &parent.file.program);
                    try storage.slots.append(graph.arena, .{ .offset = offset + base, .target = .{ .evaluated = target.symbol } });
                    continue;
                }
                try out.words.append(arena, word);
                continue;
            }
            if (ty == .record_pointer or ty == .context or ty == .optional_context or ty == .single or ty == .optional_single or ty == .optional_many or ty == .many) {
                const ptr = mem.load(address + base, 8) catch |err| {
                    if (err != error.Uninitialized) return err;
                    // Copy a wholly undefined word without interpreting it as an address.
                    try out.words.append(arena, try undefinedWord(mem, address, base, .qword));
                    continue;
                };
                if (FrozenStorage.zeroAddress(ty, ptr)) {
                    try out.words.append(arena, .scalar(base, .qword, ptr));
                    continue;
                }
                if (graph.seals.types.contains(ptr)) {
                    if (!graph.outputs.returned and graph.file_initializer == null) return error.UnsupportedBody;
                    const offset = try storage.add(graph, parent, ptr, ty, remaining);
                    try out.words.append(arena, .{ .offset = base, .width = .qword, .bits = 0, .bytes = null, .interior = offset, .poison = false });
                    continue;
                }
                // Only a present layout-only pointer needs a seal for its pointee type.
                // A C pointer field's declaration already gave that type.
                if (field.ty == .layout_only and !(ty == .many and ty.many.passing.isC()) and !(ty == .record_pointer and (ty.record_pointer.target != null or (ty.record_pointer.optional and ptr == 0)))) return error.UnsupportedBody;
                // An inline constructor can forward a nested block's sealed
                // table. Preserve its offsets together, never the graph address.
                const table_ptr = graph.tableAddress(ptr);
                if (table_ptr >= Graph.table_base) {
                    const index = (table_ptr - Graph.table_base) >> 32;
                    if (index >= graph.tables.items.len) return error.UnsupportedBody;
                    const binding = graph.tables.items[index].binding;
                    if (binding.frozen_record) |source| {
                        // Copying a borrowed table would change the identity of its pointers.
                        if (graph.file_initializer == null and !binding.returned_storage) return error.UnsupportedBody;
                        if (rows_base != null or !source.ty.sameType(record)) return error.UnsupportedBody;
                        const offset: u32 = @truncate(table_ptr);
                        for (source.words.items) |word| {
                            if (word.offset == base - start and word.interior == offset) break;
                        } else return error.UnsupportedBody;
                        storage.contains_types = storage.contains_types or source.contains_types;
                        const forwarded = storage.offsets.contains(table_ptr - offset);
                        const origin = try storage.forward(graph, table_ptr - offset, source.storage.?);
                        if (!forwarded) for (source.metadata) |ids| try storage.metadata.append(graph.arena, .{ .offset = origin + ids.offset, .len = ids.len });
                        var word = Word.scalar(base, .qword, 0);
                        word.interior = origin + offset;
                        try out.words.append(arena, word);
                        continue;
                    }
                }
                const nullable = ty == .optional_context or ty == .optional_single or ty == .optional_many or (ty == .record_pointer and ty.record_pointer.optional) or (ty == .many and ty.many.passing.acceptsZero());
                const identity = graph.callbacks.get(ptr) orelse ptr;
                const global = if (ptr == 0 and nullable)
                    null
                else if (ty == .record_pointer and !ty.record_pointer.writable and ty.record_pointer.array_scalar != null and graph.strings.contains(ptr)) blk: {
                    const view = ty.record_pointer;
                    var single = Program.Result.arrayPointer(.{ .elem = view.array_scalar.?, .len = view.array_len.? }, .read_only);
                    single.array_sentinel = view.array_sentinel;
                    single.alignment = view.alignment;
                    break :blk try graph.freezePointer(parent, ptr, .{ .single = single });
                } else if (ty == .record_pointer and !ty.record_pointer.writable and identity >= Graph.table_base)
                    try graph.freezeTable(parent, identity)
                else
                    try graph.freezeGlobal(parent, ptr);
                try out.words.append(arena, .{ .offset = base, .width = .qword, .bits = 0, .bytes = null, .global = global, .poison = false });
                continue;
            }
            const maybe_optional = if (ty == .array and (ty.array.elem == .scalar or ty.array.elem == .row)) blk: {
                const leaf = try ty.array.scalar();
                break :blk if (leaf == .optional) leaf.optional else null;
            } else ty.scalarOptional();
            if (maybe_optional) |optional| {
                if (optional == .never) continue;
                const payload = optional.scalar();
                const size = payload.layout().size;
                const stride = (try optional.optionalLayout()).size;
                const count = if (ty == .array) ty.array.count() else 1;
                if (count > (max_values / 2 -| out.words.items.len) / 2) return error.NoSpaceLeft;
                for (0..count) |j| {
                    const pos = base + @as(u32, @intCast(j)) * stride;
                    const present = try mem.load(address + pos + size, 1);
                    try out.words.append(arena, .scalar(pos + size, .byte, present));
                    // Neither padding nor an absent payload needs to be initialized.
                    if (present == 0 or size == 0) continue;
                    try out.words.append(arena, .scalar(pos, payload.storage(), try mem.load(address + pos, @intCast(size))));
                }
                continue;
            }
            if (graph.outputs.static_slices and ty == .sentinel_slice and ty.sentinel_slice.end == .null_pointer and !ty.sentinel_slice.optional) {
                const ptr = try mem.load(address + base, 8);
                // A zero-length terminated view still has a readable pointer slot.
                if (try mem.load(address + base + 8, 8) != 0 or !graph.constants.contains(ptr) or try mem.load(ptr, 8) != 0) return error.UnsupportedBody;
                var word = Word.scalar(base, .qword, 0);
                word.global = try graph.freezeGlobal(parent, ptr);
                try out.words.append(arena, word);
                try out.words.append(arena, .scalar(base + 8, .qword, 0));
                continue;
            }
            const sentinel = ty == .sentinel_slice and ty.sentinel_slice.end == .zero_byte;
            const nullable_slice = if (sentinel) ty.sentinel_slice.optional else ty == .slice and ty.slice.optional;
            if (nullable_slice and try mem.load(address + base, 8) == 0) {
                // A null slice has no initialized length. Materialize a complete
                // descriptor for consumers that load both words before testing it.
                try out.words.append(arena, .scalar(base, .qword, 0));
                try out.words.append(arena, .scalar(base + 8, .qword, 0));
                continue;
            }
            // A present optional needs a relocation that mutable receiver
            // snapshots cannot preserve across successive calls.
            if (ty == .slice and ty.slice.optional and graph.outputs.receiver != null) return error.UnsupportedBody;
            if (sentinel) ty = .{ .slice = .{ .elem = .byte, .writable = false } };
            if (ty == .slice) {
                const elem = ty.slice.elem;
                // A slice of zero-bit rows carries a count but no backing.
                if (elem.layout().size == 0) {
                    const alignment = if (ty.slice.alignment) |a| a.toByteUnits() else elem.layout().alignment;
                    try out.words.append(arena, .scalar(base, .qword, Sema.zeroSizeAddress(alignment)));
                    try out.words.append(arena, .scalar(base + 8, .qword, try mem.load(address + base + 8, 8)));
                    continue;
                }
                // A canonical empty slice owns no storage. Never freeze an
                // arbitrary zero-length view's interpreter address as bits.
                if ((graph.record_argument or (graph.file_initializer != null and !ty.slice.optional)) and !sentinel and ty.slice.alignment == null and
                    try mem.load(address + base + 8, 8) == 0 and try mem.load(address + base, 8) == Sema.zeroSizeAddress(ty.slice.elem.layout().alignment))
                {
                    try out.words.append(arena, .scalar(base, .qword, Sema.zeroSizeAddress(ty.slice.elem.layout().alignment)));
                    try out.words.append(arena, .scalar(base + 8, .qword, 0));
                    continue;
                }
                // Other fields can reserve storage before the first row. The
                // backing worklist, not the byte offset, bounds nested views.
                const rows = if (rows_base != null)
                    graph.outputs.result == .records or graph.file_initializer != null or graph.record_argument
                else
                    graph.file_initializer != null or (graph.outputs.result == .record and elem == .record and
                        graph.table_inputs.contains((try mem.load(address + base, 8)) >> 32));
                const table = elem == .slice and !elem.slice.optional and !elem.slice.writable and elem.slice.child == .record;
                // A sealed array may follow other allocations in this result.
                // Its nested rows must still point into immutable input data.
                const sealed = rows_base != null and graph.seals.types.contains(address) and elem == .record;
                if ((rows or sealed) and !ty.slice.writable and !ty.slice.optional and (elem == .record or table)) {
                    const ptr = try mem.load(address + base, 8);
                    const len = try mem.load(address + base + 8, 8);
                    if (sealed and len != 0 and !mem.immutableBacking(ptr)) return error.RuntimeArgument;
                    const dest: @FieldType(FrozenStorage.View, "dest") = if (rows_base) |offset| .{ .slot = offset + base } else .{ .word = out.words.items.len };
                    var word = Word.scalar(base, .qword, if (len == 0) Sema.zeroSizeAddress(elem.layout().alignment) else 0);
                    if (!table and (len != 0 or mem.allocation(ptr) != null)) {
                        word.bits = 0;
                        try storage.addView(graph, parent, ptr, len, elem, dest);
                    } else if (len != 0) {
                        const target = blk: {
                            const child = elem.slice.child.record;
                            const start_at = try storage.descriptors(graph, len);
                            for (0..len) |i| {
                                const offset: u32 = @intCast(i * 16);
                                const src = try std.math.add(u64, ptr, offset);
                                const count = try mem.load(src + 8, 8);
                                const row = start_at + offset;
                                constant_data.writeBits(storage.bytes.items[row + 8 ..][0..8], count);
                                if (count == 0 or child.layout.size == 0) {
                                    constant_data.writeBits(storage.bytes.items[row..][0..8], Sema.zeroSizeAddress(child.layout.alignment));
                                    continue;
                                }
                                try storage.addView(graph, parent, try mem.load(src, 8), count, .{ .record = child }, .{ .slot = row });
                            }
                            break :blk start_at;
                        };
                        if (rows_base) |offset| {
                            try storage.slots.append(graph.arena, .{ .offset = offset + base, .target = .{ .interior = target } });
                        } else word.interior = target;
                    }
                    try out.words.append(arena, word);
                    try out.words.append(arena, .scalar(base + 8, .qword, len));
                    continue;
                }
                if ((graph.outputs.result == .record or graph.record_argument) and field.ty == .slice and !ty.slice.writable and !ty.slice.optional and ty.slice.elem.same(Sema.string_element)) {
                    const ptr = try mem.load(address + base, 8);
                    const len = try mem.load(address + base + 8, 8);
                    const word = Word.scalar(base, .qword, if (len == 0) Sema.zeroSizeAddress(8) else 0);
                    if (len != 0) try storage.addView(graph, parent, ptr, len, ty.slice.elem, if (rows_base) |offset| .{ .slot = offset + base } else .{ .word = out.words.items.len });
                    try out.words.append(arena, word);
                    try out.words.append(arena, .scalar(base + 8, .qword, len));
                    continue;
                }
                if (graph.outputs.static_slices and field.ty == .slice and !ty.slice.optional and ty.slice.elem.same(.byte)) {
                    const ptr = try mem.load(address + base, 8);
                    const len = try mem.load(address + base + 8, 8);
                    try out.words.append(arena, try graph.staticSlice(parent, base, ptr, len) orelse return error.UnsupportedBody);
                    try out.words.append(arena, .scalar(base + 8, .qword, len));
                    continue;
                }
                if (graph.outputs.result == .record and rows_base == null and !ty.slice.writable and !ty.slice.optional and !ty.slice.elem.same(.byte)) {
                    const ptr = try mem.load(address + base, 8);
                    const len = try mem.load(address + base + 8, 8);
                    // A frozen file record stores anonymous enum arrays after its fields.
                    if (ty.slice.elem == .enumeration) if (graph.interiors.get(ptr)) |bytes| {
                        const layout = ty.slice.elem.layout();
                        const size = try std.math.mul(u64, len, layout.size);
                        if (size > bytes.len) return error.OutOfBounds;
                        var word = Word.scalar(base, .qword, 0);
                        word.interior = try storage.forward(graph, ptr, .{ .bytes = bytes[0..size], .alignment = layout.alignment, .slots = &.{} });
                        try out.words.append(arena, word);
                        try out.words.append(arena, .scalar(base + 8, .qword, len));
                        continue;
                    };
                    if (ty.slice.elem == .union_storage and (graph.seals.types.contains(ptr) or (len == 0 and ptr == Sema.zeroSizeAddress(ty.slice.elem.layout().alignment)))) {
                        var word = Word.scalar(base, .qword, 0);
                        if (graph.seals.types.get(ptr)) |index| {
                            const obj = parent.evaluation.snapshots.items[index];
                            if (obj != .array or len > obj.array.len) return error.UnsupportedBody;
                            word.interior = try storage.add(graph, parent, ptr, .{ .many = .{ .elem = ty.slice.elem, .passing = .many } }, remaining);
                        } else word = .scalar(base, .qword, ptr);
                        try out.words.append(arena, word);
                        try out.words.append(arena, .scalar(base + 8, .qword, len));
                        continue;
                    }
                    const input = graph.constants.get(ptr) orelse return error.UnsupportedBody;
                    if (input.dependency.kind != .literal_aggregate) return error.UnsupportedBody;
                    const bytes = input.dependency.kind.literal_aggregate.bytes;
                    if (try std.math.mul(u64, len, ty.slice.elem.layout().size) > bytes.len) return error.OutOfBounds;
                    var word = Word.scalar(base, .qword, 0);
                    word.global = try graph.freezeGlobal(parent, ptr);
                    try out.words.append(arena, word);
                    try out.words.append(arena, .scalar(base + 8, .qword, len));
                    continue;
                }
                if (rows_base) |offset| if (!ty.slice.writable and elem == .union_storage) {
                    const tagged = elem.union_storage.tagged orelse return error.UnsupportedBody;
                    if (tagged.has_slice or tagged.mayBorrowPointer()) return error.UnsupportedBody;
                    const ptr = try mem.load(address + base, 8);
                    const len = try mem.load(address + base + 8, 8);
                    if (len == 0 and ptr == Sema.zeroSizeAddress(elem.layout().alignment)) {
                        try out.words.append(arena, .scalar(base, .qword, ptr));
                        try out.words.append(arena, .scalar(base + 8, .qword, len));
                        continue;
                    }
                    const bytes = if (graph.constants.get(ptr)) |input| blk: {
                        const kind = input.dependency.kind;
                        if (kind != .data or kind.data.storage != .snapshot or !kind.data.elem.same(elem)) return error.UnsupportedBody;
                        if (len > kind.data.len()) return error.OutOfBounds;
                        break :blk kind.data.storage.snapshot;
                    } else null;
                    // Concatenation reads the relocated slice inside a frozen row.
                    const interior = if (bytes == null) blk: {
                        const data = graph.interiors.get(ptr) orelse return error.UnsupportedBody;
                        const size = try std.math.mul(u64, len, elem.layout().size);
                        if (size > data.len) return error.OutOfBounds;
                        break :blk data[0..size];
                    } else &.{};
                    const entry = try storage.offsets.getOrPut(graph.arena, ptr);
                    if (!entry.found_existing) {
                        const alignment = elem.layout().alignment;
                        const target = std.mem.alignForward(u32, @intCast(storage.bytes.items.len), alignment);
                        if ((if (bytes) |data| data.len else interior.len) > max_values -| target) return error.NoSpaceLeft;
                        storage.alignment = @max(storage.alignment, alignment);
                        try storage.bytes.appendNTimes(graph.arena, 0, target - storage.bytes.items.len);
                        if (bytes) |data| {
                            for (data) |byte| try storage.bytes.append(graph.arena, byte orelse 0xaa);
                        } else try storage.bytes.appendSlice(graph.arena, interior);
                        entry.value_ptr.* = target;
                    }
                    try storage.slots.append(graph.arena, .{ .offset = offset + base, .target = .{ .interior = entry.value_ptr.* } });
                    try out.words.append(arena, .scalar(base + 8, .qword, len));
                    continue;
                };
                if (ty.slice.writable) return error.UnsupportedBody;
                if (rows_base) |offset| if (!ty.slice.optional and !sentinel and ty.slice.alignment == null) {
                    const ptr = try mem.load(address + base, 8);
                    const len = try mem.load(address + base + 8, 8);
                    const literal = if (graph.stringInput(ptr)) |_| true else |_| false;
                    if (!ty.slice.elem.same(.byte) or (!literal and !graph.seals.types.contains(ptr))) {
                        try storage.plainSlice(graph, parent, ptr, len, ty.slice.elem, offset + base);
                        continue;
                    }
                };
                if (!ty.slice.elem.same(.byte)) {
                    if (rows_base != null or ty.slice.optional or ty.slice.alignment != null) return error.UnsupportedBody;
                    const len = try mem.load(address + base + 8, 8);
                    var word = Word.scalar(base, .qword, Sema.zeroSizeAddress(ty.slice.elem.layout().alignment));
                    if (try storage.plainView(graph, parent, try mem.load(address + base, 8), len, ty.slice.elem, .{ .word = out.words.items.len })) word.bits = 0;
                    try out.words.append(arena, word);
                    try out.words.append(arena, .scalar(base + 8, .qword, len));
                    continue;
                }
                if (rows_base) |offset| {
                    const ptr = try mem.load(address + base, 8);
                    const len = try mem.load(address + base + 8, 8);
                    if (try storage.sealedBytes(graph, parent, ptr, len, remaining)) |target| {
                        if (sentinel) return error.UnsupportedBody;
                        try storage.slots.append(graph.arena, .{ .offset = offset + base, .target = .{ .interior = target } });
                        try out.words.append(arena, .scalar(base + 8, .qword, len));
                        continue;
                    }
                    try storage.string(graph, address + base, offset + base, sentinel);
                    continue;
                }
                const len = try mem.load(address + base + 8, 8);
                if (len > remaining.*) return error.NoSpaceLeft;
                remaining.* -= len;
                const ptr = try mem.load(address + base, 8);
                var word = Word.scalar(base, .qword, 0);
                if (ty.slice.optional or (field.ty == .tagged and graph.file_initializer != null)) {
                    const str: Program.Argument.String = if (graph.record_argument)
                        .whole(try readBytes(arena, mem, ptr, len))
                    else
                        try graph.freezeString(arena, ptr, len);
                    const binding = try arena.create(Sema.Binding);
                    binding.* = parent.inlineData(.{ .string = .{ .literal = str.base } });
                    word.global = binding;
                    word.bits = str.start;
                    if (!graph.record_argument) try storage.byte_views.append(graph.arena, .{ .ptr = ptr, .word = out.words.items.len });
                } else {
                    // Retain the bytes for constant projections only. A global
                    // would expose the pointer even if its first use folds.
                    if (!graph.record_argument and graph.outputs.result == .record and
                        !(len == 0 and ptr == Sema.zeroSizeAddress(1)) and !mem.immutableBacking(ptr))
                    {
                        if (graph.file_initializer != null) return error.UnsupportedBody;
                        word.borrowed_bytes = true;
                        out.contains_loans = true;
                    }
                    word.bytes = try readBytes(arena, mem, ptr, len);
                    if (!graph.record_argument) word.source = try graph.sliceSource(parent, ptr, len == 0);
                    if (!graph.record_argument and word.source == null and mem.immutableBacking(ptr))
                        try storage.byte_views.append(graph.arena, .{ .ptr = ptr, .word = out.words.items.len });
                }
                try out.words.append(arena, word);
                try out.words.append(arena, .scalar(base + 8, .qword, len));
                continue;
            }
            const pairs = switch (ty) {
                .wide => |int| int.isWordPair(),
                .array => |a| a.elem == .wide_integer and a.elem.wide_integer.ty.isWordPair(),
                else => false,
            };
            const width: ir.Width = if (pairs) .qword else if (ty == .array) switch (ty.array.elem) {
                .optional_record_address, .named_address => .qword,
                .packed_record => |elem| if (elem.layout.size == 0) continue else ir.Width.forBits(@intCast(elem.layout.size * 8)) orelse return error.UnsupportedBody,
                else => (try ty.array.scalar()).storage(),
            } else try ty.storage();
            const elements = if (ty == .array) ty.array.count() else 1;
            const count = if (pairs) elements * 2 else elements;
            if (count > max_values / 2 -| out.words.items.len) return error.NoSpaceLeft;
            const size = @backingInt(width) / 8;
            for (0..count) |j| {
                const offset = base + @as(u32, @intCast(j)) * size;
                const bits = mem.load(address + offset, size) catch |err| {
                    if (err != error.Uninitialized or ty != .array) return err;
                    try out.words.append(arena, try undefinedWord(mem, address, offset, width));
                    continue;
                };
                // Null needs no relocation. Never serialize an interpreter address.
                if (ty == .array and ty.array.elem == .optional_record_address and bits != 0) return error.UnsupportedBody;
                if (ty == .array and ty.array.elem == .named_address) {
                    const target = ty.array.elem.named_address;
                    if (target.writable or rows_base != null) return error.UnsupportedBody;
                    const binding = try graph.freezeGlobal(parent, bits);
                    if (binding.named_record != target.identity) return error.TypeMismatch;
                    var word = Word.scalar(offset, .qword, 0);
                    word.global = binding;
                    try out.words.append(arena, word);
                    continue;
                }
                try out.words.append(arena, .scalar(offset, width, bits));
            }
        }
    }
};

fn readBytes(arena: Allocator, mem: *const memory.Memory, ptr: u64, len: usize) ![]const u8 {
    const bytes = try arena.alloc(u8, len);
    try readInto(mem, ptr, bytes);
    return bytes;
}

fn readInto(mem: *const memory.Memory, ptr: u64, bytes: []u8) !void {
    for (bytes, 0..) |*b, i| b.* = @intCast(try mem.load(ptr + i, 1));
}

pub const Outputs = struct {
    returned: bool,
    unwrap_record: bool = false,
    payload_enum: ?*const Enum = null,
    static_slices: bool = false,
    result: union(enum) {
        direct: Result,
        integer_literal: Int,
        words: Int,
        vector: Program.Vector,
        integer_lanes: Program.IntVector,
        extended: struct { ty: Inst.Ref, hi: ir.Ref },
        wide: struct { ty: Int, status: ir.Ref },
        optional_type: ir.Ref,
        optional_metadata: struct { status: ir.Ref, site: Program.StructFields.Declaration },
        optional_bytes: ir.Ref,
        string: ir.Ref,
        byte_copy: ir.Ref,
        record: *const Program.Record,
        aggregate: Aggregate.Output,
        array: struct { elem: Program.Element, len: u32, sentinel: ?u64 = null, size: u32 },
        records: struct { ty: *const Program.Record, size: u32 },
        slices: struct { elem: Program.Element, len: u32 },
        enum_slice: struct { ty: *const Enum, len: ir.Ref },
        table_slice: struct { elem: Program.Element, len: ir.Ref },
        labels: usize,
        extern_union: struct { owner: Inst.Index, size: usize },
    } = undefined,
    receiver: ?struct { ptr: ir.Ref, state: *RecordOutput } = null,
    arrays: std.ArrayList(struct { ptr: ir.Ref, cell: *Sema.ComptimeArray, bytes: []?u8 }) = .empty,

    pub fn setArray(out: *Outputs, elem: Program.Element, len: usize, sentinel: ?u64) !void {
        switch (elem) {
            .vector, .packed_record => {},
            .row => |row| if (row.leaf.elem != .integer and row.leaf.elem != .boolean) return error.UnsupportedExpression,
            .enumeration => |ty| _ = try ty.runtimeTag(),
            .enum_row => |row| _ = try row.elem.runtimeTag(),
            .scalar => if (elem.scalar != .integer and elem.scalar != .boolean) return error.UnsupportedExpression,
            .wide_integer => if (!elem.wide_integer.ty.isWordPair()) return error.UnsupportedExpression,
            .slice => {},
            else => return error.UnsupportedExpression,
        }
        if (elem == .slice) {
            const row = elem.slice;
            if ((row.child != .integer and row.child != .enumeration) or row.writable or row.optional or row.alignment != null or row.sentinel != null or sentinel != null or len == 0) return error.UnsupportedExpression;
            if (len > max_values / 2) return error.NoSpaceLeft;
            out.result = .{ .slices = .{ .elem = elem, .len = @intCast(len) } };
            return;
        }
        const size = (try elem.layout().array(try Program.Array.storageCount(len, sentinel))).size;
        if ((size == 0 and len != 0 and elem != .enumeration) or size > max_values) return error.NoSpaceLeft;
        out.result = .{ .array = .{ .elem = elem, .len = @intCast(len), .sentinel = sentinel, .size = @intCast(size) } };
    }
};

pub const Initializer = struct {
    ty: ?*const Program.Record,
    local: bool,
    argument: bool = false,
    named_storage: bool = false,
    static_slices: bool = false,
    factory_receiver: ?Inst.Ref = null,
};
pub const Expression = struct {
    node: Node,
    unwrap: bool = false,
    field_baseline: ?Node = null,
    dimensions: ?*const Sema.NamedParams = null,
    reify_element: ?Program.Element = null,
    record_default: ?*const Program.Record = null,
};
pub const Request = union(enum) { expression: Expression, record: Initializer };
const Requirement = struct { owner: *const Files.Decl, node: Node };

// Evaluations nest strictly. Pop an empty arena for each live graph and
// return it on unwind, including when lowering fails or needs another file.
fn takeArena(ctx: *Comptime, local: *std.heap.ArenaAllocator) *std.heap.ArenaAllocator {
    if (ctx.spares.len != 0) {
        const arena = &ctx.spares[ctx.spares.len - 1];
        ctx.spares.len -= 1;
        return arena;
    }
    local.* = .init(ctx.gpa);
    return local;
}

fn returnArena(ctx: *Comptime, arena: *std.heap.ArenaAllocator, local: *std.heap.ArenaAllocator) void {
    if (arena == local) return arena.deinit();
    _ = arena.reset(.retain_capacity);
    ctx.spares.len += 1;
}

// Layout queries and loops over comptime-only storage can need a word
// before the wrapper returns. Only a closed prefix has a unique execution.
pub fn closedPrefix(s: *const Sema) bool {
    for (s.blocks.items) |block| switch (block.exit) {
        .branch => |b| if (b.no == 0) return false,
        .jump => |j| if (j.target == 0) return false,
        .trap, .enter, .repeat, .ret => {},
    };
    for (s.values.items, 0..) |v, i| switch (v.kind) {
        .parameter => if ((s.return_ptr orelse return false) != i) return false,
        .loop_param => |p| if (p.back == 0) return false,
        else => {},
    };
    return true;
}

pub fn closedCallWord(ctx: *Comptime, parent: *Sema, value: ir.Value, binding: *const Sema.Binding) anyerror!u64 {
    if (ctx.depth == ctx.active_receivers.len) return error.DepthExceeded;
    ctx.active_receivers[ctx.depth] = null;
    ctx.depth += 1;
    defer ctx.depth -= 1;

    var probe = Sema.init(parent.arena, parent.symbols, parent.files, parent.caller, ctx);
    try probe.values.append(parent.arena, value);
    probe.values.items[0].kind.call.start = 0;
    try probe.bindings.append(parent.arena, binding.*);
    probe.bindings.items[0].call_ref = 0;
    return ctx.runPrefix(parent, &probe, 0, .word);
}

pub fn prefixWord(ctx: *Comptime, s: *Sema, result: ir.Ref) anyerror!u64 {
    return ctx.runPrefix(s, s, result, .word);
}

pub fn prefixPair(ctx: *Comptime, s: *Sema, left: ir.Ref, right: ir.Ref) anyerror!struct { u64, u64 } {
    var rhs: u64 = undefined;
    const lhs = try ctx.runPrefix(s, s, left, .{ .pair = .{ .right = right, .out = &rhs } });
    return .{ lhs, rhs };
}

pub fn prefixBytes(ctx: *Comptime, s: *Sema, ptr: ir.Ref, size: usize) anyerror![]const u8 {
    if (size > max_values) return error.NoSpaceLeft;
    const bytes = try s.symbols.alloc(u8, size);
    _ = try ctx.runPrefix(s, s, ptr, .{ .bytes = bytes });
    return bytes;
}

pub fn finishType(ctx: *Comptime, s: *Sema, result: ir.Ref) anyerror!void {
    _ = try ctx.runPrefix(s, s, result, .finish_type);
}

pub fn prefixRecord(ctx: *Comptime, s: *Sema, ptr: ir.Ref, ty: *const Program.Record) anyerror!*const RecordOutput {
    const out = try s.arena.create(RecordOutput);
    out.* = .{ .ty = ty, .words = .empty };
    _ = try ctx.runPrefix(s, s, ptr, .{ .record = out });
    return out;
}

pub fn prefixRows(ctx: *Comptime, s: *Sema, ptr: ir.Ref, len: ir.Ref, ty: *const Program.Record, by_value: bool) anyerror![]const RecordOutput {
    var out: []const RecordOutput = undefined;
    _ = try ctx.runPrefix(s, s, ptr, .{ .rows = .{ .len = len, .ty = ty, .out = &out, .by_value = by_value } });
    return out;
}

/// Copy the rows and their backing storage before the prefix frame expires.
pub fn prefixTable(ctx: *Comptime, s: *Sema, ptr: ir.Ref, elem: Program.Element, len: usize) anyerror!constant_data.Table {
    var table: constant_data.Table = undefined;
    _ = try ctx.runPrefix(s, s, ptr, .{ .table = .{ .elem = elem, .len = len, .out = &table } });
    return table;
}

pub fn prefixSlice(ctx: *Comptime, s: *Sema, ptr: ir.Ref, len: ir.Ref) anyerror![]const u8 {
    var bytes: []const u8 = undefined;
    _ = try ctx.runPrefix(s, s, ptr, .{ .slice = .{ .len = len, .bytes = &bytes } });
    return bytes;
}

pub fn prefixString(ctx: *Comptime, s: *Sema, ptr: ir.Ref, len: ir.Ref) anyerror!Program.Argument.String {
    var str: Program.Argument.String = undefined;
    _ = try ctx.runPrefix(s, s, ptr, .{ .string = .{ .len = len, .out = &str } });
    return str;
}

fn metadataRow(ctx: *const Comptime, site: Program.StructFields.Declaration, id: u64) !Metadata {
    if (id >= ctx.metadata_rows.items.len) return error.TypeMismatch;
    const row = ctx.metadata_rows.items[id];
    if (!std.meta.eql(site, row.site)) return error.TypeMismatch;
    return row;
}

pub fn prefixMetadata(ctx: *Comptime, s: *Sema, value: ir.Ref, status: ir.Ref, site: Program.StructFields.Declaration) anyerror!?Metadata {
    var row: ?Metadata = null;
    _ = try ctx.runPrefix(s, s, value, .{ .metadata = .{ .status = status, .site = site, .out = &row } });
    return row;
}

fn readLabels(arena: Allocator, mem: *const memory.Memory, ptr: u64, len: usize) ![]const []const u8 {
    // Reification consumes bytes, not pointers. Computed labels may
    // still live in the interpreter's private storage.
    if (len > max_values / 16) return error.NoSpaceLeft;
    var remaining = max_values - len * 16;
    const labels = try arena.alloc([]const u8, len);
    for (labels, 0..) |*label, i| {
        const at = ptr + i * 16;
        const address = try mem.load(at, 8);
        const size = try mem.load(at + 8, 8);
        if (size > remaining) return error.NoSpaceLeft;
        remaining -= size;
        label.* = try readBytes(arena, mem, address, size);
    }
    return labels;
}

pub fn prefixLabels(ctx: *Comptime, s: *Sema, ptr: ir.Ref, len: ir.Ref) anyerror![]const []const u8 {
    var labels: []const []const u8 = undefined;
    _ = try ctx.runPrefix(s, s, ptr, .{ .labels = .{ .len = len, .out = &labels } });
    return labels;
}

/// These only grow while no probe runs.
pub fn cachedResults(ctx: *const Comptime) usize {
    return ctx.memo.count() + ctx.reified_enums.count() + ctx.frame_errors.count();
}

pub fn prefixSliceLen(ctx: *Comptime, s: *Sema, slot: ir.Ref) anyerror!u64 {
    return ctx.runPrefix(s, s, slot, .slice_len);
}

/// What an execution adds to the shared evaluation state. Run it again and
/// each addition would happen twice, or outlive a result that is not real.
const Speculation = struct {
    memo: usize,
    namespaces: usize,
    namespace_errors: usize,
    templates: usize,
    queries: usize,
    sites: usize,
    snapshots: usize,

    fn begin(ctx: *const Comptime) Speculation {
        return .{
            .memo = ctx.memo.count(),
            .namespaces = ctx.checked_namespaces.count(),
            .namespace_errors = if (ctx.namespace_errors) |batch| batch.entries.count() else 0,
            .templates = ctx.templates.items.len,
            .queries = ctx.queries.items.len,
            .sites = ctx.overflow_sites.items.len,
            .snapshots = ctx.snapshots.items.len,
        };
    }

    fn discard(saved: Speculation, ctx: *Comptime) void {
        ctx.memo.shrinkRetainingCapacity(saved.memo);
        ctx.checked_namespaces.shrinkRetainingCapacity(saved.namespaces);
        if (ctx.namespace_errors) |batch| batch.entries.shrinkRetainingCapacity(saved.namespace_errors);
        ctx.templates.shrinkRetainingCapacity(saved.templates);
        ctx.queries.shrinkRetainingCapacity(saved.queries);
        ctx.overflow_sites.shrinkRetainingCapacity(saved.sites);
        ctx.snapshots.shrinkRetainingCapacity(saved.snapshots);
    }
};

const Prefix = union(enum) {
    word,
    pair: struct { right: ir.Ref, out: *u64 },
    slice_len,
    labels: struct { len: ir.Ref, out: *[]const []const u8 },
    metadata: struct { status: ir.Ref, site: Program.StructFields.Declaration, out: *?Metadata },
    bytes: []u8,
    slice: struct { len: ir.Ref, bytes: *[]const u8 },
    string: struct { len: ir.Ref, out: *Program.Argument.String },
    record: *RecordOutput,
    rows: struct { len: ir.Ref, ty: *const Program.Record, out: *[]const RecordOutput, by_value: bool },
    table: struct { elem: Program.Element, len: usize, out: *constant_data.Table },
    finish_type,
};

fn runPrefix(ctx: *Comptime, parent: *Sema, s: *Sema, result: ir.Ref, mode: Prefix) anyerror!u64 {
    var values = s.values.items;
    if (values.len > max_values) return error.BudgetExceeded;
    if (!closedPrefix(s)) return error.RuntimeArgument;
    try ctx.budget.chargeLowering();
    var local: std.heap.ArenaAllocator = undefined;
    const arena = ctx.takeArena(&local);
    defer ctx.returnArena(arena, &local);
    const a = arena.allocator();
    // An indirect return parameter needs private output storage. A direct
    // record result already has an allocation in the prefix.
    if (s.return_ptr) |slot| if (values[slot].kind == .parameter) {
        const layout = (s.body_result orelse return error.RuntimeArgument).indirectLayout() orelse return error.RuntimeArgument;
        values = try a.dupe(ir.Value, values);
        values[slot].kind = .{ .alloc = .{ .size = layout.size, .alignment = layout.alignment } };
    };
    const blocks = try a.alloc(ir.Block, s.blocks.items.len + 1);
    @memcpy(blocks[0..s.blocks.items.len], s.blocks.items);
    // Only the appended return yields the requested word. An earlier
    // return bypasses the query, even when its result has the same width.
    for (blocks[0..s.blocks.items.len]) |*block| {
        if (block.exit == .ret) block.exit = .trap;
    }
    blocks[blocks.len - 1] = .{ .end = @intCast(values.len), .exit = .{ .ret = result } };
    const body: ir.Function = .{ .values = values, .arguments = s.arguments.items, .blocks = blocks, .result = values[result].width, .trace = s.trace };
    // Calls may fill the wrapper's factory caches, so lower in its arena.
    // Only execution storage is temporary. The full run owns the visits,
    // queued queries and branch charges; both runs spend lowering fuel.
    var graph: Graph = .{ .arena = s.arena, .mem = .initArena(a), .seals = .init(a), .file_initializer = null };
    graph.record_argument = mode == .record or mode == .rows or mode == .table;
    graph.mem.seals = &graph.seals;
    // A folded constructor has no later runtime execution. Commit its
    // dependencies and quota once, including work after the last probe.
    if (mode == .finish_type) {
        const wrapper = try graph.bind(s, body);
        const run = try execute(a, &graph, parent, wrapper, null);
        try parent.visit(graph.reached.items);
        return run.bits;
    }
    const branches = ctx.budget.branches;
    const effects: Speculation = .begin(ctx);
    if (s == parent) graph.prefix = s;
    const probing = ctx.probing;
    ctx.probing = true;
    defer {
        ctx.probing = probing;
        effects.discard(ctx);
    }
    const wrapper = try graph.bind(s, body);
    const run = try execute(a, &graph, parent, wrapper, null);
    if (mode == .pair) mode.pair.out.* = run.slots[mode.pair.right];
    // The pointer belongs to this execution. Copy before the arena is released.
    if (mode == .bytes) try readInto(&graph.mem, run.bits, mode.bytes);
    if (mode == .labels) mode.labels.out.* = try readLabels(s.arena, &graph.mem, run.bits, run.slots[mode.labels.len]);
    if (mode == .metadata and try graph.mem.load(run.slots[mode.metadata.status], 1) == 0) {
        mode.metadata.out.* = try ctx.metadataRow(mode.metadata.site, run.bits);
    }
    if (mode == .string) {
        const len = run.slots[mode.string.len];
        if (len > max_values) return error.NoSpaceLeft;
        mode.string.out.* = try graph.freezeString(s.arena, run.bits, len);
    }
    if (mode == .slice) {
        const len = run.slots[mode.slice.len];
        if (len > max_values) return error.NoSpaceLeft;
        if (len != 0 and !graph.mem.immutableBacking(run.bits)) return error.RuntimeArgument;
        mode.slice.bytes.* = try readBytes(s.symbols, &graph.mem, run.bits, len);
    }
    if (mode == .record) try mode.record.read(s.arena, parent, &graph, run.bits);
    if (mode == .table) {
        const table = mode.table;
        table.out.* = switch (table.elem) {
            .record => |ty| try graph.freezeRows(parent, run.bits, ty, table.len),
            .slice => graph.freezeSlices(parent, run.bits, table.elem, table.len) catch |err|
                return if (err == error.UnsupportedBody) error.RuntimeArgument else err,
            else => unreachable,
        };
    }
    if (mode == .rows) {
        const rows = mode.rows;
        const len = run.slots[rows.len];
        if (len > max_values / @max(1, rows.ty.fields.len)) return error.NoSpaceLeft;
        if (!rows.by_value and len != 0 and !graph.mem.immutableBacking(run.bits)) return error.RuntimeArgument;
        const outputs = try s.arena.alloc(RecordOutput, len);
        for (outputs, 0..) |*out, i| {
            out.* = .{ .ty = rows.ty, .words = .empty };
            try out.read(s.arena, parent, &graph, run.bits + i * rows.ty.layout.size);
        }
        rows.out.* = outputs;
    }
    const bits = if (mode == .slice_len) try graph.mem.load(run.bits + 8, 8) else run.bits;
    // Keep the active quota on failure for the diagnostic.
    ctx.budget.restorePrefix(branches);
    return bits;
}

/// Lower loops for the interpreter first. When a live call inside one needs
/// a comptime argument, evaluate again with that loop expanded. Lowering only
/// resolves the calls it reaches, so a dead call never selects a loop.
///
/// Each failure finds one loop. Expanding every known loop in full each time
/// would cost the square of their number, so trial passes expand only a first
/// iteration to find the rest. Nothing but the choice of loops survives a trial.
pub fn evaluate(ctx: *Comptime, parent: *Sema, owner: Files.Decl, root: Inst.Index, request: Request) anyerror!Value {
    const enclosing = ctx.loops.items.len;
    const failure = .{ parent.diagnostic, parent.failed_decl, parent.failed_expr, parent.failed_stmt, parent.reason, parent.location, parent.error_file };
    const budget = ctx.budget;
    const effects: Speculation = .begin(ctx);
    const log = ctx.log.mark();
    const exports = if (ctx.function_exports) |list| list.items.len else 0;
    const visits = parent.evaluations.items.len;
    const enclosing_trial = ctx.trial;
    defer ctx.trial = enclosing_trial;
    ctx.trial = null;
    var several = false;
    while (true) {
        ctx.unroll_request = null;
        return ctx.evaluateOnce(parent, owner, root, request) catch |err| {
            if (err == error.OutOfMemory) return err;
            // An enclosing evaluation owns the loops around this expression.
            const found = err == error.RuntimeArgument and ctx.unroll_request != null and ctx.unroll_request.?.depth > enclosing and
                !(try ctx.unrolled.getOrPut(ctx.scratch, ctx.unroll_request.?.key)).found_existing;
            if (!found and ctx.trial == null) return err;
            // One loop is common. Look for more only once a second one appears.
            ctx.trial = if (found and several) ctx.depth + 1 else null;
            several = several or found;
            parent.diagnostic, parent.failed_decl, parent.failed_expr, parent.failed_stmt, parent.reason, parent.location, parent.error_file = failure;
            ctx.budget = budget;
            effects.discard(ctx);
            ctx.log.rewind(log);
            if (ctx.function_exports) |*list| list.shrinkRetainingCapacity(exports);
            parent.evaluations.shrinkRetainingCapacity(visits);
            continue;
        };
    }
}

/// Whether this evaluation only looks for loops to expand.
pub fn trying(ctx: *const Comptime) bool {
    return ctx.trial == ctx.depth;
}

fn evaluateOnce(ctx: *Comptime, parent: *Sema, owner: Files.Decl, root: Inst.Index, request: Request) anyerror!Value {
    // Nested explicit expressions recurse through Sema. Ordinary recursion
    // uses the interpreter's bounded frame stack instead of the host stack.
    if (ctx.depth == ctx.active_receivers.len) return error.DepthExceeded;
    // Only file constants have one value across all invocations. A local
    // initializer may legitimately run again with different arguments.
    const receiver = if (request == .record and !request.record.local)
        &owner.file.program.zir.instructions.items(.data)[@backingInt(root)]
    else
        null;
    if (receiver != null and std.mem.findScalar(?*const Inst.Data, ctx.active_receivers[0..ctx.depth], receiver) != null) return error.DependencyLoop;
    ctx.active_receivers[ctx.depth] = receiver;
    ctx.depth += 1;
    defer ctx.depth -= 1;
    const mark = ctx.overflow_sites.items.len;
    defer ctx.overflow_sites.shrinkRetainingCapacity(mark);
    // A reified name can need separate graphs for its length and bytes.
    // Only their frozen results survive in the unrolled label producer.
    var frame: ?*Sema = parent;
    while (frame) |f| : (frame = f.inline_parent) if (f.reifying_names) break;
    // A top-level signature dimension likewise keeps only the computed integer.
    const dimension = ctx.depth == 1 and request == .expression and request.expression.dimensions != null;
    const saved_graph = if (frame != null or dimension) try ctx.budget.beginTemporaryExpression() else null;
    defer if (saved_graph) |graph| {
        ctx.budget.graph = graph;
    };
    var local: std.heap.ArenaAllocator = undefined;
    const arena = ctx.takeArena(&local);
    defer ctx.returnArena(arena, &local);
    // Even beyond the queue's spare depth, sibling probes can reuse one
    // empty arena for the lifetime of this evaluation. Restore the original
    // slice before returning our own arena to it.
    const spares = ctx.spares;
    var child = [_]std.heap.ArenaAllocator{.init(ctx.gpa)};
    if (spares.len == 0) ctx.spares = &child;
    defer {
        ctx.spares = spares;
        child[0].deinit();
    }
    const a = arena.allocator();
    const outer_snapshots = ctx.snapshots;
    ctx.snapshots = .empty;
    defer ctx.snapshots = outer_snapshots;
    // An inline wrapper borrows the caller's factory identity. Layouts it
    // discovers belong to this graph, including on a failed evaluation.
    const factory = if (owner.enclosing) |e| e.factory else null;
    const saved = if (factory) |f| f.* else null;
    // A copied method scope can still share the original record. Pointer
    // defaults resolve nested declarations through that record's factory.
    const layout = if (factory) |f| if (f.record) |r| r.factory else null else null;
    const borrowed = if (layout != factory) layout else null;
    const members = if (borrowed) |f| f.members else null;
    if (borrowed) |f| f.members = .empty;
    defer if (borrowed) |f| {
        f.members = members.?;
    };
    if (factory) |f| f.members = .empty;
    defer if (factory) |f| {
        f.* = saved.?;
    };
    var graph: Graph = .{ .arena = a, .mem = .initArena(a), .seals = .init(a), .file_initializer = if (receiver != null) .{ .path = owner.file.path, .root = root } else null };
    graph.mem.seals = &graph.seals;
    const requirement: Requirement = .{ .owner = &owner, .node = if (request == .expression) request.expression.node else owner.decl.src_node };
    const wrapper = graph.lower(parent, owner, .{ .wrapper = .{ .root = root, .request = request } }) catch |err| {
        if (err == error.RuntimeArgument and parent.diagnostic != null and parent.diagnostic.?.notes.len == 0) try parent.comptimeReason(owner, requirement.node);
        return err;
    };
    const run = try execute(a, &graph, parent, wrapper, requirement);
    // Callee bodies are lowered as they run, so only now is every loop known.
    if (ctx.trying()) return error.TrialFinished;
    graph.record_argument = request == .record and request.record.argument;
    return finish(ctx, parent, &graph, run.bits, run.slots);
}

// Only memoize a wrapper's final call. The specialization owns comptime
// strings and tuple literals. Include the remaining tuple inputs in the key.
// An indirect record result has one extra, fresh destination address.
const Memo = struct {
    bits: u64,
    words: ?[]const RecordOutput.Word,
    branches: u32,

    const Pending = struct { key: []const u8, spent: u32, log: usize };

    fn key(a: Allocator, parent: *Sema, decl: Files.Decl, args: []const u64, record: bool, graph: *const Graph) !?[]const u8 {
        if (decl.instance.len == 0) return null;
        var n: usize = 0;
        var literal: []const u8 = &.{};
        for (decl.instance) |arg| switch (arg) {
            .string => {},
            .tuple => |fields| for (fields) |field| switch (field) {
                .literal, .constant, .void_value => {}, // The symbol spells these values.
                .runtime => |ty| if (ty == .integer and ty.integer.bits() <= 64) {
                    n += 1;
                } else return null,
                .array_ptr => |array| {
                    // Virtual addresses repeat across graphs. In these output
                    // modes strings holds immutable literals, not table views.
                    if (graph.outputs.result != .direct and graph.outputs.result != .array) return null;
                    if (literal.len != 0 or n >= args.len) return null;
                    if (array.mode != .read_only or array.sentinel != 0 or array.ty.elem != .integer or array.ty.elem.integer != ir.Width.byte.integer()) return null;
                    literal = graph.strings.get(args[n]) orelse return null;
                    // Bound the extra storage to 4 MiB across 1024 memo entries.
                    if (literal.len != @as(usize, array.ty.len) + 1 or literal.len > 4096) return null;
                    n += 1;
                },
                else => return null,
            },
            else => return null,
        };
        if (args.len != n + @as(usize, @intFromBool(record))) return null;
        const words = std.mem.sliceAsBytes(args[0..n]);
        const ctx = parent.evaluation;
        // Inline expansions can assign the same symbol to different local
        // declarations or captures. Their stack addresses are reused too.
        const scope = if (decl.enclosing != null and decl.enclosing.?.source != null) blk: {
            if (parent.memo_scope == 0) {
                parent.memo_scope = ctx.next_scope;
                ctx.next_scope += 1;
            }
            break :blk parent.memo_scope;
        } else 0;
        // A quota increase that was a no-op here may matter in another declaration.
        const bytes = try a.print("{s}{d}:{d}:{s}{s}{s}", .{ std.mem.asBytes(&ctx.budget.branches.quota), scope, decl.symbol.len, decl.symbol, words, literal });
        return bytes;
    }

    fn copyWords(a: Allocator, source: []const RecordOutput.Word) ![]RecordOutput.Word {
        const words = try a.dupe(RecordOutput.Word, source);
        for (words) |*w| if (w.bytes) |bytes| {
            w.bytes = try a.dupe(u8, bytes);
        };
        return words;
    }

    fn save(ctx: *Comptime, pending: Pending, bits: u64, result: Result) !void {
        if (pending.log != ctx.log.text.items.len) return;
        var words: ?[]RecordOutput.Word = null;
        if (result == .record) {
            const out = result.record;
            if (out.storage != null or out.contains_loans) return;
            for (out.words.items) |w| if (w.global != null or w.interior != null or w.source != null) return;
            words = try copyWords(ctx.scratch, out.words.items);
        }
        // At the final quota every raise in the call is a no-op. Reuse only
        // there, charging the work independently of any increase in allowance.
        const branches = ctx.budget.branches;
        const saved = try ctx.scratch.dupe(u8, pending.key);
        @memcpy(saved[0..@sizeOf(u32)], std.mem.asBytes(&branches.quota));
        try ctx.memo.put(ctx.scratch, saved, .{ .bits = if (words == null) bits else 0, .words = words, .branches = branches.quota - branches.left - pending.spent });
    }
};

// A completed label producer spends the caller's quota and can populate
// its call memo. Retain immutable payloads, never the graph or its frames.
pub const Labels = struct {
    names: []const []const u8,
    before: comptime_budget.Budget,
    after: comptime_budget.Budget,
    queries: []const Files.Decl,
    memo: std.array_hash_map.String(Memo),

    pub fn freeze(snapshot: *const Labels, a: Allocator) !*const Labels {
        const copy = try a.dupe([]const u8, snapshot.names);
        for (copy) |*name| name.* = try a.dupe(u8, name.*);
        var memo = try snapshot.memo.clone(a);
        for (memo.keys(), memo.values()) |*key, *value| {
            key.* = try a.dupe(u8, key.*);
            if (value.words) |words| value.words = try Memo.copyWords(a, words);
        }
        // demand already copied query symbols and arguments into the snapshot.
        const saved = try a.create(Labels);
        saved.* = .{ .names = copy, .before = snapshot.before, .after = snapshot.after, .queries = try a.dupe(Files.Decl, snapshot.queries), .memo = memo };
        return saved;
    }

    pub fn restore(saved: *const Labels, ctx: *Comptime) !void {
        assert(ctx.memo.count() == 0);
        assert(ctx.queries.items.len == 0);
        ctx.memo = try saved.memo.clone(ctx.scratch);
        try ctx.queries.appendSlice(ctx.scratch, saved.queries);
        ctx.budget = saved.after;
    }
};

fn execute(a: Allocator, graph: *Graph, parent: *Sema, wrapper: ir.Program.Definition, requirement: ?Requirement) anyerror!struct { bits: u64, slots: []const u64 } {
    const ctx = parent.evaluation;
    const frames = try a.alloc(ir.Frame, 4);
    const scratch = try a.alloc(u64, @min(max_values, @max(64, wrapper.body.values.len + ir.max_arguments)));
    // Keep the forward-work limit independent of the source quota. Cap
    // branch-paid entries too, even for @setEvalBranchQuota(maxInt(u32)).
    const budget: ir.Budget = .{ .blocks = 1 << 20, .branch_blocks = 32768, .branches = &ctx.budget.branches };
    var machine = try ir.Machine.init(0, wrapper.body, wrapper.data, &.{}, frames, scratch, budget, &graph.mem);
    var fold: ir.Machine.Fold = .{ .arena = a };
    machine.fold = &fold;
    const bits = while (true) switch (machine.step() catch |err| {
        const frame = machine.frames[machine.depth - 1];
        const slots = machine.scratch[machine.used - frame.body.values.len .. machine.used];
        if (frame.overflow_site != 0) {
            const site = ctx.overflow_sites.items[frame.overflow_site - 1];
            if (err == error.Overflow)
                try site.report(parent, slots[site.lhs], slots[site.rhs])
            else
                parent.reportDivision(site.file, site.node, err);
            try graph.callNotes(parent, machine.frames[0 .. machine.depth - 1], null);
            return err;
        }
        if (err == error.RuntimeArgument) if (frame.failed_store) |store| {
            if (graph.instructionSite(frame, store)) |site| {
                try parent.runtimeStore(site);
                try graph.callNotes(parent, machine.frames[0 .. machine.depth - 1], requirement);
            }
        };
        if (frame.failed_load) |load| {
            const exit = frame.body.blocks[frame.block].exit;
            if (exit == .branch) if (graph.failures.get(&frame.body.blocks[exit.branch.yes])) |failure| {
                if (failure.message == .sentinel and failure.message.sentinel.load == load) {
                    parent.diagnostic = try failure.message.sentinel.failedLoad(parent, slots, err);
                    if (parent.diagnostic != null) try graph.callNotes(parent, machine.frames[0 .. machine.depth - 1], null);
                }
            };
        }
        if (err == error.ReachedUnreachable) {
            if (requirement == null and machine.depth == 1 and parent.blocks.items[frame.block].exit == .ret) return error.RuntimeArgument;
            if (graph.failures.get(&frame.body.blocks[frame.block])) |failure| {
                var diagnostic = failure.diagnostic;
                const message: ?[]const u8 = switch (failure.message) {
                    .reached, .assembly => null,
                    .array_length => |length| {
                        const mismatch = parent.arrayLengthMismatch(length.site, length.elem, length.expected, slots[length.actual]);
                        if (mismatch == error.TypeMismatch) try graph.callNotes(parent, machine.frames[0 .. machine.depth - 1], null);
                        return mismatch;
                    },
                    .invalid_error_code => |code| blk: {
                        diagnostic.reason = .{ .lowering = try ctx.scratch.print("integer value '{d}' represents no error", .{slots[code]}) };
                        break :blk null;
                    },
                    .unexpected_error => |caught| blk: {
                        if (caught.payload) |codes| {
                            const status = slots[caught.status];
                            const name = try statusName(caught.errors, status) orelse codes.names.keys()[status - 1];
                            diagnostic.reason = .{ .lowering = try ctx.scratch.print("attempt to unwrap error: {s}", .{name}) };
                            break :blk null;
                        }
                        const actual = try statusName(caught.errors, slots[caught.status]) orelse
                            try graph.caughtName(&fold, &frame.body.values[caught.status]) orelse break :blk null;
                        diagnostic.reason = .{ .lowering = try ctx.scratch.print("caught unexpected error '{s}'", .{actual}) };
                        diagnostic.notes = try graph.returnNotes(&fold, &diagnostic, ctx.scratch);
                        break :blk null;
                    },
                    .sentinel => |access| blk: {
                        diagnostic = try access.report(parent, slots[access.actual]);
                        break :blk null;
                    },
                    .union_access => |access| blk: {
                        try access.report(parent, &diagnostic, slots[access.tag]);
                        break :blk null;
                    },
                    .store => {
                        parent.diagnostic = diagnostic;
                        try graph.callNotes(parent, machine.frames[0 .. machine.depth - 1], null);
                        return error.ComptimeStore;
                    },
                    .literal => diagnostic.reason.lowering,
                    .invalid_type => return error.TypeMismatch,
                    .computed => "reached @compileError (computed message unsupported)",
                    .capture => |capture| capture.names.names.keys()[slots[capture.ref] - 1],
                    .bytes => |parts| blk: {
                        var text: std.ArrayList(u8) = .empty;
                        for (parts) |part| {
                            const bytes = try readBytes(ctx.scratch, &graph.mem, slots[part.ptr], slots[part.len]);
                            try text.appendSlice(ctx.scratch, bytes);
                        }
                        break :blk text.items;
                    },
                };
                parent.diagnostic = diagnostic;
                if (message) |text| {
                    parent.diagnostic.?.reason = .{ .lowering = text };
                    return error.ComptimeError;
                }
                try graph.callNotes(parent, machine.frames[0 .. machine.depth - 1], if (failure.message == .assembly) requirement else null);
            }
        }
        return err;
    }) {
        .done => |value| break value,
        .call => |call| {
            const caller = if (call.caller == 0) wrapper else graph.instances.values()[call.caller - 1].definition;
            const target = if (call.target) |token| blk: {
                const index: ir.Ref = @truncate(token);
                if (token != ir.Program.functionToken(index) or index >= graph.decls.count()) {
                    if (graph.instructionSite(machine.frames[machine.depth - 1], call.site)) |site| {
                        const tree = &site.file.program.tree;
                        var buf: [1]Node = undefined;
                        var builtin_buf: [2]Node = undefined;
                        const callee = if (tree.fullCall(&buf, site.node)) |expr| expr.ast.fn_expr else tree.builtinCallParams(&builtin_buf, site.node).?[1];
                        parent.report(site.file, tree.nodeToSpan(callee), .{ .lowering = "unable to resolve comptime value" });
                        try graph.callNotes(parent, machine.frames[0 .. machine.depth - 1], requirement);
                    }
                    return error.RuntimeArgument;
                }
                break :blk index;
            } else try caller.target(call.site);
            const bound = graph.decls.values()[target];
            if (bound == null or bound.?.decl.linkage == .@"extern") {
                if (graph.instructionSite(machine.frames[machine.depth - 1], call.site)) |site| {
                    parent.diagnostic = Sema.sourceDiagnostic(site.file, site.file.program.tree.nodeToSpan(site.node), .{ .lowering = "comptime call of extern function" });
                    try graph.callNotes(parent, machine.frames[0 .. machine.depth - 1], requirement);
                }
                return error.ComptimeExtern;
            }
            const decl = bound.?;
            if (call.caller == 0 and call.target == null and graph.outputs.receiver == null) memo: {
                const body = wrapper.body;
                const exit = body.blocks[0].exit;
                const final = requirement != null and body.blocks.len == 1 and call.site + 1 == body.values.len and exit == .ret and exit.ret == call.site;
                const record = final and graph.outputs.result == .record;
                const key = try Memo.key(a, parent, decl, call.arguments, record, graph) orelse break :memo;
                defer if (!final) a.free(key);
                if (ctx.memo.get(key)) |hit| {
                    // The machine has already charged the call. Run normally
                    // near exhaustion to diagnose the exact failing branch.
                    if ((hit.words != null) != record or hit.branches > ctx.budget.branches.left) break :memo;
                    ctx.budget.branches.spend(hit.branches);
                    if (!record) {
                        try machine.returnWord(hit.bits);
                        continue;
                    }
                    graph.memo_words = hit.words;
                    return .{ .bits = hit.bits, .slots = machine.scratch };
                }
                if (!final or ctx.memo.count() >= 1024) break :memo;
                const output = graph.outputs.result;
                if (!record and (output != .direct or output.direct != .word or output.direct.word != .scalar or output.direct.word.scalar != .integer)) break :memo;
                graph.pending = .{ .key = key, .spent = ctx.budget.branches.quota - ctx.budget.branches.left, .log = ctx.log.text.items.len };
            }
            const shared = graph.shared.getPtr(target);
            const words = if (shared) |entry| entry.key(call.arguments) else call.arguments;
            const slot = try graph.instances.getOrPut(a, .{ .target = target, .words = words });
            if (!slot.found_existing) {
                // The machine reuses its argument staging area on resume.
                slot.key_ptr.words = try a.dupe(u64, call.arguments);
                var observed: Inputs.Slots = .empty;
                var inputs: Inputs = .{ .words = call.arguments, .strings = &graph.strings, .observed = &observed };
                // A loop can pass a different subslice on every iteration.
                // After the first mismatch lower a length-independent body.
                var lengths: Inputs.Slots = .empty;
                var scalars: Inputs.Slots = .empty;
                if (graph.prefix != null) inputs.scalars = &scalars;
                if (shared == null) inputs.slice_lengths = &lengths;
                if (shared) |entry| if (entry.probe) {
                    entry.probe = false;
                    inputs.keep_integers = try graph.canShare(parent, decl, inputs);
                };
                const lowered = graph.lower(parent, decl, .{ .arguments = inputs }) catch |err| {
                    // A known tag or a nested evaluation can fail while
                    // lowering the callee, before its frame exists.
                    switch (err) {
                        error.RuntimeArgument => try graph.callNotes(parent, machine.frames[0..machine.depth], requirement),
                        error.ReachedUnreachable,
                        error.ComptimeExtern,
                        error.InactiveUnionField,
                        error.MissingMember,
                        error.ArrayLengthMismatch,
                        error.Overflow,
                        error.DivisionByZero,
                        error.UnexpectedRemainder,
                        => try graph.callNotes(parent, machine.frames[0..machine.depth], null),
                        else => {},
                    }
                    return err;
                };
                slot.value_ptr.* = try ir.Machine.Callee.prepare(lowered);
                if (words.len != 0 and (shared == null or observed.count() == 0)) try graph.shared.put(a, target, .{
                    .words = slot.key_ptr.words,
                    .observed = observed,
                    .probe = observed.count() != 0 and Graph.arithmetic(lowered.body),
                });
            }
            const def = slot.value_ptr.*;
            // Keep room for the next suspension's staged arguments. No
            // frame holds a pointer into either workspace across a call.
            if (machine.depth + 1 == machine.frames.len and machine.frames.len < 1024)
                machine.frames = try a.realloc(machine.frames, machine.frames.len * 2);
            const needed = @min(max_values, machine.used + def.definition.body.values.len + ir.max_arguments);
            if (needed > machine.scratch.len)
                machine.scratch = try a.realloc(machine.scratch, @min(max_values, @max(needed, machine.scratch.len * 2)));
            try machine.enterPrepared(@intCast(slot.index + 1), def);
        },
    };
    return .{ .bits = bits, .slots = machine.scratch };
}

fn statusName(errors: ?Program.ErrorSet, status: u64) !?[]const u8 {
    const set = errors orelse return null;
    for (set.members) |name| if (try set.status(name) == status) return name;
    return null;
}

fn finish(ctx: *Comptime, parent: *Sema, graph: *Graph, bits: u64, slots: []const u64) !Value {
    const a = graph.arena;
    // Qualified namespace names can belong to the evaluation arena.
    const reached = try parent.arena.dupe(Files.Namespace, graph.reached.items);
    for (reached) |*ns| if (ns.name) |name| {
        ns.name = try parent.arena.dupe(u8, name);
    };
    // Even an empty evaluation prevents replay without re-evaluating it.
    try parent.visit(reached);
    // Freeze the wrapper's result before committing any scalar writes.
    var global: ?*const Sema.Binding = null;
    var source: ?Source = null;
    switch (graph.outputs.result) {
        inline .table_slice, .enum_slice => |slice| source = try graph.sliceSource(parent, bits, try graph.mem.load(slots[slice.len], 8) == 0),
        .string => |slot| source = try graph.sliceSource(parent, bits, try graph.mem.load(slots[slot], 8) == 0),
        else => {},
    }
    const result: Result = result: switch (graph.outputs.result) {
        .integer_literal => |ty| .{ .literal = .{ .small = Sema.decode(ty, bits) } },
        .direct => |ty| blk: {
            if (ty == .word) switch (ty.word) {
                .single, .optional_single, .descriptor_ptr, .slice, .optional_slice => {
                    if (bits != 0) global = try graph.freezePointer(parent, bits, ty.word);
                },
                else => {},
            };
            break :blk ty;
        },
        .words => |ty| .{ .words = .{ .ty = ty, .bytes = try readBytes(parent.symbols, &graph.mem, bits, Program.wordBytes(ty)) } },
        .labels => |len| .{ .labels = try readLabels(parent.arena, &graph.mem, bits, len) },
        .table_slice => |slice| blk: {
            const len = try graph.mem.load(slots[slice.len], 8);
            if (slice.elem != .record and len > max_values / 8) return error.NoSpaceLeft;
            var start: u32 = 0;
            const table = switch (slice.elem) {
                .record, .scalar => view: {
                    const table, start = try graph.freezeView(parent, bits, len, slice.elem);
                    break :view table;
                },
                .named_address => try graph.freezeNamedSlice(parent, bits, len, slice.elem),
                .slice => try graph.freezeSlices(parent, bits, slice.elem, len),
                else => unreachable,
            };
            break :blk .{ .table_slice = .{ .elem = slice.elem, .len = len, .table = table, .start = start } };
        },
        .enum_slice => |slice| blk: {
            const len = try graph.mem.load(slots[slice.len], 8);
            const stride = (Program.Element{ .enumeration = slice.ty }).layout().size;
            if (len > max_values / @max(1, stride)) return error.NoSpaceLeft;
            break :blk .{ .enum_slice = .{ .ty = slice.ty, .len = len, .bytes = try readBytes(parent.symbols, &graph.mem, bits, len * stride) } };
        },
        .string => |slot| if (source == null) .{ .string = try graph.freezeString(parent.arena, bits, try graph.mem.load(slots[slot], 8)) } else continue :result .{ .byte_copy = slot },
        .byte_copy => |slot| blk: {
            const len = try graph.mem.load(slots[slot], 8);
            if (len > max_values) return error.NoSpaceLeft;
            break :blk .{ .string = .whole(try readBytes(parent.arena, &graph.mem, bits, len)) };
        },
        .optional_bytes => |slot| blk: {
            if (bits == 0) break :blk .{ .optional_bytes = null };
            const len = try graph.mem.load(slots[slot], 8);
            if (len > max_values) return error.NoSpaceLeft;
            break :blk .{ .optional_bytes = try readBytes(parent.arena, &graph.mem, bits, len) };
        },
        .integer_lanes => |v| blk: {
            const values = try parent.arena.alloc(Literal, v.refs.len);
            for (values, v.refs) |*value, ref| value.* = Sema.decode(v.lane, slots[ref]);
            break :blk .{ .vector = .{ .words = .{ .lane = v.lane, .values = values } } };
        },
        .vector => |v| blk: {
            // Only the numbers escape. Each addressable slot has padding
            // beyond the logical lane bits, including for extended floats.
            const stride = v.lane.child().indirectStride();
            const ty = if (v.lane == .layout_int) v.lane.layout_int else try Int.init(.unsigned, try v.lane.bits());
            const bytes = try readBytes(a, &graph.mem, bits, v.len * stride);
            const lanes = try parent.arena.alloc(Number, v.len);
            for (lanes, 0..) |*lane, j| lane.* = try Number.fromSlot(parent.arena, bytes[j * stride ..][0..stride], ty);
            break :blk .{ .vector = .{ .numbers = .{ .ty = v, .lanes = lanes } } };
        },
        .extended => |x| blk: {
            const raw = @as(u128, slots[x.hi]) << 64 | bits;
            break :blk .{ .extended_float = .fromBits(x.ty, raw) };
        },
        .optional_type => |status| blk: {
            if (try graph.mem.load(slots[status], 1) != 0) break :blk .{ .optional_type = null };
            if (bits >= ctx.type_ids.count()) return error.TypeMismatch;
            break :blk .{ .optional_type = ctx.type_ids.keys()[bits] };
        },
        .optional_metadata => |m| blk: {
            if (try graph.mem.load(slots[m.status], 1) != 0) break :blk .{ .optional_metadata = null };
            break :blk .{ .optional_metadata = try ctx.metadataRow(m.site, bits) };
        },
        .wide => |w| blk: {
            const absent = try graph.mem.load(slots[w.status], 1) != 0;
            break :blk .{ .optional_int = .{ .ty = w.ty, .bits = if (absent) null else bits } };
        },
        .array => |arr| blk: {
            const bytes = try parent.symbols.alloc(?u8, arr.size);
            if (bytes.len != 0) try graph.mem.snapshot(bits, bytes);
            const elem: Program.Element = switch (arr.elem) {
                .enumeration => |ty| .{ .enumeration = try parent.resultEnum(ty) },
                else => arr.elem,
            };
            break :blk .{ .array = .{ .elem = elem, .len = arr.len, .sentinel = arr.sentinel, .bytes = bytes } };
        },
        .records => |arr| blk: {
            const count = @divExact(arr.size, arr.ty.layout.size);
            if (count == 0) break :blk .{ .records = .literal(.{ .record = arr.ty }, &.{}, null) };
            const table = try parent.symbols.create(constant_data.Table);
            table.* = try graph.freezeRows(parent, bits, arr.ty, count);
            break :blk .{ .records = .{ .elem = .{ .record = arr.ty }, .storage = .{ .frozen = .{ .table = table, .count = count } }, .sentinel = null } };
        },
        .slices => |rows| blk: {
            const table = try parent.symbols.create(constant_data.Table);
            table.* = try graph.freezeSlices(parent, bits, rows.elem, rows.len);
            var elem = rows.elem;
            if (elem.slice.child == .enumeration) elem.slice.child.enumeration = try parent.resultEnum(elem.slice.child.enumeration);
            break :blk .{ .records = .{ .elem = elem, .storage = .{ .frozen = .{ .table = table, .count = rows.len } }, .sentinel = null } };
        },
        .extern_union => |u| .{ .extern_union = .{ .owner = u.owner, .bytes = try readBytes(parent.symbols, &graph.mem, bits, u.size) } },
        .aggregate => |out| blk: {
            // Only the wrapper owns the IR references. Freeze its computed
            // fields alongside the literals in the caller's type storage.
            const fields = try ctx.scratch.dupe(Program.TupleField, out.shape.fields);
            var remaining: usize = max_values;
            for (fields, out.refs) |*field, ref| if (ref) |slot| {
                const word = slots[slot];
                field.fixed = switch (field.ty) {
                    .array => |arr| array: {
                        const size = (try arr.ty.elem.layout().array(arr.ty.len)).size;
                        if (size > remaining) return error.NoSpaceLeft;
                        remaining -= size;
                        break :array .{ .bytes = try readBytes(parent.symbols, &graph.mem, word, size) };
                    },
                    .layout_int => |int| .{ .bytes = try readBytes(parent.symbols, &graph.mem, word, Program.wordBytes(int)) },
                    .vector => |v| vector: {
                        const stride = if (v.indirect()) v.lane.child().indirectStride() else (try v.storageLane()).layout().size;
                        break :vector .{ .bytes = try readBytes(parent.symbols, &graph.mem, word, v.len * stride) };
                    },
                    else => .{ .bits = word },
                };
            };
            var shape = out.shape;
            shape.fields = fields;
            break :blk .{ .aggregate = shape };
        },
        .record => |ty| blk: {
            // Optional record calls return a null address for an absent payload.
            if (graph.outputs.unwrap_record and bits == 0) break :blk .null_value;
            const out = try parent.arena.create(RecordOutput);
            out.* = .{ .ty = ty, .words = .empty };
            if (graph.memo_words) |words| try out.words.appendSlice(parent.arena, words) else try out.read(parent.arena, parent, graph, bits);
            break :blk .{ .record = out };
        },
    };
    if (graph.pending) |pending| try Memo.save(ctx, pending, bits, result);
    // Snapshot holes without reading them and publish only after every copy succeeds.
    for (graph.outputs.arrays.items) |array| try graph.mem.snapshot(slots[array.ptr], array.bytes);
    if (graph.outputs.receiver) |r| {
        // Stage writeback in scratch. Keep only changed bytes in the caller:
        // an iterator often retains its entire input across every poll.
        var next: RecordOutput = .{ .ty = r.state.ty, .words = .empty };
        try next.read(a, parent, graph, slots[r.ptr]);
        if (next.storage != null or next.words.items.len != r.state.words.items.len) return error.UnsupportedBody;
        for (r.state.words.items, next.words.items) |old, *word| {
            if (old.offset != word.offset or old.width != word.width) return error.UnsupportedBody;
            const bytes = word.bytes orelse continue;
            word.bytes = if (old.bytes != null and std.mem.eql(u8, old.bytes.?, bytes)) old.bytes else try parent.arena.dupe(u8, bytes);
        }
        // Existing field aliases point into this array.
        @memcpy(r.state.words.items, next.words.items);
    }
    for (graph.outputs.arrays.items) |array| array.cell.contents = .{ .evaluated = array.bytes };
    return .{
        .result = result,
        .bits = if (graph.outputs.result == .direct and global == null) bits else 0,
        .global = global,
        .returned = graph.outputs.returned,
        .payload_enum = graph.outputs.payload_enum,
        .source = source,
    };
}

// One literal run per wrapper. A rewind can replace bindings in place, so
// match the ordered bytes, not the backing pointers or an instruction count.
pub const PrefixStrings = struct {
    image: memory.Memory.Inputs,
    index: std.AutoHashMapUnmanaged(u64, []const u8),
    addresses: []const u64,
    strings: []const []const u8,

    fn literal(b: *const Sema.Binding) ?[]const u8 {
        if (b.dependency.target != null or b.dependency.kind != .string) return null;
        const str = b.dependency.kind.string;
        return if (str == .literal) str.literal else null;
    }

    fn bind(g: *Graph, s: *Sema, bindings: []const Sema.Binding, data: []u64) !usize {
        if (s.prefix_strings) |saved| {
            if (bindings.len < saved.strings.len) return 0;
            for (saved.strings, bindings[0..saved.strings.len]) |bytes, *b| {
                if (!std.mem.eql(u8, bytes, literal(b) orelse return 0)) return 0;
            }
            if (!try saved.image.restore(&g.mem)) return 0;
            @memcpy(data[0..saved.addresses.len], saved.addresses);
            g.strings = saved.index;
        } else {
            var count: usize = 0;
            var remaining: usize = 65536;
            for (bindings[0..@min(bindings.len, 4096)]) |*b| {
                const bytes = literal(b) orelse break;
                if (bytes.len >= remaining) break;
                remaining -= bytes.len + 1;
                count += 1;
            }
            if (count < 64) return 0;
            const start = g.mem.used;
            const a = s.arena;
            const strings = try a.alloc([]const u8, count);
            try g.strings.ensureTotalCapacity(a, @intCast(count));
            for (bindings[0..count], strings, data[0..count]) |*b, *str, *ptr| {
                const bytes = try b.dependency.kind.string.terminated(a);
                str.* = bytes;
                const input = bytes[0 .. bytes.len + 1];
                ptr.* = try g.mem.input(input, 1);
                g.strings.putAssumeCapacityNoClobber(ptr.*, input);
            }
            const saved = try a.create(PrefixStrings);
            saved.* = .{ .image = try .save(&g.mem, a, start), .strings = strings, .addresses = try a.dupe(u64, data[0..count]), .index = g.strings };
            s.prefix_strings = saved;
        }
        g.borrowed_strings = true;
        return g.strings.count();
    }
};

// Sibling prefix probes share the wrapper arena, never virtual memory.
// Keep one leaf for the first call (length guards enabled) and one for
// the general lowering after a mismatch. Never save a pointer argument.
pub const PrefixLeaf = struct {
    quota: u32,
    branches: u32,
    observed: Inputs.Slots,
    words: []const u64,
    body: ir.Function,
    sites: @FieldType(Sema, "instruction_sites"),
    bindings: @FieldType(Sema, "bindings"),

    fn entry(parent: *Sema, owner: Files.Decl, inputs: Inputs) ?*std.StringHashMapUnmanaged(*const PrefixLeaf) {
        // Exclude local captures and specializations with borrowed state.
        if (owner.enclosing != null or inputs.keep_integers) return null;
        for (owner.instance) |arg| switch (arg) {
            .fixed => {},
            .type_arg => |ty| if (ty != .ref and ty != .pointer) return null,
            else => return null,
        };
        return &parent.prefix_leaves[@intFromBool(inputs.slice_lengths != null)];
    }

    fn matches(leaf: *const PrefixLeaf, ctx: *Comptime, args: Inputs) bool {
        if (leaf.quota != ctx.budget.branches.quota or leaf.branches > ctx.budget.branches.left) return false;
        var it = leaf.observed.iterator(.{});
        for (leaf.words) |word| if (args.words[it.next().?] != word) return false;
        args.observed.* = leaf.observed;
        ctx.budget.branches.spend(leaf.branches);
        return true;
    }

    const Effects = struct {
        budget: comptime_budget.Budget,
        log: usize,
        sites: usize,
        snapshots: usize,
        metadata_rows: usize,
        type_ids: usize,
        queries: usize,
        templates: usize,
        namespaces: usize,
        errors: usize,
        exports: usize,

        fn capture(ctx: *Comptime) Effects {
            return .{
                .budget = ctx.budget,
                .log = ctx.log.text.items.len,
                .sites = ctx.overflow_sites.items.len,
                .snapshots = ctx.snapshots.items.len,
                .metadata_rows = ctx.metadata_rows.items.len,
                .type_ids = ctx.type_ids.count(),
                .queries = ctx.queries.items.len,
                .templates = ctx.templates.items.len,
                .namespaces = ctx.checked_namespaces.count(),
                .errors = if (ctx.namespace_errors) |batch| batch.entries.count() else 0,
                .exports = if (ctx.function_exports) |e| e.items.len else 0,
            };
        }
    };
};

const Graph = struct {
    // Each interned signature fixes the number and widths of the words.
    // Cache only IR. The machine executes every call with fresh locals.
    pub const Key = struct { target: ir.Ref, words: []const u64 };
    const Context = struct {
        pub fn hash(_: Context, key: Key) u32 {
            return @truncate(std.hash.Wyhash.hash(key.target, std.mem.sliceAsBytes(key.words)));
        }

        pub fn eql(_: Context, a: Key, b: Key, _: usize) bool {
            return a.target == b.target and std.mem.eql(u64, a.words, b.words);
        }
    };
    const Input = union(enum) {
        wrapper: struct { root: Inst.Index, request: Request },
        arguments: Inputs,
    };

    // Reuse this lowering only when every word Sema read still matches.
    // For example a switch can specialize on an enum while the machine
    // loads through a different pointer on every call.
    const Shared = struct {
        words: []const u64,
        observed: Inputs.Slots,
        probe: bool,

        fn key(entry: Shared, args: []const u64) []const u64 {
            var it = entry.observed.iterator(.{});
            while (it.next()) |i| if (entry.words[i] != args[i]) return args;
            return entry.words;
        }
    };

    arena: Allocator,
    prefix: ?*Sema = null,
    file_initializer: ?struct { path: []const u8, root: Inst.Index },
    record_argument: bool = false,
    outputs: Outputs = .{ .returned = false, .result = .{ .direct = .undefined_value } },
    // @extern function addresses have a symbol but no Zig declaration.
    decls: std.array_hash_map.String(?Files.Decl) = .empty,
    factory_constants: Sema.FactoryConstants = .empty,
    instances: std.array_hash_map.Custom(Key, ir.Machine.Callee, Context, true) = .empty,
    shared: std.AutoHashMapUnmanaged(ir.Ref, Shared) = .empty,
    pending: ?Memo.Pending = null,
    memo_words: ?[]const RecordOutput.Word = null,
    failures: std.AutoHashMapUnmanaged(*const ir.Block, Sema.DeferredError) = .empty,
    instruction_sites: std.AutoHashMapUnmanaged(*const ir.Value, Sema.Failure) = .empty,
    error_returns: std.AutoHashMapUnmanaged(*const ir.Value, Sema.ErrorReturn) = .empty,
    mem: memory.Memory,
    seals: memory.Memory.Seals,
    error_strings: ?u64 = null,
    inputs: std.array_hash_map.String(u64) = .empty,
    globals: std.array_hash_map.String(*const Sema.Binding) = .empty,
    constants: std.AutoHashMapUnmanaged(u64, *const Sema.Binding) = .empty,
    static_bytes: std.ArrayList(struct { base: u64, symbol: []const u8, bytes: []const u8, alignment: u32 }) = .empty,
    named_records: std.AutoHashMapUnmanaged(u64, *const Sema.Binding) = .empty,
    callbacks: std.AutoHashMapUnmanaged(u64, u64) = .empty,
    sources: std.AutoHashMapUnmanaged(u64, struct { base: u64, origin: ?*const Sema.Origin, named: ?*const Sema.Binding, frozen: ?*const Sema.Binding = null }) = .empty,
    interiors: std.AutoHashMapUnmanaged(u64, []const u8) = .empty,
    // Inputs without relocations, by base address.
    plain_inputs: std.AutoHashMapUnmanaged(u64, void) = .empty,
    strings: std.AutoHashMapUnmanaged(u64, []const u8) = .empty,
    borrowed_strings: bool = false,
    literals: std.StringHashMapUnmanaged(u64) = .empty,
    tables: std.ArrayList(struct { binding: *const Sema.Binding, queries: []const Sema.Binding }) = .empty,
    table_inputs: std.AutoHashMapUnmanaged(u64, struct { base: u64, token: u64 }) = .empty,
    targets: std.ArrayList(Sema.Target) = .empty,
    reached: std.ArrayList(Files.Namespace) = .empty,

    // Keep a full u32 offset between identities. Only the exact base can
    // escape, never a projected address or a pointer into interpreter cells.
    const global_base = memory.Memory.runtime_start;
    const table_base = global_base + (1 << 62);

    // A borrowed constructor table can be read by the next constructor.
    // Recover the original allocation and offset when forwarding it again.
    fn tableAddress(g: *const Graph, ptr: u64) u64 {
        const input = g.table_inputs.get(ptr >> 32) orelse return ptr;
        if (ptr < input.base) return ptr;
        return input.token + (ptr - input.base);
    }

    fn freezeRows(g: *Graph, parent: *Sema, ptr: u64, ty: *const Program.Record, count: usize) !constant_data.Table {
        var storage: FrozenStorage = .{};
        var remaining: usize = max_values;
        _ = try RecordOutput.readRows(&storage, parent, g, ptr, ty, count, &remaining);
        _ = try storage.copyBackings(g, parent, &.{}, &remaining);
        return .{
            .alignment = storage.alignment,
            .bytes = try parent.symbols.dupe(u8, storage.bytes.items),
            .slots = try parent.symbols.dupe(constant_data.Table.Slot, storage.slots.items),
        };
    }

    fn freezeSlices(g: *Graph, parent: *Sema, ptr: u64, elem: Program.Element, count: usize) !constant_data.Table {
        var storage: FrozenStorage = .{};
        const child = elem.slice.element();
        _ = try storage.descriptors(g, count);
        for (0..count) |i| {
            const offset: u32 = @intCast(i * 16);
            const src = try std.math.add(u64, ptr, offset);
            const len = try g.mem.load(src + 8, 8);
            const address = try g.mem.load(src, 8);
            if (try storage.sourceSlice(g, parent, address, len, offset)) continue;
            // Two views of one literal must still overlap in the result.
            if (child.same(.byte)) if (g.stringInput(address)) |_| {
                try storage.string(g, src, offset, false);
                continue;
            } else |_| {};
            try storage.plainSlice(g, parent, address, len, child, offset);
        }
        var remaining: usize = max_values;
        _ = try storage.copyBackings(g, parent, &.{}, &remaining);
        return .{
            .alignment = storage.alignment,
            .bytes = try parent.symbols.dupe(u8, storage.bytes.items),
            .slots = try parent.symbols.dupe(constant_data.Table.Slot, storage.slots.items),
        };
    }

    // A returned view keeps its whole array: `v.ptr` can reach the rest.
    fn freezeView(g: *Graph, parent: *Sema, ptr: u64, len: usize, elem: Program.Element) !struct { constant_data.Table, u32 } {
        var storage: FrozenStorage = .{};
        var remaining: usize = max_values;
        if (elem == .record) {
            if (elem.layout().size != 0 and (len != 0 or g.mem.allocation(ptr) != null)) try storage.addView(g, parent, ptr, len, elem, .result);
        } else _ = try storage.plainView(g, parent, ptr, len, elem, .result);
        const start = try storage.copyBackings(g, parent, &.{}, &remaining);
        return .{ .{
            .alignment = @max(storage.alignment, elem.layout().alignment),
            .bytes = try parent.symbols.dupe(u8, storage.bytes.items),
            .slots = try parent.symbols.dupe(constant_data.Table.Slot, storage.slots.items),
        }, start };
    }

    fn sealedArray(g: *const Graph, parent: *const Sema, ptr: u64) ?struct { base: u64, elem: Program.Element, len: u32 } {
        const base, _ = g.mem.allocation(ptr) orelse return null;
        const obj = parent.evaluation.snapshots.items[g.seals.types.get(base) orelse return null];
        return if (obj == .array) .{ .base = base, .elem = obj.array.elem, .len = obj.array.len } else null;
    }

    // The bounds of the array behind a view, when nothing else shares its
    // allocation. A table with relocations also holds the arrays they reach.
    fn wholeArray(g: *const Graph, parent: *const Sema, ptr: u64, elem: Program.Element) ?struct { u64, u64 } {
        const stride = elem.layout().size;
        const base, const size = g.mem.allocation(ptr) orelse return null;
        if (g.sealedArray(parent, ptr)) |sealed| {
            if (!sealed.elem.same(elem)) return null;
        } else if (!g.plain_inputs.contains(base) or (elem == .record and elem.record.hasBorrow(.any))) return null;
        if (size > FrozenStorage.max_bytes or size % stride != 0 or (ptr - base) % stride != 0) return null;
        return .{ base, base + size };
    }

    // Two byte fields with one backing need one symbol to overlap. Name the
    // backing by its contents: equal unnamed constants may share an address.
    fn shareBytes(g: *Graph, parent: *Sema, words: []RecordOutput.Word, views: []const FrozenStorage.ByteView) !void {
        var shared: std.AutoHashMapUnmanaged(u64, struct { count: usize = 0, binding: ?*const Sema.Binding = null, first: u64 = 0 }) = .empty;
        if (views.len < 2) return;
        for (views) |v| {
            const slot = try shared.getOrPutValue(g.arena, v.ptr >> 32, .{});
            slot.value_ptr.count += 1;
        }
        for (views) |v| {
            const entry = shared.getPtr(v.ptr >> 32).?;
            if (entry.count < 2) continue;
            if (entry.binding == null) {
                const base, const size = g.mem.allocation(v.ptr) orelse continue;
                const bytes, entry.first = if (g.plain_inputs.contains(base)) whole: {
                    const cells = try g.arena.alloc(?u8, size);
                    try g.mem.snapshot(base, cells);
                    const bytes = try parent.symbols.alloc(u8, size);
                    for (bytes, cells) |*byte, cell| byte.* = cell orelse 0xaa;
                    break :whole .{ bytes, base };
                } else string: {
                    const input, const offset = g.stringInput(v.ptr) catch continue;
                    break :string .{ try parent.symbols.dupe(u8, input), v.ptr - offset };
                };
                var table: constant_data.Table = .{ .bytes = bytes, .alignment = 1, .slots = &.{} };
                table.symbol = try table.contentName(parent.symbols);
                const binding = try parent.symbols.create(Sema.Binding);
                binding.* = parent.inlineData(.{ .literal_aggregate = table });
                entry.binding = binding;
            }
            const word = &words[v.word];
            if (word.global != null) {
                word.global = entry.binding.?;
                word.bits = v.ptr - entry.first;
            } else word.source = .{ .base = .{ .named = entry.binding.? }, .offset = @intCast(v.ptr - entry.first) };
        }
    }

    fn freezeNamedRecord(parent: *Sema, binding: *const Sema.Binding) !*const constant_data.Table {
        const source = binding.dependency.kind.literal_aggregate;
        if (!source.selfContained()) return error.UnsupportedBody;
        // A forwarded row outlives the nested evaluator's symbol arena.
        const a = parent.evaluation.symbols;
        const child = try a.create(constant_data.Table);
        child.* = .{
            .symbol = try a.dupe(u8, source.symbol.?),
            .alignment = source.alignment,
            .bytes = try a.dupe(u8, source.bytes),
            .slots = try a.dupe(constant_data.Table.Slot, source.slots),
        };
        return child;
    }

    // Only complete immutable records with a stable symbol can escape.
    // Both the slots and the records' interior string pointers relocate.
    fn freezeNamedSlice(g: *const Graph, parent: *Sema, ptr: u64, len: usize, elem: Program.Element) !constant_data.Table {
        const slots = try parent.arena.alloc(constant_data.Table.Slot, len);
        const bytes = try parent.arena.alloc(u8, len * 8);
        @memset(bytes, 0);
        for (slots, 0..) |*slot, i| {
            const address = try g.mem.load(try std.math.add(u64, ptr, i * 8), 8);
            const binding = g.named_records.get(address) orelse return error.UnsupportedBody;
            if (binding.named_record != elem.named_address.identity) return error.TypeMismatch;
            slot.* = .{ .offset = @intCast(i * 8), .target = .{ .named = .{ .table = try freezeNamedRecord(parent, binding) } } };
        }
        return .{ .bytes = bytes, .alignment = 8, .slots = slots };
    }

    fn putString(g: *Graph, ptr: u64, bytes: []const u8) !void {
        if (g.borrowed_strings) {
            g.strings = try g.strings.clone(g.seals.arena);
            g.borrowed_strings = false;
        }
        try g.strings.put(g.seals.arena, ptr, bytes);
    }

    fn stringInput(g: *const Graph, ptr: u64) !struct { []const u8, usize } {
        if (g.strings.get(ptr)) |bytes| return .{ bytes, 0 };
        var it = g.strings.iterator();
        while (it.next()) |entry| {
            const offset = ptr -% entry.key_ptr.*;
            if (offset < entry.value_ptr.len) return .{ entry.value_ptr.*, offset };
        }
        return error.UnsupportedBody;
    }

    // Only immutable inputs survive evaluation. Preserve the backing
    // string even for an empty suffix at its terminator.
    fn freezeString(g: *const Graph, arena: Allocator, ptr: u64, len: usize) !Program.Argument.String {
        const bytes, const offset = g.stringInput(ptr) catch |err| {
            // An empty slice need not point into any string.
            if (len == 0) return .whole("");
            return err;
        };
        if (len >= bytes.len - offset) return error.UnsupportedBody;
        return .{ .base = try arena.dupe(u8, bytes[0 .. bytes.len - 1]), .start = offset, .len = len };
    }

    // A constructor may return a subslice. Relocate the original allocation,
    // never a copy of the view or an address in the evaluator's stack.
    fn staticSlice(g: *const Graph, parent: *Sema, slot: u32, ptr: u64, len: u64) !?RecordOutput.Word {
        if (len == 0 and ptr == Sema.zeroSizeAddress(1)) return RecordOutput.Word.scalar(slot, .qword, ptr);
        const index = (ptr -% global_base) >> 32;
        if (index < g.globals.count()) {
            const global = g.globals.values()[index].dependency.kind.global;
            if (global.storage != .direct or global.ty != .record) return error.UnsupportedBody;
            const offset: u32 = @truncate(ptr);
            const size = global.ty.record.layout.size;
            if (offset > size or len > size - offset) return error.OutOfBounds;
            var word = RecordOutput.Word.scalar(slot, .qword, offset);
            word.global = try g.freezeGlobal(parent, ptr - offset);
            return word;
        }
        for (g.static_bytes.items) |input| {
            const offset = ptr -% input.base;
            if (offset > input.bytes.len or len > input.bytes.len - offset) continue;
            const binding = try parent.arena.create(Sema.Binding);
            binding.* = parent.inlineData(.{ .literal_aggregate = .{
                .symbol = try parent.symbols.dupe(u8, input.symbol),
                .bytes = try parent.arena.dupe(u8, input.bytes),
                .alignment = input.alignment,
                .slots = &.{},
            } });
            var word = RecordOutput.Word.scalar(slot, .qword, offset);
            word.global = binding;
            return word;
        }
        return null;
    }

    fn namedInput(g: *Graph, sema: *Sema, table: *const constant_data.Table) !void {
        if (g.inputs.contains(table.symbol.?)) return;
        if (!table.selfContained()) return error.UnsupportedBody;
        const ptr = try g.mem.input(table.bytes, table.alignment);
        for (table.slots) |slot| try g.bindInterior(table.*, ptr, slot, false);
        try g.inputs.put(g.arena, table.symbol.?, ptr);
        const binding = try g.arena.create(Sema.Binding);
        binding.* = sema.inlineData(.{ .literal_aggregate = table.* });
        try g.addSource(binding, ptr);
    }

    fn bindInterior(g: *Graph, literal: constant_data.Table, ptr: u64, slot: constant_data.Table.Slot, strings: bool) !void {
        var address = ptr + slot.target.interior;
        if (slot.string_descriptor) {
            const len = std.mem.readInt(u64, literal.bytes[slot.offset + 8 ..][0..8], .little);
            const bytes = literal.bytes[slot.target.interior..][0..len];
            const entry = try g.literals.getOrPut(g.arena, bytes);
            if (!entry.found_existing) entry.value_ptr.* = address;
            address = entry.value_ptr.*;
        }
        g.relocate(literal.bytes.len, slot.offset, address);
        if ((g.outputs.result == .table_slice and g.outputs.result.table_slice.elem == .slice) or
            (g.outputs.result == .record and !slot.string_descriptor))
        {
            try g.interiors.put(g.arena, address, literal.bytes[slot.target.interior..]);
        }
        if ((slot.string_descriptor or strings) and (g.outputs.result == .records or g.outputs.result == .record or g.record_argument)) {
            const len = std.mem.readInt(u64, literal.bytes[slot.offset + 8 ..][0..8], .little);
            try g.putString(address, literal.bytes[slot.target.interior..][0 .. len + 1]);
        }
    }

    fn addSource(g: *Graph, binding: *const Sema.Binding, base: u64) !void {
        const kind = binding.dependency.kind;
        if (kind != .data and kind != .literal_aggregate and kind != .string) return;
        const named = constantName(binding) != null;
        if ((binding.origin == null and !named) or base <= std.math.maxInt(u32) or base >= global_base) return;
        const entry = try g.sources.getOrPut(g.arena, base >> 32);
        if (!entry.found_existing) entry.value_ptr.* = .{ .base = base, .origin = null, .named = null };
        const source = entry.value_ptr;
        if (source.origin == null) source.origin = binding.origin;
        if (source.named == null and named) source.named = binding;
    }

    fn constantName(binding: *const Sema.Binding) ?[]const u8 {
        if (binding.dependency.target != null) return if (binding.decl.decl.kind == .@"const") binding.decl.symbol else null;
        return if (binding.dependency.kind == .literal_aggregate) binding.dependency.kind.literal_aggregate.symbol else null;
    }

    /// Find the constant this address points into. The high half of an
    /// address names its allocation, even one past the last element.
    fn sliceSource(g: *const Graph, parent: *Sema, ptr: u64, empty: bool) !?Source {
        const input = g.sources.getPtr(ptr >> 32) orelse return null;
        const offset = std.math.cast(u32, ptr -% input.base) orelse return null;
        if (input.origin) |origin| if (origin.within(parent)) |local| if (local.address(offset, empty)) |found| {
            const ref, const start = found;
            return .{ .base = .{ .frame = .{ .sema = parent, .ref = ref } }, .offset = start };
        };
        // A named constant is linked by its symbol, whoever reads it. Without
        // either owner, a copy would silently have a different address.
        const source = input.named orelse return error.UnsupportedBody;
        if (input.frozen) |binding| return .{ .base = .{ .named = binding }, .offset = offset };
        const a = parent.symbols;
        var table: constant_data.Table = switch (source.dependency.kind) {
            .literal_aggregate => |table| if (table.capturable()) table else return error.UnsupportedBody,
            .string => |str| string: {
                const bytes = try str.terminated(a);
                break :string .{ .bytes = bytes[0 .. bytes.len + 1], .alignment = 1, .slots = &.{} };
            },
            .data => |array| data: {
                const image = try constant_data.encode(a, g.arena, &source.decl.file.program, source.decl.symbol, .rodata, array);
                const slots = try a.alloc(constant_data.Table.Slot, image.pointers.len);
                for (image.pointers, slots) |entry, *slot| slot.* = .{
                    .offset = @intCast(entry.offset),
                    .target = if (entry.encoding == .callback64) .{ .evaluated = entry.target } else .{ .interior = @intCast(entry.target_offset) },
                };
                break :data .{ .bytes = image.bytes, .alignment = @intCast(image.alignment), .slots = slots };
            },
            else => unreachable,
        };
        const slots = try a.dupe(constant_data.Table.Slot, table.slots);
        for (slots) |*slot| if (slot.target == .evaluated) {
            slot.target.evaluated = try a.dupe(u8, slot.target.evaluated);
        };
        table.slots = slots;
        table.bytes = try a.dupe(u8, table.bytes);
        table.symbol = try a.dupe(u8, constantName(source).?);
        const binding = try a.create(Sema.Binding);
        binding.* = parent.inlineData(.{ .literal_aggregate = table });
        input.frozen = binding;
        return .{ .base = .{ .named = binding }, .offset = offset };
    }

    fn freezeTable(g: *const Graph, parent: *Sema, ptr: u64) !*const Sema.Binding {
        const index = (ptr - table_base) >> 32;
        if (@as(u32, @truncate(ptr)) != 0 or index >= g.tables.items.len) return error.UnsupportedBody;
        const entry = g.tables.items[index];
        const binding = try parent.arena.create(Sema.Binding);
        binding.* = entry.binding.*;
        binding.reached = &.{};
        if (binding.dependency.target) |target| {
            binding.dependency.target = try target.clone(parent.arena);
            binding.decl.symbol = try parent.symbols.dupe(u8, binding.decl.symbol);
        } else binding.decl = parent.caller;
        const table = &binding.dependency.kind.literal_aggregate;
        if (binding.dependency.target == null and table.symbol == null) {
            if (g.file_initializer) |file| {
                table.symbol = try parent.evaluation.symbols.print(":table:{d}:{s}:{d}:{d}", .{ file.path.len, file.path, @backingInt(file.root), index });
            }
        }
        table.bytes = try parent.arena.dupe(u8, table.bytes);
        const slots = try parent.arena.dupe(constant_data.Table.Slot, table.slots);
        // Query indices belong to the lowering function, not the caller.
        // Nested evaluations have already resolved their own indices.
        for (slots) |*slot| switch (slot.target) {
            .callback => |i| slot.target = .{ .evaluated = entry.queries[i].decl.symbol },
            .evaluated => {},
            .interior, .named, .data, .sibling => return error.UnsupportedBody,
        };
        table.slots = slots;
        return binding;
    }

    fn freezeCallback(g: *const Graph, parent: *Sema, address: u64) !*const Sema.Binding {
        const token = try g.mem.load(address, 8);
        const index: ir.Ref = @truncate(token);
        if (token != ir.Program.functionToken(index) or index >= g.decls.count()) return error.UnsupportedBody;
        const decl = g.decls.values()[index] orelse return error.UnsupportedBody;
        return parent.freezeCallback(decl);
    }

    fn freezePointer(g: *const Graph, parent: *Sema, ptr: u64, ty: Program.Result) !*const Sema.Binding {
        // A folded concatenation points at immutable, zero-terminated input.
        // Copy the whole allocation, leaving the pointer type to describe its view.
        if (g.strings.get(ptr)) |bytes| {
            if (ty != .single or ty.single.writable or !ty.single.child.same(.byte)) return error.UnsupportedBody;
            const view = ty.single;
            const len = view.array_len orelse return error.UnsupportedBody;
            if (len >= bytes.len or bytes[bytes.len - 1] != 0) return error.UnsupportedBody;
            if (view.array_sentinel) |sentinel| if (sentinel != bytes[len]) return error.UnsupportedBody;
            if (view.alignment) |alignment| if (alignment.toByteUnits() > 1) return error.UnsupportedBody;
            const binding = try parent.arena.create(Sema.Binding);
            binding.* = parent.inlineData(.{ .string = .{ .literal = try parent.arena.dupe(u8, bytes[0 .. bytes.len - 1]) } });
            return binding;
        }
        // A const view alone proves nothing about the lifetime of its source.
        // Require a whole sealed allocation without mutable aliases or relocations.
        const index = g.seals.types.get(ptr) orelse return g.freezeGlobal(parent, ptr);
        const source = parent.evaluation.snapshots.items[index];
        if (ty != .single or ty.single.writable) return error.UnsupportedBody;
        const view = ty.single;
        const layout = switch (source) {
            .integer => |layout| blk: {
                if (!view.child.same(.byte) or view.array_len != layout.size or view.array_sentinel != null) return error.UnsupportedBody;
                break :blk layout;
            },
            .array => |a| blk: {
                if (a.elem != .scalar or a.elem.scalar != .integer or !view.child.same(a.elem)) return error.UnsupportedBody;
                if (try Program.Array.storageCount(view.array_len orelse return error.UnsupportedBody, view.array_sentinel) != a.len) return error.UnsupportedBody;
                break :blk try a.elem.layout().array(a.len);
            },
            .record => return error.UnsupportedBody,
        };
        if (view.alignment) |alignment| if (alignment.toByteUnits() > layout.alignment) return error.UnsupportedBody;
        const binding = try parent.arena.create(Sema.Binding);
        binding.* = parent.inlineData(.{ .literal_aggregate = .{
            .bytes = try readBytes(parent.symbols, &g.mem, ptr, layout.size),
            .alignment = layout.alignment,
            .slots = &.{},
        } });
        return binding;
    }

    fn freezeGlobal(g: *const Graph, parent: *Sema, ptr: u64) !*const Sema.Binding {
        const source = g.constants.get(ptr) orelse g.named_records.get(ptr) orelse blk: {
            const index = (ptr -% global_base) >> 32;
            if (@as(u32, @truncate(ptr)) != 0 or index >= g.globals.count()) return error.UnsupportedBody;
            break :blk g.globals.values()[index];
        };
        const binding = try parent.arena.create(Sema.Binding);
        if (source.dependency.kind == .literal_aggregate) {
            const table = source.dependency.kind.literal_aggregate;
            const slots = try parent.arena.dupe(constant_data.Table.Slot, table.slots);
            for (slots) |*slot| if (slot.target == .named) {
                const child = slot.target.named.table;
                if (child.slots.len != 0) return error.UnsupportedBody;
                const copy = try parent.arena.create(constant_data.Table);
                copy.* = .{ .symbol = try parent.symbols.dupe(u8, child.symbol.?), .bytes = try parent.arena.dupe(u8, child.bytes), .alignment = child.alignment, .slots = &.{} };
                slot.target.named.table = copy;
            } else if (slot.target == .evaluated) {
                slot.target.evaluated = try parent.symbols.dupe(u8, slot.target.evaluated);
            } else if (slot.target == .data) {
                slot.target.data.symbol = try parent.symbols.dupe(u8, slot.target.data.symbol);
            };
            binding.* = parent.inlineData(.{ .literal_aggregate = .{
                .bytes = try parent.arena.dupe(u8, table.bytes),
                .alignment = table.alignment,
                .slots = slots,
                .symbol = if (table.symbol orelse if (source.dependency.target != null) source.decl.symbol else null) |name| try parent.symbols.dupe(u8, name) else null,
            } });
            binding.named_record = source.named_record;
            return binding;
        }
        binding.* = source.*;
        binding.decl.symbol = try parent.symbols.dupe(u8, binding.decl.symbol);
        binding.dependency.target = try binding.dependency.target.?.clone(parent.arena);
        // evaluate already recorded the graph's ordered namespace visits.
        binding.reached = &.{};
        return binding;
    }

    // Only suspended frames are callers. The innermost evaluation owns the
    // reason; unwinding an enclosing graph adds only ordinary call notes.
    fn callNotes(g: *const Graph, parent: *Sema, callers: []const ir.Frame, requirement: ?Requirement) !void {
        if (parent.diagnostic == null) return;
        const d = &parent.diagnostic.?;
        const notes = try parent.evaluation.scratch.alloc(Diagnostic.Note, d.notes.len + callers.len);
        @memcpy(notes[0..d.notes.len], d.notes);
        var count = d.notes.len;
        const message = if (requirement == null) "called at comptime here" else "called at comptime from here";
        var it = std.mem.reverseIterator(callers);
        while (it.next()) |frame| {
            const location = g.instructionSite(frame, frame.next.? - 1) orelse continue;
            notes[count] = Sema.sourceNote(d, location.file, location.file.program.tree.nodeToSpan(location.node), message);
            count += 1;
        }
        d.notes = notes[0..count];
        if (requirement) |r| try parent.comptimeReason(r.owner.*, r.node);
    }

    // Zig memoizes immutable calls, then counts repeated notes by source
    // location. Keep the execution log intact for tracing saved results.
    fn returnNotes(g: *const Graph, fold: *const ir.Machine.Fold, diagnostic: *const Diagnostic, scratch: Allocator) ![]const Diagnostic.Note {
        var calls: std.array_hash_map.Custom(Key, void, Context, true) = .empty;
        const Location = struct { file: *const Files.File, main: u32 };
        var sites: std.array_hash_map.Auto(Location, struct { span: Ast.Span, count: usize }) = .empty;
        for (fold.returns.items) |entry| {
            const site = g.error_returns.get(entry.site).?;
            if (site.value_args) {
                const call = try calls.getOrPut(g.arena, .{ .target = entry.function, .words = entry.arguments });
                if (call.found_existing) continue;
            }
            const slot = try sites.getOrPut(g.arena, .{ .file = site.file, .main = site.span.main });
            if (!slot.found_existing) slot.value_ptr.* = .{ .span = site.span, .count = 0 };
            slot.value_ptr.count += 1;
        }
        const notes = try scratch.alloc(Diagnostic.Note, sites.count());
        for (sites.keys(), sites.values(), notes) |loc, site, *note| {
            const message = if (site.count == 1) "error returned here" else try scratch.print("error returned here ({d} times)", .{site.count});
            note.* = Sema.sourceNote(diagnostic, loc.file, site.span, message);
        }
        return notes;
    }

    // An inferred error set collapses ordinary failures to status 1. Follow
    // the forwarded call, even if a later call failed before `return saved`.
    fn caughtName(g: *const Graph, fold: *const ir.Machine.Fold, status: *const ir.Value) !?[]const u8 {
        var source: ?*const ir.Value = if (status.kind == .call) status else null;
        var it = std.mem.reverseIterator(fold.returns.items);
        while (it.next()) |entry| {
            if (source != null and source != entry.caller) continue;
            const site = g.error_returns.get(entry.site).?;
            if (site.name) |name| return name;
            if (try statusName(site.errors, entry.status)) |name| return name;
            source = if (entry.operand.kind == .call) entry.operand else null;
        }
        return null;
    }

    fn functionIndex(g: *Graph, decl: Files.Decl) !ir.Ref {
        const slot = try g.decls.getOrPut(g.arena, decl.symbol);
        if (!slot.found_existing) slot.value_ptr.* = decl;
        return @intCast(slot.index);
    }

    fn arithmetic(body: ir.Function) bool {
        if (body.blocks.len != 1 or body.blocks[0].exit != .ret) return false;
        for (body.values) |v| switch (v.kind) {
            .parameter, .constant, .binary, .shift, .call, .comptime_branch, .narrow, .widen, .copy => {},
            // Wide arithmetic can write its words through output parameters.
            // Only the body is shared; each frame executes its own stores.
            .overflow, .check_overflow, .widen_signed, .store => {},
            else => return false,
        };
        return true;
    }

    // Only probe on the second distinct call. A comptime argument or a
    // selected arm can require a concrete integer even for a scalar helper.
    // Keep the probe's observations private and charge all lowering work.
    fn canShare(g: *Graph, parent: *Sema, owner: Files.Decl, inputs: Inputs) !bool {
        const ctx = parent.evaluation;
        try ctx.budget.chargeLowering();
        var probe = Comptime.init(ctx.gpa, g.arena, g.arena);
        probe.depth = ctx.depth;
        probe.active_receivers = ctx.active_receivers;
        probe.budget = ctx.budget;
        defer ctx.budget.graph = probe.budget.graph;
        var sema = Sema.init(g.arena, g.arena, parent.files, owner, &probe);
        var observed: Inputs.Slots = .empty;
        const body = sema.analyze(.{ .words = inputs.words, .strings = inputs.strings, .observed = &observed, .keep_integers = true }) catch |err| switch (err) {
            error.OutOfMemory, error.BudgetExceeded => return err,
            else => return false,
        };
        return observed.count() == 0 and probe.log.text.items.len == 0 and arithmetic(body);
    }

    fn lower(g: *Graph, parent: *Sema, owner: Files.Decl, request: Input) !ir.Program.Definition {
        const a = g.arena;
        const ctx = parent.evaluation;
        // A trial's callee can skip iterations, so its body is not reusable.
        const cache = if (g.prefix != null and !ctx.trying() and request == .arguments) PrefixLeaf.entry(parent, owner, request.arguments) else null;
        const prior = if (cache) |map| map.get(owner.symbol) else null;
        var sema = Sema.init(a, a, parent.files, owner, ctx);
        if (prior) |leaf| if (leaf.matches(ctx, request.arguments)) {
            // Rebind direct calls and safety diagnostics in this execution.
            sema.bindings = leaf.bindings;
            sema.instruction_sites = leaf.sites;
            return g.bind(&sema, leaf.body);
        };
        if (request == .wrapper and g.file_initializer != null) {
            try ctx.budget.chargeWrapper();
        } else try ctx.budget.chargeLowering();
        const before = if (cache != null and prior == null) PrefixLeaf.Effects.capture(ctx) else null;
        sema.graph_parent = parent;
        sema.factory_constants = &g.factory_constants;
        if (request == .wrapper and request.wrapper.request == .expression) sema.comptime_site = request.wrapper.request.expression.node;
        const body = (switch (request) {
            .wrapper => |w| if (w.request == .record)
                sema.wrapRecord(parent, w.root, w.request.record, &g.outputs)
            else
                sema.wrapComptime(parent, w.root, w.request.expression, &g.outputs),
            .arguments => |inputs| sema.analyze(inputs),
        }) catch |err| {
            // Locations and diagnostic names borrow the revision's source.
            parent.diagnostic = sema.diagnostic;
            parent.failed_decl = sema.failedDeclaration();
            parent.failed_expr = sema.failed_expr;
            parent.failed_stmt = sema.failed_stmt;
            if (sema.reason) |reason| {
                parent.reason = reason;
                parent.location = sema.location;
                parent.error_file = sema.error_file orelse sema.file;
            }
            return err;
        };
        try sema.orderedTargets(&g.targets);
        for (g.targets.items) |target| try g.reached.appendSlice(a, target);
        // @TypeOf and table slots demand bodies without executing a call.
        for (sema.queries.items) |*binding| {
            if (binding.dependency.kind != .call or binding.decl.decl.linkage == .@"extern") continue;
            try ctx.demand(&binding.decl, &owner.file.program);
        }
        const def = try g.bind(&sema, body);
        if (before) |effects| save: {
            var after = PrefixLeaf.Effects.capture(ctx);
            const spent = std.math.sub(u32, effects.budget.branches.left, after.budget.branches.left) catch break :save;
            after.budget.branches.left = effects.budget.branches.left;
            if (sema.failures.items.len != 0 or sema.error_returns.items.len != 0 or
                def.data.len != 0 or !std.meta.eql(effects, after)) break :save;
            const args = request.arguments;
            var allowed = args.scalars.?.*;
            if (args.slice_lengths) |lengths| allowed.setUnion(lengths.*);
            if (!args.observed.subsetOf(allowed)) break :save;
            // Sema.finish allocates the slices in the wrapper arena. Exclude
            // indirect call ABIs and register ops so no nested pointers escape.
            if (body.naked != null) break :save;
            for (body.values) |v| if ((v.kind == .call and v.kind.call.target != null) or v.kind == .register_stores) break :save;
            for (sema.bindings.items) |binding| if (binding.decl.enclosing != null or binding.decl.instance.len != 0) break :save;
            const words = try a.alloc(u64, args.observed.count());
            var it = args.observed.iterator(.{});
            for (words) |*word| word.* = args.words[it.next().?];
            const leaf = try a.create(PrefixLeaf);
            leaf.* = .{
                .quota = ctx.budget.branches.quota,
                .branches = spent,
                .observed = args.observed.*,
                .words = words,
                .sites = sema.instruction_sites,
                .bindings = sema.bindings,
                .body = body,
            };
            try cache.?.put(a, try a.dupe(u8, owner.symbol), leaf);
        }
        return def;
    }

    // Patch only the interpreter's copy. The linker resolves the same
    // self-references against the atom's final address at runtime.
    fn relocate(g: *Graph, size: usize, offset: usize, address: u64) void {
        const cells = g.mem.cells[g.mem.used - size .. g.mem.used];
        var bytes: [8]u8 = undefined;
        std.mem.writeInt(u64, &bytes, address, .little);
        for (cells[offset..][0..8], bytes) |*cell, byte| cell.value = byte;
    }

    // The open wrapper already owns its diagnostic sites. Resolve them only
    // on failure, while the lowering is suspended and the slices are live.
    fn instructionSite(g: *const Graph, frame: ir.Frame, ref: ir.Ref) ?Sema.Failure {
        if (g.prefix) |s| if (frame.function == 0) {
            const kind = frame.body.values[ref].kind;
            if (kind == .call and kind.call.target == null) {
                var cursor: usize = 0;
                for (frame.body.values[0..ref]) |*v| {
                    cursor += @intFromBool(v.kind == .data or (v.kind == .call and v.kind.call.target == null));
                }
                if (s.bindings.items[cursor].comptime_site) |location| return location;
            }
            var it = std.mem.reverseIterator(s.instruction_sites.items);
            while (it.next()) |entry| if (entry.ref == ref) return entry.location;
            return null;
        };
        return g.instruction_sites.get(&frame.body.values[ref]);
    }

    fn bind(g: *Graph, sema: *Sema, body: ir.Function) !ir.Program.Definition {
        const a = g.arena;
        const ctx = sema.evaluation;
        // A typed file alias forwards the whole frozen table. Other users of
        // borrowed type tables need relocated pointers to read their rows.
        const alias = if (g.file_initializer) |file| std.mem.eql(u8, file.path, sema.file.path) and switch (sema.file.program.tag(file.root)) {
            .decl_val, .field_ptr_load => true,
            else => false,
        } else false;
        const scratch = g.seals.arena;
        // A projected record can read through a borrowed table before the
        // result is frozen, even when the optional unwrap is inside the path.
        const read_tables = !alias and (g.file_initializer != null or g.outputs.result == .record);
        for (sema.failures.items) |failure| try g.failures.put(a, &body.blocks[failure.block], failure);
        if (g.prefix != sema) {
            try g.instruction_sites.ensureUnusedCapacity(scratch, @intCast(sema.instruction_sites.items.len));
            for (sema.instruction_sites.items) |entry| g.instruction_sites.putAssumeCapacity(&body.values[entry.ref], entry.location);
        }
        for (sema.error_returns.items) |site| try g.error_returns.put(a, &body.values[site.ref], site.site);
        var calls: std.ArrayList(ir.Program.Target) = .empty;
        var data: []u64 = &.{};
        var cursor: usize = 0;
        var bound: usize = 0;
        for (body.values, 0..) |v, i| {
            if (v.kind == .tls_address) return error.RuntimeArgument;
            if (v.kind != .data and v.kind != .call) continue;
            if (v.kind == .call and v.kind.call.target != null) continue;
            if (cursor < bound) {
                assert(v.kind.data == cursor);
                cursor += 1;
                continue;
            }
            const binding = sema.bindings.items[cursor];
            const decl = binding.decl;
            const kind = binding.dependency.kind;
            if (v.kind == .call) {
                assert(kind == .call);
                if (g.prefix != sema) if (binding.comptime_site) |location| try g.instruction_sites.put(scratch, &body.values[i], location);
                try calls.append(scratch, .{ .site = @intCast(i), .function = try g.functionIndex(decl) });
            } else {
                assert(v.kind.data == cursor);
                if (data.len == 0) data = try scratch.alloc(u64, sema.bindings.items.len);
                data[cursor] = switch (kind) {
                    .call => ir.Program.functionToken(try g.functionIndex(decl)),
                    .extern_address => |symbol| blk: {
                        if (!binding.dependency.function_address) return error.ComptimeExtern;
                        const slot = try g.decls.getOrPut(a, try a.print(":extern:{s}", .{symbol.name}));
                        if (!slot.found_existing) slot.value_ptr.* = null;
                        break :blk ir.Program.functionToken(@intCast(slot.index));
                    },
                    .math => unreachable,
                    .global => |global| blk: {
                        if (global.read_only and global.storage == .direct and global.ty == .scalar and global.ty.scalar == .integer and global.operand != .undef) {
                            const input = try g.inputs.getOrPut(a, decl.symbol);
                            if (input.found_existing) break :blk input.value_ptr.*;
                            const layout = global.ty.layout();
                            var bytes: [8]u8 = undefined;
                            try constant_data.write(&decl.file.program, &bytes, global.ty.scalar, global.operand);
                            input.value_ptr.* = try g.mem.input(bytes[0..layout.size], if (global.alignment) |alignment| alignment.toByteUnits() else layout.alignment);
                            try g.constants.put(a, input.value_ptr.*, &sema.bindings.items[cursor]);
                            break :blk input.value_ptr.*;
                        }
                        const slot = try g.globals.getOrPut(a, decl.symbol);
                        if (!slot.found_existing) slot.value_ptr.* = &sema.bindings.items[cursor];
                        break :blk global_base + (@as(u64, slot.index) << 32);
                    },
                    // Scalars and plain arrays can read a borrowed table
                    // without forwarding its interior pointers into a record.
                    .literal_aggregate => |literal| if ((binding.frozen_record == null or g.outputs.result == .table_slice or
                        (!binding.returned_storage and (g.outputs.result == .direct or g.outputs.result == .wide or g.outputs.result == .array or
                            (!alias and binding.frozen_record.?.contains_types) or
                            (read_tables and literal.capturable())))) and
                        (literal.slots.len == 0 or literal.slots[0].target == .interior or literal.slots[0].target == .sibling or literal.slots[0].target == .named or binding.named_record != null or
                            (binding.frozen_record != null and literal.slots[0].target == .evaluated)))
                    blk: {
                        // A copied field can bind its record before the record itself.
                        // Relocate each named table once, whichever read came first.
                        const shared = binding.named_record != null or (literal.symbol != null and binding.dependency.target == null and binding.frozen_record == null and literal.selfContained());
                        if (shared) if (g.inputs.get(literal.symbol.?)) |ptr| {
                            if (binding.named_record != null) try g.named_records.put(a, ptr, &sema.bindings.items[cursor]);
                            break :blk ptr;
                        };
                        // Allocate children first: relocate patches the most recent input.
                        for (literal.slots) |slot| {
                            if (slot.target == .named) try g.namedInput(sema, slot.target.named.table);
                        }
                        const ptr = try g.mem.input(literal.bytes, literal.alignment);
                        if (shared) try g.inputs.put(a, literal.symbol.?, ptr);
                        if (literal.slots.len == 0 and binding.sealed_array == null) try g.plain_inputs.put(a, ptr, {});
                        if (binding.frozen_record != null and !binding.frozen_record.?.contains_types and read_tables and !binding.returned_storage) {
                            const token = table_base + (@as(u64, g.tables.items.len) << 32);
                            try g.tables.append(a, .{ .binding = &sema.bindings.items[cursor], .queries = sema.queries.items });
                            try g.table_inputs.put(a, ptr >> 32, .{ .base = ptr, .token = token });
                        }
                        if (g.outputs.result == .records and literal.slots.len == 0 and binding.sealed_array == null)
                            try g.interiors.put(a, ptr, literal.bytes);
                        if (binding.named_record != null) try g.named_records.put(a, ptr, &sema.bindings.items[cursor]);
                        // Besides named inputs, keep the backing slot for &.{} coerced
                        // to a null-terminated pointer slice. It has no named owner.
                        const null_slot = g.outputs.static_slices and literal.bytes.len == 8 and literal.alignment >= 8 and std.mem.allEqual(u8, literal.bytes, 0);
                        // File records can also own anonymous constant arrays, such as enum tags.
                        // Relocations and sealed snapshots have their own owners.
                        if ((literal.symbol != null or null_slot or g.file_initializer != null) and literal.slots.len == 0 and binding.dependency.target == null and binding.sealed_array == null)
                            try g.constants.put(a, ptr, &sema.bindings.items[cursor]);
                        // A pointer to a named scalar record keeps its symbol when it escapes.
                        if (binding.dependency.target != null and decl.decl.kind == .@"const" and literal.slots.len == 0 and binding.sealed_array == null and binding.frozen_record == null)
                            try g.constants.put(a, ptr, &sema.bindings.items[cursor]);
                        if (binding.sealed_array) |index| try g.seals.types.put(a, ptr, index);
                        for (literal.slots) |slot| {
                            if (slot.target == .named) {
                                const child = slot.target.named;
                                g.relocate(literal.bytes.len, slot.offset, g.inputs.get(child.table.symbol.?).? + child.offset);
                                continue;
                            }
                            if (slot.target == .sibling) {
                                const other = slot.target.sibling;
                                // The frame captured the other constant first.
                                const address = for (sema.bindings.items[0..cursor], data[0..cursor]) |*b, address| {
                                    if (b.dependency.order == other.order and b.dependency.kind != .call) break address;
                                } else return error.UnsupportedBody;
                                g.relocate(literal.bytes.len, slot.offset, address + other.offset);
                                continue;
                            }
                            if (slot.target == .evaluated and (binding.named_record != null or binding.frozen_record != null)) {
                                for (ctx.queries.items) |target| {
                                    if (!std.mem.eql(u8, target.symbol, slot.target.evaluated)) continue;
                                    g.relocate(literal.bytes.len, slot.offset, ir.Program.functionToken(try g.functionIndex(target)));
                                    break;
                                } else return error.UnsupportedBody;
                                continue;
                            }
                            if (slot.target != .interior) return error.UnsupportedBody;
                            try g.bindInterior(literal, ptr, slot, binding.string_descriptors);
                        }
                        break :blk ptr;
                    } else blk: {
                        // A callback table needs executable tokens in the interpreter,
                        // but only its original relocations may escape into a record.
                        const index = g.tables.items.len;
                        var address = table_base + (@as(u64, index) << 32);
                        const symbol = if (binding.dependency.target != null) decl.symbol else literal.symbol;
                        if (symbol) |name| if (g.inputs.get(name)) |ptr| break :blk ptr;
                        for (literal.slots) |slot| {
                            if (slot.target != .callback or sema.queries.items[slot.target.callback].decl.decl.linkage == .@"extern") break;
                        } else if (literal.slots.len != 0) {
                            const ptr = try g.mem.input(literal.bytes, literal.alignment);
                            for (literal.slots) |slot| {
                                const target = sema.queries.items[slot.target.callback].decl;
                                g.relocate(literal.bytes.len, slot.offset, ir.Program.functionToken(try g.functionIndex(target)));
                            }
                            try g.callbacks.put(a, ptr, address);
                            address = ptr;
                        }
                        if (symbol) |name| try g.inputs.put(a, name, address);
                        try g.tables.append(a, .{ .binding = &sema.bindings.items[cursor], .queries = sema.queries.items });
                        break :blk address;
                    },
                    // Identities are opaque, never dereferenced. The virtual
                    // table can start at zero since no error has offset zero.
                    .error_base => 0,
                    .error_name => |name| try (try sema.files.errorCodes(ctx.symbols)).encode(name),
                    .error_strings => g.error_strings orelse blk: {
                        const codes = try sema.files.errorCodes(ctx.symbols);
                        g.error_strings = try g.mem.input(try codes.nameTable(a), 8);
                        break :blk g.error_strings.?;
                    },
                    .data => |array| blk: {
                        if (array.storage == .snapshot and array.storage.snapshot.len == 0)
                            break :blk Sema.zeroSizeAddress(array.elem.layout().alignment);
                        if (array.storage == .frozen) for (array.storage.frozen.table.slots) |link| {
                            if (link.target == .named) try g.namedInput(sema, link.target.named.table);
                        };
                        const slot = try g.inputs.getOrPut(a, decl.symbol);
                        if (slot.found_existing) break :blk slot.value_ptr.*;
                        if (array.storage == .snapshot) {
                            slot.value_ptr.* = try g.mem.input(array.storage.snapshot, array.elem.layout().alignment);
                            if (array.elem == .union_storage and decl.decl.kind == .@"const")
                                try g.constants.put(a, slot.value_ptr.*, &sema.bindings.items[cursor]);
                            break :blk slot.value_ptr.*;
                        }
                        const input = if (binding.dependency.target != null and constant_data.needsWriter(array)) init: {
                            var writer = Sema.init(a, a, sema.files, decl, ctx);
                            var addresses: std.ArrayList(constant_data.Address) = .empty;
                            var tables: std.ArrayList(constant_data.GlobalTable) = .empty;
                            const image = try constant_data.linkedArray(&writer, &addresses, &tables, array);
                            if (addresses.items.len != 0 or tables.items.len != 0) return error.UnsupportedBody;
                            try writer.orderedTargets(&g.targets);
                            for (g.targets.items) |target| try g.reached.appendSlice(a, target);
                            break :init image;
                        } else try constant_data.encode(a, a, &decl.file.program, decl.symbol, .rodata, array);
                        const base = try g.mem.input(input.bytes, input.alignment);
                        // A pointer to a named scalar array keeps its symbol when it escapes.
                        if (binding.dependency.target != null and decl.decl.kind == .@"const" and array.elem == .scalar and input.pointers.len == 0 and array.len() != 0)
                            try g.constants.put(a, base, &sema.bindings.items[cursor]);
                        if (g.outputs.static_slices and binding.dependency.target != null and decl.decl.kind == .@"const" and
                            array.elem.same(.byte) and array.sentinel == null and input.bytes.len == array.len() and input.pointers.len == 0)
                        {
                            try g.static_bytes.append(a, .{ .base = base, .symbol = decl.symbol, .bytes = input.bytes, .alignment = @intCast(input.alignment) });
                        }
                        for (input.pointers) |ptr| {
                            if (ptr.encoding == .callback64) {
                                for (ctx.queries.items) |target| {
                                    if (!std.mem.eql(u8, target.symbol, ptr.target)) continue;
                                    g.relocate(input.bytes.len, ptr.offset, ir.Program.functionToken(try g.functionIndex(target)));
                                    break;
                                } else return error.UnsupportedBody;
                                continue;
                            }
                            assert(ptr.encoding == .abs64);
                            const target = if (std.mem.eql(u8, ptr.target, input.name)) base else g.inputs.get(ptr.target) orelse return error.UnsupportedBody;
                            g.relocate(input.bytes.len, ptr.offset, target + ptr.target_offset);
                        }
                        if (array.storage == .frozen) for (array.storage.frozen.table.slots) |entry| {
                            if (!entry.string_descriptor) {
                                if (entry.target == .interior and g.outputs.result == .records) {
                                    const start = entry.target.interior;
                                    try g.interiors.put(a, base + start, input.bytes[start..]);
                                }
                                continue;
                            }
                            const len = std.mem.readInt(u64, input.bytes[entry.offset + 8 ..][0..8], .little);
                            const start = entry.target.interior;
                            try g.putString(base + start, input.bytes[start..][0 .. len + 1]);
                        };
                        slot.value_ptr.* = base;
                        break :blk base;
                    },
                    .string => |str| blk: {
                        if (g.prefix == sema and g.strings.count() == 0 and data.len - cursor >= 64) {
                            const n = try PrefixStrings.bind(g, sema, sema.bindings.items[cursor..], data[cursor..]);
                            if (n != 0) {
                                bound = cursor + n;
                                break :blk data[cursor];
                            }
                        }
                        const slot = if (binding.dependency.target != null) try g.inputs.getOrPut(a, decl.symbol) else null;
                        if (slot) |entry| if (entry.found_existing) break :blk entry.value_ptr.*;
                        const terminated = try str.terminated(a);
                        const bytes = terminated[0 .. terminated.len + 1];
                        const ptr = try g.mem.input(bytes, 1);
                        if (slot) |entry| entry.value_ptr.* = ptr;
                        // Arguments can snapshot named strings. Published rows
                        // may borrow literals, but named arrays own their storage.
                        const row = g.outputs.result == .table_slice and g.outputs.result.table_slice.elem == .slice;
                        if (slot == null or g.record_argument or (row and str == .literal and binding.dependency.sequence_form != .array))
                            try g.putString(ptr, bytes);
                        break :blk ptr;
                    },
                };
                try g.addSource(&sema.bindings.items[cursor], data[cursor]);
            }
            cursor += 1;
        }
        assert(cursor == sema.bindings.items.len);
        return .{ .body = body, .calls = calls.items, .data = data };
    }
};
