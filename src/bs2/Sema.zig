//! Lower one function in evaluation order. The scratch arena owns all
//! intermediate values. Bindings borrow names from this revision's files.

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

const aggregate = @import("aggregate");
const assignment_join = @import("assignment_join");
const backend = @import("backend");
const call_borrow = @import("call_borrow");
const cleanups = @import("cleanups");
const comptime_call = @import("comptime_call");
const Diagnostic = @import("diagnostic").Diagnostic;
const LookupError = @import("diagnostic").LookupError;
const Reason = @import("diagnostic").Reason;
const enum_decl = @import("enum_decl");
const enum_tags = @import("enum_tags");
const error_flow = @import("error_flow");
const expression_site = @import("expression_site");
const frontend = @import("frontend");
const Ast = frontend.Ast;
const Inst = frontend.Zir.Inst;
const ir = @import("ir");
const iteration = @import("iteration");
const namespace = @import("local_namespace");
const names = @import("names");
const PackedValue = @import("packed_value").Value;
const Location = @import("source").Location;
const subscript = @import("subscript");
const switch_cases = @import("switch_cases");
const syscall_asm = @import("syscall_asm");
const IntegerExtrema = @import("types").Extrema;
const Int = @import("types").Int;
const Literal = Int.Literal;
const Layout = @import("types").Layout;
const union_decl = @import("union_decl");
const value_flow = @import("value_flow");
const vector_scan = @import("vector_scan");
const Number = @import("wide_literal").Number;

const Comptime = @import("Comptime.zig");
const constant_data = @import("constant_data.zig");
const Files = @import("Files.zig");
const LoopWrites = @import("LoopWrites.zig");
const pointer = @import("pointer.zig");
const Pointer = pointer.Pointer;
const PointerMethod = @import("PointerMethod.zig");
const Program = @import("Program.zig");

const Sema = @This();
const RecordValue = struct {
    ty: *const Program.Record,
    ptr: ir.Ref,
    frozen: ?*const Comptime.RecordOutput = null,
    producer: ?usize = null,
    // Even a read-only projection can observe later writes through this binding.
    writer: ?Inst.Ref = null,
    borrow: enum { none, read_only, writable, immutable_data } = .none,
    // An immutable handle may keep the binding erased by its constructor.
    context_owner: ?Inst.Ref = null,
    // A nested receiver can point inside a local even if it has no fields that borrow.
    local_projection: bool = false,
    // A callee may project any slice or context, even after assignment.
    borrows_local: bool = false,
    // Independent of the record's own address. True only when the sole
    // writable table supplied to its constructor belongs to this frame.
    owns_table: bool = false,

    fn contextOwner(r: RecordValue) ?Inst.Ref {
        return if (r.writer == null and r.borrow == .none) r.context_owner else null;
    }

    fn borrowLocal(r: *RecordValue, in_loop: bool) !void {
        // On a back edge even earlier reads can observe this descriptor.
        if (r.borrow != .none or (in_loop and !r.borrows_local)) return error.UnsupportedBody;
        r.borrows_local = true;
    }

    fn writable(r: RecordValue, base: Inst.Ref) bool {
        // A const binding can still hold a mutable pointer, never a mutable copy.
        return switch (r.borrow) {
            .none => r.writer == base,
            .read_only, .immutable_data => false,
            .writable => true,
        };
    }
};
// comptime_int has no storage width. Keep these locals in the wrapper's
// arena as literals, separate from records backed by machine memory.
const ComptimeRecord = struct {
    ty: Inst.Ref,
    fields: []const aggregate.Field,
    values: ?[]const Literal = null,

    fn fieldIndex(r: ComptimeRecord, name: []const u8) !usize {
        for (r.fields, 0..) |field, index| if (std.mem.eql(u8, name, field.name)) return index;
        return error.MissingMember;
    }
};
const Table = call_borrow.Table;
const Descriptor = struct {
    ptr: ir.Ref,
    child: Program.Element.Slice,
    writable: bool = true,
    ownership: enum { owned, borrowed, returned } = .borrowed,
    local_storage: bool = false,
    table: ?Table = null,
};
const Sequence = struct {
    elem: Program.Element,
    ptr: ir.Ref,
    len: ir.Ref,
    array: bool,
    array_ptr: bool = false,
    sentinel: ?u64 = null,
    // A subslice may inherit the sentinel while changing its address.
    sentinel_binding: ?u32 = null,
    alignment: ?std.mem.Alignment = null,
    writer: Inst.Ref = .none,
    // Borrowed parameters and static data may escape. A view into this
    // frame stays local even after slicing or passing it through a call.
    local_storage: bool = false,
    // A descriptor borrowed from a table may be put back in that table.
    // Keep the original base across subslicing, independent of const.
    table: ?Table = null,
    // Only describes the initial contents, before any descriptor stores.
    nonlocal_children: bool = false,

    fn descriptorTable(seq: Sequence) ?Table {
        return if (seq.array and seq.elem == .slice) @fromBackingInt(@intCast(seq.ptr)) else seq.table;
    }

    fn sliceValue(slice: Program.Result.Slice, ref: Inst.Ref, ptr: ir.Ref, len: ir.Ref) Sequence {
        return .{
            .elem = slice.elem,
            .ptr = ptr,
            .len = len,
            .array = false,
            .sentinel = if (slice.passing.terminated()) 0 else null,
            .writer = if (slice.passing.isMutableSlice()) ref else .none,
            .alignment = slice.alignment,
        };
    }

    fn many(seq: Sequence) Many {
        return .{
            .elem = seq.elem,
            .ptr = seq.ptr,
            .writable = seq.writer != .none,
            .terminated = seq.sentinel == 0,
            .alignment = seq.alignment,
            .local_storage = seq.local_storage,
        };
    }

    fn fixedLen(seq: Sequence, s: *const Sema) !u32 {
        const len = s.knownInt(.typed(usize_type, seq.len)) orelse return error.RuntimeArgument;
        return std.math.cast(u32, len) orelse error.Overflow;
    }

    fn exactSentinel(seq: Sequence, s: *Sema) ?u64 {
        if (seq.sentinel_binding) |index| s.bindings.items[index].dependency.observed = .sentinel;
        return seq.sentinel;
    }

    fn arrayInfo(seq: Sequence, s: *Sema) !Program.ArrayInfo {
        if (seq.elem != .scalar or seq.elem.scalar == .optional) return error.UnsupportedSignature;
        return .{
            .ty = .{ .len = try seq.fixedLen(s), .elem = seq.elem.scalar },
            .mode = if (seq.array) .value else if (seq.writer == .none) .read_only else .writable,
            .sentinel = seq.exactSentinel(s),
            .alignment = seq.alignment,
        };
    }

    fn sliceInfo(seq: Sequence) !pointer.Info {
        if (seq.array or seq.array_ptr or seq.elem != .scalar or seq.elem.scalar != .integer) return error.UnsupportedSignature;
        return pointer.Info.fromPassing(seq.elem.scalar.integer, try seq.slicePassing(), seq.alignment);
    }

    fn slicePassing(seq: Sequence) !pointer.Passing {
        if ((seq.sentinel orelse 0) != 0) return error.UnsupportedSignature;
        return .forSlice(seq.writer == .none, seq.sentinel == 0);
    }
};
const Many = struct {
    elem: Program.Element,
    ptr: ir.Ref,
    writable: bool,
    is_c: bool = false,
    terminated: bool = false,
    local_storage: bool = false,
    alignment: ?std.mem.Alignment = null,
    // Only direct casts from sized storage carry an element count. A
    // slice's .ptr and many-pointer parameters are unbounded in Zig.
    extent: ?ir.Ref = null,

    fn view(ptr: Many, base: Inst.Ref, len: ir.Ref) Sequence {
        return .{
            .elem = ptr.elem,
            .ptr = ptr.ptr,
            .len = len,
            .array = false,
            .writer = if (ptr.writable) base else .none,
            .alignment = ptr.alignment,
            .local_storage = ptr.local_storage,
        };
    }

    fn info(ptr: Many) !pointer.Info {
        if (ptr.elem != .scalar or ptr.elem.scalar != .integer) return error.UnsupportedSignature;
        var ty = try pointer.Info.init(ptr.elem.scalar.integer, if (ptr.is_c) .c else .many, .{ .is_const = !ptr.writable, .allow_zero = ptr.is_c, .alignment = ptr.alignment });
        ty.terminated = ptr.terminated;
        return ty;
    }
};
// Branch scopes share the slot and its conservative escape fact. A load
// snapshots the address and, for slices, the length.
const Cursor = struct {
    slot: ir.Ref,
    elem: Program.Element,
    passing: pointer.Passing,
    optional: bool,
    local_storage: bool = false,
};
const byte = ir.Width.byte.integer();
const usize_type = Int.usize;
const Typed = struct { ref: ir.Ref, ty: Int, address: ?ir.Ref = null };
// Result locations have a type even before a store defines their SSA value.
const Variable = struct {
    ty: Program.Scalar,
    ref: ?ir.Ref,
    comptime_depth: ?u32 = null,
    enum_type: ?*const Enum = null,
    packed_type: ?PackedType = null,

    fn fromEnum(ty: *const Enum, ref: ?ir.Ref) !Variable {
        return .{ .ty = .{ .integer = try ty.runtimeTag() }, .ref = ref, .enum_type = ty };
    }

    fn operand(v: Variable, s: *Sema, rhs: Inst.Ref) !ir.Ref {
        if (v.packed_type) |ty| return s.packedRecordOperand(ty, rhs);
        if (v.enum_type) |ty| return s.enumFieldValue(ty, rhs, 0);
        return s.scalarValue(v.ty, rhs, 0);
    }
};
// Joins emit transfers in declaration order. Hash bucket order changes
// when an edit before the function renumbers its ZIR instructions.
const Variables = std.array_hash_map.Auto(Inst.Ref, Variable);
const Operand = union(enum) {
    literal: Literal,
    value: Typed,

    fn typed(ty: Int, ref: ir.Ref) Operand {
        return .{ .value = .{ .ty = ty, .ref = ref } };
    }
};
// Aliases share one declaration for the lifetime of this lowering.
pub const Enum = struct {
    const Key = struct { file: *const Files.File, index: Inst.Index };

    key: Key,
    name: ?[]const u8,
    tag: Int,
    nonexhaustive: bool,
    fields: std.array_hash_map.String(i128),

    fn scope(e: *const Enum, files: *const Files) !CallScope {
        return .{ .file_namespace = .{
            .file = files.by_path.getIndex(e.key.file.path).?,
            .container = e.key.index,
            .name = e.name orelse return error.UnsupportedEnum,
        } };
    }

    // Layout queries need only the bit count. Values need an IR carrier.
    fn runtimeTag(e: *const Enum) !Int {
        if (e.tag.bits() > 8 and !std.math.isPowerOfTwo(e.tag.bits())) return error.UnsupportedEnum;
        return e.tag;
    }
};
const NumericInfo = struct {
    bits: u16,
    signedness: ?std.lang.Signedness,

    fn init(ty: Program.TypeValue) !NumericInfo {
        if (ty == .layout_int) return .{ .bits = ty.layout_int.bits(), .signedness = ty.layout_int.signedness() };
        return switch (try ty.scalar()) {
            .integer => |int| .{ .bits = int.bits(), .signedness = int.signedness() },
            .float => |width| .{ .bits = @backingInt(width), .signedness = null },
            else => error.UnsupportedExpression,
        };
    }
};

const ErrorNames = error_flow.Capture;

// The high word is sign- or zero-extended from the logical width.
const Wide = struct { ty: Int, lo: ir.Ref, hi: ir.Ref };

const FunctionPointer = struct { ptr: ir.Ref, signature: *const Program.Signature };

const Local = union(enum) {
    undef: Program.TypeValue,
    function_pointer: FunctionPointer,
    incomplete_pointer: struct { ptr: ir.Ref, identity: ?*const Inst.Data, writable: bool, optional: bool = false, local: bool = false, base: ?Inst.Ref = null },
    wide: Wide,
    type_value: Program.TypeValue,
    record_type: Program.Argument.RecordType,
    type_id: ir.Ref,
    void_value,
    null_value,
    function: Callback,
    function_ref: Inst.Ref,
    factory: *const Files.Decl.Enclosing,
    enum_type: *const Enum,
    union_type: *const switch_cases.UnionFields,
    tagged_field: struct { ptr: ir.Ref, ty: *const Program.Record.Tagged, offset: u32 = 0, frozen: ?*const Comptime.RecordOutput = null, borrows_local: bool },
    union_value: struct { fields: *const switch_cases.UnionFields, active: usize, payload: *const Local },
    enum_literal: []const u8,
    error_literal: []const u8,
    error_identity: ir.Ref,
    captured_error: CapturedError,
    optional_error: CapturedError,
    enum_value: EnumValue,
    optional_enum: EnumValue,
    info_type,
    type_info: *const Local,
    struct_type: Program.StructFields,
    struct_info: Program.StructFields,
    field_names: Program.StructFields,
    numeric_info: NumericInfo,
    vector_info: Program.Vector,
    byte_vector: struct { mask_width: ir.Width, lane: Int = byte, operand: ir.ByteVector },
    // Eight u16 lanes, lazily zero-extended from an immutable byte snapshot.
    widened_bytes: ir.Ref,
    bool_vector: ir.Ref,
    int_vector: Program.IntVector,
    vector_storage: Sequence,
    comptime_array: struct { lane: Int, values: []?Literal },
    comptime_element: struct { lane: Int, value: *?Literal },
    selected_lanes: struct { lane: Int, mask: ir.Ref, selection: vector_scan.Selection },
    pointer_info: pointer.Info,
    array_info: Program.ArrayType,
    array_pointer_info: Program.ArrayInfo,
    sentinel_ptr: bool,
    pointer_attrs: pointer.Attributes,
    pointer_size: pointer.Size,
    pointer_alignment: ?std.mem.Alignment,
    signedness: std.lang.Signedness,
    integer: Operand,
    wide_int: Program.Argument.WideInt,
    vector_arg: Program.Argument.VectorArg,
    spill: Program.Argument.Spill,
    optional: Optional,
    optional_slice: Sequence,
    optional_many: Many,
    optional_single: OptionalSingle,
    single_slot: *OptionalSingle,
    optional_record: RecordValue,
    float_literal: f128,
    float: ir.Ref,
    pointer: Pointer,
    descriptor: Descriptor,
    cursor: *Cursor,
    wide_slot: struct { ptr: ir.Ref, ty: Int },
    integer_slot: struct { ptr: ir.Ref, ty: Int },
    slice_ptr: Many,
    boolean: ir.Ref,
    overflow: struct { wrapped: Typed, flag: ir.Ref },
    mutable_overflow: [2]Pointer,
    record: RecordValue,
    packed_value: struct { ty: PackedType, ref: ir.Ref },
    comptime_record: *ComptimeRecord,
    record_state: struct { value: *Comptime.RecordOutput, runtime_depth: u32 },
    comptime_slice: struct { value: *Sequence, runtime_depth: u32 },
    comptime_integer: struct { value: *Number, runtime_depth: u32 },
    target_cpu,
    options: []const Program.Option,
    optional_bytes: ?[]const u8,
    optional_literal: ?Literal,
    optional_string: ir.Ref,
    many_string: ir.Ref,
    process: struct {
        field: enum { minimal, args, vector, environ, block, slice },
        ptr: ir.Ref,
        len: ir.Ref,
        env_ptr: ir.Ref,
        env_len: ir.Ref,
    },
    sequence: Sequence,
    tuple: []const Local,

    // A full-width payload occupies the entire return register. The callee
    // writes its status through a final, caller-owned byte pointer instead.
    const Optional = struct { ty: Program.Payload, ref: ir.Ref, status: ?ir.Ref = null };

    fn minimal(words: [4]ir.Ref) Local {
        return .{ .process = .{ .field = .minimal, .ptr = words[0], .len = words[1], .env_ptr = words[2], .env_len = words[3] } };
    }

    fn terminatedString(ptr: ir.Ref) Local {
        return .{ .slice_ptr = .{ .ptr = ptr, .elem = .{ .scalar = .{ .integer = byte } }, .writable = false, .terminated = true } };
    }

    fn isC(local: Local) bool {
        return local == .slice_ptr and local.slice_ptr.is_c;
    }

    fn borrowed(ty: Program.Parameter, param: Inst.Index, ptr: ir.Ref) Local {
        if (ty.elem == .incomplete) return .{ .incomplete_pointer = .{ .ptr = ptr, .identity = ty.elem.incomplete, .writable = ty.passing == .writable } };
        if (ty.passing == .many_string) return .{ .many_string = ptr };
        if (ty.passing.isMany()) return .{ .slice_ptr = .{ .elem = ty.elem, .ptr = ptr, .writable = ty.passing.isMutableMany(), .is_c = ty.passing.isC(), .terminated = ty.passing.terminated(), .alignment = ty.alignment } };
        if (ty.elem == .record) return .{ .record = .{
            .ty = ty.elem.record,
            .ptr = ptr,
            .writer = if (ty.passing == .writable) param.toRef() else null,
            .borrow = if (ty.passing == .writable) .writable else .read_only,
        } };
        if (ty.elem == .slice) return .{ .descriptor = .{ .ptr = ptr, .child = ty.elem.slice, .writable = ty.passing == .writable, .table = .parameters } };
        // Scalar pointer arguments do not yet carry the caller's storage lifetime.
        return .{ .pointer = .{ .ty = ty.elem.scalar.integer, .ptr = ptr, .writable = ty.passing == .writable, .local_storage = true } };
    }

    fn strings(ptr: ir.Ref, len: ir.Ref) Local {
        return .{ .process = .{
            .field = .vector,
            .ptr = ptr,
            .len = len,
            .env_ptr = undefined,
            .env_len = undefined,
        } };
    }

    fn borrowedParameter(ty: Program.Parameter, param: Inst.Index, ptr: ir.Ref, result: Program.Result) Local {
        var value = borrowed(ty, param, ptr);
        // A pointer result takes the lifetime of its inputs at the call site.
        if (value == .pointer and result.borrowsScalar()) value.pointer.local_storage = false;
        return value;
    }

    fn optionalParameter(ty: Program.Parameter, param: Inst.Index, ptr: ir.Ref, extra: ?ir.Ref) Local {
        if (ty.passing.isSlice()) return .{ .optional_slice = Sequence.sliceValue(.{ .elem = ty.elem, .passing = ty.passing }, param.toRef(), ptr, extra.?) };
        return .{ .optional_single = .{ .ty = ty.singleType(), .ptr = ptr, .present = extra } };
    }

    fn sequenceParameter(ty: Program.Parameter, param: Inst.Index, ptr: ir.Ref, len: ir.Ref, shared: bool) Local {
        if (ty.passing == .slice_string) return .strings(ptr, len);
        return .{ .sequence = .{
            .elem = ty.elem,
            .ptr = ptr,
            .len = len,
            .array = ty.passing == .array_value,
            .array_ptr = ty.passing == .const_array or ty.passing == .mutable_array,
            .table = if (shared) .shared else if (ty.elem == .slice) @fromBackingInt(@intCast(ptr)) else null,
            .alignment = ty.alignment,
            .sentinel = if (ty.passing.terminated()) 0 else ty.array_sentinel,
            .writer = if (ty.passing.isWritableSequence()) param.toRef() else .none,
        } };
    }

    fn typed(ty: Program.Scalar, ref: ir.Ref) Local {
        return switch (ty) {
            .boolean => .{ .boolean = ref },
            .float => .{ .float = ref },
            .integer => |int| .{ .integer = Operand.typed(int, ref) },
            .optional => |payload| .{ .optional = .{ .ty = payload, .ref = ref } },
        };
    }

    fn scalarArgument(value: Local) !struct { Program.Scalar, ir.Ref } {
        return switch (value) {
            .boolean => |ref| .{ .boolean, ref },
            .optional => |opt| if (opt.status == null) .{ .{ .optional = opt.ty }, opt.ref } else error.UnsupportedSignature,
            .integer => |op| if (op == .value) .{ .{ .integer = op.value.ty }, op.value.ref } else error.UnsupportedSignature,
            else => error.UnsupportedSignature,
        };
    }
};
const Callback = union(enum) { parameter: u8, capture: u16, returned: *const Program.Argument.Callback };
const CallScope = union(enum) { lexical, local: usize, callback: Callback, producer: usize, factory: *const Files.Decl.Enclosing, file_record: u32, record_default: u32, file_namespace: Files.Namespace };

// A call lending stack bytes through a borrowed receiver needs the bodies
// of its possible callees. Store locations relative to the containing unit,
// so replay can move it without retaining the old syntax tree.
pub const Retention = struct {
    stores_descriptor: bool,
    calls_indirect: bool,
    check_indirect: ?Location,
    check_expanded: ?Location,
};

pub const Dependency = struct {
    // Inline strings and error names have no declaration. An embedded string needs
    // its file name to request this revision's bytes on replay.
    target: ?names.Path,
    scope: CallScope,
    order: u32,
    observed: enum { shape, string_bytes, sentinel },
    sequence_form: enum { pointer, slice, array },
    inferred_source: ?[]const u8,
    assigned_from: ?usize,
    // Rebind and demand the same signature as a call, but emit a LEA.
    function_address: bool,
    check_retention: ?Location,
    kind: Kind,

    // A query index survives replay; the resolved declaration does not.
    pub const TableSlot = struct { offset: u32, query: usize };

    const Kind = union(enum) {
        call: Program.Signature,
        data: Program.Array,
        string: String,
        global: Program.Global,
        error_name: []const u8,
        literal_record: struct { bytes: []const u8, alignment: u32, slots: []const TableSlot },
    };
};
const Binding = struct { dependency: Dependency, decl: Files.Decl, reached: Target = &.{} };

const String = union(enum) {
    literal: []const u8,
    embedded: struct { path: []const u8, data: [:0]const u8 },

    fn bytes(str: String) []const u8 {
        return switch (str) {
            .literal => |data| data,
            .embedded => |file| file.data,
        };
    }

    pub fn terminated(str: String, arena: Allocator) ![:0]const u8 {
        return switch (str) {
            .literal => |data| try arena.dupeSentinel(u8, data, 0),
            .embedded => |file| file.data,
        };
    }
};

const ScalarValue = union(enum) {
    info_type,
    null_value,
    integer: struct { number: Literal, ty: ?Int },
    boolean: bool,
    type_value: Program.TypeValue,
    // Replay compares bits, including signed zeros and NaN payloads.
    float_literal: u128,
    float: struct { width: ir.Width, bits: u64 },

    fn literal(x: f128) ScalarValue {
        return .{ .float_literal = @bitCast(x) };
    }

    fn isFloat(v: ScalarValue) bool {
        return v == .float or v == .float_literal;
    }

    fn number(v: ScalarValue) !Local {
        return switch (v) {
            .float_literal => |bits| .{ .float_literal = @bitCast(bits) },
            .integer => |n| .{ .integer = .{ .literal = n.number } },
            else => error.TypeMismatch,
        };
    }

    fn floatBits(v: ScalarValue, width: ir.Width, explicit: bool) !u64 {
        if (v != .float) return literalBits(try v.number(), width, explicit);
        const x = v.float;
        if (x.width == width) return x.bits;
        return convertFloat(x.width, x.bits, width, explicit);
    }

    fn binary(lhs: ScalarValue, rhs: ScalarValue, op: anytype) !ScalarValue {
        const comparison = @TypeOf(op) == std.math.CompareOperator;
        if (lhs != .float and rhs != .float) {
            const a = try floatLiteral(try lhs.number());
            const b = try floatLiteral(try rhs.number());
            if (comparison) return .{ .boolean = std.math.compare(a, op, b) };
            return .literal(try literalArithmetic(op, a, b));
        }
        const width = widerFloat(if (lhs == .float) lhs.float.width else .word, if (rhs == .float) rhs.float.width else .word);
        const bits = ir.evalFloat(width, op, try lhs.floatBits(width, false), try rhs.floatBits(width, false), true);
        if (comparison) return .{ .boolean = bits != 0 };
        return .{ .float = .{ .width = width, .bits = bits } };
    }
};
const DefaultField = struct { layout: u32, index: u32, overridden: bool };
pub const ScalarRead = struct { target: names.Path, value: ScalarValue, order: u32, default_field: ?DefaultField = null };
const Observation = struct { read: ScalarRead, reached: Target };
pub const ImportRead = struct {
    target: names.Path,
    order: u32,
    query: Query,
    result: bool,

    const EnumConstant = struct { file: []const u8, definition: []const u8, member: []const u8 };
    const LayoutScope = union(enum) { value, field: u32 };
    const LayoutRead = struct { index: u32, scope: LayoutScope };
    const Query = union(enum) { bind, has_decl: []const u8, equal: names.Path, layout: LayoutRead, enum_constant: EnumConstant, error_set: struct { set: Program.ErrorSet, argument: ?names.Path } };
};
const ImportObservation = struct { read: ImportRead, reached: Target };

arena: Allocator,
symbols: Allocator,
caller: Files.Decl,
retention: Retention,
queries: std.ArrayList(Binding),
query_depth: u32,
inline_depth: u8,
// Only enclosing runtime decisions restrict comptime writes. An inline
// loop step is back at the body's entry depth even if it emitted joins.
runtime_depth: u32,
in_loop: bool,
snapshot_loop: bool,
type_result: bool,
inline_line: ?u32,
inline_result: ?ir.Ref,
loop_return: ?struct { header: ir.Ref, carried: []const *ir.Ref, limit: ?ir.Ref, slot: u8 } = null,
loop_continue: ?struct { header: ir.Ref, target: Inst.Index, exit: ?Inst.Index, flow: iteration.Flow, limit: ?ir.Ref, step: []const Inst.Index, carried: []const *ir.Ref, keys: []const Inst.Ref, base: usize } = null,
error_names: ?*ErrorNames = null,
body_result: ?Program.Result = null,
optional_literal_result: bool,
widened_result: bool,
field_names_result: bool,
folded_return: ?*?Inst.Ref = null,
value_block: ?Inst.Index = null,
return_ptr: ?ir.Ref,
return_enum: ?*const Enum = null,
argument_enum: ?struct { call: Inst.Ref, ty: *const Enum },
deferred: std.ArrayList(Ast.Node.Index),
exit_defers: []const Inst.Index,
error_defers: ?[]const Inst.Index = null,
early_returns: std.ArrayList(struct { split: ir.Ref, yes: ir.Ref }),
namespaces: std.ArrayList(namespace.Namespace),
files: *Files,
file: *const Files.File,
values: std.ArrayList(ir.Value),
arguments: std.ArrayList(ir.Ref),
blocks: std.ArrayList(ir.Block),
failures: std.ArrayList(DeferredError),
bindings: std.ArrayList(Binding),
scalars: std.ArrayList(Observation),
imports: std.ArrayList(ImportObservation),
evaluation: *Comptime,
receivers: std.AutoHashMapUnmanaged(struct { *const Files.File, Inst.Index }, *const Comptime.RecordOutput),
incomplete_types: std.AutoHashMapUnmanaged(*const Inst.Data, Files.Namespace),
pointer_layouts: std.AutoHashMapUnmanaged(*const Inst.Data, ?PointerLayout),
arrays: std.AutoHashMapUnmanaged(struct { *const Files.File, Inst.Index }, Program.Array),
comptime_argument: bool,
evaluations: std.ArrayList(struct { order: u32, reached: Target }),
outer: ?*Sema,
error_file: ?*const Files.File,
next_order: u32,
replaying: bool,
reads: std.ArrayList(Program.Read),
locals: std.AutoHashMapUnmanaged(Inst.Ref, Local),
scratch_tables: std.AutoHashMapUnmanaged(Table, call_borrow.ScratchTable),
resolved_enums: std.AutoHashMapUnmanaged(Enum.Key, *const Enum),
variables: Variables,
location: Location,
reason: ?Reason,
baseline: Ast.Node.Index,
diagnostic: ?Diagnostic,
failed_decl: ?Failure,
failed_expr: ?Failure,
failed_stmt: ?Failure,
rejected: ?struct { ref: Inst.Ref, value: Local },

// Unlike location (the lowering cursor), this identifies a declaration
// even when signature checking fails before the body starts.
pub const Failure = struct {
    file: *const Files.File,
    node: Ast.Node.Index,

    fn init(decl: Files.Decl) Failure {
        return .{ .file = decl.file, .node = decl.decl.src_node };
    }
};

pub fn failedDeclaration(s: *const Sema) Failure {
    return s.failed_decl orelse .init(s.caller);
}

// Save the innermost source-bearing instruction only on failure. Outer
// conversions and lookups can still supply a more specific diagnostic.
fn expressionFailure(s: *Sema, file: *const Files.File, baseline: Ast.Node.Index, ref: Inst.Ref) void {
    if (s.diagnostic != null or s.failed_expr != null or s.failed_decl != null) return;
    const node = expression_site.instruction(file.program.zir, baseline, ref) orelse return;
    s.failed_expr = .{ .file = file, .node = node };
}

pub fn failureDiagnostic(s: *const Sema, err: anyerror) ?Diagnostic {
    if (s.diagnostic) |d| return d;
    if (err == error.OutOfMemory) return null;
    if (s.failed_expr) |expr| return sourceDiagnostic(expr.file, expr.file.program.tree.nodeToSpan(expr.node), s.reason orelse .{ .expression_failure = err });
    const stmt = s.failed_stmt orelse return null;
    return sourceDiagnostic(stmt.file, stmt.file.program.tree.nodeToSpan(stmt.node), .{ .statement_failure = err });
}

// The statement cursor alone isn't evidence: AstGen can omit a statement
// or emit several effects for one. Only report a matched effect on unwind.
fn statementFailure(s: *Sema, stmt: Ast.Node.Index) void {
    if (s.failed_stmt != null or s.failed_decl != null or s.reason != null) return;
    s.failed_stmt = .{ .file = s.file, .node = stmt };
}

fn localTypeFailure(s: *Sema, local: Ast.full.VarDecl, err: anyerror) anyerror {
    if (err != error.UnsupportedSignature or s.diagnostic != null or s.failed_expr != null or s.failed_decl != null) return err;
    const tree = &s.file.program.tree;
    const init_node = local.ast.init_node.unwrap().?;
    var buf: [2]Ast.Node.Index = undefined;
    const literal = if (tree.fullArrayInit(&buf, init_node)) |array|
        array.ast.type_expr.unwrap()
    else if (tree.fullStructInit(&buf, init_node)) |record|
        record.ast.type_expr.unwrap()
    else
        null;
    s.failed_expr = .{ .file = s.file, .node = literal orelse local.ast.type_node.unwrap() orelse init_node };
    return err;
}

fn signatureFailure(s: *Sema, decl: Files.Decl, site: Program.generic.Site, err: anyerror) anyerror {
    s.failed_decl = .init(decl);
    if (err != error.UnsupportedSignature or s.diagnostic != null or s.failed_expr != null) return err;
    const tree = &decl.file.program.tree;
    var buf: [1]Ast.Node.Index = undefined;
    const proto = tree.fullFnProto(&buf, decl.decl.src_node) orelse return err;
    const span = switch (site) {
        .declaration => return err,
        .result => tree.nodeToSpan(proto.ast.return_type.unwrap() orelse return err),
        .parameter => |index| blk: {
            // anytype occupies a ZIR parameter but has no AST type node.
            var it = proto.iterate(tree);
            for (0..index) |_| _ = it.next() orelse return err;
            const param = it.next() orelse return err;
            if (param.type_expr) |ty| break :blk tree.nodeToSpan(ty);
            break :blk tree.tokenToSpan(param.anytype_ellipsis3 orelse return err);
        },
    };
    s.report(decl.file, span, .{ .expression_failure = err });
    return err;
}

pub fn init(arena: Allocator, symbols: Allocator, files: *Files, caller: Files.Decl, evaluation: *Comptime) Sema {
    return .{
        .arena = arena,
        .symbols = symbols,
        .caller = caller,
        .retention = .{ .stores_descriptor = false, .calls_indirect = false, .check_indirect = null, .check_expanded = null },
        .queries = .empty,
        .query_depth = 0,
        .inline_depth = 0,
        .runtime_depth = 0,
        .in_loop = false,
        .snapshot_loop = false,
        .type_result = false,
        .inline_line = null,
        .inline_result = null,
        .optional_literal_result = false,
        .widened_result = false,
        .field_names_result = false,
        .return_ptr = null,
        .argument_enum = null,
        .deferred = .empty,
        .exit_defers = &.{},
        .early_returns = .empty,
        .namespaces = .empty,
        .files = files,
        .file = caller.file,
        .values = .empty,
        .arguments = .empty,
        .blocks = .empty,
        .failures = .empty,
        .bindings = .empty,
        .scalars = .empty,
        .imports = .empty,
        .evaluation = evaluation,
        .receivers = .empty,
        .incomplete_types = .empty,
        .pointer_layouts = .empty,
        .arrays = .empty,
        .comptime_argument = false,
        .evaluations = .empty,
        .outer = null,
        .error_file = null,
        .next_order = 0,
        .replaying = false,
        .reads = .empty,
        .locals = .empty,
        .scratch_tables = .empty,
        .resolved_enums = .empty,
        .variables = .empty,
        .location = undefined,
        .reason = null,
        .baseline = undefined,
        .diagnostic = null,
        .failed_decl = null,
        .failed_expr = null,
        .failed_stmt = null,
        .rejected = null,
    };
}

pub const Target = []const Files.Namespace;

pub fn visit(s: *Sema, target: Target) !void {
    try s.evaluations.append(s.arena, .{ .order = s.next_order, .reached = target });
    s.next_order += 1;
}

pub fn orderedTargets(s: *const Sema, targets: *std.ArrayList(Target)) !void {
    try targets.resize(s.arena, s.queries.items.len + s.bindings.items.len + s.scalars.items.len + s.imports.items.len + s.evaluations.items.len);
    for (s.queries.items) |binding| targets.items[binding.dependency.order] = binding.reached;
    for (s.bindings.items) |binding| targets.items[binding.dependency.order] = binding.reached;
    for (s.scalars.items) |scalar| targets.items[scalar.read.order] = scalar.reached;
    for (s.imports.items) |imp| targets.items[imp.read.order] = imp.reached;
    for (s.evaluations.items) |v| targets.items[v.order] = v.reached;
}

pub fn checkDeclaration(s: *Sema, i: Inst.Index) !void {
    const p = &s.file.program;
    s.baseline = s.caller.decl.src_node;
    s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(s.baseline))).?;
    _ = try s.checkBlock(s.caller, i, s.baseline, null);
}

fn checkBlock(s: *Sema, owner: Files.Decl, block: Inst.Index, node: Ast.Node.Index, result: ?Program.Result) !bool {
    const bits = (try s.evaluate(owner, block, node)).bits;
    if (bits == 0) return false;
    if (s.evaluation.depth != 0 and result != null and result.?.fallible()) {
        try s.endReturn(try s.coerce(.{ .literal = bits & 255 }, result.?.storage().integer()));
        return true;
    }
    const p = &owner.file.program;
    const ref: Inst.Ref = @fromBackingInt(@intCast(bits >> 8));
    const failure = ref.toIndex().?;
    const baseline = if (p.tag(block) == .declaration) node else s.baseline;
    s.report(owner.file, p.tree.nodeToSpan(p.data(failure).pl_node.src_node.toAbsolute(baseline)), .comptime_error);
    return error.ComptimeError;
}

const CapturedError = struct { names: *ErrorNames, ref: ir.Ref };
pub const DeferredError = struct {
    const Message = union(enum) { literal, capture: CapturedError, bytes: struct { ptr: ir.Ref, len: u32 } };

    block: usize,
    diagnostic: Diagnostic,
    message: Message,
};

fn compileErrorDiagnostic(file: *const Files.File, baseline: Ast.Node.Index, i: Inst.Index) !Diagnostic {
    const p = &file.program;
    const data = p.data(i).un_node;
    const message = data.operand.toIndex() orelse return error.UnsupportedBody;
    if (p.tag(message) != .str) return error.UnsupportedBody;
    return sourceDiagnostic(file, p.tree.nodeToSpan(data.src_node.toAbsolute(baseline)), .{ .lowering = p.data(message).str.get(p.zir) });
}

fn compileError(s: *Sema, i: Inst.Index) error{ UnsupportedBody, ComptimeError } {
    s.diagnostic = try compileErrorDiagnostic(s.file, s.baseline, i);
    return error.ComptimeError;
}

fn checkConstantError(s: *Sema, file: *const Files.File, decl: Program.Decl) !void {
    const body = decl.value_body orelse return;
    const ref = file.program.result(body) catch return;
    const i = ref.toIndex() orelse return;
    if (file.program.tag(i) != .compile_error) return;
    s.diagnostic = try compileErrorDiagnostic(file, decl.src_node, i);
    return error.ComptimeError;
}

// A nested call can decide the branch after this function has been lowered.
// Only interpreted bodies may defer an error until execution reaches its block.
fn endCompileError(s: *Sema, i: Inst.Index) !void {
    if (s.evaluation.depth == 0 or s.query_depth != 0 or s.inline_depth != 0) return s.compileError(i);
    const p = &s.file.program;
    const data = p.data(i).un_node;
    const msg = data.operand.toIndex() orelse return error.UnsupportedBody;
    if (p.tag(msg) == .block_comptime) {
        const extra = p.zir.extraData(Inst.BlockComptime, p.data(msg).pl_node.payload_index);
        const body = p.zir.bodySlice(extra.end, extra.data.body_len);
        if (body.len < 2 or try p.exitTarget(body[body.len - 1], .break_inline) != msg) return error.UnsupportedBody;
        const root = body[body.len - 2];
        if (try p.result(body) != root.toRef()) return error.UnsupportedBody;
        var message: DeferredError.Message = undefined;
        if (body.len == 2 and p.tag(root) == .error_name) {
            const value = s.locals.get(p.data(root).un_node.operand) orelse return error.UnsupportedBody;
            if (value != .captured_error) return error.UnsupportedBody;
            message = .{ .capture = value.captured_error };
        } else if (p.tag(root) == .array_cat) {
            for (body[0 .. body.len - 1]) |part| switch (p.tag(part)) {
                .str, .int, .array_type, .validate_array_init_ty, .array_init_elem_type, .array_init_ref, .array_cat => {},
                else => return error.UnsupportedBody,
            };
            const seq = (try s.infer(root.toRef(), 0, null)).sequence;
            if (seq.elem != .scalar or seq.elem.scalar != .integer or seq.elem.scalar.integer != byte) return error.TypeMismatch;
            message = .{ .bytes = .{ .ptr = seq.ptr, .len = try seq.fixedLen(s) } };
        } else return error.UnsupportedBody;
        try s.failures.append(s.arena, .{
            .block = s.blocks.items.len,
            .diagnostic = sourceDiagnostic(s.file, p.tree.nodeToSpan(data.src_node.toAbsolute(s.baseline)), .comptime_error),
            .message = message,
        });
    } else {
        try s.failures.append(s.arena, .{ .block = s.blocks.items.len, .diagnostic = try compileErrorDiagnostic(s.file, s.baseline, i), .message = .literal });
    }
    try s.endTrap();
}

/// Lower an expression or statement block without emitting its calls, storage or
/// relocations into the caller's runtime body.
pub fn wrapComptime(s: *Sema, parent: *Sema, root: Inst.Index, outputs: *Comptime.Outputs) !ir.Function {
    const result = &outputs.result;
    const p = &s.file.program;
    if (p.tag(root) == .ptr_type and p.data(root).ptr_type.flags.has_align and s.caller.instance.len != 0) {
        // Dependent result types run in the callee's scope, without any runtime arguments.
        s.beginFunction();
        const info = p.zir.getFnInfo((try p.result(s.caller.decl.value_body.?)).toIndex().?);
        const sig: Program.Signature = .init(s.caller.instance.len, undefined, s.caller.instance);
        for (s.caller.instance) |arg| if (arg == .tuple or arg == .inline_tuple or arg == .inline_mask or arg == .inline_vector) return error.UnsupportedSignature;
        try s.bindInstance(info.param_body[0..info.total_params_len], &sig, &.{});
        const extra = p.zir.extraData(Inst.PtrType, p.data(root).ptr_type.payload_index);
        var alignment = p.zir.refSlice(extra.end, 1)[0];
        if (alignment.toIndex()) |block| if (p.tag(block) == .block) {
            const cond = try p.conditional(block);
            const edge = try s.branch(cond.condition, 0);
            if (edge != .known) return error.RuntimeArgument;
            const arm = if (edge.known) cond.yes else cond.no;
            for (arm[0 .. arm.len - 1]) |step| switch (p.tag(step)) {
                .optional_payload_unsafe, .ref, .dbg_stmt, .as_node, .align_of, .int => {},
                .field_call, .call => if (p.callStatement(step)) return error.UnsupportedSignature,
                else => return error.UnsupportedSignature,
            };
            alignment = try p.result(arm);
            // AstGen pushes the u29 result location into the arms. Check the
            // interpreted value with byteAlignment, after the method returns.
            if (alignment.toIndex()) |i| if (p.tag(i) == .as_node) {
                const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
                if (cast.dest_type == .u29_type) alignment = cast.operand;
            };
        };
        const word = try s.expression(alignment, 0, usize_type);
        try s.endReturn(try s.coerce(word, usize_type));
        result.* = .{ .direct = .{ .word = .{ .scalar = .{ .integer = usize_type } } } };
        return s.finish(.qword);
    }
    // A declaration initializer has its own ZIR scope, even when the
    // requesting expression happens to live in the same file.
    const initializer = (p.tag(root) == .block or p.tag(root) == .switch_block or error_flow.isCall(p.tag(root))) and
        std.mem.findScalar(Inst.Index, s.caller.decl.value_body orelse &.{}, root) != null;
    const enum_field = p.tag(root) == .break_inline;
    if (initializer or enum_field or p.tag(root) == .declaration) {
        s.baseline = if (enum_field) blk: {
            const decl = p.zir.getEnumDecl(try p.exitTarget(root, .break_inline));
            if (decl.tag_type_body) |body| if (body[body.len - 1] == root) break :blk decl.arg_baseline_src_node;
            break :blk decl.fields_baseline_src_node;
        } else s.caller.decl.src_node;
        s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(s.baseline))).?;
    } else {
        s.outer = parent;
        s.argument_enum = parent.argument_enum;
        s.baseline = parent.baseline;
        s.location = parent.location;
        try s.namespaces.appendSlice(s.arena, parent.namespaces.items);
    }
    var buf: [2]Ast.Node.Index = undefined;
    switch (p.tag(root)) {
        .declaration => {
            const decl = try comptime_call.decodeDeclaration(p.tree, p.zir, root, &buf);
            result.* = .{ .direct = .{ .word = .plain_void } };
            return s.wrapBlock(decl.statements, decl.body);
        },
        .block_comptime => {
            const node = p.data(root).pl_node.src_node.toAbsolute(s.baseline);
            const body = try comptime_call.blockBody(p.tree, p.zir, node, root);
            const statements = p.tree.blockStatements(&buf, p.tree.nodeData(node).node) orelse return error.UnsupportedBody;
            result.* = .{ .direct = .{ .word = .plain_void } };
            return s.wrapBlock(statements, body);
        },
        .field_call, .block => |tag| receiver: {
            if (initializer) break :receiver;
            // An orelse expression tests the call and unwraps its saved result.
            const method = if (tag == .field_call) root else blk: {
                const test_inst = (try p.conditional(root)).condition.toIndex() orelse return error.UnsupportedBody;
                if (p.tag(test_inst) != .is_non_null) return error.UnsupportedBody;
                const call = p.data(test_inst).un_node.operand.toIndex() orelse return error.UnsupportedBody;
                if (p.tag(call) != .field_call) break :receiver;
                break :blk call;
            };
            const ref = p.zir.extraData(Inst.FieldCall, p.data(method).pl_node.payload_index).data.obj_ptr;
            if (parent.locals.get(ref)) |local| if (local == .record_state) {
                const state = local.record_state;
                if (parent.runtime_depth != state.runtime_depth or parent.query_depth != 0) return error.RuntimeArgument;
                const ptr = try s.materializeRecord(state.value);
                try s.locals.put(s.arena, ref, .{ .record = .{ .ptr = ptr, .ty = state.value.ty, .writer = ref } });
                outputs.receiver = .{ .ptr = ptr, .state = state.value };
            };
        },
        else => {},
    }
    const call: CallResult = if (error_flow.isCall(p.tag(root)))
        try s.callResult(root, 0, .{ .names = parent.error_names })
    else blk: {
        const value = if (enum_field)
            try s.infer(p.data(root).@"break".operand, 0, null)
        else if (initializer) try s.initializerValue(root) else try s.infer(root.toRef(), 0, null);
        if (initializer and value == .sequence) {
            const seq = value.sequence;
            if (!seq.array or seq.sentinel != null or seq.elem != .scalar or seq.elem.scalar != .integer) return error.UnsupportedExpression;
            const size = (try seq.elem.layout().array(try seq.fixedLen(s))).size;
            if (size == 0 or size > Comptime.max_values) return error.NoSpaceLeft;
            result.* = .{ .array = .{ .lane = seq.elem.scalar.integer, .size = size } };
            try s.endReturn(seq.ptr);
            return s.finish(.qword);
        }
        if (enum_field and value == .type_value) break :blk .{ .type_value = value.type_value };
        if (value == .null_value) break :blk .null_value;
        if (value == .float_literal) break :blk .{ .float_literal = value.float_literal };
        if (literalNumber(value)) |n| break :blk .{ .literal = n };
        const ty, const ref = try s.localWord(value);
        break :blk .{ .emitted = .{ .ty = .{ .scalar = ty }, .value = ref } };
    };
    if (call == .enum_value or call == .optional_enum) {
        // Resolve the declaration in the parent so its identity survives
        // the temporary graph. The interpreter carries only the bits.
        const optional = call == .optional_enum;
        const e = if (optional) call.optional_enum else call.enum_value;
        const name = if (e.ty.name) |name| try parent.arena.dupe(u8, name) else null;
        const ty = try parent.fileEnum(e.ty.key.file, e.ty.key.index, name);
        result.* = .{ .direct = .{ .enumeration = .{ .ty = ty, .optional = optional } } };
        try s.endReturn(e.ref);
        return s.finish(if (optional) .qword else Program.storageWidth(ty.tag));
    }
    if (call != .emitted) {
        result.* = .{ .direct = switch (call) {
            .null_value => .null_value,
            .literal => |x| .{ .literal = if (x == .spill) .{ .spill = try x.spill.clone(parent.arena) } else x },
            .float_literal => |x| .{ .float_literal = x },
            .optional_literal => |x| .{ .optional_literal = x },
            .optional_int => |n| .{ .optional_int = n },
            .type_value => |ty| .{ .type_value = ty },
            .field_names => |fields| .{ .field_names = fields },
            .vector => |v| .{ .vector = .{ .lane = v.lane, .values = try parent.arena.dupe(Literal, v.values) } },
            else => return error.UnsupportedSignature,
        } };
        try s.endReturn(try s.coerce(.{ .literal = 0 }, byte));
        return s.finish(.byte);
    }
    const emitted = call.emitted;
    if (emitted.ty == .record and emitted.ty.record.fileOwned()) {
        result.* = .{ .record = emitted.ty.record };
    } else if (emitted.ty.wideOptional()) {
        if (emitted.ty.scalar.optional != .integer) return error.UnsupportedSignature;
        result.* = .{ .wide = .{ .ty = emitted.ty.scalar.optional.integer, .status = emitted.result_ptr orelse return error.UnsupportedSignature } };
    } else {
        if (emitted.ty.indirectLayout() != null) return error.UnsupportedSignature;
        result.* = .{ .direct = .{ .word = emitted.ty } };
    }
    try s.endReturn(emitted.value);
    return s.finish(s.values.items[emitted.value].width);
}

fn initializerValue(s: *Sema, root: Inst.Index) !Local {
    const p = &s.file.program;
    if (p.tag(root) == .block) return s.initializerOperand(root.toRef());
    const block = p.zir.getSwitchBlock(root);
    const sel = try switch_cases.selectFallback(block);
    // Even an unused key can have effects. Evaluate it exactly once.
    const key = try s.initializerOperand(block.main_operand);
    if (sel.captures_payload) try s.locals.put(s.arena, (block.payload_capture_placeholder.unwrap() orelse root).toRef(), key);
    defer s.endSelection(root, sel);
    return s.infer(try sel.expression(p.zir, root), 0, null);
}

fn initializerOperand(s: *Sema, ref: Inst.Ref) !Local {
    const p = &s.file.program;
    const i = ref.toIndex() orelse return s.infer(ref, 0, null);
    if (p.tag(i) != .block) return s.infer(ref, 0, null);
    const node = p.data(i).pl_node.src_node.toAbsolute(s.baseline);
    var buf: [2]Ast.Node.Index = undefined;
    const statements = p.tree.blockStatements(&buf, node) orelse return s.infer(ref, 0, null);
    const body = p.blockBody(i);
    if (statements.len == 0 or p.tree.nodeTag(statements[statements.len - 1]) != .@"break" or
        body.len == 0 or try p.breakTarget(body[body.len - 1]) != i) return error.UnsupportedBody;

    const base = s.deferred.items.len;
    defer s.deferred.shrinkRetainingCapacity(base);
    var work: std.ArrayList(Ast.Node.Index) = .empty;
    for (statements[0 .. statements.len - 1]) |stmt| {
        if (p.tree.nodeTag(stmt) == .@"defer") {
            try s.deferred.append(s.arena, stmt);
        } else try work.append(s.arena, stmt);
    }
    if (try s.wrapStatements(work.items, body, 0)) return error.UnsupportedExpression;
    // Save the literal or IR definition, never the load instruction.
    const value = try s.infer(try p.result(body), 0, null);
    try s.emitActions(base, cleanups.firstRun(p.zir, body), false);
    return value;
}

// A failed try carries its ZIR reference above the low status byte.
fn wrapBlock(s: *Sema, statements: []const Ast.Node.Index, body: []const Inst.Index) !ir.Function {
    if (!try s.wrapStatements(statements, body, 0)) {
        try s.endReturn(try s.coerce(.{ .literal = 0 }, usize_type));
    }
    return s.finish(.qword);
}

fn discardRhs(tree: Ast, stmt: Ast.Node.Index) ?Ast.Node.Index {
    if (tree.nodeTag(stmt) != .assign) return null;
    const lhs, const rhs = tree.nodeData(stmt).node_and_node;
    if (tree.nodeTag(lhs) != .identifier or !std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(lhs)), "_")) return null;
    return rhs;
}

// AstGen emits one ensure_result_non_error per anonymous tuple element.
// Keep the statement open until its last operand, without building a tuple.
fn discardOperand(s: *Sema, stmt: Ast.Node.Index, inst: Inst.Index, index: *usize) ?Ast.Node.Index {
    const p = &s.file.program;
    const tree = p.tree;
    const rhs = ungroup(tree, discardRhs(tree, stmt) orelse return null);
    var buf: [2]Ast.Node.Index = undefined;
    const tuple = tree.fullArrayInit(&buf, rhs) orelse return rhs;
    if (tuple.ast.type_expr != .none or index.* >= tuple.ast.elements.len) return null;
    const element = ungroup(tree, tuple.ast.elements[index.*]);
    if (p.data(inst).un_node.src_node.toAbsolute(s.baseline) != element) return null;
    index.* += 1;
    if (index.* == tuple.ast.elements.len) index.* = 0;
    return element;
}

// AstGen inlines unlabeled blocks in a comptime scope. Match its flat
// instruction stream without copying the common, already flat case.
fn flattenBlocks(s: *Sema, nodes: []const Ast.Node.Index, flat: *std.ArrayList(Ast.Node.Index), depth: u32) !bool {
    if (depth >= 64) return error.ExpressionTooDeep;
    const tree = s.file.program.tree;
    var start: usize = 0;
    for (nodes, 0..) |node, i| {
        var buf: [2]Ast.Node.Index = undefined;
        const inner = tree.blockStatements(&buf, node) orelse continue;
        if (tree.isTokenPrecededByTags(tree.nodeMainToken(node), &.{ .identifier, .colon })) return error.UnsupportedBody;
        try flat.appendSlice(s.arena, nodes[start..i]);
        if (!try s.flattenBlocks(inner, flat, depth + 1)) try flat.appendSlice(s.arena, inner);
        start = i + 1;
    }
    if (start == 0) return false;
    try flat.appendSlice(s.arena, nodes[start..]);
    return true;
}

fn wrapStatements(s: *Sema, nodes: []const Ast.Node.Index, body: []const Inst.Index, depth: u32) anyerror!bool {
    var flat: std.ArrayList(Ast.Node.Index) = .empty;
    const statements = if (try s.flattenBlocks(nodes, &flat, depth)) flat.items else nodes;
    const p = &s.file.program;
    const tree = p.tree;
    var count: usize = 0;
    var discarded: usize = 0;
    var components: aggregate.Stores = .empty;
    for (body, 0..) |i, index| {
        // AstGen suppresses dbg_var_* in a comptime scope. Match each
        // statement at its effect, not at calls computing its operands.
        switch (p.tag(i)) {
            .call, .field_call, .builtin_call => if (!p.callStatement(i)) continue,
            .validate_const, .store_node, .validate_ptr_array_init, .validate_ptr_struct_init, .store_to_inferred_ptr, .ensure_result_used, .ensure_result_non_error, .compile_error, .@"unreachable", .set_eval_branch_quota, .set_runtime_safety, .memset, .memcpy, .memmove => {},
            else => continue,
        }
        if (count == statements.len) return error.UnsupportedBody;
        if (discarded != 0 and p.tag(i) != .ensure_result_non_error) return error.UnsupportedBody;
        const stmt = ungroup(tree, statements[count]);
        if (p.tag(i) == .store_node and tree.nodeTag(stmt) == .simple_var_decl and try components.collect(s.arena, &p.zir, i)) continue;
        if (p.tag(i) == .store_node and tree.fullFor(stmt) != null) {
            try s.checkCounter(p.storeOperands(i));
            continue;
        }
        count += 1;
        s.location = p.lines.location(tree.tokenStart(tree.firstToken(stmt))).?;
        if (tree.nodeTag(stmt) == .simple_var_decl) {
            const local = tree.simpleVarDecl(stmt);
            if (local.comptime_token != null) return error.UnsupportedBody;
            if (tree.tokenTag(local.ast.mut_token) == .keyword_const) {
                if (p.tag(i) != .validate_const) return error.UnsupportedBody;
                const ref = p.data(i).un_node.operand;
                const init_node = local.ast.init_node.unwrap().?;
                if (tree.nodeTag(init_node) == .@"try") {
                    if (try s.lowerTry(init_node, ref.toIndex() orelse return error.UnsupportedBody, null, .payload)) return true;
                } else if (namespace.structIndex(&p.zir, ref)) |owner| {
                    const ns = p.zir.getStructDecl(owner);
                    if (ns.decls.len != 0) try s.registerLocal(.{
                        .name = tree.tokenSlice(local.ast.mut_token + 1),
                        .owner = owner,
                        .decls = ns.decls,
                        .captures = ns.captures,
                    });
                    try s.locals.put(s.arena, ref, .{ .type_value = .{ .ref = ref } });
                } else try s.bindLocal(ref);
            } else if (p.tag(i) == .store_to_inferred_ptr) {
                const store = p.storeOperands(i);
                const ptr = store.lhs.toIndex() orelse return error.UnsupportedBody;
                if (p.tag(ptr) != .alloc_inferred_comptime_mut or index + 1 >= body.len) return error.UnsupportedBody;
                const resolved = body[index + 1];
                if (p.tag(resolved) != .resolve_inferred_alloc or p.data(resolved).un_node.operand != store.lhs) return error.UnsupportedBody;
                if (s.folded_return != null) {
                    const value = try s.infer(store.rhs, 0, null);
                    try s.bindComptimeInteger(resolved.toRef(), literalNumber(value) orelse return error.UnsupportedBody);
                    continue;
                }
                const initial = try s.inferVariable(resolved.toRef(), store.rhs) orelse continue;
                try s.variables.put(s.arena, resolved.toRef(), initial);
            } else {
                const store: Inst.Bin = switch (p.tag(i)) {
                    .validate_ptr_array_init, .validate_ptr_struct_init => .{ .lhs = aggregate.Stores.destination(&p.zir, i), .rhs = i.toRef() },
                    .store_node => p.storeOperands(i),
                    else => return error.UnsupportedBody,
                };
                const ptr = store.lhs.toIndex() orelse return error.UnsupportedBody;
                if (p.tag(ptr) != .alloc_comptime_mut) return error.UnsupportedBody;
                const target = p.data(ptr).un_node.operand;
                if (namespace.structIndex(&p.zir, target)) |owner| if (try p.recordType(owner) == null) {
                    const decl = p.zir.getStructDecl(owner);
                    if (decl.decls.len != 0) return error.UnsupportedDeclaration;
                    var it = decl.iterateFields();
                    while (it.next()) |field| if (field.type_body.len != 1) return error.UnsupportedDeclaration;
                    const fields = try aggregate.fields(&p.zir, owner, try s.arena.alloc(aggregate.Field, decl.field_names.len));
                    for (fields) |field| if (field.ty != .comptime_int_type) return error.UnsupportedDeclaration;
                    const record = try s.arena.create(ComptimeRecord);
                    record.* = .{ .ty = target, .fields = fields };
                    try s.assignComptimeRecord(record, store.rhs);
                    try s.locals.put(s.arena, store.lhs, .{ .comptime_record = record });
                    continue;
                };
                if (s.folded_return != null and store.rhs == .undef) if (target.toIndex()) |t| if (p.tag(t) == .array_type or p.tag(t) == .array_type_sentinel) {
                    const array = try p.arrayType(target);
                    if (array.sentinel != .none) return error.UnsupportedBody;
                    const query: LayoutQuery = .{ .sema = s, .file = s.file };
                    const len = try query.length(array.len, 0);
                    const lane = try (try s.boundType(array.elem_type)).integer();
                    if (lane.bits() == 0 or lane.bits() > 64 or len > max_vector_lanes) return error.UnsupportedBody;
                    const values = try s.arena.alloc(?Literal, len);
                    @memset(values, null);
                    try s.locals.put(s.arena, store.lhs, .{ .comptime_array = .{ .lane = lane, .values = values } });
                    continue;
                };
                const initial_value = try s.typedAggregate(target, store.rhs, &components);
                if (initial_value) |initial| {
                    try s.bindMutableAggregate(store.lhs, initial);
                    continue;
                }
                const ty = try s.localScalar(try s.boundType(target));
                const value = try s.initialScalar(ty, store.rhs);
                try s.variables.put(s.arena, store.lhs, .{ .ty = ty, .ref = value });
            }
            continue;
        }
        switch (p.tag(i)) {
            .memset, .memcpy, .memmove => try s.lowerMemory(i, stmt),
            .set_runtime_safety => try s.checkRuntimeSafety(i, stmt),
            .set_eval_branch_quota => {
                const data = p.data(i).un_node;
                // Raising the budget before interpretation is sound only
                // before any statement could have consumed it.
                if (count != 1 or data.src_node.toAbsolute(s.baseline) != stmt) return error.UnsupportedBody;
                try s.raiseQuota(data.operand);
            },
            .store_node => {
                if (!iteration.assignment(tree, stmt)) return error.UnsupportedBody;
                const store = p.storeOperands(i);
                if (s.locals.get(store.lhs)) |local| switch (local) {
                    .comptime_record => |record| {
                        try s.assignComptimeRecord(record, store.rhs);
                        continue;
                    },
                    .comptime_integer => {},
                    else => return error.TypeMismatch,
                };
                try s.assign(store, null);
            },
            .call, .field_call, .builtin_call => {
                if (!error_flow.callSyntax(tree, stmt)) return error.UnsupportedBody;
                if (try s.statementCall(i, stmt)) return true;
            },
            .ensure_result_non_error => {
                const rhs = s.discardOperand(stmt, i, &discarded) orelse return error.UnsupportedBody;
                if (discarded != 0) count -= 1;
                const ref = p.data(i).un_node.operand;
                if (tree.nodeTag(rhs) == .@"try") {
                    if (try s.lowerTry(rhs, ref.toIndex() orelse return error.UnsupportedBody, null, .discard)) return true;
                } else try s.bindDiscard(ref);
            },
            .ensure_result_used => {
                if (tree.fullFor(stmt) != null or tree.fullWhile(stmt) != null) {
                    const loop = p.data(i).un_node.operand.toIndex() orelse return error.UnsupportedBody;
                    if (try s.lowerLoop(stmt, loop, .plain_void, null)) return error.UnsupportedBody;
                    continue;
                }
                if (tree.nodeTag(stmt) == .@"try") {
                    const unwrap = p.data(i).un_node.operand.toIndex() orelse return error.UnsupportedBody;
                    if (try s.lowerTry(stmt, unwrap, null, .statement)) return true;
                    continue;
                }
                const block = p.data(i).un_node.operand.toIndex() orelse return error.UnsupportedBody;
                if (try s.statementIf(block, stmt, null, depth)) return true;
            },
            .compile_error, .@"unreachable" => {
                try s.blockFailure(i);
                return true;
            },
            else => return error.UnsupportedBody,
        }
    }
    if (count != statements.len or components.values.count() != 0) return error.UnsupportedBody;
    return false;
}

fn statementCall(s: *Sema, inst: Inst.Index, stmt: Ast.Node.Index) !bool {
    if (s.folded_return != null) {
        // A folded function has no runtime frame to execute side effects.
        const value = try s.evaluate(s.caller, inst, stmt);
        if (value.result != .word or value.result.word != .plain_void) return error.TypeMismatch;
        return false;
    }
    switch ((try s.emitCall(inst, 0)).ty) {
        .plain_void => return false,
        .never => {
            try s.endTrap();
            return true;
        },
        else => return error.TypeMismatch,
    }
}

fn assignComptimeRecord(s: *Sema, record: *ComptimeRecord, rhs: Inst.Ref) !void {
    if (rhs == .undef) {
        record.values = null;
        return;
    }
    const i = rhs.toIndex() orelse return error.TypeMismatch;
    const initializer = try aggregate.structInit(&s.file.program.zir, i, try s.arena.alloc(aggregate.InitField, record.fields.len));
    if (initializer.ty != record.ty and initializer.ty != .none) return error.TypeMismatch;
    if (initializer.fields.len != record.fields.len) return error.MissingMember;
    // Evaluate in source order against the old value, then publish together.
    const values = try s.arena.alloc(Literal, record.fields.len);
    for (initializer.fields) |field| {
        const index = try record.fieldIndex(field.name);
        values[index] = s.knownInt(try s.expression(field.operand, 0, null)) orelse return error.RuntimeArgument;
    }
    record.values = values;
}

fn blockFailure(s: *Sema, i: Inst.Index) !void {
    const p = &s.file.program;
    if (p.tag(i) == .@"unreachable") return s.endTrap();
    if (p.tag(i) != .compile_error) return error.UnsupportedBody;
    try s.endCompileError(i);
}

// Decode only immutable scalar initializers. A method has its own IR and
// can be analyzed after replay, when the enclosing locals no longer exist.
fn capturedScalar(s: *Sema, owner: Inst.Index, slot: u16) !Local {
    const p = &s.file.program;
    if (s.caller.enclosing.?.factory) |f| {
        const binding = try f.captureBinding(p, slot);
        return switch (binding.arg) {
            .type_arg => |ty| .{ .type_value = ty },
            .record_type => |ty| .{ .record_type = ty },
            .enum_arg => |name| try s.parameterEnum(binding.param, name),
            .null_enum => try s.parameterEnum(binding.param, null),
            .value_arg => |v| .typed(v.ty, try s.add(.{ .width = v.ty.storage(), .kind = .{ .constant = v.bits } })),
            .options => |o| .{ .options = o.fields },
            .function => .{ .function = .{ .capture = slot } },
            else => error.UnsupportedCapture,
        };
    }
    const captured = namespace.captures(&p.zir, owner)[slot].unwrap();
    if (captured != .instruction) return error.UnsupportedCapture;
    const i = captured.instruction;
    const ref = i.toRef();
    switch (p.tag(i)) {
        .decl_val => {
            // Observe a file scalar again in this method, so changing a
            // type alias invalidates its users even on enclosing replay.
            const name = try p.declName(ref);
            const decl = p.decls.get(name) orelse return error.UnsupportedCapture;
            if (decl.kind != .@"const") return error.UnsupportedCapture;
            if (try s.rootContainer(name)) |ty| return ty;
            return s.rootLocal(i);
        },
        .extended => {
            if (p.data(i).extended.opcode != .enum_decl) return error.UnsupportedCapture;
            const local = try s.infer(ref, 0, null);
            try s.locals.put(s.arena, ref, local);
            return local;
        },
        .as_node => {
            const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
            const dest = try Program.generic.castTarget(p.zir, cast.dest_type);
            if (dest.toIndex() != null) return error.UnsupportedCapture;
            if (cast.operand.toIndex() != null) _ = p.integer(cast.operand) catch return error.UnsupportedCapture;
        },
        .int, .negate => _ = p.integer(ref) catch return error.UnsupportedCapture,
        else => return error.UnsupportedCapture,
    }
    return s.infer(ref, 0, null);
}

fn findLocal(s: *Sema, ref: Inst.Ref) !?Local {
    if (ref == .undef_bool or ref == .undef_usize or ref == .undef_u1) return error.Uninitialized;
    if (s.locals.get(ref)) |local| {
        if (local == .undef) return error.Uninitialized;
        if (local == .comptime_slice) return .{ .sequence = local.comptime_slice.value.* };
        // A borrowed field or recovered parent may outlive a descriptor write.
        if (local == .record and local.record.borrow != .none) if (local.record.writer) |base| {
            var value = local;
            value.record.borrows_local = s.locals.get(base).?.record.borrows_local;
            return value;
        };
        return local;
    }
    if (s.caller.enclosing) |e| if (ref.toIndex()) |i| {
        const p = &s.file.program;
        if (p.tag(i) == .extended and p.data(i).extended.opcode == .closure_get) {
            const captured = try s.capturedScalar(e.owner, p.data(i).extended.small);
            return captured;
        }
    };
    const outer = s.outer orelse return null;
    const local = try outer.findLocal(ref) orelse return null;
    const frozen = switch (local) {
        .record => |r| if (r.writer == null) r.frozen else null,
        .tagged_field => |field| field.frozen,
        else => null,
    };
    if (frozen) |output| {
        // The snapshot survives the call, but the parent's IR addresses don't.
        const ptr = try s.materializeRecord(output);
        var captured = local;
        if (local == .record) {
            captured.record = .{ .ty = output.ty, .ptr = ptr, .frozen = output };
        } else captured.tagged_field.ptr = ptr;
        try s.locals.put(s.arena, ref, captured);
        return captured;
    }
    if (local == .record_type or local == .struct_type or local == .struct_info or local == .field_names) return local;
    if (local == .void_value or local == .null_value or local == .function or local == .options or local == .optional_bytes or local == .optional_literal or local == .float_literal or local == .target_cpu) return local;
    if (local == .pointer_info or local == .array_info or local == .array_pointer_info or local == .pointer_attrs or local == .pointer_size or local == .pointer_alignment or local == .sentinel_ptr) return local;
    if (local == .type_value or local == .enum_type or local == .union_type or local == .enum_literal or local == .info_type or local == .type_info or local == .numeric_info or local == .vector_info or local == .signedness or (local == .integer and local.integer == .literal)) return local;
    if (s.query_depth != 0 and local == .sequence) {
        // Type queries can see the descriptor shape but cannot use the
        // parent frame's IR references in the interpreter.
        var seq = local.sequence;
        seq.sentinel = seq.exactSentinel(outer);
        seq.sentinel_binding = null;
        seq.ptr = try s.add(.{ .width = .qword, .kind = .{ .parameter = 0 } });
        seq.len = if (seq.array or seq.array_ptr)
            try s.coerce(.{ .literal = try seq.fixedLen(outer) }, usize_type)
        else
            try s.add(.{ .width = .qword, .kind = .{ .parameter = 1 } });
        return .{ .sequence = seq };
    }
    if (local == .sequence) {
        const seq = local.sequence;
        if (seq.sentinel != null) return error.RuntimeArgument;
        // Empty sequences need no outer storage. Keep read-only bytes as
        // literals even at length zero so another call can specialize on them.
        const empty = outer.knownInt(.typed(usize_type, seq.len)) == 0;
        var captured = if (seq.writer == .none and seq.elem.same(.{ .scalar = .{ .integer = byte } }))
            try s.comptimeBytes(if (empty) "" else try outer.knownBytes(seq))
        else if (empty)
            try s.initArray(.{ .elem = seq.elem, .operands = &.{}, .sentinel = null }, null, 0)
        else
            return error.RuntimeArgument;
        captured.sequence.array = seq.array;
        captured.sequence.array_ptr = seq.array_ptr;
        captured.sequence.writer = seq.writer;
        try s.locals.put(s.arena, ref, captured);
        return captured;
    }
    const word = if (local == .union_value) blk: {
        // Only immutable local initializers can cross into comptime.
        if (s.file.program.tag(ref.toIndex().?) != .struct_init) return error.RuntimeArgument;
        if (local.union_value.payload.* == .void_value) return local;
        break :blk local.union_value.payload.*;
    } else local;
    const ty, const id = switch (word) {
        .enum_value => |e| .{ Program.Scalar{ .integer = e.ty.tag }, e.ref },
        .optional_enum => |e| .{ Program.Scalar{ .optional = .{ .integer = e.ty.tag } }, e.ref },
        else => outer.localWord(word) catch return error.RuntimeArgument,
    };
    const value = outer.values.items[id];
    // A type query can inspect a runtime capture. Its scratch IR only
    // needs the distinction between a constant and an unknown input.
    if (value.kind != .constant and s.query_depth == 0) return error.RuntimeArgument;
    const input: ir.Value = if (value.kind == .constant) value else .{ .width = value.width, .kind = .{ .parameter = 0 } };
    const captured_ref = try s.add(input);
    var captured: Local = switch (word) {
        .enum_value => |e| .{ .enum_value = .{ .ty = e.ty, .ref = captured_ref } },
        .optional_enum => |e| .{ .optional_enum = .{ .ty = e.ty, .ref = captured_ref } },
        else => .typed(ty, captured_ref),
    };
    if (local == .union_value) {
        const payload = try s.arena.create(Local);
        payload.* = captured;
        captured = local;
        captured.union_value.payload = payload;
    }
    if (s.query_depth == 0) try s.locals.put(s.arena, ref, captured);
    return captured;
}

// Replay is gated by equality of the whole enclosing source. Keep a binding
// ordinal within that source, never a file-relative ZIR index. An alias
// resolves to the first binding of the same struct.
fn localOrdinal(s: *Sema, owner: Inst.Index) !usize {
    for (s.namespaces.items, 0..) |ns, ordinal| if (ns.owner == owner) return ordinal;
    return error.UnknownNamespace;
}

// All returned namespaces and methods use the factory's specialized symbol.
// The arguments and lazily computed record live in the current snapshot.
fn factoryScope(s: *Sema, file: *const Files.File, value: Program.Factory) !Files.Decl.Enclosing {
    const factory = try s.symbols.create(Program.Factory);
    factory.* = value;
    factory.scope = .checked;
    var parent = file.declaration(value.index);
    try parent.instantiate(s.symbols, value.args);
    const scope: Program.Enclosing = .{ .source = parent.source(), .prefix = parent.symbol, .owner = value.owner, .factory = factory, .factory_file = file };
    try s.checkNamespace(file, scope);
    return scope;
}

fn checkNamespace(s: *Sema, file: *const Files.File, scope: Program.Enclosing) !void {
    const ctx = s.evaluation;
    var started = false;
    errdefer if (started) {
        _ = ctx.checked_namespaces.remove(scope.prefix);
    };
    for (file.program.zir.typeDecls(scope.owner), 0..) |i, ordinal| {
        const decl = file.program.zir.getDeclaration(i);
        if (decl.linkage == .@"export") return error.UnsupportedDeclaration;
        if (decl.kind != .@"comptime") continue;
        if (s.replaying) return error.UnsupportedSignature;
        if (!started) {
            // A check can query its own type's layout. Reach each namespace
            // once, leaving recursive by-value fields to layout resolution.
            if (ctx.checked_namespaces.contains(scope.prefix)) return;
            try ctx.checked_namespaces.put(ctx.scratch, try ctx.scratch.dupe(u8, scope.prefix), {});
            started = true;
        }
        // Each block starts its own local namespace ordinals at zero.
        const symbol = try s.arena.print(":check:{d}:{s}:{d}", .{ scope.prefix.len, scope.prefix, ordinal });
        var check: Files.Decl = .init(file, decl, symbol);
        // The interpreter's graph arena must not populate the snapshot's layout cache.
        check.enclosing = scope;
        var local: Program.Factory = undefined;
        if (scope.factory) |factory| {
            local = factory.*;
            local.members = .empty;
            local.record = null;
            check.enclosing.?.factory = &local;
        }
        _ = try s.checkBlock(check, i, decl.src_node, null);
    }
}

fn bindMethod(s: *Sema, file: *const Files.File, e: Files.Decl.Enclosing, index: Inst.Index) !Files.Decl {
    const p = &file.program;
    const method = namespace.method(&p.zir, index) orelse return error.ExpectedFunction;
    try p.checkDecl(method.decl);
    return .{
        .file = file,
        .decl = method.decl,
        // A quoted method name can spell a whole nested path.
        .symbol = if (std.mem.findScalar(u8, method.name, ':') != null)
            try s.symbols.print(":method:{d}:{s}:{s}", .{ e.prefix.len, e.prefix, method.name })
        else
            try s.symbols.print("{s}:{s}", .{ e.prefix, method.name }),
        .enclosing = e,
        .instance = &.{},
    };
}

// Share only frozen words: an earlier address may belong to a sibling block.
fn frozenReceiver(s: *Sema, root: Files.Decl, value: Inst.Index, ty: ?*const Program.Record) !*const Comptime.RecordOutput {
    const key = .{ root.file, value };
    if (s.receivers.get(key)) |frozen| return frozen;
    const init_value = try s.evaluation.evaluate(s, root, value, .{ .ty = ty, .local = false });
    try s.receivers.put(s.arena, key, init_value.result.record);
    return init_value.result.record;
}

// Walk the declared fields without requiring a runtime layout for the
// enclosing constants. Only the method receiver needs addressable storage.
fn constantRecord(s: *Sema, root: Files.Decl, initializer: Inst.Index, path: []const []const u8, reached: *std.ArrayList(Files.Namespace), origin: *Files.Origin) !RecordValue {
    const file = root.file;
    const p = &file.program;
    if (p.tag(initializer) != .struct_init) {
        errdefer s.expressionFailure(file, root.decl.src_node, initializer.toRef());
        const expected = if (root.decl.type_body) |body| blk: {
            if (body.len != 2 or try p.result(body) != body[0].toRef() or p.tag(body[0]) != .decl_val) return error.UnsupportedSignature;
            const ty = try p.recordType(body[0]) orelse return error.TypeMismatch;
            if (ty.hasBorrow(.any)) return error.UnsupportedSignature;
            break :blk ty;
        } else null;
        const frozen = try s.frozenReceiver(root, initializer, expected);
        return .{ .ptr = try s.materializeRecord(frozen), .ty = frozen.ty };
    }
    var value = initializer;
    const first = try s.readStruct(p, initializer);
    var name = try p.declName(first.ty);
    for (0..path.len + 1) |index| {
        const ns = try s.files.bind(.alias, s.arena, file, .decl(name), reached, origin) orelse return error.UnsupportedSignature;
        if (s.files.by_path.values()[ns.file] != file) return error.UnsupportedSignature;
        const owner = ns.container;
        const owner_name = ns.name orelse return error.UnsupportedSignature;
        const container = p.zir.getStructDecl(owner);
        origin.* = .{ .alias = null, .trailing = path.len - index };
        if (index == path.len) {
            const record = p.records.get(owner_name) orelse return error.UnsupportedSignature;
            errdefer s.expressionFailure(file, root.decl.src_node, value.toRef());
            if (record.hasBorrow(.any)) return error.UnsupportedSignature;
            // Visit the receiver's namespace before its initializer's imports.
            try s.visit(reached.items);
            reached.* = .empty;
            const frozen = try s.frozenReceiver(root, value, record);
            return .{ .ptr = try s.materializeRecord(frozen), .ty = record };
        }
        const part = path[index];
        const literal = if (index == 0) first else try s.readStruct(p, value);
        if (literal.ty.toIndex()) |t| if (p.tag(t) != .struct_init_field_type and !std.mem.eql(u8, try p.declName(literal.ty), name)) return error.TypeMismatch;
        const schema = try aggregate.fields(&p.zir, owner, try s.arena.alloc(aggregate.Field, container.field_names.len));
        const ty = for (schema) |field| {
            if (std.mem.eql(u8, field.name, part)) break field.ty;
        } else return error.MissingMember;
        name = try p.declName(ty);
        const ref = for (literal.fields) |item| {
            if (std.mem.eql(u8, item.name, part)) break item.operand;
        } else return error.MissingMember;
        errdefer s.expressionFailure(file, root.decl.src_node, ref);
        value = ref.toIndex() orelse return error.TypeMismatch;
    }
    unreachable;
}

pub fn wrapRecord(s: *Sema, parent: ?*Sema, value: Inst.Index, expected: ?*const Program.Record, outputs: *Comptime.Outputs) !ir.Function {
    const p = &s.file.program;
    s.outer = parent;
    s.baseline = if (parent) |outer| outer.baseline else s.caller.decl.src_node;
    s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(s.baseline))).?;
    const record = if (expected) |ty| switch (p.tag(value)) {
        .struct_init, .struct_init_empty => blk: {
            const literal = try s.readStruct(p, value);
            const t = literal.ty.toIndex() orelse return error.TypeMismatch;
            if (parent == null and p.tag(t) != .struct_init_field_type and try p.recordType(t) != ty) return error.TypeMismatch;
            break :blk (try s.recordInit(.{ .record = ty }, literal.fields, null, 0)).record;
        },
        else => try s.recordOperand(value.toRef(), ty, 0),
    } else blk: {
        const result = try s.lowerCall(value, 0);
        if (result != .record) return error.ExpectedNamespace;
        const ty = result.record.ty;
        if (!ty.fileOwned() or ty.hasBorrow(.any)) return error.UnsupportedSignature;
        break :blk result.record;
    };
    outputs.result = .{ .record = expected orelse record.ty };
    try s.endReturn(record.ptr);
    return s.finish(.qword);
}

fn resolve(s: *Sema, target: names.Path, scope: CallScope, reached: *std.ArrayList(Files.Namespace), origin: *Files.Origin, receiver: ?*?RecordValue) anyerror!Files.Decl {
    const is_default = scope == .record_default;
    if (scope == .file_record or scope == .file_namespace or is_default) {
        const ns: Files.Namespace = if (scope == .file_namespace) scope.file_namespace else blk: {
            const record = s.reads.items[if (is_default) scope.record_default else scope.file_record].fact.record;
            const index = s.files.by_path.getIndex(record.file) orelse return error.UnknownNamespace;
            break :blk .{ .file = index, .container = record.inst, .name = record.name };
        };
        const file = s.files.by_path.values()[ns.file];
        if (ns.container != .main_struct_inst) member: {
            const p = &file.program;
            const method = try names.findMember(&p.zir, .file, p.zir.typeDecls(ns.container), target.start.decl) orelse {
                if (is_default) break :member;
                return error.UnknownFunction;
            };
            if (!is_default and file != s.file and !p.zir.getDeclaration(method).is_pub) return error.PrivateFunction;
            try reached.append(s.arena, ns);
            const prefix = try s.symbols.print("{s}:{s}", .{ file.path, ns.name.? });
            return s.bindMethod(file, .{ .source = null, .prefix = prefix, .owner = ns.container, .factory = null }, method);
        }
        const index = file.program.decls.getIndex(target.start.decl) orelse return error.UnknownFunction;
        const method = file.declaration(index);
        if (!is_default and file != s.file and !method.decl.is_pub) return error.PrivateFunction;
        try file.program.checkDecl(method.decl);
        return method;
    }
    // The constructor precedes each use. Replay has already rebound it to
    // this revision's file, captures and layout, even through a re-export.
    if (scope == .producer or scope == .factory) {
        const constructor = if (scope == .producer) s.bindings.items[scope.producer].decl else s.caller;
        const e = if (scope == .factory) scope.factory.* else constructor.enclosing orelse blk: {
            // A free constructor can return a different declaration's namespace.
            const record = s.bindings.items[scope.producer].dependency.kind.call.result.recordPayload() orelse return error.UnknownNamespace;
            break :blk try s.factoryScope(s.files.by_path.get(record.file).?, (record.factory orelse return error.UnknownNamespace).*);
        };
        if (e.factory == null) return error.UnknownNamespace;
        const file = e.factory_file orelse constructor.file;
        const owner = &file.program;
        const index = try names.findMember(&owner.zir, e.container().scope, owner.zir.typeDecls(e.owner), target.start.decl) orelse return error.UnknownFunction;
        if (file != s.file and !owner.zir.getDeclaration(index).is_pub) return error.PrivateFunction;
        return s.bindMethod(file, e, index);
    }
    if (scope == .callback) return s.callback(try s.callbackKey(scope.callback));
    const p = &s.file.program;
    if (scope == .local) {
        const ordinal = scope.local;
        if (ordinal >= s.namespaces.items.len) return error.UnknownNamespace;
        const ns = s.namespaces.items[ordinal];
        const index = try names.findMember(&p.zir, .checked, ns.decls, target.start.decl) orelse return error.UnknownFunction;
        return s.bindMethod(s.file, try s.localScope(ordinal), index);
    }
    if (s.caller.enclosing) |e| {
        const binding = p.lexicalBinding(e.container(), target) catch |err| {
            if (err == error.ExpectedNamespace) origin.trailing = 1;
            return err;
        };
        if (binding) |found| switch (found) {
            .sibling => |index| return s.bindMethod(s.file, e, index),
            .missing => if (target.explicit_container or target.fields.len != 0) return error.UnknownFunction,
            .file => {},
        };
    }
    const function = try s.files.bind(.call, s.arena, s.file, target, reached, origin);
    if (function.receiver) |r| {
        const out = receiver orelse return error.ExpectedNamespace;
        const last = r.path.len - 1;
        const record = try s.constantRecord(function.file.declaration(function.index), r.initializer, r.path[0..last], reached, origin);
        out.* = record;
        origin.* = .empty;
        return s.resolve(.decl(r.path[last]), .{ .file_record = try s.observeRecord(record.ty) }, reached, origin, null);
    }
    if (function.factory_method) |method| {
        const e = try s.factoryAliasScope(function.file, method.factory);
        return s.resolve(.decl(method.name), .{ .factory = &e }, reached, origin, null);
    }
    const member = function.member orelse return function.file.declaration(function.index);
    return s.bindMethod(function.file, .{ .source = null, .prefix = function.file.symbols[function.index], .owner = member.owner, .factory = null }, member.index);
}

fn embed(s: *Sema, file: *const Files.File, path: []const u8) !String {
    // A demand can escape the temporary graph of an explicit comptime call.
    const data = try s.files.embed(s.evaluation.symbols, file.path, path);
    return .{ .embedded = .{ .path = path, .data = data } };
}

fn importedDecl(s: *Sema, target: names.Path, reached: *std.ArrayList(Files.Namespace)) !?Files.ScalarDecl {
    var origin: Files.Origin = .empty;
    return s.files.bind(.scalar, s.arena, s.file, target, reached, &origin) catch |err| switch (err) {
        error.OutOfMemory, error.MissingFile => return err,
        else => return null,
    };
}

fn bindData(s: *Sema, target: names.Path, order: u32) !?Binding {
    if (target.fields.len != 0) {
        var reached: std.ArrayList(Files.Namespace) = .empty;
        const found = try s.importedDecl(target, &reached) orelse return null;
        return s.dataBinding(target, .lexical, order, found.file.declaration(found.index orelse return null), reached);
    }
    const name = target.start.decl;
    const bound = switch (try s.caller.lookup(name)) {
        .missing => return null,
        .file => |index| s.file.declaration(index),
        .sibling => |index| blk: {
            const e = s.caller.enclosing.?;
            const p = &s.file.program;
            const decl = p.zir.getDeclaration(index);
            if (e.factory == null or p.arrayBlock(decl) == null) return null;
            var member: Files.Decl = .init(s.file, decl, try s.symbols.print("{s}:{s}", .{ e.prefix, name }));
            member.enclosing = e;
            break :blk member;
        },
    };
    try s.file.program.checkDecl(bound.decl);
    return s.dataBinding(target, .lexical, order, bound, .empty);
}

fn localMember(s: *Sema, ordinal: usize, name: []const u8) !Program.Decl {
    if (ordinal >= s.namespaces.items.len) return error.UnknownNamespace;
    const p = &s.file.program;
    const index = try names.findMember(&p.zir, .checked, s.namespaces.items[ordinal].decls, name) orelse return error.MissingMember;
    const decl = p.zir.getDeclaration(index);
    try p.checkDecl(decl);
    if (decl.is_threadlocal or decl.linkage != .normal) return error.UnsupportedDeclaration;
    return decl;
}

fn bindLocalArray(s: *Sema, ordinal: usize, decl: Program.Decl, order: u32) !Binding {
    const p = &s.file.program;
    const name = p.zir.nullTerminatedString(decl.name);
    if (decl.kind != .@"var") return error.TypeMismatch;
    const symbol = try s.symbols.print(":local:{d}:{s}:{d}:{s}", .{ s.caller.symbol.len, s.caller.symbol, ordinal, name });
    const binding = try s.dataBinding(.decl(name), .{ .local = ordinal }, order, .init(s.file, decl, symbol), .empty) orelse return error.UnsupportedDeclaration;
    const elem = binding.dependency.kind.data.elem;
    if (elem != .scalar or elem.scalar != .integer) return error.UnsupportedSignature;
    return binding;
}

fn localConstant(s: *Sema, ordinal: usize, decl: Program.Decl, depth: u32) anyerror!Local {
    if (depth >= 64) return error.ExpressionTooDeep;
    if (decl.kind != .@"const" or decl.type_body != null) return error.UnsupportedDeclaration;
    const p = &s.file.program;
    const body = decl.value_body orelse return error.UnsupportedDeclaration;
    try s.checkConstantError(s.file, decl);
    var ref = try p.result(body);
    var instructions = body[0 .. body.len - 1];
    var lane: ?Program.TypeValue = null;
    if (ref.toIndex()) |idx| switch (p.tag(idx)) {
        .func, .func_inferred, .func_fancy => {
            const scope = try s.symbols.create(Program.Enclosing);
            scope.* = try s.localScope(ordinal);
            const key = try s.symbols.create(Program.Argument.Callback);
            key.* = .{ .file = s.file.path, .name = p.zir.nullTerminatedString(decl.name), .factory_args = &.{}, .local = scope };
            return .{ .function = .{ .returned = key } };
        },
        else => {},
    };
    if (ref.toIndex()) |idx| if (p.tag(idx) == .vector_type) {
        if (instructions.len == 0 or instructions[instructions.len - 1] != idx) return error.UnsupportedDeclaration;
        const bin = p.storeOperands(idx);
        if (bin.rhs.toIndex() != null) return error.UnsupportedDeclaration;
        lane = p.typeValue(bin.rhs);
        ref = bin.lhs;
        instructions = instructions[0 .. instructions.len - 1];
    };
    const value = if (ref.toIndex()) |idx| blk: {
        if (instructions.len != 1 or instructions[0] != idx) return error.UnsupportedDeclaration;
        switch (p.tag(idx)) {
            // A bare name here belongs to this namespace, not the file.
            .decl_val => break :blk try s.localConstant(ordinal, try s.localMember(ordinal, try p.declName(ref)), depth + 1),
            .extended => if (p.data(idx).extended.opcode == .closure_get) {
                const capture = s.namespaces.items[ordinal].captures[p.data(idx).extended.small].unwrap();
                if (capture != .instruction) return error.UnsupportedCapture;
                const captured = capture.instruction.toRef();
                const local = try s.findLocal(captured) orelse if (p.tag(capture.instruction) == .optional_payload_unsafe)
                    try s.infer(captured, depth + 1, null)
                else
                    return error.UnsupportedCapture;
                if (local != .type_value and (local != .integer or local.integer != .literal)) return error.RuntimeArgument;
                break :blk local;
            },
            .size_of => if (p.data(idx).un_node.operand.toIndex() == null) break :blk try s.infer(ref, depth, null),
            .int, .int_type => break :blk try s.infer(ref, depth, null),
            else => {},
        }
        return error.UnsupportedDeclaration;
    } else if (instructions.len == 0) try s.infer(ref, depth, null) else return error.UnsupportedDeclaration;
    const child = lane orelse return value;
    if (value != .integer) return error.TypeMismatch;
    const len = std.math.cast(u32, s.knownInt(value.integer) orelse return error.RuntimeArgument) orelse return error.Overflow;
    return .{ .type_value = .{ .vector = .{ .len = len, .lane = try child.vectorLane() } } };
}

fn namespaceOwner(s: *Sema, ptr: Inst.Ref) ?Inst.Index {
    const p = &s.file.program;
    const i = ptr.toIndex() orelse return null;
    if (p.tag(i) != .ref) return null;
    const ref = p.data(i).un_tok.operand;
    if (p.tag(ref.toIndex() orelse return null) != .block) return namespace.ownerIndex(&p.zir, ref);
    const local = s.locals.get(ref) orelse return null;
    if (local != .type_value or local.type_value != .ref) return null;
    return namespace.structIndex(&p.zir, local.type_value.ref);
}

fn localMemberValue(s: *Sema, i: Inst.Index, field: Inst.Field) !?Local {
    const p = &s.file.program;
    const owner = s.namespaceOwner(field.lhs) orelse return null;
    const ordinal = try s.localOrdinal(owner);
    var decl = try s.localMember(ordinal, p.zir.nullTerminatedString(field.field_name_start));
    if (decl.kind == .@"const" and decl.type_body == null and p.tag(i) == .field_ptr_load) {
        const value = try s.localConstant(ordinal, decl, 0);
        return value;
    }
    // The enclosing source guards the alias definition. Record the backing
    // declaration, so every borrow relocates to the same storage on replay.
    if (s.evaluation.depth != 0) return error.RuntimeArgument;
    const slice = if (decl.kind == .@"const") blk: {
        const ty = try pointer.decode(&p.zir, try p.result(decl.type_body orelse return error.UnsupportedDeclaration)) orelse return error.TypeMismatch;
        if (ty.passing != .slice and ty.passing != .mutable_slice) return error.TypeMismatch;
        const operand = try p.result(decl.value_body orelse return error.UnsupportedDeclaration);
        if (p.tag(operand.toIndex() orelse return error.TypeMismatch) != .decl_ref) return error.TypeMismatch;
        decl = try s.localMember(ordinal, try p.declName(operand));
        break :blk ty;
    } else null;
    if (slice == null and p.tag(i) != .field_ptr) return error.UnsupportedExpression;
    var value = try s.dataLocal(try s.bindLocalArray(ordinal, decl, s.next_order));
    if (slice) |ty| {
        if (!value.sequence.elem.same(try p.element(ty.elem))) return error.TypeMismatch;
        value.sequence.array = false;
        value.sequence.sentinel = null;
        if (!ty.passing.isMutableSlice()) return value;
    }
    value.sequence.writer = i.toRef();
    return value;
}

fn blockArray(s: *Sema, bound: Files.Decl, root: Inst.Index) anyerror!Program.Array {
    // Charge the initializer once per caller, even for repeated subscripts.
    // A literal edited into a block needs a new evaluation in source order.
    if (s.replaying) return error.UnsupportedExpression;
    const key = .{ bound.file, root };
    if (s.arrays.get(key)) |array| return array;
    const node = bound.file.program.data(root).pl_node.src_node.toAbsolute(bound.decl.src_node);
    const value = try s.evaluate(bound, root, node);
    if (value.result != .array) return error.TypeMismatch;
    const array: Program.Array = .{
        .elem = .{ .scalar = .{ .integer = value.result.array.lane } },
        .operands = &.{},
        .evaluated = value.result.array.bytes,
        .sentinel = null,
    };
    try s.arrays.put(s.arena, key, array);
    return array;
}

fn dataBinding(s: *Sema, target: names.Path, scope: CallScope, order: u32, bound: Files.Decl, reached: std.ArrayList(Files.Namespace)) !?Binding {
    // Replay rebinds the data, so its length reads belong to this binding,
    // not to separate observations in the caller's instruction stream.
    var walk: ScalarWalk = .{ .reached = reached };
    const p = &bound.file.program;
    const decl = bound.decl;
    const str = try p.constantString(decl);
    const block = if (scope == .lexical) p.arrayBlock(decl) else null;
    const global = decl.kind == .@"var" and scope != .local;
    if (target.fields.len != 0 and !global and str == null and block == null) return null;
    const computed = if (block) |root| try s.blockArray(bound, root) else null;
    const initializer = if (!global and computed == null and str == null) try p.constantArray(decl) orelse return null else null;
    return .{
        .decl = bound,
        .dependency = .{
            .target = target,
            .scope = scope,
            .order = if (computed != null) s.next_order else order,
            .observed = .shape,
            .sequence_form = if (str) |value|
                if (value == .array) .array else if (decl.type_body != null) .slice else .pointer
            else if (initializer != null and initializer.?.pointer) .pointer else .array,
            .inferred_source = null,
            .assigned_from = null,
            .function_address = false,
            .check_retention = null,
            .kind = if (global)
                .{ .global = try p.global(decl) }
            else if (computed) |array|
                .{ .data = array }
            else if (str) |value|
                .{ .string = switch (value) {
                    .literal, .array => |bytes| .{ .literal = bytes },
                    .embed => |path| try s.embed(bound.file, path),
                } }
            else blk: {
                const query: LayoutQuery = .{ .sema = s, .file = s.file, .scalar = .{ .walk = &walk, .baseline = decl.src_node } };
                const declared = if (decl.type_body) |body| try p.result(body) else null;
                break :blk .{ .data = try query.array(initializer.?.init, declared) };
            },
        },
        .reached = walk.reached.items,
    };
}

fn registerLocal(s: *Sema, ns: namespace.Namespace) !void {
    try s.namespaces.append(s.arena, ns);
    try s.checkLocal(ns.owner);
}

fn checkLocal(s: *Sema, owner: Inst.Index) !void {
    for (s.file.program.zir.typeDecls(owner)) |i| {
        if (s.file.program.zir.getDeclaration(i).kind != .@"comptime") continue;
        try s.checkNamespace(s.file, try s.localScope(try s.localOrdinal(owner)));
        break;
    }
}

// Reserve ordinals in source order even on replay, which has no evaluated
// condition. Only the selected type's members will ever be looked up.
fn registerNamespaces(s: *Sema, i: Inst.Index) !bool {
    const p = &s.file.program;
    if (namespace.binding(&p.zir, i)) |ns| {
        try s.registerLocal(ns);
        // Tagged unions also need their fields bound for construction and switch.
        if (p.data(ns.owner).extended.opcode == .struct_decl) return true;
        return switch (p.zir.getUnionDecl(ns.owner).kind) {
            .auto, .@"extern", .@"packed", .packed_explicit => true,
            else => false,
        };
    }
    if (p.tag(i) != .dbg_var_val) return false;
    const local = p.data(i).str_op;
    if (localMethod(p, local.operand)) |method| {
        const decl = p.zir.getStructDecl(method.owner);
        try s.registerLocal(.{ .name = local.getStr(p.zir), .owner = method.owner, .decls = decl.decls, .captures = decl.captures });
        return false;
    }
    const block = local.operand.toIndex() orelse return false;
    if (p.tag(block) == .extended and p.data(block).extended.opcode == .enum_decl) {
        const decl = p.zir.getEnumDecl(block);
        if (decl.decls.len != 0) try s.registerLocal(.{ .name = local.getStr(p.zir), .owner = block, .decls = decl.decls, .captures = decl.captures });
        return false;
    }
    if (p.tag(block) != .block) return false;
    const cond = p.conditional(block) catch return false;
    for ([_][]const Inst.Index{ cond.yes, cond.no }) |arm| {
        const ref = p.result(arm) catch continue;
        const owner = namespace.structIndex(&p.zir, ref) orelse (localMethod(p, ref) orelse continue).owner;
        const decl = p.zir.getStructDecl(owner);
        try s.namespaces.append(s.arena, .{ .name = local.getStr(p.zir), .owner = owner, .decls = decl.decls, .captures = decl.captures });
    }
    return false;
}

fn replayNamespaces(s: *Sema, body: []const Inst.Index, depth: u32) !void {
    if (depth >= 64) return error.ExpressionTooDeep;
    const p = &s.file.program;
    for (body) |i| {
        _ = try s.registerNamespaces(i);
        if (p.tag(i) == .block) {
            var buf: [2]Ast.Node.Index = undefined;
            const node = p.data(i).pl_node.src_node.toAbsolute(s.baseline);
            if (p.tree.blockStatements(&buf, node) != null) try s.replayNamespaces(p.blockBody(i), depth + 1);
        }
    }
}

pub fn replay(s: *Sema, bindings: []const Dependency, queries: []const Dependency, scalars: []const ScalarRead, imports: []const ImportRead, reads: []const Program.Read) !bool {
    s.replaying = true;
    defer s.replaying = false;
    try s.reads.appendSlice(s.arena, reads);
    for (s.reads.items) |*read| {
        var file = s.file;
        if (read.fact == .record and !std.mem.eql(u8, read.fact.record.file, s.file.path)) {
            if (read.fact.record.local() != null) return false;
            // A constructor's result may have no alias in the caller. Other
            // imported layouts rebind through their original paths below.
            if (!read.fact.record.fileOwned()) continue;
            file = s.files.by_path.get(read.fact.record.file) orelse return false;
        }
        if (try read.rebind(&file.program, s.caller.decl, s.caller.context(s.symbols))) continue;
        // A file layout may depend on aliases outside its Program. Rebuild
        // it before rebinding method calls, even for an anonymous argument.
        if (read.fact != .record or read.fact.record.inst != .main_struct_inst) return false;
        if (try file.program.recordType(.main_struct_inst) != null) return false;
        const ns: Files.Namespace = .{ .file = s.files.by_path.getIndex(file.path).?, .container = .main_struct_inst, .name = null };
        const record = PointerLayout.valueRecord(s, ns, null) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return false,
        } orelse return false;
        if (s.evaluations.items.len != 0 or !read.fact.record.same(record)) return false;
        read.* = .layout(record, s.caller.decl);
    }
    for (imports) |old| {
        if (old.query == .error_set) {
            const current = s.importSet(s.file, old.target, old.query.error_set.argument, old.order, null) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => return false,
            };
            const previous = old.query.error_set.set;
            if (previous.members.len != current.members.len or previous.missing(current) != null) return false;
            continue;
        }
        if (old.query == .enum_constant) {
            var walk: ScalarWalk = .{};
            const bound = s.bindConstant(s.file, old.target, &walk, null) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => return false,
            };
            const current = s.enumConstant(old.target, old.order, bound, &walk.reached) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => return false,
            } orelse return false;
            const previous = old.query.enum_constant;
            if (!std.mem.eql(u8, previous.file, current.read.file) or
                !std.mem.eql(u8, previous.definition, current.read.definition) or
                !std.mem.eql(u8, previous.member, current.read.member)) return false;
            continue;
        }
        if (old.query == .layout) {
            const layout = old.query.layout;
            _ = s.importRecord(old.target, old.order, layout.index, layout.scope) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => return false,
            };
            continue;
        }
        var origin: Files.Origin = .empty;
        const result = s.observeImport(old.target, old.order, old.query, &origin) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return false,
        };
        if (result != old.result) return false;
    }
    // Rebind even equal values: another namespace may now supply the
    // constant and contribute its tests. Never publish a partial replay.
    try s.scalars.ensureTotalCapacityPrecise(s.arena, scalars.len);
    for (scalars) |old| {
        // The record layout read already checked field names and order.
        const current = (if (old.default_field) |field|
            s.observeDefault(field, old.order)
        else
            s.observe(old.target, old.order)) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return false,
        };
        const used = old.default_field == null or !old.default_field.?.overridden;
        if (used and !std.meta.eql(old.value, current.read.value)) return false;
        s.scalars.appendAssumeCapacity(current);
    }
    return try s.replayBindings(bindings, &s.bindings) and try s.replayBindings(queries, &s.queries);
}

fn replayBindings(s: *Sema, previous: []const Dependency, dest: *std.ArrayList(Binding)) !bool {
    try dest.ensureTotalCapacityPrecise(s.arena, previous.len);
    for (previous) |old| {
        // Directly bound scopes belong to the previous snapshot.
        if (old.scope == .factory or old.scope == .file_namespace) return false;
        // Local callback keys borrow the defining revision's scope and captures.
        if (old.scope == .callback and old.scope.callback == .returned) return false;
        if (old.scope == .local and s.namespaces.items.len == 0) {
            const p = &s.file.program;
            const func = (try p.result(s.caller.decl.value_body.?)).toIndex().?;
            const node = s.caller.decl.src_node;
            s.baseline = if (p.tree.nodeTag(node) == .test_decl) node else p.tree.nodeData(node).node_and_node[0];
            try s.replayNamespaces(p.zir.getFnInfo(func).body, 0);
        }
        // Relocations put nested calls first. Only fresh analysis can
        // diagnose an invalid binding in source evaluation order.
        const binding = switch (old.kind) {
            .error_name, .literal_record => Binding{ .dependency = old, .decl = s.caller },
            .call => |sig| blk: {
                var origin: Files.Origin = .empty;
                var reached: std.ArrayList(Files.Namespace) = .empty;
                var decl = s.resolve(old.target.?, old.scope, &reached, &origin, null) catch |err| switch (err) {
                    error.OutOfMemory => return err,
                    else => break,
                };
                // Option enum names were resolved in the caller's file.
                if (decl.file != s.file) {
                    for (sig.instance) |arg| if (arg == .options) return false;
                }
                for (sig.instance) |arg| if (arg == .function and arg.function.local != null) return false;
                const instance = Program.Argument.clone(s.symbols, sig.instance) catch |err| switch (err) {
                    error.UnsupportedSignature => return false,
                    else => return err,
                };
                for (instance) |*arg| if (arg.* == .record_type or arg.* == .inferred_record) {
                    const ty = if (arg.* == .record_type) &arg.record_type else &arg.inferred_record;
                    const record = ty.record;
                    const file = s.files.by_path.get(record.file) orelse return false;
                    ty.* = try file.recordTypeArgument(record.name) orelse return false;
                };
                var named: NamedParams = .{ .sema = s, .file = decl.file, .enclosing = decl.enclosing, .call = &reached };
                var site: Program.generic.Site = .declaration;
                var current = decl.file.program.resolveFunction(decl.decl, instance, null, &named, decl.context(s.symbols), &site) catch |err| switch (err) {
                    error.OutOfMemory => return err,
                    else => break,
                };
                // A C ABI or named type can have the same scalar carrier.
                if (old.function_address and (decl.decl.linkage != .normal or named.unsupportedCallback())) break;
                // Only arguments emitted as placeholders require a discard.
                current.signature.discarded.setIntersection(sig.discarded);
                if (s.evaluations.items.len != 0 or !sig.eql(&current.signature)) break;
                if (old.assigned_from) |earlier| {
                    const other = dest.items[earlier].dependency.kind.call.result.recordPayload() orelse break;
                    if (!other.sameType(current.signature.result.recordPayload() orelse break)) break;
                }
                if (instance.len != 0) decl.instantiate(s.symbols, instance) catch return error.OutOfMemory;
                var dep = old;
                if (old.inferred_source) |source| {
                    if (!std.mem.eql(u8, source, decl.source())) break;
                    dep.inferred_source = decl.source();
                }
                dep.kind = .{ .call = current.signature };
                break :blk Binding{ .dependency = dep, .decl = decl, .reached = reached.items };
            },
            .data, .string, .global => blk: {
                var current = if (old.scope == .local) local: {
                    const decl = s.localMember(old.scope.local, old.target.?.start.decl) catch break;
                    break :local s.bindLocalArray(old.scope.local, decl, old.order) catch break;
                } else if (old.kind == .global)
                    (s.bindGlobal(old.target.?, old.order) catch break) orelse break
                else if (old.target) |target|
                    (s.bindData(target, old.order) catch break) orelse break
                else inline_data: {
                    var dep = old;
                    if (old.kind.string == .embedded) {
                        const path = try s.symbols.dupe(u8, old.kind.string.embedded.path);
                        dep.kind.string = s.embed(s.file, path) catch break;
                    }
                    break :inline_data Binding{ .dependency = dep, .decl = s.caller };
                };
                const next = current.dependency.kind;
                if (old.sequence_form != current.dependency.sequence_form) break;
                switch (old.kind) {
                    .data => |array| {
                        if (next != .data or array.len() != next.data.len() or !array.elem.same(next.data.elem)) break;
                        // Ordinary indexing only observes presence and the zero guarantee.
                        if (array.sentinel != next.data.sentinel) {
                            if (old.observed == .sentinel or (array.sentinel orelse 0) == 0 or (next.data.sentinel orelse 0) == 0) break;
                        }
                    },
                    .string => |str| {
                        if (next != .string or str.bytes().len != next.string.bytes().len) break;
                        if (old.observed == .string_bytes and !std.mem.eql(u8, str.bytes(), next.string.bytes())) break;
                    },
                    .global => |global| if (next != .global or global.ty != next.global.ty) break,
                    .call, .error_name, .literal_record => unreachable,
                }
                current.dependency.observed = old.observed;
                break :blk current;
            },
        };
        dest.appendAssumeCapacity(binding);
    } else return true;
    return false;
}

fn beginFunction(s: *Sema) void {
    const p = &s.file.program;
    const node = s.caller.decl.src_node;
    s.baseline = p.tree.nodeData(node).node_and_node[0];
    s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(node))).?;
}

fn minimalParameter(s: *Sema, start: u8) !Local {
    var words: [4]ir.Ref = undefined;
    for (&words, start..) |*word, slot| word.* = try s.parameter(@intCast(slot), .qword);
    return .minimal(words);
}

pub fn analyzeMain(s: *Sema, main: Program.Main) !ir.Function {
    s.beginFunction();
    try s.locals.put(s.arena, main.param.toRef(), try s.minimalParameter(0));
    return s.functionBody(main.body, main.result);
}

pub fn analyze(s: *Sema, known: ?[]const u64) !ir.Function {
    const p = &s.file.program;
    const decl = s.caller.decl;
    const inline_body = if (known != null) p.inlineBody(decl) else null;
    var named: NamedParams = .{ .sema = s, .file = s.file, .enclosing = s.caller.enclosing };
    var site: Program.generic.Site = .declaration;
    const info = p.resolveFunction(decl, s.caller.instance, inline_body, &named, s.caller.context(s.symbols), &site) catch |err| return s.signatureFailure(s.caller, site, err);
    s.return_enum = named.result;
    s.beginFunction();
    var tuples: [Program.max_parameters][]Local = undefined;
    var empty_records: std.bit_set.Static(Program.max_parameters) = .empty;
    var layout: Program.CallLayout = .empty;
    for (info.params, 0..) |param, index| {
        if (s.caller.instance.len != 0 and s.caller.instance[index] == .tuple) {
            const fields = s.caller.instance[index].tuple;
            tuples[index] = try s.arena.alloc(Local, fields.len);
            for (fields, tuples[index]) |field, *element| {
                const slot = (try layout.field(field)).start;
                element.* = switch (field) {
                    .literal => |n| .{ .integer = .{ .literal = n } },
                    .runtime => |ty| .typed(ty, try s.parameter(slot, ty.storage())),
                    .array_ptr => |array| .sequenceParameter(.{
                        .elem = .{ .scalar = array.ty.elem },
                        .passing = if (array.mode == .writable) .mutable_array else .const_array,
                        .alignment = array.alignment,
                        .array_len = array.ty.len,
                        .optional_c = false,
                        .array_sentinel = array.sentinel,
                    }, param, try s.parameter(slot, .qword), undefined, false),
                    .slice => |ptr| .{ .sequence = .sliceValue(Program.Result.fromSlice(ptr).slice, param.toRef(), try s.parameter(slot, .qword), try s.parameter(slot + 1, .qword)) },
                };
            }
            continue;
        }
        if (!info.signature.runtime(index)) continue;
        const span = try info.signature.place(&layout, index);
        const slot = span.start;
        if (info.signature.callbacks.isSet(index)) {
            const sig = info.signature.aggregate_info[index].callback;
            if (sig.result.errors()) |set| {
                for (set.owners) |owner| try s.reads.append(s.arena, .declSource(p, owner));
            }
            try s.locals.put(s.arena, param.toRef(), .{ .function_pointer = .{
                .ptr = try s.parameter(slot, .qword),
                .signature = sig,
            } });
            continue;
        }
        const ty = info.signature.parameter(index);
        try s.observeElement(ty.elem);
        const local: Local = if (info.signature.error_params.isSet(index))
            .{ .error_identity = try s.parameter(slot, .qword) }
        else if (info.signature.optional_pointers.isSet(index))
            .optionalParameter(ty, param, try s.parameter(slot, .qword), if (span.len == 2) try s.parameter(slot + 1, .qword) else null)
        else if (ty.passing == .minimal)
            try s.minimalParameter(slot)
        else if (ty.wideInteger()) |int|
            .{ .wide = .{ .ty = int, .lo = try s.parameter(slot, .qword), .hi = try s.parameter(slot + 1, .qword) } }
        else if (named.enums[index]) |e|
            .{ .enum_value = .{ .ty = e, .ref = try s.parameter(slot, Program.storageWidth(e.tag)) } }
        else if (named.records[index]) |ty_info|
            .{ .packed_value = .{ .ty = ty_info, .ref = try s.parameter(slot, Program.storageWidth(ty_info.carrier)) } }
        else if (ty.passing == .read_only or ty.passing == .writable or ty.passing.isMany() or ty.passing == .many_string)
            .borrowedParameter(ty, param, try s.parameter(slot, .qword), info.signature.result)
        else if (ty.passing.isSlice() or ty.passing.isArray())
            .sequenceParameter(ty, param, try s.parameter(slot, .qword), if (span.len == 2) try s.parameter(slot + 1, .qword) else undefined, info.signature.sharedTable(index))
        else switch (ty.elem) {
            .type_value, .slice, .incomplete, .row => return error.UnsupportedSignature,
            .scalar => |scalar| if (scalar.wideOptional()) .{ .optional = .{
                .ty = scalar.optional,
                .ref = try s.parameter(slot, .qword),
                .status = try s.parameter(slot + 1, .byte),
            } } else Local.typed(scalar, try s.parameter(slot, scalar.storage())),
            .record => |record| if (span.len == 0) {
                empty_records.set(index);
                continue;
            } else .{ .record = .{ .ty = record, .ptr = try s.parameter(slot, .qword) } },
        };
        try s.locals.put(s.arena, param.toRef(), local);
    }
    const result = info.signature.result;
    if (result.recordPayload()) |ty| _ = try s.observeRecord(ty);
    if (result.indirectLayout() != null) {
        s.return_ptr = try s.parameter(try layout.hiddenReturn(), .qword);
        // The producer embeds tag ordinals even when the layout stays the same.
        if (result == .error_tagged) try s.reads.append(s.arena, .declSource(p, p.decls.getIndex(result.error_tagged.payload.name).?));
        if (result.slicePayload()) |slice| try s.observeElement(slice.elem);
    }
    // IR numbers parameters by value index. Emit constants only after
    // all runtime parameters, even when the source interleaves them.
    assert(layout.count == s.values.items.len);
    if (known) |words| {
        if (words.len != layout.count) return error.ArgumentCount;
        for (info.params, 0..) |param, index| {
            if (s.caller.instance.len != 0 and s.caller.instance[index] == .tuple) {
                for (tuples[index]) |*element| try s.bindKnown(element, words);
                continue;
            }
            const local = s.locals.getPtr(param.toRef()) orelse continue;
            try s.bindKnown(local, words);
        }
    }
    if (result == .record and result.record.fields.len == 0) s.return_ptr = try s.stackSpace(result.record.layout);
    for (info.params, 0..) |param, index| {
        if (empty_records.isSet(index)) {
            const record = info.signature.parameter(index).elem.record;
            try s.locals.put(s.arena, param.toRef(), .{ .record = .{ .ty = record, .ptr = try s.stackSpace(record.layout) } });
        }
        if (s.caller.instance.len != 0 and s.caller.instance[index] == .tuple) {
            for (s.caller.instance[index].tuple, tuples[index]) |field, *element| {
                if (field == .array_ptr) element.sequence.len = try s.coerce(.{ .literal = field.array_ptr.ty.len }, usize_type);
            }
        }
        if (info.signature.runtime(index) and info.signature.passing[index].isArray()) {
            s.locals.getPtr(param.toRef()).?.sequence.len = try s.coerce(.{ .literal = info.signature.parameter(index).array_len }, usize_type);
        }
    }
    try s.bindInstance(info.params, &info.signature, &tuples);
    try s.borrowParameters(info.params);
    var input = try s.functionBody(info.body, result);
    if (s.caller.decl.linkage == .@"export") input.floats = info.signature.floats;
    return input;
}

fn functionBody(s: *Sema, body: []const Inst.Index, result: Program.Result) !ir.Function {
    const p = &s.file.program;
    const decl = s.caller.decl;
    const node = decl.src_node;
    var buf: [2]Ast.Node.Index = undefined;
    const statements = p.tree.blockStatements(&buf, p.tree.nodeData(node).node_and_node[1]) orelse return error.UnsupportedBody;

    // Callers replay the signature, but even a leaf must recheck its
    // return statements when a separately declared set changes.
    if (result.errors()) |set| {
        for (set.owners) |index| try s.reads.append(s.arena, .declSource(p, index));
    }
    var input = s.lowerBody(statements, body, result) catch |err| return switch (err) {
        error.UnsupportedTest => error.UnsupportedBody,
        else => err,
    };
    if (decl.linkage == .@"export" and result == .scalar and result.scalar == .integer and result.scalar.integer.bits() < 32)
        input.result_extension = result.scalar.integer.signedness();
    return input;
}

fn bindKnown(s: *Sema, local: *Local, words: []const u64) !void {
    if (local.* == .wide) {
        local.wide.lo = try s.add(.{ .width = .qword, .kind = .{ .constant = words[local.wide.lo] } });
        local.wide.hi = try s.add(.{ .width = .qword, .kind = .{ .constant = words[local.wide.hi] } });
        return;
    }
    if (local.* == .optional) {
        if (local.optional.status) |status| {
            local.optional.ref = try s.add(.{ .width = .qword, .kind = .{ .constant = words[local.optional.ref] } });
            local.optional.status = try s.add(.{ .width = .byte, .kind = .{ .constant = words[status] } });
            return;
        }
    }
    const ty, const slot = s.localWord(local.*) catch return;
    const ref = try s.add(.{ .width = ty.storage(), .kind = .{ .constant = words[slot] } });
    local.* = .typed(ty, ref);
}

fn bindInstance(s: *Sema, params: []const Inst.Index, sig: *const Program.Signature, tuples: []const []const Local) !void {
    var voids = sig.void_params.iterator(.{});
    while (voids.next()) |index| try s.locals.put(s.arena, params[index].toRef(), .void_value);
    for (s.caller.instance, 0..) |arg, index| {
        const local: Local = switch (arg) {
            .fixed, .shared_table, .inferred, .inferred_pointer, .inferred_array, .inferred_record, .void_value => continue,
            .function => .{ .function = .{ .parameter = @intCast(index) } },
            .target_cpu => .target_cpu,
            .options => |o| .{ .options = o.fields },
            .inline_tuple, .tuple => .{ .tuple = tuples[index] },
            .inline_struct => |fields| .{ .struct_type = fields },
            .inline_mask => |mask| .{ .bool_vector = mask },
            .inline_vector => |v| .{ .int_vector = v },
            .enum_arg => |name| try s.parameterEnum(params[index], name),
            .null_enum => try s.parameterEnum(params[index], null),
            .type_arg => |ty| .{ .type_value = ty },
            .record_type => |ty| .{ .record_type = ty },
            .literal => |n| .{ .integer = .{ .literal = n } },
            .wide_int => |v| .{ .wide_int = v },
            .vector_arg => |v| .{ .vector_arg = v },
            .spill => |v| .{ .spill = v },
            .string => |bytes| try s.comptimeBytes(bytes),
            .value_arg => |v| .typed(v.ty, try s.add(.{ .width = v.ty.storage(), .kind = .{ .constant = v.bits } })),
        };
        try s.locals.put(s.arena, params[index].toRef(), local);
    }
}

fn parameter(s: *Sema, slot: u8, width: ir.Width) !ir.Ref {
    assert(slot == s.values.items.len);
    return s.add(.{ .width = width, .kind = .{ .parameter = slot } });
}

fn observeElement(s: *Sema, elem: Program.Element) !void {
    if (elem == .record) _ = try s.observeRecord(elem.record);
}

fn observeRecord(s: *Sema, record: *const Program.Record) !u32 {
    for (s.reads.items, 0..) |read, i| if (read.fact == .record and read.fact.record == record) return @intCast(i);
    try s.reads.append(s.arena, .layout(record, s.caller.decl));
    return @intCast(s.reads.items.len - 1);
}

fn raiseQuota(s: *Sema, ref: Inst.Ref) !void {
    const n = s.knownInt(try s.expression(ref, 0, null)) orelse return error.RuntimeArgument;
    s.evaluation.raiseQuota(std.math.cast(u32, n) orelse return error.OutOfRange);
}

// Zig 0.17 allows repeated settings in one block. Validate every operand,
// but keep Debug checks even where a violation would be undefined behavior.
fn checkRuntimeSafety(s: *Sema, inst: Inst.Index, stmt: Ast.Node.Index) !void {
    const p = &s.file.program;
    const data = p.data(inst).un_node;
    if (data.src_node.toAbsolute(s.baseline) != stmt) return error.UnsupportedBody;
    var buf: [2]Ast.Node.Index = undefined;
    const arg = p.tree.builtinCallParams(&buf, stmt).?[0];
    if (data.operand == .undef or data.operand == .undef_bool) {
        s.report(s.file, p.tree.nodeToSpan(arg), .{ .lowering = "use of undefined value here causes illegal behavior" });
        return error.ComptimeError;
    }
    if (try s.conditionBranch(inst, data.operand, 0) == .runtime) {
        s.report(s.file, p.tree.nodeToSpan(arg), .{ .lowering = "operand to '@setRuntimeSafety' must be comptime-known" });
        return error.RuntimeArgument;
    }
}

const BreakScope = struct {
    target: Inst.Index,
    continue_block: ?Inst.Index = null,
    ends_break: bool = false,
};

fn valueBlock(s: *Sema, inst: Inst.Index, statements: []const Ast.Node.Index, result: Program.Result, depth: u32) !?Local {
    if (s.deferred.items.len != 0) return error.UnsupportedBody;
    const outer = s.value_block;
    defer s.value_block = outer;
    s.value_block = inst;
    if (!try s.lowerStatements(statements, s.file.program.blockBody(inst), result, depth + 1)) return error.UnsupportedBody;
    // A return exits the function. Only a break targeting this block binds a value.
    return s.locals.get(inst.toRef());
}

const ungroup = iteration.ungroup;

// Pair each source statement with its ZIR result. A comptime-true guard
// terminates the body; a runtime guard leaves the false arm open.
fn statementsBeforeReturn(s: *Sema, statements: []const Ast.Node.Index, body: []const Inst.Index, result: Program.Result, depth: u32, label: ?*BreakScope) anyerror!bool {
    if (depth >= 64) return error.ExpressionTooDeep;
    const p = &s.file.program;
    const unsupported = if (result == .error_void) error.UnsupportedTest else error.UnsupportedBody;
    var count: usize = 0;
    var discarded: usize = 0;
    var store: ?Inst.Bin = null;
    var components: aggregate.Stores = .empty;
    var index: usize = 0;
    while (index < body.len) : (index += 1) {
        const inst = body[index];
        // AstGen emits nothing at registration. Each exit carries the
        // active bodies in reverse order, after the return operand.
        while (count < statements.len) : (count += 1) {
            const stmt = statements[count];
            const tag = p.tree.nodeTag(stmt);
            if (tag != .@"defer" and tag != .@"errdefer") break;
            errdefer s.statementFailure(stmt);
            if (s.folded_return != null) return unsupported;
            if (depth != 0 and !scopedAction(p.tree, stmt)) return unsupported;
            if (tag == .@"errdefer" and !result.fallible()) return unsupported;
            const action = p.tree.nodeData(stmt).node;
            if (!iteration.assignment(p.tree, action) and !error_flow.callSyntax(p.tree, action)) return unsupported;
            try s.deferred.append(s.arena, stmt);
        }
        switch (p.tag(inst)) {
            .@"defer" => {
                if (s.exit_defers.len != 0) return unsupported;
                s.exit_defers = cleanups.firstRun(p.zir, body[index..]);
                index += s.exit_defers.len - 1;
                continue;
            },
            .extended => {
                const ext = p.data(inst).extended;
                if (ext.opcode == .branch_hint) {
                    const hint = p.zir.extraData(Inst.UnNode, ext.operand).data;
                    if (count != 0 or statements.len == 0 or hint.node.toAbsolute(s.baseline) != statements[0]) return unsupported;
                    _ = std.meta.stringToEnum(std.lang.BranchHint, try literalName(p, hint.operand)) orelse return error.MissingMember;
                    count += 1;
                    continue;
                }
                if (ext.opcode != .disable_instrumentation) continue;
                // Neither the interpreter nor native code inserts instrumentation.
                // Debug safety checks are independent of this directive.
                const node: Ast.Node.Offset = @fromBackingInt(@bitCast(ext.operand));
                if (store != null or count >= statements.len or statements[count] != node.toAbsolute(s.baseline)) return unsupported;
                count += 1;
                continue;
            },
            .compile_error => {
                try s.endCompileError(inst);
                return true;
            },
            .block => {
                const node = p.data(inst).pl_node.src_node.toAbsolute(s.baseline);
                if (p.tree.nodeTag(node) == .@"orelse" and fallbackTag(p.tree, node) == .@"return" and count < statements.len and discardRhs(p.tree, statements[count]) == node) {
                    if (discarded != 0 or store != null) return unsupported;
                    const cond = try p.conditional(inst);
                    if (cond.yes.len != 3 or p.tag(cond.yes[0]) != .optional_payload_unsafe or p.tag(cond.yes[1]) != .ensure_result_non_error or
                        p.data(cond.yes[1]).un_node.operand != cond.yes[0].toRef() or try p.voidTarget(cond.yes[2]) != inst) return unsupported;
                    s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(node))).?;
                    if (try s.guardReturn(try s.conditionBranch(inst, cond.condition, depth), cond.no, result, false)) return true;
                    count += 1;
                    continue;
                }
                // A discarded catch has its ensure_result_non_error inside
                // the success arm. Match the whole RHS, never a nested call.
                if (p.tree.nodeTag(node) == .@"catch" and count < statements.len and discardRhs(p.tree, statements[count]) == node) {
                    if (discarded != 0 or store != null) return unsupported;
                    s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(node))).?;
                    if (isCapture(p.tree, node)) {
                        if (try s.capturedCatch(node, inst.toRef(), result, depth, .discard)) return true;
                    } else if (try s.catchStatement(inst, result, depth, .discard)) return true;
                    count += 1;
                    continue;
                }
                var buf: [2]Ast.Node.Index = undefined;
                const nested = p.tree.blockStatements(&buf, node) orelse continue;
                if (count < statements.len and p.tree.nodeTag(statements[count]) == .simple_var_decl and
                    ungroup(p.tree, p.tree.simpleVarDecl(statements[count]).ast.init_node.unwrap().?) == node and
                    p.tree.isTokenPrecededByTags(p.tree.nodeMainToken(node), &.{ .identifier, .colon }))
                {
                    if (store != null) return unsupported;
                    // Let the binding infer a switch whose prongs supply the block value.
                    if (nested.len == 1 and p.tree.fullSwitch(nested[0]) != null) continue;
                    if (try s.valueBlock(inst, nested, result, depth) == null) return true;
                    continue;
                }
                // A void initializer in a declaration or return is checked with its aggregate.
                if (nested.len == 0 and (count == statements.len or p.tree.nodeTag(statements[count]) == .simple_var_decl)) continue;
                if (store != null or count >= statements.len or statements[count] != node) return unsupported;
                // A labeled block has an explicit ensure_result_used below.
                if (p.tree.isTokenPrecededByTags(p.tree.nodeMainToken(node), &.{ .identifier, .colon })) continue;
                // AstGen scopes locals by ZIR reference. Keep outer writes and
                // emit nested effects directly into the current control flow.
                const outer = s.variables.count();
                defer s.variables.shrinkRetainingCapacity(outer);
                if (try s.selectedStatements(inst, node, p.blockBody(inst), result, depth)) return true;
                count += 1;
                continue;
            },
            .set_runtime_safety => {
                if (store != null or count >= statements.len) return unsupported;
                try s.checkRuntimeSafety(inst, statements[count]);
                count += 1;
                continue;
            },
            .set_eval_branch_quota => {
                if (store != null or count >= statements.len) return unsupported;
                // The interpreter lowers a function on first entry. Only an
                // entry directive can run here before any suspended call.
                if (s.evaluation.depth != 0 and (depth != 0 or count != 0 or s.query_depth != 0)) return unsupported;
                const data = p.data(inst).un_node;
                if (data.src_node.toAbsolute(s.baseline) != statements[count]) return unsupported;
                try s.raiseQuota(data.operand);
                count += 1;
                continue;
            },
            .memset, .memcpy, .memmove => {
                if (store != null or count >= statements.len) return unsupported;
                try s.lowerMemory(inst, statements[count]);
                count += 1;
                continue;
            },
            .validate_destructure => {
                if (store != null or count >= statements.len) return unsupported;
                const stmt = statements[count];
                errdefer s.statementFailure(stmt);
                index += try s.destructureConstants(stmt, body[index..], depth);
                count += 1;
                continue;
            },
            .store_node, .store_to_inferred_ptr, .validate_ptr_array_init, .validate_ptr_struct_init => {
                // A for expression initializes its own counter even when
                // nested inside another store or declaration.
                if (p.tag(inst) == .store_node and iteration.isCounter(p.zir, p.storeOperands(inst))) {
                    const node = p.data(inst).pl_node.src_node.toAbsolute(s.baseline);
                    if (p.tree.fullFor(node) != null) continue;
                }
                if ((result.recordPayload() != null or result == .error_tagged or result == .array) and count == statements.len and store == null and p.tag(body[body.len - 1]) == .ret_load) {
                    if (p.tag(inst) == .store_to_inferred_ptr) return unsupported;
                    if (!try components.collect(s.arena, &p.zir, inst)) store = p.storeOperands(inst);
                    continue;
                }
                if (store != null or count >= statements.len) return unsupported;
                const stmt = statements[count];
                if (p.tree.nodeTag(stmt) == .assign and (p.tag(inst) == .validate_ptr_array_init or p.tag(inst) == .validate_ptr_struct_init)) {
                    try s.assignAggregate(inst, &components);
                    count += 1;
                    continue;
                }
                if (p.tag(inst) != .store_to_inferred_ptr and try components.collect(s.arena, &p.zir, inst)) {
                    if (p.tree.nodeTag(stmt) != .simple_var_decl and p.tree.nodeTag(stmt) != .local_var_decl and p.tree.nodeTag(stmt) != .assign) return unsupported;
                    continue;
                }
                if (p.tag(inst) == .store_node and iteration.assignment(p.tree, stmt)) {
                    s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(stmt))).?;
                    errdefer if (p.data(inst).pl_node.src_node.toAbsolute(s.baseline) == stmt) s.statementFailure(stmt);
                    errdefer s.conversionFailure(s.file, p.tree.nodeData(stmt).node_and_node[1]);
                    try s.assign(p.storeOperands(inst), null);
                    count += 1;
                } else store = p.storeOperands(inst);
                continue;
            },
            .ret_load => {
                if ((result.recordPayload() == null and result != .error_tagged and result != .array) or count != statements.len or inst != body[body.len - 1]) return unsupported;
                // Contextual literals initialize ret_ptr just like a typed local.
                const ret = p.data(inst).un_node;
                s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(ret.src_node.toAbsolute(s.baseline)))).?;
                const validation = if (store) |bin| blk: {
                    if (bin.lhs != ret.operand or p.tag(bin.rhs.toIndex() orelse return unsupported) != .struct_init_empty_result) return unsupported;
                    break :blk null;
                } else (try components.take(ret.operand)).toIndex() orelse return unsupported;
                if (result == .array) {
                    if (validation) |v| if (p.tag(v) != .validate_ptr_array_init) return error.TypeMismatch;
                    const ptrs = if (validation) |v| aggregate.Stores.components(&p.zir, v) else &.{};
                    if (ptrs.len != result.array.len) return error.ArrayLengthMismatch;
                    const elem = result.array.elem;
                    for (ptrs, 0..) |ptr, slot| {
                        try s.storeScalar(s.return_ptr.?, @intCast(slot * elem.layout().size), elem, try components.take(ptr.toRef()), depth);
                    }
                } else if (result == .error_tagged) {
                    const v = validation orelse return error.TypeMismatch;
                    if (p.tag(v) != .validate_ptr_struct_init) return unsupported;
                    if (try s.initVariant(s.return_ptr.?, 0, result.error_tagged.payload, v.toRef(), &components, depth)) return error.UnsupportedBody;
                } else {
                    if (validation) |v| if (p.tag(v) != .validate_ptr_struct_init) return unsupported;
                    const ty = result.recordPayload().?;
                    const fields = if (validation) |v| try components.record(&p.zir, v, try s.arena.alloc(aggregate.InitField, ty.fields.len)) else &.{};
                    if (try s.initRecord(s.return_ptr.?, 0, ty, fields, &components, depth)) return error.UnsupportedBody;
                }
                if (components.values.count() != 0) return unsupported;
                try s.endReturn(if (result.fallible()) try s.coerce(.{ .literal = 0 }, byte) else s.return_ptr.?);
                return true;
            },
            .call, .field_call, .builtin_call => if (!p.callStatement(inst)) continue,
            .dbg_var_val, .dbg_var_ptr, .ensure_result_used, .ensure_result_non_error => {},
            else => continue,
        }
        if (count >= statements.len) return unsupported;
        if (discarded != 0 and p.tag(inst) != .ensure_result_non_error) return unsupported;
        const stmt = ungroup(p.tree, statements[count]);
        count += 1;
        if (error_flow.isCall(p.tag(inst))) {
            if (!error_flow.callSyntax(p.tree, stmt)) return unsupported;
            s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(stmt))).?;
            if (try s.statementCall(inst, stmt)) return true;
            continue;
        }
        if (p.tag(inst) == .ensure_result_non_error) {
            const rhs = s.discardOperand(stmt, inst, &discarded) orelse return unsupported;
            errdefer if (p.data(inst).un_node.src_node.toAbsolute(s.baseline) == rhs) s.statementFailure(stmt);
            if (discarded != 0) count -= 1;
            s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(rhs))).?;
            var ref = p.data(inst).un_node.operand;
            if (isTry(p.tree, rhs)) {
                if (try s.lowerTry(rhs, ref.toIndex() orelse return unsupported, result, .discard)) return true;
                continue;
            }
            // &var names the binding directly. A temporary address needs
            // no storage, but computing its operand can still call or trap.
            if (s.variables.contains(ref)) continue;
            if (ref.toIndex()) |i| {
                if (p.tag(i) == .ref) ref = p.data(i).un_tok.operand;
            }
            if (ref.toIndex()) |i| {
                if (error_flow.isCall(p.tag(i)) and !s.locals.contains(ref)) {
                    try s.discardCall(i);
                    continue;
                }
            }
            try s.bindDiscard(ref);
            continue;
        }
        if (p.tag(inst) == .ensure_result_used) {
            errdefer if (p.data(inst).un_node.src_node.toAbsolute(s.baseline) == stmt) s.statementFailure(stmt);
            s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(stmt))).?;
            const block = p.data(inst).un_node.operand.toIndex() orelse return unsupported;
            var nested_buf: [2]Ast.Node.Index = undefined;
            if (p.tree.blockStatements(&nested_buf, stmt)) |nested| {
                if (p.tag(block) != .block or p.data(block).pl_node.src_node.toAbsolute(s.baseline) != stmt) return unsupported;
                const inner = p.blockBody(block);
                if (inner.len == 0 or try p.voidTarget(inner[inner.len - 1]) != block) return unsupported;
                const outer = s.variables.count();
                defer s.variables.shrinkRetainingCapacity(outer);
                const base = s.deferred.items.len;
                defer s.deferred.shrinkRetainingCapacity(base);
                var scope: BreakScope = .{ .target = block };
                // Fallthrough and an explicit final break share the void
                // terminator checked above. Keep its defers in the ZIR body.
                const explicit = nested.len != 0 and p.tree.nodeTag(nested[nested.len - 1]) == .@"break";
                const prefix = nested[0 .. nested.len - @intFromBool(explicit)];
                if (try s.statementsBeforeReturn(prefix, inner, result, depth + 1, &scope)) return true;
                try s.leaveScope(base);
                continue;
            }
            if (label) |scope| {
                const unroll = scope.continue_block != null;
                const node = if (unroll and p.tree.nodeTag(stmt) == .@"comptime") p.tree.nodeData(stmt).node else stmt;
                if (iteration.guardedExit(p.tree, node)) {
                    const guard = try p.ifStatement(inst);
                    const target = try p.exitTarget(guard.action, if (unroll) .break_inline else .@"break");
                    if (target != scope.target and target != scope.continue_block) return unsupported;
                    if (p.data(guard.action).@"break".operand != .void_value) return unsupported;
                    const edge = try s.conditionBranch(block, guard.condition, 0);
                    if (edge == .runtime) {
                        if (unroll) return error.UnsupportedCondition;
                        if (s.deferred.items.len != 0 or s.folded_return != null or s.value_block != null) return unsupported;
                        // Only the fallthrough arm executes the rest of the labeled block.
                        const operand = s.blocks.items[edge.runtime].exit.branch.lhs;
                        const yes = try s.endArm(operand);
                        try s.beginElse(edge.runtime);
                        const incoming = s.variables;
                        s.variables = try incoming.clone(s.arena);
                        const pending = s.early_returns.items.len;
                        if (try s.statementsBeforeReturn(statements[count..], body[index + 1 ..], result, depth + 1, scope)) return unsupported;
                        if (pending != s.early_returns.items.len or s.deferred.items.len != 0) return unsupported;
                        const no = try s.endArm(operand);
                        const right = s.variables;
                        s.variables = incoming;
                        try s.joinAssignments(edge.runtime, yes, no, incoming, right);
                        return false;
                    }
                    if (edge.known) {
                        s.exit_defers = cleanups.firstRun(p.zir, guard.yes);
                        scope.ends_break = target == scope.target;
                        return false;
                    }
                    continue;
                }
            }
            if (isTry(p.tree, stmt)) {
                if (try s.lowerTry(stmt, block, result, .statement)) return true;
                continue;
            }
            if (p.tree.nodeTag(stmt) == .@"comptime") {
                var buf: [2]Ast.Node.Index = undefined;
                if (p.tree.blockStatements(&buf, p.tree.nodeData(stmt).node)) |nodes| {
                    if (p.tag(block) != .block_comptime or p.data(block).pl_node.src_node.toAbsolute(s.baseline) != stmt) return unsupported;
                    if (s.folded_return) |dest| if (nodes.len != 0 and p.tree.nodeTag(nodes[nodes.len - 1]) == .@"return") {
                        dest.* = (try s.comptimeReturn(block)).toRef();
                        return true;
                    };
                    if (try s.checkBlock(s.caller, block, stmt, result)) return true;
                    continue;
                }
                try s.comptimeVoidCall(stmt, block);
                continue;
            }
            if (isCapture(p.tree, stmt)) {
                if (try s.capturedCatch(stmt, block.toRef(), result, depth, .statement)) return true;
                continue;
            }
            if (p.tag(block) == .switch_block) {
                const sel = try s.typeSwitch(block) orelse {
                    if (s.loop_continue != null) {
                        const key, const sw = try s.decodeSwitch(block, depth, .loop_statement);
                        if (try s.statementSwitch(block, stmt, key, sw, result, depth)) return true;
                        continue;
                    }
                    if (count == statements.len and s.deferred.items.len == 0 and index + 1 < body.len) {
                        const ret = body[body.len - 1];
                        // Close an expanded prong's try exits against its success
                        // return before starting the next prong.
                        const success = result == .error_void and s.inline_depth != 0 and (p.tag(ret) == .ret_implicit or
                            (p.tag(ret) == .ret_node and p.data(ret).un_node.operand == .void_value));
                        if (success or (result == .error_scalar and p.tag(ret) == .ret_node and s.locals.contains(p.data(ret).un_node.operand))) {
                            for (body[index + 1 .. body.len - 1]) |part| switch (p.tag(part)) {
                                .dbg_stmt, .restore_err_ret_index_fn_entry, .restore_err_ret_index_unconditional => {},
                                else => return unsupported,
                            };
                            const key, const sw = try s.decodeSwitch(block, depth, if (success) .returns else .statement);
                            try s.returnSwitch(block, key, sw, result, stmt, depth, ret);
                            return true;
                        }
                    }
                    if (label) |scope| if (scope.continue_block != null) {
                        const key, const sw = try s.decodeSwitch(block, depth, .inline_loop);
                        const arm = try s.selectedCase(key, sw) orelse return error.UnsupportedCondition;
                        if (arm.result.toIndex()) |exit| if (p.tag(exit) == .break_inline) {
                            const target = try p.exitTarget(exit, .break_inline);
                            if (target != scope.target and target != scope.continue_block) return unsupported;
                            if (p.data(exit).@"break".operand != .void_value) return unsupported;
                            scope.ends_break = target == scope.target;
                            return false;
                        };
                        const node = try switch_cases.statement(arm.index, p.tree, stmt);
                        if (try s.selectedStatements(block, node, arm.body, result, depth)) return true;
                        continue;
                    };
                    const key, const sw = try s.decodeSwitch(block, depth, .returns);
                    if (try s.statementSwitch(block, stmt, key, sw, result, depth)) return true;
                    continue;
                };
                defer s.endSelection(block, sel);
                const target = try switch_cases.statement(sel.index, p.tree, stmt);
                if (p.tree.nodeTag(target) == .@"comptime" or error_flow.callSyntax(p.tree, target)) {
                    const expr = (try p.result(sel.body)).toIndex() orelse return unsupported;
                    if (try p.breakTarget(sel.body[sel.body.len - 1]) != block) return unsupported;
                    if (p.tree.nodeTag(target) == .@"comptime") {
                        try s.comptimeVoidCall(target, expr);
                    } else {
                        if (!error_flow.isCall(p.tag(expr))) return unsupported;
                        if (try s.statementCall(expr, target)) return true;
                    }
                    continue;
                }
                // An unbraced switch arm can guard a break from the
                // enclosing labeled block with a captured type property.
                if (label) |scope| if (scope.continue_block == null and iteration.guardedExit(p.tree, target)) {
                    const expr = (try p.result(sel.body)).toIndex() orelse return unsupported;
                    const guard = try p.ifBlock(expr);
                    if (try p.voidTarget(guard.action) != scope.target) return unsupported;
                    const edge = try s.conditionBranch(expr, guard.condition, 0);
                    if (edge == .runtime) return error.UnsupportedCondition;
                    if (edge.known) {
                        s.exit_defers = cleanups.firstRun(p.zir, guard.yes);
                        scope.ends_break = true;
                        return false;
                    }
                    continue;
                };
                if (try s.selectedStatements(block, target, sel.body, result, depth)) return true;
                continue;
            }
            if (p.tag(block) == .loop or (p.tag(block) == .block_inline and (p.tree.fullFor(stmt) != null or p.tree.fullWhile(stmt) != null))) {
                if (p.tree.fullFor(stmt) == null) if (s.value_block) |target| {
                    // A final while followed by `break :label fallback` has
                    // the same exits as a while expression with an else arm.
                    const last = body[body.len - 1];
                    if (count == statements.len and p.tag(block) == .loop and p.tag(last) == .@"break" and
                        try p.breakTarget(last) == target)
                    {
                        var value: LoopValue = .{ .depth = depth, .arg_type = null, .outer = target };
                        if (try s.lowerLoop(stmt, block, result, &value)) return true;
                        if (value.ty) |ty| {
                            try s.bindConst(target.toRef(), .typed(ty, value.ref));
                            try s.emitActions(0, cleanups.firstRun(p.zir, body[index + 1 ..]), false);
                            return true;
                        }
                        continue;
                    }
                };
                if (try s.lowerLoop(stmt, block, result, null)) return true;
                continue;
            }
            if (s.deferred.items.len != 0 or result == .record or result == .error_tagged or result == .array or !iteration.simpleIf(p.tree, stmt, false)) {
                if (try s.statementIf(block, stmt, result, depth)) return true;
                continue;
            }
            if (try s.lowerIf(inst, try p.ifStatement(inst), result)) return true;
            continue;
        }
        const local = switch (p.tree.nodeTag(stmt)) {
            .simple_var_decl => p.tree.simpleVarDecl(stmt),
            .local_var_decl => p.tree.localVarDecl(stmt),
            .aligned_var_decl => p.tree.alignedVarDecl(stmt),
            .assign_destructure => {
                if (store != null) return unsupported;
                index += try s.destructureSwitch(stmt, body, index, result, depth);
                continue;
            },
            else => return unsupported,
        };
        errdefer if (std.mem.eql(u8, p.data(inst).str_op.getStr(p.zir), p.tree.tokenSlice(local.ast.mut_token + 1))) s.statementFailure(stmt);
        const init_node = local.ast.init_node.unwrap().?;
        s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(init_node))).?;
        errdefer s.conversionFailure(s.file, init_node);
        const ref = p.data(inst).str_op.operand;
        if (p.tag(inst) == .dbg_var_ptr) {
            const ptr = ref.toIndex() orelse return unsupported;
            if (local.comptime_token != null and p.addresses.contains(ref)) return unsupported;
            const mutable = p.tag(ptr) == .alloc_mut or extendedAlloc(p, ptr);
            if (mutable or p.tag(ptr) == .make_ptr_const) {
                const alloc = if (mutable) ptr else p.data(ptr).un_node.operand.toIndex() orelse return unsupported;
                const aligned = if (extendedAlloc(p, alloc)) try s.alignedLocal(alloc) else null;
                if (aligned == null and !mutable and p.tag(alloc) != .alloc) return unsupported;
                const ty = if (aligned) |a| a.ty orelse return unsupported else p.data(alloc).un_node.operand;
                if (store) |assignment| if (assignment.lhs != alloc.toRef()) return unsupported;
                const rhs = if (store) |assignment| assignment.rhs else try components.take(alloc.toRef());
                if (mutable and aligned == null and rhs == .undef) if (try s.localPackedType(ty)) |record| {
                    if (p.addresses.contains(ref)) return unsupported;
                    try s.variables.put(s.arena, ref, .{ .ty = .{ .integer = record.carrier }, .packed_type = record, .ref = null });
                    store = null;
                    continue;
                };
                const initial_value = s.typedAggregate(ty, rhs, &components) catch |err| return s.localTypeFailure(local, err);
                if (initial_value) |initial| {
                    var value = initial;
                    if (aligned) |a| try s.alignArray(&value, a.alignment);
                    if (mutable and (initial == .int_vector or initial == .byte_vector)) value = .{ .vector_storage = try s.vectorArray(initial) };
                    if (mutable and value == .packed_value) {
                        try s.bindMutableAggregate(ref, value);
                        store = null;
                        continue;
                    }
                    if (mutable and value == .record) value.record.writer = ref;
                    if (mutable and value == .sequence and value.sequence.elem != .type_value)
                        value.sequence.writer = ref;
                    try s.locals.put(s.arena, ref, value);
                    store = null;
                    continue;
                }
            }
            const init_store = store orelse return unsupported;
            store = null;
            const initial: Variable = switch (p.tag(ptr)) {
                .alloc_comptime_mut => blk: {
                    if (init_store.lhs != ref) return unsupported;
                    if (try pointer.decode(&p.zir, p.data(ptr).un_node.operand)) |ty| {
                        if (ty.passing != .slice or ty.elem != .u8_type) return error.UnsupportedSignature;
                        const cell = try s.arena.create(Sequence);
                        cell.* = try s.knownSlice(init_store.rhs);
                        try s.locals.put(s.arena, ref, .{ .comptime_slice = .{ .value = cell, .runtime_depth = s.runtime_depth } });
                        continue;
                    }
                    var buf: [2]Ast.Node.Index = undefined;
                    if (p.tree.fullStructInit(&buf, init_node)) |initializer| {
                        const block = init_store.rhs.toIndex() orelse return unsupported;
                        if (p.tag(block) != .block_comptime) return unsupported;
                        const extra = p.zir.extraData(Inst.BlockComptime, p.data(block).pl_node.payload_index);
                        const items = p.zir.bodySlice(extra.end, extra.data.body_len);
                        for (items) |it| switch (p.tag(it)) {
                            .typeof, .elem_type, .validate_struct_init_result_ty, .struct_init_field_type, .struct_init, .struct_init_empty, .break_inline, .int, .decl_val, .field_ptr_load, .decl_ref, .as_node => {},
                            else => return unsupported,
                        };
                        const rhs = (try p.result(items)).toIndex() orelse return unsupported;
                        const ty = p.data(ptr).un_node.operand;
                        const literal = try s.readStruct(p, rhs);
                        const elem = try s.recordElement(ty);
                        if (elem != .record or (initializer.ast.type_expr.unwrap() != null and !std.meta.eql(try s.recordElement(literal.ty), elem))) return error.TypeMismatch;
                        for (elem.record.fields) |field| if (field.ty != .scalar) return unsupported;
                        const initial = try s.evaluation.evaluate(s, s.caller, rhs, .{ .ty = elem.record, .local = true });
                        const state = initial.result.record;
                        try s.locals.put(s.arena, ref, .{ .record_state = .{ .value = state, .runtime_depth = s.runtime_depth } });
                        continue;
                    }
                    break :blk try s.inlineVariable(ptr, init_store.rhs);
                },
                .alloc_mut => blk: {
                    if (init_store.lhs != ref) return unsupported;
                    const type_ref = p.data(ptr).un_node.operand;
                    const bound = (s.bindTypedLocal(type_ref, init_store) catch |err| return s.localTypeFailure(local, err)) orelse continue;
                    if (bound.wordPair()) |int| {
                        try s.bindWide(ref, try s.wideOperand(try s.infer(init_store.rhs, 0, null), int));
                        continue;
                    }
                    const ty = s.variableType(bound) catch |err| return s.localTypeFailure(local, err);
                    if (ty.wideOptional()) {
                        try s.bindWideOptional(ref, try s.wideOptionalValue(ty.optional, init_store.rhs, 0));
                        continue;
                    }
                    break :blk .{ .ty = ty, .ref = try s.initialScalar(ty, init_store.rhs) };
                },
                .resolve_inferred_alloc => blk: {
                    if (init_store.lhs != p.data(ptr).un_node.operand) return unsupported;
                    const alloc = init_store.lhs.toIndex() orelse return unsupported;
                    if (extendedAlloc(p, alloc)) {
                        const a = try s.alignedLocal(alloc);
                        if (a.ty != null or !try s.bindInferredAggregate(ref, init_store.rhs)) return unsupported;
                        const value = s.locals.getPtr(ref).?;
                        try s.alignArray(value, a.alignment);
                        if (a.is_const) value.sequence.writer = .none;
                        continue;
                    }
                    if (p.tag(alloc) == .alloc_inferred_comptime_mut) {
                        if (init_store.rhs == .bool_true or init_store.rhs == .bool_false) break :blk .{
                            .ty = .boolean,
                            .ref = try s.scalarValue(.boolean, init_store.rhs, 0),
                            .comptime_depth = s.runtime_depth,
                        };
                        const value = try s.infer(init_store.rhs, 0, null);
                        try s.bindComptimeInteger(ref, literalNumber(value) orelse return unsupported);
                        continue;
                    }
                    if (p.tag(alloc) != .alloc_inferred_mut) return unsupported;
                    break :blk (s.inferVariable(ref, init_store.rhs) catch |err| return s.localTypeFailure(local, err)) orelse continue;
                },
                else => return unsupported,
            };
            if (initial.ref != null and p.addresses.contains(ref)) {
                try s.borrowVariable(ref, initial);
            } else try s.variables.put(s.arena, ref, initial);
            continue;
        }
        if (p.tree.tokenTag(local.ast.mut_token) != .keyword_const) return unsupported;
        if (isTry(p.tree, init_node)) {
            if (try s.lowerTry(init_node, ref.toIndex() orelse return unsupported, result, .payload)) return true;
            continue;
        }
        if (ref.toIndex()) |i| if (p.tag(i) == .switch_block and !s.locals.contains(ref)) {
            if (p.tree.fullSwitch(init_node)) |sw| if (sw.label_token != null) {
                if (try s.typeSwitch(i)) |sel| {
                    const value = try s.switchInitializer(i, init_node, sel, result, depth) orelse return true;
                    try s.bindConst(ref, value);
                    continue;
                }
            };
            if (switch_cases.errorFallback(p.zir, p.zir.getSwitchBlock(i))) |ret| {
                if (try s.guardedSwitch(i, ret, result)) return true;
                continue;
            }
        };
        if (isCapture(p.tree, init_node)) {
            if (try s.capturedCatch(init_node, ref, result, depth, .binding)) return true;
            continue;
        }
        if (fallbackTag(p.tree, init_node) == .@"return") {
            const block = ref.toIndex() orelse return unsupported;
            if (p.tag(block) != .block) return unsupported;
            if (try s.guardPayload(block, result, depth)) return true;
            continue;
        }
        if (try s.registerNamespaces(inst)) continue;
        if (ref.toIndex()) |i| if (p.tag(i) == .as_node and !s.locals.contains(ref)) {
            const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
            if (try s.typedAggregate(cast.dest_type, cast.operand, &components)) |value| {
                try s.locals.put(s.arena, ref, value);
                continue;
            }
        };
        s.bindLocal(ref) catch |err| {
            if (ref.toIndex()) |i| if (p.tag(i) == .as_node) {
                const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
                const ty = s.localScalar(p.typeValue(cast.dest_type)) catch return err;
                return s.scalarFailure(err, ty, cast.operand);
            };
            return err;
        };
    }
    if (count != statements.len or store != null or components.values.count() != 0) return unsupported;
    return false;
}

const ScalarWalk = struct {
    reached: std.ArrayList(Files.Namespace) = .empty,
    container: ?names.Container = null,
    default_record: ?*const Program.Record = null,
    captures: ?struct { file: *const Files.File, factory: *const Program.Factory } = null,
    named_type: bool = false,
    // Depth alone doesn't bound repeated expansion of `next = prev + prev`.
    remaining: usize = 4096,

    fn lexical(s: *const Sema) ScalarWalk {
        const e = s.caller.enclosing orelse return .{};
        if (e.factory) |f| return .specialization(s.file, f);
        return .{ .container = e.container() };
    }

    fn specialization(file: *const Files.File, f: *const Program.Factory) ScalarWalk {
        return .{ .container = .{ .owner = f.owner, .scope = f.scope }, .captures = .{ .file = file, .factory = f } };
    }

    fn factory(walk: *const ScalarWalk, file: *const Files.File) ?*const Program.Factory {
        const c = walk.captures orelse return null;
        return if (c.file == file and c.factory.owner == walk.owner()) c.factory else null;
    }

    fn owner(walk: *const ScalarWalk) ?Inst.Index {
        return if (walk.container) |ns| ns.owner else null;
    }
};

// A scalar initializer belongs to its declaring file, even when a generic
// caller asks for it. Replay follows the same names with the same budget.
const LayoutQuery = struct {
    sema: *Sema,
    file: *const Files.File,
    scalar: ?struct { walk: *ScalarWalk, baseline: Ast.Node.Index } = null,

    const Shape = struct { layout: Layout, bits: ?u64 };

    fn specialization(s: *Sema, file: *const Files.File, f: *const Program.Factory, walk: *ScalarWalk) LayoutQuery {
        walk.* = .specialization(file, f);
        const baseline = file.program.zir.getStructDecl(f.owner).fields_baseline_src_node;
        return .{ .sema = s, .file = file, .scalar = .{ .walk = walk, .baseline = baseline } };
    }

    fn integerShape(q: LayoutQuery, bits: u16) Shape {
        const target = backend.target(q.sema.files.abi, q.sema.files.cpu);
        const int = Int.init(.unsigned, bits) catch unreachable;
        return .{ .layout = .{ .size = int.abiSize(&target), .alignment = int.abiAlignment(&target) }, .bits = bits };
    }

    fn length(q: LayoutQuery, operand: Inst.Ref, depth: u32) !u64 {
        const ref = try q.file.program.typeOperand(operand);
        const n = if (q.scalar) |ctx| blk: {
            const value = try q.sema.scalarExpr(q.file, ref, ctx.walk, depth, ctx.baseline);
            if (value != .integer) return error.TypeMismatch;
            break :blk value.integer.number;
        } else q.sema.knownInt(try q.sema.expression(ref, depth, usize_type)) orelse return error.RuntimeArgument;
        return std.math.cast(u64, n) orelse error.Overflow;
    }

    fn element(q: LayoutQuery, operand: Inst.Ref) !Program.Element {
        const p = &q.file.program;
        const ref = try p.typeOperand(operand);
        if (try pointer.decode(&p.zir, ref)) |ptr| return Program.Element.sliceType(ptr);
        if (ref.toIndex()) |i| {
            if (p.tag(i) == .array_type or p.tag(i) == .param_comptime or Program.generic.captureSlot(p.zir, i) != null or
                (q.scalar == null and q.file == q.sema.file and q.sema.locals.contains(ref)))
            {
                const ty = try q.resolveType(ref, 0);
                if (ty == .pointer) return .{ .slice = try Program.Element.Slice.fromInfo(ty.pointer) };
                if (ty == .array and ty.array.sentinel == null) {
                    const row = ty.array.ty;
                    _ = try row.elem.layout().array(row.len);
                    return .{ .row = row };
                }
                return .{ .scalar = try ty.scalar() };
            }
            if (p.tag(i) == .decl_val and q.scalar == null) if (q.sema.caller.context(q.sema.symbols)) |c| {
                if (try c.factory.memberType(p, try p.declName(ref))) |ty| return p.element(ty);
            };
        }
        return p.element(ref);
    }

    fn sentinel(q: LayoutQuery, ty: Inst.ArrayTypeSentinel, depth: u32) !?u64 {
        if (ty.sentinel == .none) return null;
        const p = &q.file.program;
        const elem = try q.element(ty.elem_type);
        if (elem != .scalar) return error.UnsupportedExpression;
        // For [_:s]T AstGen can put the coercion to T outside the
        // comptime block. Both paths below apply that coercion.
        var operand = ty.sentinel;
        if (operand.toIndex()) |i| if (p.tag(i) == .as_node) {
            const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
            if (cast.dest_type == ty.elem_type) operand = cast.operand;
        };
        const ref = try p.typeOperand(operand);
        const s = q.sema;
        if (q.scalar) |ctx| {
            const value = try s.scalarExpr(q.file, ref, ctx.walk, depth, ctx.baseline);
            const coerced = try s.coerceScalar(value, elem.scalar);
            return switch (coerced) {
                .boolean => |b| @intFromBool(b),
                .integer => |n| @intCast(n.number & elem.scalar.storage().mask()),
                .float => |value_bits| value_bits.bits,
                .info_type, .type_value, .float_literal, .null_value => unreachable,
            };
        }
        const value = try s.scalarValue(elem.scalar, ref, depth);
        return switch (s.values.items[value].kind) {
            .constant => |bits| bits,
            else => error.RuntimeArgument,
        };
    }

    fn singlePointerType(q: LayoutQuery, ref: Inst.Ref, depth: u32) !?Program.TypeValue {
        const i = ref.toIndex() orelse return null;
        const p = &q.file.program;
        if (p.tag(i) == .optional_type) {
            const operand = p.data(i).un_node.operand;
            var ty = if (q.scalar != null) try q.resolveType(operand, depth + 1) else blk: {
                const local = try q.sema.infer(operand, depth + 1, null);
                if (local != .type_value) return error.TypeMismatch;
                break :blk local.type_value;
            };
            if (ty != .single_pointer or ty.single_pointer.optional) return error.UnsupportedExpression;
            ty.single_pointer.optional = true;
            return ty;
        }
        if (p.tag(i) != .ptr_type) return null;
        const ptr = p.data(i).ptr_type;
        if (ptr.size != .one) return null;
        var alignment: ?std.mem.Alignment = null;
        const operand = if (ptr.flags.has_align) blk: {
            const aligned = try pointer.aligned(&p.zir, ptr);
            alignment = try pointer.byteAlignment(try q.length(aligned.alignment, depth + 1));
            break :blk aligned.child;
        } else (try pointer.decode(&p.zir, ref)).?.elem;
        const child = try q.resolveType(operand, depth + 1);
        if (child == .array) return .{ .array_pointer = .{
            .ty = child.array.ty,
            .mode = if (ptr.flags.is_mutable) .writable else .read_only,
            .sentinel = child.array.sentinel,
            .alignment = alignment,
        } };
        return .{ .single_pointer = .{ .child = try child.scalar(), .writable = ptr.flags.is_mutable, .optional = false, .alignment = alignment } };
    }

    fn sequenceType(q: LayoutQuery, i: Inst.Index, depth: u32) !Program.TypeValue {
        const p = &q.file.program;
        if (p.tag(i) == .vector_type) return q.vectorType(i, depth);
        const ty = try p.arrayType(i.toRef());
        const len = std.math.cast(u32, try q.length(ty.len, depth + 1)) orelse return error.Overflow;
        const child = try q.resolveType(ty.elem_type, depth + 1);
        return .{ .array = .{ .ty = .{ .len = len, .elem = try child.scalar() }, .sentinel = try q.sentinel(ty, depth + 1) } };
    }

    const ArraySpec = struct { elem: Program.Element, len: u64, sentinel: ?u64 };

    fn arraySpec(q: LayoutQuery, operand: Inst.Ref) !ArraySpec {
        const p = &q.file.program;
        if (q.scalar == null and q.file == q.sema.file) if (try q.sema.localArrayType(operand)) |a| {
            return .{ .elem = .{ .scalar = a.ty.elem }, .len = a.ty.len, .sentinel = a.sentinel };
        };
        const ty = try p.arrayType(operand);
        const len = try q.length(ty.len, 0);
        if (ty.elem_type == .type_type) {
            if (q.scalar != null or q.sema.evaluation.depth == 0 or ty.sentinel != .none) return error.UnsupportedSignature;
            return .{ .elem = .type_value, .len = len, .sentinel = null };
        }
        return .{ .elem = try q.element(ty.elem_type), .len = len, .sentinel = try q.sentinel(ty, 0) };
    }

    fn arrayValue(q: LayoutQuery, ref: Inst.Ref, operands: []const Inst.Ref) !Program.Array {
        const p = &q.file.program;
        const operand = try p.typeOperand(ref);
        // AstGen also uses array initializers for vectors. Validate the type
        // and arity, but never send vector lanes through array storage.
        if (operand.toIndex()) |i| if (p.tag(i) == .vector_type) {
            const ty = try q.resolveType(operand, 0);
            if (ty.vector.len != operands.len) return error.ArrayLengthMismatch;
            return error.UnsupportedVectorValue;
        };
        const spec = try q.arraySpec(operand);
        if (spec.len != operands.len) return error.ArrayLengthMismatch;
        return .{ .elem = spec.elem, .operands = operands, .sentinel = spec.sentinel };
    }

    fn array(q: LayoutQuery, initializer: aggregate.ArrayInit, declared: ?Inst.Ref) !Program.Array {
        const src = try q.arrayValue(initializer.ty, initializer.operands);
        const ty = declared orelse return src;
        if (ty == initializer.ty) return src;
        const dst = try q.arrayValue(ty, initializer.operands);
        if (!std.meta.eql(dst.elem, src.elem) or (dst.sentinel != null and dst.sentinel != src.sentinel)) return error.TypeMismatch;
        return dst;
    }

    // A null entry is still resolving. Keep these layouts local to the
    // query: they cannot describe how to construct a runtime Record.
    const Shapes = std.AutoHashMapUnmanaged(Inst.Index, ?Shape);

    fn unionShape(q: LayoutQuery, decl: frontend.Zir.UnwrappedUnionDecl, depth: u32, shapes: *Shapes) !Shape {
        const p = &q.file.program;
        if (decl.kind == .tagged_explicit or decl.kind == .tagged_enum_explicit or decl.field_value_body_lens != null) return error.UnsupportedUnionTag;
        if (decl.field_align_body_lens != null) return error.UnsupportedUnionAlignment;
        if (decl.field_names.len == 0) return error.EmptyUnion;
        var width: ?u64 = if (decl.arg_type_body) |body| blk: {
            const ty = p.typeValue(try p.scalarBody(body));
            break :blk if (ty == .layout_int) ty.layout_int.bits() else (try ty.integer()).bits();
        } else null;
        var size: u64 = 0;
        var alignment: u32 = 1;
        var fields = decl.iterateFields();
        while (fields.next()) |field| {
            const ty = if (field.type_body) |body| try p.scalarBody(body) else if (decl.kind == .tagged_enum) Inst.Ref.void_type else return error.UnsupportedUnionType;
            const child = if (try pointer.decode(&p.zir, ty)) |ptr| blk: {
                if (ptr.passing.isSlice()) return error.UnsupportedUnionType;
                break :blk q.integerShape(usize_type.bits());
            } else try q.shape(ty, depth + 1, shapes);
            if (decl.kind.layout() == .@"packed") {
                const bits = child.bits orelse return error.NoBitSize;
                if (width != null and width.? != bits) return error.TypeMismatch;
                width = bits;
            }
            size = @max(size, child.layout.size);
            alignment = @max(alignment, child.layout.alignment);
        }
        if (width) |bits| return q.integerShape(std.math.cast(u16, bits) orelse return error.Overflow);
        // Debug keeps the active field for safety, unless it is unique.
        // Add its tag before rounding the largest payload to alignment.
        if (decl.kind.layout() == .auto and decl.field_names.len > 1) {
            const tag = q.integerShape(std.math.log2_int(usize, decl.field_names.len - 1) + 1);
            size += tag.layout.size;
            alignment = @max(alignment, tag.layout.alignment);
        }
        const stride = std.math.cast(u32, std.mem.alignForward(u64, size, alignment)) orelse return error.Overflow;
        return .{ .layout = .{ .size = stride, .alignment = alignment }, .bits = null };
    }

    fn containerShape(q: LayoutQuery, i: Inst.Index, depth: u32, shapes: *Shapes) anyerror!?Shape {
        const p = &q.file.program;
        const arena = q.sema.arena;
        const inst = if (p.tag(i) == .decl_val) named: {
            const index = p.decls.getIndex(try p.declName(i.toRef())) orelse return null;
            const decl = p.decls.values()[index];
            if (decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null) return null;
            const body = decl.value_body orelse return null;
            if (body.len != 2 or p.tag(body[0]) != .extended) return null;
            const op = p.data(body[0]).extended.opcode;
            if (op != .struct_decl and op != .union_decl) return null;
            if (try p.result(body) != body[0].toRef()) return null;
            try p.checkDecl(decl);
            if (q.scalar == null) try q.sema.reads.append(arena, .declSource(p, index));
            break :named body[0];
        } else i;
        if (shapes.get(inst)) |cached| return cached orelse error.ExpressionTooDeep;
        if (p.data(inst).extended.opcode == .union_decl) {
            try shapes.put(arena, inst, null);
            const info = try q.unionShape(p.zir.getUnionDecl(inst), depth, shapes);
            shapes.getPtr(inst).?.* = info;
            return info;
        }
        if (p.data(inst).extended.opcode != .struct_decl) return null;
        const decl = p.zir.getStructDecl(inst);
        if (decl.layout == .auto) return null;
        try shapes.put(arena, inst, null);
        if (decl.layout == .@"extern" and (decl.captures.len != 0 or decl.field_align_body_lens != null or decl.field_comptime_bits != null)) return error.UnsupportedDeclaration;
        var fields = decl.iterateFields();
        const info: Shape = switch (decl.layout) {
            .@"packed" => blk: {
                var local: ScalarWalk = .{};
                const walk = if (q.scalar) |ctx| ctx.walk else &local;
                const value = try q.sema.packedRecord(.{ .file = q.file, .ref = inst.toRef() }, null, walk, depth);
                // Even a same-file enum can change independently of the record.
                if (local.named_type) try q.sema.visit(local.reached.items);
                break :blk q.integerShape(value.bits);
            },
            .@"extern" => blk: {
                const layouts = try arena.alloc(Layout, decl.field_names.len);
                while (fields.next()) |field| {
                    const ty = try p.scalarBody(field.type_body);
                    layouts[field.idx] = (try q.shape(ty, depth + 1, shapes)).layout;
                }
                const offsets = try arena.alloc(u32, layouts.len);
                break :blk .{ .layout = try Layout.structure(.@"extern", layouts, offsets), .bits = null };
            },
            .auto => unreachable,
        };
        shapes.getPtr(inst).?.* = info;
        return info;
    }

    fn resolveType(q: LayoutQuery, operand: Inst.Ref, depth: u32) anyerror!Program.TypeValue {
        const p = &q.file.program;
        const ref = try p.typeOperand(operand);
        const i = ref.toIndex() orelse return p.typeValue(ref);
        if (q.scalar) |ctx| {
            const value = try q.sema.scalarExpr(q.file, ref, ctx.walk, depth, ctx.baseline);
            return if (value == .type_value) value.type_value else error.TypeMismatch;
        }
        // Keep the explicit comptime result location for type-producing calls.
        return q.sema.boundType(if (p.tag(i) == .call or p.tag(i) == .field_call) operand else ref);
    }

    fn vectorType(q: LayoutQuery, i: Inst.Index, depth: u32) !Program.TypeValue {
        const p = &q.file.program;
        const bin = p.storeOperands(i);
        const len = std.math.cast(u32, try q.length(bin.lhs, depth + 1)) orelse return error.Overflow;
        const child = try q.resolveType(bin.rhs, depth + 1);
        return .{ .vector = .{ .len = len, .lane = try child.vectorLane() } };
    }

    fn recordLayout(q: LayoutQuery, record: *const Program.Record) !Shape {
        const s = q.sema;
        var layout: ?u32 = if (q.scalar == null) try s.observeRecord(record) else null;
        for (record.fields) |field| {
            if (field.ty != .callback or field.default_body == null) continue;
            // A scalar can switch to an equal size without naming this type.
            // Its value alone cannot replay the callback demand.
            if (layout == null) {
                if (s.replaying) return error.UnsupportedExpression;
                try s.visit(&.{});
                layout = try s.observeRecord(record);
            }
            _ = try s.functionQuery(try s.callbackDefault(layout.?, field));
        }
        return .{ .layout = record.layout, .bits = null };
    }

    // The layout read for this initializer already includes the factory
    // arguments. Resolving the declaration again would lose them.
    fn selfRecord(q: LayoutQuery, ref: Inst.Ref) ?*const Program.Record {
        const ctx = q.scalar orelse return null;
        const record = ctx.walk.default_record orelse return null;
        const i = ref.toIndex() orelse return null;
        const p = &q.file.program;
        if (p.tag(i) != .extended or p.data(i).extended.opcode != .this) return null;
        // A referenced constant can belong to another container or file.
        if ((ctx.walk.owner() orelse .main_struct_inst) != record.inst or !std.mem.eql(u8, p.file_path, record.file)) return null;
        return record;
    }

    fn shape(q: LayoutQuery, operand: Inst.Ref, depth: u32, shapes: *Shapes) !Shape {
        if (depth >= 64) return error.ExpressionTooDeep;
        const p = &q.file.program;
        const ref = try p.typeOperand(operand);
        if (q.selfRecord(ref)) |record| return .{ .layout = record.layout, .bits = null };
        if (q.scalar == null) if (ref.toIndex()) |i| {
            if (q.sema.caller.decl.kind == .@"comptime") if (q.sema.caller.context(q.sema.symbols)) |c| {
                if (try c.factory.isSelf(p, ref)) return q.recordLayout(try q.sema.factoryLayout(&q.sema.caller.enclosing.?));
                if (p.tag(i) == .decl_val) {
                    const name = try p.declName(ref);
                    // Packed layouts need the shape path. A child with checks
                    // must instead pass through siblingType below.
                    if (try c.factory.memberStruct(p, name)) |inst| {
                        if (try q.containerShape(inst, depth, shapes)) |info| return info;
                    }
                }
            };
            if (try q.sema.siblingType(i)) |ty| if (ty == .record_type) return q.recordLayout(ty.record_type.record);
            if (p.tag(i) == .call or p.tag(i) == .field_call) try q.sema.bindLocal(ref);
            if (try q.sema.findLocal(ref)) |local| {
                if (local == .record_type) {
                    const record = local.record_type.record;
                    // Local offsets and factories belong to the caller. Neither
                    // can be replayed relative to this generic's declaration.
                    if (!record.fileOwned()) try q.sema.visit(&.{});
                    return q.recordLayout(record);
                }
                if (local == .factory) return q.recordLayout(try q.sema.factoryLayout(local.factory));
            }
        };
        if (ref.toIndex()) |i| switch (p.tag(i)) {
            .array_type, .array_type_sentinel => {
                const ty = try p.arrayType(ref);
                const logical = try q.length(ty.len, depth + 1);
                const len = try Program.Array.storageCount(logical, try q.sentinel(ty, depth + 1));
                const child = try q.shape(ty.elem_type, depth + 1, shapes);
                return .{ .layout = try child.layout.array(len), .bits = if (child.bits) |bits| bits * len else null };
            },
            .field_ptr_load => if (q.scalar == null) {
                if (try q.sema.tryImportRecord(ref)) |record| return q.recordLayout(record);
            },
            .decl_val, .extended => if (try p.recordType(i)) |record| {
                return q.recordLayout(record);
            } else if (try q.containerShape(i, depth, shapes)) |info| return info,
            else => {},
        };
        if (q.scalar == null) if (try q.sema.enumTarget(operand)) |e| return q.integerShape(e.tag.bits());
        if (q.scalar == null) if (ref.toIndex()) |i| {
            if (error_flow.isCall(p.tag(i))) try q.sema.bindLocal(ref);
            if (q.sema.locals.get(ref)) |local| if (local == .factory) {
                const file = local.factory.factory_file.?;
                const f = local.factory.factory.?;
                if (file.program.zir.getStructDecl(f.owner).layout == .auto)
                    return q.recordLayout(try f.layout(q.sema.symbols, &file.program));
                // A returned type's field expressions belong to its specialization,
                // not to the file or ZIR indices of the caller.
                var walk: ScalarWalk = undefined;
                const nested: LayoutQuery = .specialization(q.sema, file, f, &walk);
                var nested_shapes: Shapes = .empty;
                const result = try nested.containerShape(f.owner, depth + 1, &nested_shapes) orelse return error.UnsupportedDeclaration;
                try q.sema.visit(walk.reached.items);
                return result;
            };
        };
        const ty = try q.resolveType(operand, depth + 1);
        if (ty == .layout_int) return q.integerShape(ty.layout_int.bits());
        if (ty == .pointer and ty.pointer.size == .slice) {
            const elem: Program.Element = .{ .slice = try .fromInfo(ty.pointer) };
            return .{ .layout = elem.layout(), .bits = elem.layout().size * 8 };
        }
        if (ty == .vector) {
            const v = ty.vector;
            const bits = try v.lane.bits();
            return .{
                .layout = try Layout.vector(v.len, if (v.lane.child().is(.bool_type)) .boolean else .{ .numeric = bits }),
                .bits = @as(u64, v.len) * bits,
            };
        }
        if (ty.is(.void_type) or (ty == .small and ty.small == Program.zero_bit)) return .{ .layout = .{ .size = 0, .alignment = 1 }, .bits = 0 };
        const t = if (ty == .array) ty.array.ty.elem else try ty.scalar();
        const bits: u64 = switch (t) {
            .boolean => 1,
            .integer => |int| int.bits(),
            .float => |width| @backingInt(width),
            .optional => unreachable,
        };
        if (ty != .array) return .{ .layout = t.layout(), .bits = bits };
        const len = try Program.Array.storageCount(ty.array.ty.len, ty.array.sentinel);
        return .{ .layout = try t.layout().array(len), .bits = bits * len };
    }

    fn valueOf(q: LayoutQuery, i: Inst.Index, depth: u32) !u64 {
        const p = &q.file.program;
        if (p.tag(i) == .offset_of) {
            const bin = p.storeOperands(i);
            const self = q.selfRecord(try p.typeOperand(bin.lhs));
            const elem: Program.Element = if (self) |r| .{ .record = r } else if (q.scalar == null) try q.sema.recordElement(bin.lhs) else try p.element(bin.lhs);
            const field = bin.rhs.toIndex() orelse return error.ExpectedName;
            if (elem != .record or p.tag(field) != .str) return error.UnsupportedExpression;
            const index = try elem.record.fieldIndex(p.data(field).str.get(p.zir));
            if (self == null) _ = try q.recordLayout(elem.record);
            return elem.record.fields[index].offset;
        }
        var shapes: Shapes = .empty;
        const operand = p.data(i).un_node.operand;
        const info = try q.shape(if (q.scalar == null) try q.sema.localTypeOperand(operand) else operand, depth, &shapes);
        return switch (p.tag(i)) {
            .size_of => info.layout.size,
            .align_of => info.layout.alignment,
            .bit_size_of => info.bits orelse return error.NoBitSize,
            else => unreachable,
        };
    }
};

fn bindConstant(s: *Sema, file: *const Files.File, path: names.Path, walk: *ScalarWalk, expr: ?Ast.Node.Index) !Files.ScalarDecl {
    const p = &file.program;
    if (try p.lexicalBinding(walk.container, path)) |binding| {
        const bound: Files.ScalarDecl = switch (binding) {
            .sibling => |index| .{ .file = file, .decl = p.zir.getDeclaration(index), .index = null, .owner = walk.owner() },
            .file => |index| .{ .file = file, .decl = p.decls.values()[index], .index = index },
            .missing => return s.pathFailure(error.MissingMember, file, expr, .empty),
        };
        try p.checkDecl(bound.decl);
        return bound;
    }
    var origin: Files.Origin = .empty;
    return s.files.bind(.projection, s.arena, file, path, &walk.reached, &origin) catch |err| switch (err) {
        error.PrivateFunction, error.MissingMember, error.UnknownNamespace, error.ExpectedNamespace, error.ExpectedFunction, error.NameTooDeep => |failure| return s.pathFailure(failure, file, expr, origin),
        else => return err,
    };
}

fn selectedScalar(s: *Sema, file: *const Files.File, i: Inst.Index, walk: *ScalarWalk, depth: u32, baseline: Ast.Node.Index) !Inst.Ref {
    const p = &file.program;
    const cond = try p.conditional(i);
    const condition = try p.scalarResult(p.blockBody(i), cond.condition);
    const value = try s.scalarExpr(file, condition, walk, depth + 1, baseline);
    const body = if ((try s.coerceScalar(value, .boolean)).boolean) cond.yes else cond.no;
    if (try p.breakTarget(body[body.len - 1]) != i) return error.UnsupportedExpression;
    return p.scalarBody(body);
}

/// Follow the selected initializer without requiring a runtime layout for
/// unrelated fields. Defaults live in the type's file, overrides in the caller's.
fn projectedScalar(s: *Sema, bound: Files.ScalarDecl, name: []const u8, walk: *ScalarWalk, initial_depth: u32) !ScalarValue {
    var current = bound;
    const def = try s.packedDefinition(bound.file, try bound.file.program.scalarBody(bound.decl.type_body.?), walk);
    const source = &def.file.program;
    const index = def.extended() orelse return error.ExpectedNamespace;
    if (source.data(index).extended.opcode != .struct_decl) return error.ExpectedNamespace;
    const record = source.zir.getStructDecl(index);
    var depth = initial_depth;
    while (depth < 64) : (depth += 1) {
        walk.container = if (current.owner) |owner| .{ .owner = owner, .scope = .file } else null;
        const p = &current.file.program;
        const decl = current.decl;
        if (decl.kind != .@"const" or decl.linkage != .normal) return error.UnsupportedExpression;
        if (depth != initial_depth) if (decl.type_body) |ty| {
            const actual = try s.packedDefinition(current.file, try p.scalarBody(ty), walk);
            if (actual.file != def.file or actual.ref != def.ref) return error.TypeMismatch;
        };
        var ref = try p.scalarBody(decl.value_body orelse return error.UnsupportedExpression);
        while (ref.toIndex()) |i| {
            if (p.tag(i) != .block) break;
            depth += 1;
            ref = try s.selectedScalar(current.file, i, walk, depth, decl.src_node);
        }
        const i = ref.toIndex() orelse return error.UnsupportedExpression;
        if (p.tag(i) == .decl_val or p.tag(i) == .field_ptr_load) {
            var fields: [names.max_fields][]const u8 = undefined;
            current = try s.bindConstant(current.file, try names.read(&p.zir, ref, null, &fields), walk, null);
            if (current.field != null or current.receiver != null) return error.UnsupportedExpression;
            continue;
        }
        const literal = try s.readStruct(p, i);
        const ty_inst = literal.ty.toIndex() orelse return error.TypeMismatch;
        if (p.tag(ty_inst) != .declaration) {
            const actual = try s.packedDefinition(current.file, literal.ty, walk);
            if (actual.file != def.file or actual.ref != def.ref) return error.TypeMismatch;
        }
        var supplied: std.StringHashMapUnmanaged(Inst.Ref) = .empty;
        for (literal.fields) |input| {
            if (try supplied.fetchPut(s.arena, input.name, input.operand) != null) return error.DuplicateName;
        }
        var result: ?ScalarValue = null;
        var fields = record.iterateFields();
        while (fields.next()) |field| {
            const key = source.zir.nullTerminatedString(field.name);
            const input = supplied.fetchRemove(key);
            if (input == null and field.default_body == null) return error.MissingMember;
            if (!std.mem.eql(u8, key, name)) continue;
            const ty = try source.scalarCastType(try source.scalarBody(field.type_body));
            // An override replaces the value, not Zig's check of the default.
            if (field.default_body) |body| {
                const previous = walk.container;
                walk.container = .{ .owner = index, .scope = .file };
                defer walk.container = previous;
                const value = try s.scalarExpr(def.file, try source.scalarBody(body), walk, depth + 1, record.fields_baseline_src_node);
                result = try s.coerceScalar(value, ty);
            }
            if (input) |entry| {
                const value = try s.scalarExpr(current.file, entry.value, walk, depth + 1, decl.src_node);
                result = try s.coerceScalar(value, ty);
            }
        }
        if (supplied.count() != 0) return error.MissingMember;
        return result orelse error.MissingMember;
    }
    return error.ExpressionTooDeep;
}

fn resolveScalar(s: *Sema, bound: Files.ScalarDecl, walk: *ScalarWalk, depth: u32) anyerror!ScalarValue {
    const p = &bound.file.program;
    var site: expression_site.Scalar = .declaration;
    errdefer if (s.error_file == null) {
        const node = expression_site.Scalar.initializer.node(p.tree, bound.decl.src_node) orelse bound.decl.src_node;
        s.error_file = bound.file;
        s.failed_decl = .{ .file = bound.file, .node = bound.decl.src_node };
        s.conversionFailure(bound.file, node);
        s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(node))).?;
    };
    if (bound.receiver != null) return error.TypeMismatch;
    // A sibling initializer sees its own container. A file constant
    // reached from a method must not inherit the method's namespace.
    const previous = walk.container;
    defer walk.container = previous;
    const captures = walk.captures;
    defer walk.captures = captures;
    if (bound.owner != walk.owner() or bound.index != null or (captures != null and captures.?.file != bound.file)) {
        walk.captures = null;
        walk.container = if (bound.owner) |owner| .{ .owner = owner, .scope = .file } else null;
    }
    if (bound.field) |name| return s.projectedScalar(bound, name, walk, depth);
    if (bound.isTypeInfo()) return .info_type;
    const init_value = p.scalarInit(bound.decl, &site) catch |err| {
        try s.checkConstantError(bound.file, bound.decl);
        if (err == error.UnsupportedExpression and s.failed_expr == null and s.failed_decl == null) {
            if (site.node(p.tree, bound.decl.src_node)) |node| s.failed_expr = .{ .file = bound.file, .node = node };
        }
        return err;
    };
    const value: ScalarValue = blk: {
        if (init_value.operand.toIndex()) |root| {
            var buf: [2]Ast.Node.Index = undefined;
            if ((error_flow.isCall(p.tag(root)) and (p.tag(root) != .field_call or s.files.platformComparison(p, root, null) == null)) or
                (p.tag(root) == .block and p.tree.blockStatements(&buf, p.data(root).pl_node.src_node.toAbsolute(bound.decl.src_node)) != null) or
                (p.tag(root) == .switch_block and p.zir.getSwitchBlock(root).prong_infos.len == 0))
            {
                // The old scalar order has no slot for a new evaluation, even
                // when the initializer ultimately produces the same value.
                if (s.replaying) return error.UnsupportedExpression;
                const owner: Files.Decl = if (bound.index) |index| bound.file.declaration(index) else member: {
                    const f = walk.factory(bound.file) orelse return error.UnsupportedExpression;
                    const scope = try s.factoryScope(bound.file, f.*);
                    break :member .{ .file = bound.file, .decl = bound.decl, .symbol = scope.prefix, .enclosing = scope, .instance = &.{} };
                };
                const node = expression_site.Scalar.initializer.node(p.tree, bound.decl.src_node) orelse bound.decl.src_node;
                const evaluated = s.evaluate(owner, root, node) catch |err| switch (err) {
                    error.UnsupportedBody => return error.UnsupportedExpression,
                    else => return err,
                };
                break :blk switch (evaluated.result) {
                    .float_literal => |x| .literal(x),
                    .literal => |n| if (n == .small) .{ .integer = .{ .number = n.small, .ty = null } } else return error.UnsupportedExpression,
                    .word => |word| if (word != .scalar) return error.UnsupportedExpression else switch (word.scalar) {
                        .integer => |ty| .{ .integer = .{ .number = decode(ty, evaluated.bits), .ty = ty } },
                        .boolean => .{ .boolean = evaluated.bits != 0 },
                        .float => |width| .{ .float = .{ .width = width, .bits = evaluated.bits } },
                        .optional => return error.UnsupportedExpression,
                    },
                    .type_value => |ty| .{ .type_value = ty },
                    .null_value, .optional_literal, .optional_int, .field_names, .array, .vector, .record, .enumeration => return error.UnsupportedExpression,
                };
            }
        }
        break :blk try s.scalarExpr(bound.file, init_value.operand, walk, depth, bound.decl.src_node);
    };
    if (init_value.comptime_integer) {
        if (value != .integer) return error.TypeMismatch;
        return .{ .integer = .{ .number = value.integer.number, .ty = null } };
    }
    return s.coerceScalar(value, init_value.ty);
}

fn coerceScalar(s: *Sema, value: ScalarValue, expected: ?Program.Scalar) !ScalarValue {
    const ty = expected orelse return value;
    if (ty == .float) return .{ .float = .{ .width = ty.float, .bits = try value.floatBits(ty.float, false) } };
    if (value.isFloat() or value == .type_value or value == .info_type) return error.TypeMismatch;
    if (value == .boolean) {
        if (ty != .boolean) {
            s.reason = .{ .found_bool = diagnosticInt(ty.integer) };
            return error.TypeMismatch;
        }
        return value;
    }
    if (ty == .boolean) {
        s.reason = .{ .expected_bool = if (value.integer.ty) |t| diagnosticInt(t) else null };
        return error.TypeMismatch;
    }
    _ = try s.constant(value.integer.number, ty.integer);
    return .{ .integer = .{ .number = value.integer.number, .ty = ty.integer } };
}

const FloatBuiltin = struct {
    op: ir.FloatUnary,
    operand: Inst.Ref,
    dest: ?Inst.Ref = null,

    fn read(p: *const Program, i: Inst.Index) ?FloatBuiltin {
        switch (p.tag(i)) {
            inline .sqrt, .floor, .ceil, .trunc, .round => |tag| return .{ .op = @field(ir.FloatUnary, @tagName(tag)), .operand = p.data(i).un_node.operand },
            .extended => {
                const ext = p.data(i).extended;
                if (ext.opcode != .round_op) return null;
                const bin = p.zir.extraData(Inst.BinNode, ext.operand).data;
                const mode: Inst.RoundOp = @fromBackingInt(@intCast(ext.small));
                const op: ir.FloatUnary = switch (mode) {
                    inline else => |tag| @field(ir.FloatUnary, @tagName(tag)),
                };
                return .{ .op = op, .operand = bin.rhs, .dest = bin.lhs };
            },
            else => return null,
        }
    }
};

// Keep type identity across files without requiring a runtime representation.
fn literalType(p: *const Program, ref: Inst.Ref) ?Program.TypeValue {
    const ty = p.typeValue(ref);
    if (ty != .ref or @backingInt(ref) <= @backingInt(Inst.Ref.enum_literal_type)) return ty;
    return null;
}

fn scalarExpr(s: *Sema, file: *const Files.File, ref: Inst.Ref, walk: *ScalarWalk, depth: u32, baseline: Ast.Node.Index) anyerror!ScalarValue {
    errdefer s.expressionFailure(file, baseline, ref);
    if (depth >= 64 or walk.remaining == 0) return error.ExpressionTooDeep;
    walk.remaining -= 1;
    const p = &file.program;
    if (ref == .bool_true or ref == .bool_false) return .{ .boolean = ref == .bool_true };
    if (literalType(p, ref)) |ty| return .{ .type_value = ty };
    const types: LayoutQuery = .{ .sema = s, .file = file, .scalar = .{ .walk = walk, .baseline = baseline } };
    if (try types.singlePointerType(ref, depth)) |ty| return .{ .type_value = ty };
    if (try sliceAlias(p, ref)) |info| return .{ .type_value = .{ .pointer = info } };
    // Scalar replay resolves the binding again in its declaring file.
    if (ref.toIndex()) |i| if (s.files.platformComparison(p, i, null)) |comparison| {
        return .{ .boolean = (try comparison.resolve(.builtin)).? };
    };
    if (ref.toIndex()) |i| if (Extrema.read(p, i)) |op| {
        var fold: ConstantExtrema = .{};
        for (op.refs) |arg| try fold.include(try s.scalarExpr(file, arg, walk, depth + 1, baseline), op.minimum);
        return fold.result();
    };
    if (ref.toIndex()) |i| if (FloatBuiltin.read(p, i)) |b| {
        var value = try s.scalarExpr(file, b.operand, walk, depth + 1, baseline);
        if (!value.isFloat()) return error.TypeMismatch;
        if (b.dest) |dest| value = try s.coerceScalar(value, try p.scalarCastType(dest));
        if (value == .float_literal) return .literal(b.op.apply(@as(f128, @bitCast(value.float_literal))));
        const x = value.float;
        return .{ .float = .{ .width = x.width, .bits = b.op.bits(x.width, x.bits, true) } };
    };
    if (ref.toIndex()) |i| switch (p.tag(i)) {
        .extended => if (Program.generic.captureSlot(p.zir, i)) |slot| {
            const f = walk.factory(file) orelse return error.UnsupportedCapture;
            return switch (try f.capture(p, slot)) {
                .type_arg => |ty| .{ .type_value = ty },
                .value_arg => |v| if (v.ty == .integer) .{ .integer = .{ .number = decode(v.ty.integer, v.bits), .ty = v.ty.integer } } else error.TypeMismatch,
                .literal => |n| .{ .integer = .{ .number = n, .ty = null } },
                else => error.UnsupportedCapture,
            };
        },
        .reify_int => {
            const bin = p.storeOperands(i);
            const sign = try literalName(p, try Program.generic.castTarget(p.zir, bin.lhs));
            const signedness = std.meta.stringToEnum(std.lang.Signedness, sign) orelse return error.TypeMismatch;
            const n = try s.scalarExpr(file, try Program.generic.castTarget(p.zir, bin.rhs), walk, depth + 1, baseline);
            if (n != .integer) return error.TypeMismatch;
            const bits = std.math.cast(u16, n.integer.number) orelse return error.OutOfRange;
            return .{ .type_value = try reifyInt(signedness, bits) };
        },
        .float => return .literal(p.data(i).float),
        .float128 => return .literal(p.zir.extraData(Inst.Float128, p.data(i).pl_node.payload_index).data.get()),
        .bitcast, .float_cast, .float_from_int => |tag| {
            const cast = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data;
            const ty = try p.scalarCastType(cast.lhs);
            if (tag == .bitcast and ty == .integer) if (cast.rhs.toIndex()) |operand| {
                if (p.tag(operand) == .struct_init or p.tag(operand) == .struct_init_empty) {
                    const literal = try s.readStruct(p, operand);
                    const def = try s.packedDefinition(file, literal.ty, walk);
                    const bits = try s.packedRecord(def, .{ .file = file, .fields = literal.fields, .baseline = baseline }, walk, depth);
                    return .{ .integer = .{ .number = try bits.cast(ty.integer), .ty = ty.integer } };
                }
            };
            const value = try s.scalarExpr(file, cast.rhs, walk, depth + 1, baseline);
            if (tag == .bitcast) {
                if (ty == .float and value == .float and ty.float == value.float.width) return value;
                if (ty == .integer and value == .float and ty.integer.bits() == @backingInt(value.float.width)) {
                    const bits = value.float.bits;
                    const n: i128 = if (ty.integer.signedness() == .signed) value.float.width.signedValue(bits) else bits;
                    return .{ .integer = .{ .ty = ty.integer, .number = n } };
                }
                if (ty != .float or value != .integer or value.integer.ty == null or value.integer.ty.?.bits() != @backingInt(ty.float)) return error.InvalidBitCast;
                return .{ .float = .{ .width = ty.float, .bits = @intCast(value.integer.number & ty.float.mask()) } };
            }
            if (ty != .float or (if (tag == .float_cast) !value.isFloat() else value != .integer)) return error.TypeMismatch;
            return .{ .float = .{ .width = ty.float, .bits = try value.floatBits(ty.float, true) } };
        },
        .array_type, .array_type_sentinel, .vector_type => return .{ .type_value = try types.sequenceType(i, depth) },
        .as_node => {
            const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
            if (p.floatOperandType(cast.dest_type) != cast.dest_type) {
                const value = try s.scalarExpr(file, cast.operand, walk, depth + 1, baseline);
                return s.coerceScalar(value, try p.scalarCastType(cast.dest_type));
            }
            const dest = try s.scalarExpr(file, cast.dest_type, walk, depth + 1, baseline);
            if (dest != .type_value) return error.TypeMismatch;
            const value = try s.scalarExpr(file, cast.operand, walk, depth + 1, baseline);
            return s.coerceScalar(value, try dest.type_value.scalar());
        },
        .bool_not => {
            const value = try s.scalarExpr(file, p.data(i).un_node.operand, walk, depth + 1, baseline);
            return .{ .boolean = !(try s.coerceScalar(value, .boolean)).boolean };
        },
        .bit_not => {
            var value = try s.scalarExpr(file, p.data(i).un_node.operand, walk, depth + 1, baseline);
            if (value != .integer) return error.TypeMismatch;
            const ty = value.integer.ty orelse {
                s.reason = .untyped_bit_not;
                return error.UntypedBitNot;
            };
            if (ty.bits() > 128) return error.UnsupportedExpression;
            const mask: Literal = if (ty.signedness() == .signed) -1 else (@as(Literal, 1) << @intCast(ty.bits())) - 1;
            value.integer.number ^= mask;
            return value;
        },
        .shr => {
            const bin = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data;
            var lhs = try s.scalarExpr(file, bin.lhs, walk, depth + 1, baseline);
            const rhs = try s.scalarExpr(file, shiftOperand(p, bin.rhs), walk, depth + 1, baseline);
            if (lhs != .integer or rhs != .integer) return error.TypeMismatch;
            const n = rhs.integer.number;
            if (lhs.integer.ty) |ty| if (n >= @max(1, ty.bits())) return error.OutOfRange;
            lhs.integer.number = try shiftLiteralRight(lhs.integer.number, n);
            return lhs;
        },
        .bool_br_and, .bool_br_or => |tag| {
            const b = p.zir.extraData(Inst.BoolBr, p.data(i).pl_node.payload_index);
            const lhs = try s.coerceScalar(try s.scalarExpr(file, b.data.lhs, walk, depth + 1, baseline), .boolean);
            if (lhs.boolean != (tag == .bool_br_and)) return lhs;
            const rhs = try p.scalarBody(p.zir.bodySlice(b.end, b.data.body_len));
            return s.coerceScalar(try s.scalarExpr(file, rhs, walk, depth + 1, baseline), .boolean);
        },
        .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte => |tag| {
            const bin = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data;
            const lhs = try s.scalarExpr(file, bin.lhs, walk, depth + 1, baseline);
            const rhs = try s.scalarExpr(file, bin.rhs, walk, depth + 1, baseline);
            const op = Program.comparisonOp(tag).?;
            if (lhs.isFloat() or rhs.isFloat()) return lhs.binary(rhs, op);
            if (lhs == .boolean and rhs == .boolean and (op == .eq or op == .neq))
                return .{ .boolean = (lhs.boolean == rhs.boolean) == (op == .eq) };
            if (lhs == .type_value and rhs == .type_value and (op == .eq or op == .neq))
                return .{ .boolean = std.meta.eql(lhs.type_value, rhs.type_value) == (op == .eq) };
            if (lhs != .integer or rhs != .integer) return error.TypeMismatch;
            return .{ .boolean = std.math.compare(lhs.integer.number, op, rhs.integer.number) };
        },
        .has_decl => {
            const args = try p.hasDeclArgs(i);
            var fields: [names.max_fields][]const u8 = undefined;
            const target = try names.read(&p.zir, args.owner, null, &fields);
            var origin: Files.Origin = .empty;
            const ns = try s.files.bind(.alias, s.arena, file, target, &walk.reached, &origin) orelse return error.ExpectedNamespace;
            return .{ .boolean = try ns.hasDecl(s.files, args.name) };
        },
        .block => return s.scalarExpr(file, try s.selectedScalar(file, i, walk, depth, baseline), walk, depth + 1, baseline),
        .switch_block => {
            const body = try p.targetArm(s.files.abi, i);
            return s.scalarExpr(file, try p.scalarBody(body), walk, depth + 1, baseline);
        },
        .size_of, .align_of, .bit_size_of, .offset_of => {
            const query: LayoutQuery = .{ .sema = s, .file = file, .scalar = .{ .walk = walk, .baseline = baseline } };
            return .{ .integer = .{ .number = try query.valueOf(i, depth), .ty = null } };
        },
        .decl_val, .field_ptr_load => {
            var fields: [names.max_fields][]const u8 = undefined;
            const next = try names.readLexical(&p.zir, ref, null, &fields);
            const node = if (p.tag(i) == .field_ptr_load) p.data(i).pl_node.src_node.toAbsolute(baseline) else null;
            if (depth + 1 >= 64) return error.ExpressionTooDeep;
            return s.resolveScalar(try s.bindConstant(file, next, walk, node), walk, depth + 1);
        },
        .abs, .negate, .add, .sub, .mul, .addwrap, .subwrap, .mulwrap, .add_sat, .sub_sat, .mul_sat, .bit_and, .bit_or, .xor, .div, .div_exact, .div_ceil, .div_floor, .div_trunc, .mod_rem, .mod, .rem => |tag| {
            // The ordinary folder needs typed IR operands. Only the resulting
            // number and type escape into the observation, never scratch IR.
            const mark = s.values.items.len;
            defer s.values.shrinkRetainingCapacity(mark);
            const result = if (tag == .negate or tag == .abs) unary: {
                const value = try s.scalarExpr(file, p.data(i).un_node.operand, walk, depth + 1, baseline);
                if (value == .float_literal) {
                    const x: f128 = @bitCast(value.float_literal);
                    return .literal(if (tag == .abs) @abs(x) else -x);
                }
                if (value == .float) {
                    var x = value.float;
                    const magnitude = x.width.mask() >> 1;
                    x.bits = if (tag == .abs) x.bits & magnitude else x.bits ^ (magnitude + 1);
                    return .{ .float = x };
                }
                if (tag == .abs) break :unary try s.integerAbs(try s.scalarOperand(value));
                break :unary try s.negate(try s.scalarOperand(value), false);
            } else binop: {
                const bin = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data;
                const lhs = try s.scalarExpr(file, bin.lhs, walk, depth + 1, baseline);
                const rhs = try s.scalarExpr(file, bin.rhs, walk, depth + 1, baseline);
                if (lhs.isFloat() or rhs.isFloat()) return switch (tag) {
                    inline .add, .sub, .mul, .div => |t| lhs.binary(rhs, @field(ir.FloatOp, @tagName(t))),
                    else => error.UnsupportedExpression,
                };
                break :binop try s.arithmetic(null, tag, try s.scalarOperand(lhs), try s.scalarOperand(rhs));
            };
            return .{ .integer = .{ .number = s.knownInt(result).?, .ty = if (result == .value) result.value.ty else null } };
        },
        else => {},
    };
    return .{ .integer = .{ .number = try p.integer(ref), .ty = null } };
}

fn scalarOperand(s: *Sema, value: ScalarValue) !Operand {
    if (value != .integer) return error.TypeMismatch;
    const n = value.integer;
    const ty = n.ty orelse return .{ .literal = n.number };
    return Operand.typed(ty, try s.add(try s.constant(n.number, ty)));
}

fn observe(s: *Sema, target: names.Path, order: u32) !Observation {
    var walk: ScalarWalk = .lexical(s);
    const value = try s.resolveScalar(try s.bindConstant(s.file, target, &walk, null), &walk, 0);
    return .{ .read = .{ .target = target, .value = value, .order = order }, .reached = walk.reached.items };
}

fn observeDefault(s: *Sema, read: DefaultField, order: u32) !Observation {
    const record = s.reads.items[read.layout].fact.record;
    const field = record.fields[read.index];
    const file = s.files.by_path.get(record.file).?;
    const p = &file.program;
    // AstGen's final break has no operand location for a field default.
    errdefer if (s.error_file == null) {
        var buf: [2]Ast.Node.Index = undefined;
        const container = p.tree.fullContainerDecl(&buf, p.zir.getStructDecl(record.inst).src_node).?;
        var index: usize = 0;
        for (container.ast.members) |node| {
            const member = p.tree.fullContainerField(node) orelse continue;
            if (index == read.index) {
                s.conversionFailure(file, member.ast.value_expr.unwrap().?);
                break;
            }
            index += 1;
        }
    };
    const default = field.default_body.?;
    const initializer = try p.scalarBody(if (field.ty == .tag) try p.invariantBody(default) else default);
    var walk: ScalarWalk = .{ .container = if (record.inst == .main_struct_inst) null else .{ .owner = record.inst, .scope = .file }, .default_record = record };
    // Zig checks the default even when an explicit value replaces it.
    const value: ScalarValue = switch (field.ty) {
        .scalar => |ty| try s.coerceScalar(try s.scalarExpr(file, initializer, &walk, 0, record.baseline), ty),
        .optional => |int| blk: {
            // Only null bypasses scalar evaluation. Preserve annotations and
            // source locations on the original path for integer defaults.
            if ((p.unalias(initializer, null) catch initializer) == .null_value) break :blk .null_value;
            break :blk try s.coerceScalar(try s.scalarExpr(file, initializer, &walk, 0, record.baseline), .{ .integer = int });
        },
        .tag => |tag| blk: {
            // Replay already rebound the layout. Resolve the tag again without
            // appending another declaration read on every successful replay.
            const ty = try s.fileEnum(file, tag.inst, tag.name);
            var ref = initializer;
            for (0..Program.alias_limit) |_| {
                const name = p.declName(ref) catch break;
                const decl = p.decls.get(name) orelse return error.MissingMember;
                try p.checkDecl(decl);
                if (decl.kind != .@"const" or decl.linkage != .normal) return error.UnsupportedExpression;
                if (decl.type_body) |body| {
                    if (body.len != 2 or try p.result(body) != body[0].toRef()) return error.TypeMismatch;
                    const owner = p.enumDecl(body[0].toRef()) catch return error.TypeMismatch;
                    if (owner.inst != tag.inst) return error.TypeMismatch;
                }
                ref = try p.scalarBody(decl.value_body orelse return error.UnsupportedExpression);
            } else return error.NameTooDeep;
            const i = ref.toIndex() orelse return error.TypeMismatch;
            const n = if (p.tag(i) == .field_ptr_load) qualified: {
                const item = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
                const owner = p.enumDecl(item.lhs) catch return error.TypeMismatch;
                if (owner.inst != tag.inst) return error.TypeMismatch;
                break :qualified ty.fields.get(p.zir.nullTerminatedString(item.field_name_start)) orelse return error.MissingMember;
            } else try enumLiteral(p, ty, ref);
            break :blk .{ .integer = .{ .number = n, .ty = tag.ty } };
        },
        .record, .optional_many => return error.UnsupportedBody,
        .tagged, .record_pointer, .context, .optional_context, .array, .slice, .slice_string, .record_slice, .void_value, .callback, .optional_error, .layout_only => unreachable,
    };
    return .{ .read = .{ .target = .decl(record.name), .default_field = read, .value = value, .order = order }, .reached = walk.reached.items };
}

// A selected tag alone cannot validate a switch or comparison. Borrow the
// defining declaration (including its name) and file from this revision.
fn enumConstant(s: *Sema, target: names.Path, order: u32, bound: Files.ScalarDecl, reached: *std.ArrayList(Files.Namespace)) !?struct { read: ImportRead.EnumConstant, def: TypeDefinition } {
    const p = &bound.file.program;
    const decl = bound.decl;
    if (bound.index == null or decl.kind != .@"const" or decl.linkage != .normal) return null;
    const body = decl.value_body orelse return null;
    if (body.len != 2 or p.tag(body[0]) != .decl_literal or try p.result(body) != body[0].toRef()) return null;
    const ty = decl.type_body orelse return null;
    var fields: [names.max_fields][]const u8 = undefined;
    const path = names.read(&p.zir, try p.scalarBody(ty), null, &fields) catch return null;
    const def = try s.typeDefinition(bound.file, path, reached);
    const name = def.enum_name orelse return null;
    const owner = def.file.program.decls.get(name) orelse return null;
    const definition = owner.value_body orelse return null;
    if (definition.len != 2 or definition[0].toRef() != def.ref) return null;
    const field = p.zir.extraData(Inst.Field, p.data(body[0]).pl_node.payload_index).data;
    const read: ImportRead.EnumConstant = .{
        .file = def.file.path,
        .definition = def.file.program.tree.getNodeSource(owner.src_node),
        .member = p.zir.nullTerminatedString(field.field_name_start),
    };
    try s.imports.append(s.arena, .{
        .read = .{ .target = target, .order = order, .query = .{ .enum_constant = read }, .result = true },
        .reached = reached.items,
    });
    return .{ .read = read, .def = def };
}

fn fileLiteral(s: *Sema, bound: Files.ScalarDecl, reached: Target) anyerror!?Local {
    const index = bound.index orelse return null;
    const decl = bound.decl;
    if (decl.kind != .@"const" or decl.linkage != .normal) return null;
    const p = &bound.file.program;
    const body = decl.value_body orelse return null;
    const value = (try p.result(body)).toIndex() orelse return null;
    const ty = if (decl.type_body) |annotation| blk: {
        if (annotation.len != 2 or try p.result(annotation) != annotation[0].toRef()) return null;
        break :blk annotation[0];
    } else if (p.tag(value) == .struct_init_empty)
        p.data(value).un_node.operand.toIndex() orelse return null
    else
        return null;
    if (p.tag(ty) != .decl_val) return null;
    const record = try p.recordType(ty) orelse return null;
    if (p.tag(value) == .struct_init_empty or p.tag(value) == .struct_init_empty_result) {
        if (record.fields.len != 0) return null;
        _ = try p.scalarResult(body, value.toRef());
        if (decl.type_body != null and p.tag(value) == .struct_init_empty) {
            const explicit = p.data(value).un_node.operand.toIndex() orelse return error.TypeMismatch;
            if (try p.recordType(explicit) != record) return error.TypeMismatch;
        }
        if (bound.file == s.file and reached.len == 0)
            try s.reads.append(s.arena, .declSource(p, index))
        else
            try s.visit(reached);
        const empty = try s.recordInit(.{ .record = record }, &.{}, null, 0);
        return empty;
    }
    if (record.inst != .main_struct_inst) return null;
    if (p.tag(value) != .struct_init) return null;
    const literal = try s.readStruct(p, value);
    if (p.tag(literal.ty.toIndex() orelse return null) != .declaration) return null;
    // Replay literals, never runtime reads. A callback address is constant
    // even though the linker supplies its final bits.
    for (body[0 .. body.len - 1]) |inst| switch (p.tag(inst)) {
        .validate_struct_init_result_ty, .struct_init_field_type, .struct_init, .int, .negate, .float, .float128 => {},
        .validate_ref_ty, .elem_type, .struct_init_ref, .struct_init_empty_ref_result => {},
        .decl_val => {
            const callee = p.decls.get(try p.declName(inst.toRef())) orelse return error.MissingMember;
            if (p.tree.nodeTag(callee.src_node) != .fn_decl) return error.UnsupportedExpression;
        },
        else => return error.UnsupportedExpression,
    };
    try s.visit(reached);
    const result = try s.emitLiteral(bound.file.declaration(index), record, literal, 0);
    return result;
}

fn siblingType(s: *Sema, i: Inst.Index) !?Local {
    const e = s.caller.enclosing orelse return null;
    const p = &s.file.program;
    if (p.tag(i) != .decl_val and p.tag(i) != .field_ptr_load) return null;
    var fields: [1][]const u8 = undefined;
    const path = names.readLexical(&p.zir, i.toRef(), null, &fields) catch return null;
    const found = try p.lexicalBinding(e.container(), path) orelse return null;
    if (found == .missing and path.explicit_container) return error.MissingMember;
    if (found != .sibling) return null;
    return s.memberType(p, e, found.sibling);
}

fn memberType(s: *Sema, p: *const Program, e: Program.Enclosing, index: Inst.Index) !?Local {
    if (try e.siblingRecord(s.symbols, p, index)) |ty| {
        const r = ty.record;
        for (p.zir.typeDecls(r.inst)) |member| {
            if (p.zir.getDeclaration(member).kind != .@"comptime") continue;
            if (e.source != null) {
                const file = e.factory_file orelse s.file;
                try s.checkNamespace(file, .{ .source = e.source, .prefix = ty.symbol, .owner = r.inst, .factory = r.factory, .factory_file = file });
            } else {
                const reached = try s.arena.alloc(Files.Namespace, 1);
                reached[0] = .{ .file = s.files.by_path.getIndex(r.file).?, .container = r.inst, .name = r.name };
                try s.visit(reached);
            }
            break;
        }
        return .{ .record_type = ty };
    }
    if (e.factory) |f| if (try f.boundType(p, index)) |ty| return .{ .type_value = p.typeValue(ty) };
    return null;
}

fn rootLocal(s: *Sema, i: Inst.Index) !Local {
    if (try s.platformCondition(i)) |yes| return .{ .boolean = try s.coerce(.{ .literal = @intFromBool(yes) }, byte) };
    var fields: [names.max_fields][]const u8 = undefined;
    var target = try names.readLexical(&s.file.program.zir, i.toRef(), null, &fields);
    target.fields = try s.arena.dupe([]const u8, target.fields);
    const p = &s.file.program;
    const expr = if (p.tag(i) == .field_ptr_load) p.data(i).pl_node.src_node.toAbsolute(s.baseline) else null;
    var walk: ScalarWalk = .lexical(s);
    const bound = try s.bindConstant(s.file, target, &walk, expr);
    if (bound.decl.kind == .@"var") {
        const binding = try s.globalData(target, s.next_order, bound, walk.reached);
        return s.loadScalar(try s.dataAddress(binding), .{ .integer = binding.dependency.kind.global.ty });
    }
    if (try s.fileLiteral(bound, walk.reached.items)) |local| return local;
    if (bound.receiver) |r| {
        var origin: Files.Origin = .empty;
        return .{ .record = try s.constantRecord(bound.file.declaration(bound.index.?), r.initializer, r.path, &walk.reached, &origin) };
    }
    if (bound.decl.value_body) |body| {
        const owner = &bound.file.program;
        const ref = owner.result(body) catch null;
        if (ref) |r| if (r.toIndex()) |result| switch (owner.tag(result)) {
            .decl_val, .field_ptr_load, .extended => if (try s.namedEnum(target, true)) |ty| return .{ .enum_type = ty },
            else => {},
        };
    }
    if (try s.enumConstant(target, s.next_order, bound, &walk.reached)) |value| {
        s.next_order += 1;
        return s.enumValue(i, try s.fileEnum(value.def.file, value.def.extended().?, value.def.enum_name), .{ .enum_literal = value.read.member });
    }
    if (target.fields.len != 0) if (bound.index) |index| {
        if (try s.dataBinding(target, .lexical, s.next_order, bound.file.declaration(index), walk.reached)) |binding| return s.dataLocal(binding);
    };
    const value = s.resolveScalar(bound, &walk, 0) catch |err| {
        if (s.reason == null) s.reason = switch (err) {
            error.TypeMismatch => .constant_type_mismatch,
            error.ExpressionTooDeep => .constant_depth,
            else => .unsupported_constant,
        };
        return err;
    };
    try s.scalars.append(s.arena, .{ .read = .{ .target = target, .value = value, .order = s.next_order }, .reached = walk.reached.items });
    s.next_order += 1;
    return s.scalarLocal(value);
}

fn scalarLocal(s: *Sema, value: ScalarValue) !Local {
    return switch (value) {
        .null_value => unreachable,
        .info_type => .info_type,
        .float_literal => |bits| .{ .float_literal = @bitCast(bits) },
        .float => |x| .{ .float = try s.add(.{ .width = x.width, .kind = .{ .constant = x.bits } }) },
        .type_value => |ty| .{ .type_value = ty },
        .boolean => |b| .{ .boolean = try s.coerce(.{ .literal = @intFromBool(b) }, byte) },
        .integer => .{ .integer = try s.scalarOperand(value) },
    };
}

fn observeImport(s: *Sema, target: names.Path, order: u32, query: ImportRead.Query, origin: *Files.Origin) !bool {
    var reached: std.ArrayList(Files.Namespace) = .empty;
    const ns = try s.files.bind(.alias, s.arena, s.file, target, &reached, origin);
    const result = switch (query) {
        .layout, .enum_constant, .error_set => unreachable,
        .bind => ns == null,
        .has_decl => |member| try (ns orelse return error.ExpectedNamespace).hasDecl(s.files, member),
        .equal => |other| blk: {
            const lhs = ns orelse return error.ExpectedNamespace;
            const rhs = try s.files.bind(.alias, s.arena, s.file, other, &reached, origin) orelse return error.ExpectedNamespace;
            break :blk lhs.file == rhs.file and lhs.container == rhs.container;
        },
    };
    const read: ImportRead = .{ .target = target, .order = order, .query = query, .result = result };
    try s.imports.append(s.arena, .{ .read = read, .reached = reached.items });
    return result;
}

fn importPath(s: *Sema, ref: Inst.Ref) !?names.Path {
    const p = &s.file.program;
    switch (p.tag(ref.toIndex() orelse return null)) {
        .import, .decl_val, .field_ptr_load => {},
        else => return null,
    }
    var fields: [names.max_fields][]const u8 = undefined;
    var target = names.readLexical(&p.zir, ref, null, &fields) catch return null;
    if (target.explicit_container and s.caller.enclosing != null) return null;
    if (target.start == .decl and try s.caller.lookup(target.start.decl) != .file) return null;
    target.fields = try s.arena.dupe([]const u8, target.fields);
    return target;
}

fn tryImport(s: *Sema, ref: Inst.Ref, other: ?Inst.Ref) !?bool {
    const target = try s.importPath(ref) orelse return null;
    const query: ImportRead.Query = if (other) |rhs| .{ .equal = try s.importPath(rhs) orelse return null } else .bind;
    var origin: Files.Origin = .empty;
    const result = s.observeImport(target, s.next_order, query, &origin) catch |err| switch (err) {
        error.OutOfMemory, error.MissingFile => return err,
        // A name can also denote data or a scalar. Let ordinary lowering
        // check it and diagnose invalid uses at their defining expressions.
        else => return null,
    };
    s.next_order += 1;
    return result;
}

fn discardCall(s: *Sema, inst: Inst.Index) !void {
    const call = try s.callResult(inst, 0, .{});
    if (call == .emitted and call.emitted.ty.fallible()) return error.TypeMismatch;
}

fn bindDiscard(s: *Sema, ref: Inst.Ref) !void {
    // Discarding an undefined record needs its type, never its storage.
    const p = &s.file.program;
    if (ref.toIndex()) |i| if (p.tag(i) == .as_node and s.caller.decl.kind == .@"comptime") {
        const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
        if (cast.operand == .undef) if (s.caller.context(s.symbols)) |c| {
            const ty = try p.typeOperand(cast.dest_type);
            if (ty.toIndex()) |idx| if (p.tag(idx) == .decl_val and try c.factory.memberRecord(s.symbols, p, try p.declName(ty)) != null) return;
        };
    };
    try s.bindLocal(ref);
    if (s.locals.get(ref)) |value| {
        if (value == .error_literal or value == .captured_error or value == .error_identity) return error.TypeMismatch;
    }
}

fn bindLocal(s: *Sema, ref: Inst.Ref) !void {
    // AstGen reuses the initializer reference for an alias. Its calls
    // already ran when the original binding was lowered.
    if (s.locals.contains(ref) or names.isThis(&s.file.program.zir, ref)) return;
    if (try s.tryImport(ref, null) != null) return;
    try s.bindConst(ref, try s.bindingValue(ref, 0));
}

// Binding, coercion and @TypeOf need no bits. Ordinary consumers go through
// findLocal, just as a load of an unassigned variable goes through loadVariable.
fn bindingValue(s: *Sema, ref: Inst.Ref, depth: u32) anyerror!Local {
    errdefer s.expressionFailure(s.file, s.baseline, ref);
    if (try s.undefinedType(ref, depth)) |ty| return .{ .undef = ty };
    if (ref.toIndex()) |i| if (Extrema.read(&s.file.program, i)) |op| {
        if (try s.findLocal(ref)) |local| return local;
        return s.minMax(op, depth);
    };
    return s.infer(ref, depth, null);
}

fn undefinedType(s: *Sema, ref: Inst.Ref, depth: u32) anyerror!?Program.TypeValue {
    if (depth >= 64) return error.ExpressionTooDeep;
    // AstGen folds these three @as instructions into interned references.
    const i = ref.toIndex() orelse return switch (ref) {
        .undef_bool => .{ .ref = .bool_type },
        .undef_usize => .{ .ref = .usize_type },
        .undef_u1 => s.file.program.typeValue(.u1_type),
        else => null,
    };
    var scope: ?*Sema = s;
    while (scope) |frame| : (scope = frame.outer) {
        if (frame.locals.get(ref)) |local| return if (local == .undef) local.undef else null;
    }
    const p = &s.file.program;
    if (p.tag(i) == .float_from_int or p.tag(i) == .float_cast or p.tag(i) == .int_cast) {
        const cast = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data;
        const source = try s.undefinedType(cast.rhs, depth + 1) orelse return null;
        const from = try source.scalar();
        const expected: std.meta.Tag(Program.Scalar) = if (p.tag(i) == .float_cast) .float else .integer;
        if (from != expected) return error.TypeMismatch;
        const ty: Program.Scalar = if (p.tag(i) == .int_cast)
            .{ .integer = try s.castType(try s.boundType(cast.lhs), null) }
        else
            .{ .float = try s.floatType(cast.lhs, null) orelse return error.TypeMismatch };
        const result = try scalarTypeValue(ty);
        return result;
    }
    if (p.tag(i) != .as_node) return null;
    const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
    const source = if (cast.operand == .undef) null else try s.undefinedType(cast.operand, depth + 1) orelse return null;
    const target = if (cast.dest_type.toIndex()) |dest| switch (p.tag(dest)) {
        .elem_type, .typeof => try scalarTypeValue(try s.resultLocationType(dest, null)),
        else => try s.boundType(cast.dest_type),
    } else try s.boundType(cast.dest_type);
    if (source) |from| {
        try checkUndefinedCast(try from.scalar(), try target.scalar());
    } else _ = target.scalar() catch return null;
    return target;
}

fn checkUndefinedCast(from: Program.Scalar, to: Program.Scalar) !void {
    switch (from) {
        .integer => if (to != .integer and to != .float) return error.TypeMismatch,
        .float => if (to != .float) return error.TypeMismatch,
        .boolean => if (to != .boolean) return error.TypeMismatch,
        .optional => return error.UnsupportedSignature,
    }
}

fn initialScalar(s: *Sema, ty: Program.Scalar, rhs: Inst.Ref) !?ir.Ref {
    if (rhs == .undef) return null;
    if (try s.undefinedType(rhs, 0)) |from| {
        try checkUndefinedCast(try from.scalar(), ty);
        return null;
    }
    const value = try s.scalarValue(ty, rhs, 0);
    return value;
}

fn bindConst(s: *Sema, ref: Inst.Ref, local: Local) !void {
    try s.locals.put(s.arena, ref, local);
    try s.borrowConst(ref);
}

// Emit storage after the last parameter, before any branch can borrow it.
fn borrowParameters(s: *Sema, params: []const Inst.Index) !void {
    if (s.file.program.addresses.count() == 0) return;
    for (params) |param| try s.borrowConst(param.toRef());
}

fn borrowConst(s: *Sema, ref: Inst.Ref) !void {
    if (!s.file.program.addresses.contains(ref)) return;
    const local = s.locals.getPtr(ref) orelse return;
    if (local.* != .integer or local.integer != .value) return;
    const value = &local.integer.value;
    value.address = (try s.stackInteger(value.*, false)).ptr;
}

fn evaluate(s: *Sema, owner: Files.Decl, root: Inst.Index, node: Ast.Node.Index) !Comptime.Value {
    const file = owner.file;
    return s.evaluation.evaluate(s, owner, root, null) catch |err| {
        if (s.diagnostic == null and s.reason == null) switch (err) {
            error.BranchQuotaExceeded => s.report(file, file.program.tree.nodeToSpan(node), .{ .branch_quota = s.evaluation.quota }),
            error.UnexpectedRemainder => s.report(file, file.program.tree.nodeToSpan(node), .unexpected_remainder),
            error.RuntimeArgument, error.ComptimeExtern, error.Overflow, error.DivisionByZero, error.ReachedUnreachable, error.OutOfBounds, error.OutOfRange, error.DepthExceeded, error.BudgetExceeded, error.Exhausted, error.NoSpaceLeft, error.Uninitialized => s.report(file, file.program.tree.nodeToSpan(node), .{ .comptime_failure = err }),
            else => {},
        };
        return err;
    };
}

fn comptimeVoidCall(s: *Sema, stmt: Ast.Node.Index, block: Inst.Index) !void {
    const call = try s.comptimeCall(stmt, block);
    if (call.unwrap != null) return error.TypeMismatch;
    const value = try s.evaluate(s.caller, call.call, stmt);
    if (value.result != .word or value.result.word != .plain_void) return error.TypeMismatch;
}

fn comptimeCall(s: *Sema, node: Ast.Node.Index, i: Inst.Index) !comptime_call.Call {
    const p = &s.file.program;
    if (p.tag(i) == .block_comptime) {
        const block = p.zir.extraData(Inst.BlockComptime, p.data(i).pl_node.payload_index);
        const body = p.zir.bodySlice(block.end, block.data.body_len);
        const last = body[body.len - 1];
        if (p.tag(last) == .compile_error) return s.compileError(last);
    }
    return comptime_call.decode(p.tree, p.zir, node, i);
}

fn materializeRecord(s: *Sema, output: *const Comptime.RecordOutput) !ir.Ref {
    const dest = try s.stackSpace(output.ty.layout);
    for (output.ty.fields) |field| if (field.ty == .tagged) try s.clearVariant(dest, field.offset, field.ty.tagged.layout);
    if (output.words.items.len > (Comptime.max_values -| s.values.items.len) / 2) return error.NoSpaceLeft;
    for (output.words.items) |word| {
        const v = if (word.bytes) |bytes|
            try s.dataAddress(s.inlineData(.{ .string = .{ .literal = bytes } }))
        else
            try s.add(.{ .width = word.width, .kind = .{ .constant = word.bits } });
        _ = try s.add(.{ .width = word.width, .kind = .{ .store = .{ .ptr = dest, .offset = word.offset, .value = v } } });
    }
    return dest;
}

fn comptimeResult(s: *Sema, i: Inst.Index) !CallResult {
    const p = &s.file.program;
    const node = p.data(i).pl_node.src_node.toAbsolute(s.baseline);
    var unwrapped: ?Ast.Node.Index = null;
    const root = if (p.tag(i) != .block_comptime) i else try comptime_call.scalarExpression(p.tree, p.zir, node, i) orelse blk: {
        const call = try s.comptimeCall(node, i);
        if (call.propagation != .none) return error.UnsupportedExpression;
        unwrapped = call.unwrap;
        break :blk call.call;
    };
    const value = try s.evaluate(s.caller, root, node);
    if (unwrapped) |unwrap| {
        if (value.result == .optional_int) {
            const opt = value.result.optional_int;
            const n = try s.unwrapLiteral(if (opt.bits) |bits| decode(opt.ty, bits) else null, unwrap);
            return .{ .emitted = .{ .ty = .{ .scalar = .{ .integer = opt.ty } }, .value = try s.coerce(n.integer, opt.ty) } };
        }
        if (value.result != .optional_literal) return error.UnsupportedExpression;
        return .{ .literal = .{ .small = (try s.unwrapLiteral(value.result.optional_literal, unwrap)).integer.literal } };
    }
    if (value.result == .null_value) return .null_value;
    if (value.result == .enumeration) {
        const e = value.result.enumeration;
        const width = if (e.optional) ir.Width.qword else Program.storageWidth(e.ty.tag);
        const v: EnumValue = .{ .ty = e.ty, .ref = try s.add(.{ .width = width, .kind = .{ .constant = value.bits } }) };
        return if (e.optional) .{ .optional_enum = v } else .{ .enum_value = v };
    }
    if (value.result == .type_value) return .{ .type_value = value.result.type_value };
    if (value.result == .field_names) return .{ .field_names = value.result.field_names };
    if (value.result == .vector) return .{ .vector = value.result.vector };
    if (value.result == .optional_int) return .{ .optional_int = value.result.optional_int };
    if (value.result == .optional_literal) return .{ .optional_literal = value.result.optional_literal };
    if (value.result == .literal) return .{ .literal = value.result.literal };
    if (value.result == .float_literal) return .{ .float_literal = value.result.float_literal };
    if (value.result == .record) {
        const output = value.result.record;
        return .{ .emitted = .{ .ty = .{ .record = output.ty }, .value = try s.materializeRecord(output), .frozen = output } };
    }
    const ty = value.result.word;
    return .{ .emitted = .{ .ty = ty, .value = try s.add(.{ .width = ty.storage(), .kind = .{ .constant = value.bits } }) } };
}

fn arrayByte(s: *Sema, ref: Inst.Ref) !u8 {
    const n: Literal = if (s.locals.get(ref)) |local| switch (try s.comptimeInteger(local)) {
        .small => |value| value,
        .spill => return error.OutOfRange,
    } else try s.file.program.integer(ref);
    try s.checkRange(n, byte);
    return @intCast(n);
}

fn byteArrayLength(p: *const Program, ref: Inst.Ref) !usize {
    const ty = try p.arrayType(ref);
    if (ty.elem_type != .u8_type or ty.sentinel != .none) return error.TypeMismatch;
    return std.math.cast(usize, try p.integer(ty.len)) orelse error.OutOfRange;
}

// Evaluate immutable byte arrays in source order. Only initializer stores
// are allowed: walking just the final operands would skip side effects.
fn comptimeConcat(s: *Sema, body: []const Inst.Index, result: Inst.Ref) !Local {
    const p = &s.file.program;
    var arrays: std.AutoHashMapUnmanaged(Inst.Ref, []const u8) = .empty;
    var stores: aggregate.Stores = .empty;
    var budget: usize = Comptime.max_values;
    for (body) |i| {
        const bytes: []const u8 = switch (p.tag(i)) {
            .int, .array_type, .splat_op_result_ty, .alloc, .opt_eu_base_ptr_init, .array_init_elem_ptr, .dbg_stmt => continue,
            .store_node => {
                if (!try stores.collect(s.arena, &p.zir, i)) return error.UnsupportedBody;
                continue;
            },
            .validate_ptr_array_init => {
                const dest = aggregate.Stores.destination(&p.zir, i);
                const alloc = dest.toIndex() orelse return error.UnsupportedBody;
                if (p.tag(alloc) != .alloc) return error.UnsupportedBody;
                const ptrs = aggregate.Stores.components(&p.zir, i);
                if (try byteArrayLength(p, p.data(alloc).un_node.operand) != ptrs.len) return error.ArrayLengthMismatch;
                budget = std.math.sub(usize, budget, ptrs.len) catch return error.NoSpaceLeft;
                const data = try s.arena.alloc(u8, ptrs.len);
                for (ptrs, data) |ptr, *b| b.* = try s.arrayByte(try stores.take(ptr.toRef()));
                try arrays.putNoClobber(s.arena, dest, data);
                continue;
            },
            .make_ptr_const, .load, .validate_const => arrays.get(p.data(i).un_node.operand) orelse return error.UnsupportedBody,
            .as_node => blk: {
                const cast = p.storeOperands(i);
                const dest = cast.lhs.toIndex() orelse return error.UnsupportedBody;
                if (p.tag(dest) == .splat_op_result_ty) continue;
                const data = arrays.get(cast.rhs) orelse return error.UnsupportedBody;
                if (try byteArrayLength(p, cast.lhs) != data.len) return error.ArrayLengthMismatch;
                break :blk data;
            },
            .splat => blk: {
                const bin = p.storeOperands(i);
                const len = try byteArrayLength(p, bin.lhs);
                budget = std.math.sub(usize, budget, len) catch return error.NoSpaceLeft;
                const data = try s.arena.alloc(u8, len);
                const cast = bin.rhs.toIndex() orelse return error.UnsupportedBody;
                if (p.tag(cast) != .as_node) return error.UnsupportedBody;
                @memset(data, try s.arrayByte(p.storeOperands(cast).rhs));
                break :blk data;
            },
            .array_cat => blk: {
                const bin = p.storeOperands(i);
                const a = arrays.get(bin.lhs) orelse return error.UnsupportedBody;
                const b = arrays.get(bin.rhs) orelse return error.UnsupportedBody;
                budget = std.math.sub(usize, budget, a.len + b.len) catch return error.NoSpaceLeft;
                break :blk try std.mem.concat(s.arena, u8, &.{ a, b });
            },
            else => return error.UnsupportedBody,
        };
        try arrays.putNoClobber(s.arena, i.toRef(), bytes);
    }
    if (stores.values.count() != 0) return error.UnsupportedBody;
    var local = try s.comptimeBytes(arrays.get(result) orelse return error.UnsupportedBody);
    local.sequence.array = true;
    return local;
}

fn comptimeValue(s: *Sema, i: Inst.Index) !Local {
    const p = &s.file.program;
    if (p.tag(i) == .block_comptime) {
        const block = p.zir.extraData(Inst.BlockComptime, p.data(i).pl_node.payload_index);
        const body = p.zir.bodySlice(block.end, block.data.body_len);
        const last = body[body.len - 1];
        if (block.data.reason == .comptime_keyword and p.tag(last) == .break_inline and try p.exitTarget(last, .break_inline) == i) {
            const result = p.data(last).@"break".operand;
            // Snapshot a comptime variable in its owning frame before the next store.
            if (body.len == 2 and body[0].toRef() == result and p.tag(body[0]) == .load) {
                const ptr = p.data(body[0]).un_node.operand;
                if (s.locals.get(ptr)) |local| if (local == .comptime_integer) return s.loadVariable(ptr);
                if (s.variables.get(ptr)) |v| if (v.comptime_depth != null) return s.loadVariable(ptr);
            }
            if (result.toIndex()) |root| if (p.tag(root) == .array_cat) return s.comptimeConcat(body[0 .. body.len - 1], result);
        }
    }
    const value = try s.comptimeResult(i);
    if (value == .null_value) return .null_value;
    if (value == .field_names) return .{ .field_names = value.field_names };
    if (value == .enum_value) return .{ .enum_value = value.enum_value };
    if (value == .optional_enum) return .{ .optional_enum = value.optional_enum };
    if (value == .vector) return s.constantVector(value.vector);
    if (value == .optional_int) return s.optionalConstant(value.optional_int);
    if (value == .type_value) return .{ .type_value = value.type_value };
    if (value == .literal) return numberLocal(value.literal);
    if (value == .float_literal) return .{ .float_literal = value.float_literal };
    if (value == .optional_literal) return .{ .optional_literal = value.optional_literal };
    if (value.emitted.ty == .record) return .{ .record = value.emitted.recordValue() };
    if (value.emitted.ty != .scalar) return error.TypeMismatch;
    return Local.typed(value.emitted.ty.scalar, value.emitted.value);
}

fn integerAbs(s: *Sema, operand: Operand) !Operand {
    if (operand == .literal) return .{ .literal = std.math.cast(Literal, @abs(operand.literal)) orelse return error.Overflow };
    const from = operand.value.ty;
    if (from.signedness() == .unsigned) return operand;
    const width = Program.storageWidth(from);
    const to = from.magnitude();
    if (s.knownInt(operand)) |n| return Operand.typed(to, try s.add(try s.constant(@intCast(@abs(n)), to)));

    // The sign mask is zero or all ones. Complement and add one for
    // negatives in unsigned bits, including the signed minimum.
    const bits = operand.value.ref;
    const count = try s.coerce(.{ .literal = from.bits() - 1 }, from.shiftCount());
    const mask: Operand = .typed(to, try s.add(.{ .width = width, .kind = .{ .shift = .{ .op = .right_signed, .operand = bits, .count = count } } }));
    const flipped = try s.binary(.xor, to, Operand.typed(to, bits), mask);
    return s.binary(.sub_wrap, to, flipped, mask);
}

fn negate(s: *Sema, operand: Operand, wrap: bool) !Operand {
    if (operand == .literal) return .{ .literal = try std.math.sub(Literal, 0, operand.literal) };
    if (!wrap and operand.value.ty.signedness() == .unsigned) return error.UnsupportedExpression;
    return s.binary(if (wrap) .sub_wrap else .sub, operand.value.ty, .{ .literal = 0 }, operand);
}

fn bitCast(s: *Sema, value: Local, bits: u16) !ir.Ref {
    switch (value) {
        .integer => |op| if (op == .value and op.value.ty.bits() == bits) return op.value.ref,
        .float => |ref| if (@backingInt(s.values.items[ref].width) == bits) return ref,
        .float_literal => {},
        else => return error.UnsupportedExpression,
    }
    return error.InvalidBitCast;
}

fn bitCastInput(s: *Sema, ref: Inst.Ref, depth: u32) !Local {
    const p = &s.file.program;
    // A direct load can borrow storage for the cast. A named copy has
    // already snapshotted the array, even though it shares the ZIR ref.
    if (s.locals.get(ref)) |local| return local;
    if (ref.toIndex()) |i| if (p.tag(i) == .deref and s.pointerAt(p.data(i).un_node.operand) == null) {
        const local = try s.localAt(p.data(i).un_node.operand, depth) orelse return error.TypeMismatch;
        if (local != .sequence or !local.sequence.array_ptr) return error.TypeMismatch;
        var array = local.sequence;
        array.array = true;
        array.array_ptr = false;
        return .{ .sequence = array };
    } else if (p.tag(i) == .load) {
        if (s.locals.get(p.data(i).un_node.operand)) |local| {
            if (local == .sequence) return local;
        }
    };
    return s.infer(ref, depth, null);
}

fn byteArray(s: *const Sema, value: Local, bits: u16) !Sequence {
    if (value != .sequence or !value.sequence.array) return error.UnsupportedExpression;
    const seq = value.sequence;
    if (seq.elem != .scalar or seq.elem.scalar != .integer or seq.elem.scalar.integer.bits() != 8) return error.UnsupportedExpression;
    const logical = s.knownInt(.typed(usize_type, seq.len)) orelse return error.UnsupportedExpression;
    if ((logical + @intFromBool(seq.sentinel != null)) * 8 != bits) return error.InvalidBitCast;
    return seq;
}

fn integerBitCast(s: *Sema, ref: Inst.Ref, to: Int, depth: u32) !Operand {
    const input = try s.bitCastInput(ref, depth);
    if (input == .packed_value) {
        const value = input.packed_value;
        if (value.ty.carrier.bits() != to.bits()) return error.InvalidBitCast;
        return .typed(to, if (to.signedness() == .signed) try s.restorePadding(to, value.ref, .low) else value.ref);
    }
    if (input == .bool_vector) {
        if (to != s.values.items[input.bool_vector].width.integer()) return error.InvalidBitCast;
        return .typed(to, input.bool_vector);
    }
    if (input == .sequence) {
        const seq = try s.byteArray(input, to.bits());
        if (to.bits() == 0) return .typed(to, try s.coerce(.{ .literal = 0 }, to));
        const width = Program.storageWidth(to);
        if (to.bits() == @backingInt(width)) return (try s.loadScalar(seq.ptr, .{ .integer = to })).integer;
        // A carrier load would read past a 3, 5, 6 or 7 byte array. Load
        // half from either end; overlapping bytes agree after the shift.
        // The high half already has the logical sign bit at its top.
        const half: ir.Width = if (width == .dword) .word else .dword;
        const offset = (to.bits() - @backingInt(half)) / 8;
        const low = (try s.loadScalar(seq.ptr, .{ .integer = half.integer() })).integer;
        const high = try s.add(.{ .width = half, .kind = .{ .load = .{ .ptr = seq.ptr, .offset = offset } } });
        const upper = try s.add(.{ .width = width, .kind = if (to.signedness() == .signed) .{ .widen_signed = high } else .{ .widen = high } });
        const count = try s.add(try s.constant(offset * 8, byte));
        const shifted = try s.add(.{ .width = width, .kind = .{ .shift = .{ .op = .left, .operand = upper, .count = count } } });
        const merged = try s.binary(.bit_or, width.integer(), low, .typed(width.integer(), shifted));
        return .typed(to, merged.value.ref);
    }
    const ref_value = try s.bitCast(input, to.bits());
    if (to.bits() != @backingInt(Program.storageWidth(to)) and input.integer.value.ty.signedness() != to.signedness()) {
        return .typed(to, try s.restorePadding(to, ref_value, .low));
    }
    return Operand.typed(to, ref_value);
}

fn widerFloat(a: ir.Width, b: ir.Width) ir.Width {
    return if (@backingInt(a) > @backingInt(b)) a else b;
}

fn floatPeer(s: *Sema, left: Local, right: Local) ?ir.Width {
    if (left != .float) return if (right == .float) s.values.items[right.float].width else null;
    const width = s.values.items[left.float].width;
    return if (right == .float) widerFloat(width, s.values.items[right.float].width) else width;
}

fn floatLiteral(value: Local) !f128 {
    if (value == .float_literal) return value.float_literal;
    if (value == .integer and value.integer == .literal) return @floatFromInt(value.integer.literal);
    return error.TypeMismatch;
}

fn literalArithmetic(op: ir.FloatOp, a: f128, b: f128) !f128 {
    if (op == .div and b == 0) return error.DivisionByZero;
    return switch (op) {
        .add => a + b,
        .sub => a - b,
        .mul => a * b,
        .div => a / b,
        .min, .max => unreachable, // Extrema compare before coercing the winner.
    };
}

fn convertFloat(from: ir.Width, bits: u64, to: ir.Width, explicit: bool) !u64 {
    const result = ir.floatCastBits(from, to, bits, true);
    if (!explicit and @backingInt(from) > @backingInt(to) and ir.floatCastBits(to, from, result, true) != bits) return error.TypeMismatch;
    return result;
}

fn coerceFloat(s: *Sema, value: Local, width: ir.Width) !ir.Ref {
    return s.castFloat(value, width, false);
}

fn castFloat(s: *Sema, value: Local, width: ir.Width, explicit: bool) !ir.Ref {
    if (value == .float) {
        const input = s.values.items[value.float];
        if (input.width == width) return value.float;
        if (input.kind == .constant) {
            return s.add(.{ .width = width, .kind = .{ .constant = try convertFloat(input.width, input.kind.constant, width, explicit) } });
        }
        if (!explicit and @backingInt(input.width) > @backingInt(width)) return error.TypeMismatch;
        return s.add(.{ .width = width, .kind = .{ .float_cast = value.float } });
    }
    return s.add(.{ .width = width, .kind = .{ .constant = try literalBits(value, width, explicit) } });
}

fn literalBits(value: Local, width: ir.Width, explicit: bool) !u64 {
    // Round once: even f128 can erase the low bit of an i128 just above a midpoint.
    switch (width) {
        inline .word, .dword, .qword => |w| {
            const F = ir.FloatType(w);
            const n: F = switch (value) {
                .float_literal => |x| @floatCast(x),
                .integer => |x| blk: {
                    if (x != .literal) return error.TypeMismatch;
                    const magnitude = @abs(x.literal);
                    if (!explicit and magnitude != 0) {
                        if (w == .word and magnitude > 65504) return error.TypeMismatch;
                        if (@bitSizeOf(Literal) - @clz(magnitude) - @ctz(magnitude) > std.math.floatMantissaBits(F) + 1) return error.TypeMismatch;
                    }
                    break :blk @floatFromInt(x.literal);
                },
                else => return error.TypeMismatch,
            };
            return @as(@Int(.unsigned, @backingInt(w)), @bitCast(n));
        },
        .byte => unreachable,
    }
}

fn factoryAliasScope(s: *Sema, file: *const Files.File, factory: Program.Factory) anyerror!Program.Enclosing {
    try checkFactoryArgs(factory.args);
    for (factory.args, factory.params) |arg, param| {
        if (arg != .enum_arg and arg != .null_enum) continue;
        const p = &file.program;
        const ref = try p.enumParameterType(param);
        const i = ref.toIndex().?;
        const ty = try s.namedType(file, if (p.tag(i) == .optional_type) p.data(i).un_node.operand else ref, null);
        if (ty != .enum_type) return error.TypeMismatch;
        if (arg == .enum_arg and !ty.enum_type.fields.contains(arg.enum_arg)) return error.MissingMember;
    }
    // The binder uses scratch storage. Only the current snapshot owns the specialization.
    var f = factory;
    f.args = try Program.Argument.clone(s.symbols, f.args);
    return s.factoryScope(file, f);
}

fn parameterEnum(s: *Sema, param: Inst.Index, name: ?[]const u8) anyerror!Local {
    const p = &s.file.program;
    const ref = try p.enumParameterType(param);
    if (p.tag(ref.toIndex().?) == .optional_type) {
        const named = try s.namedType(s.file, p.data(ref.toIndex().?).un_node.operand, null);
        if (named != .enum_type) return error.TypeMismatch;
        return s.optionalEnum(param, named.enum_type, if (name) |member| .{ .enum_literal = member } else null);
    }
    if (p.pointerSizeType(ref)) return .{ .pointer_size = std.meta.stringToEnum(pointer.Size, name.?) orelse return error.MissingMember };
    const e = if (p.tag(ref.toIndex().?) == .decl_val) blk: {
        const named = try s.namedType(s.file, ref, null);
        if (named != .enum_type) return error.TypeMismatch;
        break :blk named.enum_type;
    } else try s.fileEnum(s.file, ref.toIndex().?, null);
    return s.enumValue(s.caller.decl.src_node, e, .{ .enum_literal = name.? });
}

fn optionEnum(s: *Sema, owner: []const u8) !*const Enum {
    // Local aliases already have precise declaration reads for replay.
    if (try s.rootEnum(owner)) |ty| return ty;
    const value = try s.resolveType(s.file, .decl(owner), null);
    if (value != .enum_type) return error.UnsupportedSignature;
    return value.enum_type;
}

// Only the integer carrier crosses the ABI. Keep nominal identity in the
// lowering frame, never in the cached signature.
const NamedParams = struct {
    sema: *Sema,
    file: *const Files.File,
    enclosing: ?Files.Decl.Enclosing,
    call: ?*std.ArrayList(Files.Namespace) = null,
    inline_namespace: ?usize = null,
    vectors: [Program.max_parameters]?ir.Width = @splat(null),
    widened: std.bit_set.Static(Program.max_parameters) = .empty,
    splats: std.bit_set.Static(Program.max_parameters) = .empty,
    enums: [Program.max_parameters]?*const Enum = @splat(null),
    records: [Program.max_parameters]?PackedType = @splat(null),
    unions: [Program.max_parameters]?*UnionArg = @splat(null),
    result: ?*const Enum = null,

    // Known-tag unions have no runtime ABI. Keep them in the expansion.
    const UnionArg = struct {
        fields: *const switch_cases.UnionFields,
        value: Local = undefined,
    };

    fn unsupportedCallback(params: *const NamedParams) bool {
        if (params.result != null) return true;
        for (params.records, params.vectors, params.unions) |r, v, u| if (r != null or v != null or u != null) return true;
        return false;
    }

    // @TypeOf observes the declaration, not its ABI carrier.
    pub fn enumOf(params: *const NamedParams, ty: Program.generic.Type) !?*const Enum {
        if (ty == .type_of) return params.enums[ty.type_of];
        if (ty != .peers) return null;
        var peers = ty.peers;
        const first = params.enums[peers.next().?];
        while (peers.next()) |i| if (params.enums[i] != first) return error.TypeMismatch;
        return first;
    }

    pub fn resolveSet(params: *NamedParams, ref: Inst.Ref) !Program.ErrorSet {
        const s = params.sema;
        const p = &params.file.program;
        const i = ref.toIndex().?;
        var fields: [names.max_fields][]const u8 = undefined;
        var arg_fields: [names.max_fields][]const u8 = undefined;
        var argument: ?names.Path = null;
        const target = if (p.tag(i) == .call or p.tag(i) == .field_call) blk: {
            const call = try names.setCall(&p.zir, i);
            const body = call.argument;
            const arg = try Program.generic.operand(p.zir, i, body[body.len - 1]);
            argument = try SetWalk.path(p, body[0 .. body.len - 1], arg, &arg_fields);
            break :blk try names.read(&p.zir, call.callee, call.field, &fields);
        } else try names.read(&p.zir, ref, null, &fields);
        const set = try s.importSet(params.file, target, argument, s.next_order, params.call);
        if (params.call == null) s.next_order += 1;
        return set;
    }

    fn incompleteType(params: *NamedParams, ns: Files.Namespace) !Program.Element {
        const s = params.sema;
        const p = &s.files.by_path.values()[ns.file].program;
        const identity = &p.zir.instructions.items(.data)[@backingInt(ns.container)];
        try s.incomplete_types.put(s.arena, identity, ns);
        return .{ .incomplete = identity };
    }

    pub fn fileRecord(params: *NamedParams, ref: Inst.Ref, comptime role: enum { value, pointer, callback, field }) !?(if (role == .value) *const Program.Record else Program.Element) {
        const s = params.sema;
        // selfType already handled complete receivers. Direct @This() has
        // no alias to follow, but denotes the same namespace as a named one.
        if (role == .pointer) if (ref.toIndex()) |i| {
            const owner = &params.file.program;
            if (owner.tag(i) == .extended and owner.data(i).extended.opcode == .this) {
                const file = s.files.by_path.getIndex(params.file.path).?;
                const ns = try s.arena.create(Files.Namespace);
                if (params.enclosing) |e| {
                    if (e.source != null or e.factory != null or namespace.structIndex(&owner.zir, e.owner.toRef()) == null) return error.UnsupportedSignature;
                    ns.* = .{ .file = file, .container = e.owner, .name = e.prefix[params.file.path.len + 1 ..] };
                } else {
                    ns.* = .{ .file = file, .container = .main_struct_inst, .name = null };
                }
                try s.visit(ns[0..1]);
                const elem = try params.incompleteType(ns.*);
                return elem;
            }
        };
        var fields: [names.max_fields][]const u8 = undefined;
        const target = try names.read(&params.file.program.zir, ref, null, &fields);
        var reached: std.ArrayList(Files.Namespace) = .empty;
        var origin: Files.Origin = .empty;
        const ns = s.files.bind(.alias, s.arena, params.file, target, &reached, &origin) catch |err| switch (err) {
            error.ExpectedNamespace => return null,
            else => return err,
        } orelse return null;
        const p = &s.files.by_path.values()[ns.file].program;
        const record = try p.recordType(ns.container) orelse blk: {
            if (role == .value) {
                if (try PointerLayout.valueRecord(s, ns, &reached)) |value| break :blk value;
                return if (ns.container == .main_struct_inst) error.UnsupportedSignature else null;
            }
            try s.visit(reached.items);
            const elem = try params.incompleteType(ns);
            return elem;
        };
        // Calls re-resolve the signature. The defining body must replay the
        // path too, even if the old file still has the same layout.
        if (role == .callback or role == .field) {
            try s.visit(reached.items);
        } else if (params.call) |call| {
            try call.appendSlice(s.arena, reached.items);
        } else {
            try s.trackLayout(try target.clone(s.arena), s.next_order, null, .value, record, reached.items);
            s.next_order += 1;
        }
        return if (role == .value) record else .{ .record = record };
    }

    pub fn generatedRecord(params: *NamedParams, decl: Program.Decl, call: Program.generic.Call) anyerror!*const Program.Record {
        const s = params.sema;
        if (s.inline_depth >= 16) return error.DepthExceeded;
        if (s.replaying) return error.UnsupportedSignature;
        const p = &params.file.program;
        var owner: Files.Decl = .init(params.file, decl, p.zir.nullTerminatedString(decl.name));
        owner.enclosing = params.enclosing;
        var child = init(s.arena, s.symbols, s.files, owner, s.evaluation);
        child.baseline = decl.src_node;
        child.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(decl.src_node))).?;
        child.inline_depth = s.inline_depth + 1;
        child.resumeOutput(s);
        defer s.resumeOutput(&child);
        errdefer s.diagnostic = child.diagnostic;
        const start = child.values.items.len;
        const result = try child.callResult(call.inst, 0, .{});
        try child.discardComptimeArgument(start);
        if (result != .factory) return error.UnsupportedSignature;
        return child.factoryLayout(result.factory);
    }

    pub fn factoryPacked(params: *NamedParams, f: *const Program.Factory, field: aggregate.Field) anyerror!Program.Record.FieldType {
        if (field.default_body != null) return error.UnsupportedSignature;
        const s = params.sema;
        const p = &params.file.program;
        var walk: ScalarWalk = .specialization(params.file, f);
        const backing = try s.packedBacking(params.file, f.owner, &walk);
        const ty = try s.packedField(params.file, try p.scalarBody(field.type_body), &walk);
        if (ty != .integer or ty.integer.bits() == 0) return error.UnsupportedSignature;
        var layout: PackedValue = .empty;
        try layout.append(ty.integer, 0);
        try layout.checkBacking(backing);
        try s.visit(walk.reached.items);
        return .{ .scalar = .{ .integer = ty.integer } };
    }

    pub fn factoryArray(params: *NamedParams, f: *const Program.Factory, field: aggregate.Field) anyerror!Program.Record.FieldType {
        const p = &params.file.program;
        if (field.default_body != null) return error.UnsupportedSignature;
        const array = try p.arrayType(try p.scalarBody(field.type_body));
        var walk: ScalarWalk = undefined;
        const query: LayoutQuery = .specialization(params.sema, params.file, f, &walk);
        const len = std.math.cast(u32, try query.length(array.len, 0)) orelse return error.Overflow;
        const elem = try (try query.resolveType(array.elem_type, 0)).scalar();
        if (elem != .integer or elem.integer.bits() != @backingInt(elem.storage())) return error.UnsupportedSignature;
        _ = try elem.layout().array(len);
        try params.sema.visit(walk.reached.items);
        return .{ .array = .{ .leaf = .{ .elem = elem, .len = len }, .rows = null } };
    }

    pub fn factoryResult(params: *NamedParams, ref: Inst.Ref) !?*const Program.Record {
        const s = params.sema;
        const p = &params.file.program;
        const decl = p.decls.get(try p.declName(ref)) orelse return null;
        if (decl.kind != .@"const" or decl.type_body != null or decl.linkage != .normal) return null;
        var reached: std.ArrayList(Files.Namespace) = .empty;
        const bound = try s.files.bindFactory(s.arena, params.file, decl.value_body orelse return null, &reached) orelse return null;
        try p.checkDecl(decl);
        try s.visit(reached.items);
        return s.factoryLayout(&try s.factoryAliasScope(bound.file, bound.value));
    }

    fn signatureType(params: *NamedParams, ref: Inst.Ref) !NamedType {
        const p = &params.file.program;
        const s = params.sema;
        if (!names.isThis(&p.zir, ref)) return s.namedType(params.file, ref, params.call);
        const scope = params.enclosing orelse return error.UnsupportedSignature;
        if (p.tag(scope.owner) != .extended) return error.UnsupportedSignature;
        const name = if (scope.source == null) scope.prefix[params.file.path.len + 1 ..] else null;
        switch (p.data(scope.owner).extended.opcode) {
            .enum_decl => return .{ .enum_type = if (name) |n|
                try s.observedEnum(params.file, scope.owner, n)
            else
                try s.fileEnum(params.file, scope.owner, null) },
            .union_decl => {
                if (params.call == null or params.file != s.file) return error.UnsupportedSignature;
                if (name) |n| _ = try s.rootContainer(n);
                const ty = try s.findLocal(scope.owner.toRef()) orelse return error.UnsupportedSignature;
                if (ty != .union_type) return error.UnsupportedSignature;
                return .{ .union_type = ty.union_type };
            },
            .struct_decl => {
                if (p.zir.getStructDecl(scope.owner).layout != .@"packed") return error.UnsupportedSignature;
                var walk: ScalarWalk = .{};
                return .{ .packed_type = try s.packedType(.{ .file = params.file, .ref = scope.owner.toRef() }, &walk) };
            },
            else => return error.UnsupportedSignature,
        }
    }

    pub fn memberInteger(params: *NamedParams, f: *const Program.Factory, ref: Inst.Ref) anyerror!?Int {
        const p = &params.file.program;
        const member = try names.findMember(&p.zir, f.scope, p.zir.typeDecls(f.owner), try p.declName(ref)) orelse return null;
        const decl = p.zir.getDeclaration(member);
        const body = decl.value_body orelse return null;
        const result = (try p.result(body)).toIndex() orelse return null;
        if (p.tag(result) != .reify_int) return null;
        var walk: ScalarWalk = .specialization(params.file, f);
        try p.checkDecl(decl);
        const ty = try params.sema.resolveScalar(.{ .file = params.file, .owner = f.owner, .decl = decl, .index = null }, &walk, 0);
        if (ty != .type_value) return error.TypeMismatch;
        try params.sema.visit(walk.reached.items);
        const int = try ty.type_value.integer();
        return int;
    }

    pub fn resolveResult(params: *NamedParams, ref: Inst.Ref, optional: bool) !Program.Result {
        const value = try params.signatureType(ref);
        if (value == .slice and !optional) return .fromSlice(value.slice);
        const int = if (value == .integer) value.integer else blk: {
            if (value != .enum_type) return error.UnsupportedSignature;
            const tag = try value.enum_type.runtimeTag();
            if (optional and Program.storageWidth(tag) == .qword) return error.UnsupportedEnum;
            params.result = value.enum_type;
            break :blk tag;
        };
        return .{ .scalar = if (optional) .{ .optional = .{ .integer = int } } else .{ .integer = int } };
    }

    pub fn selfType(params: *NamedParams, operand: Inst.Ref, first: bool) !?*const Program.Record {
        const owner: Inst.Index = if (params.enclosing) |scope| scope.owner else .main_struct_inst;
        const p = &params.file.program;
        if (params.enclosing) |e| if (e.factory) |f| return f.selfType(params.sema.symbols, p, operand, params);
        const i = (try p.typeOperand(operand)).toIndex() orelse return null;
        if (p.tag(i) == .decl_val) {
            if (params.enclosing != null) if (try p.recordType(owner)) |r| {
                if (std.mem.cutScalarLast(u8, r.name, ':')) |parts| if (std.mem.eql(u8, parts[1], try p.declName(i.toRef()))) return r;
            };
            if (!first) return null;
            const record = try p.recordType(i) orelse return null;
            return if (record.inst == owner) record else null;
        }
        if (p.tag(i) != .extended or p.data(i).extended.opcode != .this) return null;
        return p.recordType(owner);
    }

    // Callers replay the signature. The callee must also recheck its own
    // return coercions when any helper in the chain changes.
    pub fn observeHelper(params: *NamedParams, index: usize) !void {
        if (params.call == null) try params.sema.reads.append(params.sema.arena, .declSource(&params.file.program, index));
    }

    fn computedType(params: *NamedParams, decl: Program.Decl, call: Program.generic.Call, instance: []const Program.Argument) anyerror!CallResult {
        const s = params.sema;
        const p = &params.file.program;
        // Only types and comptime constants enter the declaration's scope. The ordinary
        // comptime call records every helper read in the requesting atom.
        if (s.inline_depth >= 16) return error.DepthExceeded;
        var child = init(s.arena, s.symbols, s.files, .init(params.file, decl, p.zir.nullTerminatedString(decl.name)), s.evaluation);
        child.caller.enclosing = params.enclosing;
        child.beginFunction();
        child.inline_depth = s.inline_depth + 1;
        child.resumeOutput(s);
        defer s.resumeOutput(&child);
        const start = child.values.items.len;
        for (instance, 0..) |arg, i| switch (arg) {
            .type_arg => |ty| try child.locals.put(s.arena, call.params[i].toRef(), .{ .type_value = ty }),
            .record_type => |ty| try child.locals.put(s.arena, call.params[i].toRef(), .{ .record_type = ty }),
            .value_arg => |v| try child.locals.put(s.arena, call.params[i].toRef(), .typed(v.ty, try child.add(.{ .width = v.ty.storage(), .kind = .{ .constant = v.bits } }))),
            else => {},
        };
        try bindTypeArguments(&child, call, instance, 0);
        const result = try child.callResult(call.inst, 0, .{});
        try child.discardComptimeArgument(start);
        return result;
    }

    fn bindTypeArguments(child: *Sema, call: Program.generic.Call, instance: []const Program.Argument, depth: usize) anyerror!void {
        if (depth >= 16 or call.count > Program.max_parameters) return error.UnsupportedSignature;
        const p = &child.file.program;
        for (0..call.count) |i| {
            const body = call.argument(p.zir, i);
            if (body.len < 2) continue;
            const last = body[body.len - 2];
            switch (p.tag(last)) {
                .call => {
                    const inner = (try call.typeArgument(p.zir, i)).type_call;
                    try bindTypeArguments(child, inner, instance, depth + 1);
                    try child.bindLocal(inner.inst.toRef());
                },
                .typeof_builtin => {
                    const ty = try call.typeArgument(p.zir, i);
                    if (ty != .type_of) return error.UnsupportedSignature;
                    const value: Local = switch (instance[ty.type_of]) {
                        .inferred_pointer => |ptr| .{ .type_value = .{ .pointer = ptr } },
                        .inferred => |scalar| .{ .type_value = try scalarTypeValue(scalar) },
                        else => return error.UnsupportedSignature,
                    };
                    try child.locals.put(child.arena, last.toRef(), value);
                },
                else => {},
            }
        }
    }

    pub fn resultAlignment(params: *NamedParams, decl: Program.Decl, index: Inst.Index, instance: []const Program.Argument) anyerror!std.mem.Alignment {
        const s = params.sema;
        if (s.replaying) return error.UnsupportedExpression;
        var owner: Files.Decl = .init(params.file, decl, params.file.program.zir.nullTerminatedString(decl.name));
        owner.enclosing = params.enclosing;
        owner.instance = instance;
        const value = try s.evaluate(owner, index, decl.src_node);
        return pointer.byteAlignment(value.bits);
    }

    pub fn computedInteger(params: *NamedParams, decl: Program.Decl, call: Program.generic.Call, instance: []const Program.Argument) !Int {
        const result = try params.computedType(decl, call, instance);
        if (result != .type_value) return error.TypeMismatch;
        return result.type_value.integer();
    }

    pub fn fieldScalar(params: *NamedParams, call: Program.generic.Call) !Program.Scalar {
        const factory = params.enclosing.?.factory.?;
        const result = try params.computedType(params.file.program.decls.values()[factory.index], call, &.{});
        if (result != .type_value) return error.TypeMismatch;
        return result.type_value.scalar();
    }

    pub fn computedResult(params: *NamedParams, decl: Program.Decl, call: Program.generic.Call, instance: []const Program.Argument) anyerror!Program.Result {
        const result = try params.computedType(decl, call, instance);
        if (result == .factory) return .{ .record = try params.sema.factoryLayout(result.factory) };
        if (result != .type_value) return error.UnsupportedSignature;
        if (result.type_value != .pointer) return .{ .scalar = try result.type_value.scalar() };
        if (result.type_value.pointer.size != .slice) return error.UnsupportedSignature;
        return .fromSlice(result.type_value.pointer);
    }

    pub fn resolve(params: *NamedParams, index: usize, ref: Inst.Ref, passing: *pointer.Passing) !Program.Element {
        if (params.inline_namespace) |ordinal| {
            const s = params.sema;
            const p = &params.file.program;
            if (p.tag(ref.toIndex().?) == .decl_val) {
                const decl = s.localMember(ordinal, try p.declName(ref)) catch |err| switch (err) {
                    error.MissingMember => null,
                    else => return err,
                };
                if (decl) |member| {
                    const local = try s.localConstant(ordinal, member, 0);
                    if (local != .type_value) return error.TypeMismatch;
                    if (local.type_value != .vector) return .{ .scalar = .{ .integer = try local.type_value.integer() } };
                    const v = local.type_value.vector;
                    if (passing.* != .value or !v.lane.child().is(.u8_type)) return error.UnsupportedVectorValue;
                    params.vectors[index] = try maskWidth(v.len);
                    // Expansion forwards a snapshot address or splat operand, never a vector ABI slot.
                    return .{ .scalar = .{ .integer = usize_type } };
                }
            }
        }
        const value = params.signatureType(ref) catch |err| switch (err) {
            // A bare import or file-level @This() names the file record itself.
            // Track its layout just as for a pointer to the same record.
            error.ExpectedFunction => {
                const record = try params.fileRecord(ref, .value) orelse return err;
                // A parameter needs a snapshot of every field, unlike a result slot.
                for (record.fields) |field| if (field.ty == .layout_only) return error.UnsupportedSignature;
                return .{ .record = record };
            },
            else => return err,
        };
        const int = switch (value) {
            .minimal => blk: {
                passing.* = .minimal;
                break :blk usize_type;
            },
            .record => |record| return .{ .record = record },
            .integer => |ty| ty,
            .slice => |info| blk: {
                passing.* = info.passing();
                break :blk info.child;
            },
            .packed_type => |ty| blk: {
                params.records[index] = ty;
                break :blk ty.carrier;
            },
            .union_type => |fields| blk: {
                const arg = try params.sema.arena.create(UnionArg);
                arg.* = .{ .fields = fields };
                params.unions[index] = arg;
                break :blk usize_type;
            },
            .enum_type => |ty| blk: {
                params.enums[index] = ty;
                break :blk try ty.runtimeTag();
            },
        };
        return .{ .scalar = .{ .integer = int } };
    }
};

const PackedType = struct { def: TypeDefinition, carrier: Int };
const NamedType = union(enum) { integer: Int, slice: pointer.Info, enum_type: *const Enum, union_type: *const switch_cases.UnionFields, packed_type: PackedType, record: *const Program.Record, minimal };

fn sliceAlias(p: *const Program, ref: Inst.Ref) !?pointer.Info {
    const ty = try pointer.decode(&p.zir, ref) orelse return null;
    if (!ty.passing.isSlice()) return null;
    const info = try pointer.Info.fromPassing(try Program.intType(ty.elem), ty.passing, null);
    return info;
}

fn namedType(s: *Sema, owner: *const Files.File, target: Inst.Ref, call: ?*std.ArrayList(Files.Namespace)) !NamedType {
    var fields: [names.max_fields][]const u8 = undefined;
    return s.resolveType(owner, try names.read(&owner.program.zir, target, null, &fields), call);
}

const SetWalk = struct {
    sema: *Sema,
    reached: std.ArrayList(Files.Namespace) = .empty,

    fn path(p: *const Program, body: []const Inst.Index, ref: Inst.Ref, fields: [][]const u8) !names.Path {
        if (body.len == 0 or body[body.len - 1].toRef() != ref) return error.UnsupportedSignature;
        for (body) |step| switch (p.tag(step)) {
            .decl_val, .decl_ref, .import, .ref, .field_ptr, .field_ptr_load => {},
            else => return error.UnsupportedSignature,
        };
        return names.read(&p.zir, ref, null, fields) catch return error.UnsupportedSignature;
    }

    // AstGen wraps each named operand of a type-level merge in a comptime
    // block. Resolve the argument in the caller and other names in the helper.
    fn apply(w: *SetWalk, builder: *Program.SetBuilder, owner: *const Files.File, target: names.Path, argument: names.Path) !void {
        const s = w.sema;
        var origin: Files.Origin = .empty;
        const bound = try s.files.bind(.call, s.arena, owner, target, &w.reached, &origin);
        if (bound.member != null or bound.factory_method != null or bound.receiver != null) return error.UnsupportedSignature;
        const p = &bound.file.program;
        const decl = p.decls.values()[bound.index];
        if (decl.linkage != .normal) return error.UnsupportedSignature;
        const func = (try p.result(decl.value_body.?)).toIndex() orelse return error.UnsupportedSignature;
        var params: [1]Program.generic.Parameter = undefined;
        try Program.generic.typeParameters(p.zir, func, &params);
        const body = p.zir.getFnInfo(func).body;
        if (body.len < 4 or p.tag(body[body.len - 1]) != .ret_node or
            p.data(body[body.len - 1]).un_node.operand != body[body.len - 4].toRef() or
            p.tag(body[body.len - 4]) != .merge_error_sets or p.tag(body[body.len - 3]) != .restore_err_ret_index_unconditional or
            p.tag(body[body.len - 2]) != .dbg_stmt) return error.UnsupportedSignature;
        for (body[0 .. body.len - 3]) |i| switch (p.tag(i)) {
            .dbg_stmt => {},
            .ref => if (p.data(i).un_tok.operand != params[0].inst.toRef()) return error.UnsupportedSignature,
            .error_set_decl => try builder.add((try Program.ErrorSet.literal(p, i)).members),
            .merge_error_sets => {
                const bin = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data;
                for ([_]Inst.Ref{ bin.lhs, bin.rhs }) |operand| switch (p.tag(operand.toIndex() orelse return error.UnsupportedSignature)) {
                    .merge_error_sets, .error_set_decl, .block_comptime => {},
                    else => return error.UnsupportedSignature,
                };
            },
            .block_comptime => {
                const block = p.zir.extraData(Inst.BlockComptime, p.data(i).pl_node.payload_index);
                const steps = p.zir.bodySlice(block.end, block.data.body_len);
                const ref = try Program.generic.operand(p.zir, i, steps[steps.len - 1]);
                var fields: [names.max_fields][]const u8 = undefined;
                if (steps.len == 1 and ref == params[0].inst.toRef()) {
                    try w.visit(builder, &owner.program, argument);
                } else if (steps.len == 2 and p.tag(steps[0]) == .field_ptr_load and ref == steps[0].toRef()) {
                    const field = p.zir.extraData(Inst.Field, p.data(steps[0]).pl_node.payload_index).data;
                    const base = field.lhs.toIndex() orelse return error.UnsupportedSignature;
                    if (p.tag(base) != .ref or p.data(base).un_tok.operand != params[0].inst.toRef() or argument.fields.len == fields.len) return error.UnsupportedSignature;
                    @memcpy(fields[0..argument.fields.len], argument.fields);
                    fields[argument.fields.len] = p.zir.nullTerminatedString(field.field_name_start);
                    const projection: names.Path = .init(argument.start, fields[0 .. argument.fields.len + 1]);
                    const member = try s.files.bind(.scalar, s.arena, owner, projection, &w.reached, &origin);
                    if (member.file != bound.file and !member.decl.is_pub) return error.PrivateFunction;
                    try builder.visit(&member.file.program, member.decl, member.owner, w);
                } else {
                    try w.visit(builder, p, try path(p, steps[0 .. steps.len - 1], ref, &fields));
                }
            },
            else => return error.UnsupportedSignature,
        };
    }

    pub fn visit(w: *SetWalk, builder: *Program.SetBuilder, p: *const Program, target: names.Path) !void {
        const s = w.sema;
        const file = s.files.by_path.get(p.file_path).?;
        var origin: Files.Origin = .empty;
        const bound = try s.files.bind(.scalar, s.arena, file, target, &w.reached, &origin);
        try builder.visit(&bound.file.program, bound.decl, bound.owner, w);
    }
};

// Calls rebind their signatures. A leaf must replay the path itself, including
// every namespace reached through aliases, even when membership is unchanged.
fn importSet(s: *Sema, owner: *const Files.File, target: names.Path, argument: ?names.Path, order: u32, call: ?*std.ArrayList(Files.Namespace)) !Program.ErrorSet {
    var walk: SetWalk = .{ .sema = s };
    var builder: Program.SetBuilder = .empty;
    if (argument) |arg| try walk.apply(&builder, owner, target, arg) else try walk.visit(&builder, &owner.program, target);
    const set = try builder.finish(s.symbols);
    if (call) |reached| {
        try reached.appendSlice(s.arena, walk.reached.items);
    } else {
        try s.imports.append(s.arena, .{
            .read = .{ .target = try target.clone(s.arena), .order = order, .query = .{ .error_set = .{ .set = set, .argument = if (argument) |arg| try arg.clone(s.arena) else null } }, .result = true },
            .reached = walk.reached.items,
        });
    }
    return set;
}

fn resolveType(s: *Sema, owner: *const Files.File, target: names.Path, call: ?*std.ArrayList(Files.Namespace)) !NamedType {
    var reached: std.ArrayList(Files.Namespace) = .empty;
    const def = try s.typeDefinition(owner, target, &reached);
    if (def.extended()) |i| {
        const opcode = def.file.program.data(i).extended.opcode;
        if (opcode == .this) return error.ExpectedFunction;
        if (opcode == .struct_decl) {
            if (def.file.program.zir.getStructDecl(i).layout != .@"packed") {
                const ty: NamedType = if (s.files.checkMinimal(s.arena, def.file, def.ref, &reached))
                    .minimal
                else |err| switch (err) {
                    error.UnsupportedEntry => .{ .record = try def.file.program.recordType(i) orelse return error.UnsupportedDeclaration },
                    else => return err,
                };
                // Replay rebinds the call's namespaces and compares the full
                // record parameter. The defining body still needs its own visit.
                if (call) |ns| try ns.appendSlice(s.arena, reached.items) else try s.visit(reached.items);
                return ty;
            }
            var walk: ScalarWalk = .{ .reached = reached };
            return .{ .packed_type = try s.packedType(def, &walk) };
        }
        if (opcode != .enum_decl) return error.UnsupportedSignature;
        // A carrier alone cannot replay nominal identity or a chosen tag.
        try s.visit(reached.items);
        return .{ .enum_type = try s.fileEnum(def.file, i, def.enum_name) };
    }
    const slice = try sliceAlias(&def.file.program, def.ref);
    const ty: NamedType = if (slice) |info| .{ .slice = info } else .{ .integer = try Program.intType(def.ref) };
    // Call replay resolves the signature again. The function body
    // itself depends on the type just like any other scalar read.
    if (call) |namespaces| {
        try namespaces.appendSlice(s.arena, reached.items);
    } else {
        try s.scalars.append(s.arena, .{
            .read = .{ .target = try target.clone(s.arena), .order = s.next_order, .value = .{ .type_value = if (slice) |info| .{ .pointer = info } else .{ .ref = def.ref } } },
            .reached = reached.items,
        });
        s.next_order += 1;
    }
    return ty;
}

const TypeDefinition = struct {
    file: *const Files.File,
    ref: Inst.Ref,
    enum_name: ?[]const u8 = null,

    fn extended(def: TypeDefinition) ?Inst.Index {
        const i = def.ref.toIndex() orelse return null;
        return if (def.file.program.tag(i) == .extended) i else null;
    }
};

fn typeDefinition(s: *Sema, owner: *const Files.File, target: names.Path, reached: *std.ArrayList(Files.Namespace)) !TypeDefinition {
    var path = target;
    var fields: [names.max_fields][]const u8 = undefined;
    var file = owner;
    for (0..64) |_| {
        var origin: Files.Origin = .empty;
        const bound = try s.files.bind(.scalar, s.arena, file, path, reached, &origin);
        file = bound.file;
        const parent = if (bound.index == null) reached.items[reached.items.len - 1] else null;
        const decl = if (parent) |ns| try file.program.nestedAlias(.local, file.program.zir.typeDecls(ns.container), bound.decl, s.files.abi) else bound.decl;
        if (decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null) return error.UnsupportedSignature;
        const body = try s.files.selectedBody(&file.program, decl.value_body orelse return error.UnsupportedSignature);
        const ref = try file.program.result(body);
        if (ref.toIndex() == null and body.len == 1) return .{ .file = file, .ref = ref };
        if (body.len == 2 and body[0].toRef() == ref and (file.program.tag(body[0]) == .extended or file.program.tag(body[0]) == .ptr_type)) {
            var def: TypeDefinition = .{ .file = file, .ref = ref };
            if (def.extended() != null and file.program.data(body[0]).extended.opcode == .enum_decl) {
                const name = file.program.zir.nullTerminatedString(decl.name);
                def.enum_name = if (parent) |ns| try s.arena.print("{s}:{s}", .{ ns.name.?, name }) else name;
            }
            return def;
        }
        for (body[0 .. body.len - 1]) |inst| switch (file.program.tag(inst)) {
            .import, .decl_val, .decl_ref, .ref, .field_ptr, .field_ptr_load => {},
            else => return error.UnsupportedSignature,
        };
        path = try names.read(&file.program.zir, ref, null, &fields);
    }
    return error.ExpressionTooDeep;
}

fn enumBody(s: *Sema, key: Enum.Key, enum_name: ?[]const u8, body: []const Inst.Index) anyerror!Comptime.Value {
    const file = key.file;
    const p = &file.program;
    // The break identifies the tag type or field's source baseline. Only evaluate a
    // scalar body, so no preceding statement can be silently skipped.
    if (s.replaying) return error.UnsupportedExpression;
    _ = try p.scalarBody(body);
    var owner = if (enum_name) |name| blk: {
        const root = if (std.mem.cutScalar(u8, name, ':')) |parts| parts[0] else name;
        var decl = file.declaration(p.decls.getIndex(root) orelse return error.UnsupportedEnum);
        decl.symbol = try s.symbols.print("{s}:{s}", .{ file.path, name });
        break :blk decl;
    } else if (file == s.file) s.caller else return error.UnsupportedEnum;
    owner.enclosing = .{ .owner = key.index, .prefix = owner.symbol, .source = null, .factory = null };
    return s.evaluate(owner, body[body.len - 1], p.zir.getEnumDecl(key.index).src_node);
}

fn enumNumber(s: *Sema, ty: *const Enum, body: []const Inst.Index) anyerror!i128 {
    const p = &ty.key.file.program;
    const literal = enum_decl.result(&p.zir, body) catch null;
    if (literal) |ref| return p.integer(ref);
    const value = try s.enumBody(ty.key, ty.name, body);
    return switch (value.result) {
        .literal => |n| if (n == .small) std.math.cast(i128, n.small) orelse error.OutOfRange else error.OutOfRange,
        .word => |word| if (word == .scalar and word.scalar == .integer) decode(word.scalar.integer, value.bits) else error.TypeMismatch,
        else => error.TypeMismatch,
    };
}

fn fileEnum(s: *Sema, file: *const Files.File, i: Inst.Index, name: ?[]const u8) !*const Enum {
    const key: Enum.Key = .{ .file = file, .index = i };
    // findLocal can borrow a qualified tag's type from the enclosing
    // lowering. The callee's signature must see that same identity.
    var scope: ?*const Sema = s;
    while (scope) |frame| : (scope = frame.outer) {
        if (frame.resolved_enums.get(key)) |ty| return ty;
    }
    const p = &file.program;
    var decl = try enum_decl.read(&p.zir, i);
    const count: u32 = @intCast(decl.fields.names.len);
    const backing: ?Int = if (decl.tag_body) |body| tag: {
        const ref = enum_decl.result(&p.zir, body) catch {
            const value = try s.enumBody(key, name, body);
            if (value.result != .type_value) return error.TypeMismatch;
            break :tag try value.result.type_value.integer();
        };
        if (ref.toIndex()) |index| {
            if (p.tag(index) != .int_type) return error.UnsupportedEnum;
            const t = p.data(index).int_type;
            if (t.bit_count > 64 or t.bit_count == 0) return error.UnsupportedEnum;
            break :tag try Int.init(t.signedness, t.bit_count);
        }
        break :tag s.castType(p.typeValue(ref), null) catch return error.UnsupportedEnum;
    } else null;
    var tags = enum_tags.Assignment.init(backing, count);
    const ty = try s.arena.create(Enum);
    ty.* = .{ .key = key, .name = name, .tag = tags.tag, .nonexhaustive = decl.nonexhaustive, .fields = .empty };
    try ty.fields.ensureTotalCapacity(s.arena, count);
    while (decl.fields.next()) |field| {
        const explicit = if (field.value_body) |body| try s.enumNumber(ty, body) else null;
        const n = tags.assign(explicit) catch |err| {
            s.report(file, decl.fieldSpan(&p.tree, field.idx), .{ .out_of_range = .{ .value = explicit.?, .bits = ty.tag.bits(), .signed = ty.tag.signedness() == .signed } });
            return err;
        };
        // AstGen rejects duplicate decoded member names, including quoted ones.
        ty.fields.putAssumeCapacityNoClobber(p.zir.nullTerminatedString(field.name), n);
    }
    const values = ty.fields.values();
    if (try tags.finish(s.arena, values, ty.nonexhaustive)) |problem| switch (problem) {
        .overflow => |index| {
            var buf: [2]Ast.Node.Index = undefined;
            const arg = p.tree.fullContainerDecl(&buf, decl.node).?.ast.arg.unwrap().?;
            s.report(file, decl.fieldSpan(&p.tree, index), .{ .lowering = try s.arena.print("enum tag value '{d}' too large for type '{s}'", .{ values[index], p.tree.getNodeSource(arg) }) });
            return error.OutOfRange;
        },
        .duplicate => |index| {
            s.report(file, decl.fieldSpan(&p.tree, index), .{ .lowering = try s.arena.print("enum tag value '{d}' for field '{s}' already taken", .{ values[index], ty.fields.keys()[index] }) });
            return error.DuplicateEnumTag;
        },
        .no_holes => {
            s.report(file, p.tree.nodeToSpan(decl.node), .{ .lowering = "non-exhaustive enum specifies every value" });
            return error.InvalidEnumTag;
        },
    };
    try s.resolved_enums.put(s.arena, key, ty);
    return ty;
}

// Resolve simple sibling and file aliases without building an aggregate
// layout. A file alias must still invalidate the consuming function.
fn unionPayloadType(s: *Sema, owner: Inst.Index, ref: Inst.Ref) !Inst.Ref {
    const p = &s.file.program;
    var ty = ref;
    var ns: ?names.Container = .{ .owner = owner, .scope = .local };
    for (0..64) |_| {
        const i = ty.toIndex() orelse return if (@backingInt(ty) <= @backingInt(Inst.Ref.empty_tuple_type)) ty else error.UnsupportedUnionType;
        switch (p.tag(i)) {
            .int_type, .ptr_type, .array_type => return ty,
            .extended => return switch (p.data(i).extended.opcode) {
                .enum_decl, .struct_decl, .union_decl => ty,
                else => error.UnsupportedUnionType,
            },
            .decl_val => {},
            else => return error.UnsupportedUnionType,
        }
        const name = try p.declName(ty);
        const decl = switch (try names.lookup(&p.zir, &p.decls, ns, name)) {
            .missing => return error.MissingMember,
            .sibling => |index| p.zir.getDeclaration(index),
            .file => |index| blk: {
                ns = null;
                try s.reads.append(s.arena, .declSource(p, index));
                break :blk p.decls.values()[index];
            },
        };
        try p.checkDecl(decl);
        if (decl.kind != .@"const" or decl.type_body != null or decl.linkage != .normal) return error.UnsupportedUnionType;
        try s.checkConstantError(s.file, decl);
        const body = decl.value_body orelse return error.UnsupportedUnionType;
        ty = try p.result(body);
        if (body.len != 1 and (body.len != 2 or ty != body[0].toRef())) return error.UnsupportedUnionType;
    }
    return error.ExpressionTooDeep;
}

// Field indices identify alternatives within this declaration, never ABI tags.
fn unionType(s: *Sema, i: Inst.Index) !Local {
    const p = &s.file.program;
    var decl = try union_decl.read(&p.zir, i);
    if (decl.tag != .inferred) return error.UnsupportedUnionTag;
    const fields = try s.arena.create(switch_cases.UnionFields);
    fields.* = .empty;
    while (try decl.next()) |field| {
        // A known tag needs storage only for the active payload. Keep the
        // remaining type refs for name matching, not as a runtime layout.
        if (fields.contains(field.name)) return error.DuplicateName;
        if (field.value != null) return error.UnsupportedUnionTag;
        try fields.putNoClobber(s.arena, field.name, try s.unionPayloadType(i, field.payload));
    }
    return .{ .union_type = fields };
}

fn localUnion(s: *Sema, ty: Inst.Ref) !?*const switch_cases.UnionFields {
    const ref = Program.generic.castTarget(s.file.program.zir, ty) catch return null;
    const local = s.locals.get(ref) orelse try s.rootContainer(s.file.program.declName(ref) catch return null) orelse return null;
    return if (local == .union_type) local.union_type else null;
}

fn checkVoidPayload(s: *Sema, operand: Inst.Ref) !void {
    if (operand == .void_value) return;
    const p = &s.file.program;
    const block = operand.toIndex() orelse return error.TypeMismatch;
    if (p.tag(block) != .block) return error.TypeMismatch;
    const body = p.blockBody(block);
    if (body.len != 1 or try p.voidTarget(body[0]) != block) return error.UnsupportedBody;
}

fn unionArgument(s: *Sema, call: Inst.Index, ref: Inst.Ref, fields: *const switch_cases.UnionFields, depth: u32, ordinary: bool) !Local {
    var value = if (try s.argumentFields(call, ref)) |items|
        try s.unionInit(fields, items, depth)
    else
        try s.enumArgument(call, ref, depth, null);
    if (value == .enum_literal) {
        if ((fields.get(value.enum_literal) orelse return error.MissingMember) != .void_type) return error.TypeMismatch;
        return s.unionInit(fields, &.{.{ .name = value.enum_literal, .operand = .void_value }}, depth);
    }
    if (value != .union_value or value.union_value.fields != fields) return error.TypeMismatch;
    // Hide constant payloads from an ordinary runtime callee without
    // changing the caller's binding, including for nested initializers.
    if (ordinary) {
        var leaf = &value;
        while (leaf.* == .union_value) {
            const copy = try s.arena.create(Local);
            copy.* = leaf.union_value.payload.*;
            leaf.union_value.payload = copy;
            leaf = copy;
        }
        if (leaf.* != .void_value) {
            const ty, const input = try s.localWord(leaf.*);
            leaf.* = .typed(ty, try s.runtimeValue(input));
        }
    }
    return value;
}

fn unionInit(s: *Sema, fields: *const switch_cases.UnionFields, items: []const aggregate.InitField, depth: u32) !Local {
    if (depth >= 64) return error.ExpressionTooDeep;
    if (items.len != 1) return error.TypeMismatch;
    const active = fields.getIndex(items[0].name) orelse return error.MissingMember;
    const ty = fields.values()[active];
    const payload = try s.arena.create(Local);
    const p = &s.file.program;
    const operand = items[0].operand;
    const index = ty.toIndex();
    if (ty == .void_type) {
        try s.checkVoidPayload(operand);
        payload.* = .void_value;
    } else if (ty == .type_type) {
        payload.* = .{ .type_value = literalType(p, operand) orelse return error.UnsupportedUnionType };
    } else if (index != null and p.tag(index.?) == .extended and p.data(index.?).extended.opcode == .union_decl) {
        const literal = try s.readStruct(p, operand.toIndex() orelse return error.TypeMismatch);
        if (p.tag(literal.ty.toIndex() orelse return error.TypeMismatch) != .struct_init_field_type) return error.TypeMismatch;
        const nested = try s.unionType(index.?);
        payload.* = try s.unionInit(nested.union_type, literal.fields, depth + 1);
    } else {
        const scalar = p.typeValue(ty).scalar() catch return error.UnsupportedUnionType;
        payload.* = .typed(scalar, try s.scalarValue(scalar, operand, depth + 1));
    }
    return .{ .union_value = .{ .fields = fields, .active = active, .payload = payload } };
}

fn rootContainer(s: *Sema, name: []const u8) anyerror!?Local {
    const p = &s.file.program;
    // Record at most one entry per declaration. Publish reads and bindings
    // only if the chain actually ends at an enum or tagged union.
    var aliases: std.array_hash_map.Auto(usize, Inst.Ref) = .empty;
    var current = name;
    const ty = while (true) {
        const index = p.decls.getIndex(current) orelse return null;
        const decl = p.decls.values()[index];
        if (decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null) return null;
        const init_body = decl.value_body orelse return null;
        const body = s.files.selectedBody(p, init_body) catch return null;
        if (body.len != 2 or (p.result(body) catch return null) != body[0].toRef()) return null;
        const i = body[0];
        if (body.ptr != init_body.ptr) {
            if (p.tag(i) != .extended or p.data(i).extended.opcode != .enum_decl) return null;
            // The declaration source alone cannot replay the selector's aliases.
            try s.visit(&.{});
        }
        if (try s.findLocal(i.toRef())) |local| {
            if (local != .enum_type and local != .union_type) return null;
            break local;
        }
        switch (p.tag(i)) {
            .extended => {
                const ty: Local = switch (p.data(i).extended.opcode) {
                    .enum_decl => .{ .enum_type = try s.fileEnum(s.file, i, current) },
                    .union_decl => try s.unionType(i),
                    else => return null,
                };
                try s.bindRootContainer(index, i.toRef(), ty);
                break ty;
            },
            .decl_val => {
                if ((try aliases.fetchPut(s.arena, index, i.toRef())) != null) {
                    const init_node = p.tree.fullVarDecl(decl.src_node).?.ast.init_node.unwrap().?;
                    s.report(s.file, p.tree.nodeToSpan(init_node), .constant_depth);
                    return error.ExpressionTooDeep;
                }
                current = try p.declName(i.toRef());
            },
            else => return null,
        }
    };
    for (aliases.keys(), aliases.values()) |index, ref| try s.bindRootContainer(index, ref, ty);
    return ty;
}

fn bindRootContainer(s: *Sema, index: usize, ref: Inst.Ref, ty: Local) !void {
    const p = &s.file.program;
    try p.checkDecl(p.decls.values()[index]);
    try s.reads.append(s.arena, .declSource(p, index));
    try s.locals.put(s.arena, ref, ty);
}

fn enumTarget(s: *Sema, target: Inst.Ref) !?*const Enum {
    const p = &s.file.program;
    const ref = Program.generic.castTarget(p.zir, target) catch return null;
    if (s.argument_enum) |arg| if (ref == arg.call) return arg.ty;
    if (ref.toIndex()) |i| if (p.tag(i) == .ret_type) return s.return_enum;
    if (ref.toIndex()) |i| if (p.tag(i) == .elem_type) {
        const ptr = s.resultLocationPtr(i) catch return null;
        if (s.variables.get(ptr)) |v| return v.enum_type;
    };
    if (ref.toIndex()) |i| if (isTypeQuery(p, i)) try s.bindLocal(ref);
    if (try s.findLocal(ref)) |local| return if (local == .enum_type) local.enum_type else null;
    if (ref.toIndex()) |i| if (p.tag(i) == .field_ptr_load)
        return s.namedEnum(try s.importPath(ref) orelse return null, false);
    // A qualified tag such as linux.E.BADF shares the result's declaration.
    // Probe only the owner: ordinary namespace fields still use rootLocal.
    if (ref.toIndex()) |i| if (p.tag(i) == .field_ptr) {
        var fields: [names.max_fields][]const u8 = undefined;
        const path = names.read(&p.zir, ref, null, &fields) catch return null;
        return s.namedEnum(path, true);
    };
    const name = p.declName(ref) catch return null;
    return try s.rootEnum(name) orelse s.namedEnum(.decl(name), true);
}

fn namedEnum(s: *Sema, path: names.Path, probe: bool) !?*const Enum {
    var reached: std.ArrayList(Files.Namespace) = .empty;
    const def = s.typeDefinition(s.file, path, &reached) catch |err| {
        if (probe and err != error.OutOfMemory) return null;
        return err;
    };
    const index = def.extended() orelse return null;
    if (def.file.program.data(index).extended.opcode != .enum_decl) return null;
    try s.visit(reached.items);
    return s.fileEnum(def.file, index, def.enum_name);
}

fn rootEnum(s: *Sema, name: []const u8) !?*const Enum {
    const ty = try s.rootContainer(name) orelse return null;
    return if (ty == .enum_type) ty.enum_type else null;
}

fn fromBackingInt(s: *Sema, i: Inst.Index, depth: u32) !Local {
    const p = &s.file.program;
    const cast = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data;
    const ty = try s.enumTarget(cast.lhs) orelse return error.UnsupportedEnum;
    const tag = try ty.runtimeTag();
    const ref = try s.coerce(try s.expression(cast.rhs, depth + 1, tag), tag);
    const known = s.knownInt(Operand.typed(tag, ref));
    const ranges: []const switch_cases.Range = switch (enum_tags.validity(tag, ty.fields.values(), ty.nonexhaustive, known)) {
        .accept => &.{},
        .reject => {
            try s.enumDiagnostic(i, "enum has no tag with value '{d}'", .{known.?});
            return error.InvalidEnumTag;
        },
        .interval => |r| &.{.{ .first = r.first, .last = r.last }},
        .sparse => |tags| blk: {
            if (tags.len > 63 - depth) return error.ExpressionTooDeep;
            const sparse = try s.arena.alloc(switch_cases.Range, tags.len);
            for (tags, sparse) |n, *range| range.* = .{ .first = n, .last = n };
            break :blk sparse;
        },
    };
    if (ranges.len != 0) {
        const width = Program.storageWidth(tag);
        const carrier = if (tag.signedness() == .signed) width.signedInteger() else width.integer();
        const split = try s.switchBranch(.{ .ty = carrier, .ref = ref }, ranges);
        s.invertBranch(split);
        try s.endTrap();
        try s.beginElse(split);
    }
    return .{ .enum_value = .{ .ty = ty, .ref = ref } };
}

fn enumDiagnostic(s: *Sema, site: anytype, comptime fmt: []const u8, args: anytype) !void {
    const p = &s.file.program;
    const node = if (@TypeOf(site) == Ast.Node.Index) site else p.data(site).pl_node.src_node.toAbsolute(s.baseline);
    s.report(s.file, p.tree.nodeToSpan(node), .{ .lowering = try s.arena.print(fmt, args) });
}

fn enumValue(s: *Sema, site: anytype, ty: *const Enum, value: Local) !Local {
    switch (value) {
        .enum_literal => |name| {
            const n = ty.fields.get(name) orelse {
                try s.enumDiagnostic(site, "enum has no member named '{s}'", .{name});
                return error.MissingMember;
            };
            return .{ .enum_value = .{ .ty = ty, .ref = try s.add(try s.constant(n, try ty.runtimeTag())) } };
        },
        .enum_value => |v| {
            if (v.ty == ty) return value;
            try s.enumDiagnostic(site, "incompatible enum types from distinct declarations", .{});
        },
        else => try s.enumDiagnostic(site, "expected enum value", .{}),
    }
    return error.TypeMismatch;
}

fn optionalEnumTarget(s: *Sema, target: Inst.Ref) !?*const Enum {
    const p = &s.file.program;
    const i = target.toIndex() orelse return null;
    if (p.tag(i) != .optional_type) return null;
    return s.enumTarget(p.data(i).un_node.operand);
}

fn optionalEnum(s: *Sema, site: anytype, ty: *const Enum, value: ?Local) !Local {
    if (Program.storageWidth(try ty.runtimeTag()) == .qword) return error.UnsupportedEnum;
    if (value) |v| if (v == .optional_enum) {
        if (v.optional_enum.ty == ty) return v;
        try s.enumDiagnostic(site, "incompatible enum types from distinct declarations", .{});
        return error.TypeMismatch;
    };
    const ref = if (value) |v| try s.packPayload((try s.enumValue(site, ty, v)).enum_value.ref) else try s.coerce(.{ .literal = 1 }, usize_type);
    return .{ .optional_enum = .{ .ty = ty, .ref = ref } };
}

fn shiftCount(s: *Sema, ty: Int, ref: Inst.Ref, depth: u32) anyerror!ir.Ref {
    const t = ty.shiftCount();
    const count = try s.coerce(try s.expression(ref, depth, t), t);
    if (!std.math.isPowerOfTwo(ty.bits())) {
        if (s.knownInt(.typed(t, count))) |n| {
            if (n >= ty.bits()) return error.OutOfRange;
        } else {
            const amount = try s.coerce(.typed(t, count), usize_type);
            try s.checkBound(amount, .lt, try s.add(try s.constant(ty.bits(), usize_type)));
        }
    }
    return count;
}

fn bindWide(s: *Sema, ref: Inst.Ref, value: Wide) !void {
    const ptr = try s.stackSpace(.{ .size = 16, .alignment = 8 });
    try s.storePair(ptr, 0, value.lo, value.hi);
    try s.locals.put(s.arena, ref, .{ .integer_slot = .{ .ptr = ptr, .ty = value.ty } });
}

fn loadWide(s: *Sema, ptr: ir.Ref, ty: Int) !Local {
    return .{ .wide = .{
        .ty = ty,
        .lo = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = ptr, .offset = 0 } } }),
        .hi = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = ptr, .offset = 8 } } }),
    } };
}

fn wideOperand(s: *Sema, value: Local, ty: Int) !Wide {
    if (value == .wide) {
        if (value.wide.ty != ty) return error.TypeMismatch;
        return value.wide;
    }
    const operand: Operand = switch (value) {
        .integer => |v| v,
        .wide_int => |v| .{ .literal = v.number },
        .spill => return error.OutOfRange,
        else => return error.TypeMismatch,
    };
    if (s.knownInt(operand)) |n| {
        try s.checkRange(n, ty);
        const mask = std.math.maxInt(u64);
        return .{ .ty = ty, .lo = try s.add(try s.constant(n & mask, usize_type)), .hi = try s.add(try s.constant((n >> 64) & mask, usize_type)) };
    }
    if (ty.signedness() == .signed and operand.value.ty.signedness() == .signed) {
        const lo = try s.coerce(operand, .isize);
        return .{ .ty = ty, .lo = lo, .hi = try s.shiftWord(lo, .right_signed, .{ .literal = 63 }) };
    }
    return .{ .ty = ty, .lo = try s.coerce(operand, usize_type), .hi = try s.add(try s.constant(0, usize_type)) };
}

fn wordOp(s: *Sema, op: ir.Op, a: ir.Ref, b: ir.Ref) !ir.Ref {
    return (try s.binaryRefs(op, usize_type, a, b, null, null)).value.ref;
}

fn wordWithFlag(s: *Sema, op: ir.Op, sign: std.lang.Signedness, a: ir.Ref, b: ir.Ref) !struct { ir.Ref, ir.Ref } {
    var flag: ir.Ref = undefined;
    const result = try s.binaryRefs(op, if (sign == .signed) .isize else usize_type, a, b, &flag, null);
    return .{ result.value.ref, try s.coerce(.typed(byte, flag), usize_type) };
}

fn wideArithmetic(s: *Sema, tag: Inst.Tag, a: Wide, b: Wide) !Wide {
    const op: ir.Op = switch (tag) {
        .add, .addwrap, .add_sat => .add_wrap,
        .sub, .subwrap, .sub_sat => .sub_wrap,
        .mul, .mulwrap, .mul_sat => return s.wideProduct(a, b, tag),
        inline .bit_and, .bit_or, .xor => |bitwise| {
            const op = @field(ir.Op, @tagName(bitwise));
            return .{ .ty = a.ty, .lo = try s.wordOp(op, a.lo, b.lo), .hi = try s.wordOp(op, a.hi, b.hi) };
        },
        .div => return error.UnsupportedExpression,
        else => unreachable,
    };
    const lo, const carry = try s.wordWithFlag(op, .unsigned, a.lo, b.lo);
    if (tag == .addwrap or tag == .subwrap) return s.maskPair(a.ty, lo, try s.wordOp(op, try s.wordOp(op, a.hi, b.hi), carry));

    // A carry can undo a signed overflow of the high word (e.g. min - 1
    // followed by +1). Unsigned carry or borrow can only go one way.
    const sign = a.ty.signedness();
    const upper, const first = try s.wordWithFlag(op, sign, a.hi, b.hi);
    const hi, const second = try s.wordWithFlag(op, sign, upper, carry);
    const overflow = try s.wordOp(if (sign == .signed) .xor else .bit_or, first, second);
    const negative = if (sign == .signed and (tag == .add_sat or tag == .sub_sat)) try s.shiftWord(a.hi, .right_signed, .{ .literal = 63 }) else null;
    return s.finishPair(.{ .ty = a.ty, .lo = lo, .hi = hi }, overflow, negative, tag);
}

// Conditional two's complement: (x ^ mask) - mask, where mask is 0 or -1.
fn applySign(s: *Sema, x: Wide, mask: ir.Ref) !Wide {
    const lo, const borrow = try s.wordWithFlag(.sub_wrap, .unsigned, try s.wordOp(.xor, x.lo, mask), mask);
    const top = try s.wordOp(.sub_wrap, try s.wordOp(.xor, x.hi, mask), mask);
    return .{ .ty = x.ty, .lo = lo, .hi = try s.wordOp(.sub_wrap, top, borrow) };
}

fn wideProduct(s: *Sema, lhs: Wide, rhs: Wide, tag: Inst.Tag) !Wide {
    var a = lhs;
    var b = rhs;
    var negative: ?ir.Ref = null;
    if (tag != .mulwrap and a.ty.signedness() == .signed) {
        const left = try s.shiftWord(a.hi, .right_signed, .{ .literal = 63 });
        const right = try s.shiftWord(b.hi, .right_signed, .{ .literal = 63 });
        a = try s.applySign(a, left);
        b = try s.applySign(b, right);
        negative = try s.wordOp(.xor, left, right);
    }
    const lo = try s.wordOp(.mul_wrap, a.lo, b.lo);
    const top = try s.wordOp(.mul_high, a.lo, b.lo);
    if (tag == .mulwrap) {
        const cross = try s.wordOp(.add_wrap, try s.wordOp(.mul_wrap, a.lo, b.hi), try s.wordOp(.mul_wrap, a.hi, b.lo));
        return s.maskPair(a.ty, lo, try s.wordOp(.add_wrap, top, cross));
    }
    // The high-high term starts at bit 128. Saturate it so a nonzero
    // term cannot wrap to zero. All remaining lost bits are carry flags.
    var lost = try s.wordOp(.mul_sat, a.hi, b.hi);
    var hi = top;
    for ([_]ir.Ref{ a.lo, a.hi }, [_]ir.Ref{ b.hi, b.lo }) |x, y| {
        const cross, const high = try s.wordWithFlag(.mul_wrap, .unsigned, x, y);
        const sum, const carry = try s.wordWithFlag(.add_wrap, .unsigned, hi, cross);
        hi = sum;
        lost = try s.wordOp(.bit_or, lost, try s.wordOp(.bit_or, high, carry));
    }
    var product: Wide = .{ .ty = a.ty, .lo = lo, .hi = hi };
    if (negative) |mask| {
        product = try s.applySign(product, mask);
        // Of the magnitudes with bit 127 set, only 2^127 retains that
        // bit when negated, and only a negative result can represent it.
        const allowed = try s.wordOp(.bit_and, mask, product.hi);
        const excess = try s.wordOp(.xor, hi, try s.wordOp(.bit_and, hi, allowed));
        lost = try s.wordOp(.bit_or, lost, try s.shiftWord(excess, .right, .{ .literal = 63 }));
    }
    return s.finishPair(product, lost, negative, tag);
}

fn finishPair(s: *Sema, x: Wide, lost: ir.Ref, negative: ?ir.Ref, tag: Inst.Tag) !Wide {
    const overflow = if (x.ty.bits() == 128) lost else blk: {
        const wrapped = try s.maskPair(x.ty, x.lo, x.hi);
        break :blk try s.wordOp(.bit_or, lost, try s.wordOp(.xor, x.hi, wrapped.hi));
    };
    if (tag == .add or tag == .sub or tag == .mul) {
        if (s.knownInt(.typed(usize_type, overflow))) |bits| {
            if (bits != 0) {
                s.reason = .{ .overflow = .{ .bits = x.ty.bits(), .signed = x.ty.signedness() == .signed } };
                return error.Overflow;
            }
        } else _ = try s.add(.{ .width = .qword, .kind = .{ .check_overflow = overflow } });
        return x;
    }
    const select = try s.nonzeroMask(overflow);
    const max = if (negative == null and tag == .sub_sat) 0 else x.ty.maximum();
    var limit = try s.wideOperand(.{ .integer = .{ .literal = max } }, x.ty);
    if (negative) |sign| {
        limit.lo = try s.wordOp(.xor, sign, limit.lo);
        limit.hi = try s.wordOp(.xor, sign, limit.hi);
    }
    return .{ .ty = x.ty, .lo = try s.selectWord(select, limit.lo, x.lo), .hi = try s.selectWord(select, limit.hi, x.hi) };
}

// For any nonzero word, either x or -x has its top bit set.
fn nonzeroMask(s: *Sema, x: ir.Ref) !ir.Ref {
    const neg = try s.wordOp(.sub_wrap, try s.add(try s.constant(0, usize_type)), x);
    return s.shiftWord(try s.wordOp(.bit_or, x, neg), .right_signed, .{ .literal = 63 });
}

fn selectWord(s: *Sema, mask: ir.Ref, yes: ir.Ref, no: ir.Ref) !ir.Ref {
    return s.wordOp(.xor, no, try s.wordOp(.bit_and, mask, try s.wordOp(.xor, yes, no)));
}

fn shiftWord(s: *Sema, word: ir.Ref, op: ir.Shift, count: Operand) !ir.Ref {
    const input = s.values.items[word].kind;
    if (s.knownInt(count)) |n| {
        if (n == 0) return word;
        if (input == .constant) return s.add(try s.constant(try op.eval(.qword, input.constant, @intCast(n)), usize_type));
    }
    return s.add(.{ .width = .qword, .kind = .{ .shift = .{ .op = op, .operand = word, .count = try s.coerce(count, byte) } } });
}

// Leave the shifted padding intact until saturation has checked it.
fn wideShiftLeft(s: *Sema, lhs: Wide, count: ir.Ref) !Wide {
    const amount: Operand = .typed(byte, count);
    if (s.knownInt(amount)) |bits| {
        if (bits == 0) return lhs;
        const lo = if (bits >= 64) try s.add(try s.constant(0, usize_type)) else try s.shiftWord(lhs.lo, .left, amount);
        const hi = if (bits >= 64)
            try s.shiftWord(lhs.lo, .left, .{ .literal = bits - 64 })
        else
            try s.wordOp(.bit_or, try s.shiftWord(lhs.hi, .left, amount), try s.shiftWord(lhs.lo, .right, .{ .literal = 64 - bits }));
        return .{ .ty = lhs.ty, .lo = lo, .hi = hi };
    }
    const n = try s.binary(.bit_and, byte, amount, .{ .literal = 63 });
    const complement = try s.binary(.xor, byte, n, .{ .literal = 63 });
    // Split the carry shift so even n == 0 never shifts a word by 64.
    const carry = try s.shiftWord(try s.shiftWord(lhs.lo, .right, .{ .literal = 1 }), .right, complement);
    const shifted = try s.shiftWord(lhs.lo, .left, n);
    const upper = try s.wordOp(.bit_or, try s.shiftWord(lhs.hi, .left, n), carry);
    // Bit six selects (upper, shifted) or (shifted, 0).
    const index = try s.shiftWord(try s.coerce(amount, usize_type), .right, .{ .literal = 6 });
    const mask = try s.binary(.sub_wrap, usize_type, .{ .literal = 0 }, .typed(usize_type, index));
    const keep = try s.binary(.xor, usize_type, mask, .{ .literal = std.math.maxInt(u64) });
    const hi = try s.selectWord(mask.value.ref, shifted, upper);
    return .{ .ty = lhs.ty, .lo = try s.wordOp(.bit_and, shifted, keep.value.ref), .hi = hi };
}

fn wideShiftSat(s: *Sema, lhs: Wide, rhs: Local) !Wide {
    const count = switch (rhs) {
        .wide => |v| if (v.ty.signedness() == .unsigned) try s.wordOp(.bit_or, v.lo, try s.nonzeroMask(v.hi)) else return error.TypeMismatch,
        .integer => |n| blk: {
            if (s.knownInt(n)) |k| break :blk try s.add(try s.constant(@min(k, 128), usize_type));
            if (n.value.ty.signedness() != .unsigned) return error.TypeMismatch;
            break :blk try s.coerce(n, usize_type);
        },
        else => return error.TypeMismatch,
    };
    const amount = try s.intCast(.typed(usize_type, count), try Int.init(.unsigned, 7), false);
    const result = try s.wideShiftLeft(lhs, amount);
    const signed = lhs.ty.signedness() == .signed;
    const negative = if (signed) try s.shiftWord(lhs.hi, .right_signed, .{ .literal = 63 }) else null;

    // Reverse the high word's shift. Past one word we must also recover
    // the entire original high word from the result's sign extension.
    const n = try s.binary(.bit_and, byte, .typed(byte, amount), .{ .literal = 63 });
    const restored = try s.shiftWord(result.hi, if (signed) .right_signed else .right, n);
    const fill = if (signed) try s.shiftWord(result.hi, .right_signed, .{ .literal = 63 }) else try s.add(try s.constant(0, usize_type));
    const small = try s.wordOp(.xor, restored, lhs.hi);
    const large = try s.wordOp(.bit_or, try s.wordOp(.xor, restored, lhs.lo), try s.wordOp(.xor, fill, lhs.hi));
    const past_word = try s.nonzeroMask(try s.shiftWord(count, .right, .{ .literal = 6 }));
    const past_pair = try s.nonzeroMask(try s.shiftWord(count, .right, .{ .literal = 7 }));
    const lost = try s.selectWord(past_pair, try s.wordOp(.bit_or, lhs.lo, lhs.hi), try s.selectWord(past_word, large, small));
    return s.finishPair(result, lost, negative, .shl_sat);
}

fn maskPair(s: *Sema, ty: Int, lo: ir.Ref, hi: ir.Ref) !Wide {
    const padding: Operand = .{ .literal = 128 - ty.bits() };
    const top = try s.shiftWord(hi, .left, padding);
    const op: ir.Shift = if (ty.signedness() == .signed) .right_signed else .right;
    return .{ .ty = ty, .lo = lo, .hi = try s.shiftWord(top, op, padding) };
}

fn wideShiftRight(s: *Sema, lhs: Wide, count: ir.Ref) !Wide {
    const signed = lhs.ty.signedness() == .signed;
    const op: ir.Shift = if (signed) .right_signed else .right;
    const n = s.knownInt(.typed(byte, count)) orelse return error.UnsupportedExpression;
    if (n == 0) return lhs;
    if (n >= 64) return .{
        .ty = lhs.ty,
        .lo = try s.shiftWord(lhs.hi, op, .{ .literal = n - 64 }),
        .hi = if (signed) try s.shiftWord(lhs.hi, op, .{ .literal = 63 }) else try s.add(try s.constant(0, usize_type)),
    };
    const lo = try s.shiftWord(lhs.lo, .right, .{ .literal = n });
    const carry = try s.shiftWord(lhs.hi, .left, .{ .literal = 64 - n });
    return .{
        .ty = lhs.ty,
        .lo = try s.wordOp(.bit_or, lo, carry),
        .hi = try s.shiftWord(lhs.hi, op, .{ .literal = n }),
    };
}

// Calls and root reads reveal their type as we lower them. Keep the
// result rather than probing one type and replaying effects for another.
fn infer(s: *Sema, ref: Inst.Ref, depth: u32, expected: ?Program.Scalar) anyerror!Local {
    if (depth >= 64) return error.ExpressionTooDeep;
    if (try s.findLocal(ref)) |local| {
        if (local == .sequence and local.sequence.array and isAddress(&s.file.program, ref.toIndex().?)) return arrayAddress(local.sequence);
        return local;
    }
    errdefer s.expressionFailure(s.file, s.baseline, ref);
    if (ref == .void_value) return .void_value;
    if (ref == .null_value) return .null_value;
    if (ref == .empty_tuple) return .{ .tuple = &.{} };
    const arg_type = if (expected != null and expected.? == .integer) expected.?.integer else null;
    const p = &s.file.program;
    if (literalType(p, ref)) |ty| return .{ .type_value = ty };
    const types: LayoutQuery = .{ .sema = s, .file = s.file };
    if (try types.singlePointerType(ref, depth)) |ty| return .{ .type_value = ty };
    if (try s.pointerType(ref)) |info| return .{ .type_value = .{ .pointer = info } };
    if (ref.toIndex()) |i| if (isTypeQuery(p, i)) return s.typeQuery(i);
    if (ref.toIndex()) |i| if (Extrema.read(p, i)) |op| {
        const value = try s.minMax(op, depth);
        return if (value == .undef) error.Uninitialized else value;
    };
    if (ref.toIndex()) |i| if (FloatBuiltin.read(p, i)) |b| {
        const dest_width = if (b.dest) |dest| try s.floatType(dest, expected) orelse return error.TypeMismatch else null;
        const value = try s.infer(b.operand, depth + 1, if (dest_width) |w| .{ .float = w } else expected);
        if (value != .float and value != .float_literal) return error.TypeMismatch;
        if (dest_width == null and value == .float_literal) return .{ .float_literal = b.op.apply(value.float_literal) };
        const operand = if (dest_width) |w| try s.coerceFloat(value, w) else value.float;
        const input = s.values.items[operand];
        const kind: @TypeOf(input.kind) = if (input.kind == .constant)
            .{ .constant = b.op.bits(input.width, input.kind.constant, true) }
        else
            .{ .float_unary = .{ .op = b.op, .operand = operand } };
        return .{ .float = try s.add(.{ .width = input.width, .kind = kind }) };
    };
    const boolean = if (ref.toIndex()) |i| switch (p.tag(i)) {
        .byte_swap => {
            const arg = p.data(i).un_node.operand;
            const value = try s.infer(arg, depth + 1, null);
            if (value != .wide) return .{ .integer = try s.reverseBits(try s.integerOperand(arg, value), .byte_swap) };
            const input = value.wide;
            if (input.ty.bits() != 128) return error.UnsupportedExpression;
            return .{ .wide = .{
                .ty = input.ty,
                .lo = (try s.reverseBits(.typed(usize_type, input.hi), .byte_swap)).value.ref,
                .hi = (try s.reverseBits(.typed(usize_type, input.lo), .byte_swap)).value.ref,
            } };
        },
        .@"try" => return s.nestedTry(i, depth),
        .reify_int => {
            const bin = p.storeOperands(i);
            const sign = try s.infer(try Program.generic.castTarget(p.zir, bin.lhs), depth + 1, null);
            const signedness = switch (sign) {
                .signedness => |v| v,
                .enum_value => |v| blk: {
                    // @Int requires the language enum, not a structurally similar user enum.
                    const ty = try s.namedEnum(.init(.{ .import = "std" }, &.{ "lang", "Signedness" }), false) orelse return error.TypeMismatch;
                    if (ty != v.ty) return error.TypeMismatch;
                    const tag = s.knownInt(.typed(ty.tag, v.ref)) orelse return error.RuntimeArgument;
                    const index = std.mem.findScalar(i128, ty.fields.values(), @intCast(tag)) orelse return error.InvalidEnumTag;
                    break :blk std.meta.stringToEnum(std.lang.Signedness, ty.fields.keys()[index]) orelse return error.TypeMismatch;
                },
                .enum_literal => |name| std.meta.stringToEnum(std.lang.Signedness, name) orelse return error.TypeMismatch,
                else => return error.TypeMismatch,
            };
            const width = try s.expression(try Program.generic.castTarget(p.zir, bin.rhs), depth + 1, null);
            const bits = std.math.cast(u16, s.knownInt(width) orelse return error.RuntimeArgument) orelse return error.OutOfRange;
            return .{ .type_value = try reifyInt(signedness, bits) };
        },
        .array_type, .array_type_sentinel, .vector_type => return .{ .type_value = try types.sequenceType(i, depth) },
        .float => return .{ .float_literal = p.data(i).float },
        .float128 => return .{ .float_literal = p.zir.extraData(Inst.Float128, p.data(i).pl_node.payload_index).data.get() },
        .bitcast, .float_cast, .float_from_int => |tag| blk: {
            const cast = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data;
            const target = try s.boundType(cast.lhs);
            if (tag == .bitcast and target.isU128()) {
                const seq = try s.byteArray(try s.bitCastInput(cast.rhs, depth + 1), 128);
                return s.loadWide(seq.ptr, target.layout_int);
            }
            if (tag == .bitcast and target == .vector) {
                const v = target.vector;
                if (!v.lane.child().is(.u8_type)) return error.UnsupportedVectorValue;
                const width = try maskWidth(v.len);
                const seq = try s.byteArray(try s.bitCastInput(cast.rhs, depth + 1), @intCast(v.len * 8));
                return s.snapshotVector(seq.ptr, width);
            }
            if (target != .ref) break :blk false;
            const width = try s.floatType(target.ref, expected) orelse break :blk false;
            const value = try s.infer(cast.rhs, depth + 1, null);
            if (tag == .float_from_int) {
                if (value != .integer) return error.TypeMismatch;
                if (s.knownInt(value.integer)) |n| return .{ .float = try s.castFloat(.{ .integer = .{ .literal = n } }, width, true) };
                const input = value.integer.value;
                // Every integer in binary16's finite range fits exactly in f32.
                const result = try s.add(.{ .width = if (width == .word) .dword else width, .kind = .{ .float_from_int = .{ .operand = input.ref, .sign = input.ty.signedness() } } });
                return .{ .float = try s.castFloat(.{ .float = result }, width, true) };
            }
            return .{ .float = if (tag == .bitcast) try s.bitCast(value, @backingInt(width)) else try s.castFloat(value, width, true) };
        },
        .int_big => return s.bigLiteral(i),
        .truncate => blk: {
            const cast = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data;
            const ty = (try s.boundType(cast.lhs)).wordPair() orelse break :blk false;
            const value = try s.infer(cast.rhs, depth + 1, null);
            if (value != .wide or value.wide.ty.bits() < ty.bits() or value.wide.ty.signedness() != ty.signedness()) return error.UnsupportedTruncate;
            return .{ .wide = try s.maskPair(ty, value.wide.lo, value.wide.hi) };
        },
        .shl, .shr, .shl_sat => return s.inferShift(i, depth),
        .negate, .abs => |tag| {
            const value = try s.infer(p.data(i).un_node.operand, depth + 1, null);
            if (tag == .negate) if (literalNumber(value)) |n| return numberLocal(try n.negate(s.arena));
            if (tag == .abs and (value == .int_vector or value == .byte_vector)) return s.vectorAbs(value);
            if (value == .integer) return .{ .integer = if (tag == .abs) try s.integerAbs(value.integer) else try s.negate(value.integer, false) };
            if (value == .float_literal) return .{ .float_literal = if (tag == .abs) @abs(value.float_literal) else -value.float_literal };
            if (value != .float) return error.TypeMismatch;
            const width = s.values.items[value.float].width;
            const magnitude = width.mask() >> 1;
            const mask: Operand = .{ .literal = if (tag == .abs) magnitude else magnitude + 1 };
            const bits = try s.binary(if (tag == .abs) .bit_and else .xor, width.integer(), .typed(width.integer(), value.float), mask);
            return .{ .float = bits.value.ref };
        },
        .add, .sub, .mul, .div, .bit_and, .bit_or, .xor, .addwrap, .subwrap, .mulwrap, .add_sat, .sub_sat, .mul_sat => |tag| {
            const bin = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data;
            const lhs = if (tag == .bit_and) try s.packedOperand(bin.lhs, depth + 1) else try s.infer(bin.lhs, depth + 1, null);
            const rhs = if (tag == .bit_and) try s.packedOperand(bin.rhs, depth + 1) else try s.infer(bin.rhs, depth + 1, null);
            if (literalNumber(lhs)) |a| if (literalNumber(rhs)) |b| switch (tag) {
                .add, .addwrap, .add_sat => return numberLocal(try a.arithmetic(s.arena, .add, b)),
                .sub, .subwrap, .sub_sat => return numberLocal(try a.arithmetic(s.arena, .sub, b)),
                .mul, .mulwrap, .mul_sat => return numberLocal(try a.arithmetic(s.arena, .mul, b)),
                else => {},
            };
            if (lhs == .integer and rhs == .integer) return .{ .integer = try s.arithmetic(i, tag, lhs.integer, rhs.integer) };
            if (lhs == .wide or rhs == .wide) {
                const ty = if (lhs == .wide) lhs.wide.ty else rhs.wide.ty;
                return .{ .wide = try s.wideArithmetic(tag, try s.wideOperand(lhs, ty), try s.wideOperand(rhs, ty)) };
            }
            if (tag == .bit_and or tag == .bit_or or tag == .xor) {
                if (tag != .bit_and) return error.TypeMismatch;
                if (lhs != .byte_vector or rhs != .byte_vector) return error.TypeMismatch;
                var result = lhs.byte_vector;
                if (!s.matchesVector(rhs, result.mask_width, result.lane)) return error.TypeMismatch;
                const dst = try s.stackSpace(try Layout.vector(@backingInt(result.mask_width), .{ .numeric = 8 }));
                const ptr = try s.add(.{ .width = .qword, .kind = .{ .and_bytes = .{
                    .lhs = result.operand,
                    .rhs = rhs.byte_vector.operand,
                    .dst = dst,
                    .mask_width = result.mask_width,
                } } });
                result.operand = .{ .kind = .address, .ref = ptr };
                return .{ .byte_vector = result };
            }
            if ((tag == .add or tag == .sub) and lhs == .slice_ptr and rhs == .integer) {
                var ptr = lhs.slice_ptr;
                // An offset can change explicit alignment and the remaining extent.
                if (ptr.alignment != null or ptr.extent != null) return error.UnsupportedExpression;
                const index = try s.coerce(rhs.integer, usize_type);
                ptr.ptr = try s.offsetPtr(ptr.ptr, index, ptr.elem.layout().size, if (tag == .sub) .sub else .add);
                return .{ .slice_ptr = ptr };
            }
            const op = switch (tag) {
                inline .add, .sub, .mul, .div => |op| @field(ir.FloatOp, @tagName(op)),
                else => return error.UnsupportedExpression,
            };
            const width = s.floatPeer(lhs, rhs) orelse {
                const a = try floatLiteral(lhs);
                const b = try floatLiteral(rhs);
                return .{ .float_literal = try literalArithmetic(op, a, b) };
            };
            const l = try s.coerceFloat(lhs, width);
            const r = try s.coerceFloat(rhs, width);
            const a = s.values.items[l].kind;
            const b = s.values.items[r].kind;
            if (a == .constant and b == .constant) {
                const bits = ir.evalFloat(width, op, a.constant, b.constant, true);
                return .{ .float = try s.add(.{ .width = width, .kind = .{ .constant = bits } }) };
            }
            return .{ .float = try s.add(.{ .width = width, .kind = .{ .float_binary = .{ .op = op, .lhs = l, .rhs = r } } }) };
        },
        .type_info => {
            const ty = try s.arena.create(Local);
            ty.* = try s.typeBinding(p.data(i).un_node.operand);
            _ = try typeId(ty.*);
            return .{ .type_info = ty };
        },
        .enum_literal => return .{ .enum_literal = p.data(i).str_tok.get(p.zir) },
        .error_value => return .{ .error_literal = p.data(i).str_tok.get(p.zir) },
        .decl_literal => {
            const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
            if (try s.declLiteral(field.lhs, i, depth)) |value| return value;
            if (field.lhs.toIndex()) |owner| if (p.tag(owner) == .extended) {
                const ext = p.data(owner).extended;
                if (ext.opcode == .std_lang_value and ext.small == @backingInt(Inst.StdLangValue.pointer_size)) {
                    const name = p.zir.nullTerminatedString(field.field_name_start);
                    return .{ .pointer_size = std.meta.stringToEnum(pointer.Size, name) orelse return error.TypeMismatch };
                }
                if (ext.opcode == .std_lang_value and ext.small == @backingInt(Inst.StdLangValue.signedness)) {
                    const name = p.zir.nullTerminatedString(field.field_name_start);
                    return .{ .signedness = std.meta.stringToEnum(std.lang.Signedness, name) orelse return error.TypeMismatch };
                }
            };
            if (try s.optionalEnumTarget(field.lhs)) |ty| return s.optionalEnum(i, ty, .{ .enum_literal = p.zir.nullTerminatedString(field.field_name_start) });
            const ty = try s.enumTarget(field.lhs) orelse return error.UnsupportedExpression;
            return s.enumValue(i, ty, .{ .enum_literal = p.zir.nullTerminatedString(field.field_name_start) });
        },
        .from_backing_int => return s.fromBackingInt(i, depth),
        .field_ptr => {
            const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
            const value = try s.localMemberValue(i, field) orelse {
                const obj = try s.localAt(field.lhs, depth + 1) orelse return error.UnsupportedExpression;
                if (obj != .record) return error.TypeMismatch;
                const ty = obj.record.ty;
                const member = ty.fields[try ty.fieldIndex(p.zir.nullTerminatedString(field.field_name_start))];
                if (member.ty == .scalar and member.ty.scalar == .integer) return .{ .pointer = .{
                    .ptr = try s.fieldPtr(obj.record.ptr, member.offset),
                    .ty = member.ty.scalar.integer,
                    .writable = obj.record.writable(field.lhs),
                    .local_storage = obj.record.borrow == .none or obj.record.local_projection,
                } };
                if (member.ty != .record) return error.TypeMismatch;
                var address = try s.recordField(obj.record, member, field.lhs, ref);
                // Recovering the parent can expose slices outside this child.
                address.record.borrows_local = obj.record.borrows_local;
                return address;
            };
            if (!value.sequence.array) return error.TypeMismatch;
            return arrayAddress(value.sequence);
        },
        .ref, .decl_ref => {
            if (try s.localAt(ref, depth)) |base| {
                if (base == .sequence and base.sequence.array) return arrayAddress(base.sequence);
            }
            return .{ .pointer = try s.pointerValue(ref, depth) };
        },
        .ref_deref => return .{ .pointer = try s.pointerValue(ref, depth) },
        .elem_ptr_node => return switch (try s.checkedElement(s.elementTarget(ref).?, depth, .borrow)) {
            .integer => |ptr| .{ .pointer = ptr },
            .slice => |slot| .{ .descriptor = slot },
            .boolean, .record => error.TypeMismatch,
        },
        .deref => blk: {
            const operand = p.data(i).un_node.operand;
            if (s.referencedInteger(operand)) |value| return .{ .integer = value };
            if (s.pointerAt(operand) != null) break :blk false;
            const base = try s.derefBase(operand, depth + 1) orelse return error.TypeMismatch;
            if (base == .pointer) return s.loadScalar(base.pointer.ptr, .{ .integer = base.pointer.ty });
            if (base == .record and base.record.borrow == .immutable_data) return s.recordCopy(base.record);
            if (base == .descriptor) return s.loadDescriptor(base.descriptor, ref);
            if (base != .sequence or !base.sequence.array_ptr or base.sequence.elem != .scalar) return error.TypeMismatch;
            const seq = base.sequence;
            if (seq.sentinel != null or seq.elem.scalar != .integer or seq.elem.scalar.integer != byte) return s.arrayCopy(seq);
            // Immutable string storage already is a snapshot. Keep its offset
            // visible so a later comptime call can borrow the array's bytes.
            if (seq.writer == .none) {
                if (s.knownBytes(seq)) |_| {
                    return .{ .sequence = .{ .elem = seq.elem, .ptr = seq.ptr, .len = seq.len, .array = true } };
                } else |err| switch (err) {
                    error.RuntimeArgument, error.TypeMismatch => {},
                    else => return err,
                }
            }
            if (s.evaluation.depth != 0) {
                // The interpreter owns this copy across calls, until RecordOutput
                // freezes the returned view. Its length can itself be a call result.
                const ptr = try s.add(.{ .width = .qword, .kind = .{ .comptime_snapshot = .{ .src = seq.ptr, .len = seq.len } } });
                return .{ .sequence = .{ .elem = seq.elem, .ptr = ptr, .len = seq.len, .array = true } };
            }
            return s.arrayCopy(base.sequence);
        },
        .load => blk: {
            const ptr = p.data(i).un_node.operand;
            if (s.cursorAt(ptr)) |cursor| return s.loadCursor(ptr, cursor);
            if (s.variables.contains(ptr)) return s.loadVariable(ptr);
            if (s.locals.get(ptr)) |local| {
                if (local == .single_slot) {
                    var value = local.single_slot.*;
                    if (value.ty.is_c) value.present = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = value.ptr, .offset = 8 } } });
                    value.ptr = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = value.ptr, .offset = 0 } } });
                    return .{ .optional_single = value };
                }
                if (local == .wide_slot) return s.loadOptional(local.wide_slot.ptr, 0, local.wide_slot.ty);
                if (local == .integer_slot) return s.loadWide(local.integer_slot.ptr, local.integer_slot.ty);
                if (local == .vector_storage) return s.loadVector(local.vector_storage);
                if (local == .integer or local == .packed_value or local == .pointer_attrs or local == .int_vector or local == .byte_vector) return local;
                if (local == .comptime_integer) return s.loadVariable(ptr);
                if (local == .comptime_slice) return .{ .sequence = local.comptime_slice.value.* };
                if (local == .record and local.record.borrow == .none) return s.recordCopy(local.record);
                if (local == .sequence and local.sequence.array) {
                    if (s.query_depth != 0) return local;
                    return s.arrayCopy(local.sequence);
                }
            }
            break :blk false;
        },
        .block_comptime => return s.comptimeValue(i),
        .optional_payload_safe, .optional_payload_unsafe, .optional_payload_safe_ptr => |tag| {
            const d = p.data(i);
            const value = if (tag == .optional_payload_safe_ptr) blk: {
                const slot = try s.localAt(d.un_node.operand, depth + 1) orelse return error.UnsupportedExpression;
                if (slot != .optional_string and slot != .optional_slice and slot != .optional_many and !slot.isC()) return error.TypeMismatch;
                break :blk slot;
            } else try s.infer(d.un_node.operand, depth + 1, null);
            if (value == .optional_literal) return s.unwrapLiteral(value.optional_literal, d.un_node.src_node.toAbsolute(s.baseline));
            if (value == .pointer_alignment) {
                const alignment = value.pointer_alignment orelse return s.unwrapLiteral(null, d.un_node.src_node.toAbsolute(s.baseline));
                return .typed(.{ .integer = usize_type }, try s.add(try s.constant(alignment.toByteUnits(), usize_type)));
            }
            if (value == .optional_bytes) {
                if (value.optional_bytes) |bytes| return s.comptimeBytes(bytes);
                s.report(s.file, p.tree.nodeToSpan(d.un_node.src_node.toAbsolute(s.baseline)), .{ .lowering = "unable to unwrap null" });
                return error.ComptimeError;
            }
            if (value != .optional and value != .optional_error and value != .optional_enum and value != .optional_string and value != .optional_slice and value != .optional_many and value != .optional_single and value != .optional_record and !value.isC()) return error.TypeMismatch;
            if (tag != .optional_payload_unsafe) {
                const edge = try s.optionalCompare(.eq, value);
                if (edge == .known and edge.known) {
                    s.report(s.file, p.tree.nodeToSpan(d.un_node.src_node.toAbsolute(s.baseline)), .{ .lowering = "unable to unwrap null" });
                    return error.ComptimeError;
                }
                if (edge == .runtime) {
                    try s.endTrap();
                    try s.beginElse(edge.runtime);
                }
            }
            if (value.isC()) return value;
            if (value == .optional_string) return .terminatedString(value.optional_string);
            if (value == .optional_error) return .{ .captured_error = value.optional_error };
            if (value == .optional_slice) return .{ .sequence = value.optional_slice };
            if (value == .optional_many) return .{ .slice_ptr = value.optional_many };
            if (value == .optional_single) {
                const ptr = value.optional_single;
                if (ptr.ty.is_c) return .{ .slice_ptr = .{ .elem = ptr.ty.child, .ptr = ptr.ptr, .is_c = true, .writable = ptr.ty.writable, .local_storage = ptr.local_storage } };
                if (ptr.ty.child == .incomplete) return .{ .incomplete_pointer = .{ .ptr = ptr.ptr, .identity = ptr.ty.child.incomplete, .writable = ptr.ty.writable, .local = ptr.local_storage } };
                return .{ .pointer = .{ .ptr = ptr.ptr, .ty = ptr.ty.child.scalar.integer, .writable = ptr.ty.writable, .local_storage = ptr.local_storage } };
            }
            if (value == .optional_record) return .{ .record = value.optional_record };
            if (value == .optional_enum) {
                const e = value.optional_enum;
                return .{ .enum_value = .{ .ty = e.ty, .ref = try s.unpackPayload(e.ref, Program.storageWidth(e.ty.tag)) } };
            }
            const opt = value.optional;
            const ty = opt.ty.scalar();
            return .typed(ty, if (opt.status != null) opt.ref else try s.unpackPayload(opt.ref, ty.storage()));
        },
        .tag_name => return s.tagName(i, depth),
        .str, .embed_file => return s.stringLocal(i),
        .array_cat => return s.arrayCat(p.storeOperands(i), depth + 1),
        .decl_val => {
            const name = try p.declName(ref);
            const found = try s.caller.lookup(name);
            if (found == .sibling) {
                if (try s.memberType(p, s.caller.enclosing.?, found.sibling)) |ty| return ty;
            } else if (found == .file) {
                const decl = p.decls.values()[found.file];
                if (p.tree.nodeTag(decl.src_node) == .fn_decl)
                    return .{ .function = .{ .returned = try s.functionArgument(ref, depth) } };
                if (decl.kind == .@"const" and decl.type_body == null and decl.linkage == .normal) {
                    if (decl.value_body) |body| if (body.len == 2 and p.tag(body[0]) == .enum_literal and try p.result(body) == body[0].toRef()) {
                        try p.checkDecl(decl);
                        try s.reads.append(s.arena, .declSource(p, found.file));
                        return .{ .enum_literal = p.data(body[0]).str_tok.get(p.zir) };
                    };
                }
                if (try s.targetCpu(ref, .value)) return .target_cpu;
                if (try s.rootContainer(name)) |ty| return ty;
            }
            if (try s.bindData(.decl(name), s.next_order)) |binding| {
                if (binding.dependency.kind == .string or (binding.dependency.kind == .data and binding.dependency.sequence_form == .pointer)) return s.dataLocal(binding);
            }
            return s.rootLocal(i);
        },
        .field_ptr_load => return s.fieldLocal(i, depth),
        .field_ptr_named_load => return s.indexedField(i, depth),
        .call, .field_call, .builtin_call => {
            if (try s.platformCondition(i)) |yes| return .{ .boolean = try s.coerce(.{ .literal = @intFromBool(yes) }, byte) };
            return s.lowerCall(i, depth);
        },
        .elem_ptr_load, .slice_start, .slice_end, .slice_sentinel, .slice_length => return s.lowerSubscript(i, depth),
        .array_init_anon => return s.tupleInit((try aggregate.arrayInit(&p.zir, i)).operands, depth),
        .array_init_ref => return arrayAddress((try s.aggregateInit(i, depth, null)).sequence),
        .struct_init, .array_init, .struct_init_empty, .union_init => return s.aggregateInit(i, depth, null),
        .block => return s.conditionalValue(i, depth, expected, null),
        .loop => return s.loopValue(i, depth, expected),
        .switch_block_err_union => {
            const sw = p.zir.getSwitchBlock(i);
            const node = (sw.catch_or_if_src_node_offset.unwrap() orelse return error.UnsupportedExpression).toAbsolute(s.baseline);
            if (!isCapture(p.tree, node)) return error.UnsupportedExpression;
            if (try s.capturedCatch(node, ref, s.body_result orelse return error.UnsupportedBody, depth, .binding)) return error.UnsupportedBody;
            return (try s.findLocal(ref)).?;
        },
        .switch_block => {
            if (try s.typeSwitch(i)) |sel| {
                defer s.endSelection(i, sel);
                // A return in the selected comptime arm exits the function,
                // not the switch. Only a tail switch can use its value here.
                if (s.folded_return) |dest| if (dest.*) |ret| {
                    if (p.data(ret.toIndex().?).un_node.operand == ref and sel.body.len != 0 and p.tag(sel.body[0]) == .block_comptime) {
                        const exit = try s.comptimeReturn(sel.body[0]);
                        return s.infer(p.data(exit).un_node.operand, depth + 1, expected);
                    }
                };
                // Lower statements only in the selected arm. A lone break
                // stays on the expression path with its expected type.
                if (sel.body.len == 2 and p.tag(sel.body[0]) == .block and p.tag(sel.body[1]) == .@"break" and
                    try p.breakTarget(sel.body[1]) == i and p.data(sel.body[1]).@"break".operand == sel.body[0].toRef())
                {
                    const block = sel.body[0];
                    const node = p.data(block).pl_node.src_node.toAbsolute(s.baseline);
                    var buf: [2]Ast.Node.Index = undefined;
                    if (p.tree.blockStatements(&buf, node)) |stmts| if (stmts.len > 1) {
                        const result = s.body_result orelse return error.UnsupportedExpression;
                        return try s.valueBlock(block, stmts, result, depth) orelse error.UnsupportedExpression;
                    };
                }
                return s.infer(try sel.expression(p.zir, i), depth + 1, expected);
            }
            const block = p.zir.getSwitchBlock(i);
            const operand = try s.infer(block.main_operand, depth + 1, null);
            if (operand == .integer and operand.integer == .literal) {
                const sw = try switch_cases.decodeCases(s.arena, p.zir, i, 63 - depth, IntegerLabels{ .sema = s }, .literal_expression);
                const capture = block.payload_capture_placeholder.unwrap() orelse i;
                try s.locals.put(s.arena, capture.toRef(), operand);
                defer _ = s.locals.remove(capture.toRef());
                return s.switchValue(operand.integer, sw, depth, .{ .scalar = expected });
            }
            const key, const sw = try s.typedSwitch(i, depth, .expression, operand);
            return s.switchValue(key, sw, depth, .{ .scalar = expected });
        },
        .splat => {
            const args = p.storeOperands(i);
            const target = try s.boundType(args.lhs);
            if (target == .ref or target == .array) if (try s.arraySplat(args.lhs, i, depth)) |value| return value;
            if (target != .vector) return error.UnsupportedVectorValue;
            return s.vectorSplat(target.vector, args.rhs, depth);
        },
        .cmp_eq, .cmp_neq => |tag| return switch (try s.lowerComparison(i, Program.comparisonOp(tag).?, depth)) {
            .mask => |mask| .{ .bool_vector = mask },
            .scalar => |edge| .{ .boolean = try s.edgeValue(edge) },
        },
        .reduce => return s.reduceVector(i, depth),
        .shuffle => return s.shuffleVector(i, depth),
        .bool_not, .bool_br_and, .bool_br_or, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte, .has_decl => true,
        .extended => blk: {
            const opcode = p.data(i).extended.opcode;
            if (opcode == .field_parent_ptr) return s.fieldParentPtr(i, depth);
            if (opcode == .ptr_cast_no_dest) {
                const ext = p.data(i).extended;
                const flags: Inst.FullPtrCastFlags = .{ .const_cast = true };
                if (ext.small != @as(u5, @bitCast(flags))) return error.UnsupportedExpression;
                const operand = p.zir.extraData(Inst.UnNode, ext.operand).data.operand;
                var value = try s.infer(operand, depth + 1, null);
                if (value != .sequence) return error.TypeMismatch;
                _ = try value.sequence.sliceInfo();
                value.sequence.writer = ref;
                return value;
            }
            if (opcode == .select) return s.selectLanes(p.zir.extraData(Inst.Select, p.data(i).extended.operand).data, depth);
            if (opcode == .reify_pointer) {
                const args = p.zir.extraData(Inst.ReifyPointer, p.data(i).extended.operand).data;
                const size = try s.infer(try Program.generic.castTarget(p.zir, args.size), depth + 1, null);
                const attrs = try s.infer(try Program.generic.castTarget(p.zir, args.attrs), depth + 1, null);
                if (size != .pointer_size or attrs != .pointer_attrs) return error.TypeMismatch;
                const child = try (try s.boundType(args.elem_ty)).integer();
                var info = try pointer.Info.init(child, size.pointer_size, attrs.pointer_attrs);
                info.terminated = try s.pointerTerminated(args.sentinel, child, depth + 1);
                if (info.size == .c and info.terminated) return error.UnsupportedSignature;
                return .{ .type_value = .{ .pointer = info } };
            }
            if (opcode == .enum_decl) return .{ .enum_type = try s.fileEnum(s.file, i, null) };
            if (opcode == .union_decl) return s.unionType(i);
            if (try s.overflowPair(i, depth)) |pair| return pair;
            break :blk opcode == .in_comptime;
        },
        .as_node => blk: {
            const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
            // resolveScalar coerces the selected result to the declaration type.
            if (cast.dest_type.toIndex()) |dest| if (p.tag(dest) == .declaration)
                return s.infer(cast.operand, depth + 1, expected);
            // An anytype parameter supplies no result type to a float operation.
            const outer = p.floatOperandType(cast.dest_type);
            if (expected == null and outer != cast.dest_type) {
                if (outer.toIndex()) |dest| if (p.tag(dest) == .call or p.tag(dest) == .field_call)
                    return s.infer(cast.operand, depth + 1, null);
            }
            // AstGen applies the return coercion inside each if or switch arm.
            if (s.field_names_result) {
                if (cast.dest_type.toIndex()) |dest| if (p.tag(dest) == .ret_type) return s.infer(cast.operand, depth + 1, null);
            }
            if (s.widened_result) {
                if (cast.dest_type.toIndex()) |dest| if (p.tag(dest) == .ret_type) return s.widenBytes(cast.operand, depth + 1);
            }
            if (s.optional_literal_result) {
                if (cast.dest_type.toIndex()) |dest| if (p.tag(dest) == .ret_type)
                    return .{ .optional_literal = try s.optionalLiteral(cast.operand, depth + 1) };
            }
            if (cast.operand.toIndex()) |op| if (p.tag(op) == .extended) switch (p.data(op).extended.opcode) {
                .field_parent_ptr => {
                    const args = p.zir.extraData(Inst.FieldParentPtr, p.data(op).extended.operand).data;
                    if (args.parent_ptr_type != cast.dest_type) return error.TypeMismatch;
                    return s.infer(cast.operand, depth + 1, null);
                },
                else => {},
            };
            if (PointerCast.read(p, cast.operand)) |ptr| {
                if (ptr.dest != cast.dest_type) return error.UnsupportedExpression;
                const source = try s.infer(ptr.source, depth + 1, null);
                if (try ptr.bytePointer(p, source)) |value| return value;
                if (source == .incomplete_pointer) {
                    if (!ptr.flags.align_cast or ptr.flags.const_cast) return error.UnsupportedExpression;
                    return s.contextCast(i, ptr.dest, source);
                }
                const dest = try s.boundType(ptr.dest);
                if (dest != .pointer) return error.UnsupportedExpression;
                return s.pointerCast(ref, dest.pointer, source, ptr.flags);
            }
            if (try s.enumTarget(cast.dest_type)) |ty| return s.enumValue(i, ty, try s.infer(cast.operand, depth + 1, null));
            if (try s.optionalEnumTarget(cast.dest_type)) |ty| return s.optionalEnum(i, ty, if (cast.operand == .null_value) null else try s.infer(cast.operand, depth + 1, null));
            if (cast.operand.toIndex()) |op| if (p.tag(op) == .ptr_from_int) {
                if (cast.dest_type.toIndex()) |dest| if (p.tag(dest) == .ptr_type and p.data(dest).ptr_type.size == .one)
                    return s.arrayFromInt(dest, op, depth + 1);
            };
            const binding = try s.typeBinding(cast.dest_type);
            if (binding == .info_type) {
                const info = try s.infer(cast.operand, depth + 1, null);
                return if (info == .type_info) info else error.TypeMismatch;
            }
            if (cast.operand.toIndex()) |op| if (p.tag(op) == .type_info) return error.TypeMismatch;
            if (binding != .type_value) return error.TypeMismatch;
            const target = binding.type_value;
            if (target == .array) return s.checkArrayValue(try p.typeOperand(cast.dest_type), try s.infer(cast.operand, depth + 1, null));
            if (target.is(.comptime_int_type)) return numberLocal(try s.comptimeInteger(try s.infer(cast.operand, depth + 1, null)));
            if (target.wordPair()) |int| {
                return .{ .wide = try s.wideOperand(try s.infer(cast.operand, depth + 1, null), int) };
            }
            if (target == .optional_comptime_int) return .{ .optional_literal = try s.optionalLiteral(cast.operand, depth + 1) };
            if (target == .pointer) {
                const info = target.pointer;
                const elem: Program.Element = .{ .scalar = .{ .integer = info.child } };
                if (info.size != .slice) return s.manyArgument(cast.operand, elem, info.passing(), info.attrs.alignment, depth + 1);
                return .{ .sequence = try s.sequenceAs(cast.operand, elem, info.passing(), info.attrs.alignment, depth + 1) };
            }
            if (target == .vector) {
                if (target.vector.lane.child().is(.bool_type)) {
                    const width = try maskWidth(target.vector.len);
                    const value = try s.infer(cast.operand, depth + 1, null);
                    return if (value == .bool_vector and s.values.items[value.bool_vector].width == width) value else error.TypeMismatch;
                }
                if (cast.operand.toIndex()) |src| if (p.tag(src) == .array_init_anon) {
                    return s.vectorLiteral(target.vector, (try aggregate.arrayInit(&p.zir, src)).operands, depth);
                };
                const lane = try vectorInteger(target.vector);
                if (s.vectorSource(cast.operand)) |local| if (local == .sequence and local.sequence.array and !local.sequence.array_ptr) {
                    const seq = local.sequence;
                    if (try seq.fixedLen(s) != target.vector.len or !seq.elem.same(.{ .scalar = .{ .integer = lane } })) return error.TypeMismatch;
                    if (lane == byte and (target.vector.len == 8 or target.vector.len == 16)) return s.snapshotVector(seq.ptr, try maskWidth(target.vector.len));
                    return s.loadVector(seq);
                };
                if (cast.operand.toIndex()) |load| if (p.tag(load) == .load) {
                    if (s.locals.get(p.data(load).un_node.operand)) |local| if (local == .comptime_array) {
                        const array = local.comptime_array;
                        if (array.lane != lane or array.values.len != target.vector.len) return error.TypeMismatch;
                        const refs = try s.arena.alloc(ir.Ref, array.values.len);
                        for (array.values, refs) |v, *r| r.* = try s.add(try s.constant(v orelse return error.Uninitialized, lane));
                        return .{ .int_vector = .{ .lane = lane, .refs = refs } };
                    };
                };
                if (cast.operand.toIndex()) |load| if (p.tag(load) == .deref) {
                    if (lane != byte) return error.UnsupportedVectorValue;
                    return s.vectorBytes(load, try maskWidth(target.vector.len), depth + 1);
                };
                const value = try s.infer(cast.operand, depth + 1, null);
                if (value == .int_vector) return s.coerceVector(value, target.vector);
                if (isWordVector(target)) return s.widenValue(value);
                return if (s.matchesVector(value, try maskWidth(target.vector.len), lane)) value else error.TypeMismatch;
            }
            if (target != .ref) break :blk false;
            const dest = target.ref;
            if (dest.toIndex()) |index| if (p.tag(index) == .elem_type) {
                if (try s.returnField(try s.resultLocationPtr(index))) |field| if (field.ty == .tag) {
                    return s.enumValue(i, try s.fieldEnum(field.record, field.ty), try s.infer(cast.operand, depth + 1, null));
                };
                const ty = try s.resultLocationType(index, null);
                return .typed(ty, try s.scalarValue(ty, cast.operand, depth + 1));
            };
            if (try p.optionalPointer(dest)) |opt| return switch (opt) {
                .optional_slice => |slice| .{ .optional_slice = try s.optionalSliceValue(slice, cast.operand, depth + 1) },
                .optional_single => |ty| .{ .optional_single = try s.optionalSingleValue(ty, cast.operand, depth + 1) },
                else => error.UnsupportedSignature,
            };
            if (dest.toIndex()) |index| if (p.tag(index) == .optional_type) {
                const child = try s.boundType(p.data(index).un_node.operand);
                const payload: Program.Payload = if (child.is(.bool_type)) .boolean else .{ .integer = try child.integer() };
                return .{ .optional = try s.optionalValue(payload, cast.operand, depth + 1) };
            };
            if (try s.floatType(dest, expected)) |width| return .{ .float = try s.scalarValue(.{ .float = width }, cast.operand, depth + 1) };
            if (dest == .type_type) {
                const value = try s.infer(cast.operand, depth + 1, null);
                return if (value == .type_value or value == .type_id or value == .enum_type) value else error.TypeMismatch;
            }
            if (try pointer.decode(&p.zir, dest)) |ty| {
                if (dest.toIndex()) |index| if (try p.callbackType(index, null)) |sig| return .{ .function_pointer = .{
                    .signature = sig,
                    .ptr = try s.callbackArgument(cast.operand, sig, depth),
                } };
                if (ty.passing == .slice and ty.elem == .type_type and s.evaluation.depth != 0)
                    return .{ .sequence = try s.sequenceArgument(cast.operand, .type_value, .slice, depth + 1) };
                if (ty.passing.isMany()) return s.manyArgument(cast.operand, try p.element(ty.elem), ty.passing, null, depth + 1);
                if (ty.passing.isSlice()) {
                    const query: LayoutQuery = .{ .sema = s, .file = s.file };
                    return .{ .sequence = try s.sequenceArgument(cast.operand, try query.element(ty.elem), ty.passing, depth + 1) };
                }
                if (ty.elem.toIndex()) |child| if (p.tag(child) == .array_type or p.tag(child) == .array_type_sentinel) {
                    const array = try p.arrayType(ty.elem);
                    const query: LayoutQuery = .{ .sema = s, .file = s.file };
                    const len = try query.length(array.len, depth + 1);
                    const elem = try p.element(array.elem_type);
                    const sentinel = try query.sentinel(array, depth + 1);
                    const source = try s.arrayPointerSource(cast.operand, elem, sentinel, depth + 1);
                    if (s.knownInt(.typed(usize_type, source.len)) != len) return error.TypeMismatch;
                    // A folded IR length alone doesn't make a runtime slice comptime-known.
                    if (!source.array_ptr and s.evaluation.depth == 0) return error.TypeMismatch;
                    if (sentinel != null and source.exactSentinel(s) != sentinel) return error.TypeMismatch;
                    const ptr = arrayAddress(source).sequence;
                    var seq = try s.coerceSequence(cast.operand, ptr, elem, if (ty.passing == .writable) .mutable_array else .const_array, null);
                    seq.sentinel = sentinel;
                    return .{ .sequence = seq };
                };
                if (ty.elem == .anyopaque_type) {
                    const writable = ty.passing == .writable;
                    const addr = try s.recordAddress(cast.operand, .{ .incomplete = null }, writable, false, depth);
                    return .{ .incomplete_pointer = .{ .ptr = addr.ptr, .identity = null, .writable = writable, .local = addr.local, .base = addr.base } };
                }
                const ptr = try s.pointerValue(cast.operand, depth);
                return .{ .pointer = try ptr.coerceTo(try Program.intType(ty.elem), ty.passing == .writable) };
            }
            break :blk s.boolType(dest);
        },
        else => false,
    } else ref == .bool_true or ref == .bool_false;
    return if (boolean) .{ .boolean = try s.boolValue(ref, depth) } else .{ .integer = try s.expression(ref, depth, arg_type) };
}

fn vectorSource(s: *const Sema, ref: Inst.Ref) ?Local {
    const src = s.recordSource(ref);
    const local = s.locals.get(src) orelse return null;
    // A mutable binding without a load denotes its address, not its lanes.
    if (src == ref and (local == .vector_storage or (local == .sequence and local.sequence.writer != .none))) return null;
    return local;
}

fn packedOperand(s: *Sema, ref: Inst.Ref, depth: u32) !Local {
    // Capture mutable bytes before the other operand runs, without unpacking
    // and repacking every lane for a single packed operation.
    if (s.vectorSource(ref)) |local| if (local == .vector_storage) {
        const seq = local.vector_storage;
        const lane = seq.elem.scalar.integer;
        if (lane.bits() != 8) return error.UnsupportedVectorValue;
        var snapshot = try s.snapshotVector(seq.ptr, try maskWidth(try seq.fixedLen(s)));
        snapshot.byte_vector.lane = lane;
        return snapshot;
    };
    const value = try s.infer(ref, depth, null);
    if (value != .int_vector) return value;
    const v = value.int_vector;
    if (v.lane.bits() != 8) return error.UnsupportedVectorValue;
    const width = try maskWidth(@intCast(v.refs.len));
    // Materialize the literal only for a packed consumer. Indexing can
    // use the original SSA value, even when the lane is runtime-known.
    const ptr = (try s.vectorArray(value)).ptr;
    return .{ .byte_vector = .{ .lane = v.lane, .mask_width = width, .operand = .{ .kind = .address, .ref = ptr } } };
}

// The branch quota is source-controlled and cannot bound lane allocations.
const max_vector_lanes = 256;

fn vectorInteger(v: Program.Vector) !Int {
    const lane = v.lane.child().integer() catch return error.UnsupportedVectorValue;
    // Bound SSA expansion even for a splat with a source-controlled length.
    if (v.len == 0 or v.len > max_vector_lanes or lane.bits() == 0 or lane.bits() > 64) return error.UnsupportedVectorValue;
    return lane;
}

fn coerceVector(s: *Sema, value: Local, dest: Program.Vector) !Local {
    const lane = try vectorInteger(dest);
    const from = vectorInt(value);
    if (vectorLen(value) != dest.len or !from.canCoerceTo(lane)) return error.TypeMismatch;
    if (from == lane) return value;
    if (value == .byte_vector and isWordVector(.{ .vector = dest })) return s.widenValue(value);
    const refs = try s.arena.alloc(ir.Ref, dest.len);
    for (refs, 0..) |*r, n| r.* = try s.coerce(.typed(from, try s.vectorLane(value, @intCast(n))), lane);
    return .{ .int_vector = .{ .lane = lane, .refs = refs } };
}

fn constantVector(s: *Sema, v: Comptime.Vector) !Local {
    const refs = try s.arena.alloc(ir.Ref, v.values.len);
    for (refs, v.values) |*r, n| r.* = try s.add(try s.constant(n, v.lane));
    return .{ .int_vector = .{ .lane = v.lane, .refs = refs } };
}

fn shuffleVector(s: *Sema, i: Inst.Index, depth: u32) !Local {
    const p = &s.file.program;
    const args = p.zir.extraData(Inst.Shuffle, p.data(i).pl_node.payload_index).data;
    const lane = try (try s.boundType(args.elem_type)).integer();
    const a = try s.infer(args.a, depth + 1, null);
    const b: Local = if (args.b == .undef) .void_value else try s.infer(args.b, depth + 1, null);
    if ((a != .int_vector and a != .byte_vector) or vectorInt(a) != lane) return error.TypeMismatch;
    if (args.b != .undef and ((b != .int_vector and b != .byte_vector) or vectorInt(b) != lane)) return error.TypeMismatch;
    const m = args.mask.toIndex() orelse return error.TypeMismatch;
    const root = if (p.tag(m) == .block_comptime) try comptime_call.scalarExpression(p.tree, p.zir, p.data(m).pl_node.src_node.toAbsolute(s.baseline), m) orelse return error.UnsupportedBody else m;
    const mask = try s.shuffleMask(root, depth + 1);
    const refs = try s.arena.alloc(ir.Ref, mask.refs.len);
    for (refs, mask.refs) |*r, index| {
        const n = s.knownInt(.typed(mask.lane, index)) orelse return error.RuntimeArgument;
        const source = if (n >= 0) a else if (args.b != .undef) b else return error.Uninitialized;
        const offset: u32 = @intCast(if (n >= 0) n else ~n);
        if (offset >= vectorLen(source)) return error.IndexOutOfBounds;
        r.* = try s.vectorLane(source, offset);
    }
    return .{ .int_vector = .{ .lane = lane, .refs = refs } };
}

fn shuffleMask(s: *Sema, root: Inst.Index, depth: u32) !Program.IntVector {
    const p = &s.file.program;
    const lane = try Program.intType(.i32_type);
    // std.simd.repeat computes its shuffle indices as iota % @splat(len).
    if (p.tag(root) == .mod_rem and !s.locals.contains(root.toRef())) {
        const bin = p.storeOperands(root);
        const lhs = try s.infer(bin.lhs, depth + 1, null);
        const rhs = try s.infer(bin.rhs, depth + 1, null);
        if (lhs != .int_vector or rhs != .int_vector) return error.TypeMismatch;
        const a = lhs.int_vector;
        const b = rhs.int_vector;
        if (a.lane != lane or b.lane != lane or a.refs.len != b.refs.len) return error.TypeMismatch;
        const indices = try s.arena.alloc(ir.Ref, a.refs.len);
        for (indices, a.refs, b.refs) |*r, x, y| r.* = (try s.arithmetic(root, .mod_rem, .typed(lane, x), .typed(lane, y))).value.ref;
        return .{ .lane = lane, .refs = indices };
    }
    const mask = try s.infer(root.toRef(), depth, null);
    if (mask != .int_vector or mask.int_vector.lane != lane) return error.TypeMismatch;
    return mask.int_vector;
}

fn vectorSplat(s: *Sema, v: Program.Vector, rhs: Inst.Ref, depth: u32) !Local {
    const lane = try vectorInteger(v);
    const scalar = try s.scalarValue(.{ .integer = lane }, rhs, depth + 1);
    if (lane.bits() <= 8 and (v.len == 8 or v.len == 16)) {
        return .{ .byte_vector = .{ .mask_width = try maskWidth(v.len), .lane = lane, .operand = .{ .kind = .splat, .ref = scalar } } };
    }
    const refs = try s.arena.alloc(ir.Ref, v.len);
    @memset(refs, scalar);
    return .{ .int_vector = .{ .lane = lane, .refs = refs } };
}

fn vectorAbs(s: *Sema, value: Local) !Local {
    if (value == .byte_vector) {
        var v = value.byte_vector;
        if (v.lane.signedness() == .unsigned) return value;
        // A broadcast needs only one magnitude, before the broadcast.
        if (v.operand.kind != .splat) return error.UnsupportedVectorValue;
        v.operand.ref = (try s.integerAbs(.typed(v.lane, v.operand.ref))).value.ref;
        v.lane = v.lane.magnitude();
        return .{ .byte_vector = v };
    }
    const v = value.int_vector;
    if (v.lane.signedness() == .unsigned) return value;
    const width = Program.storageWidth(v.lane);
    if (v.lane.bits() != @backingInt(width)) return error.UnsupportedVectorValue;
    const size = @backingInt(width) / 8;
    const refs = try s.arena.alloc(ir.Ref, v.refs.len);
    var first: usize = 0;
    while (first < refs.len) {
        const count = @min(16 / size, refs.len - first);
        const ptr = try s.stackSpace(.{ .size = 16, .alignment = 16 });
        // Initialize the tail without reading beyond the last source lane.
        if (count * size < 16) {
            const zero = try s.add(.{ .width = .qword, .kind = .{ .constant = 0 } });
            if (count * size < 8) _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = ptr, .offset = 0, .value = zero } } });
            _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = ptr, .offset = 8, .value = zero } } });
        }
        for (v.refs[first..][0..count], 0..) |ref, n| {
            _ = try s.add(.{ .width = width, .kind = .{ .store = .{ .ptr = ptr, .offset = @intCast(n * size), .value = ref } } });
        }
        const result = try s.add(.{ .width = .qword, .kind = .{ .abs_vector = .{ .ptr = ptr, .lane = width } } });
        for (refs[first..][0..count], 0..) |*ref, n| {
            ref.* = try s.add(.{ .width = width, .kind = .{ .load = .{ .ptr = result, .offset = @intCast(n * size) } } });
        }
        first += count;
    }
    return .{ .int_vector = .{ .lane = v.lane.magnitude(), .refs = refs } };
}

fn vectorLiteral(s: *Sema, v: Program.Vector, operands: []const Inst.Ref, depth: u32) !Local {
    if (v.len != operands.len) return error.ArrayLengthMismatch;
    const lane = try vectorInteger(v);
    const refs = try s.arena.alloc(ir.Ref, operands.len);
    for (operands, refs) |operand, *r| r.* = try s.scalarValue(.{ .integer = lane }, operand, depth + 1);
    return .{ .int_vector = .{ .lane = lane, .refs = refs } };
}

fn maskWidth(len: u32) !ir.Width {
    return switch (len) {
        8 => .byte,
        16 => .word,
        else => error.UnsupportedVectorValue,
    };
}

fn matchesVector(s: *Sema, value: Local, width: ir.Width, lane: Int) bool {
    return switch (value) {
        .selected_lanes => |v| s.values.items[v.mask].width == width and v.lane == lane,
        .byte_vector => |v| v.mask_width == width and v.lane == lane,
        .int_vector => |v| v.refs.len == @backingInt(width) and v.lane == lane,
        else => false,
    };
}

fn vectorBytes(s: *Sema, load: Inst.Index, width: ir.Width, depth: u32) !Local {
    const p = &s.file.program;
    const ptr = try s.localAt(p.data(load).un_node.operand, depth) orelse return error.UnsupportedVectorValue;
    if (ptr != .sequence or !ptr.sequence.array_ptr) return error.TypeMismatch;
    const view = ptr.sequence;
    const len = @backingInt(width);
    if (!view.elem.same(.{ .scalar = .{ .integer = byte } }) or s.knownInt(.typed(usize_type, view.len)) != len) return error.TypeMismatch;
    return s.snapshotVector(view.ptr, width);
}

fn isWordVector(ty: Program.TypeValue) bool {
    return ty == .vector and ty.vector.len == 8 and ty.vector.lane.child().is(.u16_type);
}

fn wordVectorParameter(ty: Program.generic.Type, instance: []const Program.Argument) bool {
    if (ty != .parameter) return false;
    const arg = instance[ty.parameter];
    return arg == .type_arg and isWordVector(arg.type_arg);
}

fn widenBytes(s: *Sema, ref: Inst.Ref, depth: u32) !Local {
    return s.widenValue(try s.infer(ref, depth, null));
}

fn widenValue(s: *Sema, value: Local) !Local {
    if (value == .widened_bytes) return value;
    if (value != .byte_vector or !s.matchesVector(value, .byte, byte)) return error.TypeMismatch;
    if (value.byte_vector.operand.kind != .address) return error.UnsupportedVectorValue;
    return .{ .widened_bytes = value.byte_vector.operand.ref };
}

fn snapshotVector(s: *Sema, ptr: ir.Ref, width: ir.Width) !Local {
    // A later operand can write through another alias, even for []const u8.
    const dst = try s.stackSpace(try Layout.vector(@backingInt(width), .{ .numeric = 8 }));
    const snapshot = try s.add(.{ .width = .qword, .kind = .{ .snapshot_bytes = .{ .src = ptr, .dst = dst, .mask_width = width } } });
    return .{ .byte_vector = .{ .mask_width = width, .operand = .{ .kind = .address, .ref = snapshot } } };
}

fn indexLane(child: Program.TypeValue, width: ir.Width) !Int {
    const ty = child.integer() catch return error.UnsupportedVectorValue;
    return vector_scan.indexLane(@backingInt(width), ty);
}

fn splatValue(s: *Sema, value: Local) !u8 {
    if (value != .byte_vector or value.byte_vector.operand.kind != .splat) return error.UnsupportedVectorValue;
    return @intCast(s.knownInt(.typed(value.byte_vector.lane, value.byte_vector.operand.ref)) orelse return error.UnsupportedVectorValue);
}

fn selectLanes(s: *Sema, args: Inst.Select, depth: u32) !Local {
    const pred = try s.infer(args.pred, depth + 1, null);
    if (pred != .bool_vector) return error.TypeMismatch;
    const width = s.values.items[pred.bool_vector].width;
    const ty = try indexLane(try s.boundType(args.elem_type), width);
    const a = try s.infer(args.a, depth + 1, null);
    const b = try s.infer(args.b, depth + 1, null);
    if (!s.matchesVector(a, width, ty) or !s.matchesVector(b, width, ty)) return error.TypeMismatch;
    const empty = try s.splatValue(b);
    const selection = if (a == .int_vector) blk: {
        var indices: [16]u8 = undefined;
        for (a.int_vector.refs, 0..) |ref, n| indices[n] = @intCast(s.knownInt(.typed(ty, ref)) orelse return error.UnsupportedVectorValue);
        break :blk try vector_scan.Selection.init(indices[0..@backingInt(width)], empty);
    } else try vector_scan.Selection.splats(@backingInt(width), ty, try s.splatValue(a), empty);
    return .{ .selected_lanes = .{ .lane = ty, .mask = pred.bool_vector, .selection = selection } };
}

fn reduceVector(s: *Sema, i: Inst.Index, depth: u32) !Local {
    const p = &s.file.program;
    const args = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data;
    const mode = args.lhs.toIndex() orelse return error.UnsupportedVectorValue;
    if (p.tag(mode) != .decl_literal) return error.UnsupportedVectorValue;
    const field = p.zir.extraData(Inst.Field, p.data(mode).pl_node.payload_index).data;
    const ty = field.lhs.toIndex() orelse return error.UnsupportedVectorValue;
    if (p.tag(ty) != .extended or p.data(ty).extended.opcode != .std_lang_value or p.data(ty).extended.small != @backingInt(Inst.StdLangValue.reduce_op)) return error.UnsupportedVectorValue;
    const name = p.zir.nullTerminatedString(field.field_name_start);
    const matches = try s.infer(args.rhs, depth + 1, null);
    if (std.meta.stringToEnum(vector_scan.Reduce, name)) |op| {
        if (matches != .selected_lanes) return error.UnsupportedVectorValue;
        const v = matches.selected_lanes;
        const operation = try v.selection.operation(op);
        return .typed(.{ .integer = v.lane }, try s.add(.{ .width = .byte, .kind = switch (operation) {
            .count => .{ .bit_count = .{ .op = .pop_count, .operand = v.mask, .bits = @backingInt(s.values.items[v.mask].width) } },
            .first, .last => .{ .scan_mask = .{ .mask = v.mask, .empty = v.selection.empty, .reverse = operation == .last } },
        } }));
    }
    const op = std.meta.stringToEnum(ir.Reduce, name) orelse return error.UnsupportedVectorValue;
    if (matches != .bool_vector) return error.TypeMismatch;
    return .{ .boolean = try s.add(.{ .width = .byte, .kind = .{ .reduce_mask = .{ .mask = matches.bool_vector, .op = op } } }) };
}

fn tagName(s: *Sema, i: Inst.Index, depth: u32) !Local {
    const value = try s.infer(s.file.program.data(i).un_node.operand, depth + 1, null);
    if (value == .enum_literal) return s.inlineString(.{ .literal = value.enum_literal });
    if (value != .enum_value) return error.TypeMismatch;
    const e = value.enum_value;
    if (e.ty.nonexhaustive) return error.UnsupportedEnum;
    const fields = e.ty.fields;
    const tag = e.ty.tag;
    if (s.knownInt(.typed(tag, e.ref))) |n| {
        const index = std.mem.findScalar(i128, fields.values(), @intCast(n)) orelse return error.InvalidEnumTag;
        return s.inlineString(.{ .literal = fields.keys()[index] });
    }

    // Only runtime names are slices. Exhaustiveness leaves the first field
    // as the only possible match when all other comparisons fail.
    var result = (try s.inlineString(.{ .literal = fields.keys()[0] })).sequence;
    result.array_ptr = false;
    for (fields.keys()[1..], fields.values()[1..]) |name, n| {
        const split = (try s.runtimeCompare(.eq, e.ref, try s.coerce(.{ .literal = n }, tag), tag)).runtime;
        const item = (try s.inlineString(.{ .literal = name })).sequence;
        const yes = try s.endArm(item.ptr);
        try s.beginElse(split);
        const no = try s.endArm(result.ptr);
        result.ptr, result.len = try s.mergePair(split, yes, no, .{ item.ptr, item.len }, .{ result.ptr, result.len });
    }
    return .{ .sequence = result };
}

fn stringLocal(s: *Sema, i: Inst.Index) !Local {
    const p = &s.file.program;
    if (p.tag(i) == .str) return s.inlineString(.{ .literal = p.data(i).str.get(p.zir) });
    const path = p.data(i).un_node.operand.toIndex() orelse return error.UnsupportedExpression;
    if (p.tag(path) != .str) return error.UnsupportedExpression;
    return s.inlineString(try s.embed(s.file, p.data(path).str.get(p.zir)));
}

fn comptimeBytes(s: *Sema, bytes: []const u8) !Local {
    var local = try s.inlineString(.{ .literal = bytes });
    local.sequence.sentinel = null;
    local.sequence.array_ptr = false;
    return local;
}

fn inlineData(s: *const Sema, kind: Dependency.Kind) Binding {
    return .{ .decl = s.caller, .dependency = .{
        .scope = .lexical,
        .target = null,
        .order = s.next_order,
        .observed = .shape,
        .sequence_form = .pointer,
        .inferred_source = null,
        .assigned_from = null,
        .function_address = false,
        .check_retention = null,
        .kind = kind,
    } };
}

fn inlineString(s: *Sema, str: String) !Local {
    return s.dataLocal(s.inlineData(.{ .string = str }));
}

fn errorIdentity(s: *Sema, value: Local) !ir.Ref {
    return switch (value) {
        .error_identity => |ref| ref,
        .error_literal => |name| s.dataAddress(s.inlineData(.{ .error_name = name })),
        else => error.TypeMismatch,
    };
}

// Enum pointers are canonical only within this lowering. Keep them beside
// the ABI signature, never in a cached record or a replay dependency.
const CallbackParams = struct {
    signature: *const Program.Signature,
    enums: [Program.max_parameters]?*const Enum = @splat(null),

    fn accepts(expected: CallbackParams, actual: CallbackParams) !bool {
        for (expected.enums, actual.enums) |a, b| if (a != b) return false;
        return expected.signature.acceptsCallback(actual.signature);
    }
};

fn fieldSignature(s: *Sema, record: *const Program.Record, cb: Program.Record.CallbackField) !*const Program.Signature {
    if (cb == .known) return cb.known.signature;
    const body = cb.deferred;
    const file = s.files.by_path.get(record.file).?;
    var reached: std.ArrayList(Files.Namespace) = .empty;
    var params: NamedParams = .{ .sema = s, .file = file, .enclosing = null, .call = &reached };
    const sig = try file.program.resolveCallback(body[0], body, &params, s.arena) orelse return error.UnsupportedSignature;
    if (reached.items.len != 0) try s.visit(reached.items);
    return sig;
}

fn callbackParams(s: *Sema, proto: *const Program.Signature) !CallbackParams {
    if (proto.named_params.count() == 0) return .{ .signature = proto };
    const sig = try s.arena.create(Program.Signature);
    sig.* = proto.*;
    sig.named_params = .empty;
    var result: CallbackParams = .{ .signature = sig };
    var it = proto.named_params.iterator(.{});
    while (it.next()) |index| {
        const named = proto.aggregate_info[index].named;
        const file = s.files.by_path.get(named.file).?;
        var reached: std.ArrayList(Files.Namespace) = .empty;
        var params: NamedParams = .{ .sema = s, .file = file, .enclosing = null, .call = &reached };
        if (sig.passing[index] != .value) {
            sig.setElement(index, try params.fileRecord(named.ref, .callback) orelse return error.UnsupportedSignature);
            continue;
        }
        const elem = try params.resolve(index, named.ref, &sig.passing[index]);
        if (elem != .record and params.enums[index] == null) return error.UnsupportedSignature;
        if (reached.items.len != 0) try s.visit(reached.items);
        result.enums[index] = params.enums[index];
        sig.setElement(index, elem);
    }
    return result;
}

fn callbackArgument(s: *Sema, arg: Inst.Ref, expected: *const Program.Signature, depth: u32) !ir.Ref {
    const local = try s.findLocal(arg) orelse blk: {
        if (try s.functionBinding(arg, expected)) |binding| return s.dataAddress(binding);
        const i = arg.toIndex() orelse return error.TypeMismatch;
        if (s.file.program.tag(i) != .field_ptr_load) return error.TypeMismatch;
        break :blk try s.fieldLocal(i, depth + 1);
    };
    if (local != .function_pointer) return error.TypeMismatch;
    const params = try s.callbackParams(expected);
    if (!try params.accepts(try s.callbackParams(local.function_pointer.signature))) return error.TypeMismatch;
    return local.function_pointer.ptr;
}

fn functionBinding(s: *Sema, ref: Inst.Ref, expected: ?*const Program.Signature) !?Binding {
    const p = &s.file.program;
    // @intFromPtr also accepts data addresses. Leave those to pointerValue.
    if (expected == null) {
        if (p.tag(ref.toIndex() orelse return null) != .decl_ref) return null;
        const decl = p.decls.get(try p.declName(ref)) orelse return null;
        if (p.tree.nodeTag(decl.src_node) != .fn_decl and decl.linkage != .@"extern") return null;
    }
    var fields: [names.max_fields][]const u8 = undefined;
    var target = names.read(&p.zir, ref, null, &fields) catch |err| switch (err) {
        error.ExpectedName => return null,
        else => return err,
    };
    target.fields = try s.arena.dupe([]const u8, target.fields);
    if (s.evaluation.depth != 0) return error.RuntimeArgument;
    const binding = try s.bindFunctionAddress(target, .lexical, expected);
    return binding;
}

fn bindFunctionAddress(s: *Sema, target: names.Path, scope: CallScope, expected: ?*const Program.Signature) !Binding {
    var reached: std.ArrayList(Files.Namespace) = .empty;
    var origin: Files.Origin = .empty;
    const bound = try s.resolve(target, scope, &reached, &origin, null);
    var named: NamedParams = .{ .sema = s, .file = bound.file, .enclosing = bound.enclosing, .call = &reached };
    var site: Program.generic.Site = .declaration;
    var info = bound.file.program.resolveFunction(bound.decl, &.{}, null, &named, bound.context(s.symbols), &site) catch |err| return s.signatureFailure(bound, site, err);
    info.signature.discarded = .empty;
    if (expected) |sig| {
        const params = try s.callbackParams(sig);
        if (bound.decl.linkage != .normal or named.unsupportedCallback()) return error.TypeMismatch;
        if (!try params.accepts(.{ .signature = &info.signature, .enums = named.enums })) return error.TypeMismatch;
    }
    return .{
        .decl = bound,
        .reached = reached.items,
        .dependency = .{
            .target = target,
            .scope = scope,
            .order = s.next_order,
            .observed = .shape,
            .sequence_form = .pointer,
            .inferred_source = null,
            .assigned_from = null,
            .function_address = true,
            .check_retention = null,
            .kind = .{ .call = info.signature },
        },
    };
}

fn dataAddress(s: *Sema, binding: Binding) !ir.Ref {
    s.next_order += 1;
    const ptr = try s.add(.{ .width = .qword, .kind = .{ .data = @intCast(s.bindings.items.len) } });
    try s.bindings.append(s.arena, binding);
    return ptr;
}

fn globalData(s: *Sema, target: names.Path, order: u32, bound: Files.ScalarDecl, reached: std.ArrayList(Files.Namespace)) !Binding {
    if (s.evaluation.depth != 0) return error.RuntimeArgument;
    const decl = if (bound.index) |index| bound.file.declaration(index) else member: {
        const owner = bound.owner orelse return error.UnsupportedDeclaration;
        if (s.caller.enclosing) |e| if (bound.file == s.file and owner == e.owner and (e.factory != null or e.source != null)) return error.UnsupportedDeclaration;
        // Every relocation is rebound on replay. Within this revision, all
        // spellings of a member must point at one cell in its defining file.
        const file = bound.file;
        const symbol = try s.symbols.print(":global:{d}:{s}:{d}:{s}", .{ file.path.len, file.path, @backingInt(owner), file.program.zir.nullTerminatedString(bound.decl.name) });
        break :member Files.Decl.init(file, bound.decl, symbol);
    };
    return try s.dataBinding(target, .lexical, order, decl, reached) orelse unreachable;
}

fn bindGlobal(s: *Sema, target: names.Path, order: u32) !?Binding {
    var walk: ScalarWalk = .lexical(s);
    const bound = try s.bindConstant(s.file, target, &walk, null);
    if (bound.decl.kind != .@"var") return null;
    const binding = try s.globalData(target, order, bound, walk.reached);
    return binding;
}

fn globalBinding(s: *Sema, ref: Inst.Ref) !?Binding {
    var fields: [names.max_fields][]const u8 = undefined;
    var target = names.readLexical(&s.file.program.zir, ref, null, &fields) catch return null;
    if (target.start == .import and target.fields.len == 0) return null;
    target.fields = try s.arena.dupe([]const u8, target.fields);
    return s.bindGlobal(target, s.next_order);
}

fn globalAddress(s: *Sema, ref: Inst.Ref) !?struct { ptr: ir.Ref, ty: Program.Scalar } {
    const binding = try s.globalBinding(ref) orelse return null;
    return .{ .ptr = try s.dataAddress(binding), .ty = .{ .integer = binding.dependency.kind.global.ty } };
}

fn dataLocal(s: *Sema, binding: Binding) !Local {
    const kind = binding.dependency.kind;
    if (kind == .global) return error.TypeMismatch;
    const ptr = try s.dataAddress(binding);
    const len = try s.coerce(.{ .literal = if (kind == .string) kind.string.bytes().len else kind.data.len() }, usize_type);
    return .{ .sequence = .{
        .elem = if (kind == .string) .{ .scalar = .{ .integer = byte } } else kind.data.elem,
        .ptr = ptr,
        .len = len,
        .array = binding.dependency.sequence_form == .array,
        .array_ptr = binding.dependency.sequence_form == .pointer,
        .sentinel = if (binding.dependency.sequence_form == .slice) null else if (kind == .string) 0 else kind.data.sentinel,
        .sentinel_binding = if (kind == .data and (kind.data.sentinel orelse 0) != 0) s.values.items[ptr].kind.data else null,
    } };
}

// Dereferencing a direct reference to an immutable binding recovers its
// value even for a comptime_int capture, which has no runtime address.
fn referencedInteger(s: *const Sema, ref: Inst.Ref) ?Operand {
    const i = ref.toIndex() orelse return null;
    const p = &s.file.program;
    if (p.tag(i) != .ref) return null;
    const local = s.locals.get(p.data(i).un_tok.operand) orelse return null;
    return if (local == .integer) local.integer else null;
}

fn derefBase(s: *Sema, ref: Inst.Ref, depth: u32) anyerror!?Local {
    if (ref.toIndex()) |i| {
        if (s.file.program.tag(i) == .field_ptr_load and !s.locals.contains(ref)) {
            const field = try s.fieldLocal(i, depth);
            return field;
        }
    }
    const local = try s.localAt(ref, depth) orelse return null;
    if (local.isC()) return .{ .pointer = try s.cSingle(local.slice_ptr) };
    return local;
}

fn localAt(s: *Sema, ref: Inst.Ref, depth: u32) anyerror!?Local {
    if (s.cursorAt(ref)) |cursor| {
        const local = try s.loadCursor(ref, cursor);
        return local;
    }
    if (try s.findLocal(ref)) |local| return local;
    const i = ref.toIndex() orelse return null;
    const p = &s.file.program;
    var base = if (p.tag(i) == .ref) p.data(i).un_tok.operand else ref;
    if (base.toIndex()) |operand| if (p.tag(operand) == .coerce_ptr_elem_ty) {
        base = p.zir.extraData(Inst.Bin, p.data(operand).pl_node.payload_index).data.rhs;
    };
    if (try s.findLocal(base)) |local| return local;
    if (base == .empty_tuple) return .{ .tuple = &.{} };
    const inst = base.toIndex() orelse return null;
    return switch (p.tag(inst)) {
        .load => blk: {
            const ptr = p.data(inst).un_node.operand;
            if (s.locals.get(ptr)) |local| if (local == .single_slot) return try s.infer(base, depth + 1, null);
            if (s.locals.get(ptr)) |local| if (local == .comptime_slice) return .{ .sequence = local.comptime_slice.value.* };
            break :blk try s.loadCursor(ptr, s.cursorAt(ptr) orelse return null);
        },
        .deref => blk: {
            const local = s.pointerLocal(p.data(inst).un_node.operand) orelse return null;
            if (local != .descriptor) return null;
            break :blk try s.loadDescriptor(local.descriptor, base);
        },
        .@"try", .try_ptr => try s.nestedTry(inst, depth),
        .call, .field_call, .builtin_call => try s.lowerCall(inst, depth),
        .ref_deref => blk: {
            if (depth >= 64) return error.ExpressionTooDeep;
            const local = try s.derefBase(p.data(inst).un_node.operand, depth + 1) orelse return null;
            if (local == .pointer or local == .descriptor) break :blk local;
            if (local == .record and local.record.borrow == .immutable_data) break :blk local;
            if (local != .sequence or !local.sequence.array_ptr) return null;
            break :blk local;
        },
        .abs, .array_init_anon, .as_node, .optional_payload_safe, .optional_payload_unsafe, .optional_payload_safe_ptr => try s.infer(base, depth + 1, null),
        .field_ptr_named, .field_ptr_named_load => try s.indexedField(inst, depth),
        .field_ptr, .field_ptr_load => blk: {
            if (depth >= 64) return error.ExpressionTooDeep;
            const field = p.zir.extraData(Inst.Field, p.data(inst).pl_node.payload_index).data;
            if (try s.localMemberValue(inst, field)) |value| break :blk value;
            if (p.tag(inst) == .field_ptr_load) break :blk try s.importedData(base);
            if (std.mem.eql(u8, p.zir.nullTerminatedString(field.field_name_start), "field_names")) {
                if (try s.infoOwner(field.lhs)) |info| {
                    if (info != .struct_info) return error.TypeMismatch;
                    break :blk .{ .field_names = info.struct_info };
                }
            }
            if (std.mem.eql(u8, p.zir.nullTerminatedString(field.field_name_start), "attrs")) {
                if (try s.infoOwner(field.lhs)) |info| {
                    break :blk .{ .pointer_attrs = try pointerAttrs(info) };
                }
            }
            const obj = try s.localAt(field.lhs, depth + 1) orelse break :blk try s.importedData(base);
            const name = p.zir.nullTerminatedString(field.field_name_start);
            if (obj == .sequence and !obj.sequence.array and std.mem.eql(u8, name, "ptr")) break :blk .{ .slice_ptr = obj.sequence.many() };
            if (obj == .tagged_field or obj == .union_value) return try s.loadVariant(obj, name);
            if (obj == .incomplete_pointer) {
                const ptr = obj.incomplete_pointer;
                const f = try s.pointerField(ptr.identity, name);
                if (f.enumeration) |e| return try s.loadTag(ptr.ptr, f.offset, e);
                const ty = f.ty.toIndex() orelse return null;
                if (f.file.program.tag(ty) == .optional_type) return null;
                // Resolve the embedded type in the file that declares the field.
                // The receiver borrows the original storage, including its constness.
                var params: NamedParams = .{ .sema = s, .file = f.file, .enclosing = null };
                const elem = try params.fileRecord(f.ty, .field) orelse return null;
                return .borrowed(.{ .elem = elem, .passing = if (ptr.writable) .writable else .read_only, .array_len = 0, .optional_c = false }, inst, try s.fieldPtr(ptr.ptr, f.offset));
            }
            if (obj == .record) {
                const ty = obj.record.ty;
                const member = ty.fields[try ty.fieldIndex(name)];
                if (member.ty == .tagged) return taggedField(obj.record, member);
                if (member.ty != .record and member.ty != .record_pointer and member.ty != .context and member.ty != .slice and member.ty != .slice_string and member.ty != .array) return null;
                return try s.recordField(obj.record, member, field.lhs, base);
            }
            if (obj != .process) return null;
            break :blk try processField(obj, name);
        },
        .tag_name => try s.tagName(inst, depth),
        .str, .embed_file => try s.stringLocal(inst),
        .decl_val, .decl_ref => try s.dataLocal(try s.bindData(.decl(try p.declName(base)), s.next_order) orelse return null),
        .elem_ptr_node, .elem_ptr_load, .slice_start, .slice_end, .slice_sentinel, .slice_length => try s.lowerSubscript(inst, depth),
        .extended => if (p.data(inst).extended.opcode == .ptr_cast_no_dest) try s.infer(base, depth + 1, null) else try s.overflowPair(inst, depth),
        .array_init, .array_init_ref, .struct_init_empty => try s.aggregateInit(inst, depth, null),
        else => null,
    };
}

fn localWord(s: *const Sema, value: Local) !struct { Program.Scalar, ir.Ref } {
    if (value == .float) return .{ .{ .float = s.values.items[value.float].width }, value.float };
    return value.scalarArgument();
}

// Fresh inline scopes copy bindings, but share outer writes.
fn bindComptimeInteger(s: *Sema, ref: Inst.Ref, literal: Number) !void {
    const cell = try s.arena.create(Number);
    cell.* = literal;
    try s.locals.put(s.arena, ref, .{ .comptime_integer = .{ .value = cell, .runtime_depth = s.runtime_depth } });
}

fn recordSource(s: *const Sema, ref: Inst.Ref) Inst.Ref {
    const i = ref.toIndex() orelse return ref;
    const p = &s.file.program;
    // A load bound to a const already took its snapshot.
    return if (p.tag(i) == .load and !s.locals.contains(ref)) p.data(i).un_node.operand else ref;
}

fn inferVariable(s: *Sema, dest: Inst.Ref, rhs: Inst.Ref) !?Variable {
    if (s.locals.get(s.recordSource(rhs))) |initial| if (initial == .record and initial.record.borrow == .none) {
        try s.bindMutableAggregate(dest, try s.recordCopy(initial.record));
        return null;
    };
    if (try s.bindInferredAggregate(dest, rhs)) return null;
    var value = try s.bindingValue(rhs, 0);
    if (value == .undef) return .{ .ty = try value.undef.scalar(), .ref = null };
    if (value == .wide) {
        try s.bindWide(dest, value.wide);
        return null;
    }
    if (value.isC()) {
        const ptr = value.slice_ptr;
        if (ptr.alignment != null) return error.UnsupportedSignature;
        const cursor = try s.newCursor(ptr.elem, if (ptr.writable) .mutable_c else .c, false);
        try s.storeCursorAddress(cursor, ptr.ptr, ptr.local_storage);
        try s.locals.put(s.arena, dest, .{ .cursor = cursor });
        return null;
    }
    if (value == .optional_single) {
        try s.bindOptionalSingle(dest, value.optional_single);
        return null;
    }
    if (value == .optional and value.optional.status != null) {
        try s.bindWideOptional(dest, value.optional);
        return null;
    }
    if (value == .overflow) {
        // Both fields are addressable and can change independently across branches.
        try s.locals.put(s.arena, dest, .{ .mutable_overflow = .{
            try s.stackInteger(value.overflow.wrapped, true),
            try s.stackInteger(.{ .ty = s.file.program.countType(.u1_type).?, .ref = value.overflow.flag }, true),
        } });
        return null;
    }
    if (value == .int_vector or value == .byte_vector) {
        try s.bindMutableAggregate(dest, value);
        return null;
    }
    if (s.type_result and value == .pointer_attrs) {
        try s.locals.put(s.arena, dest, value);
        return null;
    }
    if (literalNumber(value)) |n| {
        const p = &s.file.program;
        const alloc = p.data(dest.toIndex().?).un_node.operand.toIndex() orelse return error.UnsupportedBody;
        if (s.evaluation.depth == 0 and p.tag(alloc) != .alloc_inferred_comptime_mut) return error.UnsupportedBody;
        try s.bindComptimeInteger(dest, n);
        return null;
    }
    if (value == .sequence and value.sequence.array and !s.locals.contains(rhs) and error_flow.isCall(s.file.program.tag(rhs.toIndex().?))) {
        try s.bindMutableAggregate(dest, value);
        return null;
    }
    if (value == .record) {
        // Calls produce fresh slots and loads already took a snapshot.
        if (s.locals.contains(rhs)) return error.UnsupportedBody;
        const tag = s.file.program.tag(rhs.toIndex() orelse return error.UnsupportedBody);
        if (tag != .call and tag != .field_call and tag != .load and tag != .field_ptr_load) return error.UnsupportedBody;
        value.record.writer = dest;
        try s.locals.put(s.arena, dest, value);
        return null;
    }
    if (value == .optional_slice or (value == .sequence and !value.sequence.array and !value.sequence.array_ptr)) {
        try s.bindCursor(dest, if (value == .optional_slice) value.optional_slice else value.sequence, value == .optional_slice);
        return null;
    }
    if (value == .enum_value) {
        const e = value.enum_value;
        const variable = try Variable.fromEnum(e.ty, e.ref);
        return variable;
    }
    const ty, const ref = s.localWord(value) catch return error.UnsupportedBody;
    return .{ .ty = ty, .ref = ref };
}

const OptionalSingle = struct {
    ty: Program.Result.OptionalSingle,
    ptr: ir.Ref,
    // A C pointer can itself be zero, so ?[*c]T needs a separate tag.
    present: ?ir.Ref = null,
    local_storage: bool = false,

    fn fromLocal(value: Local) !OptionalSingle {
        return switch (value) {
            .optional_single => |v| v,
            .slice_ptr => |v| if (v.is_c) .{ .ty = .{ .child = v.elem, .writable = v.writable, .is_c = false }, .ptr = v.ptr, .local_storage = v.local_storage } else error.TypeMismatch,
            .pointer => |v| .{ .ty = .{ .child = .{ .scalar = .{ .integer = v.ty } }, .writable = v.writable, .is_c = false }, .ptr = v.ptr, .local_storage = v.local_storage },
            .incomplete_pointer => |v| if (v.base == null) .{ .ty = .{ .child = .{ .incomplete = v.identity }, .writable = v.writable, .is_c = false }, .ptr = v.ptr, .local_storage = v.local } else error.TypeMismatch,
            else => error.TypeMismatch,
        };
    }
};

fn optionalSingleValue(s: *Sema, ty: Program.Result.OptionalSingle, ref: Inst.Ref, depth: u32) !OptionalSingle {
    if (ref == .null_value) {
        const zero = try s.coerce(.{ .literal = 0 }, usize_type);
        return .{ .ty = ty, .ptr = zero, .present = if (ty.is_c) zero else null };
    }
    const operand = PointerCast.alignOperand(&s.file.program, ref) orelse ref;
    const value = try s.infer(operand, depth + 1, null);
    const erased = ty.child == .incomplete and ty.child.incomplete == null;
    if (value == .slice_ptr and erased) {
        const v = value.slice_ptr;
        if (ty.writable and !v.writable) return error.TypeMismatch;
        return .{ .ty = ty, .ptr = v.ptr, .local_storage = v.local_storage };
    }
    const source = try OptionalSingle.fromLocal(value);
    if (source.ty.is_c and !ty.is_c) return error.TypeMismatch;
    if ((!erased and !ty.child.same(source.ty.child)) or (ty.writable and !source.ty.writable)) return error.TypeMismatch;
    if (value.isC()) try checkAlignment(ty.child, value.slice_ptr.alignment, null);
    const present = if (ty.is_c) source.present orelse try s.coerce(.{ .literal = 1 }, usize_type) else null;
    return .{ .ty = ty, .ptr = source.ptr, .present = present, .local_storage = source.local_storage };
}

fn storeOptionalSingle(s: *Sema, dest: ir.Ref, value: OptionalSingle) !void {
    _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = dest, .offset = 0, .value = value.ptr } } });
    if (value.present) |tag| _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = dest, .offset = 8, .value = tag } } });
}

fn bindOptionalSingle(s: *Sema, ref: Inst.Ref, value: OptionalSingle) !void {
    const slot = try s.arena.create(OptionalSingle);
    slot.* = value;
    slot.ptr = try s.stackSpace(.{ .size = if (value.ty.is_c) 16 else 8, .alignment = 8 });
    try s.storeOptionalSingle(slot.ptr, value);
    try s.locals.put(s.arena, ref, .{ .single_slot = slot });
}

// Keep the payload and status together across branches and loop backedges.
fn bindWideOptional(s: *Sema, ref: Inst.Ref, opt: Local.Optional) !void {
    if (opt.ty != .integer) return error.UnsupportedSignature;
    const ptr = try s.stackSpace(.{ .size = 16, .alignment = 8 });
    try s.storeOptional(ptr, 0, opt);
    try s.locals.put(s.arena, ref, .{ .wide_slot = .{ .ptr = ptr, .ty = opt.ty.integer } });
}

// Return the resolved type to the scalar path only when no local was bound.
fn bindTypedLocal(s: *Sema, target: Inst.Ref, store: Inst.Bin) !?Program.TypeValue {
    const p = &s.file.program;
    const operand = try p.typeOperand(target);
    if (try p.optionalPointer(operand)) |opt| {
        switch (opt) {
            .optional_single => |ty| try s.bindOptionalSingle(store.lhs, try s.optionalSingleValue(ty, store.rhs, 0)),
            .optional_slice => |slice| try s.bindCursor(store.lhs, try s.optionalSliceValue(slice, store.rhs, 0), true),
            else => return error.UnsupportedSignature,
        }
        return null;
    }
    const cursor = if (try pointer.decode(&p.zir, operand)) |ptr| blk: {
        if (ptr.passing.isSlice()) {
            const query: LayoutQuery = .{ .sema = s, .file = s.file };
            break :blk try s.newCursor(try query.element(ptr.elem), ptr.passing, false);
        }
        const child = try s.boundType(ptr.elem);
        if (child != .ref) return error.UnsupportedSignature;
        break :blk try s.newCursor(.{ .scalar = .{ .integer = try child.integer() } }, ptr.passing, false);
    } else blk: {
        const local = try s.typeBinding(target);
        if (local == .enum_type) {
            if (p.addresses.contains(store.lhs)) return error.UnsupportedBody;
            // A cast in the initializer queries its result location's enum.
            try s.variables.put(s.arena, store.lhs, try Variable.fromEnum(local.enum_type, null));
            try s.assign(store, null);
            return null;
        }
        if (local != .type_value) return error.TypeMismatch;
        const bound = local.type_value;
        if (bound != .pointer) return bound;
        const info = bound.pointer;
        if (info.attrs.alignment != null) return error.UnsupportedSignature;
        break :blk try s.newCursor(.{ .scalar = .{ .integer = info.child } }, info.passing(), false);
    };
    try s.storePointer(cursor, store.rhs);
    try s.locals.put(s.arena, store.lhs, .{ .cursor = cursor });
    return null;
}

fn storePointer(s: *Sema, cursor: *Cursor, rhs: Inst.Ref) !void {
    if (cursor.passing.isSlice()) {
        const seq = if (cursor.optional)
            try s.optionalSliceValue(.{ .elem = cursor.elem, .passing = cursor.passing }, rhs, 0)
        else
            try s.sequenceArgument(rhs, cursor.elem, cursor.passing, 0);
        return s.storeCursor(cursor, seq);
    }
    if (rhs == .undef) return s.poison(cursor.slot, try s.coerce(.{ .literal = 8 }, usize_type));
    if (cursor.passing.isMany()) {
        const ptr = (try s.manyArgument(rhs, cursor.elem, cursor.passing, null, 0)).slice_ptr;
        return s.storeCursorAddress(cursor, ptr.ptr, ptr.local_storage);
    }
    const source = try s.pointerValue(rhs, 0);
    const ptr = try source.coerceTo(cursor.elem.scalar.integer, cursor.passing == .writable);
    try s.storeCursorAddress(cursor, ptr.ptr, ptr.local_storage);
}

fn newCursor(s: *Sema, elem: Program.Element, passing: pointer.Passing, optional: bool) !*Cursor {
    const cursor = try s.arena.create(Cursor);
    cursor.* = .{
        .slot = try s.stackSpace(.{ .size = if (passing.isSlice()) 16 else 8, .alignment = 8 }),
        .elem = elem,
        .passing = passing,
        .optional = optional,
    };
    return cursor;
}

fn bindCursor(s: *Sema, ref: Inst.Ref, seq: Sequence, optional: bool) !void {
    if (seq.alignment != null) return error.UnsupportedSignature;
    const cursor = try s.newCursor(seq.elem, try seq.slicePassing(), optional);
    try s.storeCursor(cursor, seq);
    try s.locals.put(s.arena, ref, .{ .cursor = cursor });
}

fn cursorAt(s: *const Sema, ref: Inst.Ref) ?*Cursor {
    const local = s.locals.get(ref) orelse return null;
    return if (local == .cursor) local.cursor else null;
}

fn storeCursorAddress(s: *Sema, cursor: *Cursor, ptr: ir.Ref, local_storage: bool) !void {
    cursor.local_storage = cursor.local_storage or local_storage;
    _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = cursor.slot, .offset = 0, .value = ptr } } });
}

fn storeCursor(s: *Sema, cursor: *Cursor, seq: Sequence) !void {
    try s.storeCursorAddress(cursor, seq.ptr, seq.local_storage);
    _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = cursor.slot, .offset = 8, .value = seq.len } } });
}

fn loadCursor(s: *Sema, ref: Inst.Ref, cursor: *const Cursor) !Local {
    const ptr = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = cursor.slot, .offset = 0 } } });
    if (cursor.passing == .writable or cursor.passing == .read_only) return .{ .pointer = .{
        .ty = cursor.elem.scalar.integer,
        .ptr = ptr,
        .writable = cursor.passing == .writable,
        .local_storage = cursor.local_storage,
    } };
    if (cursor.passing.isMany()) return .{ .slice_ptr = .{
        .elem = cursor.elem,
        .ptr = ptr,
        .is_c = cursor.passing.isC(),
        .terminated = cursor.passing.terminated(),
        .writable = cursor.passing.isMutableMany(),
        .local_storage = cursor.local_storage,
    } };
    const seq: Sequence = .{
        .elem = cursor.elem,
        .ptr = ptr,
        .len = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = cursor.slot, .offset = 8 } } }),
        .array = false,
        .sentinel = if (cursor.passing.terminated()) 0 else null,
        .writer = if (cursor.passing.isMutableSlice()) ref else .none,
        .local_storage = cursor.local_storage,
    };
    return if (cursor.optional) .{ .optional_slice = seq } else .{ .sequence = seq };
}

fn unwrapLiteral(s: *Sema, value: ?Literal, node: Ast.Node.Index) !Local {
    if (value) |n| return .{ .integer = .{ .literal = n } };
    s.report(s.file, s.file.program.tree.nodeToSpan(node), .{ .lowering = "unable to unwrap null" });
    return error.ComptimeError;
}

fn optionalLiteral(s: *Sema, ref: Inst.Ref, depth: u32) anyerror!?Literal {
    return switch (try s.infer(ref, depth, null)) {
        .null_value => null,
        .optional_literal => |n| n,
        .integer => |n| s.knownInt(n) orelse return error.RuntimeArgument,
        else => error.TypeMismatch,
    };
}

fn optionalValue(s: *Sema, payload: Program.Payload, ref: Inst.Ref, depth: u32) !Local.Optional {
    if (payload == .integer and payload.integer == Program.zero_bit) return error.UnsupportedSignature;
    if (payload.scalar().storage() == .qword) return s.wideOptionalValue(payload, ref, depth);
    return .{ .ty = payload, .ref = try s.scalarValue(.{ .optional = payload }, ref, depth) };
}

fn optionalBits(s: *const Sema, value: Local.Optional) !?u64 {
    const word = s.values.items[value.ref].kind;
    if (word != .constant) return error.RuntimeArgument;
    if (value.status) |status| {
        const tag = s.values.items[status].kind;
        if (tag != .constant) return error.RuntimeArgument;
        return if (tag.constant == 0) word.constant else null;
    }
    return if (word.constant == 1) null else word.constant >> 8;
}

fn wideOptionalValue(s: *Sema, payload: Program.Payload, ref: Inst.Ref, depth: u32) !Local.Optional {
    return s.splitOptionalOperand(payload, try s.infer(ref, depth, payload.scalar()));
}

fn splitOptionalOperand(s: *Sema, payload: Program.Payload, value: Local) !Local.Optional {
    if (value == .pointer_alignment and payload == .integer and payload.integer == usize_type) {
        const bits = if (value.pointer_alignment) |a| a.toByteUnits() else null;
        return (try s.optionalConstant(.{ .ty = usize_type, .bits = bits })).optional;
    }
    if (value == .optional) {
        const opt = value.optional;
        if (!std.meta.eql(opt.ty, payload)) return error.TypeMismatch;
        if (opt.status != null) return opt;
        return .{
            .ty = payload,
            .ref = try s.unpackPayload(opt.ref, payload.scalar().storage()),
            .status = try s.intCast(.typed(usize_type, opt.ref), byte, false),
        };
    }
    return .{
        .ty = payload,
        .ref = if (value == .null_value) try s.coerce(.{ .literal = 0 }, payload.scalar().storage().integer()) else try s.payloadBits(payload, value),
        .status = try s.coerce(.{ .literal = @intFromBool(value == .null_value) }, byte),
    };
}

fn optionalOperand(s: *Sema, payload: Program.Payload, value: Local) !ir.Ref {
    // Packed null is distinct even from a present zero.
    if (value == .null_value) return s.coerce(.{ .literal = 1 }, ir.Width.qword.integer());
    if (value == .optional and std.meta.eql(value.optional.ty, payload)) return value.optional.ref;
    return s.packPayload(try s.payloadBits(payload, value));
}

fn payloadBits(s: *Sema, payload: Program.Payload, value: Local) !ir.Ref {
    return switch (payload) {
        .boolean => if (value == .boolean) value.boolean else return error.TypeMismatch,
        .integer => |int| if (value == .integer) try s.coerce(value.integer, int) else return error.TypeMismatch,
        .float => |width| try s.coerceFloat(value, width),
    };
}

fn scalarValue(s: *Sema, ty: Program.Scalar, ref: Inst.Ref, depth: u32) anyerror!ir.Ref {
    if (ty == .float) return s.coerceFloat(try s.infer(ref, depth, ty), ty.float);
    if (ty == .optional) {
        const payload = ty.optional;
        const value = try s.infer(ref, depth, payload.scalar());
        return s.optionalOperand(payload, value);
    }
    if (ty == .boolean) return s.boolValue(ref, depth) catch |err| return s.scalarFailure(err, ty, ref);
    const operand = s.expression(ref, depth, ty.integer) catch |err| return s.scalarFailure(err, ty, ref);
    return s.coerce(operand, ty.integer);
}

fn stackSpace(s: *Sema, layout: Layout) !ir.Ref {
    // Zero-bit values can be borrowed but need no storage. Match Zig Debug's address.
    if (layout.size == 0) return s.coerce(.{ .literal = std.mem.alignForward(u64, 0xaaaa_aaaa_aaaa_aaaa, layout.alignment) }, usize_type);
    return s.add(.{ .width = .qword, .kind = .{ .alloc = layout } });
}

fn borrowVariable(s: *Sema, ref: Inst.Ref, value: Variable) !void {
    if (value.ty != .integer or value.enum_type != null or value.packed_type != null) return error.UnsupportedBody;
    const ptr = try s.stackInteger(.{ .ty = value.ty.integer, .ref = value.ref.? }, true);
    try s.locals.put(s.arena, ref, .{ .pointer = ptr });
}

fn stackInteger(s: *Sema, value: Typed, writable: bool) !Pointer {
    const scalar: Program.Scalar = .{ .integer = value.ty };
    const ptr = try s.stackSpace(scalar.layout());
    _ = try s.add(.{ .width = scalar.storage(), .kind = .{ .store = .{ .ptr = ptr, .offset = 0, .value = value.ref } } });
    return .{ .ty = value.ty, .ptr = ptr, .writable = writable, .local_storage = true };
}

fn pointerBase(s: *const Sema, ref: Inst.Ref) Inst.Ref {
    const p = &s.file.program;
    const i = ref.toIndex() orelse return ref;
    return if (p.tag(i) == .ref_deref) p.data(i).un_node.operand else ref;
}

fn pointerLocal(s: *const Sema, ref: Inst.Ref) ?Local {
    return s.locals.get(s.pointerBase(ref));
}

fn pointerAt(s: *const Sema, ref: Inst.Ref) ?Pointer {
    const local = s.pointerLocal(ref) orelse return null;
    return if (local == .pointer) local.pointer else null;
}

const ElementAddress = union(enum) {
    integer: Pointer,
    boolean: struct { ptr: ir.Ref, writable: bool },
    slice: Descriptor,
    record: struct { ptr: ir.Ref, ty: *const Program.Record },
};

// A store can use an unaligned address. A *T borrow promises natural alignment.
const ElementUse = enum { store, borrow };

fn checkedElement(s: *Sema, target: Inst.Bin, depth: u32, use: ElementUse) !ElementAddress {
    const base = try s.localAt(target.lhs, depth + 1) orelse return error.TypeMismatch;
    if (base == .mutable_overflow) return .{ .integer = base.mutable_overflow[try s.tupleIndex(target.rhs, depth, 2)] };
    const index = try s.coerce(try s.expression(target.rhs, depth + 1, usize_type), usize_type);
    if (base == .slice_ptr) {
        const ptr = base.slice_ptr;
        if (ptr.elem != .scalar or ptr.elem.scalar != .integer) return error.TypeMismatch;
        if (use == .borrow and underaligned(ptr.elem, ptr.alignment)) return error.TypeMismatch;
        if (ptr.is_c) try s.rejectAddress(.eq, ptr.ptr);
        if (ptr.extent) |limit| try s.checkBound(index, .lt, limit);
        return .{ .integer = .{ .ptr = try s.indexPtr(ptr.ptr, index, ptr.elem.layout().size), .ty = ptr.elem.scalar.integer, .writable = ptr.writable, .local_storage = ptr.local_storage } };
    }
    if (base != .sequence) return error.TypeMismatch;
    const seq = base.sequence;
    try s.checkBound(index, if (seq.sentinel != null) .lte else .lt, seq.len);
    if (seq.elem == .record) {
        if (!writableElement(seq, target.lhs) or underaligned(seq.elem, seq.alignment)) return error.TypeMismatch;
        if (!seq.local_storage and seq.elem.record.hasBorrow(.any)) return error.UnsupportedBody;
        return .{ .record = .{ .ptr = try s.elementPtr(seq, index), .ty = seq.elem.record } };
    }
    if (seq.elem == .slice) {
        if (use == .borrow and underaligned(seq.elem, seq.alignment)) return error.TypeMismatch;
        // An independently addressable slot can receive unrelated data.
        if (seq.descriptorTable()) |table| if (s.scratch_tables.getPtr(table)) |scratch| try scratch.write(null);
        return .{ .slice = .{
            .ptr = try s.elementPtr(seq, index),
            .child = seq.elem.slice,
            .writable = writableElement(seq, target.lhs),
            .ownership = if (seq.array and seq.local_storage) .owned else .borrowed,
            .local_storage = seq.local_storage,
            .table = seq.descriptorTable(),
        } };
    }
    if (seq.elem == .scalar and seq.elem.scalar == .boolean) return .{ .boolean = .{ .ptr = try s.elementPtr(seq, index), .writable = writableElement(seq, target.lhs) } };
    return .{ .integer = try s.integerElement(seq, target.lhs, index, use) };
}

fn cSingle(s: *Sema, ptr: Many) !Pointer {
    if (ptr.elem != .scalar or ptr.elem.scalar != .integer or underaligned(ptr.elem, ptr.alignment)) return error.TypeMismatch;
    try s.rejectAddress(.eq, ptr.ptr);
    return .{ .ptr = ptr.ptr, .ty = ptr.elem.scalar.integer, .writable = ptr.writable, .local_storage = ptr.local_storage };
}

fn pointerValue(s: *Sema, ref: Inst.Ref, depth: u32) anyerror!Pointer {
    if (s.pointerLocal(ref)) |local| if (local.isC()) return s.cSingle(local.slice_ptr);
    if (ref.toIndex()) |i| if (switch (s.file.program.tag(i)) {
        .field_ptr, .load, .as_node, .call, .field_call, .builtin_call => true,
        else => false,
    }) {
        const address = try s.infer(ref, depth + 1, null);
        if (address.isC()) return s.cSingle(address.slice_ptr);
        if (address != .pointer) return error.TypeMismatch;
        return address.pointer;
    };
    return try s.scalarBorrow(ref, depth) orelse error.TypeMismatch;
}

fn scalarBorrow(s: *Sema, ref: Inst.Ref, depth: u32) anyerror!?Pointer {
    if (s.pointerAt(ref)) |ptr| return ptr;
    if (s.elementTarget(ref)) |target| {
        const addr = try s.checkedElement(target, depth, .borrow);
        if (addr != .integer) return error.TypeMismatch;
        return addr.integer;
    }
    const operand = s.referencedInteger(ref) orelse return null;
    if (operand != .value) return null;
    const value = operand.value;
    return .{ .ptr = value.address orelse return error.TypeMismatch, .ty = value.ty, .writable = false, .local_storage = true };
}

fn alignedPointerType(s: *Sema, ty: @FieldType(Inst.Data, "ptr_type")) anyerror!pointer.Info {
    const p = &s.file.program;
    const ptr = try pointer.aligned(&p.zir, ty);
    const child = try (try s.boundType(ptr.child)).integer();
    return ptr.resolve(child, try s.explicitAlignment(ptr.alignment));
}

fn explicitAlignment(s: *Sema, ref: Inst.Ref) !std.mem.Alignment {
    const previous = s.comptime_argument;
    defer s.comptime_argument = previous;
    s.comptime_argument = true;
    return s.pointerAlignment(try s.file.program.typeOperand(ref), 0);
}

// @Pointer takes an optional child value. AstGen places the implicit
// coercion inside each arm; only the selected arm supplies the sentinel.
fn pointerTerminated(s: *Sema, ref: Inst.Ref, child: Int, depth: u32) !bool {
    const p = &s.file.program;
    var sentinel = try Program.generic.castTarget(p.zir, ref);
    if (sentinel.toIndex()) |block| if (p.tag(block) == .block) {
        const cond = try p.conditional(block);
        const condition = try p.scalarResult(p.blockBody(block), cond.condition);
        const edge = try s.branch(condition, depth);
        if (edge != .known) return error.RuntimeArgument;
        const arm = if (edge.known) cond.yes else cond.no;
        for (arm[0 .. arm.len - 1]) |inst| switch (p.tag(inst)) {
            .dbg_stmt, .as_node, .int => {},
            else => return error.UnsupportedSignature,
        };
        sentinel = try p.result(arm);
    };
    if (sentinel.toIndex()) |i| if (p.tag(i) == .as_node) {
        const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
        if (cast.dest_type.toIndex()) |dest| if (p.tag(dest) == .extended and p.data(dest).extended.opcode == .reify_pointer_sentinel_ty) {
            sentinel = cast.operand;
        };
    };
    if (sentinel == .null_value) return false;
    if (try s.findLocal(sentinel)) |value| if (value == .optional) {
        const opt = value.optional;
        if (opt.ty != .integer or opt.ty.integer != child) return error.TypeMismatch;
        const bits = try s.optionalBits(opt) orelse return false;
        if (bits != 0) return error.UnsupportedSignature;
        return true;
    };
    try s.requireZeroSentinel(sentinel, depth);
    return true;
}

fn pointerAlignment(s: *Sema, ref: Inst.Ref, depth: u32) !std.mem.Alignment {
    const n = s.knownInt(try s.expression(ref, depth, usize_type)) orelse return error.RuntimeArgument;
    return pointer.byteAlignment(n);
}

fn underaligned(elem: Program.Element, alignment: ?std.mem.Alignment) bool {
    return if (alignment) |a| a.toByteUnits() < elem.layout().alignment else false;
}

const PointerCast = struct {
    dest: Inst.Ref,
    source: Inst.Ref,
    flags: Inst.FullPtrCastFlags,

    fn alignOperand(p: *const Program, ref: Inst.Ref) ?Inst.Ref {
        const i = ref.toIndex() orelse return null;
        if (p.tag(i) != .extended) return null;
        const ext = p.data(i).extended;
        const flags: Inst.FullPtrCastFlags = .{ .align_cast = true };
        if (ext.opcode != .ptr_cast_full or ext.small != @as(u5, @bitCast(flags))) return null;
        return p.zir.extraData(Inst.BinNode, ext.operand).data.rhs;
    }

    // A byte view of an erased address needs no alignment increase.
    fn bytePointer(cast: PointerCast, p: *const Program, source: Local) !?Local {
        const erased = source == .incomplete_pointer and source.incomplete_pointer.identity == null;
        if (!erased and source != .pointer) return null;
        const target = (pointer.decode(&p.zir, cast.dest) catch return null) orelse return null;
        if (target.elem != .u8_type or target.passing.terminated() or target.passing.isSlice()) return null;
        if (target.passing.isMany() and !erased) return null;
        const v = try OptionalSingle.fromLocal(source);
        const writable = target.passing == .writable or target.passing.isMutableMany();
        if (writable and !v.ty.writable and !cast.flags.const_cast) return error.TypeMismatch;
        if (target.passing.isMany()) return .{ .slice_ptr = .{ .elem = .byte, .ptr = v.ptr, .is_c = target.passing.isC(), .writable = writable, .local_storage = v.local_storage } };
        return .{ .pointer = .{ .ty = byte, .ptr = v.ptr, .writable = writable, .local_storage = v.local_storage } };
    }

    fn read(p: *const Program, ref: Inst.Ref) ?PointerCast {
        const i = ref.toIndex() orelse return null;
        if (p.tag(i) == .ptr_cast) {
            const bin = p.storeOperands(i);
            return .{ .dest = bin.lhs, .source = bin.rhs, .flags = .{ .ptr_cast = true } };
        }
        if (p.tag(i) != .extended) return null;
        const ext = p.data(i).extended;
        if (ext.opcode != .ptr_cast_full) return null;
        const flags: Inst.FullPtrCastFlags = @bitCast(@as(u5, @intCast(ext.small)));
        if (!flags.ptr_cast or flags.volatile_cast or flags.addrspace_cast) return null;
        const bin = p.zir.extraData(Inst.BinNode, ext.operand).data;
        return .{ .dest = bin.lhs, .source = bin.rhs, .flags = flags };
    }

    fn contextual(cast: PointerCast, s: *Sema, arg: Inst.Ref, elem: Program.Element, passing: pointer.Passing, alignment: ?std.mem.Alignment, depth: u32) !Local {
        switch (s.file.program.tag(cast.dest.toIndex() orelse return error.UnsupportedExpression)) {
            .ret_type, .call, .field_call => {},
            else => return error.UnsupportedExpression,
        }
        if (elem != .scalar or elem.scalar != .integer) return error.UnsupportedExpression;
        const target = try pointer.Info.fromPassing(elem.scalar.integer, passing, alignment);
        return s.pointerCast(arg, target, try s.infer(cast.source, depth + 1, null), cast.flags);
    }
};

fn pointerCast(s: *Sema, owner: Inst.Ref, target: pointer.Info, source: Local, flags: Inst.FullPtrCastFlags) !Local {
    if (target.terminated) return error.UnsupportedExpression;
    var view: Many = switch (source) {
        .descriptor => |slot| blk: {
            if (target.size != .slice) return error.TypeMismatch;
            const elem: Program.Element = .{ .slice = slot.child };
            break :blk .{
                .elem = .{ .scalar = .{ .integer = byte } },
                .ptr = slot.ptr,
                .extent = try s.coerce(.{ .literal = elem.layout().size }, usize_type),
                .alignment = .fromByteUnits(elem.layout().alignment),
                .writable = slot.writable,
                .local_storage = true,
            };
        },
        .sequence => |seq| blk: {
            if (seq.array) return error.UnsupportedSignature;
            var ptr = seq.many();
            ptr.extent = seq.len;
            break :blk ptr;
        },
        .pointer => |ptr| .{
            .elem = .{ .scalar = .{ .integer = ptr.ty } },
            .ptr = ptr.ptr,
            .extent = try s.coerce(.{ .literal = 1 }, usize_type),
            .writable = ptr.writable,
            .local_storage = ptr.local_storage,
        },
        .slice_ptr => |ptr| if (target.size != .slice) ptr else return error.TypeMismatch,
        else => return error.TypeMismatch,
    };
    const from = try view.info();
    if (!target.attrs.is_const and from.attrs.is_const and !flags.const_cast) return error.TypeMismatch;
    const between_slices = target.size == .slice and source == .sequence and !source.sequence.array_ptr;
    if (target.alignment() > from.alignment()) {
        if (!flags.align_cast) return error.TypeMismatch;
        try s.requireCastAlignment(view.ptr, if (between_slices) source.sequence.len else null, target.alignment());
    }
    const elem: Program.Element = .{ .scalar = .{ .integer = target.child } };
    // Only a slice promises that its elements cover every source byte.
    if (view.extent) |n| {
        const old = view.elem.layout().size;
        const new = elem.layout().size;
        if (old > new) view.extent = (try s.binary(.mul, usize_type, .typed(usize_type, n), .{ .literal = old / new })).value.ref;
        if (old < new) {
            const op: ir.Op = if (target.size == .slice) .div_exact else .div;
            // A fixed-length subslice still has a runtime address. An invalid
            // size traps only when the cast runs, unlike a pointer to [N]T.
            const count = if (between_slices and s.values.items[n].kind == .constant and
                s.values.items[n].kind.constant % (new / old) != 0 and try s.staticAddress(view.ptr) == null)
                try s.runtimeValue(n)
            else
                n;
            view.extent = (try s.binary(op, usize_type, .typed(usize_type, count), .{ .literal = new / old })).value.ref;
        }
    }
    view.elem = elem;
    view.terminated = false;
    view.alignment = target.attrs.alignment;
    view.writable = !target.attrs.is_const;
    if (view.is_c and target.size != .c) try s.rejectAddress(.eq, view.ptr);
    view.is_c = target.size == .c;
    if (target.size != .slice) return .{ .slice_ptr = view };
    return .{ .sequence = .{
        .elem = elem,
        .ptr = view.ptr,
        .len = view.extent.?,
        .array = false,
        .alignment = view.alignment,
        .writer = if (view.writable) owner else .none,
        .local_storage = view.local_storage,
    } };
}

const AlignedLocal = struct { ty: ?Inst.Ref, alignment: std.mem.Alignment, is_const: bool };

fn alignedLocal(s: *Sema, alloc: Inst.Index) !AlignedLocal {
    const p = &s.file.program;
    const ext = p.data(alloc).extended;
    const flags: Inst.AllocExtended.Small = @bitCast(ext.small);
    if (!flags.has_align or flags.is_comptime) return error.UnsupportedBody;
    const extra = p.zir.extraData(Inst.AllocExtended, ext.operand);
    const refs = p.zir.refSlice(extra.end, if (flags.has_type) 2 else 1);
    return .{
        .ty = if (flags.has_type) refs[0] else null,
        .alignment = try s.explicitAlignment(refs[refs.len - 1]),
        .is_const = flags.is_const,
    };
}

fn alignArray(s: *Sema, value: *Local, alignment: std.mem.Alignment) !void {
    if (value.* != .sequence or !value.sequence.array or !value.sequence.local_storage) return error.UnsupportedBody;
    // A zero-byte initializer has an address but no slot to realign. An
    // empty array with a sentinel still owns storage for that element.
    const storage = &s.values.items[value.sequence.ptr].kind;
    const boundary = alignment.toByteUnits();
    if (storage.* == .constant) {
        value.sequence.ptr = try s.stackSpace(.{ .size = 0, .alignment = @intCast(boundary) });
    } else {
        if (storage.* != .alloc) return error.UnsupportedBody;
        storage.alloc.alignment = @intCast(boundary);
    }
    value.sequence.alignment = alignment;
}

fn localArrayType(s: *Sema, ref: Inst.Ref) !?Program.ArrayType {
    const i = ref.toIndex() orelse return null;
    if (isTypeQuery(&s.file.program, i)) try s.bindLocal(ref);
    const local = try s.findLocal(ref) orelse return null;
    return if (local == .type_value and local.type_value == .array) local.type_value.array else null;
}

fn isArrayType(s: *Sema, i: Inst.Index) !bool {
    const tag = s.file.program.tag(i);
    return tag == .array_type or tag == .array_type_sentinel or try s.localArrayType(i.toRef()) != null;
}

fn undefinedAggregate(s: *Sema, ty: Inst.Ref) !?Local {
    const p = &s.file.program;
    const i = (try p.typeOperand(ty)).toIndex() orelse return null;
    if (!try s.isArrayType(i)) {
        const local = if (p.tag(i) == .extended or p.tag(i) == .decl_val) try p.recordType(i) else null;
        const record = local orelse try s.tryImportRecord(i.toRef()) orelse return null;
        if (local != null) _ = try s.observeRecord(record);
        return .{ .record = .{ .ty = record, .ptr = try s.stackSpace(record.layout) } };
    }
    const query: LayoutQuery = .{ .sema = s, .file = s.file };
    const spec = try query.arraySpec(i.toRef());
    const seq = try s.arrayStorage(spec.elem, spec.len, spec.sentinel);
    if (spec.elem == .slice) try s.scratch_tables.put(s.arena, seq.descriptorTable().?, .fresh);
    return .{ .sequence = seq };
}

fn arrayStorage(s: *Sema, elem: Program.Element, len: u64, sentinel: ?u64) !Sequence {
    try s.observeElement(elem);
    const layout = try elem.layout().array(try Program.Array.storageCount(len, sentinel));
    return .{
        .ptr = try s.stackSpace(layout),
        .len = try s.coerce(.{ .literal = len }, usize_type),
        .elem = elem,
        .array = true,
        .sentinel = sentinel,
        .local_storage = true,
    };
}

// AstGen can reuse a const initializer's ZIR for `var b = a`. Snapshot
// the bound array instead of replaying the initializer's effects.
fn boundArray(s: *Sema, rhs: Inst.Ref) ?Sequence {
    const value = s.locals.get(rhs) orelse return null;
    if (value != .sequence or !value.sequence.array) return null;
    const elem = value.sequence.elem;
    return if (elem == .slice or elem == .scalar) value.sequence else null;
}

fn bindInferredAggregate(s: *Sema, ref: Inst.Ref, rhs: Inst.Ref) !bool {
    const i = rhs.toIndex() orelse return false;
    const p = &s.file.program;
    const tag = p.tag(i);
    if (s.boundArray(rhs)) |seq| {
        try s.bindMutableAggregate(ref, try s.arrayCopy(seq));
        return true;
    }
    if (tag == .as_node and !s.locals.contains(rhs)) {
        const as = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
        const op = as.operand.toIndex() orelse return false;
        const value = switch (p.tag(op)) {
            .bitcast => try s.arrayBitCast(as.dest_type, op) orelse return false,
            .splat => try s.arraySplat(as.dest_type, op, 0) orelse return false,
            .abs, .load => blk: {
                const target = as.dest_type.toIndex() orelse return false;
                if (p.tag(target) != .array_type) return false;
                break :blk try s.checkArrayValue(as.dest_type, try s.infer(as.operand, 0, null));
            },
            else => return false,
        };
        try s.bindMutableAggregate(ref, value);
        return true;
    }
    if (tag != .array_init and tag != .struct_init_empty and tag != .struct_init and tag != .union_init) return false;
    if (s.locals.contains(rhs)) return error.UnsupportedBody;
    try s.bindMutableAggregate(ref, try s.aggregateInit(i, 0, null));
    return true;
}

fn bindMutableAggregate(s: *Sema, ref: Inst.Ref, initial: Local) !void {
    var value = initial;
    switch (value) {
        .packed_value => |v| {
            if (s.file.program.addresses.contains(ref)) return error.UnsupportedBody;
            return s.variables.put(s.arena, ref, .{ .ty = .{ .integer = v.ty.carrier }, .packed_type = v.ty, .ref = v.ref });
        },
        .record => value.record.writer = ref,
        .union_value => {},
        .int_vector, .byte_vector => value = .{ .vector_storage = try s.vectorArray(initial) },
        .sequence => |seq| {
            if (seq.elem == .type_value) return error.UnsupportedBody;
            value.sequence.writer = ref;
        },
        else => return error.UnsupportedBody,
    }
    try s.locals.put(s.arena, ref, value);
}

fn pointee(s: *Sema, record: *const Program.Record, target: ?names.Path) !*const Program.Record {
    const path = target orelse return record;
    const child = try s.importRecord(path, s.next_order, null, .{ .field = try s.observeRecord(record) });
    s.next_order += 1;
    return child;
}

fn importRecord(s: *Sema, target: names.Path, order: u32, previous: ?u32, scope: ImportRead.LayoutScope) !*const Program.Record {
    var reached: std.ArrayList(Files.Namespace) = .empty;
    var origin: Files.Origin = .empty;
    // A projected field's alias belongs to its declaring file, including on replay.
    const owner = if (scope == .field) s.files.by_path.get(s.reads.items[scope.field].fact.record.file).? else s.file;
    const ns = try s.files.bind(.alias, s.arena, owner, target, &reached, &origin) orelse return error.UnsupportedSignature;
    const file = s.files.by_path.values()[ns.file];
    const record = try file.program.recordType(ns.container) orelse try PointerLayout.valueRecord(s, ns, &reached) orelse return error.UnsupportedSignature;
    try s.trackLayout(target, order, previous, scope, record, reached.items);
    return record;
}

fn trackLayout(s: *Sema, target: names.Path, order: u32, previous: ?u32, scope: ImportRead.LayoutScope, record: *const Program.Record, reached: []const Files.Namespace) !void {
    const index = if (previous) |index| blk: {
        const read = &s.reads.items[index];
        if (!read.fact.record.same(record)) return error.TypeMismatch;
        read.* = .layout(record, s.caller.decl);
        break :blk index;
    } else try s.observeRecord(record);
    try s.imports.append(s.arena, .{
        .read = .{ .target = target, .order = order, .query = .{ .layout = .{ .index = index, .scope = scope } }, .result = true },
        .reached = reached,
    });
}

fn tryImportRecord(s: *Sema, ref: Inst.Ref) !?*const Program.Record {
    const target = try s.importPath(ref) orelse return null;
    return s.recordFromPath(target);
}

fn recordFromPath(s: *Sema, target: names.Path) !?*const Program.Record {
    const record = s.importRecord(target, s.next_order, null, .value) catch |err| switch (err) {
        // A field may instead name a scalar type, such as @typeInfo(V).vector.child.
        error.ExpectedNamespace, error.UnsupportedSignature => return null,
        else => return err,
    };
    s.next_order += 1;
    return record;
}

// Resolve body-local types from this revision's ZIR, not the enclosing
// function's locals, which may have been replayed. Factories bind their own
// captures and need the specialization as well as the declaration.
fn localTypeOperand(s: *Sema, ty: Inst.Ref) !Inst.Ref {
    const p = &s.file.program;
    const ref = try p.typeOperand(ty);
    const i = ref.toIndex() orelse return ref;
    if (p.tag(i) != .extended) return ref;
    const ext = p.data(i).extended;
    const scope = s.caller.enclosing orelse return if (ext.opcode == .this) Inst.Index.main_struct_inst.toRef() else ref;
    if (scope.factory != null) return ref;
    if (ext.opcode == .this) return scope.owner.toRef();
    if (ext.opcode != .closure_get) return ref;
    const capture = namespace.captures(&p.zir, scope.owner)[ext.small].unwrap();
    if (capture != .instruction) return ref;
    const owner = namespace.structIndex(&p.zir, capture.instruction.toRef()) orelse return ref;
    return owner.toRef();
}

fn recordElement(s: *Sema, ty: Inst.Ref) !Program.Element {
    const p = &s.file.program;
    if (try s.localRecord(ty)) |record| return .{ .record = record };
    const ref = try s.localTypeOperand(ty);
    return p.element(ref) catch |err| {
        if (err != error.ExpectedName and err != error.UnsupportedSignature) return err;
        return .{ .record = try s.tryImportRecord(ref) orelse return err };
    };
}

fn vectorLen(value: Local) u32 {
    return if (value == .int_vector) @intCast(value.int_vector.refs.len) else @backingInt(value.byte_vector.mask_width);
}

fn vectorInt(value: Local) Int {
    return if (value == .int_vector) value.int_vector.lane else value.byte_vector.lane;
}

fn vectorLane(s: *Sema, value: Local, index: u32) !ir.Ref {
    if (value == .int_vector) return value.int_vector.refs[index];
    const operand = value.byte_vector.operand;
    return switch (operand.kind) {
        .splat => operand.ref,
        .address => try s.add(.{ .width = .byte, .kind = .{ .load = .{ .ptr = operand.ref, .offset = index } } }),
    };
}

// A vector load captures every lane before another operand can mutate the source.
fn loadVector(s: *Sema, seq: Sequence) !Local {
    const lane = seq.elem.scalar.integer;
    const refs = try s.arena.alloc(ir.Ref, try seq.fixedLen(s));
    for (refs, 0..) |*ref, n| {
        ref.* = try s.add(.{ .width = Program.storageWidth(lane), .kind = .{ .load = .{ .ptr = seq.ptr, .offset = @intCast(n * seq.elem.layout().size) } } });
    }
    return .{ .int_vector = .{ .lane = lane, .refs = refs } };
}

fn vectorArray(s: *Sema, value: Local) !Sequence {
    const elem: Program.Element = .{ .scalar = .{ .integer = vectorInt(value) } };
    const seq = try s.arrayStorage(elem, vectorLen(value), null);
    try s.storeVector(seq, value);
    return seq;
}

fn storeVector(s: *Sema, seq: Sequence, value: Local) !void {
    for (0..vectorLen(value)) |n| {
        const ref = try s.vectorLane(value, @intCast(n));
        _ = try s.add(.{ .width = seq.elem.scalar.storage(), .kind = .{ .store = .{ .ptr = seq.ptr, .offset = @intCast(n * seq.elem.layout().size), .value = ref } } });
    }
}

fn checkArrayValue(s: *Sema, ty: Inst.Ref, value: Local) !Local {
    const query: LayoutQuery = .{ .sema = s, .file = s.file };
    const spec = try query.arraySpec(ty);
    if (value == .int_vector or value == .byte_vector) {
        if (spec.len != vectorLen(value)) return error.ArrayLengthMismatch;
        if (spec.sentinel != null or !spec.elem.same(.{ .scalar = .{ .integer = vectorInt(value) } })) return error.TypeMismatch;
        return .{ .sequence = try s.vectorArray(value) };
    }
    if (value != .sequence or !value.sequence.array or value.sequence.array_ptr) return error.TypeMismatch;
    var seq = value.sequence;
    if (spec.len != try seq.fixedLen(s)) return error.ArrayLengthMismatch;
    if (!seq.elem.same(spec.elem)) return error.TypeMismatch;
    if (spec.sentinel != null and spec.sentinel != seq.exactSentinel(s)) return error.TypeMismatch;
    seq.sentinel = spec.sentinel;
    seq.sentinel_binding = null;
    return .{ .sequence = seq };
}

fn arrayBitCast(s: *Sema, ty: Inst.Ref, i: Inst.Index) !?Local {
    const p = &s.file.program;
    const target = (try p.typeOperand(ty)).toIndex() orelse return null;
    if (p.tag(target) != .array_type) return null;
    if (s.locals.contains(i.toRef())) return error.UnsupportedBody;
    const cast = p.storeOperands(i);
    if (cast.lhs != ty) {
        const dest = cast.lhs.toIndex() orelse return error.TypeMismatch;
        if (p.tag(dest) != .elem_type) return error.TypeMismatch;
        const alloc = (try s.resultLocationPtr(dest)).toIndex() orelse return error.TypeMismatch;
        if ((p.tag(alloc) != .alloc_mut and p.tag(alloc) != .alloc) or p.data(alloc).un_node.operand != ty) return error.TypeMismatch;
    }
    const array = try p.arrayType(target.toRef());
    const query: LayoutQuery = .{ .sema = s, .file = s.file };
    const elem = try query.element(array.elem_type);
    if (elem != .scalar or elem.scalar != .integer or elem.scalar.integer.bits() != 8) return error.UnsupportedExpression;
    const len = try query.length(array.len, 0);
    if (len > 8) return error.InvalidBitCast;
    const value = try s.bitCast(try s.infer(cast.rhs, 0, null), @intCast(len * 8));
    // The private slot fits the entire carrier, but only the low
    // logical bytes belong to the array on little-endian x86.
    const width = s.values.items[value].width;
    const ptr = try s.stackSpace(.{ .size = @backingInt(width) / 8, .alignment = 1 });
    _ = try s.add(.{ .width = width, .kind = .{ .store = .{ .ptr = ptr, .offset = 0, .value = value } } });
    return .{ .sequence = .{ .ptr = ptr, .len = try s.coerce(.{ .literal = len }, usize_type), .elem = elem, .array = true, .local_storage = true } };
}

fn arraySplat(s: *Sema, ty: Inst.Ref, i: Inst.Index, depth: u32) !?Local {
    const p = &s.file.program;
    const target = (try p.typeOperand(ty)).toIndex() orelse return null;
    if (!try s.isArrayType(target)) return null;
    const value = (try s.undefinedAggregate(ty)) orelse return null;
    try s.fillSplat(value.sequence, i, depth);
    const seq = value.sequence;
    if (seq.sentinel) |bits| try s.storeSentinel(seq.ptr, seq.elem.scalar, try seq.fixedLen(s), bits);
    return value;
}

fn fillSplat(s: *Sema, seq: Sequence, i: Inst.Index, depth: u32) anyerror!void {
    const p = &s.file.program;
    // AstGen coerces the operand to the splat lane. We already
    // know that type from the destination array.
    var operand = p.storeOperands(i).rhs;
    if (operand.toIndex()) |inst| if (p.tag(inst) == .as_node) {
        const cast = p.zir.extraData(Inst.As, p.data(inst).pl_node.payload_index).data;
        if (cast.dest_type.toIndex()) |dest| if (p.tag(dest) == .splat_op_result_ty) {
            operand = cast.operand;
        };
    };
    if (seq.elem == .row) {
        const inner = operand.toIndex() orelse return error.TypeMismatch;
        if (p.tag(inner) == .splat and !s.locals.contains(operand)) {
            var lanes = seq;
            lanes.elem = .{ .scalar = seq.elem.row.elem };
            lanes.len = try s.coerce(.{ .literal = try seq.fixedLen(s) * seq.elem.row.len }, usize_type);
            return s.fillSplat(lanes, inner, depth + 1);
        }
    }
    const fill = switch (seq.elem) {
        .scalar => |scalar| try s.scalarValue(scalar, operand, depth + 1),
        .row => |row| blk: {
            const src = try s.arraySource(null, operand, .{ .scalar = row.elem }, row.len, depth + 1);
            if (try src.fixedLen(s) != row.len) return error.TypeMismatch;
            break :blk src.ptr;
        },
        else => return error.UnsupportedBody,
    };
    // A builtin splat has no source loop to charge against the branch quota.
    if (s.evaluation.depth != 0) {
        const size = seq.elem.layout().size;
        const bytes = size * try seq.fixedLen(s);
        if (bytes == 0) return;
        if (seq.elem == .row)
            try s.comptimeMove(seq.ptr, fill, size)
        else
            _ = try s.add(.{ .width = seq.elem.scalar.storage(), .kind = .{ .store = .{ .ptr = seq.ptr, .offset = 0, .value = fill } } });
        var written = size;
        while (written < bytes) {
            const chunk = @min(written, bytes - written);
            try s.comptimeMove(try s.fieldPtr(seq.ptr, written), seq.ptr, chunk);
            written += chunk;
        }
        return;
    }
    try s.memoryLoop(seq, .{ .fill = fill }, false);
}

fn declLiteral(s: *Sema, ty: Inst.Ref, i: Inst.Index, depth: u32) anyerror!?Local {
    const p = &s.file.program;
    const ref = try p.typeOperand(ty);
    const target = ref.toIndex() orelse return null;
    const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
    const name = p.zir.nullTerminatedString(field.field_name_start);
    if (try s.localUnion(ref)) |variants| {
        if ((variants.get(name) orelse return error.MissingMember) != .void_type) return error.TypeMismatch;
        const value = try s.unionInit(variants, &.{.{ .name = name, .operand = .void_value }}, depth);
        return value;
    }
    var fields: [names.max_fields][]const u8 = undefined;
    if (names.read(&p.zir, ref, name, &fields) catch null) |path| {
        var reached: std.ArrayList(Files.Namespace) = .empty;
        if (try s.importedDecl(path, &reached)) |bound| {
            if (try s.fileLiteral(bound, reached.items)) |value| return value;
        }
    }
    const e = if (p.tag(target) == .call or p.tag(target) == .field_call) blk: {
        const owner = try s.typeBinding(ty);
        if (owner != .factory) return null;
        break :blk owner.factory.*;
    } else blk: {
        const scope = s.caller.enclosing orelse return null;
        const factory = scope.factory orelse return null;
        if (p.tag(target) == .elem_type) {
            const dest = s.pointerLocal(try s.resultLocationPtr(target)) orelse return null;
            if (dest != .record or dest.record.ty != factory.record) return null;
        } else if (!try factory.isSelf(p, ty)) return null;
        break :blk scope;
    };
    const value = try s.factoryLiteral(e, name, depth);
    return value;
}

fn factoryLiteral(s: *Sema, e: Program.Enclosing, name: []const u8, depth: u32) anyerror!Local {
    if (depth >= 64) return error.ExpressionTooDeep;
    const factory = e.factory.?;
    const file = e.factory_file orelse s.file;
    const owner = &file.program;
    const index = try names.findMember(&owner.zir, factory.scope, owner.zir.typeDecls(e.owner), name) orelse return error.MissingMember;
    const decl = owner.zir.getDeclaration(index);
    if (file != s.file and !decl.is_pub) return error.PrivateFunction;
    try owner.checkDecl(decl);
    if (decl.kind != .@"const" or decl.linkage != .normal) return error.TypeMismatch;
    const body = decl.value_body orelse return error.UnsupportedExpression;
    const init_inst = (try owner.result(body)).toIndex() orelse return error.TypeMismatch;
    const literal = try s.readStruct(owner, init_inst);
    // Only replay literal initializers. A call or a block here would need
    // comptime evaluation, even if its result never reaches a field.
    for (body[0 .. body.len - 1]) |inst| switch (owner.tag(inst)) {
        .validate_struct_init_result_ty, .validate_struct_init_ty, .struct_init_field_type, .struct_init, .struct_init_empty_result, .struct_init_empty => {},
        .validate_ref_ty, .struct_init_empty_ref_result, .int, .negate, .float, .float128 => {},
        .splat, .splat_op_result_ty, .as_node => {},
        .decl_val => if (inst.toRef() != literal.ty) return error.UnsupportedExpression,
        .extended => switch (owner.data(inst).extended.opcode) {
            .this, .closure_get => {},
            else => return error.UnsupportedExpression,
        },
        else => return error.UnsupportedExpression,
    };
    const declared = if (decl.type_body) |annotation| blk: {
        if (annotation.len != 2 or try owner.result(annotation) != annotation[0].toRef()) return error.TypeMismatch;
        if (literal.ty != index.toRef() and !try factory.isSelf(owner, literal.ty)) return error.TypeMismatch;
        break :blk annotation[0].toRef();
    } else literal.ty;
    var reached: std.ArrayList(Files.Namespace) = .empty;
    var params: NamedParams = .{ .sema = s, .file = file, .enclosing = e, .call = &reached };
    const record = try factory.selfType(s.symbols, owner, declared, &params) orelse return error.TypeMismatch;
    // Like a factory call, re-evaluate the member on edits even when its
    // value changes without changing the record layout.
    try s.visit(reached.items);
    const result = try s.emitLiteral(.{ .file = file, .decl = decl, .symbol = e.prefix, .enclosing = e, .instance = &.{} }, record, literal, depth);
    return result;
}

fn emitLiteral(s: *Sema, source: Files.Decl, record: *const Program.Record, literal: aggregate.StructInit, depth: u32) !Local {
    // Field operands and captures belong to the declaration's ZIR, not
    // the caller's locals. Emit fresh storage and its reads in the caller.
    var child = init(s.arena, s.symbols, s.files, source, s.evaluation);
    child.inline_line = s.debugLine();
    child.baseline = source.decl.src_node;
    child.location = s.location;
    child.resumeOutput(s);
    child.reads = s.reads;
    defer {
        s.resumeOutput(&child);
        s.reads = child.reads;
    }
    const value = try child.recordInit(.{ .record = record }, literal.fields, null, depth);
    return value;
}

fn typedAggregate(s: *Sema, ty: Inst.Ref, rhs: Inst.Ref, stores: *aggregate.Stores) !?Local {
    const p = &s.file.program;
    if (rhs == .undef) return s.undefinedAggregate(ty);
    const i = rhs.toIndex() orelse return null;
    if (s.vectorSource(rhs)) |local| {
        if (local == .int_vector or local == .byte_vector or local == .vector_storage) {
            if (try s.literalVector(ty)) |dest| {
                const vector = try s.coerceVector(try s.infer(rhs, 0, null), dest);
                return vector;
            }
        }
    }
    if (s.boundArray(rhs)) |seq| {
        const target = (try p.typeOperand(ty)).toIndex() orelse return null;
        if (!try s.isArrayType(target)) return null;
        const checked = try s.checkArrayValue(target.toRef(), .{ .sequence = seq });
        const copy = try s.arrayCopy(checked.sequence);
        return copy;
    }
    if (ty.toIndex()) |target| if (p.tag(target) == .array_type) {
        if (s.locals.get(rhs)) |bound| {
            if (bound == .int_vector or bound == .byte_vector) {
                const array = try s.checkArrayValue(ty, bound);
                return array;
            }
        } else if (p.tag(i) == .load or p.tag(i) == .abs or p.tag(i) == .as_node) {
            const array = try s.checkArrayValue(ty, try s.infer(rhs, 0, null));
            return array;
        }
    };
    switch (p.tag(i)) {
        .decl_literal => return if (!s.locals.contains(rhs)) s.declLiteral(ty, i, 0) else null,
        .bitcast => {
            const record = try s.localPackedType(ty) orelse return s.arrayBitCast(ty, i);
            return .{ .packed_value = .{ .ty = record, .ref = try s.packedRecordOperand(record, rhs) } };
        },
        .struct_init_empty_result => return try s.emptyAggregate(ty, null, 0),
        .splat => {
            if (try s.literalVector(ty)) |v| return try s.vectorSplat(v, p.storeOperands(i).rhs, 0);
            return s.arraySplat(ty, i, 0);
        },
        .call, .field_call, .builtin_call => {
            const target = (try p.typeOperand(ty)).toIndex() orelse return null;
            if (p.tag(target) == .call) {
                const owner = try s.typeBinding(ty);
                if (owner != .factory) return null;
                if (s.locals.contains(rhs)) return error.UnsupportedBody;
                const record = try owner.factory.factory.?.layout(s.symbols, &owner.factory.factory_file.?.program);
                return .{ .record = try s.recordOperand(rhs, record, 0) };
            }
            if (try s.isArrayType(target)) {
                if (s.locals.contains(rhs)) return error.UnsupportedBody;
                return try s.checkArrayValue(target.toRef(), try s.lowerCall(i, 0));
            }
            const local = if (p.tag(target) == .decl_val) try p.recordType(target) else null;
            const record = local orelse try s.tryImportRecord(target.toRef()) orelse return null;
            const value = try s.recordOperand(rhs, record, 0);
            if (s.locals.contains(rhs)) return try s.recordCopy(value);
            return .{ .record = value };
        },
        .validate_ptr_array_init => {
            const ptrs = aggregate.Stores.components(&p.zir, i);
            const query: LayoutQuery = .{ .sema = s, .file = s.file };
            const operands = try s.arena.alloc(Inst.Ref, ptrs.len);
            for (ptrs, operands) |ptr, *operand| operand.* = try stores.take(ptr.toRef());
            if (try s.literalVector(ty)) |v| return try s.vectorLiteral(v, operands, 0);
            return try s.initArray(try query.arrayValue(ty, operands), stores, 0);
        },
        .validate_ptr_struct_init => {
            const count = aggregate.Stores.components(&p.zir, i).len;
            const fields = try stores.record(&p.zir, i, try s.arena.alloc(aggregate.InitField, count));
            return try s.structLiteral(.{ .ty = ty, .fields = fields }, null, stores, 0);
        },
        .array_init, .struct_init_empty, .struct_init, .union_init => {
            // A binding can name an earlier literal. Replaying its stores
            // would repeat calls, and sharing its storage would alias a copy.
            if (s.locals.contains(rhs)) return error.UnsupportedBody;
            return try s.aggregateInit(i, 0, ty);
        },
        else => return null,
    }
}

fn emptyAggregate(s: *Sema, ty: Inst.Ref, declared: ?Inst.Ref, depth: u32) !Local {
    const p = &s.file.program;
    const ref = try p.typeOperand(ty);
    if (try s.isArrayType(ref.toIndex() orelse return error.TypeMismatch)) {
        const query: LayoutQuery = .{ .sema = s, .file = s.file };
        return s.initArray(try query.array(.{ .ty = ty, .operands = &.{} }, declared), null, depth);
    }
    return s.structLiteral(.{ .ty = ty, .fields = &.{} }, declared, null, depth);
}

fn localRecord(s: *Sema, ty: Inst.Ref) !?*const Program.Record {
    const p = &s.file.program;
    if (s.caller.context(s.symbols)) |c| return c.factory.selfType(c.arena, p, ty, null);
    if (s.caller.instance.len == 0) return null;
    const owner = (try p.typeOperand(ty)).toIndex() orelse return null;
    if (p.tag(owner) != .extended or p.data(owner).extended.opcode != .struct_decl or p.zir.getStructDecl(owner).captures.len == 0) return null;
    const factory = (try s.localScope(try s.localOrdinal(owner))).factory.?;
    const record = try factory.layout(s.symbols, p);
    return record;
}

fn localScope(s: *Sema, ordinal: usize) !Program.Enclosing {
    const p = &s.file.program;
    const owner = s.namespaces.items[ordinal].owner;
    const prefix = try s.symbols.print(":local:{d}:{s}:{d}", .{ s.caller.symbol.len, s.caller.symbol, ordinal });
    var scope: Program.Enclosing = .{ .source = s.caller.source(), .prefix = prefix, .owner = owner, .factory = null };
    if (s.caller.instance.len == 0 or s.namespaces.items[ordinal].captures.len == 0) return scope;
    if (p.data(owner).extended.opcode != .struct_decl) return error.UnsupportedCapture;
    const index = p.decls.getIndex(p.zir.nullTerminatedString(s.caller.decl.name)) orelse return error.UnsupportedDeclaration;
    const func = (try p.result(s.caller.decl.value_body.?)).toIndex().?;
    const info = p.zir.getFnInfo(func);
    const factory = try s.symbols.create(Program.Factory);
    factory.* = .init(index, owner, info.param_body[0..info.total_params_len], s.caller.instance);
    factory.local_prefix = prefix;
    factory.scope = .checked;
    scope.factory = factory;
    scope.factory_file = s.file;
    return scope;
}

fn literalVector(s: *Sema, ty: Inst.Ref) !?Program.Vector {
    const p = &s.file.program;
    const operand = try p.typeOperand(ty);
    const idx = operand.toIndex() orelse return null;
    if (p.tag(idx) != .vector_type and p.tag(idx) != .decl_val and !s.locals.contains(operand)) return null;
    const bound = try s.typeBinding(operand);
    return if (bound == .type_value and bound.type_value == .vector) bound.type_value.vector else null;
}

fn aggregateInit(s: *Sema, i: Inst.Index, depth: u32, declared: ?Inst.Ref) anyerror!Local {
    if (depth >= 64) return error.ExpressionTooDeep;
    const p = &s.file.program;
    if (p.tag(i) == .union_init) {
        const data = p.zir.extraData(Inst.UnionInit, p.data(i).pl_node.payload_index).data;
        const name = data.field_name.toIndex() orelse return error.UnsupportedExpression;
        if (p.tag(name) != .str) return error.UnsupportedExpression;
        const fields = try s.localUnion(data.union_type) orelse return error.TypeMismatch;
        if (declared) |dest| if (try s.localUnion(dest) != fields) return error.TypeMismatch;
        // unionInit applies the field coercion itself. Keep explicit casts.
        var operand = data.init;
        if (operand.toIndex()) |idx| if (p.tag(idx) == .as_node) {
            const cast = p.zir.extraData(Inst.As, p.data(idx).pl_node.payload_index).data;
            if (cast.dest_type.toIndex()) |dest| if (p.tag(dest) == .field_type_ref) {
                operand = cast.operand;
            };
        };
        return s.unionInit(fields, &.{.{ .name = p.data(name).str.get(p.zir), .operand = operand }}, depth);
    }
    if (p.tag(i) == .struct_init_empty) return s.emptyAggregate(p.data(i).un_node.operand, declared, depth);
    if (p.tag(i) == .struct_init) return s.structLiteral(try s.readStruct(p, i), declared, null, depth);
    const query: LayoutQuery = .{ .sema = s, .file = s.file };
    const literal = try p.arrayInit(i);
    if (try s.literalVector(literal.ty)) |v| {
        if (declared) |dest| if (!std.meta.eql(v, try s.literalVector(dest) orelse return error.TypeMismatch)) return error.TypeMismatch;
        return s.vectorLiteral(v, literal.operands, depth);
    }
    return s.initArray(try query.array(literal, declared), null, depth);
}

fn readStruct(s: *Sema, p: *const Program, i: Inst.Index) !aggregate.StructInit {
    if (p.tag(i) == .struct_init_empty or p.tag(i) == .struct_init_empty_result) return .{ .ty = p.data(i).un_node.operand, .fields = &.{} };
    if (p.tag(i) != .struct_init) return error.UnsupportedExpression;
    const n = p.zir.extraData(Inst.StructInit, p.data(i).pl_node.payload_index).data.fields_len;
    return aggregate.structInit(&p.zir, i, try s.arena.alloc(aggregate.InitField, n));
}

fn structLiteral(s: *Sema, literal: aggregate.StructInit, declared: ?Inst.Ref, stores: ?*aggregate.Stores, depth: u32) !Local {
    if (try s.localUnion(literal.ty)) |ty| {
        if (declared) |dest| if (try s.localUnion(dest) != ty) return error.TypeMismatch;
        return s.unionInit(ty, literal.fields, depth);
    }
    const elem = s.recordElement(literal.ty) catch |err| switch (err) {
        error.ExpectedName, error.UnsupportedSignature => {
            var walk: ScalarWalk = .{};
            const def = try s.packedDefinition(s.file, try s.localTypeOperand(literal.ty), &walk);
            if (declared) |dest| if (!std.meta.eql(def, try s.packedDefinition(s.file, try s.localTypeOperand(dest), &walk))) return error.TypeMismatch;
            return s.packedLocal(def, literal.fields, &walk, depth);
        },
        else => return err,
    };
    if (declared) |ty| if (!std.meta.eql(try s.recordElement(ty), elem)) return error.TypeMismatch;
    return s.recordInit(elem, literal.fields, stores, depth);
}

const PackedField = union(enum) {
    void_value,
    boolean,
    integer: Int,
    tag: *const Enum,

    fn carrier(f: PackedField) Int {
        return switch (f) {
            .void_value => Program.zero_bit,
            .boolean => Int.init(.unsigned, 1) catch unreachable,
            .integer => |ty| ty,
            .tag => |e| e.tag,
        };
    }
};

fn packedField(s: *Sema, file: *const Files.File, ref: Inst.Ref, walk: *ScalarWalk) !PackedField {
    const p = &file.program;
    if (ref == .void_type) return .void_value;
    if (ref == .bool_type) return .boolean;
    if (walk.factory(file)) |f| {
        const value = try s.scalarExpr(file, ref, walk, 0, p.zir.getStructDecl(f.owner).fields_baseline_src_node);
        if (value != .type_value) return error.TypeMismatch;
        return .{ .integer = try value.type_value.integer() };
    }
    if (ref.toIndex()) |i| {
        if (p.tag(i) == .int_type) {
            const t = p.data(i).int_type;
            return .{ .integer = try Int.init(t.signedness, t.bit_count) };
        }
        walk.named_type = true;
        var path: [names.max_fields][]const u8 = undefined;
        const def = try s.typeDefinition(file, try names.read(&p.zir, ref, null, &path), &walk.reached);
        const owner = def.ref.toIndex() orelse return s.packedField(def.file, def.ref, walk);
        const target = &def.file.program;
        if (target.tag(owner) != .extended or target.data(owner).extended.opcode != .enum_decl or target.zir.getEnumDecl(owner).tag_type_body == null) return error.UnsupportedDeclaration;
        return .{ .tag = try s.fileEnum(def.file, owner, def.enum_name) };
    }
    return .{ .integer = try p.typeValue(ref).integer() };
}

fn literalName(p: *const Program, ref: Inst.Ref) ![]const u8 {
    const i = ref.toIndex() orelse return error.TypeMismatch;
    return switch (p.tag(i)) {
        .enum_literal => p.data(i).str_tok.get(p.zir),
        .decl_literal => p.zir.nullTerminatedString(p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data.field_name_start),
        else => return error.TypeMismatch,
    };
}

fn enumLiteral(p: *const Program, ty: *const Enum, ref: Inst.Ref) !i128 {
    return ty.fields.get(try literalName(p, ref)) orelse error.MissingMember;
}

fn enumFieldValue(s: *Sema, ty: *const Enum, ref: Inst.Ref, depth: u32) !ir.Ref {
    const p = &s.file.program;
    const tag = p.tag(ref.toIndex() orelse return error.TypeMismatch);
    if (tag == .decl_literal or tag == .enum_literal) return s.add(try s.constant(try enumLiteral(p, ty, ref), ty.tag));
    const local = try s.infer(ref, depth + 1, null);
    if (local != .enum_value or local.enum_value.ty != ty) return error.TypeMismatch;
    return local.enum_value.ref;
}

fn packedNumber(s: *Sema, ty: PackedField, file: *const Files.File, ref: Inst.Ref, walk: *ScalarWalk, depth: u32, baseline: Ast.Node.Index) !i128 {
    if (ty == .void_value) return if (ref == .void_value) 0 else error.TypeMismatch;
    if (ty == .tag) return enumLiteral(&file.program, ty.tag, ref);
    const value = try s.scalarExpr(file, ref, walk, depth + 1, baseline);
    if (ty == .boolean and value == .boolean) return @intFromBool(value.boolean);
    if (ty != .integer or value != .integer) return error.TypeMismatch;
    if (!ty.integer.fits(value.integer.number)) return error.OutOfRange;
    return std.math.cast(i128, value.integer.number) orelse error.UnsupportedDeclaration;
}

const PackedInit = struct {
    file: *const Files.File,
    fields: []const aggregate.InitField,
    baseline: Ast.Node.Index,
    slots: ?[]Slot = null,

    const Slot = struct { ty: PackedField, offset: u16 };
};

fn packedLocal(s: *Sema, def: TypeDefinition, fields: []const aggregate.InitField, walk: *ScalarWalk, depth: u32) anyerror!Local {
    const slots = try s.arena.alloc(PackedInit.Slot, fields.len);
    const init_value: PackedInit = .{ .file = s.file, .fields = fields, .baseline = s.baseline, .slots = slots };
    const value = try s.packedRecord(def, init_value, walk, depth);
    // A direct literal has no root scalar binding to replay.
    try s.visit(walk.reached.items);
    const carrier = try Int.init(.unsigned, value.bits);
    const width = Program.storageWidth(carrier);
    var raw = value.raw;
    var runtime: ?Operand = null;
    // Layout uses declaration order, but supplied expressions run in source order.
    for (fields, slots) |field, slot| {
        const ty = slot.ty.carrier();
        const ref = field.operand;
        const input = switch (slot.ty) {
            .void_value => {
                if (try s.infer(ref, depth + 1, null) != .void_value) return error.TypeMismatch;
                continue;
            },
            .boolean => blk: {
                const local = try s.infer(ref, depth + 1, .boolean);
                if (local != .boolean) return error.TypeMismatch;
                break :blk local.boolean;
            },
            .integer => try s.scalarValue(.{ .integer = ty }, ref, depth + 1),
            .tag => |e| try s.enumFieldValue(e, ref, depth),
        };
        if (ty.bits() == 0) continue;
        const mask = ir.lowMask(@intCast(ty.bits()));
        const kind = s.values.items[input].kind;
        if (kind == .constant) {
            raw |= (kind.constant & mask) << @intCast(slot.offset);
            continue;
        }
        var bits = if (Program.storageWidth(ty) == width) input else try s.add(.{ .width = width, .kind = .{ .widen = input } });
        if (ty.signedness() == .signed and ty.bits() != @backingInt(Program.storageWidth(ty)))
            bits = (try s.binary(.bit_and, width.integer(), .typed(width.integer(), bits), .{ .literal = mask })).value.ref;
        if (slot.offset != 0) {
            const count = try s.add(try s.constant(slot.offset, byte));
            bits = try s.add(.{ .width = width, .kind = .{ .shift = .{ .op = .left, .operand = bits, .count = count } } });
        }
        const part: Operand = .typed(width.integer(), bits);
        runtime = if (runtime) |prev| try s.binary(.bit_or, width.integer(), prev, part) else part;
    }
    const result = if (runtime) |bits|
        if (raw == 0) bits.value.ref else (try s.binary(.bit_or, width.integer(), bits, .{ .literal = raw })).value.ref
    else
        try s.add(try s.constant(raw, carrier));
    return .{ .packed_value = .{ .ty = .{ .def = def, .carrier = carrier }, .ref = result } };
}

fn localPackedType(s: *Sema, ty: Inst.Ref) !?PackedType {
    const p = &s.file.program;
    const idx = namespace.structIndex(&p.zir, try s.localTypeOperand(ty)) orelse return null;
    if (p.zir.getStructDecl(idx).layout != .@"packed") return null;
    var walk: ScalarWalk = .{};
    const result = try s.packedType(.{ .file = s.file, .ref = idx.toRef() }, &walk);
    return result;
}

fn packedType(s: *Sema, def: TypeDefinition, walk: *ScalarWalk) !PackedType {
    const layout = try s.packedRecord(def, null, walk, 0);
    if (layout.bits == 0) return error.UnsupportedSignature;
    try s.visit(walk.reached.items);
    return .{ .def = def, .carrier = try Int.init(.unsigned, layout.bits) };
}

fn packedRecordOperand(s: *Sema, ty: PackedType, rhs: Inst.Ref) anyerror!ir.Ref {
    const p = &s.file.program;
    const i = rhs.toIndex() orelse return error.TypeMismatch;
    if (p.tag(i) == .bitcast and !s.locals.contains(rhs)) {
        const cast = p.storeOperands(i);
        var target = cast.lhs;
        if (target.toIndex()) |dest| if (p.tag(dest) == .elem_type) {
            const alloc = (try s.resultLocationPtr(dest)).toIndex() orelse return error.TypeMismatch;
            if (p.tag(alloc) != .alloc_mut and p.tag(alloc) != .alloc) return error.TypeMismatch;
            target = p.data(alloc).un_node.operand;
        };
        if (ty.def.file != s.file or try s.localTypeOperand(target) != ty.def.ref) return error.TypeMismatch;
        return (try s.integerBitCast(cast.rhs, ty.carrier, 1)).value.ref;
    }
    const value = try s.infer(rhs, 0, null);
    if (value != .packed_value or !std.meta.eql(value.packed_value.ty.def, ty.def)) return error.TypeMismatch;
    return value.packed_value.ref;
}

fn packedFieldType(s: *Sema, file: *const Files.File, decls: []const Inst.Index, body: []const Inst.Index, walk: *ScalarWalk) !PackedField {
    const p = &file.program;
    var ref = try p.scalarBody(body);
    if (ref.toIndex()) |idx| if (p.tag(idx) == .decl_val) {
        if (try names.findMember(&p.zir, .local, decls, try p.declName(ref))) |member| {
            const alias = try p.nestedAlias(.local, decls, p.zir.getDeclaration(member), s.files.abi);
            ref = try p.scalarBody(alias.value_body.?);
        }
    };
    return s.packedField(file, ref, walk);
}

fn packedMember(s: *Sema, ty: PackedType, ref: ir.Ref, name: []const u8) !Local {
    const p = &ty.def.file.program;
    const decl = p.zir.getStructDecl(ty.def.extended().?);
    var fields = decl.iterateFields();
    var walk: ScalarWalk = .{};
    var offset: u16 = 0;
    while (fields.next()) |field| {
        const member = try s.packedFieldType(ty.def.file, decl.decls, field.type_body, &walk);
        const lane = member.carrier();
        if (!std.mem.eql(u8, p.zir.nullTerminatedString(field.name), name)) {
            offset += lane.bits();
            continue;
        }
        if (member == .void_value) return .void_value;
        var shifted = ref;
        if (offset != 0 and lane.bits() != 0) {
            const count = try s.add(try s.constant(offset, byte));
            shifted = try s.add(.{ .width = Program.storageWidth(ty.carrier), .kind = .{ .shift = .{ .op = .right, .operand = ref, .count = count } } });
        }
        const raw = try s.intCast(.typed(ty.carrier, shifted), try Int.init(.unsigned, lane.bits()), false);
        const bits = if (lane.signedness() == .signed) try s.restorePadding(lane, raw, .low) else raw;
        return switch (member) {
            .void_value => unreachable,
            .boolean => .{ .boolean = bits },
            .integer => .{ .integer = .typed(lane, bits) },
            .tag => |e| .{ .enum_value = .{ .ty = e, .ref = bits } },
        };
    }
    return error.MissingMember;
}

fn packedDefinition(s: *Sema, file: *const Files.File, ty: Inst.Ref, walk: *ScalarWalk) !TypeDefinition {
    const ref = try file.program.typeOperand(ty);
    // Local aliases refer directly to the same declaration in this file's ZIR.
    if (namespace.structIndex(&file.program.zir, ref) != null) return .{ .file = file, .ref = ref };
    var path: [names.max_fields][]const u8 = undefined;
    return s.typeDefinition(file, try names.read(&file.program.zir, ref, null, &path), &walk.reached);
}

fn argumentFields(s: *Sema, call: Inst.Index, arg: Inst.Ref) !?[]const aggregate.InitField {
    const p = &s.file.program;
    const i = arg.toIndex() orelse return error.TypeMismatch;
    if (p.tag(i) == .struct_init_empty_result or p.tag(i) == .struct_init) {
        const literal = try s.readStruct(p, i);
        if (literal.ty == call.toRef()) return literal.fields;
    }
    return null;
}

fn packedArgument(s: *Sema, call: Inst.Index, arg: Inst.Ref, ty: PackedType, depth: u32) !ir.Ref {
    if (try s.argumentFields(call, arg)) |fields| {
        var walk: ScalarWalk = .{};
        return (try s.packedLocal(ty.def, fields, &walk, depth)).packed_value.ref;
    }
    const value = try s.infer(arg, depth, null);
    if (value != .packed_value or !std.meta.eql(value.packed_value.ty.def, ty.def)) return error.TypeMismatch;
    return value.packed_value.ref;
}

fn packedBacking(s: *Sema, file: *const Files.File, i: Inst.Index, walk: *ScalarWalk) !?Int {
    const p = &file.program;
    const body = p.zir.getStructDecl(i).backing_int_type_body orelse return null;
    const ty = try s.packedField(file, try p.scalarBody(body), walk);
    return if (ty == .integer) ty.integer else error.TypeMismatch;
}

fn packedRecord(s: *Sema, def: TypeDefinition, literal: ?PackedInit, walk: *ScalarWalk, depth: u32) !PackedValue {
    const p = &def.file.program;
    const i = def.extended() orelse return error.UnsupportedSignature;
    if (p.data(i).extended.opcode != .struct_decl) return error.UnsupportedSignature;
    const decl = p.zir.getStructDecl(i);
    // Methods can capture the enclosing namespace without affecting layout.
    // packedField still requires each field's type to resolve independently.
    if (decl.layout != .@"packed" or (literal != null and walk.factory(def.file) == null and decl.captures.len != 0) or decl.field_align_body_lens != null or decl.field_comptime_bits != null) return error.UnsupportedDeclaration;
    if (literal != null) for (decl.decls) |member| {
        if (p.zir.getDeclaration(member).kind != .@"const") return error.UnsupportedDeclaration;
    };
    const backing = try s.packedBacking(def.file, i, walk);
    var supplied: std.StringHashMapUnmanaged(usize) = .empty;
    if (literal) |input| for (input.fields, 0..) |field, index| {
        if (try supplied.fetchPut(s.arena, field.name, index) != null) return error.DuplicateName;
    };
    var value: PackedValue = .empty;
    var fields = decl.iterateFields();
    while (fields.next()) |field| {
        const ty = try s.packedFieldType(def.file, decl.decls, field.type_body, walk);
        const input = literal orelse {
            // Layout queries don't evaluate defaults.
            try value.append(ty.carrier(), 0);
            continue;
        };
        // Defaults are checked even when overridden, in the declaring file.
        const default = if (field.default_body) |body| try s.packedNumber(ty, def.file, try p.scalarBody(body), walk, depth, decl.fields_baseline_src_node) else null;
        const n = if (supplied.fetchRemove(p.zir.nullTerminatedString(field.name))) |entry| blk: {
            if (input.slots) |slots| {
                slots[entry.value] = .{ .ty = ty, .offset = value.bits };
                break :blk 0;
            }
            break :blk try s.packedNumber(ty, input.file, input.fields[entry.value].operand, walk, depth, input.baseline);
        } else default orelse return error.MissingMember;
        try value.append(ty.carrier(), n);
    }
    if (supplied.count() != 0) return error.MissingMember;
    try value.checkBacking(backing);
    return value;
}

fn recordInit(s: *Sema, elem: Program.Element, fields: []const aggregate.InitField, stores: ?*aggregate.Stores, depth: u32) !Local {
    if (elem != .record) return error.UnsupportedExpression;
    const ptr = try s.stackSpace(elem.layout());
    const borrows_local = try s.initRecord(ptr, 0, elem.record, fields, stores, depth);
    return .{ .record = .{ .ptr = ptr, .ty = elem.record, .borrows_local = borrows_local } };
}

fn storeSentinel(s: *Sema, ptr: ir.Ref, elem: Program.Scalar, len: u32, bits: u64) !void {
    const width = elem.storage();
    const value = try s.add(.{ .width = width, .kind = .{ .constant = bits } });
    _ = try s.add(.{ .width = width, .kind = .{ .store = .{ .ptr = ptr, .offset = len * elem.layout().size, .value = value } } });
}

fn initArray(s: *Sema, array: Program.Array, stores: ?*aggregate.Stores, depth: u32) anyerror!Local {
    const p = &s.file.program;
    const elem = array.elem;
    try s.observeElement(elem);
    const layout = elem.layout();
    const storage = try array.layout();
    const ptr = try s.stackSpace(storage);
    const fields = try s.arena.alloc(aggregate.InitField, if (elem == .record) elem.record.fields.len else 0);
    var nonlocal_children = elem == .slice;
    for (array.operands, 0..) |operand, index| {
        const offset: u32 = @intCast(layout.size * index);
        switch (elem) {
            .incomplete => unreachable,
            .row => |row| try s.copyArray(try s.fieldPtr(ptr, offset), .{ .scalar = row.elem }, row.len, operand, depth + 1),
            .slice => |child| {
                if (try s.storeDescriptor(.{ .ptr = ptr, .child = child, .ownership = .owned }, offset, operand, depth)) nonlocal_children = false;
            },
            .type_value => {
                const value = try s.typeIdentity(try s.infer(operand, depth + 1, null));
                _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = ptr, .offset = offset, .value = value } } });
            },
            .record => |r| {
                const i = operand.toIndex() orelse return error.UnsupportedExpression;
                if (s.locals.contains(operand)) return error.UnsupportedExpression;
                const initial = if (p.tag(i) == .validate_ptr_struct_init)
                    try stores.?.record(&p.zir, i, fields)
                else
                    try p.recordFields(elem, operand, fields);
                _ = try s.initRecord(ptr, offset, r, initial, stores, depth);
            },
            .scalar => |scalar| try s.storeScalar(ptr, offset, scalar, operand, depth),
        }
    }
    if (array.sentinel) |bits| try s.storeSentinel(ptr, elem.scalar, @intCast(array.operands.len), bits);
    const len = try s.coerce(.{ .literal = array.operands.len }, usize_type);
    return .{ .sequence = .{ .ptr = ptr, .len = len, .elem = elem, .array = true, .sentinel = array.sentinel, .local_storage = true, .nonlocal_children = nonlocal_children } };
}

fn fieldEnum(s: *Sema, record: *const Program.Record, ty: Program.Record.FieldType) !*const Enum {
    return s.observedEnum(s.files.by_path.get(record.file).?, ty.tag.inst, ty.tag.name);
}

// Tag edits can preserve both the method text and the carrier. A receiver
// or field can cross files without a named import of the enum in the caller.
fn observedEnum(s: *Sema, file: *const Files.File, inst: Inst.Index, name: []const u8) !*const Enum {
    if (file != s.file) {
        try s.visit(&.{});
    } else if (std.mem.cutScalar(u8, name, ':')) |parts| {
        const p = &file.program;
        try s.reads.append(s.arena, .declSource(p, p.decls.getIndex(parts[0]) orelse return error.UnsupportedSignature));
    } else return try s.rootEnum(name) orelse error.TypeMismatch;
    return s.fileEnum(file, inst, name);
}

fn storePair(s: *Sema, ptr: ir.Ref, offset: u32, first: ir.Ref, second: ir.Ref) !void {
    _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = ptr, .offset = offset, .value = first } } });
    _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = ptr, .offset = offset + 8, .value = second } } });
}

fn loadOptionalError(s: *Sema, ptr: ir.Ref, offset: u32, codes: *ErrorNames) !Local {
    const bits = try s.add(.{ .width = .word, .kind = .{ .load = .{ .ptr = ptr, .offset = offset } } });
    return .{ .optional_error = .{ .names = codes, .ref = try s.intCast(.typed(ir.Width.word.integer(), bits), byte, false) } };
}

fn storeField(s: *Sema, ptr: ir.Ref, offset: u32, record: ?*const Program.Record, ty: Program.Record.FieldType, operand: Inst.Ref, depth: u32) !void {
    switch (ty) {
        .callback => |cb| {
            const value = try s.callbackArgument(operand, try s.fieldSignature(record.?, cb), depth);
            _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = ptr, .offset = offset, .value = value } } });
        },
        .slice_string => {
            const value = try s.infer(operand, depth + 1, null);
            if (value != .process or value.process.field != .vector) return error.TypeMismatch;
            try s.storePair(ptr, offset, value.process.ptr, value.process.len);
        },
        .scalar => |scalar| try s.storeScalar(ptr, offset, scalar, operand, depth),
        .optional_many => {
            if (operand != .null_value) return error.UnsupportedBody;
            const value = try s.coerce(.{ .literal = 0 }, usize_type);
            _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = ptr, .offset = offset, .value = value } } });
        },
        .optional_error => |codes| {
            const bits = if (operand == .null_value) try s.coerce(.{ .literal = 0 }, ir.Width.word.integer()) else blk: {
                const value = try s.infer(operand, depth + 1, null);
                const code = switch (value) {
                    .error_literal => |name| try s.coerce(.{ .literal = codes.lookup(name) orelse return error.TypeMismatch }, byte),
                    .optional_error, .captured_error => |err| try s.mapCapture(err, .{ .field = codes }),
                    else => return error.TypeMismatch,
                };
                break :blk try s.coerce(.typed(byte, code), ir.Width.word.integer());
            };
            _ = try s.add(.{ .width = .word, .kind = .{ .store = .{ .ptr = ptr, .offset = offset, .value = bits } } });
        },
        .optional => |int| {
            const payload: Program.Payload = .{ .integer = int };
            const opt: Local.Optional = if (payload.scalar().storage() == .qword)
                try s.wideOptionalValue(payload, operand, depth + 1)
            else
                .{ .ty = payload, .ref = try s.scalarValue(.{ .optional = payload }, operand, depth + 1) };
            try s.storeOptional(ptr, offset, opt);
        },
        .tag => try s.storeTag(ptr, offset, try s.fieldEnum(record.?, ty), operand, depth),
        else => return error.UnsupportedBody,
    }
}

fn loadTag(s: *Sema, ptr: ir.Ref, offset: u32, e: *const Enum) !Local {
    if (e.tag.bits() == 0) return error.UnsupportedEnum;
    const width = Program.storageWidth(try e.runtimeTag());
    return .{ .enum_value = .{ .ty = e, .ref = try s.add(.{ .width = width, .kind = .{ .load = .{ .ptr = ptr, .offset = offset } } }) } };
}

fn storeTag(s: *Sema, ptr: ir.Ref, offset: u32, e: *const Enum, operand: Inst.Ref, depth: u32) !void {
    const bits = try s.enumFieldValue(e, operand, depth);
    _ = try s.add(.{ .width = Program.storageWidth(e.tag), .kind = .{ .store = .{ .ptr = ptr, .offset = offset, .value = bits } } });
}

fn shareTables(s: *Sema, a: Table, b: Table) bool {
    if (a == b) return true;
    if (s.scratch_tables.getPtr(a)) |scratch| return !s.scratch_tables.contains(b) and scratch.share(b);
    if (s.scratch_tables.getPtr(b)) |scratch| return scratch.share(a);
    return false;
}

fn storeDescriptor(s: *Sema, slot: Descriptor, offset: u32, operand: Inst.Ref, depth: u32) !bool {
    if (!slot.writable) return error.UnsupportedBody;
    const child = slot.child;
    if (operand == .undef) {
        try s.poisonElement(try s.fieldPtr(slot.ptr, offset), .{ .slice = child });
        return false;
    }
    const seq = try s.sequenceArgument(operand, .{ .scalar = .{ .integer = child.elem } }, if (child.writable) .mutable_slice else .slice, depth + 1);
    // Different parameters can borrow from different caller frames.
    const same_table = slot.table != null and slot.table == seq.table;
    if (slot.ownership != .owned and !same_table and s.values.items[seq.ptr].kind != .data) {
        // A returned address carries no table identity across the call.
        // Only a direct parameter can be checked at every caller instead.
        if (slot.ownership != .returned or seq.local_storage) return error.UnsupportedBody;
        if (s.file.program.tag(operand.toIndex() orelse return error.UnsupportedBody) != .param) return error.UnsupportedBody;
        s.retention.stores_descriptor = true;
    }
    try s.storePair(slot.ptr, offset, seq.ptr, seq.len);
    return seq.local_storage;
}

fn storeSliceField(s: *Sema, ptr: ir.Ref, offset: u32, ty: Program.Record.FieldType, operand: Inst.Ref, depth: u32) !bool {
    const slice: Program.Result.Slice = .{
        .elem = ty.slice.elem,
        .passing = if (ty.slice.writable) .mutable_slice else .slice,
    };
    const seq = if (ty.slice.optional)
        try s.optionalSliceValue(slice, operand, depth + 1)
    else
        try s.sequenceArgument(operand, slice.elem, slice.passing, depth + 1);
    // Field loads no longer identify the original scratch table.
    if (ty.slice.writable and slice.elem == .slice) {
        if (seq.descriptorTable()) |table| if (s.scratch_tables.getPtr(table)) |scratch| try scratch.write(null);
    }
    try s.storePair(ptr, offset, seq.ptr, seq.len);
    return seq.local_storage;
}

fn callbackDefault(s: *Sema, layout: u32, field: Program.Record.Field) !Binding {
    const record = s.reads.items[layout].fact.record;
    const cb = field.ty.callback.known;
    var scope: CallScope = .{ .record_default = layout };
    if (!record.fileOwned()) {
        const p = &s.file.program;
        if (try names.findMember(&p.zir, .local, p.zir.typeDecls(record.inst), cb.default_name) != null)
            scope = .{ .local = try s.localOrdinal(record.inst) };
    }
    return s.bindFunctionAddress(.decl(cb.default_name), scope, cb.signature);
}

// Table targets and overridden defaults need signature replay and demand,
// but neither needs an address instruction in the constructor's text.
fn functionQuery(s: *Sema, binding: Binding) !usize {
    const index = s.queries.items.len;
    try s.queries.append(s.arena, binding);
    s.next_order += 1;
    return index;
}

fn constantRecordAddress(s: *Sema, child: *const Program.Record, operand: Inst.Ref, depth: u32) !ir.Ref {
    const p = &s.file.program;
    const i = operand.toIndex() orelse return error.TypeMismatch;
    if (s.locals.contains(operand) or p.tag(i) == .field_ptr_load) {
        const value = try s.infer(operand, depth + 1, null);
        if (value != .record or value.record.borrow != .immutable_data or value.record.ty != child) return error.TypeMismatch;
        return value.record.ptr;
    }
    const index = switch (p.tag(i)) {
        .struct_init_ref, .struct_init_empty_ref_result => i,
        .ref => blk: {
            const cast = p.data(i).un_tok.operand.toIndex() orelse return error.TypeMismatch;
            if (p.tag(cast) != .coerce_ptr_elem_ty) return error.TypeMismatch;
            const ref = p.zir.extraData(Inst.Bin, p.data(cast).pl_node.payload_index).data.rhs;
            const j = ref.toIndex() orelse return error.TypeMismatch;
            if (s.locals.contains(ref) or (p.tag(j) != .struct_init and p.tag(j) != .struct_init_empty)) return error.TypeMismatch;
            break :blk j;
        },
        else => return error.TypeMismatch,
    };
    const literal: aggregate.StructInit = switch (p.tag(index)) {
        .struct_init_empty_ref_result, .struct_init_empty => .{ .ty = p.data(index).un_node.operand, .fields = &.{} },
        else => try aggregate.structInitOrRef(&p.zir, index, try s.arena.alloc(aggregate.InitField, child.fields.len)),
    };
    if (p.tag(index) == .struct_init or p.tag(index) == .struct_init_empty) {
        const elem = try s.recordElement(literal.ty);
        if (elem != .record or elem.record != child) return error.TypeMismatch;
    } else if (p.tag(index) == .struct_init_ref and p.tag(literal.ty.toIndex() orelse return error.TypeMismatch) != .elem_type) return error.TypeMismatch;
    // Only literal fields can outlive this frame. Never publish a stack
    // address or keep initializer references across edits.
    for (child.fields) |field| if (field.ty != .scalar and field.ty != .callback) return error.UnsupportedSignature;
    const bytes = try s.arena.alloc(u8, child.layout.size);
    @memset(bytes, 0);
    const layout = try s.observeRecord(child);
    var slots: std.ArrayList(Dependency.TableSlot) = .empty;
    for (literal.fields, 0..) |item, j| {
        const field = try child.initField(literal.fields, j);
        if (field.ty == .scalar) {
            try constant_data.write(p, bytes[field.offset..], field.ty.scalar, item.operand);
            continue;
        }
        const binding = try s.functionBinding(item.operand, try s.fieldSignature(child, field.ty.callback)) orelse return error.TypeMismatch;
        try slots.append(s.arena, .{ .offset = field.offset, .query = try s.functionQuery(binding) });
    }
    var initialized = literal.fields.len;
    for (child.fields) |field| {
        if (field.ty != .callback or field.default_body == null) continue;
        if (s.evaluation.depth != 0) return error.RuntimeArgument;
        const query = try s.functionQuery(try s.callbackDefault(layout, field));
        for (literal.fields) |item| {
            if (std.mem.eql(u8, item.name, field.name)) break;
        } else {
            try slots.append(s.arena, .{ .offset = field.offset, .query = query });
            initialized += 1;
        }
    }
    if (initialized != child.fields.len) return error.MissingMember;
    return s.dataAddress(s.inlineData(.{ .literal_record = .{ .bytes = bytes, .alignment = child.layout.alignment, .slots = slots.items } }));
}

// Runtime copies read whole words, including the unused part of a short variant.
fn clearVariant(s: *Sema, ptr: ir.Ref, offset: u32, layout: Layout) !void {
    if (s.evaluation.depth != 0) return;
    const width = ir.Width.forBits(@intCast(layout.alignment * 8)).?;
    const zero = try s.add(.{ .width = width, .kind = .{ .constant = 0 } });
    for (0..@divExact(layout.size, layout.alignment)) |i| {
        const pos = offset + @as(u32, @intCast(i)) * layout.alignment;
        _ = try s.add(.{ .width = width, .kind = .{ .store = .{ .ptr = ptr, .offset = pos, .value = zero } } });
    }
}

fn initVariant(s: *Sema, ptr: ir.Ref, offset: u32, tagged: *const Program.Record.Tagged, operand: Inst.Ref, stores: ?*aggregate.Stores, depth: u32) !bool {
    const p = &s.file.program;
    if (s.locals.get(operand)) |value| {
        if (value != .tagged_field or value.tagged_field.ty != tagged) return error.TypeMismatch;
        const src = value.tagged_field;
        try s.copyVariant(try s.fieldPtr(ptr, offset), try s.fieldPtr(src.ptr, src.offset), tagged.layout);
        return src.borrows_local;
    }
    var fields: [1]aggregate.InitField = undefined;
    const i = operand.toIndex() orelse return error.TypeMismatch;
    const items = if (p.tag(i) == .validate_ptr_struct_init)
        try (stores orelse return error.UnsupportedBody).record(&p.zir, i, &fields)
    else blk: {
        const literal = try aggregate.structInit(&p.zir, i, &fields);
        if (literal.ty != .none and p.tag(literal.ty.toIndex() orelse return error.TypeMismatch) != .struct_init_field_type) return error.TypeMismatch;
        break :blk literal.fields;
    };
    if (items.len != 1) return error.TypeMismatch;
    const item = items[0];
    const index = try tagged.index(item.name);
    try s.clearVariant(ptr, offset, tagged.layout);
    const tag = try s.coerce(.{ .literal = index }, byte);
    _ = try s.add(.{ .width = .byte, .kind = .{ .store = .{ .ptr = ptr, .offset = offset + tagged.tag_offset, .value = tag } } });
    const base = offset + tagged.payloadOffset();
    const ty = try tagged.payload(index);
    switch (ty) {
        .void_value => try s.checkVoidPayload(item.operand),
        .scalar => |scalar| try s.storeScalar(ptr, base, scalar, item.operand, depth + 1),
        .slice => return s.storeSliceField(ptr, base, ty, item.operand, depth + 1),
        else => unreachable,
    }
    return false;
}

fn storeContext(s: *Sema, ptr: ir.Ref, offset: u32, writable: bool, optional: bool, operand: Inst.Ref, depth: u32) !bool {
    const address = try s.recordAddress(operand, .{ .incomplete = null }, writable, optional, depth);
    _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = ptr, .offset = offset, .value = address.ptr } } });
    return address.local;
}

fn initRecord(s: *Sema, ptr: ir.Ref, offset: u32, record: *const Program.Record, fields: []const aggregate.InitField, stores: ?*aggregate.Stores, depth: u32) anyerror!bool {
    const layout = try s.observeRecord(record);
    var borrows_local = false;
    for (fields, 0..) |init_field, index| {
        const field = try record.initField(fields, index);
        switch (field.ty) {
            .record_slice => return error.UnsupportedBody,
            .tagged => |tagged| {
                if (try s.initVariant(ptr, offset + field.offset, tagged, init_field.operand, stores, depth)) borrows_local = true;
            },
            .context, .optional_context => |writable| {
                if (try s.storeContext(ptr, offset + field.offset, writable, field.ty == .optional_context, init_field.operand, depth)) borrows_local = true;
            },
            .record_pointer => |pointer_field| {
                if (pointer_field.writable) return error.UnsupportedBody;
                const value = try s.constantRecordAddress(try s.pointee(record, pointer_field.target), init_field.operand, depth);
                _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = ptr, .offset = offset + field.offset, .value = value } } });
            },
            .record => |child| {
                const p = &s.file.program;
                if (init_field.operand == .undef and child.layout.size == 0) continue;
                if (init_field.operand.toIndex()) |i| if (p.tag(i) == .struct_init_empty_result) {
                    if (try s.initRecord(ptr, offset + field.offset, child, &.{}, stores, depth + 1)) borrows_local = true;
                    continue;
                };
                if (init_field.operand.toIndex()) |i| if (p.tag(i) == .struct_init or p.tag(i) == .struct_init_empty) {
                    const literal = try s.readStruct(p, i);
                    if (literal.ty.toIndex()) |t| if (p.tag(t) == .struct_init_field_type) {
                        if (try s.initRecord(ptr, offset + field.offset, child, literal.fields, stores, depth + 1)) borrows_local = true;
                        continue;
                    };
                };
                if (init_field.operand.toIndex()) |i| if (p.tag(i) == .validate_ptr_struct_init) {
                    const nested = try (stores orelse return error.UnsupportedBody).record(&p.zir, i, try s.arena.alloc(aggregate.InitField, child.fields.len));
                    if (try s.initRecord(ptr, offset + field.offset, child, nested, stores, depth + 1)) borrows_local = true;
                    continue;
                };
                const value = try s.recordOperand(init_field.operand, child, depth + 1);
                borrows_local = borrows_local or value.borrows_local;
                try s.copyRecordFields(try s.fieldPtr(ptr, offset + field.offset), value);
            },
            .scalar, .optional, .optional_many, .optional_error, .tag, .slice_string, .callback => try s.storeField(ptr, offset + field.offset, record, field.ty, init_field.operand, depth),
            .array => |array| if (init_field.operand != .undef) {
                const a = array.leaf;
                const p = &s.file.program;
                const rhs = init_field.operand.toIndex() orelse return error.TypeMismatch;
                if (array.rows == null and p.tag(rhs) == .array_init and !s.locals.contains(init_field.operand)) {
                    const literal = try aggregate.arrayInit(&p.zir, rhs);
                    if (p.tag(literal.ty.toIndex() orelse return error.TypeMismatch) == .struct_init_field_type) {
                        if (literal.operands.len != a.len) return error.ArrayLengthMismatch;
                        for (literal.operands, 0..) |operand, j| {
                            const pos: u32 = @intCast(j * a.elem.layout().size);
                            try s.storeScalar(ptr, offset + field.offset + pos, a.elem, operand, depth + 1);
                        }
                        continue;
                    }
                }
                const dst = try s.fieldPtr(ptr, offset + field.offset);
                if (p.tag(rhs) == .splat) {
                    const len = try s.coerce(.{ .literal = array.rows orelse a.len }, usize_type);
                    try s.fillSplat(.{ .ptr = dst, .len = len, .elem = array.element(), .array = true }, rhs, depth + 1);
                    continue;
                }
                try s.copyArray(dst, array.element(), array.rows orelse a.len, init_field.operand, depth + 1);
            },
            .void_value => if (try s.infer(init_field.operand, depth + 1, null) != .void_value) return error.TypeMismatch,
            .layout_only => return error.UnsupportedBody,
            .slice => {
                if (try s.storeSliceField(ptr, offset + field.offset, field.ty, init_field.operand, depth)) borrows_local = true;
            },
        }
    }
    var initialized = fields.len;
    for (record.fields, 0..) |field, index| {
        if (field.default_body == null) continue;
        const overridden = for (fields) |explicit| {
            if (std.mem.eql(u8, field.name, explicit.name)) break true;
        } else false;
        if (field.ty == .callback) {
            // Zig demands the default target even when this literal overrides it.
            const binding = try s.callbackDefault(layout, field);
            if (overridden) {
                _ = try s.functionQuery(binding);
            } else {
                if (s.evaluation.depth != 0) return error.RuntimeArgument;
                const value = try s.dataAddress(binding);
                _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = ptr, .offset = offset + field.offset, .value = value } } });
                initialized += 1;
            }
            continue;
        }
        // Undefined arrays and void defaults need no stores.
        if (field.ty == .array or field.ty == .void_value) {
            if (!overridden) initialized += 1;
            continue;
        }
        if (field.ty == .record) {
            const p = &s.files.by_path.get(record.file).?.program;
            const body = field.default_body.?;
            if (body.len != 2 or p.tag(body[0]) != .struct_init_empty_result or try p.result(body) != body[0].toRef()) return error.UnsupportedBody;
            if (!overridden) {
                if (try s.initRecord(ptr, offset + field.offset, field.ty.record, &.{}, null, depth + 1)) borrows_local = true;
                initialized += 1;
            }
            continue;
        }
        // Field decoding checks that these defaults are null.
        if (field.ty == .slice or field.ty == .optional_error or field.ty == .optional_many) {
            if (!overridden) {
                if (field.ty == .slice) {
                    _ = try s.storeSliceField(ptr, offset + field.offset, field.ty, .null_value, depth);
                } else try s.storeField(ptr, offset + field.offset, record, field.ty, .null_value, depth);
                initialized += 1;
            }
            continue;
        }
        const order = s.next_order;
        s.next_order += 1;
        const observed = try s.observeDefault(.{ .layout = layout, .index = @intCast(index), .overridden = overridden }, order);
        try s.scalars.append(s.arena, observed);
        if (overridden) continue;
        initialized += 1;
        if (field.ty == .optional) {
            const int = field.ty.optional;
            const value = observed.read.value;
            const bits = if (value == .null_value) null else (try s.constant(value.integer.number, int)).kind.constant;
            const opt = try s.optionalConstant(.{ .ty = int, .bits = bits });
            try s.storeOptional(ptr, offset + field.offset, opt.optional);
            continue;
        }
        const value = switch (observed.read.value) {
            .boolean => |b| try s.coerce(.{ .literal = @intFromBool(b) }, byte),
            .integer => |n| try s.coerce(.{ .literal = n.number }, n.ty.?),
            else => unreachable,
        };
        _ = try s.add(.{ .width = s.values.items[value].width, .kind = .{ .store = .{ .ptr = ptr, .offset = offset + field.offset, .value = value } } });
    }
    if (initialized != record.fields.len) return error.MissingMember;
    return borrows_local;
}

fn storeScalar(s: *Sema, ptr: ir.Ref, offset: u32, ty: Program.Scalar, operand: Inst.Ref, depth: u32) !void {
    const value = try s.scalarValue(ty, operand, depth + 1);
    _ = try s.add(.{ .width = ty.storage(), .kind = .{ .store = .{ .ptr = ptr, .offset = offset, .value = value } } });
}

fn elementPtr(s: *Sema, seq: Sequence, index: ir.Ref) !ir.Ref {
    return s.indexPtr(seq.ptr, index, seq.elem.layout().size);
}

fn indexPtr(s: *Sema, ptr: ir.Ref, index: ir.Ref, size: u64) !ir.Ref {
    return s.offsetPtr(ptr, index, size, .add);
}

fn offsetPtr(s: *Sema, ptr: ir.Ref, index: ir.Ref, size: u64, op: ir.Op) !ir.Ref {
    const offset = try s.binary(.mul, usize_type, Operand.typed(usize_type, index), .{ .literal = size });
    return (try s.binary(op, usize_type, Operand.typed(usize_type, ptr), offset)).value.ref;
}

fn writableElement(seq: Sequence, base: Inst.Ref) bool {
    // Copying a slice preserves access to its pointee. An array instead
    // owns its elements, so only the original variable can write them.
    return if (seq.array) seq.writer == base else seq.writer != .none;
}

fn integerElement(s: *Sema, seq: Sequence, base: Inst.Ref, index: ir.Ref, use: ElementUse) !Pointer {
    if (use == .borrow and underaligned(seq.elem, seq.alignment)) return error.TypeMismatch;
    if (seq.elem != .scalar or seq.elem.scalar != .integer) return error.TypeMismatch;
    return .{ .ptr = try s.elementPtr(seq, index), .ty = seq.elem.scalar.integer, .writable = writableElement(seq, base), .local_storage = seq.local_storage };
}

fn loadScalar(s: *Sema, ptr: ir.Ref, scalar: Program.Scalar) !Local {
    return Local.typed(scalar, try s.add(.{ .width = scalar.storage(), .kind = .{ .load = .{ .ptr = ptr, .offset = 0 } } }));
}

fn loadDescriptor(s: *Sema, slot: Descriptor, owner: Inst.Ref) !Local {
    const child = slot.child;
    const ptr = slot.ptr;
    return .{ .sequence = .{
        .elem = .{ .scalar = .{ .integer = child.elem } },
        .array = false,
        .ptr = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = ptr, .offset = 0 } } }),
        .len = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = ptr, .offset = 8 } } }),
        .writer = if (child.writable) owner else .none,
        .local_storage = slot.local_storage,
        .table = slot.table,
    } };
}

fn elementValue(s: *Sema, seq: Sequence, index: ir.Ref, owner: Inst.Ref) !Local {
    const ptr = try s.elementPtr(seq, index);
    return switch (seq.elem) {
        .incomplete => unreachable,
        .row => return error.UnsupportedBody,
        .slice => |child| s.loadDescriptor(.{ .ptr = ptr, .child = child, .local_storage = seq.local_storage, .table = seq.table }, owner),
        .type_value => .{ .type_id = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = ptr, .offset = 0 } } }) },
        .record => |r| blk: {
            const record: RecordValue = .{ .ptr = ptr, .ty = r, .borrows_local = seq.local_storage and r.hasBorrow(.any) };
            // A projection reads the field in place. A value must survive a
            // later replacement of the element, even through another view.
            if (owner.toIndex()) |i| if (s.file.program.tag(i) == .elem_ptr_node) break :blk .{ .record = record };
            break :blk s.recordCopy(record);
        },
        .scalar => |scalar| try s.loadScalar(ptr, scalar),
    };
}

fn checkBound(s: *Sema, index: ir.Ref, op: enum { lt, lte }, limit: ir.Ref) !void {
    const lhs = s.values.items[index].kind;
    const rhs = s.values.items[limit].kind;
    if (op == .lt and rhs == .constant and rhs.constant == 0) {
        s.reason = .empty_index;
        return error.IndexOutOfBounds;
    }
    if (op == .lte and (index == limit or (lhs == .constant and lhs.constant == 0))) return;
    if (lhs == .constant and rhs == .constant) {
        if (lhs.constant < rhs.constant or (op == .lte and lhs.constant == rhs.constant)) return;
        s.reason = .{ .bounds = .{ .left = lhs.constant, .right = rhs.constant, .strict = op == .lt } };
        return error.IndexOutOfBounds;
    }
    _ = try s.add(.{ .width = .qword, .kind = .{ .bounds = .{ .index = index, .len = limit, .inclusive = op == .lte } } });
}

fn overflowPair(s: *Sema, i: Inst.Index, depth: u32) anyerror!?Local {
    const p = &s.file.program;
    const ext = p.data(i).extended;
    const op: ir.Op = switch (ext.opcode) {
        .add_with_overflow => .add_wrap,
        .sub_with_overflow => .sub_wrap,
        .mul_with_overflow => .mul_wrap,
        else => return null,
    };
    const bin = p.zir.extraData(Inst.BinNode, ext.operand).data;
    const lhs = try s.expression(bin.lhs, depth + 1, null);
    const rhs = try s.expression(bin.rhs, depth + 1, null);
    const ty = try commonType(lhs, rhs) orelse return error.TypeMismatch;
    var args: [2]ir.Ref = undefined;
    for ([_]Operand{ lhs, rhs }, 0..) |operand, index| {
        args[index] = s.coerce(operand, ty) catch |err| {
            var buf: [2]Ast.Node.Index = undefined;
            const params = p.tree.builtinCallParams(&buf, bin.node.toAbsolute(s.baseline)).?;
            s.conversionFailure(s.file, params[index]);
            return err;
        };
    }
    var flag: ir.Ref = undefined;
    const wrapped = (try s.binaryRefs(op, ty, args[0], args[1], &flag, null)).value;
    return .{ .overflow = .{ .wrapped = wrapped, .flag = flag } };
}

fn stringAt(s: *Sema, table: ir.Ref, index: ir.Ref, nullable: bool) !Local {
    const slot = try s.indexPtr(table, index, 8);
    const ptr = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = slot, .offset = 0 } } });
    return if (nullable) .{ .optional_string = ptr } else .terminatedString(ptr);
}

fn fieldName(s: *Sema, fields: Program.StructFields, index: usize) ![]const u8 {
    return switch (fields) {
        .tuple => try s.symbols.print("{d}", .{index}),
        .record => |r| r[index],
    };
}

fn tupleMember(s: *Sema, tuple: []const Local, name: []const u8) !Local {
    if (std.mem.eql(u8, name, "len")) return .typed(.{ .integer = usize_type }, try s.add(try s.constant(tuple.len, usize_type)));
    if ((name.len > 1 and name[0] == '0') or std.mem.findScalar(u8, name, '_') != null) return error.MissingMember;
    const index = std.fmt.parseUnsigned(u32, name, 10) catch return error.MissingMember;
    if (index >= tuple.len) return error.IndexOutOfBounds;
    return tuple[index];
}

fn indexedField(s: *Sema, i: Inst.Index, depth: u32) anyerror!Local {
    if (depth >= 64) return error.ExpressionTooDeep;
    const p = &s.file.program;
    const field = try p.namedField(i);
    const obj = try s.localAt(field.object, depth + 1) orelse return error.UnsupportedExpression;
    if (obj == .tuple and p.tag(field.name) == .str) return s.tupleMember(obj.tuple, p.data(field.name).str.get(p.zir));
    if (p.tag(field.name) != .elem_ptr_load) return error.UnsupportedExpression;
    const access = p.storeOperands(field.name);
    const list = try s.localAt(access.lhs, depth + 1) orelse return error.UnsupportedExpression;
    if (list != .field_names) return error.UnsupportedExpression;
    const fields = list.field_names;
    const index = try s.tupleIndex(access.rhs, depth, fields.len());
    // A different record may declare the same fields in another order.
    if (obj == .record) return s.recordMember(obj.record, try s.fieldName(fields, index), field.object, i.toRef());
    if (obj != .tuple or fields != .tuple) return error.UnsupportedExpression;
    if (index >= obj.tuple.len) return error.IndexOutOfBounds;
    return obj.tuple[index];
}

fn tupleIndex(s: *Sema, ref: Inst.Ref, depth: u32, len: usize) !usize {
    const index = s.knownInt(try s.expression(ref, depth + 1, usize_type)) orelse return error.RuntimeArgument;
    if (index < 0 or index >= len) return error.IndexOutOfBounds;
    return @intCast(index);
}

fn overflowField(s: *Sema, base: Local, index: Literal) !Local {
    return .{ .integer = switch (index) {
        0 => .{ .value = base.overflow.wrapped },
        1 => Operand.typed(s.file.program.countType(.u1_type).?, base.overflow.flag),
        else => return error.IndexOutOfBounds,
    } };
}

// A tuple literal in a selected prong stores directly to the typed
// destinations. There is no tuple value or validate_destructure instruction.
fn destructureSwitch(s: *Sema, stmt: Ast.Node.Index, body: []const Inst.Index, index: usize, result: Program.Result, depth: u32) !usize {
    const p = &s.file.program;
    const ds = p.tree.assignDestructure(stmt).ast;
    var start = index;
    if (start > 0 and p.tag(body[start - 1]) == .make_ptr_const) start -= 1;
    if (start == 0 or p.tag(body[start - 1]) != .switch_block) return error.UnsupportedBody;
    const sw = body[start - 1];
    const sel = try s.typeSwitch(sw) orelse return error.UnsupportedBody;
    defer s.endSelection(sw, sel);
    const node = try switch_cases.statement(sel.index, p.tree, ds.value_expr);
    var buf: [2]Ast.Node.Index = undefined;
    const stmts = p.tree.blockStatements(&buf, node) orelse return error.UnsupportedBody;
    if (stmts.len == 0 or p.tree.nodeTag(stmts[stmts.len - 1]) != .@"break") return error.UnsupportedBody;
    if (sel.body.len != 2 or p.tag(sel.body[0]) != .block or try p.breakTarget(sel.body[1]) != sw or try p.result(sel.body) != sel.body[0].toRef()) return error.UnsupportedBody;
    const block = sel.body[0];
    const inner = p.blockBody(block);
    if (inner.len < ds.variables.len + 2 or try p.voidTarget(inner[inner.len - 1]) != block) return error.UnsupportedBody;
    const end = inner.len - 2;
    if (p.tag(inner[end]) != .extended or p.data(inner[end]).extended.opcode != .restore_err_ret_index) return error.UnsupportedBody;
    // Operand instructions can separate stores. Match the final stores
    // backwards so assignments earlier in the block remain statements.
    var first = end;
    var remaining = ds.variables.len;
    while (remaining != 0) {
        if (first == 0) return error.UnsupportedBody;
        first -= 1;
        if (p.tag(inner[first]) == .store_node) remaining -= 1;
    }
    const base = s.deferred.items.len;
    const outer = s.variables.count();
    if (try s.statementsBeforeReturn(stmts[0 .. stmts.len - 1], inner[0..first], result, depth + 1, null)) return error.UnsupportedBody;
    if (s.deferred.items.len != base or s.variables.count() != outer) return error.UnsupportedBody;
    var next = start;
    var cursor = first;
    for (inner[first..end], first..) |inst, pos| {
        if (p.tag(inst) != .store_node) continue;
        if (next >= body.len or try s.statementsBeforeReturn(&.{}, inner[cursor..pos], result, depth + 1, null)) return error.UnsupportedBody;
        cursor = pos + 1;
        const store = p.storeOperands(inst);
        const alloc = store.lhs.toIndex() orelse return error.UnsupportedBody;
        var ref = store.lhs;
        if (p.tag(alloc) == .alloc) {
            if (p.tag(body[next]) != .make_ptr_const or p.data(body[next]).un_node.operand != ref) return error.UnsupportedBody;
            ref = body[next].toRef();
            next += 1;
        } else if (p.tag(alloc) != .alloc_mut) return error.UnsupportedBody;
        if (next >= body.len or p.tag(body[next]) != .dbg_var_ptr or p.data(body[next]).str_op.operand != ref or p.addresses.contains(ref)) return error.UnsupportedBody;
        const ty = try s.localScalar(try s.boundType(p.data(alloc).un_node.operand));
        const value = try s.scalarValue(ty, store.rhs, depth + 1);
        if (ref == store.lhs) try s.variables.put(s.arena, ref, .{ .ty = ty, .ref = value }) else try s.bindConst(ref, .typed(ty, value));
        next += 1;
    }
    if (cursor != end or next <= index) return error.UnsupportedBody;
    return next - index - 1;
}

fn destructureConstants(s: *Sema, stmt: Ast.Node.Index, body: []const Inst.Index, depth: u32) !usize {
    const p = &s.file.program;
    const check = p.zir.extraData(Inst.ValidateDestructure, p.data(body[0]).pl_node.payload_index).data;
    if (check.destructure_node.toAbsolute(s.baseline) != stmt or p.tree.nodeTag(stmt) != .assign_destructure) return error.UnsupportedBody;
    s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(stmt))).?;
    const base = try s.infer(check.operand, depth + 1, null);
    const len: usize = switch (base) {
        .overflow => 2,
        .tuple => |fields| fields.len,
        else => return error.UnsupportedBody,
    };
    if (check.expect_len != len) return error.TypeMismatch;

    // AstGen emits all projections and stores before resolving any bindings.
    // Discards have no store, so use the projection's original field index.
    var end: usize = 1;
    while (end < body.len and p.tag(body[end]) == .elem_val_imm) : (end += 2) {
        if (end + 1 >= body.len or p.tag(body[end + 1]) != .store_to_inferred_ptr) return error.UnsupportedBody;
    }
    var next = end;
    var pos: usize = 1;
    while (pos < end) : (pos += 2) {
        const field = p.data(body[pos]).elem_val_imm;
        const store = p.storeOperands(body[pos + 1]);
        if (field.operand != check.operand or field.idx >= len or store.rhs != body[pos].toRef()) return error.UnsupportedBody;
        if (p.tag(store.lhs.toIndex() orelse return error.UnsupportedBody) != .alloc_inferred) return error.UnsupportedBody;
        if (next + 1 >= body.len or p.tag(body[next]) != .resolve_inferred_alloc or p.data(body[next]).un_node.operand != store.lhs or
            p.tag(body[next + 1]) != .dbg_var_ptr or p.data(body[next + 1]).str_op.operand != body[next].toRef()) return error.UnsupportedBody;
        const value = if (base == .overflow) try s.overflowField(base, field.idx) else base.tuple[field.idx];
        if (value != .integer) return error.UnsupportedBody;
        try s.bindConst(body[next].toRef(), value);
        next += 2;
    }
    return next - 1;
}

fn lowerSubscript(s: *Sema, i: Inst.Index, depth: u32) anyerror!Local {
    if (depth >= 64) return error.ExpressionTooDeep;
    const op = subscript.read(&s.file.program.zir, i) orelse return error.UnsupportedExpression;
    const lhs, const start_ref = switch (op) {
        .elem_ptr_load, .elem_ptr_node => |bin| .{ bin.lhs, bin.rhs },
        inline .slice_start, .slice_end, .slice_sentinel, .slice_length => |slice| .{ slice.lhs, slice.start },
    };
    const base = try s.localAt(lhs, depth + 1) orelse return error.UnsupportedExpression;
    if (base == .mutable_overflow and op == .elem_ptr_load) {
        const ptr = base.mutable_overflow[try s.tupleIndex(start_ref, depth, 2)];
        return s.loadScalar(ptr.ptr, .{ .integer = ptr.ty });
    }
    if (base == .vector_storage and op == .elem_ptr_load) {
        const seq = base.vector_storage;
        const index = try s.coerce(try s.expression(start_ref, depth + 1, usize_type), usize_type);
        try s.checkBound(index, .lt, seq.len);
        return s.loadScalar(try s.elementPtr(seq, index), seq.elem.scalar);
    }
    if ((base == .int_vector or base == .byte_vector) and op == .elem_ptr_load) {
        const index = s.knownInt(try s.expression(start_ref, depth + 1, usize_type)) orelse return error.RuntimeArgument;
        if (index < 0 or index >= vectorLen(base)) return error.IndexOutOfBounds;
        return .typed(.{ .integer = vectorInt(base) }, try s.vectorLane(base, @intCast(index)));
    }
    if (base == .overflow and op == .elem_ptr_load) {
        const index = try s.expression(start_ref, depth + 1, usize_type);
        const n = s.knownInt(index) orelse return error.UnsupportedExpression;
        return s.overflowField(base, n);
    }
    if (base == .tuple and (op == .elem_ptr_load or op == .elem_ptr_node)) {
        return base.tuple[try s.tupleIndex(start_ref, depth, base.tuple.len)];
    }
    if (base == .vector_arg and op == .elem_ptr_load) {
        const v = base.vector_arg;
        const index = try s.tupleIndex(start_ref, depth, v.lanes.len);
        const n = v.lanes[index];
        if (v.ty.lane == .layout_int) return switch (n) {
            .small => |value| .{ .wide_int = .{ .ty = v.ty.lane.layout_int, .number = value } },
            .spill => |value| .{ .spill = .{ .ty = v.ty.lane.layout_int, .number = value } },
        };
        const ty = try v.ty.lane.child().scalar();
        return .typed(ty, try s.add(.{ .width = ty.storage(), .kind = .{ .constant = @intCast(n.small) } }));
    }
    if (base == .field_names and (op == .elem_ptr_load or op == .elem_ptr_node)) {
        const index = try s.tupleIndex(start_ref, depth, base.field_names.len());
        var name = try s.inlineString(.{ .literal = try s.fieldName(base.field_names, index) });
        name.sequence.array_ptr = false;
        return name;
    }
    if (base == .process and base.process.field == .vector and op == .slice_start) {
        var view = base.process;
        const start = try s.coerce(try s.expression(start_ref, depth + 1, usize_type), usize_type);
        try s.checkBound(start, .lte, view.len);
        view.len = (try s.binary(.sub, usize_type, .typed(usize_type, view.len), .typed(usize_type, start))).value.ref;
        view.ptr = try s.indexPtr(view.ptr, start, 8);
        return .{ .process = view };
    }
    if ((base == .process or base == .many_string) and (op == .elem_ptr_load or op == .elem_ptr_node)) {
        const index = try s.coerce(try s.expression(start_ref, depth + 1, usize_type), usize_type);
        const env = base == .process and base.process.field == .slice;
        if (base == .process) {
            if (!env and base.process.field != .vector) return error.TypeMismatch;
            try s.checkBound(index, if (env) .lte else .lt, base.process.len);
        }
        return s.stringAt(if (base == .process) base.process.ptr else base.many_string, index, env);
    }
    if (base == .slice_ptr and base.slice_ptr.elem == .scalar and op == .elem_ptr_load) {
        const index = try s.coerce(try s.expression(start_ref, depth + 1, usize_type), usize_type);
        if (base.isC()) try s.rejectAddress(.eq, base.slice_ptr.ptr);
        if (base.slice_ptr.extent) |limit| try s.checkBound(index, .lt, limit);
        const ptr = try s.indexPtr(base.slice_ptr.ptr, index, base.slice_ptr.elem.layout().size);
        return s.loadScalar(ptr, base.slice_ptr.elem.scalar);
    }
    if (op == .slice_sentinel and base != .slice_ptr) return error.UnsupportedExpression;
    if (base == .slice_ptr and (op == .slice_end or op == .slice_sentinel)) {
        const ptr = base.slice_ptr;
        if (ptr.is_c) try s.rejectAddress(.eq, ptr.ptr);
        if (ptr.elem != .scalar or ptr.elem.scalar != .integer) return error.UnsupportedExpression;
        const start = try s.coerce(try s.expression(start_ref, depth + 1, usize_type), usize_type);
        const terminated = op == .slice_sentinel;
        const end_ref = if (terminated) op.slice_sentinel.end else op.slice_end.end;
        const end = try s.coerce(try s.expression(end_ref, depth + 1, usize_type), usize_type);
        if (ptr.extent) |limit| try s.checkBound(end, if (terminated) .lt else .lte, limit);
        const view = try s.subslice(ptr.view(lhs, end), start, end, null, true, if (terminated) 0 else null);
        if (terminated) {
            try s.requireZeroSentinel(op.slice_sentinel.sentinel, depth + 1);
            const ty = ptr.elem.scalar.integer;
            const address = try s.indexPtr(ptr.ptr, end, ptr.elem.layout().size);
            const actual = try s.loadScalar(address, ptr.elem.scalar);
            const mismatch = try s.runtimeCompare(.neq, actual.integer.value.ref, try s.coerce(.{ .literal = 0 }, ty), ty);
            try s.endTrap();
            try s.beginElse(mismatch.runtime);
        }
        return view;
    }
    if (base != .sequence) return error.TypeMismatch;
    const seq = base.sequence;
    const start = try s.coerce(try s.expression(start_ref, depth + 1, usize_type), usize_type);
    if (op == .elem_ptr_load or op == .elem_ptr_node) {
        try s.checkBound(start, if (seq.sentinel != null) .lte else .lt, seq.len);
        // A specialized slice's bytes are part of the unit key. Keep a
        // known subscript constant for subsequent comptime arguments. A
        // runtime length may still guard a literal passed to an inline call.
        const ptr = s.values.items[seq.ptr].kind;
        const index = s.values.items[start].kind;
        if (ptr == .data and index == .constant and seq.sentinel == null and seq.elem.same(.{ .scalar = .{ .integer = byte } }) and s.values.items[seq.len].kind == .constant) {
            const dep = s.bindings.items[ptr.data].dependency;
            if (dep.target == null and dep.kind == .string and dep.kind.string == .literal) {
                const value = dep.kind.string.literal[index.constant];
                return .{ .integer = .typed(byte, try s.coerce(.{ .literal = value }, byte)) };
            }
        }
        if (seq.elem == .row) {
            const row: Sequence = .{
                .elem = .{ .scalar = seq.elem.row.elem },
                .array = true,
                .ptr = try s.elementPtr(seq, start),
                .len = try s.coerce(.{ .literal = seq.elem.row.len }, usize_type),
                .writer = if (writableElement(seq, lhs)) i.toRef() else .none,
                .local_storage = seq.local_storage,
            };
            return if (op == .elem_ptr_load) s.arrayCopy(row) else .{ .sequence = row };
        }
        return s.elementValue(seq, start, i.toRef());
    }
    // Keep the fused count: subtracting a runtime start from the checked
    // end would lose the fixed array length of xs[start..][0..4].
    var count: ?Operand = null;
    const end = switch (op) {
        .slice_start => seq.len,
        .slice_end => |slice| try s.coerce(try s.expression(slice.end, depth + 1, usize_type), usize_type),
        .slice_length => |slice| blk: {
            count = .typed(usize_type, try s.coerce(try s.expression(slice.len, depth + 1, usize_type), usize_type));
            break :blk (try s.binary(.add, usize_type, .typed(usize_type, start), count.?)).value.ref;
        },
        else => unreachable,
    };
    var sentinel = seq.sentinel;
    if (op != .slice_start) {
        // A slice ending at the logical length inherits the sentinel. A
        // slice including the terminator counts it as an ordinary element.
        const logical: Operand = .typed(usize_type, seq.len);
        const limit = if (sentinel != null) (try s.binary(.add, usize_type, logical, .{ .literal = 1 })).value.ref else seq.len;
        try s.checkBound(end, .lte, limit);
        const bound = s.knownInt(Operand.typed(usize_type, end));
        if (bound == null or bound != s.knownInt(logical)) sentinel = null;
    }
    return s.subslice(seq, start, end, count, op != .slice_start or seq.array or seq.array_ptr, sentinel);
}

fn subslice(s: *Sema, seq: Sequence, start: ir.Ref, end: ir.Ref, count: ?Operand, fixed: bool, sentinel: ?u64) !Local {
    const len = count orelse blk: {
        try s.checkBound(start, .lte, end);
        break :blk try s.binary(.sub, usize_type, .typed(usize_type, end), .typed(usize_type, start));
    };
    var view = seq;
    view.table = seq.descriptorTable();
    if (seq.alignment) |a| {
        // A dynamic index still preserves the stride's power-of-two factor.
        const offset = s.knownInt(.typed(usize_type, start)) orelse 1;
        view.alignment = @fromBackingInt(@intCast(@min(@backingInt(a), @ctz(offset) + @ctz(seq.elem.layout().size))));
    }
    view.ptr = try s.elementPtr(seq, start);
    view.len = len.value.ref;
    view.array = false;
    view.array_ptr = fixed and (s.evaluation.depth != 0 or s.knownInt(len) != null);
    view.sentinel = sentinel;
    return .{ .sequence = view };
}

fn sequenceBytes(s: *Sema, seq: Sequence) !ir.Ref {
    const stride = seq.elem.layout().size;
    if (stride == 1) return seq.len;
    return (try s.binary(.mul, usize_type, .typed(usize_type, seq.len), .{ .literal = stride })).value.ref;
}

fn checkCopy(s: *Sema, dst: Sequence, src: Sequence, allow_overlap: bool) !void {
    switch (try s.compare(.neq, dst.len, src.len, usize_type)) {
        .known => |different| if (different) return error.TypeMismatch,
        .runtime => |mismatch| {
            try s.endTrap();
            try s.beginElse(mismatch);
        },
    }
    if (allow_overlap) return;
    // Pointer differences are in bytes, but slice lengths count elements.
    const bytes = try s.sequenceBytes(dst);
    // Only one saturating difference can be nonzero.
    const a: Operand = .typed(usize_type, dst.ptr);
    const b: Operand = .typed(usize_type, src.ptr);
    const forward = try s.binary(.sub_sat, usize_type, a, b);
    const backward = try s.binary(.sub_sat, usize_type, b, a);
    const distance = try s.binary(.bit_or, usize_type, forward, backward);
    const overlap = (try s.compare(.lt, distance.value.ref, bytes, usize_type)).runtime;
    try s.endTrap();
    try s.beginElse(overlap);
}

const MemoryInput = union(enum) { fill: ir.Ref, copy: Sequence };

fn poison(s: *Sema, dst: ir.Ref, bytes: ir.Ref) !void {
    _ = try s.add(.{ .width = .qword, .kind = .{ .poison = .{ .dst = dst, .bytes = bytes } } });
}

fn poisonElement(s: *Sema, dst: ir.Ref, elem: Program.Element) !void {
    try s.poison(dst, try s.coerce(.{ .literal = elem.layout().size }, usize_type));
}

fn lowerMemory(s: *Sema, inst: Inst.Index, stmt: Ast.Node.Index) !void {
    const p = &s.file.program;
    if (p.data(inst).pl_node.src_node.toAbsolute(s.baseline) != stmt) return error.UnsupportedBody;
    s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(stmt))).?;
    const bin = p.storeOperands(inst);
    // &array names the allocation directly. A further ref takes the
    // address of the view itself, not the storage it describes.
    const dest = switch (p.tag(bin.lhs.toIndex() orelse return error.UnsupportedBody)) {
        .ref => return error.UnsupportedBody,
        .field_ptr, .field_ptr_load => try s.infer(bin.lhs, 0, null),
        else => try s.localAt(bin.lhs, 0) orelse return error.UnsupportedBody,
    };
    if (dest != .sequence or dest.sequence.writer == .none) return error.UnsupportedBody;
    const seq = dest.sequence;
    // Snapshot both operands before entering the loop, even for an empty range.
    if (p.tag(inst) == .memset) {
        if (seq.elem != .scalar) return error.UnsupportedBody;
        if (bin.rhs == .undef) return s.poison(seq.ptr, try s.sequenceBytes(seq));
        return s.memoryLoop(seq, .{ .fill = try s.scalarValue(seq.elem.scalar, bin.rhs, 0) }, false);
    }
    if (seq.elem != .scalar and seq.elem != .slice) return error.UnsupportedBody;
    const src = try s.sequenceArgument(bin.rhs, seq.elem, .slice, 0);
    if (seq.elem == .slice) {
        const dst = seq.descriptorTable() orelse return error.UnsupportedBody;
        if (dst != src.table) {
            if (s.scratch_tables.getPtr(dst)) |scratch| {
                try scratch.write(src.table);
            } else if (!seq.local_storage) {
                const scratch = s.scratch_tables.getPtr(src.table orelse return error.UnsupportedBody) orelse return error.UnsupportedBody;
                try scratch.copyBack(dst);
            }
        }
    }
    const move = p.tag(inst) == .memmove;
    try s.checkCopy(seq, src, move);
    const input: MemoryInput = .{ .copy = src };
    if (!move) return s.memoryLoop(seq, input, false);

    // When the destination starts higher, consume the tail before overwriting it.
    const split = (try s.compare(.gt, seq.ptr, src.ptr, usize_type)).runtime;
    try s.memoryLoop(seq, input, true);
    const yes = try s.endArm(seq.ptr);
    try s.beginElse(split);
    try s.memoryLoop(seq, input, false);
    _ = try s.merge(split, yes, try s.endArm(seq.ptr), .qword);
}

fn memoryLoop(s: *Sema, seq: Sequence, input: MemoryInput, reverse: bool) anyerror!void {
    const zero = try s.coerce(.{ .literal = 0 }, usize_type);
    const header = std.math.cast(ir.Ref, s.blocks.items.len + 1) orelse return error.FunctionTooLarge;
    const initial = std.math.cast(ir.Ref, s.arguments.items.len) orelse return error.FunctionTooLarge;
    try s.arguments.append(s.arena, if (reverse) seq.len else zero);
    const index = try s.add(.{ .width = .qword, .kind = .{ .loop_param = undefined } });
    try s.blocks.append(s.arena, .{ .line = s.debugLine(), .end = index, .exit = .{ .enter = .carry(header, initial, 1) } });
    const guard = (try s.compare(if (reverse) .gt else .lt, index, if (reverse) zero else seq.len, usize_type)).runtime;
    const at = if (reverse) (try s.binary(.sub, usize_type, .typed(usize_type, index), .{ .literal = 1 })).value.ref else index;
    const ptr = try s.elementPtr(seq, at);
    if (s.evaluation.depth != 0 and input == .copy) {
        try s.comptimeMove(ptr, try s.elementPtr(input.copy, at), seq.elem.layout().size);
    } else if (seq.elem == .slice) {
        try s.snapshotArray(ptr, try s.elementPtr(input.copy, at), .{ .integer = usize_type }, 2);
    } else if (seq.elem == .row) {
        try s.snapshotArray(ptr, input.fill, seq.elem.row.elem, seq.elem.row.len);
    } else {
        const width = seq.elem.scalar.storage();
        const value = switch (input) {
            .fill => |fill| fill,
            .copy => |src| try s.add(.{ .width = width, .kind = .{ .load = .{ .ptr = try s.elementPtr(src, at), .offset = 0 } } }),
        };
        _ = try s.add(.{ .width = width, .kind = .{ .store = .{ .ptr = ptr, .offset = 0, .value = value } } });
    }
    var next = at;
    const back = try s.repeatLoop(header, &.{&next}, &.{}, if (reverse) null else seq.len, .advance, .plain_void);
    s.values.items[index].kind.loop_param = .{ .entry = header - 1, .guard = guard, .back = back };
    try s.beginElse(guard);
}

pub fn elementTarget(s: *const Sema, lhs: Inst.Ref) ?Inst.Bin {
    const p = &s.file.program;
    const op = subscript.read(&p.zir, lhs.toIndex() orelse return null) orelse return null;
    if (op != .elem_ptr_node) return null;
    var target = op.elem_ptr_node;
    // AstGen takes the address of a slice parameter for an indexed store.
    const base = target.lhs.toIndex() orelse return target;
    if (p.tag(base) == .ref) {
        const operand = p.data(base).un_tok.operand;
        if (p.tag(operand.toIndex() orelse return target) == .param) target.lhs = operand;
    }
    return target;
}

fn inlineVariable(s: *Sema, ptr: Inst.Index, rhs: Inst.Ref) !Variable {
    const ty = try s.localScalar(try s.boundType(s.file.program.data(ptr).un_node.operand));
    const ref = try s.initialScalar(ty, rhs);
    if (ref) |r| if (s.values.items[r].kind != .constant) return error.UnsupportedBody;
    return .{ .ty = ty, .ref = ref, .comptime_depth = s.runtime_depth };
}

fn loadVariable(s: *Sema, ptr: Inst.Ref) !Local {
    const binding = s.locals.get(ptr) orelse if (s.outer) |outer| outer.locals.get(ptr) else null;
    if (binding) |local| {
        if (local == .comptime_integer) return numberLocal(local.comptime_integer.value.*);
        // A typed destructured const is read through its result pointer.
        // Copy the constant into this frame before using its IR reference.
        if (local == .integer) return (try s.findLocal(ptr)).?;
    }
    const current = s.variables.get(ptr) orelse return if (s.outer != null) error.RuntimeArgument else error.UnsupportedExpression;
    const ref = current.ref orelse return error.Uninitialized;
    if (current.comptime_depth != null) return .typed(current.ty, ref);
    // A mutable local is runtime even when its last store was a literal.
    if (current.packed_type) |ty| return .{ .packed_value = .{ .ty = ty, .ref = try s.runtimeValue(ref) } };
    if (current.enum_type) |ty| return .{ .enum_value = .{ .ty = ty, .ref = try s.runtimeValue(ref) } };
    return .typed(current.ty, try s.runtimeValue(ref));
}

fn runtimeValue(s: *Sema, ref: ir.Ref) !ir.Ref {
    const value = s.values.items[ref];
    return if (value.kind == .constant) s.add(.{ .width = value.width, .kind = .{ .copy = ref } }) else ref;
}

// Check the source shape too: taking only the final ZIR store would drop
// any effects of earlier statements in the arm.
fn singleStore(p: *const Program, node: Ast.Node.Index, body: []const Inst.Index) ?Inst.Bin {
    var buf: [2]Ast.Node.Index = undefined;
    const stmts = p.tree.blockStatements(&buf, node) orelse &.{node};
    if (stmts.len != 1 or !iteration.assignment(p.tree, stmts[0])) return null;
    if (body.len < 2 or (p.result(body) catch return null) != .void_value) return null;
    const store = body[body.len - 2];
    if (p.tag(store) != .store_node) return null;
    return p.storeOperands(store);
}

const ConditionalStore = struct { split: ir.Ref, fallback: ?Inst.Ref = null };

fn assignAggregate(s: *Sema, inst: Inst.Index, stores: *aggregate.Stores) !void {
    const p = &s.file.program;
    if (p.tag(inst) == .validate_ptr_struct_init) return s.assignRecordElement(inst, stores);
    const dest = aggregate.Stores.destination(&p.zir, inst);
    if (p.tag(dest.toIndex() orelse return error.UnsupportedBody) != .ref_deref) return error.UnsupportedBody;
    const target = try s.localAt(dest, 0) orelse return error.UnsupportedBody;
    if (target != .sequence or target.sequence.writer == .none) return error.TypeMismatch;
    const dst = target.sequence;
    if (dst.elem != .scalar or dst.sentinel != null) return error.UnsupportedBody;
    const ptrs = aggregate.Stores.components(&p.zir, inst);
    if (s.knownInt(.typed(usize_type, dst.len)) != ptrs.len) return error.ArrayLengthMismatch;
    // Each initializer sees the preceding writes to its result location.
    for (ptrs, 0..) |ptr, index| {
        try s.storeScalar(dst.ptr, @intCast(index * dst.elem.layout().size), dst.elem.scalar, try stores.take(ptr.toRef()), 0);
    }
    if (stores.values.count() != 0) return error.UnsupportedBody;
}

fn assignIndirect(s: *Sema, store: Inst.Bin) !bool {
    const p = &s.file.program;
    const lhs = store.lhs.toIndex() orelse return false;
    if (p.tag(lhs) != .ref_deref and p.tag(lhs) != .field_ptr) return false;
    if (p.tag(lhs) == .ref_deref) if (s.pointerLocal(store.lhs)) |dest| if (dest == .record) {
        if (dest.record.borrow != .writable) return error.TypeMismatch;
        if (store.rhs == .undef) {
            try s.poisonElement(dest.record.ptr, .{ .record = dest.record.ty });
            return true;
        }
        const rhs = store.rhs.toIndex() orelse return error.TypeMismatch;
        if (p.tag(rhs) != .decl_literal) return error.UnsupportedBody;
        const src = try s.infer(store.rhs, 0, null);
        if (src != .record or !dest.record.ty.sameType(src.record.ty)) return error.TypeMismatch;
        if (src.record.borrows_local) return error.UnsupportedBody;
        try s.copyRecordFields(dest.record.ptr, src.record);
        return true;
    };
    if (s.pointerAt(store.lhs) != null) return false;
    const target = try s.localAt(store.lhs, 0) orelse return false;
    if (target == .descriptor) {
        _ = try s.storeDescriptor(target.descriptor, 0, store.rhs, 0);
        return true;
    }
    if (target == .pointer) {
        if (!target.pointer.writable) return error.TypeMismatch;
        try s.storeElement(store, target.pointer);
        return true;
    }
    if (target != .sequence or (p.tag(lhs) == .field_ptr and !target.sequence.array)) return false;
    const dst = target.sequence;
    if (dst.writer == .none) return error.UnsupportedBody;
    const rhs = store.rhs.toIndex() orelse return error.UnsupportedBody;
    const len = s.knownInt(.typed(usize_type, dst.len)) orelse return error.UnsupportedBody;
    if (s.locals.get(store.rhs)) |local| if (local == .widened_bytes) {
        if (len != 8 or dst.sentinel != null or !dst.elem.same(.{ .scalar = .{ .integer = ir.Width.word.integer() } })) return error.TypeMismatch;
        _ = try s.add(.{ .width = .qword, .kind = .{ .store_widened_bytes = .{ .src = local.widened_bytes, .dst = dst.ptr } } });
        return true;
    };
    if (!s.locals.contains(store.rhs) and (p.tag(rhs) == .bitcast or p.tag(rhs) == .switch_block)) {
        if (dst.sentinel != null or dst.elem != .scalar or dst.elem.scalar != .integer or dst.elem.scalar.integer != byte) return error.TypeMismatch;
        const ty = switch (len) {
            1, 2, 4, 8, 16 => try Int.init(.unsigned, @intCast(len * 8)),
            else => return error.UnsupportedExpression,
        };
        const context: ArmContext = .{ .array = .{ .lhs = store.lhs, .ty = ty } };
        const value = if (p.tag(rhs) == .switch_block) blk: {
            const key, const sw = try s.decodeSwitch(rhs, 0, .expression);
            break :blk try s.switchValue(key, sw, 0, context);
        } else try context.value(s, store.rhs, 0);
        if (value == .wide) {
            try s.storePair(dst.ptr, 0, value.wide.lo, value.wide.hi);
        } else {
            _ = try s.add(.{ .width = Program.storageWidth(ty), .kind = .{ .store = .{ .ptr = dst.ptr, .offset = 0, .value = value.integer.value.ref } } });
        }
        return true;
    }
    try s.copyArray(dst.ptr, dst.elem, @intCast(len), store.rhs, 0);
    return true;
}

fn copyArray(s: *Sema, dst: ir.Ref, elem: Program.Element, len: usize, operand: Inst.Ref, depth: u32) !void {
    const src = try s.arraySource(null, operand, elem, len, depth);
    if (len != try src.fixedLen(s)) return error.TypeMismatch;
    if (src.elem == .row) return s.snapshotArray(dst, src.ptr, src.elem.row.elem, len * src.elem.row.len);
    if (src.elem != .scalar) return error.TypeMismatch;
    try s.snapshotArray(dst, src.ptr, src.elem.scalar, len);
}

fn arrayCat(s: *Sema, bin: Inst.Bin, depth: u32) !Local {
    const left = try s.infer(bin.lhs, depth, null);
    const right = try s.infer(bin.rhs, depth, null);
    if (left != .sequence or right != .sequence) return error.UnsupportedExpression;
    const a = left.sequence;
    const b = right.sequence;
    if (a.elem != .scalar or !a.elem.same(b.elem)) return error.UnsupportedExpression;
    if ((a.sentinel orelse 0) != 0 or (b.sentinel orelse 0) != 0) return error.UnsupportedExpression;
    const terminated = a.sentinel == 0 or b.sentinel == 0;
    if ((!a.array and !a.array_ptr) or (!b.array and !b.array_ptr)) {
        const first = try s.knownBytes(a);
        const second = try s.knownBytes(b);
        if (first.len + second.len > Comptime.max_values) return error.NoSpaceLeft;
        var result = try s.inlineString(.{ .literal = try std.mem.concat(s.arena, u8, &.{ first, second }) });
        if (!terminated) result.sequence.sentinel = null;
        return result;
    }
    const by_ptr = a.array_ptr or b.array_ptr;
    const n = try a.fixedLen(s);
    const len = try std.math.add(u32, n, try b.fixedLen(s));
    const count = try std.math.add(u32, len, @intFromBool(terminated));
    const ptr = try s.stackSpace(try a.elem.layout().array(count));
    try s.copyToFreshArray(ptr, a);
    try s.copyToFreshArray(try s.indexPtr(ptr, a.len, a.elem.layout().size), b);
    if (terminated) try s.storeScalar(ptr, @intCast(len * a.elem.layout().size), a.elem.scalar, .zero, depth);
    return .{ .sequence = .{
        .elem = a.elem,
        .ptr = ptr,
        .len = try s.coerce(.{ .literal = len }, usize_type),
        .array = !by_ptr,
        .array_ptr = by_ptr,
        .sentinel = if (terminated) 0 else null,
        .local_storage = true,
    } };
}

// Fresh storage cannot overlap the source. A loop avoids keeping every
// element of a large array live at once.
fn copyToFreshArray(s: *Sema, ptr: ir.Ref, src: Sequence) !void {
    const len = try src.fixedLen(s);
    if (len <= 16 or s.evaluation.depth != 0) return s.snapshotArray(ptr, src.ptr, src.elem.scalar, len);
    var dst = src;
    dst.ptr = ptr;
    try s.memoryLoop(dst, .{ .copy = src }, false);
}

fn arrayCopy(s: *Sema, seq: Sequence) !Local {
    const len = s.knownInt(.typed(usize_type, seq.len)) orelse return error.TypeMismatch;
    const count = len + @intFromBool(seq.sentinel != null);
    const ptr = try s.stackSpace(try seq.elem.layout().array(@intCast(count)));
    switch (seq.elem) {
        .scalar => |scalar| if (seq.sentinel == null)
            try s.copyToFreshArray(ptr, seq)
        else
            try s.snapshotArray(ptr, seq.ptr, scalar, @intCast(count)),
        .slice => try s.snapshotArray(ptr, seq.ptr, .{ .integer = usize_type }, @intCast(2 * count)),
        .row => |row| try s.snapshotArray(ptr, seq.ptr, row.elem, @intCast(row.len * count)),
        else => return error.UnsupportedBody,
    }
    return .{ .sequence = .{ .elem = seq.elem, .ptr = ptr, .len = seq.len, .array = true, .sentinel = seq.sentinel, .sentinel_binding = seq.sentinel_binding, .local_storage = true } };
}

fn recordInput(s: *Sema, call: Inst.Index, arg: Inst.Ref, elem: Program.Element, depth: u32) !RecordValue {
    if (try s.argumentFields(call, arg)) |fields| return (try s.recordInit(elem, fields, null, depth)).record;
    return s.recordOperand(arg, elem.record, depth);
}

fn recordArgument(s: *Sema, record: RecordValue) !ir.Ref {
    // Later arguments or the callee itself can write through an alias.
    // Only an immutable value already has its own stable storage.
    if (record.writer == null and record.borrow == .none) return record.ptr;
    return (try s.recordCopy(record)).record.ptr;
}

fn recordCopy(s: *Sema, record: RecordValue) !Local {
    var copy = record;
    copy.frozen = null;
    copy.ptr = try s.stackSpace(record.ty.layout);
    copy.context_owner = record.contextOwner();
    copy.writer = null;
    copy.borrow = .none;
    try s.copyRecordFields(copy.ptr, record);
    return .{ .record = copy };
}

fn copyVariant(s: *Sema, dest: ir.Ref, src: ir.Ref, layout: Layout) !void {
    const elem = try Int.init(.unsigned, @intCast(layout.alignment * 8));
    try s.snapshotArray(dest, src, .{ .integer = elem }, @divExact(layout.size, layout.alignment));
}

fn copyRecordFields(s: *Sema, dest: ir.Ref, record: RecordValue) !void {
    const src = record.ptr;
    // Padding is not initialized. Copy only the declared fields.
    for (record.ty.fields) |field| {
        if (field.ty == .tagged) {
            try s.copyVariant(try s.fieldPtr(dest, field.offset), try s.fieldPtr(src, field.offset), field.ty.tagged.layout);
            continue;
        }
        if (field.ty == .record) {
            try s.copyRecordFields(try s.fieldPtr(dest, field.offset), .{ .ty = field.ty.record, .ptr = try s.fieldPtr(src, field.offset) });
            continue;
        }
        if (field.ty == .void_value) continue;
        if (field.ty == .slice or field.ty == .slice_string) {
            try s.snapshotArray(try s.fieldPtr(dest, field.offset), try s.fieldPtr(src, field.offset), .{ .integer = usize_type }, 2);
            continue;
        }
        if (field.ty == .array) {
            const array = field.ty.array;
            try s.snapshotArray(try s.fieldPtr(dest, field.offset), try s.fieldPtr(src, field.offset), array.leaf.elem, array.count());
            continue;
        }
        if (field.ty == .optional) {
            const value = try s.loadOptional(src, field.offset, field.ty.optional);
            try s.storeOptional(dest, field.offset, value.optional);
            continue;
        }
        const width = try field.ty.storage();
        const value = try s.add(.{ .width = width, .kind = .{ .load = .{ .ptr = src, .offset = field.offset } } });
        _ = try s.add(.{ .width = width, .kind = .{ .store = .{ .ptr = dest, .offset = field.offset, .value = value } } });
    }
}

// A value copy preserves undefined storage. Only a subsequent load
// needs the interpreter to check that the bytes are initialized.
fn comptimeMove(s: *Sema, dst: ir.Ref, src: ir.Ref, bytes: u32) !void {
    _ = try s.add(.{ .width = .qword, .kind = .{ .comptime_move = .{ .dst = dst, .src = src, .bytes = bytes } } });
}

fn snapshotArray(s: *Sema, dst: ir.Ref, src: ir.Ref, elem: Program.Scalar, len: usize) !void {
    if (s.evaluation.depth != 0) return s.comptimeMove(dst, src, (try elem.layout().array(len)).size);
    // Snapshot all loads before emitting stores, since the ranges can overlap.
    if (len > (Comptime.max_values -| s.values.items.len) / 2) return error.NoSpaceLeft;
    const width = elem.storage();
    const size = elem.layout().size;
    const first = s.values.items.len;
    for (0..len) |index| {
        const offset: u32 = @intCast(index * size);
        _ = try s.add(.{ .width = width, .kind = .{ .load = .{ .ptr = src, .offset = offset } } });
    }
    for (first..s.values.items.len) |v| {
        const offset: u32 = @intCast((v - first) * size);
        _ = try s.add(.{ .width = width, .kind = .{ .store = .{ .ptr = dst, .offset = offset, .value = @intCast(v) } } });
    }
}

// A pointer can expose a field without supporting construction, copying or
// calling every sibling field. Compute all storage before exposing an offset.
const PointerLayout = struct {
    layout: Layout,
    fields: []const Field,
    offsets: []const u32,
    reached: Target,
    record: ?*const Program.Record = null,

    const Field = struct {
        name: []const u8,
        ty: Inst.Ref,
        value: Program.Record.FieldType = .layout_only,
        nested: ?Files.Namespace = null,
        errors: ?*ErrorNames = null,
        enumeration: ?*const Enum = null,
    };

    // Imported field aliases need the current file graph, so keep these
    // layouts out of Program's file-local cache. A result slot needs every
    // offset, but a caller can project a scalar without loading its siblings.
    fn valueRecord(s: *Sema, ns: Files.Namespace, reached: ?*std.ArrayList(Files.Namespace)) !?*const Program.Record {
        const file = s.files.by_path.values()[ns.file];
        const p = &file.program;
        const decl = p.zir.getStructDecl(ns.container);
        if (decl.layout != .auto or decl.field_names.len == 0 or decl.field_default_body_lens != null) return null;
        const layout = try PointerLayout.resolve(s, ns, 0);
        if (reached) |path| try path.appendSlice(s.arena, layout.reached);
        if (layout.record) |record| return record;
        const fields = try s.symbols.alloc(Program.Record.Field, layout.fields.len);
        for (layout.fields, fields, 0..) |f, *field, i| {
            field.* = .{
                .name = f.name,
                .offset = layout.offsets[i],
                .default_body = null,
                .ty = f.value,
            };
        }
        const record = try s.symbols.create(Program.Record);
        record.* = .{
            .file = file.path,
            .name = ns.name orelse "",
            .inst = ns.container,
            .factory = null,
            .literal = "",
            .fields = fields,
            .layout = layout.layout,
            .baseline = decl.fields_baseline_src_node,
        };
        const key = &p.zir.instructions.items(.data)[@backingInt(ns.container)];
        s.pointer_layouts.getPtr(key).?.*.?.record = record;
        return record;
    }

    fn integerLayout(s: *Sema, int: Int) Layout {
        const target = backend.target(s.files.abi, s.files.cpu);
        return .{ .size = int.abiSize(&target), .alignment = int.abiAlignment(&target) };
    }

    fn payloadLayout(payload: Layout, optional: bool) !Layout {
        if (!optional) return payload;
        // The presence byte follows the entire payload, including tail padding.
        return .{ .size = try std.math.add(u32, payload.size, payload.alignment), .alignment = payload.alignment };
    }

    fn storage(s: *Sema, file: *const Files.File, field: *Field, depth: u32, reached: *std.ArrayList(Files.Namespace)) anyerror!Layout {
        const p = &file.program;
        const ref = field.ty;
        var child = ref;
        if (ref.toIndex()) |i| if (p.tag(i) == .optional_type) {
            child = p.data(i).un_node.operand;
        };
        // Non-allowzero pointers and slices use their null pointer as the
        // optional discriminator. Their pointees need no layout here.
        if (try pointer.decode(&p.zir, child)) |ptr| {
            const word = (Program.Scalar{ .integer = usize_type }).layout();
            if (ptr.passing.isC()) return payloadLayout(word, child != ref);
            return if (ptr.passing.isSlice()) word.array(2) else word;
        }
        const ty = p.typeValue(child);
        if (ty == .layout_int) return payloadLayout(integerLayout(s, ty.layout_int), child != ref);
        if (child.toIndex() == null) {
            const scalar = try Program.Scalar.fromRef(child);
            if (child == ref) field.value = .{ .scalar = scalar };
            return payloadLayout(scalar.layout(), child != ref);
        }
        var fields: [names.max_fields][]const u8 = undefined;
        const path = try names.read(&p.zir, child, null, &fields);
        var origin: Files.Origin = .empty;
        const ns = s.files.bind(.alias, s.arena, file, path, reached, &origin) catch |err| switch (err) {
            error.ExpectedNamespace => null,
            error.UnsupportedExpression => return if (child == ref) selectedEnumStorage(s, file, path) else err,
            else => return err,
        };
        if (ns) |n| {
            const owner = &s.files.by_path.values()[n.file].program;
            if (try owner.recordType(n.container)) |r| {
                if (child == ref) field.value = .{ .record = r };
                return payloadLayout(r.layout, child != ref);
            }
            const nested = try PointerLayout.resolve(s, n, depth + 1);
            if (child == ref) field.nested = n;
            // Do not flatten a shared tree of layout-only children into
            // every parent path. Their storage needs fresh analysis.
            try s.visit(nested.reached);
            return payloadLayout(nested.layout, child != ref);
        }
        if (child != ref) {
            // Only proven error sets use the reserved zero error code for null.
            var walk: SetWalk = .{ .sema = s };
            var builder: Program.SetBuilder = .empty;
            try walk.visit(&builder, p, path);
            try s.visit(walk.reached.items);
            const set = try builder.finish(s.arena);
            if (set.members.len <= 255) field.errors = try set.fieldCodes(s.arena);
            return .{ .size = @sizeOf(?anyerror), .alignment = @alignOf(?anyerror) };
        }
        const def = try s.typeDefinition(file, path, reached);
        if (def.extended()) |i| {
            if (def.file.program.data(i).extended.opcode != .enum_decl) return error.UnsupportedSignature;
            const e = try s.fileEnum(def.file, i, def.enum_name);
            field.enumeration = e;
            // A record tag stores an instruction in the record's own file.
            if (def.file == file and e.tag.bits() != 0 and e.tag.bits() <= 64 and std.mem.findScalar(u8, def.enum_name.?, ':') == null) {
                field.value = .{ .tag = .{ .name = def.enum_name.?, .ty = e.tag, .inst = i } };
            }
            return integerLayout(s, e.tag);
        }
        field.value = .{ .scalar = try Program.Scalar.fromRef(def.ref) };
        return field.value.scalar.layout();
    }

    // Only follow the fallback after observing a null ?type initializer
    // in its own namespace, including any @hasDecl on the root module.
    fn requireNullType(s: *Sema, file: *const Files.File, operand: Inst.Ref, walk: *ScalarWalk, depth: u32) !void {
        var fields: [names.max_fields][]const u8 = undefined;
        const path = try names.read(&file.program.zir, operand, null, &fields);
        var origin: Files.Origin = .empty;
        const opt = try s.files.bind(.scalar, s.arena, file, path, &walk.reached, &origin);
        const p = &opt.file.program;
        const ty = opt.decl.type_body orelse return error.UnsupportedExpression;
        if (opt.decl.kind != .@"const" or opt.decl.linkage != .normal or ty.len != 2 or
            try p.result(ty) != ty[0].toRef() or p.tag(ty[0]) != .optional_type or p.data(ty[0]).un_node.operand != .type_type) return error.UnsupportedExpression;
        var value = try p.scalarBody(opt.decl.value_body orelse return error.UnsupportedExpression);
        if (value.toIndex()) |i| if (p.tag(i) == .block) {
            value = try s.selectedScalar(opt.file, i, walk, depth, opt.decl.src_node);
        };
        if (value != .null_value) return error.UnsupportedExpression;
    }

    // A conditional enum has storage even when it has no addressable name
    // for enum values. Check every selector and only the chosen arm.
    fn selectedEnumStorage(s: *Sema, owner: *const Files.File, path: names.Path) !Layout {
        var walk: ScalarWalk = .{};
        var origin: Files.Origin = .empty;
        const bound = try s.files.bind(.scalar, s.arena, owner, path, &walk.reached, &origin);
        const file = bound.file;
        const p = &file.program;
        const decl = bound.decl;
        if (bound.index == null or decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null) return error.UnsupportedExpression;
        var body = decl.value_body orelse return error.UnsupportedExpression;
        for (0..64) |depth| {
            const i = (try p.result(body)).toIndex() orelse return error.UnsupportedExpression;
            if (body.len != 2 or body[0] != i) return error.UnsupportedExpression;
            if (p.tag(i) == .extended and p.data(i).extended.opcode == .enum_decl) {
                const e = try s.fileEnum(file, i, p.zir.nullTerminatedString(decl.name));
                try s.visit(walk.reached.items);
                return integerLayout(s, e.tag);
            }
            if (p.tag(i) != .block) return error.UnsupportedExpression;
            const choice = try p.conditional(i);
            const cond = choice.condition.toIndex() orelse return error.UnsupportedExpression;
            try p.checkSelector(p.blockBody(i), cond);
            if (p.tag(cond) == .is_non_null) {
                try requireNullType(s, file, p.data(cond).un_node.operand, &walk, @intCast(depth));
                body = choice.no;
            } else {
                const value = try s.scalarExpr(file, choice.condition, &walk, @intCast(depth), decl.src_node);
                body = if ((try s.coerceScalar(value, .boolean)).boolean) choice.yes else choice.no;
            }
            if (try p.breakTarget(body[body.len - 1]) != i) return error.UnsupportedExpression;
        }
        return error.ExpressionTooDeep;
    }

    fn resolve(s: *Sema, ns: Files.Namespace, depth: u32) !PointerLayout {
        if (depth >= 64) return error.ExpressionTooDeep;
        const file = s.files.by_path.values()[ns.file];
        const p = &file.program;
        const key = &p.zir.instructions.items(.data)[@backingInt(ns.container)];
        if (s.pointer_layouts.get(key)) |cached| return cached orelse error.ExpressionTooDeep;
        try s.pointer_layouts.put(s.arena, key, null);
        const decl = p.zir.getStructDecl(ns.container);
        if (decl.layout != .auto) return error.UnsupportedDeclaration;
        const count = decl.field_names.len;
        const raw = try aggregate.fields(&p.zir, ns.container, try s.arena.alloc(aggregate.Field, count));
        const fields = try s.arena.alloc(Field, count);
        const layouts = try s.arena.alloc(Layout, count);
        var reached: std.ArrayList(Files.Namespace) = .empty;
        for (raw, fields, layouts) |f, *field, *layout| {
            field.* = .{ .name = f.name, .ty = f.ty };
            layout.* = try storage(s, file, field, depth, &reached);
            // Pointers have a fixed layout even when the prototype depends
            // on other files. Decode only the selected table entry.
            if (f.type_body.len == 3 and p.tag(f.type_body[0]) == .block_inline and f.type_body[1].toRef() == f.ty) {
                if (try pointer.decode(&p.zir, f.ty)) |ptr| {
                    if (ptr.passing == .read_only and ptr.elem == f.type_body[0].toRef()) field.value = .{ .callback = .{ .deferred = f.type_body } };
                }
            }
        }
        const offsets = try s.arena.alloc(u32, Layout.storageLen(.auto, @intCast(count)));
        const result: PointerLayout = .{ .fields = fields, .offsets = offsets, .layout = try Layout.structure(.auto, layouts, offsets), .reached = reached.items };
        s.pointer_layouts.getPtr(key).?.* = result;
        return result;
    }
};

const PointerField = struct {
    offset: u32,
    ty: Inst.Ref,
    value: Program.Record.FieldType,
    file: *const Files.File,
    errors: ?*ErrorNames,
    enumeration: ?*const Enum,

    fn valueType(f: PointerField) !Program.Record.FieldType {
        if (f.errors) |codes| return .{ .optional_error = codes };
        if (try f.file.program.optionalPayload(f.ty)) |payload| {
            if (payload != .integer) return error.UnsupportedSignature;
            return .{ .optional = payload.integer };
        }
        return .{ .scalar = try Program.Scalar.fromRef(f.ty) };
    }
};

fn pointerField(s: *Sema, identity: ?*const Inst.Data, name: []const u8) !PointerField {
    const ns = s.incomplete_types.get(identity orelse return error.UnsupportedExpression) orelse return error.UnsupportedExpression;
    const layout = try PointerLayout.resolve(s, ns, 0);
    try s.visit(layout.reached);
    for (layout.fields, 0..) |field, index| {
        if (!std.mem.eql(u8, field.name, name)) continue;
        return .{
            .offset = layout.offsets[index],
            .ty = field.ty,
            .value = if (field.nested) |nested| blk: {
                const record = try PointerLayout.valueRecord(s, nested, null) orelse break :blk field.value;
                break :blk .{ .record = record };
            } else field.value,
            .file = s.files.by_path.values()[ns.file],
            .errors = field.errors,
            .enumeration = field.enumeration,
        };
    }
    return error.MissingMember;
}

// Storage uses Zig's trailing presence byte. A null payload can
// be undefined, so only load it on the present edge.
fn loadOptional(s: *Sema, ptr: ir.Ref, offset: u32, int: Int) !Local {
    const payload: Program.Payload = .{ .integer = int };
    const width = payload.scalar().storage();
    const present = try s.add(.{ .width = .byte, .kind = .{ .load = .{ .ptr = ptr, .offset = offset + payload.scalar().layout().size } } });
    const split = (try s.runtimeCompare(.neq, present, try s.coerce(.{ .literal = 0 }, byte), byte)).runtime;
    const raw = try s.add(.{ .width = width, .kind = .{ .load = .{ .ptr = ptr, .offset = offset } } });
    const bits = try s.restorePadding(int, raw, .low);
    const yes = try s.endArm(if (width == .qword) bits else try s.packPayload(bits));
    try s.beginElse(split);
    const no = try s.endArm(try s.coerce(.{ .literal = @intFromBool(width != .qword) }, usize_type));
    const value = try s.merge(split, yes, no, .qword);
    return .{ .optional = .{
        .ty = payload,
        .ref = value,
        .status = if (width == .qword) (try s.binary(.xor, byte, .typed(byte, present), .{ .literal = 1 })).value.ref else null,
    } };
}

fn storeOptional(s: *Sema, ptr: ir.Ref, offset: u32, opt: Local.Optional) !void {
    const payload = opt.ty;
    const width = payload.scalar().storage();
    const bits = if (opt.status != null) opt.ref else try s.unpackPayload(opt.ref, width);
    const status = opt.status orelse try s.intCast(.typed(usize_type, opt.ref), byte, false);
    const present = try s.binary(.xor, byte, .typed(byte, status), .{ .literal = 1 });
    _ = try s.add(.{ .width = width, .kind = .{ .store = .{ .ptr = ptr, .offset = offset, .value = bits } } });
    _ = try s.add(.{ .width = .byte, .kind = .{ .store = .{ .ptr = ptr, .offset = offset + payload.scalar().layout().size, .value = try s.coerce(present, byte) } } });
}

fn fieldRoot(s: *const Sema, ref: Inst.Ref) Inst.Ref {
    const p = &s.file.program;
    var root = ref;
    while (root.toIndex()) |i| {
        if (p.tag(i) != .field_ptr) break;
        root = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data.lhs;
        if (s.locals.contains(root)) break;
    }
    return root;
}

// Bind the checked address for the entire assignment. The implicit load
// and result type queries must not evaluate the subscript again.
fn bindFieldElement(s: *Sema, ref: Inst.Ref) !?Inst.Ref {
    const root = s.fieldRoot(ref);
    if (root == ref or s.locals.contains(root)) return null;
    const target = s.elementTarget(root) orelse return null;
    const addr = try s.checkedElement(target, 0, .store);
    if (addr != .record) return error.TypeMismatch;
    try s.locals.put(s.arena, root, .{ .record = .{ .ptr = addr.record.ptr, .ty = addr.record.ty, .borrow = .writable } });
    return root;
}

fn fieldTarget(s: *Sema, ref: Inst.Ref) !?struct { base: Inst.Ref, ptr: ir.Ref, offset: u32, record: ?*const Program.Record, ty: Program.Record.FieldType, pointer_only: bool = false, enumeration: ?*const Enum = null } {
    const p = &s.file.program;
    const i = ref.toIndex() orelse return null;
    if (p.tag(i) != .field_ptr) return null;
    const outer = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
    const parent = outer.lhs.toIndex() orelse return error.UnsupportedBody;
    const name = p.zir.nullTerminatedString(outer.field_name_start);
    if (std.mem.eql(u8, name, "len")) if (s.cursorAt(outer.lhs)) |cursor| {
        if (!cursor.passing.isSlice() or cursor.optional) return error.TypeMismatch;
        return .{ .base = outer.lhs, .ptr = cursor.slot, .offset = 8, .record = null, .ty = .{ .scalar = .{ .integer = usize_type } } };
    };
    const base = if (p.tag(parent) == .ref) p.data(parent).un_tok.operand else outer.lhs;
    const obj = s.locals.get(base) orelse {
        var target = try s.fieldTarget(base) orelse return null;
        if (target.pointer_only) return error.TypeMismatch;
        if (target.ty == .slice_string or (target.ty == .slice and !target.ty.slice.optional)) {
            // The record owns the length word even when the elements are const.
            if (std.mem.eql(u8, name, "len")) {
                target.offset += 8;
                target.ty = .{ .scalar = .{ .integer = usize_type } };
            } else if (target.ty == .slice and std.mem.eql(u8, name, "ptr")) {
                target.pointer_only = true;
            } else return error.UnsupportedBody;
            return target;
        }
        if (target.ty != .record) return error.TypeMismatch;
        const ty = target.ty.record;
        const f = ty.fields[try ty.fieldIndex(name)];
        return .{ .base = target.base, .ptr = target.ptr, .offset = target.offset + f.offset, .record = ty, .ty = f.ty };
    };
    if (obj == .incomplete_pointer) {
        const ptr = obj.incomplete_pointer;
        if (!ptr.writable) return error.TypeMismatch;
        const f = try s.pointerField(ptr.identity, name);
        if (f.value == .tag) {
            _ = try f.enumeration.?.runtimeTag();
            return .{ .base = base, .ptr = ptr.ptr, .offset = f.offset, .record = null, .ty = f.value, .enumeration = f.enumeration };
        }
        return .{ .base = base, .ptr = ptr.ptr, .offset = f.offset, .record = null, .ty = try f.valueType() };
    }
    if (obj != .record or !obj.record.writable(base)) return error.TypeMismatch;
    const r = obj.record;
    const f = r.ty.fields[try r.ty.fieldIndex(name)];
    return .{ .base = base, .ptr = r.ptr, .offset = f.offset, .record = r.ty, .ty = f.ty };
}

fn assignRecordElement(s: *Sema, inst: Inst.Index, components: *aggregate.Stores) !void {
    const p = &s.file.program;
    const target = s.elementTarget(aggregate.Stores.destination(&p.zir, inst)) orelse return error.UnsupportedBody;
    const addr = try s.checkedElement(target, 0, .store);
    if (addr != .record) return error.TypeMismatch;
    const dest = addr.record.ptr;
    const ty = addr.record.ty;
    const fields = try components.record(&p.zir, inst, try s.arena.alloc(aggregate.InitField, ty.fields.len));
    // Zig passes the destination through to each field in source order.
    if (try s.initRecord(dest, 0, ty, fields, components, 0)) return error.UnsupportedBody;
}

fn assignMemory(s: *Sema, store: Inst.Bin) !void {
    if (s.locals.get(store.lhs)) |dest| if (dest == .vector_storage) {
        const seq = dest.vector_storage;
        if (store.rhs.toIndex()) |i| if (s.file.program.tag(i) == .splat and !s.locals.contains(store.rhs)) {
            return s.fillSplat(seq, i, 0);
        };
        const value = try s.infer(store.rhs, 0, null);
        if (value != .int_vector and value != .byte_vector) return error.TypeMismatch;
        if (vectorInt(value) != seq.elem.scalar.integer or vectorLen(value) != try seq.fixedLen(s)) return error.TypeMismatch;
        return s.storeVector(seq, value);
    };
    // A type result accepts only folded control flow and constant IR. Keep
    // each mutable copy in that expansion's own frame, never in its caller.
    const p = &s.file.program;
    if (s.type_result) if (store.lhs.toIndex()) |i| if (p.tag(i) == .field_ptr) {
        const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
        if (s.locals.get(field.lhs)) |local| if (local == .pointer_attrs) {
            const name = p.zir.nullTerminatedString(field.field_name_start);
            if (std.mem.eql(u8, name, "allowzero")) {
                const edge = try s.branch(store.rhs, 0);
                if (edge != .known) return error.UnsupportedSignature;
                s.locals.getPtr(field.lhs).?.pointer_attrs.allow_zero = edge.known;
                return;
            }
            if (!std.mem.eql(u8, name, "align")) return error.UnsupportedBody;
            const alignment = try s.pointerAlignment(store.rhs, 0);
            s.locals.getPtr(field.lhs).?.pointer_attrs.alignment = alignment;
            return;
        };
    };
    if (s.cursorAt(store.lhs)) |cursor| return s.storePointer(cursor, store.rhs);
    if (s.locals.get(store.lhs)) |dest| if (dest == .integer_slot) {
        const slot = dest.integer_slot;
        const value = try s.wideOperand(try s.infer(store.rhs, 0, null), slot.ty);
        return s.storePair(slot.ptr, 0, value.lo, value.hi);
    };
    if (s.locals.get(store.lhs)) |dest| if (dest == .single_slot) {
        const slot = dest.single_slot;
        const value = try s.optionalSingleValue(slot.ty, store.rhs, 0);
        if (s.in_loop and value.local_storage) return error.UnsupportedBody;
        slot.local_storage = slot.local_storage or value.local_storage;
        return s.storeOptionalSingle(slot.ptr, value);
    };
    if (s.locals.get(store.lhs)) |dest| if (dest == .wide_slot) {
        const slot = dest.wide_slot;
        return s.storeOptional(slot.ptr, 0, try s.wideOptionalValue(.{ .integer = slot.ty }, store.rhs, 0));
    };
    if (store.lhs.toIndex()) |i| if (p.tag(i) == .optional_payload_safe_ptr) {
        const dest = s.locals.get(p.data(i).un_node.operand) orelse return error.UnsupportedBody;
        if (dest != .wide_slot) return error.UnsupportedBody;
        const slot = dest.wide_slot;
        const present = try s.add(.{ .width = .byte, .kind = .{ .load = .{ .ptr = slot.ptr, .offset = 8 } } });
        const edge = try s.runtimeCompare(.eq, present, try s.coerce(.{ .literal = 0 }, byte), byte);
        try s.endTrap();
        try s.beginElse(edge.runtime);
        try s.locals.put(s.arena, store.lhs, .{ .pointer = .{ .ptr = slot.ptr, .ty = slot.ty, .writable = true, .local_storage = true } });
        defer _ = s.locals.remove(store.lhs);
        return s.storeScalar(slot.ptr, 0, .{ .integer = slot.ty }, store.rhs, 0);
    };
    if (s.locals.get(store.lhs)) |dest| if (dest == .record) {
        if (dest.record.borrow != .none or !dest.record.writable(store.lhs)) return error.TypeMismatch;
        const src = try s.recordOperand(store.rhs, dest.record.ty, 0);
        if (dest.record.ty.factory != null) {
            const a = dest.record.producer orelse return error.UnsupportedBody;
            const b = src.producer orelse return error.UnsupportedBody;
            if (a != b) {
                const dep = &s.bindings.items[@max(a, b)].dependency;
                if (dep.assigned_from) |prev| if (prev != @min(a, b)) return error.UnsupportedBody;
                dep.assigned_from = @min(a, b);
            }
        }
        s.locals.getPtr(store.lhs).?.record.owns_table = false;
        if (src.borrows_local) try s.locals.getPtr(store.lhs).?.record.borrowLocal(s.in_loop);
        return s.copyRecordFields(dest.record.ptr, src);
    };
    // Probing an array through localAt loads a slice descriptor, which may
    // still be undefined on the first assignment.
    const element = try s.bindFieldElement(store.lhs);
    defer {
        if (element) |root| _ = s.locals.remove(root);
    }
    if (try s.fieldTarget(store.lhs)) |field| {
        if (element != null and field.ty != .scalar) return error.UnsupportedBody;
        if (field.enumeration) |e| return s.storeTag(field.ptr, field.offset, e, store.rhs, 0);
        if (field.ty == .context or field.ty == .optional_context) {
            if (s.locals.get(field.base).?.record.borrow != .none) return error.UnsupportedBody;
            const optional = field.ty == .optional_context;
            if (try s.storeContext(field.ptr, field.offset, if (optional) field.ty.optional_context else field.ty.context, optional, store.rhs, 0)) {
                try s.locals.getPtr(field.base).?.record.borrowLocal(s.in_loop);
            }
            return;
        }
        if (field.ty == .slice) {
            const local = if (field.pointer_only) blk: {
                const slice = field.ty.slice;
                const value = try s.manyArgument(store.rhs, slice.elem, .forMany(!slice.writable, false), null, 0);
                const ptr = value.slice_ptr;
                _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = field.ptr, .offset = field.offset, .value = ptr.ptr } } });
                break :blk ptr.local_storage;
            } else try s.storeSliceField(field.ptr, field.offset, field.ty, store.rhs, 0);
            const owner = &s.locals.getPtr(field.base).?.record;
            if (field.ty.slice.elem == .slice) owner.owns_table = false;
            if (local) try owner.borrowLocal(s.in_loop);
            if (owner.borrow != .none) s.retention.stores_descriptor = true;
            return;
        }
        if (field.ty != .array) return s.storeField(field.ptr, field.offset, field.record, field.ty, store.rhs, 0);
    }
    if (try s.globalAddress(store.lhs)) |addr| {
        return s.storeScalar(addr.ptr, 0, addr.ty, store.rhs, 0);
    }
    if (try s.assignIndirect(store)) return;
    if (s.elementTarget(store.lhs)) |target| {
        if (s.locals.get(target.lhs)) |base| if (base == .vector_storage) {
            const seq = base.vector_storage;
            const index = try s.coerce(try s.expression(target.rhs, 0, usize_type), usize_type);
            try s.checkBound(index, .lt, seq.len);
            return s.storeScalar(try s.elementPtr(seq, index), 0, seq.elem.scalar, store.rhs, 0);
        };
        const addr = try s.checkedElement(target, 0, .store);
        if (addr == .slice) {
            _ = try s.storeDescriptor(addr.slice, 0, store.rhs, 0);
            return;
        }
        if (addr == .record) {
            const src = try s.recordOperand(store.rhs, addr.record.ty, 0);
            if (src.borrows_local) return error.UnsupportedBody;
            return s.copyRecordFields(addr.record.ptr, src);
        }
        if (addr == .boolean) {
            if (!addr.boolean.writable) return error.UnsupportedBody;
            if (store.rhs == .undef) return s.poisonElement(addr.boolean.ptr, .{ .scalar = .boolean });
            return s.storeScalar(addr.boolean.ptr, 0, .boolean, store.rhs, 0);
        }
        if (!addr.integer.writable) return error.UnsupportedBody;
        if (store.rhs == .undef) return s.poisonElement(addr.integer.ptr, .{ .scalar = .{ .integer = addr.integer.ty } });
        return s.storeElement(store, addr.integer);
    }
    if (s.pointerLocal(store.lhs)) |local| if (local == .descriptor) {
        _ = try s.storeDescriptor(local.descriptor, 0, store.rhs, 0);
        return;
    };
    const ptr = s.pointerAt(store.lhs) orelse return error.UnsupportedBody;
    if (!ptr.writable) return error.TypeMismatch;
    try s.storeScalar(ptr.ptr, 0, .{ .integer = ptr.ty }, store.rhs, 0);
}

fn storeElement(s: *Sema, store: Inst.Bin, ptr: Pointer) !void {
    // A compound assignment must not evaluate the call or subscript twice.
    const base = s.pointerBase(store.lhs);
    try s.locals.put(s.arena, base, .{ .pointer = ptr });
    defer _ = s.locals.remove(base);
    try s.storeScalar(ptr.ptr, 0, .{ .integer = ptr.ty }, store.rhs, 0);
}

fn assign(s: *Sema, store: Inst.Bin, conditional: ?ConditionalStore) !void {
    const current = s.variables.getPtr(store.lhs) orelse {
        if (s.pointerLocal(store.lhs)) |local| if (local == .comptime_element) {
            if (conditional != null) return error.RuntimeArgument;
            const elem = local.comptime_element;
            const ref = try s.scalarValue(.{ .integer = elem.lane }, store.rhs, 0);
            elem.value.* = s.knownInt(.typed(elem.lane, ref)) orelse return error.RuntimeArgument;
            return;
        };
        if (s.locals.get(store.lhs)) |local| switch (local) {
            .comptime_slice => |cell| {
                if (conditional != null or cell.runtime_depth != s.runtime_depth) return error.RuntimeArgument;
                // Replace the descriptor only after reading the old slice. Aliases keep their copy.
                cell.value.* = try s.knownSlice(store.rhs);
                return;
            },
            .comptime_integer => |cell| {
                if (conditional != null or cell.runtime_depth != s.runtime_depth) return error.UnsupportedBody;
                cell.value.* = try s.comptimeInteger(try s.infer(store.rhs, 0, null));
                return;
            },
            else => {},
        };
        try s.assignMemory(store);
        if (conditional) |cond| {
            // Only the guard dominates both arms. Computing the address on
            // the skipped edge could call a function or trip a bounds check.
            const operand = s.blocks.items[cond.split].exit.branch.lhs;
            const yes = try s.endArm(operand);
            try s.beginElse(cond.split);
            if (cond.fallback) |rhs| try s.assignMemory(.{ .lhs = store.lhs, .rhs = rhs });
            const no = try s.endArm(operand);
            _ = try s.merge(cond.split, yes, no, s.values.items[operand].width);
        }
        return;
    };
    const updated = if (conditional == null and (current.enum_type == null or store.rhs == .undef) and current.packed_type == null)
        try s.initialScalar(current.ty, store.rhs) orelse {
            if (current.comptime_depth) |depth| if (depth != s.runtime_depth) return error.UnsupportedBody;
            // A loop back edge holds pointers into the live SSA definitions.
            if (s.loop_continue != null and current.ref != null) return error.Uninitialized;
            current.ref = null;
            return;
        }
    else
        try current.operand(s, store.rhs);
    // A runtime branch cannot conditionally change a comptime binding.
    if (current.comptime_depth) |depth| {
        if (conditional != null or depth != s.runtime_depth or s.values.items[updated].kind != .constant) return error.UnsupportedBody;
    }
    if (conditional) |cond| {
        const yes = try s.endArm(updated);
        try s.beginElse(cond.split);
        // Both arms read the incoming definition. Publish only the join.
        const other = if (cond.fallback) |rhs| try current.operand(s, rhs) else current.ref orelse return error.UnsupportedBody;
        const no = try s.endArm(other);
        current.ref = try s.merge(cond.split, yes, no, current.ty.storage());
    } else current.ref = updated;
    // Only a definite first store can make an undefined local borrowable.
    if (s.file.program.addresses.contains(store.lhs)) {
        try s.borrowVariable(store.lhs, current.*);
        _ = s.variables.orderedRemove(store.lhs);
    }
}

fn isTry(tree: Ast, node: Ast.Node.Index) bool {
    return tree.nodeTag(node) == .@"try" or (tree.nodeTag(node) == .@"comptime" and tree.nodeTag(tree.nodeData(node).node) == .@"try");
}

fn nestedTry(s: *Sema, inst: Inst.Index, depth: u32) !Local {
    const node = s.file.program.data(inst).pl_node.src_node.toAbsolute(s.baseline);
    const result = s.body_result orelse return error.UnsupportedExpression;
    if (try s.lowerTry(node, inst, result, .{ .nested = depth + 1 })) unreachable;
    return s.locals.get(inst.toRef()).?;
}

// A null result denotes an isolated comptime block: report the failing
// instruction instead of propagating its status out of the surrounding fn.
// True means a known failure closed this path; no payload exists there.
fn lowerTry(s: *Sema, node: Ast.Node.Index, inst: Inst.Index, result: ?Program.Result, use: union(enum) { statement, payload, discard, nested: u32 }) !bool {
    const p = &s.file.program;
    const inside = p.tree.nodeTag(node) == .@"comptime";
    var defers: []const Inst.Index = &.{};
    const call: Emitted = if (result == null)
        try s.emitCall(try comptime_call.tryCall(p.tree, p.zir, node, inst), 0)
    else if (inside or p.tree.nodeTag(p.tree.nodeData(node).node) == .@"comptime") blk: {
        const decoded = try comptime_call.decode(p.tree, p.zir, node, inst);
        defers = decoded.defers;
        const value = try s.evaluate(s.caller, decoded.call, node);
        if (value.result != .word) return error.TypeMismatch;
        const ty = value.result.word;
        break :blk .{ .ty = ty, .value = try s.add(.{ .width = ty.storage(), .kind = .{ .constant = value.bits } }) };
    } else blk: {
        const decoded = try error_flow.tryCall(p.tree, p.zir, node, inst);
        defers = decoded.defers;
        const returned = try s.callResult(decoded.call, if (use == .nested) use.nested else 0, .{ .names = s.error_names, .dest = result.?.errors() });
        if (returned != .emitted) return error.TypeMismatch;
        break :blk returned.emitted;
    };
    if (defers.len != s.deferred.items.len) return error.UnsupportedBody;
    switch (use) {
        .statement => if (call.ty != .error_void) return error.TypeMismatch,
        .payload, .nested => if (!call.ty.hasErrorPayload()) return error.TypeMismatch,
        .discard => if (!call.ty.fallible()) return error.TypeMismatch,
    }
    const raw = try s.errorStatus(call);
    const zero = try s.coerce(.{ .literal = 0 }, byte);
    var edge = try s.compare(.neq, raw, zero, byte);
    // Keep a typed success path for the enclosing expression even when an inline call always fails.
    if (use == .nested and edge == .known and edge.known) edge = try s.runtimeCompare(.neq, raw, zero, byte);
    if (edge == .runtime or edge.known) {
        if (inside and s.evaluation.depth == 0) {
            s.report(s.file, p.tree.nodeToSpan(node), .comptime_error);
            return error.ComptimeError;
        }
        const status = if (s.error_names != null) raw else try s.translateErrors(call.ty, raw, .byte, .{ .dest = if (result) |r| r.errors() else null });
        if (result) |r| {
            if (!r.fallible()) return error.TypeMismatch;
            try s.checkPropagation(r, call, node);
            try s.endExit(try s.coerce(Operand.typed(byte, status), r.storage().integer()), defers);
        } else {
            const site = @as(i128, @backingInt(inst.toRef())) << 8;
            const failure = try s.binary(.bit_or, usize_type, .{ .literal = site }, Operand.typed(byte, status));
            try s.endReturn(failure.value.ref);
        }
        if (edge == .known) return true;
        try s.afterGuard(edge.runtime);
    }
    if (use == .payload or use == .nested) try s.bindPayload(inst.toRef(), call);
    return false;
}

fn errorStatus(s: *Sema, call: Emitted) !ir.Ref {
    if (call.ty.storage() == .byte) return call.value;
    return s.intCast(Operand.typed(ir.Width.qword.integer(), call.value), byte, false);
}

fn bindPayload(s: *Sema, ref: Inst.Ref, call: Emitted) !void {
    if (call.ty == .error_void) return s.bindConst(ref, .void_value);
    if (call.ty == .error_tagged) {
        const ty = call.ty.error_tagged.payload;
        return s.bindConst(ref, .{ .tagged_field = .{ .ptr = call.result_ptr.?, .ty = ty, .borrows_local = ty.has_slice and call.borrows_local } });
    }
    if (call.ty == .error_record) return s.bindConst(ref, .{ .record = call.recordValue() });
    if (call.ty == .error_single) return s.bindConst(ref, try s.singleResult(ref, call));
    if (call.ty == .error_slice) return s.bindConst(ref, try s.sliceResult(ref, call));
    if (call.ty == .error_wide) return s.bindConst(ref, try s.loadWide(call.result_ptr.?, call.ty.error_wide.payload));
    const ty = call.ty.error_scalar.payload;
    const value: Local = if (call.result_ptr) |ptr|
        try s.loadScalar(ptr, ty)
    else
        .typed(ty, try s.unpackPayload(call.value, ty.storage()));
    try s.locals.put(s.arena, ref, value);
}

// A catch can invert the branch. Only the success arm may read caller storage.
const ValueBranch = struct {
    edge: Edge,
    payload: ?struct { ref: Inst.Ref, call: Emitted } = null,

    fn bindSuccess(split: ValueBranch, s: *Sema) !void {
        if (split.edge == .known and !split.edge.known) return;
        if (split.payload) |payload| try s.bindPayload(payload.ref, payload.call);
    }
};

fn isCapture(tree: Ast, node: Ast.Node.Index) bool {
    return tree.nodeTag(node) == .@"catch" and tree.tokenTag(tree.nodeMainToken(node) + 1) == .pipe;
}

fn callWithErrorNames(s: *Sema, i: Inst.Index, depth: u32) !struct { Emitted, *ErrorNames } {
    if (!error_flow.isCall(s.file.program.tag(i))) return error.UnsupportedBody;
    const codes = try s.arena.create(ErrorNames);
    codes.* = .empty;
    const returned = try s.callResult(i, depth + 1, .{ .names = codes });
    if (returned != .emitted or !returned.emitted.ty.fallible()) return error.TypeMismatch;
    return .{ returned.emitted, codes };
}

fn yieldsValue(p: *const Program, arm: switch_cases.Arm) bool {
    return p.tag(arm.body[arm.body.len - 1]) == .@"break";
}

fn catchDefault(s: *Sema, key: Typed, cases: []const switch_cases.Case) !ir.Ref {
    var live: std.ArrayList(switch_cases.Range) = .empty;
    for (cases) |case| try live.appendSlice(s.arena, case.ranges);
    const split = try s.switchBranch(key, live.items);
    s.invertBranch(split);
    return split;
}

fn catchBinding(s: *Sema, block: Inst.Index, call: *const Emitted, status: ir.Ref, cases: switch_cases.Switch, result: Program.Result, handler: Ast.Node.Index, depth: u32) !bool {
    const p = &s.file.program;
    const success = p.zir.getSwitchBlock(block).non_err_case.?;
    const ref = block.toRef();
    const key: Operand = .typed(byte, status);
    const payload = try p.result(success.body);
    const context: ArmContext = .{ .capture = .{ .call = call, .block = ref, .success = payload } };

    // Status zero contributes the success payload as a peer, even when
    // every recovery is a literal. Only this arm can read result storage.
    const values = try s.arena.alloc(switch_cases.Case, cases.cases.len + 1);
    values[0] = .{ .ranges = &.{.{ .first = 0, .last = 0 }}, .arm = .init(success.body, payload, .@"else") };
    @memcpy(values[1..], cases.cases);
    var sw = cases;
    sw.cases = values;
    if (try s.selectedCase(key, sw)) |arm| {
        if (!yieldsValue(p, arm)) {
            try s.switchExit(block, arm, result, handler, depth, null);
            return true;
        }
        try s.bindConst(ref, try context.value(s, arm.result, depth + 1));
        return false;
    }

    // Lower exits as guards before joining the surviving values. An
    // exiting default takes the complement of the remaining labels.
    s.runtime_depth += 1;
    defer s.runtime_depth -= 1;
    var count: usize = 1;
    for (cases.cases) |case| {
        if (yieldsValue(p, case.arm)) {
            values[count] = case;
            count += 1;
        } else {
            const split = try s.switchBranch(key.value, case.ranges);
            try s.switchExit(block, case.arm, result, handler, depth, null);
            try s.afterGuard(split);
        }
    }
    if (!yieldsValue(p, sw.fallback)) {
        const split = try s.catchDefault(key.value, values[0..count]);
        try s.switchExit(block, sw.fallback, result, handler, depth, null);
        try s.afterGuard(split);
        count -= 1;
        sw.fallback = values[count].arm;
    }
    sw.cases = values[0..count];
    // Keep an inline return outside the value join. Evaluate its condition
    // only on the matching error, then leave the else operand in that prong.
    for (1..count + 1) |index| {
        const arm = if (index == count) &sw.fallback else &values[index].arm;
        const i = arm.result.toIndex() orelse continue;
        if (p.tag(i) != .block) continue;
        const stmt = p.tree.fullIf(p.data(i).pl_node.src_node.toAbsolute(s.baseline)) orelse continue;
        if (p.tree.nodeTag(stmt.ast.then_expr) != .@"return") continue;
        const cond = try p.conditional(i);
        if (p.tag(cond.yes[cond.yes.len - 1]) != .ret_err_value) continue;
        const split = if (index == count) try s.catchDefault(key.value, sw.cases) else try s.switchBranch(key.value, values[index].ranges);
        const yes = try s.endArm(try s.conditionValue(i, cond.condition, depth + 1));
        try s.beginElse(split);
        const no = try s.endArm(try s.coerce(.{ .literal = 0 }, byte));
        const exit = try s.merge(split, yes, no, .byte);
        const edge = try s.compare(.neq, exit, try s.coerce(.{ .literal = 0 }, byte), byte);
        _ = try s.guardReturn(edge, cond.yes, result, true);
        arm.result = try p.result(cond.no);
    }
    try s.bindConst(ref, try s.switchArms(key, sw, depth, context));
    return false;
}

fn capturedCatch(s: *Sema, node: Ast.Node.Index, ref: Inst.Ref, result: Program.Result, depth: u32, use: enum { discard, statement, binding, returned, inplace }) !bool {
    const p = &s.file.program;
    const block = ref.toIndex() orelse return error.UnsupportedBody;
    if (p.tag(block) == .switch_block_err_union) {
        const sw = p.zir.getSwitchBlock(block);
        const success = sw.non_err_case.?;
        const lhs, const handler = p.tree.nodeData(node).node_and_node;
        if (sw.catch_or_if_src_node_offset.unwrap().?.toAbsolute(s.baseline) != node or
            !error_flow.callSyntax(p.tree, lhs) or success.operand_is_ref or success.capture != .by_val or
            try p.breakTarget(success.body[success.body.len - 1]) != block) return error.UnsupportedBody;
        var payload = try p.result(success.body);
        if (success.body.len == 2 and p.tag(success.body[0]) == .as_node and payload == success.body[0].toRef()) {
            const cast = p.zir.extraData(Inst.As, p.data(success.body[0]).pl_node.payload_index).data;
            // A binding keeps the cast in its success arm. The enclosing
            // arithmetic or return coerces its own successful payload.
            if (use == .inplace) {
                const dest = cast.dest_type.toIndex() orelse return error.UnsupportedBody;
                if (p.tag(dest) != .extended or p.data(dest).extended.opcode != .inplace_arith_result_ty) return error.UnsupportedBody;
            } else if (use != .binding) {
                if (use != .returned) return error.UnsupportedBody;
                if (cast.dest_type.toIndex()) |dest| if (p.tag(dest) != .ret_type) return error.UnsupportedBody;
            }
            payload = cast.operand;
        } else if (success.body.len != 1) return error.UnsupportedBody;
        if (payload != ref) return error.UnsupportedBody;
        const i = sw.main_operand.toIndex() orelse return error.UnsupportedBody;
        const call, const codes = try s.callWithErrorNames(i, depth);
        const status = try s.errorStatus(call);
        if ((call.ty == .error_void) != (use == .statement)) return error.TypeMismatch;
        const labels: SwitchLabels = .{ .sema = s, .owner = block, .ty = .{ .errors = codes } };
        const binding = use == .binding and call.ty == .error_scalar;
        if (use == .binding and !binding and success.body.len != 1) return error.UnsupportedBody;
        const cases = try labels.decode(depth, if (use == .returned or binding) .catch_return else .returns);
        if (cases.fallback.result == .void_value) return error.UnsupportedBody;
        var recovers = yieldsValue(p, cases.fallback);
        for (cases.cases) |case| {
            if (case.arm.result == .void_value) return error.UnsupportedBody;
            recovers = recovers or yieldsValue(p, case.arm);
        }
        if (binding and (recovers or success.body.len != 1)) return s.catchBinding(block, &call, status, cases, result, handler, depth);
        const edge = try s.compare(.neq, status, try s.coerce(.{ .literal = 0 }, byte), byte);
        if (edge == .runtime or edge.known) {
            try s.returnSwitch(block, .typed(byte, status), cases, result, handler, depth, null);
            if (edge == .known) return true;
            try s.afterGuard(edge.runtime);
        }
        if (use == .statement) return false;
        try s.bindPayload(ref, call);
        try s.borrowConst(ref);
        return false;
    }
    if (p.tag(block) != .block) return error.UnsupportedBody;
    const cond = try p.conditional(block);
    const unwrap = try error_flow.catchCall(p.tree, p.zir, s.baseline, cond.condition, cond.yes) orelse return error.UnsupportedBody;
    var body = cond.no;
    if (p.tag(body[0]) == .save_err_ret_index) body = body[1..];
    if (!unwrap.capture or body.len < 2 or p.tag(body[0]) != .err_union_code or p.data(body[0]).un_node.operand != unwrap.call.toRef()) return error.UnsupportedBody;
    const call, const codes = try s.callWithErrorNames(unwrap.call, depth);
    if (use == .statement and call.ty != .error_void) return error.TypeMismatch;
    const status = try s.errorStatus(call);
    const edge = try s.compare(.neq, status, try s.coerce(.{ .literal = 0 }, byte), byte);
    if (edge == .runtime or edge.known) {
        try s.locals.put(s.arena, body[0].toRef(), .{ .captured_error = .{ .names = codes, .ref = status } });
        if (try s.catchArm(block, edge, body[1..], result, depth, use == .statement or use == .discard)) return true;
    }
    if (use == .returned) {
        try s.bindPayload(unwrap.payload, call);
        try s.returnArm(cond.yes, result, p.tree.nodeData(node).node_and_node[0], depth + 1);
        return true;
    }
    if (use == .binding) {
        if (call.ty == .error_void) return error.TypeMismatch;
        try s.bindPayload(unwrap.payload, call);
        try s.bindConst(ref, try s.infer(try p.result(cond.yes), depth + 1, null));
    }
    return false;
}

const fallbackTag = iteration.fallbackTag;

pub fn returnGuard(s: *const Sema, ref: Inst.Ref) ?Inst.Index {
    const p = &s.file.program;
    const block = ref.toIndex() orelse return null;
    if (p.tag(block) != .block or s.locals.contains(ref)) return null;
    const node = p.data(block).pl_node.src_node.toAbsolute(s.baseline);
    return if (fallbackTag(p.tree, node) == .@"return") block else null;
}

// Only the payload reaches the binding or cast. The fallback returns the
// function's result with its own cleanup list, independent of the outer exit.
fn guardPayload(s: *Sema, block: Inst.Index, result: Program.Result, depth: u32) !bool {
    const p = &s.file.program;
    const cond = try p.conditional(block);
    const split = try s.valueBranch(block, cond.condition, cond.yes, depth);
    if (try s.guardReturn(split.edge, cond.no, result, false)) return true;
    try split.bindSuccess(s);
    var payload = try p.result(cond.yes);
    // The enclosing call checks the parameter coercion after the guard.
    if (payload.toIndex()) |i| if (p.tag(i) == .as_node) {
        const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
        if (cast.dest_type.toIndex()) |dest| if (error_flow.isCall(p.tag(dest))) {
            payload = cast.operand;
        };
    };
    try s.bindConst(block.toRef(), try s.infer(payload, depth + 1, null));
    return false;
}

fn guardReturn(s: *Sema, edge: Edge, failure: []const Inst.Index, result: Program.Result, on_true: bool) !bool {
    if (edge == .runtime or edge.known == on_true) {
        if (edge == .runtime and !on_true) s.invertBranch(edge.runtime);
        const location = s.location;
        const outer = s.exit_defers;
        const errors = s.error_defers;
        defer {
            s.location = location;
            s.exit_defers = outer;
            s.error_defers = errors;
        }
        s.exit_defers = cleanups.firstRun(s.file.program.zir, failure);
        s.error_defers = null;
        try s.lowerReturn(failure[failure.len - 1], result);
        if (edge == .known) return true;
        try s.afterGuard(edge.runtime);
    }
    return false;
}

fn valueBranch(s: *Sema, block: Inst.Index, condition: Inst.Ref, yes: []const Inst.Index, depth: u32) !ValueBranch {
    const p = &s.file.program;
    const unwrap = try error_flow.catchCall(p.tree, p.zir, s.baseline, condition, yes) orelse return .{ .edge = try s.conditionBranch(block, condition, depth) };
    if (unwrap.capture) return error.UnsupportedExpression;
    // A folded function has no runtime frame to execute the call or test
    // its status. Interpret it before selecting the catch arm.
    const call: Emitted = if (s.folded_return != null) blk: {
        const value = try s.evaluate(s.caller, unwrap.call, p.data(block).pl_node.src_node.toAbsolute(s.baseline));
        if (value.result != .word or value.result.word != .error_scalar) return error.TypeMismatch;
        if (unwrap.traps and @as(u8, @truncate(value.bits)) != 0) return error.ReachedUnreachable;
        const ty = value.result.word;
        break :blk .{ .ty = ty, .value = try s.add(.{ .width = ty.storage(), .kind = .{ .constant = value.bits } }) };
    } else try s.emitCall(unwrap.call, depth + 1);
    if (!call.ty.hasErrorPayload()) return error.TypeMismatch;
    const edge: Edge = if (unwrap.traps) blk: {
        try s.trapOnError(call);
        break :blk .{ .known = true };
    } else try s.compare(.eq, try s.errorStatus(call), try s.coerce(.{ .literal = 0 }, byte), byte);
    return .{ .edge = edge, .payload = .{ .ref = unwrap.payload, .call = call } };
}

fn catchArm(s: *Sema, block: Inst.Index, failed: Edge, body: []const Inst.Index, result: Program.Result, depth: u32, can_resume: bool) !bool {
    const p = &s.file.program;
    const node = p.data(block).pl_node.src_node.toAbsolute(s.baseline);
    const handler = p.tree.nodeData(node).node_and_node[1];
    s.runtime_depth += @intFromBool(failed == .runtime);
    defer s.runtime_depth -= @intFromBool(failed == .runtime);
    if (can_resume) return switch (failed) {
        .known => s.selectedStatements(block, handler, body, result, depth),
        .runtime => |split| s.guardedStatements(block, split, handler, body, result, depth),
    };
    if (try s.statementArm(block, handler, body, result, depth, null) != null) return error.UnsupportedBody;
    if (failed == .known) return true;
    try s.afterGuard(failed.runtime);
    return false;
}

fn catchStatement(s: *Sema, block: Inst.Index, result: ?Program.Result, depth: u32, use: enum { statement, discard }) !bool {
    const p = &s.file.program;
    const cond = try p.conditional(block);
    const unwrap = try error_flow.catchCall(p.tree, p.zir, s.baseline, cond.condition, cond.yes) orelse return error.UnsupportedBody;
    if (!unwrap.traps and (unwrap.capture or result == null)) return error.UnsupportedBody;
    const call = try s.emitCall(unwrap.call, depth + 1);
    if (!call.ty.fallible() or (use == .statement and call.ty != .error_void)) return error.TypeMismatch;
    if (unwrap.traps) {
        try s.trapOnError(call);
        return false;
    }
    const failed = try s.compare(.neq, try s.errorStatus(call), try s.coerce(.{ .literal = 0 }, byte), byte);
    if (s.returnGuard(block.toRef()) != null) return s.guardReturn(failed, cond.no, result.?, true);
    if (failed == .known and !failed.known) return false;
    return s.catchArm(block, failed, cond.no, result.?, depth, true);
}

fn trapOnError(s: *Sema, call: Emitted) !void {
    const status = try s.errorStatus(call);
    const zero = try s.coerce(.{ .literal = 0 }, byte);
    var failed = try s.compare(.neq, status, zero, byte);
    if (failed == .known) {
        if (!failed.known) return;
        // Even an always-failing inline call needs a typed continuation.
        failed = try s.runtimeCompare(.neq, status, zero, byte);
    }
    try s.endTrap();
    try s.beginElse(failed.runtime);
}

fn packPayload(s: *Sema, value: ir.Ref) !ir.Ref {
    const bits = try s.coerce(Operand.typed(s.values.items[value].width.integer(), value), ir.Width.qword.integer());
    return s.payloadShift(.left, bits);
}

fn unpackPayload(s: *Sema, value: ir.Ref, width: ir.Width) !ir.Ref {
    const bits = try s.payloadShift(.right, value);
    return s.intCast(Operand.typed(ir.Width.qword.integer(), bits), width.integer(), false);
}

fn payloadShift(s: *Sema, op: ir.Shift, value: ir.Ref) !ir.Ref {
    const kind = s.values.items[value].kind;
    if (kind == .constant) {
        const bits = if (op == .left) kind.constant << 8 else kind.constant >> 8;
        return s.add(.{ .width = .qword, .kind = .{ .constant = bits } });
    }
    const count = try s.coerce(.{ .literal = 8 }, byte);
    return s.add(.{ .width = .qword, .kind = .{ .shift = .{ .op = op, .operand = value, .count = count } } });
}

fn lowerIf(s: *Sema, inst: Inst.Index, cond: Program.IfStatement, result: Program.Result) !bool {
    const p = &s.file.program;
    // The last action alone loses the cleanup list on a guarded loop exit.
    if (s.deferred.items.len != 0) {
        const guard = p.data(inst).un_node;
        return s.statementIf(guard.operand.toIndex().?, guard.src_node.toAbsolute(s.baseline), result, 0);
    }
    const last = cond.action;
    const edge = try s.conditionBranch(inst, cond.condition, 0);
    if (edge == .runtime and s.folded_return != null) return error.RuntimeArgument;
    if (edge == .known and !edge.known) return false;
    if (p.tag(last) == .store_node) {
        try s.assign(p.storeOperands(last), if (edge == .runtime) .{ .split = edge.runtime } else null);
        return false;
    }
    const pending = s.early_returns.items.len;
    if (p.tag(last) == .@"unreachable") {
        try s.endTrap();
    } else {
        try s.lowerReturn(last, result);
    }
    if (edge == .known) return true;
    try s.joinReturns(pending);
    try s.afterGuard(edge.runtime);
    return false;
}

// An inline guard's return skips the remaining statements, not the caller.
// Close these diamonds inside out once the fallthrough value is known.
fn afterGuard(s: *Sema, split: ir.Ref) !void {
    if (s.inline_result) |value| {
        try s.early_returns.append(s.arena, .{ .split = split, .yes = try s.endArm(value) });
        s.inline_result = null;
    }
    try s.beginElse(split);
}

// A return inside a taken arm must join that arm's fallthrough before
// the enclosing split can start its false edge.
fn joinReturns(s: *Sema, pending: usize) !void {
    while (s.early_returns.items.len > pending) {
        const arm = s.early_returns.pop().?;
        const result = s.inline_result orelse return error.UnsupportedBody;
        s.inline_result = try s.merge(arm.split, arm.yes, try s.endArm(result), s.values.items[result].width);
    }
}

// A discarded prototype needs no ABI or storage, but each parameter and
// the return expression must still resolve to a type.
fn checkPrototype(s: *Sema, ref: Inst.Ref) !void {
    const p = &s.file.program;
    const block = ref.toIndex() orelse return error.UnsupportedBody;
    if (p.tag(block) != .block_inline) return error.UnsupportedBody;
    const node = p.data(block).pl_node.src_node.toAbsolute(s.baseline);
    var buf: [1]Ast.Node.Index = undefined;
    const proto = p.tree.fullFnProto(&buf, node) orelse return error.UnsupportedBody;
    const func = (try p.result(p.blockBody(block))).toIndex() orelse return error.UnsupportedSignature;
    if (p.tag(func) != .func) return error.UnsupportedSignature;
    const info = p.zir.getFnInfo(func);
    var it = proto.iterate(&p.tree);
    for (info.param_body[0..info.total_params_len]) |param| {
        if (p.tag(param) != .param) return error.UnsupportedSignature;
        const ty = p.zir.extraData(Inst.Param, p.data(param).pl_tok.payload_index);
        try s.checkType(try p.result(p.zir.bodySlice(ty.end, ty.data.type.body_len)), it.next().?.type_expr.?);
    }
    try s.checkType(info.ret_ty_ref, proto.ast.return_type.unwrap().?);
}

fn checkType(s: *Sema, ref: Inst.Ref, node: Ast.Node.Index) !void {
    const p = &s.file.program;
    if (ref == .void_type or ref == .u0_type or p.countType(ref) != null) return;
    const message = switch (try s.infer(ref, 0, null)) {
        .type_value, .enum_type => return,
        .boolean => "expected type 'type', found 'bool'",
        .integer => |n| if (n == .literal) "expected type 'type', found 'comptime_int'" else "expected type 'type', found integer",
        else => "expected type 'type'",
    };
    s.report(s.file, p.tree.nodeToSpan(node), .{ .lowering = message });
    return error.TypeMismatch;
}

fn checkCounter(s: *Sema, counter: Inst.Bin) !void {
    if (!iteration.isCounter(s.file.program.zir, counter)) return error.UnsupportedBody;
}

const LoopValue = struct {
    depth: u32,
    arg_type: ?Program.Scalar,
    outer: ?Inst.Index = null,
    ty: ?Program.Scalar = null,
    ref: ir.Ref = undefined,
    literals: std.ArrayList(struct { ref: ir.Ref, n: Literal }) = .empty,

    fn arm(v: *LoopValue, s: *Sema, operand: Inst.Ref) !ir.Ref {
        const local = try s.infer(s.armOperand(operand), v.depth + 1, v.arg_type);
        // A later break or the else arm can supply a literal's type.
        if (local == .integer and local.integer == .literal) {
            const ref = try s.add(undefined);
            try v.literals.append(s.arena, .{ .ref = ref, .n = local.integer.literal });
            return ref;
        }
        const ty, const ref = try local.scalarArgument();
        if (v.ty) |prior| {
            if (!std.meta.eql(prior, ty)) return error.TypeMismatch;
        } else v.ty = ty;
        return ref;
    }

    fn finish(v: *LoopValue, s: *Sema, seed: ir.Ref, active: ir.Ref, fallback: ?Inst.Ref) !void {
        const param = v.ref;
        if (fallback) |operand| {
            const zero = try s.coerce(.{ .literal = 0 }, byte);
            const split = (try s.compare(.neq, active, zero, byte)).runtime;
            if (operand == .unreachable_value) {
                try s.endTrap();
                try s.beginElse(split);
            } else {
                const yes = try s.endArm(try v.arm(s, operand));
                try s.beginElse(split);
                const no = try s.endArm(param);
                const ty = v.ty orelse return error.UnsupportedExpression;
                v.ref = try s.merge(split, yes, no, ty.storage());
            }
        }
        const ty = v.ty orelse return error.UnsupportedExpression;
        for (v.literals.items) |literal| {
            if (ty != .integer) return error.TypeMismatch;
            s.values.items[literal.ref] = try s.constant(literal.n, ty.integer);
        }
        s.values.items[seed].width = ty.storage();
        s.values.items[param].width = ty.storage();
    }
};

fn loopValue(s: *Sema, block: Inst.Index, depth: u32, arg_type: ?Program.Scalar) !Local {
    const node = s.file.program.data(block).pl_node.src_node.toAbsolute(s.baseline);
    var value: LoopValue = .{ .depth = depth, .arg_type = arg_type };
    if (try s.lowerLoop(node, block, s.body_result orelse .plain_void, &value)) return error.UnsupportedExpression;
    return Local.typed(value.ty.?, value.ref);
}

fn loopInput(s: *Sema, ref: Inst.Ref) !Local {
    const i = ref.toIndex() orelse return error.UnsupportedExpression;
    if (s.file.program.tag(i) == .field_ptr_load) return s.infer(ref, 0, null);
    return try s.localAt(ref, 0) orelse error.UnsupportedExpression;
}

// A break or expanded return skips the poll. Join the entire optional with
// null so every word used by the payload dominates the body.
fn guardedOptional(s: *Sema, split: ir.Ref, source: Inst.Ref) !Edge {
    var value = try s.infer(source, 1, null);
    const first = switch (value) {
        .optional => &value.optional.ref,
        .optional_slice => &value.optional_slice.ptr,
        .optional_many => &value.optional_many.ptr,
        .optional_single => &value.optional_single.ptr,
        .optional_record => &value.optional_record.ptr,
        .optional_string => &value.optional_string,
        else => return error.TypeMismatch,
    };
    const second: ?*ir.Ref = switch (value) {
        .optional => if (value.optional.status) |*status| status else null,
        .optional_slice => &value.optional_slice.len,
        .optional_single => if (value.optional_single.present) |*tag| tag else null,
        else => null,
    };
    const yes = try s.endArm(first.*);
    try s.beginElse(split);
    const scalar = value == .optional;
    const absent = try s.coerce(.{ .literal = @intFromBool(scalar and second == null) }, usize_type);
    if (second) |extra| {
        const other = if (scalar) try s.coerce(.{ .literal = 1 }, byte) else absent;
        const no = try s.endArm(absent);
        const joined = try s.mergePair(split, yes, no, .{ first.*, extra.* }, .{ absent, other });
        first.* = joined[0];
        extra.* = joined[1];
    } else first.* = try s.merge(split, yes, try s.endArm(absent), .qword);
    // Cache fresh polls for the projection, but don't replace an existing
    // parameter or constant with the synthetic null after a break.
    if (!s.locals.contains(source)) try s.locals.put(s.arena, source, value);
    return s.optionalCompare(.neq, value);
}

fn pollErrorUnion(s: *Sema, poll: iteration.ErrorLoop, active: ?ir.Ref) !Edge {
    const zero = try s.coerce(.{ .literal = 0 }, byte);
    const guard = if (active) |flag| (try s.runtimeCompare(.neq, flag, zero, byte)).runtime else null;
    var call, const codes = try s.callWithErrorNames(poll.call, 0);
    if (!call.ty.hasErrorPayload()) return error.TypeMismatch;
    if (guard) |split| {
        // A break skips the call. Join with a failing status and an unused
        // pointer so neither the payload nor the handler runs on that path.
        const yes = try s.endArm(call.value);
        try s.beginElse(split);
        const width = call.ty.storage();
        const skipped = try s.coerce(.{ .literal = 1 }, width.integer());
        if (call.result_ptr) |ptr| {
            const empty = try s.coerce(.{ .literal = 0 }, usize_type);
            const pair = try s.mergePair(split, yes, try s.endArm(skipped), .{ call.value, ptr }, .{ skipped, empty });
            call.value = pair[0];
            call.result_ptr = pair[1];
        } else call.value = try s.merge(split, yes, try s.endArm(skipped), width);
    }
    const status = try s.errorStatus(call);
    try s.locals.put(s.arena, poll.code, .{ .captured_error = .{ .names = codes, .ref = status } });
    const edge = try s.runtimeCompare(.eq, status, zero, byte);
    try s.bindPayload(poll.payload, call);
    return edge;
}

const ForInput = struct {
    capture: Inst.Ref,
    borrow: Inst.Ref = .none,
    len: ?ir.Ref = null,
    value: union(enum) {
        counter: ?ir.Ref,
        sequence: Sequence,
        many: Many,
        strings: struct { ptr: ir.Ref, nullable: bool },
        bytes: []const u8,
        tuple: []const Local,
        array: struct { lane: Int, values: []?Literal },
    },
};

const ForInputs = struct {
    items: []ForInput = &.{},
    snapshot: Inst.Ref = .none,
    unroll: bool = false,

    // Evaluate every input once, in source order, before for_len performs
    // even the first subtraction. Later inputs can write earlier storage.
    fn prepare(f: *ForInputs, s: *Sema, inputs: []const iteration.Input) !ir.Ref {
        const p = &s.file.program;
        f.items = try s.arena.alloc(ForInput, inputs.len);
        // Bare indices have no input expression. In the common (array,
        // 0..) case LoopWrites can still elide the copy for a read-only body.
        const defer_copy = !f.unroll and for (inputs[1..]) |other| {
            if (other.source != .range or other.source.range.start != .none) break false;
        } else true;
        for (inputs, f.items) |input, *item| {
            item.* = .{ .capture = input.capture, .value = undefined };
            const elem = switch (input.source) {
                .range => |r| {
                    item.value = .{ .counter = null };
                    if (r.start != .none) {
                        const start = try s.scalarValue(.{ .integer = usize_type }, r.start, 0);
                        if (s.knownInt(.typed(usize_type, start)) != 0) item.value.counter = start;
                    }
                    if (r.end != .none) item.len = try s.scalarValue(.{ .integer = usize_type }, r.end, 0);
                    continue;
                },
                .element => |e| e,
            };
            const base = s.recordSource(elem.iterable);
            const iterable = if (f.unroll) try s.infer(elem.iterable, 0, null) else try s.loopInput(base);
            if (elem.by_ref) item.borrow = elem.iterable;
            switch (iterable) {
                .sequence => |seq| {
                    if (elem.by_ref and seq.array and !isAddress(p, elem.iterable.toIndex().?)) return error.TypeMismatch;
                    item.len = seq.len;
                    item.value = .{ .sequence = seq };
                    if (f.unroll and !elem.by_ref and item.capture != .none and seq.elem.same(.{ .scalar = .{ .integer = byte } })) {
                        if (s.knownBytes(seq)) |bytes| {
                            item.value = .{ .bytes = bytes };
                            continue;
                        } else |err| switch (err) {
                            error.RuntimeArgument, error.TypeMismatch => {},
                            else => return err,
                        }
                    }
                    if (base != elem.iterable and seq.array and seq.writer != .none and item.capture != .none) {
                        if (defer_copy) f.snapshot = seq.writer else item.value.sequence = (try s.arrayCopy(seq)).sequence;
                    }
                },
                .slice_ptr => |ptr| {
                    if (ptr.is_c or ptr.elem != .scalar) return error.UnsupportedExpression;
                    item.value = .{ .many = ptr };
                },
                .process => |table| {
                    if (elem.by_ref) return error.UnsupportedExpression;
                    const nullable = switch (table.field) {
                        .vector => false,
                        .slice => true,
                        else => return error.UnsupportedExpression,
                    };
                    item.len = table.len;
                    item.value = .{ .strings = .{ .ptr = table.ptr, .nullable = nullable } };
                },
                .tuple => |tuple| {
                    if (!f.unroll or elem.by_ref) return error.UnsupportedBody;
                    item.len = try s.coerce(.{ .literal = tuple.len }, usize_type);
                    item.value = .{ .tuple = tuple };
                },
                .comptime_array => |a| {
                    if (!elem.by_ref or base != elem.iterable) return error.UnsupportedBody;
                    f.unroll = true;
                    item.len = try s.coerce(.{ .literal = a.values.len }, usize_type);
                    item.value = .{ .array = .{ .lane = a.lane, .values = a.values } };
                },
                else => return error.UnsupportedExpression,
            }
        }
        return f.checkLengths(s);
    }

    // Prefer a constant bound, including zero. A dynamic first input
    // must not hide conflicting constants or force an empty body live.
    fn checkLengths(f: ForInputs, s: *Sema) !ir.Ref {
        var limit: ?ir.Ref = null;
        for (f.items) |*item| {
            const end = item.len orelse continue;
            if (item.value == .counter) if (item.value.counter) |start| {
                item.len = (try s.binaryRefs(.sub, usize_type, end, start, null, null)).value.ref;
            };
            if (limit == null or s.values.items[item.len.?].kind == .constant) limit = item.len;
        }
        const count = limit orelse return error.UnsupportedBody;
        for (f.items) |*item| {
            if (item.value == .many) {
                item.len = count;
                continue;
            }
            const len = item.len orelse continue;
            if (len != count) switch (try s.compare(.neq, len, count, usize_type)) {
                .known => |mismatch| if (mismatch) return error.UnsupportedBody,
                .runtime => |split| {
                    try s.endTrap();
                    try s.beginElse(split);
                },
            };
        }
        return count;
    }

    fn bind(f: ForInputs, s: *Sema, position: Operand) !void {
        for (f.items) |item| {
            if (item.capture == .none) continue;
            const local: Local = switch (item.value) {
                .counter => |start| blk: {
                    // Check an open counter only on trips actually reached.
                    var value = position;
                    if (start) |base| {
                        const first: Operand = .typed(usize_type, base);
                        const known = s.knownInt(first);
                        value = if (position == .literal and known != null)
                            .{ .literal = known.? + position.literal }
                        else
                            try s.binary(.add, usize_type, first, position);
                    }
                    break :blk .{ .integer = .typed(usize_type, try s.coerce(value, usize_type)) };
                },
                .sequence, .many => blk: {
                    const index = try s.coerce(position, usize_type);
                    const seq = if (item.value == .sequence) item.value.sequence else view: {
                        // A cast's storage extent only guards reached accesses.
                        // It is not a for length: an earlier break may skip it.
                        const ptr = item.value.many;
                        if (ptr.extent) |extent| try s.checkBound(index, .lt, extent);
                        break :view ptr.view(item.borrow, item.len.?);
                    };
                    if (item.borrow != .none) break :blk .{ .pointer = try s.integerElement(seq, item.borrow, index, .borrow) };
                    break :blk try s.elementValue(seq, index, item.capture);
                },
                .strings => |table| try s.stringAt(table.ptr, try s.coerce(position, usize_type), table.nullable),
                .bytes => |bytes| .{ .integer = .typed(byte, try s.coerce(.{ .literal = bytes[@intCast(position.literal)] }, byte)) },
                .tuple => |tuple| tuple[@intCast(position.literal)],
                .array => |a| .{ .comptime_element = .{ .lane = a.lane, .value = &a.values[@intCast(position.literal)] } },
            };
            try s.bindConst(item.capture, local);
        }
    }
};

fn lowerLoop(s: *Sema, stmt: Ast.Node.Index, block: Inst.Index, result: Program.Result, candidate: ?*LoopValue) anyerror!bool {
    const p = &s.file.program;
    const outer_block = if (candidate) |v| v.outer else null;
    var value = if (outer_block == null) candidate else null;
    var buf: [2]Ast.Node.Index = undefined;
    const syntax = p.tree.fullFor(stmt);
    const inputs: []iteration.Input = if (syntax) |loop| try s.arena.alloc(iteration.Input, loop.ast.inputs.len) else &.{};
    const each = if (syntax) |loop| try iteration.decode(p.tree, p.zir, loop, s.baseline, block, &buf, inputs) else null;
    var captures: ForInputs = .{ .unroll = p.tag(block) == .block_inline };
    var limit: ?ir.Ref = null;
    var index: ir.Ref = undefined;
    var updates = if (each) |e| LoopWrites.forUpdates(block, e) else try p.loopUpdates(block, stmt, s.baseline, value != null);
    var carried: [ir.max_loop_values]*ir.Ref = undefined;
    var len: u8 = 0;
    var ends_return = false;
    const transfer = updates.outer_target;
    if (transfer) |target| {
        const parent = s.loop_continue orelse return error.UnsupportedBody;
        if (s.folded_return != null or (target != parent.target and target != parent.exit)) return error.UnsupportedBody;
    }
    if (value != null and updates.fallback != null) updates.exhaustion = &.{};
    const handler = if (updates.exhaustion.len == 0) null else if (syntax) |loop|
        loop.ast.else_expr.unwrap()
    else
        p.tree.fullWhile(stmt).?.ast.else_expr.unwrap();
    if (handler) |node| {
        if (s.folded_return != null or outer_block != null) return error.UnsupportedBody;
        if (value != null and (s.body_result == null or p.tree.nodeTag(ungroup(p.tree, node)) != .@"return")) return error.UnsupportedExpression;
    }
    var flow: iteration.Flow = .{
        .kind = if (transfer != null) .transfer else if (each != null) .counter else .poll,
        .form = if (value != null)
            (if (handler != null or updates.fallback == .unreachable_value) .terminating else .value)
        else if (handler != null) .statements else .plain,
    };
    if (each) |e| {
        if (value != null and handler == null and e.fallback == null) return error.UnsupportedExpression;
        if (value == null and e.ends_break and p.data(e.body[e.body.len - 1]).@"break".operand != .void_value) return error.UnsupportedBody;
        limit = try captures.prepare(s, inputs);
        if (captures.unroll) {
            if (value != null or e.exhaustion.len != 0) return error.UnsupportedBody;
            const count = s.knownInt(.typed(usize_type, limit.?)) orelse return error.UnsupportedCondition;
            if (count == 0) return false;
            try iteration.validateStatements(p.tree, p.zir, e.body, e.statements, .{ .inline_body = s.baseline });
            return s.unrollLoop(updates, result, e.statements, null, .{ .count = @intCast(count), .captures = captures });
        }
        if (s.knownInt(.typed(usize_type, limit.?)) == 0) switch (flow.exhaustion(false)) {
            .select => return s.selectedStatements(block, handler.?, updates.exhaustion, result, 0),
            .fallback => {
                const v = value.?;
                v.ref = try v.arm(s, e.fallback.?);
                if (v.ty == null) return error.UnsupportedExpression;
                return false;
            },
            .done => return false,
            .guard => {},
        };
        try iteration.validateStatements(p.tree, p.zir, e.body, e.statements, .{ .runtime_body = s.baseline });
        ends_return = e.statements.len != 0 and p.tree.nodeTag(ungroup(p.tree, e.statements[e.statements.len - 1])) == .@"return";
        index = try s.coerce(.{ .literal = 0 }, usize_type);
        carried[0] = &index;
        len = 1;
    } else if (p.tag(block) == .block_inline or s.folded_return != null) {
        const loop = p.tree.fullWhile(stmt).?.ast;
        const body = p.tree.blockStatements(&buf, loop.then_expr) orelse &.{loop.then_expr};
        const terminal = iteration.loopExit(p.tree, body) != null;
        return s.unrollLoop(updates, result, body[0 .. body.len - @intFromBool(terminal)], loop.cont_expr.unwrap(), null);
    }
    s.runtime_depth += 1;
    defer s.runtime_depth -= 1;
    const outer_loop = s.in_loop;
    s.in_loop = true;
    defer s.in_loop = outer_loop;
    const parts = updates.parts;
    const condition_ref = updates.condition_ref;
    const always = condition_ref == .bool_true;
    const writes = LoopWrites.analyze(.{
        .program = p,
        .baseline = s.baseline,
        .snapshot = captures.snapshot,
        .outer_block = outer_block,
    }, updates, s) catch |err| {
        if (err == error.TooManyLoopValues) s.reason = .{ .loop_limit = carried.len };
        return err;
    };
    // A by-value array load precedes every iteration, including writes
    // to elements whose payloads have not been captured yet.
    if (writes.copy_input) {
        const seq = &captures.items[0].value.sequence;
        seq.* = (try s.arrayCopy(seq.*)).sequence;
    }
    if (writes.outer_break) {
        // A plain break would need a distinct edge to the fallback.
        if (writes.local_break) return error.UnsupportedBody;
        value = candidate;
        flow.form = .value;
        updates.fallback = try p.result(p.blockBody(outer_block.?));
    }
    if (transfer != null and (writes.local_break or value != null)) return error.UnsupportedBody;
    const breaks = writes.local_break or writes.outer_break or transfer != null;
    // The last block must repeat to the header. Route a terminal return
    // through the same saved result as a return from an expanded call.
    const returns = ends_return or ((s.inline_depth != 0 or s.loop_return != null) and writes.has_return);
    const has_break = breaks or returns;
    // Reserve even nested declarations before taking pointers into the
    // variable table. Only definitions live on entry cross this header.
    const outer = s.variables.count();
    try s.variables.ensureUnusedCapacity(s.arena, writes.locals);
    defer s.variables.shrinkRetainingCapacity(outer);
    for (writes.scalars.slice()) |key| {
        if (len == carried.len) {
            s.reason = .{ .loop_limit = carried.len };
            return error.TooManyLoopValues;
        }
        carried[len] = &s.variables.getPtr(key).?.ref.?;
        len += 1;
    }
    var seed: ir.Ref = undefined;
    if (value) |v| {
        if (!breaks) return error.UnsupportedBody;
        if (len + 2 > carried.len) {
            s.reason = .{ .loop_limit = carried.len - 2 };
            return error.TooManyLoopValues;
        }
        // The payload is observable only after a break clears active.
        // Its width is known once all exit expressions have been lowered.
        seed = try s.coerce(.{ .literal = 0 }, byte);
        v.ref = seed;
        carried[len] = &v.ref;
        len += 1;
    }
    // An expanded call cannot return from the caller. Carry the saved
    // result and a separate flag (zero is a valid success) through break.
    const slot = len;
    var returned: ir.Ref = undefined;
    var saved_result: ir.Ref = undefined;
    if (returns) {
        if (len + 2 > carried.len) {
            s.reason = .{ .loop_limit = carried.len - 2 };
            return error.TooManyLoopValues;
        }
        returned = try s.coerce(.{ .literal = 0 }, byte);
        saved_result = try s.coerce(.{ .literal = 0 }, result.storage().integer());
        carried[len] = &returned;
        carried[len + 1] = &saved_result;
        len += 2;
    }
    // Route breaks through the same parallel copies as every other back
    // edge. A cleared flag skips the entire condition, including calls.
    // The flag also supplies the required header parameter for loops whose
    // only state lives in memory or in the functions they call.
    var active: ir.Ref = undefined;
    const needs_active = (breaks and flow.edge(.@"break").clearsActive()) or (returns and limit == null) or always or len == 0;
    if (needs_active) {
        if (len == carried.len) {
            s.reason = .{ .loop_limit = carried.len - 1 };
            return error.TooManyLoopValues;
        }
        active = try s.coerce(.{ .literal = 1 }, byte);
        carried[len] = &active;
        len += 1;
    }
    const header = std.math.cast(ir.Ref, s.blocks.items.len + 1) orelse return error.FunctionTooLarge;
    const outer_return = s.loop_return;
    const pending = s.early_returns.items.len;
    defer s.loop_return = outer_return;
    if (returns) s.loop_return = .{ .header = header, .carried = carried[0..len], .limit = limit, .slot = slot };
    const end = std.math.cast(ir.Ref, s.values.items.len) orelse return error.FunctionTooLarge;
    const initial = std.math.cast(ir.Ref, s.arguments.items.len) orelse return error.FunctionTooLarge;
    for (carried[0..len]) |current| {
        try s.arguments.append(s.arena, current.*);
        const width = s.values.items[current.*].width;
        current.* = try s.add(.{ .width = width, .kind = .{ .loop_param = undefined } });
    }
    try s.blocks.append(s.arena, .{ .line = s.debugLine(), .end = end, .exit = .{ .enter = .carry(header, initial, len) } });
    const edge = if (updates.poll) |poll| try s.pollErrorUnion(poll, if (has_break) active else null) else if (limit) |n| try s.compare(.lt, index, n, usize_type) else if (has_break or always) guard: {
        const zero = try s.coerce(.{ .literal = 0 }, byte);
        const live = try s.compare(.neq, active, zero, byte);
        if (always) break :guard live;
        if (condition_ref.toIndex()) |i| {
            if (p.tag(i) == .is_non_null) break :guard try s.guardedOptional(live.runtime, p.data(i).un_node.operand);
        }
        const yes = try s.endArm(try s.conditionValue(block, condition_ref, 0));
        try s.beginElse(live.runtime);
        const no = try s.endArm(zero);
        break :guard try s.compare(.neq, try s.merge(live.runtime, yes, no, .byte), zero, byte);
    } else try s.conditionBranch(block, condition_ref, 0);
    if (edge != .runtime) return error.UnsupportedCondition;
    if (each != null) try captures.bind(s, .typed(usize_type, index));
    const outer_snapshot = s.snapshot_loop;
    s.snapshot_loop = outer_snapshot or captures.snapshot != .none;
    defer s.snapshot_loop = outer_snapshot;
    const statements = if (each) |e| e.statements else stmts: {
        const expr = p.tree.fullWhile(stmt).?.ast.then_expr;
        break :stmts p.tree.blockStatements(&buf, expr) orelse &.{expr};
    };
    // A return leaves every scope. A back edge leaves only the current
    // iteration, after reading any break value and before running the step.
    const base = s.deferred.items.len;
    defer s.deferred.shrinkRetainingCapacity(base);
    var count: usize = 0;
    var cleanup: []const Inst.Index = &.{};
    var terminal: ?Inst.Index = null;
    var tail = flow.edge(if (updates.ends_break) .@"break" else .fallthrough);
    var components: aggregate.Stores = .empty;
    const enclosing = s.loop_continue;
    defer s.loop_continue = enclosing;
    s.loop_continue = .{
        .header = header,
        .base = base,
        .keys = writes.scalars.slice(),
        .carried = carried[0..len],
        .limit = limit,
        .step = parts[1],
        .target = updates.continue_block,
        .exit = if (writes.local_break and value == null) updates.block else null,
        .flow = flow,
    };
    var closed: ?ir.Ref = null;
    for (parts[0], 0..) |inst, pos| {
        while (count < statements.len and p.tree.nodeTag(statements[count]) == .@"defer") : (count += 1) {
            // An assignment immediately before return cannot change the
            // next iteration's inputs. Other exits need a visible effect.
            const registration = statements[count];
            if (!scopedAction(p.tree, registration)) {
                if (!ends_return or count + 2 != statements.len) return error.UnsupportedBody;
                if (!iteration.assignment(p.tree, p.tree.nodeData(registration).node)) return error.UnsupportedBody;
            }
            try s.deferred.append(s.arena, registration);
        }
        switch (p.tag(inst)) {
            .block => {
                const node = p.data(inst).pl_node.src_node.toAbsolute(s.baseline);
                if (!iteration.scopeStatement(p.tree, node, statements[count..])) continue;
                const scope_base = s.variables.count();
                defer s.variables.shrinkRetainingCapacity(scope_base);
                if (try s.selectedStatements(inst, node, p.blockBody(inst), result, 0)) return error.UnsupportedBody;
                count += 1;
            },
            .@"defer" => if (cleanup.len == 0) {
                cleanup = cleanups.firstRun(p.zir, parts[0][pos..]);
            },
            .memset, .memcpy, .memmove => {
                try s.lowerMemory(inst, statements[count]);
                count += 1;
            },
            .call, .field_call, .builtin_call => if (p.callStatement(inst)) {
                count += 1;
                const node = p.data(inst).pl_node.src_node.toAbsolute(s.baseline);
                s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(node))).?;
                if ((try s.emitCall(inst, 0)).ty != .plain_void) return error.TypeMismatch;
            },
            .dbg_var_val => {
                count += 1;
                const ref = p.data(inst).str_op.operand;
                const initializer = p.tree.simpleVarDecl(statements[count - 1]).ast.init_node.unwrap().?;
                if (isCapture(p.tree, initializer)) {
                    const block_ref = ref.toIndex() orelse return error.UnsupportedBody;
                    if (p.tag(block_ref) != .switch_block_err_union) return error.UnsupportedBody;
                    if (try s.capturedCatch(initializer, ref, result, 0, .binding)) return error.UnsupportedBody;
                } else if (s.returnGuard(ref)) |guard| {
                    if (try s.guardPayload(guard, result, 0)) return error.UnsupportedBody;
                } else try s.bindLocal(ref);
            },
            .ensure_result_non_error => {
                const rhs = discardRhs(p.tree, statements[count]) orelse return error.UnsupportedBody;
                count += 1;
                const ref = p.data(inst).un_node.operand;
                const operand = ref.toIndex() orelse return error.UnsupportedBody;
                s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(rhs))).?;
                if (isTry(p.tree, rhs)) {
                    if (try s.lowerTry(rhs, operand, result, .discard)) return error.UnsupportedBody;
                } else if (s.locals.contains(ref)) {
                    try s.bindDiscard(ref);
                } else if (error_flow.isCall(p.tag(operand))) {
                    try s.discardCall(operand);
                } else try s.checkPrototype(ref);
            },
            .store_to_inferred_ptr => {
                count += 1;
                const ref = parts[0][pos + 1].toRef();
                const variable = try s.inferVariable(ref, p.storeOperands(inst).rhs) orelse continue;
                if (p.addresses.contains(ref))
                    try s.borrowVariable(ref, variable)
                else
                    s.variables.putAssumeCapacityNoClobber(ref, variable);
            },
            .validate_ptr_struct_init, .validate_ptr_array_init => {
                if (count >= statements.len or p.tree.nodeTag(statements[count]) != .assign) return error.UnsupportedBody;
                try s.assignAggregate(inst, &components);
                count += 1;
            },
            .store_node => {
                if (try components.collect(s.arena, &p.zir, inst)) continue;
                const store = p.storeOperands(inst);
                const debug_binding = pos + 1 < parts[0].len and p.tag(parts[0][pos + 1]) == .dbg_var_ptr;
                // Validation paired the private index with the following for.
                // A user's comptime usize can have the same zero initializer.
                const node = ungroup(p.tree, statements[count]);
                if (p.tree.fullFor(node) != null) continue;
                const declaration = p.tree.nodeTag(node) == .simple_var_decl;
                if (declaration and !debug_binding and p.tree.fullFor(p.tree.simpleVarDecl(node).ast.init_node.unwrap().?) != null) continue;
                count += 1;
                if (declaration) {
                    const alloc = store.lhs.toIndex().?;
                    const target = p.data(alloc).un_node.operand;
                    const initial_value = if (store.rhs == .undef or p.tag(alloc) == .alloc_mut)
                        try s.typedAggregate(target, store.rhs, &components)
                    else
                        null;
                    if (initial_value) |aggregate_value| {
                        try s.bindMutableAggregate(store.lhs, aggregate_value);
                        continue;
                    }
                    if (debug_binding and p.tag(alloc) == .alloc_comptime_mut) {
                        if (p.addresses.contains(store.lhs)) return error.UnsupportedBody;
                        s.variables.putAssumeCapacityNoClobber(store.lhs, try s.inlineVariable(alloc, store.rhs));
                        continue;
                    }
                    const bound = if (p.tag(alloc) == .alloc_mut)
                        try s.bindTypedLocal(target, store) orelse continue
                    else
                        try s.boundType(target);
                    if (bound.wordPair() != null and p.tag(alloc) == .alloc_mut) {
                        try s.bindWide(store.lhs, try s.wideOperand(try s.infer(store.rhs, 0, null), bound.layout_int));
                        continue;
                    }
                    const ty = try s.variableType(bound);
                    if (ty.wideOptional()) {
                        try s.bindWideOptional(store.lhs, try s.wideOptionalValue(ty.optional, store.rhs, 0));
                        continue;
                    }
                    // An implicit comptime local can narrow a known index.
                    // The interpreter checks its actual value on every trip.
                    const seed_ref = if (!debug_binding and ty == .integer and store.rhs != .undef)
                        try s.intCast(try s.expression(store.rhs, 0, ty.integer), ty.integer, true)
                    else
                        try s.initialScalar(ty, store.rhs);
                    const variable: Variable = .{ .ty = ty, .ref = seed_ref };
                    if (seed_ref != null and p.addresses.contains(store.lhs)) try s.borrowVariable(store.lhs, variable) else s.variables.putAssumeCapacityNoClobber(store.lhs, variable);
                } else {
                    // A scalar local has no address evaluation to reorder
                    // across the call. Only its success edge reaches assign.
                    const tag = p.tree.nodeTag(node);
                    if ((tag == .assign_add or tag == .assign_sub) and s.variables.contains(store.lhs)) {
                        const rhs = p.tree.nodeData(node).node_and_node[1];
                        if (isCapture(p.tree, rhs)) {
                            const op = store.rhs.toIndex() orelse return error.UnsupportedBody;
                            if (p.tag(op) != .add and p.tag(op) != .sub) return error.UnsupportedBody;
                            const bin = p.zir.extraData(Inst.Bin, p.data(op).pl_node.payload_index).data;
                            const capture = bin.rhs.toIndex() orelse return error.UnsupportedBody;
                            if (p.tag(capture) != .switch_block_err_union) return error.UnsupportedBody;
                            if (try s.capturedCatch(rhs, bin.rhs, result, 0, .inplace)) return error.UnsupportedBody;
                        }
                    }
                    try s.assign(store, null);
                }
            },
            .ensure_result_used => {
                count += 1;
                if (p.loopOrTry(inst)) |inner| {
                    const node = p.data(inner).pl_node.src_node.toAbsolute(s.baseline);
                    const terminated = if (p.tag(inner) == .@"try" or p.tag(inner) == .try_ptr)
                        try s.lowerTry(node, inner, result, .statement)
                    else
                        try s.lowerLoop(node, inner, result, null);
                    if (!terminated) continue;
                    closed = try s.closedRepeat(header);
                    break;
                }
                const guard = p.data(inst).un_node.operand.toIndex() orelse return error.UnsupportedBody;
                const node = ungroup(p.tree, statements[count - 1]);
                if (p.tag(guard) == .switch_block) {
                    const key, const sw = try s.decodeSwitch(guard, 0, .loop_statement);
                    if (!try s.statementSwitch(guard, node, key, sw, result, 0)) continue;
                    closed = try s.closedRepeat(header);
                    break;
                }
                if (!iteration.guardedExit(p.tree, node) and !iteration.simpleIf(p.tree, node, false)) {
                    // An initializer's selected arm also lacks dbg_var_*
                    // bindings. Match its locals at stores, as at the top level.
                    const arm_result = if (p.arrayBlock(s.caller.decl) != null) null else result;
                    if (try s.statementIf(guard, node, arm_result, 0)) return error.UnsupportedBody;
                    continue;
                }
                const cond = try p.ifBlock(guard);
                if (p.tag(cond.action) != .@"break") {
                    if (try s.lowerIf(inst, cond, result)) return error.UnsupportedBody;
                    continue;
                }
                const exits = try p.breakTarget(cond.action) != updates.continue_block;
                const taken = flow.edge(if (exits) .@"break" else .@"continue");
                const test_edge = try s.conditionBranch(inst, cond.condition, 0);
                if (test_edge == .known and !test_edge.known) continue;
                if (exits and value == null) try s.voidBreakOperand(cond.action);
                var actions = if (base == s.deferred.items.len) &.{} else cleanups.firstRun(p.zir, cond.yes);
                if (exits and writes.outer_break and actions.len != 0) {
                    // The enclosing block runs its cleanup once after the join.
                    if (actions.len < base) return error.UnsupportedBody;
                    actions = actions[0 .. actions.len - base];
                }
                if (test_edge == .known) {
                    cleanup = actions;
                    tail = taken;
                    terminal = cond.action;
                    break;
                }
                // The step runs with the values at this continue, not the
                // later writes on the guard's false edge.
                var saved: [ir.max_loop_values]ir.Ref = undefined;
                for (carried[0..len], 0..) |current, j| saved[j] = current.*;
                if (taken == .save) {
                    const v = value.?;
                    v.ref = try v.arm(s, p.data(cond.action).@"break".operand);
                }
                try s.emitActions(base, actions, false);
                _ = try s.repeatLoop(header, carried[0..len], parts[1], limit, taken, result);
                for (carried[0..len], 0..) |current, j| current.* = saved[j];
                try s.beginElse(test_edge.runtime);
            },
            else => {},
        }
    }
    if (components.values.count() != 0) return error.UnsupportedBody;
    if (tail == .save) {
        const v = value.?;
        const exit = terminal orelse parts[0][parts[0].len - 1];
        v.ref = try v.arm(s, p.data(exit).@"break".operand);
    }
    const back: ir.Ref = closed orelse if (ends_return and terminal == null) ret: {
        const outer_defers = s.exit_defers;
        const errors = s.error_defers;
        defer {
            s.exit_defers = outer_defers;
            s.error_defers = errors;
            s.deferred.shrinkRetainingCapacity(base);
        }
        s.exit_defers = cleanup;
        s.error_defers = null;
        try s.lowerReturn(parts[0][parts[0].len - 1], result);
        break :ret @intCast(s.blocks.items.len - 1);
    } else repeat: {
        // A taken local guard bypasses the terminal transfer. Only the
        // transfer unwinds both iterations, before either loop can step.
        const unwind = if (transfer != null and terminal == null) enclosing.?.base else base;
        try s.emitActions(unwind, cleanup, false);
        s.deferred.shrinkRetainingCapacity(base);
        break :repeat try s.repeatLoop(header, carried[0..len], parts[1], limit, tail, result);
    };
    // A copy early in the body can read a local view stored later on the
    // previous iteration. Include that back edge before any cursor escapes.
    for (writes.cursors.slice()) |key| {
        if (!s.cursorAt(key).?.local_storage) continue;
        // A guard may already have returned the previous iteration's view.
        if (writes.has_return and (result.slicePayload() != null or result.singlePayload() != null or result == .descriptor_ptr or result == .optional_single or result == .optional_many)) return error.UnsupportedBody;
        for (writes.cursors.slice()) |other| s.cursorAt(other).?.local_storage = true;
        break;
    }
    for (carried[0..len], end..) |current, param| {
        current.* = @intCast(param);
        s.values.items[param].kind.loop_param = .{ .entry = header - 1, .guard = edge.runtime, .back = back };
    }
    try s.beginElse(edge.runtime);
    // No definition enters the header for an initially undefined local.
    // Each iteration must define it before use, and the loop may not run.
    for (writes.scratch.slice()) |key| s.variables.getPtr(key).?.ref = null;
    if (pending != s.early_returns.items.len) return error.UnsupportedBody;
    s.loop_return = outer_return;
    if (always and !breaks) {
        // Only an expanded return can clear the flag in an infinite loop.
        if (returns) try s.finishExit(saved_result) else try s.endTrap();
        return true;
    }
    if (returns) {
        const taken = try s.compare(.neq, returned, try s.coerce(.{ .literal = 0 }, byte), byte);
        // Cleanup ran at the original return, before leaving the loop.
        try s.finishExit(saved_result);
        try s.afterGuard(taken.runtime);
    }
    if (transfer) |target| {
        // Only the explicit exit clears active. Exhaustion (including an
        // empty input) falls through to the inner else and the outer tail.
        const parent = enclosing.?;
        const taken = try s.runtimeCompare(.eq, active, try s.coerce(.{ .literal = 0 }, byte), byte);
        s.loop_continue = enclosing;
        // Unlike a statement arm, this path shares the variable table
        // with exhaustion. Keep writes from the parent's step off it.
        var saved: [ir.max_loop_values]ir.Ref = undefined;
        for (parent.carried, 0..) |current, j| saved[j] = current.*;
        try s.repeatFromArm(target == parent.exit, result);
        for (parent.carried, 0..) |current, j| current.* = saved[j];
        try s.afterGuard(taken.runtime);
    }
    if (handler) |node| {
        s.loop_continue = enclosing;
        s.in_loop = outer_loop;
        s.snapshot_loop = outer_snapshot;
        if (flow.exhaustion(writes.local_break) == .select) return s.selectedStatements(block, node, updates.exhaustion, result, 0);
        const split = (try s.runtimeCompare(.neq, active, try s.coerce(.{ .literal = 0 }, byte), byte)).runtime;
        if (try s.statementArm(block, node, updates.exhaustion, result, 0, null)) |left| {
            const yes = try s.endArm(active);
            try s.beginElse(split);
            try s.joinAssignments(split, yes, try s.endArm(active), left, s.variables);
        } else try s.afterGuard(split);
    }
    if (value) |v| try v.finish(s, seed, active, updates.fallback);
    return false;
}

const InlineRange = struct {
    count: usize,
    captures: ForInputs,
};

fn unrollLoop(s: *Sema, updates: Program.LoopUpdates, result: Program.Result, body: []const Ast.Node.Index, step: ?Ast.Node.Index, range: ?InlineRange) !bool {
    const locals = s.locals;
    s.locals = .empty;
    defer s.locals = locals;
    try s.locals.ensureTotalCapacity(s.arena, locals.count());
    const outer = s.variables.count();
    var offset: usize = 0;
    while (true) : (offset += 1) {
        // AstGen reuses the same references on every trip. Preserve writes
        // to outer variables, but never reuse an initializer's prior value.
        s.locals.clearRetainingCapacity();
        var it = locals.iterator();
        while (it.next()) |entry| s.locals.putAssumeCapacityNoClobber(entry.key_ptr.*, entry.value_ptr.*);
        defer s.variables.shrinkRetainingCapacity(outer);
        if (range) |r| {
            if (offset == r.count) return false;
            try r.captures.bind(s, .{ .literal = offset });
        } else {
            const edge = try s.conditionBranch(updates.block, updates.condition_ref, 0);
            if (edge != .known) return error.UnsupportedCondition;
            if (!edge.known) return false;
        }
        var scope: BreakScope = .{ .target = updates.block, .continue_block = updates.continue_block, .ends_break = updates.ends_break };
        {
            const base = s.deferred.items.len;
            defer s.deferred.shrinkRetainingCapacity(base);
            if (try s.statementsBeforeReturn(body, updates.parts[0], result, 1, &scope)) return true;
            try s.leaveScope(base);
        }
        if (scope.ends_break) return false;
        if (step) |node| {
            var buf: [2]Ast.Node.Index = undefined;
            const steps = s.file.program.tree.blockStatements(&buf, node) orelse &.{node};
            if (try s.statementsBeforeReturn(steps, updates.parts[1], result, 1, null)) return error.UnsupportedBody;
        }
        try s.chargeRepeat(updates.block);
    }
}

fn chargeRepeat(s: *Sema, block: Inst.Index) !void {
    if (s.evaluation.branches_left == 0) {
        const p = &s.file.program;
        const node = p.data(block).pl_node.src_node.toAbsolute(s.baseline);
        s.report(s.file, p.tree.nodeToSpan(node), .{ .branch_quota = s.evaluation.quota });
        return error.BranchQuotaExceeded;
    }
    s.evaluation.branches_left -= 1;
}

// An earlier read can observe a setter on the previous trip. Seed only
// owned receivers with a known local source. Leave unresolved arguments
// and caller-owned records to finishBorrows and the retention graph.
pub fn loopReceiver(s: *Sema, inst: Inst.Index) void {
    const p = &s.file.program;
    const call = p.zir.extraData(Inst.FieldCall, p.data(inst).pl_node.payload_index);
    const receiver = s.locals.get(call.data.obj_ptr) orelse return;
    if (receiver != .record) return;
    const base = receiver.record.writer orelse return;
    const owner = &s.locals.getPtr(base).?.record;
    if (owner.borrow != .none or owner.borrows_local or !owner.ty.hasBorrow(.descriptor)) return;
    // A record live on entry to an enclosing loop needed its mark before
    // that header. Its earlier reads have already been lowered.
    if (s.loop_continue) |outer| {
        if (owner.ptr < s.blocks.items[outer.header - 1].end) return;
    }
    var buf: [Program.max_parameters]Inst.Ref = undefined;
    const args = p.arguments(call.end, call.data.flags.args_len, &buf) catch return;
    for (args) |arg| {
        const value = s.locals.get(s.recordSource(arg)) orelse continue;
        switch (value) {
            .sequence => |seq| if (!seq.local_storage) continue,
            .record => |r| if (!r.borrows_local) continue,
            else => continue,
        }
        owner.borrows_local = true;
        return;
    }
}

pub fn loopStore(s: *const Sema, snapshot: Inst.Ref, store: Inst.Bin) !LoopWrites.Target {
    const p = &s.file.program;
    const tag = p.tag(store.lhs.toIndex() orelse return error.UnsupportedBody);
    if (tag == .decl_ref or tag == .array_init_elem_ptr or tag == .struct_init_field_ptr or tag == .optional_payload_safe_ptr) return .ignore;
    if (s.elementTarget(s.fieldRoot(store.lhs))) |target| {
        if (target.lhs == snapshot) return .input;
        return .ignore;
    }
    if (tag == .field_ptr) return .ignore;
    // A pointer capture isn't bound until the header defines its index.
    if (tag == .ref_deref or s.pointerAt(store.lhs) != null) {
        if (snapshot != .none) return error.UnsupportedBody;
        return .ignore;
    }
    if (s.variables.get(store.lhs)) |variable| {
        if (variable.comptime_depth != null) return error.UnsupportedBody;
        if (variable.ref == null) {
            if (p.addresses.contains(store.lhs)) return error.UnsupportedBody;
            return .scratch;
        }
        return .scalar;
    }
    if (s.cursorAt(store.lhs) != null) return .cursor;
    if (iteration.isCounter(p.zir, store)) return .ignore;
    if (tag == .alloc_mut or tag == .alloc_comptime_mut or tag == .resolve_inferred_alloc) return .ignore;
    return error.UnsupportedBody;
}

fn voidBreakOperand(s: *Sema, action: Inst.Index) !void {
    const p = &s.file.program;
    const operand = p.data(action).@"break".operand;
    if (operand == .void_value) return;
    const call = operand.toIndex() orelse return error.TypeMismatch;
    if (!error_flow.isCall(p.tag(call)) or s.locals.contains(operand)) return error.UnsupportedBody;
    if ((try s.emitCall(call, 0)).ty != .plain_void) return error.TypeMismatch;
}

// A nested else or switch may already have emitted this iteration's
// final edge. Reuse it rather than running the step a second time.
fn closedRepeat(s: *const Sema, header: ir.Ref) !ir.Ref {
    const last = s.blocks.items.len - 1;
    const exit = s.blocks.items[last].exit;
    if (exit != .repeat or exit.repeat.target != header) return error.UnsupportedBody;
    return @intCast(last);
}

fn repeatFromArm(s: *Sema, exits: bool, result: Program.Result) !void {
    const loop = s.loop_continue.?;
    // A statement arm owns a copy of the variable table. Send its
    // definitions to the header without changing the skipped edge.
    var refs: [ir.max_loop_values]*ir.Ref = undefined;
    @memcpy(refs[0..loop.carried.len], loop.carried);
    var pos: usize = @intFromBool(loop.limit != null);
    for (loop.keys) |key| {
        const variable = s.variables.getPtr(key) orelse return error.UnsupportedBody;
        if (variable.ref == null) return error.UnsupportedBody;
        refs[pos] = &variable.ref.?;
        pos += 1;
    }
    const edge = loop.flow.edge(if (exits) .@"break" else .@"continue");
    _ = try s.repeatLoop(loop.header, refs[0..loop.carried.len], loop.step, loop.limit, edge, result);
}

fn repeatLoop(s: *Sema, header: ir.Ref, carried: []const *ir.Ref, step: []const Inst.Index, limit: ?ir.Ref, edge: iteration.Flow.Edge, result: Program.Result) !ir.Ref {
    const p = &s.file.program;
    const exits = edge != .advance;
    if (!exits) for (step) |inst| switch (p.tag(inst)) {
        .store_node => try s.assign(p.storeOperands(inst), null),
        .ensure_result_used => if (try s.lowerIf(inst, try p.ifStatement(inst), result)) return error.UnsupportedBody,
        else => {},
    };
    const next = std.math.cast(ir.Ref, s.arguments.items.len) orelse return error.FunctionTooLarge;
    const back = std.math.cast(ir.Ref, s.blocks.items.len) orelse return error.FunctionTooLarge;
    for (carried) |current| try s.arguments.append(s.arena, current.*);
    // Change only this edge's arguments. A sibling arm still sees the
    // original counter and active flag.
    if (limit) |n| {
        const index: Operand = .typed(usize_type, carried[0].*);
        s.arguments.items[next] = if (exits) n else (try s.binary(.add, usize_type, index, .{ .literal = 1 })).value.ref;
    }
    if (edge.clearsActive()) {
        s.arguments.items[s.arguments.items.len - 1] = try s.coerce(.{ .literal = 0 }, byte);
    }
    const body_end = std.math.cast(ir.Ref, s.values.items.len) orelse return error.FunctionTooLarge;
    try s.blocks.append(s.arena, .{ .line = s.debugLine(), .end = body_end, .exit = .{ .repeat = .{ .target = header, .start = next, .len = @intCast(carried.len), .exits = exits } } });
    return back;
}

// emitActions restores the caller's SSA bindings. Calls and field stores
// leave effects in memory that survive that restoration.
fn scopedAction(tree: Ast, stmt: Ast.Node.Index) bool {
    const action = tree.nodeData(stmt).node;
    if (error_flow.callSyntax(tree, action)) return true;
    if (tree.nodeTag(stmt) != .@"defer") return false;
    if (discardRhs(tree, action)) |rhs| return error_flow.callSyntax(tree, rhs);
    return iteration.assignment(tree, action) and tree.nodeTag(tree.nodeData(action).node_and_node[0]) == .field_access;
}

fn leaveScope(s: *Sema, base: usize) !void {
    try s.emitActions(base, s.exit_defers, false);
    s.exit_defers = &.{};
}

// Arm-local bindings disappear, but stores into outer records survive.
fn restoreLocals(s: *Sema, outer: @FieldType(Sema, "locals")) void {
    var it = outer.iterator();
    while (it.next()) |entry| {
        if (entry.value_ptr.* != .record or entry.value_ptr.record.writer == null) continue;
        const inner = s.locals.get(entry.key_ptr.*) orelse continue;
        if (inner == .record and !inner.record.owns_table) entry.value_ptr.record.owns_table = false;
        if (inner == .record and inner.record.borrows_local) entry.value_ptr.record.borrows_local = true;
    }
    s.locals = outer;
}

fn emitActions(s: *Sema, base: usize, actions: []const Inst.Index, failure: bool) anyerror!void {
    if (s.deferred.items.len == base and actions.len == 0) return;
    // Several arms of a return expression can share one ZIR cleanup list.
    // Writes flow to older actions, never to the next arm we lower.
    const variables = s.variables;
    s.variables = try variables.clone(s.arena);
    defer s.variables = variables;
    const locals = s.locals;
    s.locals = try locals.clone(s.arena);
    defer s.restoreLocals(locals);
    const p = &s.file.program;
    const location = s.location;
    var pending: cleanups.Actions = .{ .pending = s.deferred.items[base..], .emitted = actions, .failure = failure };
    while (try pending.next(p.tree, p.zir)) |action| {
        if (try s.statementsBeforeReturn(&.{action.node}, action.body, .plain_void, 1, null)) return error.UnsupportedBody;
    }
    s.location = location;
}

fn endReturn(s: *Sema, result: ir.Ref) !void {
    try s.endExit(result, null);
}

fn endExit(s: *Sema, result: ir.Ref, failure: ?[]const Inst.Index) !void {
    // The result is now an IR value. Deferred writes must not change it.
    try s.emitActions(0, failure orelse s.exit_defers, failure != null);
    try s.finishExit(result);
}

fn finishExit(s: *Sema, result: ir.Ref) anyerror!void {
    if (s.loop_return) |loop| {
        var saved: [ir.max_loop_values]ir.Ref = undefined;
        for (loop.carried, 0..) |current, j| saved[j] = current.*;
        loop.carried[loop.slot].* = try s.coerce(.{ .literal = 1 }, byte);
        loop.carried[loop.slot + 1].* = result;
        _ = try s.repeatLoop(loop.header, loop.carried, &.{}, loop.limit, if (loop.limit == null) .clear else .stop, .plain_void);
        for (loop.carried, 0..) |current, j| current.* = saved[j];
        return;
    }
    if (s.inline_depth != 0) {
        s.inline_result = result;
        return;
    }
    const end = std.math.cast(ir.Ref, s.values.items.len) orelse return error.FunctionTooLarge;
    try s.blocks.append(s.arena, .{ .line = s.debugLine(), .end = end, .exit = .{ .ret = result } });
}

fn endTrap(s: *Sema) !void {
    const end = std.math.cast(ir.Ref, s.values.items.len) orelse return error.FunctionTooLarge;
    try s.blocks.append(s.arena, .{ .line = s.debugLine(), .end = end, .exit = .trap });
}

fn finish(s: *Sema, width: ir.Width) !ir.Function {
    const f: ir.Function = .{ .values = s.values.items, .arguments = s.arguments.items, .blocks = s.blocks.items, .result = width };
    try f.validate();
    return f;
}

// The first test ABI returns one status byte. Accept only complete test
// bodies whose effects we can preserve, including the implicit void return.
pub fn analyzeTest(s: *Sema, decl: Inst.Declaration.Unwrapped) !ir.Function {
    const p = &s.file.program;
    s.baseline = decl.src_node;
    s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(decl.src_node))).?;
    const func = (try p.result(decl.value_body.?)).toIndex() orelse return error.UnsupportedTest;
    if (p.tag(func) != .func) return error.UnsupportedTest;
    var buf: [2]Ast.Node.Index = undefined;
    const statements = p.tree.blockStatements(&buf, p.tree.nodeData(decl.src_node).opt_token_and_node[1]) orelse return error.UnsupportedTest;
    return s.lowerBody(statements, p.zir.getFnInfo(func).body, .{ .error_void = null });
}

fn lowerBody(s: *Sema, statements: []const Ast.Node.Index, all: []const Inst.Index, result: Program.Result) !ir.Function {
    try s.emitBody(statements, all, result);
    return s.finish(result.storage());
}

fn emitBody(s: *Sema, statements: []const Ast.Node.Index, all: []const Inst.Index, result: Program.Result) !void {
    s.body_result = result;
    const p = &s.file.program;
    // A final switch can distribute the implicit return across its prongs.
    // Elsewhere strip it: tests can have one even after an explicit return.
    const implicit = all.len >= 2 and p.tag(all[all.len - 1]) == .ret_implicit and p.tag(all[all.len - 2]) == .restore_err_ret_index_unconditional;
    const tail_switch = statements.len != 0 and p.tree.fullSwitch(ungroup(p.tree, statements[statements.len - 1])) != null;
    const body = if (implicit and !tail_switch) all[0 .. all.len - 2] else all;
    if (!try s.lowerStatements(statements, body, result, 0)) {
        if (!implicit or (result != .plain_void and result != .error_void)) return error.UnsupportedTest;
        try s.endReturn(try s.coerce(.{ .literal = 0 }, byte));
    }
}

fn statementArm(s: *Sema, block: Inst.Index, node: Ast.Node.Index, body: []const Inst.Index, result: Program.Result, depth: u32, tail: ?Inst.Index) !?Variables {
    const pending = s.early_returns.items.len;
    const vars = try s.lowerArm(block, .{ .node = node }, body, result, depth, tail);
    if (pending != s.early_returns.items.len) return error.UnsupportedBody;
    return vars;
}

const ArmSource = union(enum) { node: Ast.Node.Index, statements: []const Ast.Node.Index };

// Lower in source order: each store is visible to the rest of this arm,
// but the other arm starts with the original bindings and definitions.
fn lowerArm(s: *Sema, block: Inst.Index, source: ArmSource, body: []const Inst.Index, result: Program.Result, depth: u32, tail: ?Inst.Index) !?Variables {
    const incoming = s.variables;
    s.variables = try incoming.clone(s.arena);
    defer s.variables = incoming;
    const locals = s.locals;
    s.locals = try locals.clone(s.arena);
    defer s.restoreLocals(locals);
    const pending = s.early_returns.items.len;
    // A nested block can return even when AstGen ends the arm with a
    // synthetic void break. Only a live edge contributes to the join.
    const terminated = switch (source) {
        .node => |node| try s.selectedStatements(block, node, body, result, depth),
        .statements => |stmts| try s.lowerStatements(stmts, body, result, depth + 1),
    };
    if (!terminated) if (tail) |ret| try s.lowerReturn(ret, result);
    if (terminated or tail != null) {
        try s.joinReturns(pending);
        return null;
    }
    return s.variables;
}

fn mergePair(s: *Sema, split: ir.Ref, yes: ir.Ref, no: ir.Ref, lhs: [2]ir.Ref, rhs: [2]ir.Ref) ![2]ir.Ref {
    try s.joinOperands(yes, no, &lhs, &rhs);
    return .{
        try s.merge(split, yes, no, s.values.items[lhs[0]].width),
        try s.merge(split, yes, no, s.values.items[lhs[1]].width),
    };
}

// A return inside a conditional arm must bypass the rest of the expanded
// function even when the arm also falls through. Carry a separate flag:
// zero can itself be a successful return.
fn joinGuardedReturns(s: *Sema, split: ir.Ref, pending: usize, taken: ir.Ref, width: ir.Width) !void {
    var pair = [2]ir.Ref{ try s.coerce(.{ .literal = 0 }, byte), try s.coerce(.{ .literal = 0 }, width.integer()) };
    while (s.early_returns.items.len > pending) {
        const arm = s.early_returns.pop().?;
        const result = s.blocks.items[arm.yes].exit.jump.value;
        pair = try s.mergePair(arm.split, arm.yes, try s.endArm(pair[0]), .{ taken, result }, pair);
    }
    const yes = try s.endArm(pair[0]);
    try s.beginElse(split);
    const skip = [2]ir.Ref{ try s.coerce(.{ .literal = 0 }, byte), try s.coerce(.{ .literal = 0 }, width.integer()) };
    pair = try s.mergePair(split, yes, try s.endArm(skip[0]), pair, skip);
    const returned = try s.compare(.neq, pair[0], try s.coerce(.{ .literal = 0 }, byte), byte);
    try s.finishExit(pair[1]);
    try s.afterGuard(returned.runtime);
}

fn joinAssignments(s: *Sema, split: ir.Ref, yes: ir.Ref, no: ir.Ref, left: Variables, right: Variables) !void {
    var plan = try assignment_join.plan(s.variables, left, right);
    if (plan.len == 0) {
        // Memory stores need control flow but no new scalar definition.
        const operand = s.blocks.items[split].exit.branch.lhs;
        _ = try s.merge(split, yes, no, s.values.items[operand].width);
        return;
    }
    try s.mergeDefinitions(split, yes, no, &plan, null);
}

fn mergeDefinitions(s: *Sema, split: ir.Ref, yes: ir.Ref, no: ir.Ref, plan: *assignment_join.Plan, value: ?[2]ir.Ref) !void {
    for (plan.slots[0..plan.len]) |slot| {
        const current = &s.variables.values()[slot];
        current.ref = try s.merge(split, yes, no, current.ty.storage());
    }
    if (value) |refs| {
        if (plan.len == ir.max_join_values) return error.UnsupportedBody;
        plan.lhs[plan.len] = refs[0];
        plan.rhs[plan.len] = refs[1];
        plan.len += 1;
    }
    try s.joinOperands(yes, no, plan.lhs[0..plan.len], plan.rhs[0..plan.len]);
}

fn joinOperands(s: *Sema, yes: ir.Ref, no: ir.Ref, lhs: []const ir.Ref, rhs: []const ir.Ref) !void {
    for ([_]ir.Ref{ yes, no }, [_][]const ir.Ref{ lhs, rhs }) |arm, refs| {
        const jump = &s.blocks.items[arm].exit.jump;
        jump.len = @intCast(refs.len);
        if (refs.len == 1) {
            jump.value = refs[0];
        } else {
            jump.value = std.math.cast(ir.Ref, s.arguments.items.len) orelse return error.FunctionTooLarge;
            try s.arguments.appendSlice(s.arena, refs);
        }
    }
}

// A null result denotes an explicit comptime block, whose wrapper returns
// the failing instruction rather than a function result.
fn statementIf(s: *Sema, block: Inst.Index, stmt: Ast.Node.Index, result: ?Program.Result, depth: u32) anyerror!bool {
    if (depth >= 64) return error.ExpressionTooDeep;
    const p = &s.file.program;
    const unsupported = if (result != null and result.? == .error_void) error.UnsupportedTest else error.UnsupportedBody;
    if (p.tree.nodeTag(stmt) == .@"catch" and p.tag(block) == .block) {
        return s.catchStatement(block, result, depth, .statement);
    }
    const branch_ast = p.tree.fullIf(stmt) orelse return unsupported;
    if (p.tag(block) != .block) return unsupported;
    var cond = try p.conditional(block);
    const split: ValueBranch = if (branch_ast.error_token) |token| blk: {
        if (result == null or !error_flow.callSyntax(p.tree, branch_ast.ast.cond_expr)) return unsupported;
        const test_inst = cond.condition.toIndex() orelse return unsupported;
        if (p.tag(test_inst) != .is_non_err) return unsupported;
        const ref = p.data(test_inst).un_node.operand;
        const call_inst = ref.toIndex() orelse return unsupported;
        const payload = cond.yes[0];
        if (!error_flow.isCall(p.tag(call_inst)) or p.tag(payload) != .err_union_payload_unsafe or p.data(payload).un_node.operand != ref) return unsupported;
        cond.yes = try p.afterCapture(cond.yes);
        const capture = !std.mem.eql(u8, p.tree.tokenSlice(token), "_");
        const call, const codes = if (capture) try s.callWithErrorNames(call_inst, depth) else .{ try s.emitCall(call_inst, depth + 1), null };
        if (!call.ty.fallible()) return error.TypeMismatch;
        const status = try s.errorStatus(call);
        if (codes) |nameset| {
            if (p.tag(cond.no[0]) == .save_err_ret_index) cond.no = cond.no[1..];
            if (cond.no.len == 0 or p.tag(cond.no[0]) != .err_union_code or p.data(cond.no[0]).un_node.operand != ref) return unsupported;
            try s.locals.put(s.arena, cond.no[0].toRef(), .{ .captured_error = .{ .names = nameset, .ref = status } });
            cond.no = try p.afterCapture(cond.no);
        }
        const success = try s.compare(.eq, status, try s.coerce(.{ .literal = 0 }, byte), byte);
        break :blk .{ .edge = success, .payload = .{ .ref = payload.toRef(), .call = call } };
    } else .{ .edge = try s.conditionBranch(block, cond.condition, 0) };
    const edge = split.edge;
    if (edge == .runtime and s.folded_return != null) return error.RuntimeArgument;
    if (edge == .runtime and s.value_block != null) {
        // Lower the returning arm in isolation. The other arm keeps the
        // enclosing block's bindings, including its break value.
        switch (p.tag(cond.yes[cond.yes.len - 1])) {
            .ret_node, .ret_err_value, .@"unreachable" => {},
            else => return error.RuntimeArgument,
        }
    }
    if (edge == .known) {
        // Keep writes in the current scope and never demand the other arm.
        try split.bindSuccess(s);
        const target = if (edge.known) branch_ast.ast.then_expr else branch_ast.ast.else_expr.unwrap() orelse return false;
        return s.selectedStatements(block, target, if (edge.known) cond.yes else cond.no, result, depth);
    }
    s.runtime_depth += 1;
    defer s.runtime_depth -= 1;
    const fallback_node = branch_ast.ast.else_expr.unwrap();
    if (branch_ast.error_token == null and p.tag(cond.yes[cond.yes.len - 1]) == .@"break") {
        if (fallback_node) |fallback| {
            const yes = singleStore(p, branch_ast.ast.then_expr, cond.yes);
            const no = singleStore(p, fallback, cond.no);
            if (yes != null and no != null and yes.?.lhs == no.?.lhs) {
                try s.assign(yes.?, .{ .split = edge.runtime, .fallback = no.?.rhs });
                return false;
            }
        }
        if (result == null) return unsupported;
    }
    if (result) |ty| {
        if (fallback_node == null and (cond.no.len != 1 or try p.voidTarget(cond.no[0]) != block)) return unsupported;
        // Emit a terminating arm first so only the live arm falls through.
        var first = branch_ast.ast.then_expr;
        var second = fallback_node;
        var taken = cond.yes;
        var other = cond.no;
        if (fallback_node) |fallback| {
            const last = cond.no[cond.no.len - 1];
            const exits = switch (p.tag(last)) {
                .ret_node, .ret_err_value, .@"unreachable" => p.tag(cond.yes[cond.yes.len - 1]) == .@"break",
                else => false,
            };
            // A nested else-if may still fall through. Prefer a definite
            // loop exit on the then edge over that possible exit.
            const then_last = cond.yes[cond.yes.len - 1];
            const loop_exit = s.loop_continue != null and p.tag(then_last) == .@"break" and
                try p.breakTarget(then_last) == block and
                (p.tree.fullIf(fallback) != null or (p.tag(last) == .@"break" and try p.breakTarget(last) != block));
            if (exits or loop_exit) {
                s.invertBranch(edge.runtime);
                second = first;
                first = fallback;
                std.mem.swap([]const Inst.Index, &taken, &other);
            }
        }
        // Inversion changes emission order, but only the then arm may load the payload.
        if (first == branch_ast.ast.then_expr) try split.bindSuccess(s);
        const fallback = second orelse return s.guardedStatements(block, edge.runtime, first, taken, ty, depth);
        if (try s.statementArm(block, first, taken, ty, depth, null)) |left| {
            const operand = s.blocks.items[edge.runtime].exit.branch.lhs;
            const yes = try s.endArm(operand);
            try s.beginElse(edge.runtime);
            if (fallback == branch_ast.ast.then_expr) try split.bindSuccess(s);
            const right = try s.statementArm(block, fallback, other, ty, depth, null) orelse return unsupported;
            const no = try s.endArm(operand);
            try s.joinAssignments(edge.runtime, yes, no, left, right);
            return false;
        }
        try s.afterGuard(edge.runtime);
        if (fallback == branch_ast.ast.then_expr) try split.bindSuccess(s);
        const pending = s.early_returns.items.len;
        if (!try s.selectedStatements(block, fallback, other, ty, depth)) return false;
        try s.joinReturns(pending);
        return true;
    } else {
        var buf: [2]Ast.Node.Index = undefined;
        const taken = p.tree.blockStatements(&buf, branch_ast.ast.then_expr);
        if (taken != null and taken.?.len != 1) return unsupported;
        try s.blockFailure((try p.ifBlock(block)).action);
        try s.beginElse(edge.runtime);
    }
    return false;
}

// A statement catch and an if without an else both keep the incoming
// definitions on the skipped edge. Only a live handler can change them.
fn guardedStatements(s: *Sema, block: Inst.Index, split: ir.Ref, node: Ast.Node.Index, body: []const Inst.Index, ty: Program.Result, depth: u32) !bool {
    const before = s.early_returns.items.len;
    const flag = if (s.inline_depth != 0) try s.coerce(.{ .literal = 1 }, byte) else null;
    if (try s.lowerArm(block, .{ .node = node }, body, ty, depth, null)) |left| {
        if (before != s.early_returns.items.len) {
            const plan = try assignment_join.plan(s.variables, left, s.variables);
            if (plan.len != 0) return error.UnsupportedBody;
            try s.joinGuardedReturns(split, before, flag orelse return error.UnsupportedBody, ty.storage());
            return false;
        }
        const operand = s.blocks.items[split].exit.branch.lhs;
        const yes = try s.endArm(operand);
        try s.beginElse(split);
        try s.joinAssignments(split, yes, try s.endArm(operand), left, s.variables);
    } else try s.afterGuard(split);
    return false;
}

fn selectedStatements(s: *Sema, block: Inst.Index, syntax: Ast.Node.Index, body: []const Inst.Index, result: ?Program.Result, depth: u32) !bool {
    const p = &s.file.program;
    if (body.len == 0) return error.UnsupportedBody;
    const last = body[body.len - 1];
    const target = ungroup(p.tree, syntax);
    // An unbraced expression supplies the break operand rather than
    // carrying AstGen's statement flag or an ensure_result_used.
    const nested = p.tree.fullIf(target) != null or p.tree.nodeTag(target) == .@"catch";
    const dispatch = p.tree.fullSwitch(target) != null;
    const each = p.tree.fullFor(target) != null;
    const is_loop = each or p.tree.fullWhile(target) != null;
    const is_try = isTry(p.tree, target);
    if (nested or dispatch or is_loop or is_try or error_flow.callSyntax(p.tree, target)) {
        if (try p.breakTarget(last) != block) return error.UnsupportedBody;
        const expr = p.data(last).@"break".operand.toIndex() orelse return error.UnsupportedBody;
        s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(target))).?;
        if (is_try) return s.lowerTry(target, expr, result, .statement);
        if (nested) return s.statementIf(expr, target, result, depth + 1);
        if (dispatch) {
            if (p.tag(expr) != .switch_block) return error.UnsupportedBody;
            if (depth + 1 >= 64) return error.ExpressionTooDeep;
            if (try s.typeSwitch(expr)) |sel| {
                defer s.endSelection(expr, sel);
                const node = try switch_cases.statement(sel.index, p.tree, target);
                return s.selectedStatements(expr, node, sel.body, result, depth + 1);
            }
            const ty = result orelse return error.UnsupportedBody;
            const key, const sw = try s.decodeSwitch(expr, depth + 1, if (s.loop_continue != null) .loop_statement else .returns);
            return s.statementSwitch(expr, target, key, sw, ty, depth + 1);
        }
        if (is_loop) {
            if (p.tag(expr) != .loop and p.tag(expr) != .block_inline) return error.UnsupportedBody;
            if (each) {
                // AstGen allocates and initializes the counter before the bounds.
                if (body.len < 3 or p.tag(body[1]) != .store_node) return error.UnsupportedBody;
                try s.checkCounter(p.storeOperands(body[1]));
            }
            return s.lowerLoop(target, expr, result orelse return error.UnsupportedBody, null);
        }
        if (!error_flow.isCall(p.tag(expr))) return error.UnsupportedBody;
        return s.statementCall(expr, target);
    }
    var buf: [2]Ast.Node.Index = undefined;
    const inner = p.tree.blockStatements(&buf, target) orelse &.{target};
    const terminal = iteration.loopExit(p.tree, inner);
    const exits = terminal == .@"break" and s.loop_continue != null and
        p.tag(last) == .@"break" and try p.breakTarget(last) == s.loop_continue.?.exit;
    if (exits or terminal == .@"continue") {
        const loop = s.loop_continue orelse return error.UnsupportedBody;
        if (!exits and try p.voidTarget(last) != loop.target) return error.UnsupportedBody;
        const ty = result orelse return error.UnsupportedBody;
        const base = s.deferred.items.len;
        defer s.deferred.shrinkRetainingCapacity(base);
        if (try s.statementsBeforeReturn(inner[0 .. inner.len - 1], body, ty, depth + 1, null)) return true;
        if (exits) try s.voidBreakOperand(last);
        try s.leaveScope(loop.base);
        try s.repeatFromArm(exits, ty);
        return true;
    }
    const terminated = if (result) |ty| try s.lowerStatements(inner, body, ty, depth + 1) else try s.wrapStatements(inner, body, depth + 1);
    if (terminated) return true;
    if (try p.voidTarget(last) != block) return error.UnsupportedBody;
    return false;
}

fn lowerStatements(s: *Sema, statements: []const Ast.Node.Index, body: []const Inst.Index, result: Program.Result, depth: u32) anyerror!bool {
    const base = s.deferred.items.len;
    defer if (depth != 0) {
        s.deferred.shrinkRetainingCapacity(base);
        s.exit_defers = &.{};
        s.error_defers = null;
    };
    const p = &s.file.program;
    const tail = if (statements.len > 0) ungroup(p.tree, statements[statements.len - 1]) else null;
    const explicit = if (tail) |node| switch (p.tree.nodeTag(node)) {
        .@"return", .unreachable_literal => true,
        .@"break" => s.value_block != null,
        else => false,
    } else false;
    if (try s.statementsBeforeReturn(statements[0 .. statements.len - @intFromBool(explicit)], body, result, depth, null)) return true;
    if (explicit) {
        if (body.len == 0) return error.UnsupportedTest;
        s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(tail.?))).?;
        const last = body[body.len - 1];
        if (p.tree.nodeTag(tail.?) == .@"break") {
            const target = s.value_block.?;
            if (try p.breakTarget(last) != target) return error.UnsupportedBody;
            try s.bindConst(target.toRef(), try s.infer(p.data(last).@"break".operand, depth + 1, null));
        } else if (p.tree.nodeTag(tail.?) == .unreachable_literal) {
            if (p.tag(last) != .@"unreachable") return error.UnsupportedTest;
            try s.endTrap();
        } else try s.lowerReturn(last, result);
    }
    if (!explicit and depth != 0) try s.leaveScope(base);
    return explicit;
}

fn missingError(s: *Sema, span: Ast.Span, name: []const u8) !void {
    const message = try s.evaluation.scratch.print("'error.{s}' not a member of destination error set", .{name});
    s.report(s.file, span, .{ .lowering = message });
    return error.TypeMismatch;
}

fn checkPropagation(s: *Sema, dest: Program.Result, call: Emitted, node: Ast.Node.Index) !void {
    const set = dest.errors() orelse return;
    const missing = if (call.ty.errors()) |from| set.missing(from) else blk: {
        // Only narrowing depends on the body. Ordinary catches and explicit
        // sets continue to replay against the signature alone.
        const binding = &s.bindings.items[call.binding orelse return error.TypeMismatch];
        if (binding.decl.instance.len != 0 or binding.decl.enclosing != null) return error.TypeMismatch;
        binding.dependency.inferred_source = binding.decl.source();
        break :blk try set.missingInferred(&binding.decl.file.program, binding.decl.decl);
    };
    if (missing) |name| return s.missingError(s.file.program.tree.nodeToSpan(node), name);
}

fn mapCapture(s: *Sema, capture: CapturedError, dest: union(enum) { field: *const ErrorNames, result: Program.Result }) !ir.Ref {
    if (capture.names.open) return error.UnsupportedBody;
    var mapped = capture.ref;
    for (capture.names.names.keys(), 1..) |name, src| {
        const dst = switch (dest) {
            .field => |codes| codes.lookup(name) orelse return error.TypeMismatch,
            .result => |result| blk: {
                if (result.errors()) |set| if (!set.contains(name)) return error.TypeMismatch;
                break :blk try s.returnStatus(name, result);
            },
        };
        if (src != dst) mapped = try s.replaceStatus(capture.ref, mapped, src, dst);
    }
    return mapped;
}

fn replaceStatus(s: *Sema, status: ir.Ref, mapped: ir.Ref, src: usize, dst: u8) !ir.Ref {
    const edge = try s.compare(.eq, status, try s.coerce(.{ .literal = src }, byte), byte);
    if (edge == .known and !edge.known) return mapped;
    const width = s.values.items[mapped].width;
    const replacement = try s.coerce(.{ .literal = dst }, width.integer());
    if (edge == .known) return replacement;
    const yes = try s.endArm(replacement);
    try s.beginElse(edge.runtime);
    return s.merge(edge.runtime, yes, try s.endArm(mapped), width);
}

fn returnCapture(s: *Sema, i: Inst.Index, result: Program.Result, depth: u32) !bool {
    const ref = i.toRef();
    const tag = s.file.program.tag(i);
    if (!s.locals.contains(ref) and (tag == .optional_payload_unsafe or tag == .optional_payload_safe)) {
        const value = try s.infer(ref, depth + 1, null);
        try s.locals.put(s.arena, ref, value);
    }
    const value = s.locals.get(ref) orelse return false;
    if (value != .captured_error) return false;
    const code = try s.mapCapture(value.captured_error, .{ .result = result });
    try s.endExit(try s.coerce(.typed(byte, code), result.storage().integer()), s.error_defers orelse s.exit_defers);
    return true;
}

fn returnError(s: *Sema, inst: Inst.Index, result: Program.Result) !void {
    const p = &s.file.program;
    const value = p.data(inst).str_tok;
    return s.returnNamedError(value.get(p.zir), result, p.tree.tokenToSpan(value.src_tok.toAbsolute(p.tree.firstToken(s.baseline))));
}

fn returnNamedError(s: *Sema, name: []const u8, result: Program.Result, span: Ast.Span) !void {
    if (!result.fallible()) return error.TypeMismatch;
    if (result.errors()) |set| {
        if (!set.contains(name)) return s.missingError(span, name);
    }
    const status = try s.returnStatus(name, result);
    try s.endExit(try s.coerce(.{ .literal = status }, result.storage().integer()), s.error_defers orelse s.exit_defers);
}

fn returnStatus(s: *Sema, name: []const u8, result: Program.Result) !u8 {
    // A nested comptime evaluation releases its own arena before the catch.
    if (s.error_names) |codes| return codes.code(s.evaluation.scratch, name);
    if (result.errors()) |set| return set.status(name);
    return if (std.mem.eql(u8, name, "SkipZigTest")) 2 else 1;
}

// A capture has its own dense codes. Forwarding to a wider set can also
// change ranks. Compare the original low byte even when two codes swap;
// leave successful packed payloads intact and never read an out slot here.
fn translateErrors(s: *Sema, ty: Program.Result, value: ir.Ref, width: ir.Width, ctx: CallContext) !ir.Ref {
    const from = ty.errors() orelse return value;
    if (ctx.names == null) {
        if (ctx.dest) |dest| {
            if (dest.members.len == from.members.len) return value;
        } else if (from.members.len <= 1) return value;
    }
    // Emit comparisons in ABI order too: a reordered source set can replay
    // the old caller and must still produce the same image as a clean build.
    if (from.members.len > 255) return error.UnsupportedSignature;
    var fields: [256]u8 = @splat(255);
    for (from.members, 0..) |name, i| {
        fields[try from.status(name)] = @intCast(i);
    }
    var status: ?ir.Ref = null;
    var mapped = value;
    for (fields[0..@min(256, from.members.len + 2)], 0..) |i, src| {
        if (i == 255) continue;
        const name = from.members[i];
        const dst: u8 = if (ctx.names) |codes|
            try codes.code(s.evaluation.scratch, name)
        else if (ctx.dest) |dest|
            try dest.status(name)
        else if (src == 2) 2 else 1;
        if (src == dst) continue;
        if (status == null) status = if (width == .byte) value else try s.errorStatus(.{ .ty = ty, .value = value });
        mapped = try s.replaceStatus(status.?, mapped, src, dst);
    }
    return mapped;
}

fn returnFallibleCall(s: *Sema, call: Emitted, result: Program.Result) !void {
    const value = if (s.error_names != null) call.value else try s.translateErrors(call.ty, call.value, call.ty.storage(), .{ .dest = result.errors() });
    if (s.error_defers) |actions| {
        const status = try s.errorStatus(call);
        const failed = try s.compare(.neq, status, try s.coerce(.{ .literal = 0 }, byte), byte);
        if (failed == .runtime or failed.known) {
            try s.endExit(value, actions);
            if (failed == .known) return;
            try s.afterGuard(failed.runtime);
        }
    }
    try s.endReturn(value);
}

fn lowerReturn(s: *Sema, last: Inst.Index, result: Program.Result) !void {
    const p = &s.file.program;
    // Lower the shared operand once and select the cleanup at the actual exit.
    const inst = if (p.tag(last) == .condbr) blk: {
        if (s.exit_defers.len != 0) return error.UnsupportedBody;
        const paths = try cleanups.conditionalReturn(p.zir, last);
        s.exit_defers = paths.success;
        s.error_defers = paths.failure;
        break :blk paths.inst;
    } else last;
    if (s.folded_return) |dest| {
        if (p.tag(inst) != .ret_node) return error.UnsupportedBody;
        dest.* = inst.toRef();
        return;
    }
    switch (p.tag(inst)) {
        .ret_implicit => if (result != .error_void and result != .plain_void) return error.TypeMismatch,
        .ret_err_value => return s.returnError(inst, result),
        .ret_node => {
            const ret = p.data(inst).un_node;
            const operand = ret.operand;
            const node = ret.src_node.toAbsolute(s.baseline);
            errdefer if (p.tree.nodeTag(node) == .@"return") s.statementFailure(node);
            if (result == .never) return error.TypeMismatch;
            const expr = p.tree.nodeData(node).opt_node.unwrap();
            if (operand != .void_value or (result != .plain_void and result != .error_void)) {
                const value = expr orelse return error.UnsupportedBody;
                s.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(value))).?;
                return s.returnExpr(operand, result, value, 0);
            }
        },
        else => return error.UnsupportedTest,
    }
    // The IR requires a return register. Plain void callers ignore it.
    try s.endReturn(try s.coerce(.{ .literal = 0 }, result.storage().integer()));
}

fn commonType(lhs: Operand, rhs: Operand) !?Int {
    if (lhs == .literal) return if (rhs == .literal) null else rhs.value.ty;
    if (rhs == .literal) return lhs.value.ty;
    // Equal ranges keep the first type, even when their ABI is identical.
    if (rhs.value.ty.canCoerceTo(lhs.value.ty)) return lhs.value.ty;
    if (lhs.value.ty.canCoerceTo(rhs.value.ty)) return rhs.value.ty;
    return error.UnsupportedMixedSign;
}

// Lay out a failing arm first so the other arm can continue without a join.
fn errorArm(s: *Sema, edge: Edge, body: []const Inst.Index, on_true: bool) !bool {
    if (edge == .known and edge.known != on_true) return false;
    const last = body[body.len - 1];
    const trap = switch_cases.directExit(s.file.program.zir, body, .@"unreachable") != null;
    if (!trap and s.file.program.tag(last) != .compile_error) return false;
    if (edge == .known) return if (trap) error.ReachedUnreachable else s.compileError(last);
    if (!on_true) s.invertBranch(edge.runtime);
    if (trap) try s.endTrap() else try s.endCompileError(last);
    try s.beginElse(edge.runtime);
    return true;
}

fn conditionalReturnArm(s: *Sema, block: Inst.Index, body: []const Inst.Index, result: Program.Result, node: Ast.Node.Index, depth: u32) !void {
    const tree = s.file.program.tree;
    var buf: [2]Ast.Node.Index = undefined;
    if (tree.nodeTag(node) != .@"return" and (tree.blockStatements(&buf, node) == null or
        tree.isTokenPrecededByTags(tree.nodeMainToken(node), &.{ .identifier, .colon })))
        return s.returnArm(body, result, node, depth);
    return s.terminalStatements(block, node, body, result, depth);
}

fn terminalStatements(s: *Sema, block: Inst.Index, node: Ast.Node.Index, body: []const Inst.Index, result: Program.Result, depth: u32) !void {
    // Explicit exits carry their own cleanup lists. A final if can terminate
    // both paths even when AstGen appends a synthetic break to the arm.
    const outer = s.exit_defers;
    const errors = s.error_defers;
    defer {
        s.exit_defers = outer;
        s.error_defers = errors;
    }
    s.exit_defers = &.{};
    s.error_defers = null;
    if (try s.statementArm(block, node, body, result, depth, null) != null) return error.UnsupportedBody;
}

fn returnArm(s: *Sema, body: []const Inst.Index, result: Program.Result, node: Ast.Node.Index, depth: u32) !void {
    const p = &s.file.program;
    const last = body[body.len - 1];
    if (p.tag(last) == .compile_error) return s.endCompileError(last);
    if (switch_cases.directExit(p.zir, body, .@"unreachable") != null) return s.endTrap();
    if (p.tree.nodeTag(node) == .@"return") {
        if (p.tag(last) == .ret_err_value) return s.returnError(last, result);
        if (p.tag(last) != .ret_node) return error.UnsupportedExpression;
        const value = p.tree.nodeData(node).opt_node.unwrap() orelse return error.TypeMismatch;
        return s.returnExpr(p.data(last).un_node.operand, result, value, depth);
    }
    // AstGen materializes the function return coercion on each branch.
    // returnExpr needs the unwrapped operand before it packs the result.
    var ref = try p.result(body);
    if (result.slicePayload() != null or result == .single or result == .descriptor_ptr or result == .optional_single or result == .optional_many or result == .wide or result.fallible() or (result == .scalar and result.scalar == .optional)) {
        if (ref.toIndex()) |i| if (p.tag(i) == .as_node) {
            const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
            if (cast.dest_type.toIndex()) |dest| {
                if (p.tag(dest) == .ret_type) ref = cast.operand;
            }
        };
    }
    const pending = s.early_returns.items.len;
    try s.returnExpr(ref, result, node, depth);
    try s.joinReturns(pending);
}

fn switchExit(s: *Sema, block: Inst.Index, arm: switch_cases.Arm, result: Program.Result, node: Ast.Node.Index, depth: u32, tail: ?Inst.Index) !void {
    const p = &s.file.program;
    if (arm.terminal_statements) {
        const target = try switch_cases.statement(arm.index, p.tree, node);
        return s.terminalStatements(block, target, arm.body, result, depth);
    }
    const ret = tail orelse {
        const last = arm.body[arm.body.len - 1];
        const outer = s.exit_defers;
        const errors = s.error_defers;
        defer {
            s.exit_defers = outer;
            s.error_defers = errors;
        }
        // Explicit returns carry their own cleanups. A value breaking to
        // the catch inherits the enclosing return's success/error paths.
        if ((p.tag(block) == .switch_block_err_union or arm.forwarded_error != null) and p.tag(last) != .@"break") {
            s.exit_defers = cleanups.firstRun(p.zir, arm.body);
            s.error_defers = null;
            if (p.tag(last) == .condbr) {
                if (arm.forwarded_error == null) return s.lowerReturn(last, result);
                s.error_defers = (try cleanups.conditionalReturn(p.zir, last)).failure;
            }
        }
        if (arm.forwarded_error) |name| return s.returnNamedError(name, result, p.tree.nodeToSpan(node));
        if (p.tag(last) == .ret_err_value) return s.returnError(last, result);
        const target = if (p.tag(last) == .ret_node) p.data(last).un_node.src_node.toAbsolute(s.baseline) else node;
        return s.returnArm(arm.body, result, target, depth + 1);
    };
    // A simple trailing return can close each live edge, including a prong
    // with an inline early return. No statement runs twice on any path.
    const target = try switch_cases.statement(arm.index, p.tree, node);
    _ = try s.statementArm(block, target, arm.body, result, depth, ret);
}

fn returnSwitch(s: *Sema, i: Inst.Index, key: Operand, sw: switch_cases.Switch, result: Program.Result, node: Ast.Node.Index, depth: u32, tail: ?Inst.Index) !void {
    const p = &s.file.program;
    if (try s.selectedCase(key, sw)) |arm| return s.switchExit(i, arm, result, node, depth, tail);
    s.runtime_depth += 1;
    defer s.runtime_depth -= 1;
    const pending = s.early_returns.items.len;
    var cases = sw.cases;
    var fallback = sw.fallback;
    // An inline join needs a value on its fallthrough edge. Share
    // trailing traps and put the last value after the trap instead.
    const trap_default = s.inline_depth != 0 and switch_cases.directExit(p.zir, fallback.body, .@"unreachable") != null;
    if (trap_default) {
        while (cases.len != 0 and switch_cases.directExit(p.zir, cases[cases.len - 1].arm.body, .@"unreachable") != null)
            cases = cases[0 .. cases.len - 1];
    }
    for (cases, 0..) |case, index| {
        const split = try s.switchBranch(key.value, case.ranges);
        if (trap_default and index + 1 == cases.len) {
            s.invertBranch(split);
            try s.endTrap();
            fallback = case.arm;
        } else try s.switchExit(i, case.arm, result, node, depth, tail);
        try s.afterGuard(split);
    }
    try s.switchExit(i, fallback, result, node, depth, tail);
    return s.joinReturns(pending);
}

fn returnExpr(s: *Sema, ref: Inst.Ref, result: Program.Result, expr: Ast.Node.Index, depth: u32) anyerror!void {
    if (depth >= 64) return error.ExpressionTooDeep;
    const p = &s.file.program;
    const node = ungroup(p.tree, expr);
    if (ref.toIndex()) |i| {
        if (result.fallible() and try s.returnCapture(i, result, depth)) return;
        if (!s.locals.contains(ref)) {
            if (p.tag(i) == .error_value) return s.returnError(i, result);
            if (isCapture(p.tree, node)) {
                if (try s.capturedCatch(node, ref, result, depth, .returned)) return;
            }
            if (p.tag(i) == .int_cast) {
                const operand = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data.rhs;
                if (s.returnGuard(operand)) |block| if (try s.guardPayload(block, result, depth)) return;
            }
            if (p.tag(i) == .switch_block and (result == .wide or result == .error_wide or result == .error_scalar or (result == .scalar and hasTrapProng(p.tree, node)))) {
                if (try s.typeSwitch(i)) |sel| {
                    defer s.endSelection(i, sel);
                    _ = try sel.expression(p.zir, i);
                    return s.returnArm(sel.body, result, node, depth + 1);
                }
                // Errors and traps need no scalar peer type. Return from
                // each prong, joining only the packed results when inlined.
                const key, const sw = try s.decodeSwitch(i, depth, .expression);
                return s.returnSwitch(i, key, sw, result, node, depth, null);
            }
            if (isTry(p.tree, node)) {
                if (result == .error_void or result == .plain_void) {
                    if (try s.lowerTry(node, i, result, .statement)) return;
                    return s.endReturn(try s.coerce(.{ .literal = 0 }, byte));
                }
                if (try s.lowerTry(node, i, result, .payload)) return;
            } else if (result.hasErrorPayload() and (error_flow.isCall(p.tag(i)) or p.tag(i) == .block_comptime)) {
                const returned = if (p.tag(i) == .block_comptime) try s.comptimeResult(i) else try s.callResult(i, depth, .{
                    .payload = s.return_ptr,
                    .names = s.error_names,
                    .dest = result.errors(),
                    .record = result.recordPayload(),
                });
                if (returned == .literal) {
                    try s.bindConst(ref, numberLocal(returned.literal));
                    return s.returnExpr(ref, result, node, depth + 1);
                }
                if (returned != .emitted) return error.TypeMismatch;
                const call = returned.emitted;
                if (call.ty.fallible()) {
                    if (std.meta.activeTag(result) != std.meta.activeTag(call.ty)) return error.TypeMismatch;
                    if (result == .error_record) {
                        if (!call.ty.error_record.payload.sameType(result.error_record.payload)) return error.TypeMismatch;
                        if (call.recordValue().borrows_local) return error.UnsupportedBody;
                    } else if (result == .error_tagged) {
                        if (call.ty.error_tagged.payload != result.error_tagged.payload) return error.TypeMismatch;
                        if (call.borrows_local and result.error_tagged.payload.has_slice) return error.UnsupportedBody;
                    } else if (result == .error_single) {
                        const src = call.ty.error_single.payload;
                        const dest = result.error_single.payload;
                        if (src.child != dest.child or src.array_len != dest.array_len or (dest.writable and !src.writable)) return error.TypeMismatch;
                        if (call.borrows_local) return error.UnsupportedBody;
                    } else if (result == .error_slice) {
                        if (call.ty.error_slice.optional != result.error_slice.optional) return error.TypeMismatch;
                        const src = call.ty.error_slice.payload;
                        const dest = result.error_slice.payload;
                        if (src.passing.isMany() != dest.passing.isMany() or (src.passing.isC() and !dest.passing.isC())) return error.TypeMismatch;
                        try checkAlignment(dest.elem, src.alignment, dest.alignment);
                        try checkSlice(src.elem, src.passing.isMutableSlice() or src.passing.isMutableMany(), dest.elem, dest.passing.isMutableSlice() or dest.passing.isMutableMany());
                        if (dest.passing.terminated() and !src.passing.terminated()) return error.TypeMismatch;
                        if (call.borrows_local) return error.UnsupportedBody;
                    } else if (result == .error_wide) {
                        if (call.ty.error_wide.payload != result.error_wide.payload) return error.TypeMismatch;
                    } else if (!std.meta.eql(call.ty.error_scalar.payload, result.error_scalar.payload)) return error.TypeMismatch;
                    try s.checkPropagation(result, call, node);
                    return s.returnFallibleCall(call, result);
                }
                if (result == .error_record) {
                    if (call.ty != .record) return error.TypeMismatch;
                    try s.bindConst(ref, .{ .record = call.recordValue() });
                } else if (result == .error_single) {
                    if (call.ty != .single) return error.TypeMismatch;
                    try s.bindConst(ref, try s.singleResult(ref, call));
                } else if (result == .error_slice) {
                    if (call.ty != .slice and !(result.error_slice.optional and call.ty == .optional_slice)) return error.TypeMismatch;
                    try s.bindConst(ref, try s.sliceResult(ref, call));
                } else if (result == .error_wide and call.ty == .wide) {
                    try s.bindConst(ref, try s.wideResult(call));
                } else {
                    if (call.ty != .scalar) return error.TypeMismatch;
                    try s.locals.put(s.arena, ref, .typed(call.ty.scalar, call.value));
                }
            }
        }
        if (p.tag(i) == .block and !s.locals.contains(ref)) {
            var buf: [2]Ast.Node.Index = undefined;
            if (p.tree.blockStatements(&buf, node)) |stmts| {
                const inner = p.blockBody(i);
                if (stmts.len == 0 or p.tree.nodeTag(stmts[stmts.len - 1]) != .@"break" or inner.len == 0 or try p.breakTarget(inner[inner.len - 1]) != i) return error.UnsupportedBody;
                const value = p.tree.nodeData(stmts[stmts.len - 1]).opt_token_and_opt_node[1].unwrap() orelse return error.UnsupportedBody;
                if (try s.statementsBeforeReturn(stmts[0 .. stmts.len - 1], inner, result, depth + 1, null)) return;
                return s.returnArm(inner, result, value, depth + 1);
            }
            const cond = try p.conditional(i);
            const arms = p.tree.fullIf(node);
            const yes_node = if (arms) |a| a.ast.then_expr else node;
            const no_node = if (arms) |a|
                a.ast.else_expr.unwrap() orelse node
            else if (p.tree.nodeTag(node) == .@"orelse" or p.tree.nodeTag(node) == .@"catch")
                p.tree.nodeData(node).node_and_node[1]
            else
                node;
            const split = try s.valueBranch(i, cond.condition, cond.yes, depth);
            try split.bindSuccess(s);
            switch (split.edge) {
                .known => |yes| return s.conditionalReturnArm(i, if (yes) cond.yes else cond.no, result, if (yes) yes_node else no_node, depth + 1),
                .runtime => |index| {
                    try s.conditionalReturnArm(i, cond.yes, result, yes_node, depth + 1);
                    const yes = if (s.inline_result) |value| try s.endArm(value) else null;
                    s.inline_result = null;
                    try s.beginElse(index);
                    try s.conditionalReturnArm(i, cond.no, result, no_node, depth + 1);
                    if (yes) |arm| {
                        const no = s.inline_result orelse return error.UnsupportedBody;
                        s.inline_result = try s.merge(index, arm, try s.endArm(no), result.storage());
                    }
                    return;
                },
            }
        }
    }
    errdefer s.conversionFailure(s.file, node);
    if (result == .error_void or result == .plain_void) {
        if (ref != .void_value) {
            const call = ref.toIndex() orelse return error.TypeMismatch;
            const value = if (p.tag(call) == .block_comptime)
                try s.comptimeResult(call)
            else if (error_flow.isCall(p.tag(call)))
                try s.callResult(call, depth, .{ .names = s.error_names, .dest = result.errors() })
            else
                return error.TypeMismatch;
            if (value != .emitted) return error.TypeMismatch;
            const returned = value.emitted;
            if (returned.ty == .error_void and result == .error_void) {
                try s.checkPropagation(result, returned, node);
                return s.returnFallibleCall(returned, result);
            }
            if (returned.ty != .plain_void) return error.TypeMismatch;
        }
        return s.endReturn(try s.coerce(.{ .literal = 0 }, result.storage().integer()));
    }
    if (s.return_enum) |ty| {
        if (ref.toIndex()) |i| if (p.tag(i) == .switch_block and !s.locals.contains(ref)) {
            const key, const sw = try s.decodeSwitch(i, depth, .expression);
            const tag = try s.switchValue(key, sw, depth, .{ .enum_type = ty });
            return s.endReturn(tag.integer.value.ref);
        };
        const value = try s.infer(ref, depth + 1, null);
        if (result.scalar == .optional) {
            const opt = try s.optionalEnum(node, ty, if (value == .null_value) null else value);
            return s.endReturn(opt.optional_enum.ref);
        }
        return s.endReturn((try s.enumValue(node, ty, value)).enum_value.ref);
    }
    if (result == .descriptor_ptr) {
        const value = try s.infer(ref, depth + 1, null);
        if (value != .descriptor) return error.TypeMismatch;
        const slot = value.descriptor;
        if (!slot.writable or !std.meta.eql(slot.child, result.descriptor_ptr)) return error.TypeMismatch;
        if (slot.local_storage) return error.UnsupportedBody;
        return s.endReturn(slot.ptr);
    }
    if (result.singlePayload()) |single| {
        const address = if (single.array_len) |len| blk: {
            const seq = try s.sequenceArgument(ref, .{ .scalar = .{ .integer = single.child } }, if (single.writable) .mutable_array else .const_array, depth + 1);
            if (s.knownInt(.typed(usize_type, seq.len)) != len) return error.TypeMismatch;
            if (seq.local_storage) return error.UnsupportedBody;
            break :blk seq.ptr;
        } else blk: {
            const value = try s.infer(ref, depth + 1, null);
            if (value != .pointer) return error.TypeMismatch;
            const ptr = try value.pointer.coerceTo(single.child, single.writable);
            if (ptr.local_storage) return error.UnsupportedBody;
            break :blk ptr.ptr;
        };
        if (result == .single) return s.endReturn(address);
        _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = s.return_ptr.?, .offset = 0, .value = address } } });
        return s.endReturn(try s.coerce(.{ .literal = 0 }, byte));
    }
    if (result == .optional_single) {
        const ptr = try s.optionalSingleValue(result.optional_single, ref, depth);
        if (ptr.local_storage) return error.UnsupportedBody;
        if (ptr.present) |tag| _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = s.return_ptr.?, .offset = 0, .value = tag } } });
        return s.endReturn(ptr.ptr);
    }
    if (result == .optional_many) {
        if (ref == .null_value) return s.endReturn(try s.coerce(.{ .literal = 0 }, usize_type));
        const value = try s.infer(ref, depth + 1, null);
        const ptr = switch (value) {
            .slice_ptr, .optional_many => |ptr| ptr,
            else => return error.TypeMismatch,
        };
        if (!ptr.elem.same(.{ .scalar = .{ .integer = byte } }) or (result.optional_many.isMutableMany() and !ptr.writable)) return error.TypeMismatch;
        if (ptr.local_storage) return error.UnsupportedBody;
        return s.endReturn(ptr.ptr);
    }
    if (result.slicePayload()) |slice| {
        if (slice.passing.isMany()) {
            const ptr = (try s.manyArgument(ref, slice.elem, slice.passing, slice.alignment, depth + 1)).slice_ptr;
            if (ptr.local_storage) return error.UnsupportedBody;
            if (result == .slice) return s.endReturn(ptr.ptr);
            _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = s.return_ptr.?, .offset = 0, .value = ptr.ptr } } });
            return s.endReturn(try s.coerce(.{ .literal = 0 }, byte));
        }
        const seq = if (result.hasOptionalSlice())
            try s.optionalSliceValue(slice, ref, depth + 1)
        else
            try s.sequenceAs(ref, slice.elem, slice.passing, slice.alignment, depth + 1);
        if (seq.local_storage) return error.UnsupportedBody;
        if (result == .error_slice) {
            try s.storePair(s.return_ptr.?, 0, seq.ptr, seq.len);
            return s.endReturn(try s.coerce(.{ .literal = 0 }, byte));
        }
        _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = s.return_ptr.?, .offset = 0, .value = seq.len } } });
        return s.endReturn(seq.ptr);
    }
    if (result == .error_wide) {
        const value = try s.wideOperand(try s.infer(ref, depth + 1, null), result.error_wide.payload);
        try s.storePair(s.return_ptr.?, 0, value.lo, value.hi);
        return s.endReturn(try s.coerce(.{ .literal = 0 }, byte));
    }
    if (result == .wide) {
        const value = try s.wideOperand(try s.infer(ref, depth + 1, null), result.wide);
        _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = s.return_ptr.?, .offset = 0, .value = value.hi } } });
        return s.endReturn(value.lo);
    }
    if (result == .array) {
        try s.copyArray(s.return_ptr.?, .{ .scalar = result.array.elem }, result.array.len, ref, depth + 1);
        return s.endReturn(s.return_ptr.?);
    }
    if (result == .error_tagged) {
        if (try s.initVariant(s.return_ptr.?, 0, result.error_tagged.payload, ref, null, depth)) return error.UnsupportedBody;
        return s.endReturn(try s.coerce(.{ .literal = 0 }, byte));
    }
    if (result.recordPayload()) |ty| {
        if (result == .optional_record and ref == .null_value) return s.endReturn(try s.coerce(.{ .literal = 0 }, usize_type));
        const record = try s.recordOperand(ref, ty, depth + 1);
        if (record.borrows_local) return error.UnsupportedBody;
        const dest = s.return_ptr.?;
        try s.copyRecordFields(dest, record);
        return s.endReturn(if (result == .error_record) try s.coerce(.{ .literal = 0 }, byte) else dest);
    }
    if (result.wideOptional()) {
        const opt = try s.wideOptionalValue(result.scalar.optional, ref, depth);
        _ = try s.add(.{ .width = .byte, .kind = .{ .store = .{ .ptr = s.return_ptr.?, .offset = 0, .value = opt.status.? } } });
        return s.endReturn(opt.ref);
    }
    if (result == .scalar) return s.endReturn(try s.scalarValue(result.scalar, ref, depth));
    const value = try s.scalarValue(result.error_scalar.payload, ref, depth);
    if (s.return_ptr) |ptr| {
        _ = try s.add(.{ .width = .qword, .kind = .{ .store = .{ .ptr = ptr, .offset = 0, .value = value } } });
        return s.endReturn(try s.coerce(.{ .literal = 0 }, byte));
    }
    try s.endReturn(try s.packPayload(value));
}

fn hasTrapProng(tree: Ast, node: Ast.Node.Index) bool {
    const sw = tree.fullSwitch(node) orelse return false;
    for (sw.ast.cases) |case| {
        if (tree.nodeTag(tree.fullSwitchCase(case).?.ast.target_expr) == .unreachable_literal) return true;
    }
    return false;
}

fn beginElse(s: *Sema, index: ir.Ref) !void {
    s.blocks.items[index].exit.branch.no = std.math.cast(ir.Ref, s.blocks.items.len) orelse return error.FunctionTooLarge;
}

const Edge = union(enum) { known: bool, runtime: ir.Ref };

fn boolValue(s: *Sema, condition: Inst.Ref, depth: u32) anyerror!ir.Ref {
    if (depth >= 64) return error.ExpressionTooDeep;
    if (try s.findLocal(condition)) |local| return if (local == .boolean) local.boolean else error.UnsupportedCondition;
    if (condition.toIndex()) |i| switch (s.file.program.tag(i)) {
        .reduce, .@"try", .call, .field_call, .builtin_call, .elem_ptr_load, .field_ptr_named_load, .block, .loop, .switch_block, .block_comptime, .load, .optional_payload_safe, .optional_payload_unsafe => {
            const previous = s.comptime_argument;
            defer s.comptime_argument = previous;
            if (s.folded_return != null and error_flow.isCall(s.file.program.tag(i))) s.comptime_argument = true;
            const local = try s.infer(condition, depth, null);
            if (local == .boolean) return local.boolean;
            s.rejected = .{ .ref = condition, .value = local };
            return error.UnsupportedCondition;
        },
        else => {},
    };
    return s.edgeValue(try s.branch(condition, depth));
}

fn edgeValue(s: *Sema, edge: Edge) !ir.Ref {
    if (edge == .known) return s.coerce(.{ .literal = @intFromBool(edge.known) }, byte);
    const yes = try s.endArm(try s.coerce(.{ .literal = 1 }, byte));
    try s.beginElse(edge.runtime);
    const no = try s.endArm(try s.coerce(.{ .literal = 0 }, byte));
    return s.merge(edge.runtime, yes, no, .byte);
}

fn targetCpu(s: *Sema, operand: Inst.Ref, use: enum { value, receiver }) !bool {
    const p = &s.file.program;
    const i = operand.toIndex() orelse return false;
    if (use == .value and (p.tag(i) == .field_ptr or p.tag(i) == .decl_ref or p.tag(i) == .ref)) return false;
    const ref = if (p.tag(i) == .ref) p.data(i).un_tok.operand else operand;
    if (try s.findLocal(ref)) |local| return local == .target_cpu;
    var buffer: [Program.alias_limit]usize = undefined;
    var aliases: std.ArrayList(usize) = .initBuffer(&buffer);
    const start = p.cpuNamespace(ref, &aliases) orelse return false;
    if (start == .decl) try s.reads.append(s.arena, .{ .owner = "", .name = start.decl, .fact = .builtin });
    for (aliases.items) |index| try s.reads.append(s.arena, .declSource(p, index));
    return true;
}

fn cpuLiteral(p: *const Program, ref: Inst.Ref) ![]const u8 {
    const i = ref.toIndex() orelse return error.UnsupportedExpression;
    if (p.tag(i) != .decl_literal) return error.UnsupportedExpression;
    const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
    return p.zir.nullTerminatedString(field.field_name_start);
}

fn targetArch(s: *Sema, ref: Inst.Ref) !bool {
    const p = &s.file.program;
    const i = ref.toIndex() orelse return false;
    if (p.tag(i) != .field_ptr and p.tag(i) != .field_ptr_load) return false;
    const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
    return std.mem.eql(u8, p.zir.nullTerminatedString(field.field_name_start), "arch") and try s.targetCpu(field.lhs, .receiver);
}

fn cpuCondition(s: *Sema, i: Inst.Index) !?bool {
    const p = &s.file.program;
    if (backend.query(&p.zir, i)) |q| {
        if (q.kind == .flag or !try s.targetArch(q.subject)) return null;
        return q.cpuArch();
    }
    if (p.tag(i) != .field_call) return null;
    const call = p.zir.extraData(Inst.FieldCall, p.data(i).pl_node.payload_index);
    if (call.data.flags.args_len != 2) return null;
    const method = p.zir.nullTerminatedString(call.data.field_name_start);
    const all = std.mem.eql(u8, method, "hasAll");
    const single = std.mem.eql(u8, method, "has");
    if (!single and !all and !std.mem.eql(u8, method, "hasAny")) return null;
    if (!try s.targetCpu(call.data.obj_ptr, .receiver)) return null;
    var buf: [Program.max_parameters]Inst.Ref = undefined;
    const args = try p.arguments(call.end, 2, &buf);
    if (!std.mem.eql(u8, try cpuLiteral(p, args[0]), "x86")) return error.UnsupportedExpression;
    const cpu = s.files.cpu.toCpu(.x86_64);
    if (single) {
        const present = try backend.x86Feature(&cpu, try cpuLiteral(p, args[1]));
        return present;
    }
    const list = args[1].toIndex() orelse return error.UnsupportedExpression;
    if (p.tag(list) != .array_init_ref) return error.UnsupportedExpression;
    const array = try aggregate.arrayInit(&p.zir, list);
    if (p.tag(array.ty.toIndex() orelse return error.UnsupportedExpression) != .validate_array_init_ref_ty) return error.UnsupportedExpression;
    // Check every member even after the reduction is decided.
    var result = all;
    for (array.operands) |item| {
        const enabled = try backend.x86Feature(&cpu, try cpuLiteral(p, item));
        if (enabled != all) result = !all;
    }
    return result;
}

fn platformCondition(s: *Sema, i: Inst.Index) !?bool {
    const p = &s.file.program;
    var buffer: [Program.alias_limit]usize = undefined;
    var aliases: std.ArrayList(usize) = .initBuffer(&buffer);
    const comparison = s.files.platformComparison(p, i, &aliases) orelse return s.cpuCondition(i);
    for (aliases.items) |index| try s.reads.append(s.arena, .declSource(p, index));
    if (comparison.namespace == .decl) {
        try s.reads.append(s.arena, .{ .owner = "", .name = comparison.namespace.decl, .fact = .builtin });
    }
    return comparison.resolve(.builtin);
}

fn invertBranch(s: *Sema, split: ir.Ref) void {
    const op = &s.blocks.items[split].exit.branch.op;
    op.* = switch (op.*) {
        .lt => .gte,
        .lte => .gt,
        .eq => .neq,
        .neq => .eq,
        .gt => .lte,
        .gte => .lt,
    };
}

fn conditionBranch(s: *Sema, owner: Inst.Index, ref: Inst.Ref, depth: u32) !Edge {
    return s.branch(ref, depth) catch |err| return s.conditionFailure(owner, ref, .first, err);
}

fn conditionValue(s: *Sema, owner: Inst.Index, ref: Inst.Ref, depth: u32) !ir.Ref {
    return s.boolValue(ref, depth) catch |err| return s.conditionFailure(owner, ref, .last, err);
}

// A parameter or alias can share a ZIR ref with many uses. Locate the
// operand through the expression that required a bool, not its definition.
fn conditionFailure(s: *Sema, owner: Inst.Index, ref: Inst.Ref, part: enum { first, last }, err: anyerror) anyerror {
    if (s.diagnostic != null or (err != error.UnsupportedCondition and err != error.TypeMismatch)) return err;
    const reason = s.scalarMismatch(.boolean, ref) orelse return err;
    const p = &s.file.program;
    const offset = switch (p.tag(owner)) {
        .ensure_result_used, .bool_not, .set_runtime_safety => p.data(owner).un_node.src_node,
        else => p.data(owner).pl_node.src_node,
    };
    const node = offset.toAbsolute(s.baseline);
    const expr = switch (p.tree.nodeTag(node)) {
        .builtin_call_two, .builtin_call_two_comma => p.tree.nodeData(node).opt_node_and_opt_node[0].unwrap().?,
        .bool_not => p.tree.nodeData(node).node,
        .bool_and, .bool_or => blk: {
            const lhs, const rhs = p.tree.nodeData(node).node_and_node;
            break :blk if (part == .first) lhs else rhs;
        },
        else => if (p.tree.fullIf(node)) |stmt| stmt.ast.cond_expr else if (p.tree.fullWhile(node)) |loop| loop.ast.cond_expr else return err,
    };
    s.report(s.file, p.tree.nodeToSpan(expr), reason);
    return err;
}

// Seal the current block. The false edge follows the entire true subtree.
fn branch(s: *Sema, condition: Inst.Ref, depth: u32) anyerror!Edge {
    if (depth >= 64) return error.ExpressionTooDeep;
    if (condition == .bool_true or condition == .bool_false) return .{ .known = condition == .bool_true };
    if (try s.findLocal(condition)) |local| {
        if (local != .boolean) return error.UnsupportedCondition;
        return s.compare(.neq, local.boolean, try s.coerce(.{ .literal = 0 }, byte), byte);
    }
    const p = &s.file.program;
    const cmp = condition.toIndex() orelse return error.UnsupportedCondition;
    errdefer s.expressionFailure(s.file, s.baseline, condition);
    const op: std.math.CompareOperator = switch (p.tag(cmp)) {
        .compile_error => return s.compileError(cmp),
        .is_non_null => {
            const ref = p.data(cmp).un_node.operand;
            if (ref == .null_value) return .{ .known = false };
            const value = try s.infer(ref, depth + 1, null);
            if (value == .optional_bytes) return .{ .known = value.optional_bytes != null };
            // The payload instruction shares this operand. Never repeat a call.
            try s.locals.put(s.arena, ref, value);
            return s.optionalCompare(.neq, value);
        },
        .extended => {
            if (p.data(cmp).extended.opcode != .in_comptime) return error.UnsupportedCondition;
            // Comptime.evaluate holds depth above zero for the whole graph,
            // including ordinary calls reached from the wrapper.
            return .{ .known = s.comptime_argument or s.evaluation.depth != 0 };
        },
        .decl_val, .field_ptr_load => {
            const local = if (p.tag(cmp) == .decl_val) try s.rootLocal(cmp) else try s.fieldLocal(cmp, depth);
            if (local != .boolean) {
                s.rejected = .{ .ref = condition, .value = local };
                s.reason = .constant_type_mismatch;
                return error.TypeMismatch;
            }
            return s.compare(.neq, local.boolean, try s.coerce(.{ .literal = 0 }, byte), byte);
        },
        .@"try", .reduce, .call, .field_call, .builtin_call, .elem_ptr_load, .field_ptr_named_load, .block, .loop, .switch_block, .block_comptime, .load, .optional_payload_safe, .optional_payload_unsafe => return s.compare(.neq, try s.boolValue(condition, depth), try s.coerce(.{ .literal = 0 }, byte), byte),
        .as_node => {
            const cast = p.zir.extraData(Inst.As, p.data(cmp).pl_node.payload_index).data;
            // AstGen wraps arms of a generic boolean return in @as(ret_type, ...).
            const target = try s.boundType(cast.dest_type);
            if (target != .ref) return error.TypeMismatch;
            const dest = target.ref;
            if (!s.boolType(dest) and p.tag(dest.toIndex() orelse return error.UnsupportedCondition) != .ret_type) return error.UnsupportedCondition;
            return s.branch(cast.operand, depth + 1);
        },
        .bool_not => {
            const edge = try s.conditionBranch(cmp, p.data(cmp).un_node.operand, depth + 1);
            if (edge == .known) return .{ .known = !edge.known };
            s.invertBranch(edge.runtime);
            return edge;
        },
        .bool_br_and, .bool_br_or => |tag| {
            const b = p.zir.extraData(Inst.BoolBr, p.data(cmp).pl_node.payload_index);
            const lhs = try s.conditionBranch(cmp, b.data.lhs, depth + 1);
            const is_and = tag == .bool_br_and;
            if (lhs == .known and lhs.known != is_and) return lhs;
            const body = p.zir.bodySlice(b.end, b.data.body_len);
            if (try s.errorArm(lhs, body, is_and)) return .{ .known = !is_and };
            const rhs = try p.result(body);
            if (lhs == .known) return s.branch(rhs, depth + 1) catch |err| return s.conditionFailure(cmp, rhs, .last, err);
            // Lower the right operand first so we know whether its inline
            // returns need to carry a status across the short-circuit join.
            if (!is_and) s.invertBranch(lhs.runtime);
            const pending = s.early_returns.items.len;
            const right_value = try s.conditionValue(cmp, rhs, depth + 1);
            const guarded = s.early_returns.items.len != pending;
            if (guarded) {
                s.inline_result = try s.packPayload(right_value);
                try s.joinReturns(pending);
            }
            const yes = try s.endArm(s.inline_result orelse right_value);
            s.inline_result = null;
            try s.beginElse(lhs.runtime);
            const short = try s.coerce(.{ .literal = @intFromBool(!is_and) }, byte);
            const no = try s.endArm(if (guarded) try s.packPayload(short) else short);
            var value = try s.merge(lhs.runtime, yes, no, if (guarded) .qword else .byte);
            if (guarded) {
                const status = try s.intCast(.typed(ir.Width.qword.integer(), value), byte, false);
                const failed = try s.compare(.neq, status, try s.coerce(.{ .literal = 0 }, byte), byte);
                try s.endReturn(try s.coerce(.typed(byte, status), s.body_result.?.storage().integer()));
                try s.afterGuard(failed.runtime);
                value = try s.unpackPayload(value, .byte);
            } else {
                // Both paths of `x and false` or `x or true` agree. Keep the
                // conditional effects, but don't analyze an impossible arm.
                const right = s.values.items[right_value].kind;
                if (right == .constant and right.constant == @intFromBool(!is_and)) return .{ .known = !is_and };
            }
            return s.compare(.neq, value, try s.coerce(.{ .literal = 0 }, byte), byte);
        },
        .has_decl => {
            const args = try p.hasDeclArgs(cmp);
            var fields: [names.max_fields][]const u8 = undefined;
            var target = try names.read(&p.zir, args.owner, null, &fields);
            target.fields = try s.arena.dupe([]const u8, target.fields);
            var origin: Files.Origin = .empty;
            const present = s.observeImport(target, s.next_order, .{ .has_decl = args.name }, &origin) catch |err| switch (err) {
                error.PrivateFunction, error.UnknownFunction, error.UnknownNamespace, error.ExpectedNamespace, error.NameTooDeep => |failure| {
                    var buf: [2]Ast.Node.Index = undefined;
                    const node = p.data(cmp).pl_node.src_node.toAbsolute(s.baseline);
                    return s.pathFailure(failure, s.file, p.tree.builtinCallParams(&buf, node).?[0], origin);
                },
                else => return err,
            };
            s.next_order += 1;
            return .{ .known = present };
        },
        else => |tag| Program.comparisonOp(tag) orelse return error.UnsupportedCondition,
    };
    return switch (try s.lowerComparison(cmp, op, depth)) {
        .scalar => |edge| edge,
        .mask => error.UnsupportedCondition,
    };
}

const Comparison = union(enum) { scalar: Edge, mask: ir.Ref };

fn lowerComparison(s: *Sema, cmp: Inst.Index, op: std.math.CompareOperator, depth: u32) !Comparison {
    const p = &s.file.program;
    if (try s.platformCondition(cmp)) |yes| return .{ .scalar = .{ .known = yes } };
    const bin = p.zir.extraData(Inst.Bin, p.data(cmp).pl_node.payload_index).data;
    if ((op == .eq or op == .neq) and (bin.lhs == .null_value or bin.rhs == .null_value)) {
        const value = try s.infer(if (bin.lhs == .null_value) bin.rhs else bin.lhs, depth + 1, null);
        if (value == .optional_bytes) return .{ .scalar = .{ .known = (value.optional_bytes == null) == (op == .eq) } };
        return .{ .scalar = try s.optionalCompare(op, value) };
    }
    if (op == .eq or op == .neq) {
        if (try s.tryImport(bin.lhs, bin.rhs)) |equal| return .{ .scalar = .{ .known = equal == (op == .eq) } };
    }
    const left = try s.packedOperand(bin.lhs, depth + 1);
    const right = try s.packedOperand(bin.rhs, depth + 1);
    if ((op == .eq or op == .neq) and left == .byte_vector and right == .byte_vector) {
        const width = left.byte_vector.mask_width;
        if (!s.matchesVector(right, width, left.byte_vector.lane)) return error.TypeMismatch;
        const equal = try s.add(.{ .width = width, .kind = .{ .eq_bytes = .{ .lhs = left.byte_vector.operand, .rhs = right.byte_vector.operand } } });
        if (op == .eq) return .{ .mask = equal };
        const inverted = try s.binary(.xor, width.integer(), .typed(width.integer(), equal), .{ .literal = width.mask() });
        return .{ .mask = inverted.value.ref };
    }
    return .{ .scalar = try s.scalarComparison(cmp, op, left, right) };
}

fn scalarComparison(s: *Sema, cmp: Inst.Index, op: std.math.CompareOperator, left: Local, right: Local) !Edge {
    if (left == .wide or right == .wide) {
        if (op != .eq and op != .neq) return error.UnsupportedExpression;
        const ty = if (left == .wide) left.wide.ty else right.wide.ty;
        const a = try s.wideOperand(left, ty);
        const b = try s.wideOperand(right, ty);
        const diff = try s.wordOp(.bit_or, try s.wordOp(.xor, a.lo, b.lo), try s.wordOp(.xor, a.hi, b.hi));
        return s.compare(op, diff, try s.add(try s.constant(0, usize_type)), usize_type);
    }
    if (left == .wide_int or right == .wide_int or left == .spill or right == .spill) {
        const a = try s.comptimeInteger(left);
        const b = try s.comptimeInteger(right);
        return .{ .known = a.order(b).compare(op) };
    }
    if ((op == .eq or op == .neq) and (left == .optional_single or right == .optional_single)) {
        const a = try OptionalSingle.fromLocal(left);
        const b = try OptionalSingle.fromLocal(right);
        if (!a.ty.child.same(b.ty.child) or a.ty.is_c or b.ty.is_c) return error.TypeMismatch;
        return s.compare(op, a.ptr, b.ptr, usize_type);
    }
    if (left == .slice_ptr or right == .slice_ptr) {
        if (left.isC() and right == .integer) return s.compare(op, left.slice_ptr.ptr, try s.cAddress(right.integer), usize_type);
        if (right.isC() and left == .integer) return s.compare(op, try s.cAddress(left.integer), right.slice_ptr.ptr, usize_type);
        if (op != .eq and op != .neq and !left.isC() and !right.isC()) return error.TypeMismatch;
        if (left != .slice_ptr or right != .slice_ptr or !left.slice_ptr.elem.same(right.slice_ptr.elem)) return error.TypeMismatch;
        return s.compare(op, left.slice_ptr.ptr, right.slice_ptr.ptr, usize_type);
    }
    if (op == .eq or op == .neq) {
        if (left == .optional_literal or right == .optional_literal) {
            const opt = if (left == .optional_literal) left else right;
            const peer = if (left == .optional_literal) right else left;
            const other = switch (peer) {
                .optional_literal => |n| n,
                .integer => |n| if (n == .literal) n.literal else return error.TypeMismatch,
                else => return error.TypeMismatch,
            };
            return .{ .known = (opt.optional_literal == other) == (op == .eq) };
        }
        if (left == .struct_type or right == .struct_type) return error.UnsupportedExpression;
        if (left == .record_type and right == .record_type) return .{ .known = std.mem.eql(u8, left.record_type.symbol, right.record_type.symbol) == (op == .eq) };
        if (left == .type_value and right == .type_value) return .{ .known = std.meta.eql(left.type_value, right.type_value) == (op == .eq) };
        if (left == .type_id or right == .type_id) return s.compare(op, try s.typeIdentity(left), try s.typeIdentity(right), usize_type);
        if (left == .enum_type and right == .enum_type) return .{ .known = (left.enum_type == right.enum_type) == (op == .eq) };
        if (left == .union_value or right == .union_value or left == .tagged_field or right == .tagged_field) {
            const value = if (left == .enum_literal) right else left;
            const other = if (left == .enum_literal) left else right;
            if (other != .enum_literal) return error.TypeMismatch;
            if (value == .union_value) {
                const index = value.union_value.fields.getIndex(other.enum_literal) orelse return error.MissingMember;
                return .{ .known = (value.union_value.active == index) == (op == .eq) };
            }
            const field = value.tagged_field;
            const index = try field.ty.index(other.enum_literal);
            if (frozenTag(value)) |active| return .{ .known = (active == index) == (op == .eq) };
            const tag = try s.add(.{ .width = .byte, .kind = .{ .load = .{ .ptr = field.ptr, .offset = field.offset + field.ty.tag_offset } } });
            return s.compare(op, tag, try s.coerce(.{ .literal = index }, byte), byte);
        }
        if (left == .enum_literal and right == .enum_literal) return .{ .known = std.mem.eql(u8, left.enum_literal, right.enum_literal) == (op == .eq) };
        if (left == .error_literal and right == .error_literal) return .{ .known = std.mem.eql(u8, left.error_literal, right.error_literal) == (op == .eq) };
        if (left == .error_identity or right == .error_identity) return s.compare(op, try s.errorIdentity(left), try s.errorIdentity(right), usize_type);
        if (left == .captured_error or right == .captured_error) {
            const capture = if (left == .captured_error) left.captured_error else right.captured_error;
            const literal = if (left == .captured_error) right else left;
            if (literal != .error_literal) return error.TypeMismatch;
            // Zero cannot match on the failure edge. An absent name still
            // requires both branches of a runtime comparison to type-check.
            const code = capture.names.lookup(literal.error_literal) orelse 0;
            return s.compare(op, capture.ref, try s.coerce(.{ .literal = code }, byte), byte);
        }
        inline for (.{ .type_info, .signedness, .pointer_size }) |kind| if (left == kind or right == kind) {
            const raw = @field(if (left == kind) left else right, @tagName(kind));
            const value = if (kind == .type_info) try typeId(raw.*) else raw;
            const other = if (left == kind) right else left;
            if (other != .enum_literal) return error.TypeMismatch;
            const tag = std.meta.stringToEnum(@TypeOf(value), other.enum_literal) orelse return error.TypeMismatch;
            return .{ .known = (value == tag) == (op == .eq) };
        };
        if (left == .boolean and right == .boolean) return s.compare(op, left.boolean, right.boolean, byte);
    }
    if (left == .enum_value or right == .enum_value) {
        if (op != .eq and op != .neq) {
            try s.enumDiagnostic(cmp, "ordering comparison not allowed for enum values", .{});
            return error.UnsupportedCondition;
        }
        const ty = if (left == .enum_value) left.enum_value.ty else right.enum_value.ty;
        const a = try s.enumValue(cmp, ty, left);
        const b = try s.enumValue(cmp, ty, right);
        return s.compare(op, a.enum_value.ref, b.enum_value.ref, ty.tag);
    }
    if (left == .optional or right == .optional or left == .pointer_alignment or right == .pointer_alignment) {
        if (op != .eq and op != .neq) return error.TypeMismatch;
        const payload: Program.Payload = if (left == .optional) left.optional.ty else if (right == .optional) right.optional.ty else .{ .integer = usize_type };
        if (payload == .float or payload.scalar().storage() == .qword) {
            const a = try s.splitOptionalOperand(payload, left);
            const b = try s.splitOptionalOperand(payload, right);
            // Null has a zero payload. Compare tags separately and use IEEE
            // equality even for packed f32: signed zeros agree, NaNs never do.
            const mismatch = if (payload == .float)
                try s.add(.{ .width = .byte, .kind = .{ .float_compare = .{ .op = .neq, .lhs = a.ref, .rhs = b.ref } } })
            else
                try s.edgeValue(try s.compare(.neq, a.ref, b.ref, payload.integer));
            const tags = try s.binary(.xor, byte, .typed(byte, a.status.?), .typed(byte, b.status.?));
            const different = try s.binary(.bit_or, byte, tags, .typed(byte, mismatch));
            return s.compare(op, different.value.ref, try s.coerce(.{ .literal = 0 }, byte), byte);
        }
        return s.compare(op, try s.optionalOperand(payload, left), try s.optionalOperand(payload, right), ir.Width.qword.integer());
    }
    if (s.floatPeer(left, right)) |width| {
        // Every integer compares like zero against either infinity or NaN.
        // Both operands have already been lowered, including their effects.
        if (left == .integer or right == .integer) {
            const input = s.values.items[if (left == .float) left.float else right.float];
            if (input.kind == .constant) {
                const x = ir.floatValue(width, input.kind.constant);
                if (!std.math.isFinite(x)) return .{ .known = std.math.compare(x, if (left == .float) op else op.reverse(), 0) };
            }
        }
        var l = try s.coerceFloat(left, width);
        var r = try s.coerceFloat(right, width);
        if (width == .word) {
            const a = s.values.items[l].kind;
            const b = s.values.items[r].kind;
            if (a == .constant and b == .constant) return .{ .known = ir.evalFloat(.word, op, a.constant, b.constant, true) != 0 };
            l = try s.coerceFloat(.{ .float = l }, .dword);
            r = try s.coerceFloat(.{ .float = r }, .dword);
        }
        // Invert the boolean, never the float predicate: !(NaN < x) is not NaN >= x.
        const result = try s.add(.{ .width = .byte, .kind = .{ .float_compare = .{ .op = op, .lhs = l, .rhs = r } } });
        return s.compare(.neq, result, try s.coerce(.{ .literal = 0 }, byte), byte);
    }
    if (left == .float_literal or right == .float_literal)
        return .{ .known = std.math.compare(try floatLiteral(left), op, try floatLiteral(right)) };
    if (left != .integer or right != .integer) return error.TypeMismatch;
    const lhs = left.integer;
    const rhs = right.integer;
    const ty = (commonType(lhs, rhs) catch blk: {
        // Unlike arithmetic, a mixed comparison can use a wider signed carrier.
        const both = s.extrema(lhs).inputs.hull(s.extrema(rhs).inputs);
        break :blk try both.comparisonType();
    }) orelse return .{ .known = std.math.compare(lhs.literal, op, rhs.literal) };
    // Every representable value orders like zero against an out-of-range literal.
    if (lhs == .literal and !ty.fits(lhs.literal)) return .{ .known = std.math.compare(lhs.literal, op, 0) };
    if (rhs == .literal and !ty.fits(rhs.literal)) return .{ .known = std.math.compare(0, op, rhs.literal) };
    return s.compare(op, try s.coerce(lhs, ty), try s.coerce(rhs, ty), ty);
}

fn optionalCompare(s: *Sema, op: std.math.CompareOperator, local: Local) !Edge {
    if (local == .null_value) return .{ .known = op == .eq };
    if (local == .sentinel_ptr) return .{ .known = local.sentinel_ptr == (op == .neq) };
    if (local == .pointer_alignment) return .{ .known = (local.pointer_alignment == null) == (op == .eq) };
    if (local == .optional_literal) return .{ .known = (local.optional_literal == null) == (op == .eq) };
    if (local == .optional_string) return s.compare(op, local.optional_string, try s.coerce(.{ .literal = 0 }, usize_type), usize_type);
    if (local == .optional_slice) return s.compare(op, local.optional_slice.ptr, try s.coerce(.{ .literal = 0 }, usize_type), usize_type);
    if (local == .optional_many) return s.compare(op, local.optional_many.ptr, try s.coerce(.{ .literal = 0 }, usize_type), usize_type);
    if (local.isC()) return s.compare(op, local.slice_ptr.ptr, try s.coerce(.{ .literal = 0 }, usize_type), usize_type);
    if (local == .optional_single) return s.compare(op, local.optional_single.present orelse local.optional_single.ptr, try s.coerce(.{ .literal = 0 }, usize_type), usize_type);
    if (local == .optional_record) return s.compare(op, local.optional_record.ptr, try s.coerce(.{ .literal = 0 }, usize_type), usize_type);
    if (local == .optional_enum) return s.compare(op, local.optional_enum.ref, try s.coerce(.{ .literal = 1 }, usize_type), usize_type);
    if (local == .optional_error) return s.compare(op, local.optional_error.ref, try s.coerce(.{ .literal = 0 }, byte), byte);
    if (local != .optional) return error.TypeMismatch;
    const value = local.optional;
    if (value.status) |status| return s.compare(op, status, try s.coerce(.{ .literal = 1 }, byte), byte);
    const wide = ir.Width.qword.integer();
    return s.compare(op, value.ref, try s.coerce(.{ .literal = 1 }, wide), wide);
}

fn compare(s: *Sema, op: std.math.CompareOperator, left: ir.Ref, right: ir.Ref, ty: Int) !Edge {
    if (ty == Program.zero_bit) return .{ .known = std.math.compare(0, op, 0) };
    const l = s.values.items[left].kind;
    const r = s.values.items[right].kind;
    if (l == .constant and r == .constant) return .{ .known = std.math.compare(decode(ty, l.constant), op, decode(ty, r.constant)) };
    return s.runtimeCompare(op, left, right, ty);
}

fn runtimeCompare(s: *Sema, op: std.math.CompareOperator, left: ir.Ref, right: ir.Ref, ty: Int) !Edge {
    const end = std.math.cast(ir.Ref, s.values.items.len) orelse return error.FunctionTooLarge;
    const first = std.math.cast(ir.Ref, s.blocks.items.len + 1) orelse return error.FunctionTooLarge;
    try s.blocks.append(s.arena, .{ .line = s.debugLine(), .end = end, .exit = .{ .branch = .{ .op = op, .signed = ty.signedness() == .signed, .lhs = left, .rhs = right, .yes = first, .no = undefined } } });
    return .{ .runtime = first - 1 };
}

fn debugLine(s: *const Sema) ?u32 {
    if (s.evaluation.depth != 0) return null;
    return s.inline_line orelse (s.location.line - 1 - s.caller.decl.src_line);
}

fn add(s: *Sema, value: ir.Value) !ir.Ref {
    const ref = std.math.cast(ir.Ref, s.values.items.len) orelse return error.FunctionTooLarge;
    try s.values.append(s.arena, value);
    s.values.items[ref].line = s.debugLine();
    return ref;
}

fn decode(ty: Int, n: u64) i128 {
    return if (ty.signedness() == .signed) Program.storageWidth(ty).signedValue(n) else n;
}

fn checkRange(s: *Sema, n: Literal, to: Int) !void {
    if (!to.fits(n)) {
        s.reason = .{ .out_of_range = .{ .value = n, .bits = to.bits(), .signed = to.signedness() == .signed } };
        return error.OutOfRange;
    }
}

fn constant(s: *Sema, n: Literal, to: Int) !ir.Value {
    try s.checkRange(n, to);
    const width = Program.storageWidth(to);
    return .{ .width = width, .kind = .{ .constant = @intCast(n & width.mask()) } };
}

fn narrowing(from: Int, to: Int) Reason {
    return .{ .narrowing = .{ .from = from.bits(), .to = to.bits(), .from_signed = from.signedness() == .signed, .to_signed = to.signedness() == .signed } };
}

fn coerce(s: *Sema, operand: Operand, to: Int) !ir.Ref {
    if (operand == .value and operand.value.ty == to) return operand.value.ref;
    if (s.knownInt(operand)) |n| return s.add(try s.constant(n, to));
    const from = operand.value.ty;
    if (!from.canCoerceTo(to)) {
        s.reason = narrowing(from, to);
        return error.NarrowingReturn;
    }
    const ref = operand.value.ref;
    if (Program.storageWidth(from) == Program.storageWidth(to)) return ref;
    return s.add(.{ .width = Program.storageWidth(to), .kind = if (from.signedness() == .signed) .{ .widen_signed = ref } else .{ .widen = ref } });
}

fn binary(s: *Sema, operation: ir.Op, ty: Int, lhs: Operand, rhs: Operand) !Operand {
    return s.binaryRefs(operation, ty, try s.coerce(lhs, ty), try s.coerce(rhs, ty), null, null);
}

// Keep the logical operands before carrier alignment, especially for signed products.
pub const OverflowSite = struct {
    file: *const Files.File,
    node: Ast.Node.Index,
    ty: Int,
    multiply: bool,
    lhs: ir.Ref,
    rhs: ir.Ref,

    pub fn report(site: OverflowSite, s: *Sema, left: u64, right: u64) !void {
        const a: Literal = decode(site.ty, left);
        const b: Literal = decode(site.ty, right);
        const value = if (site.multiply) a * b else a + b;
        const arena = s.evaluation.scratch;
        const name = std.enums.tagName(Int, site.ty) orelse try arena.print("{s}{d}", .{ if (site.ty.signedness() == .signed) "i" else "u", site.ty.bits() });
        const message = try arena.print("overflow of integer type '{s}' with value '{d}'", .{ name, value });
        s.report(site.file, site.file.program.tree.nodeToSpan(site.node), .{ .lowering = message });
    }
};

fn binaryRefs(s: *Sema, operation: ir.Op, ty: Int, lhs: ir.Ref, rhs: ir.Ref, flag: ?*ir.Ref, source: ?Inst.Index) !Operand {
    if (ty == Program.zero_bit) switch (operation) {
        .add_wrap, .sub_wrap, .mul_wrap => {
            if (flag) |out| out.* = lhs;
            return .typed(ty, lhs);
        },
        else => return error.UnsupportedExpression,
    };
    const width = Program.storageWidth(ty);
    var bits: u6 = 0;
    var scale = false;
    if (ty.bits() != @backingInt(width)) switch (operation) {
        .bit_and, .bit_or, .xor => {}, // Canonical padding survives bitwise operations.
        .div, .div_ceil, .div_exact, .mod, .mod_signed, .rem_signed => {},
        .div_trunc_signed, .div_floor_signed, .div_ceil_signed, .div_exact_signed => bits = @intCast(ty.bits()),
        else => {
            if (!operation.supportsPadding()) return error.UnsupportedExpression;
            scale = ty.signedness() == .signed or flag != null;
            if (!scale) bits = @intCast(ty.bits());
        },
    };
    const op: ir.Op = if (ty.signedness() == .unsigned) operation else switch (operation) {
        .add => .add_signed,
        .sub => .sub_signed,
        .mul => .mul_signed,
        .add_sat => .add_sat_signed,
        .sub_sat => .sub_sat_signed,
        .mul_sat => .mul_sat_signed,
        else => operation,
    };
    var l = lhs;
    var r = rhs;
    if (scale) {
        // Align the top bit with the carrier's so its overflow or carry flag
        // describes the logical width. Scale a product only once.
        l = try s.shiftPadding(ty, l, .left);
        if (operation != .mul and operation != .mul_wrap and operation != .mul_sat)
            r = try s.shiftPadding(ty, r, .left);
    }
    const left = s.values.items[l].kind;
    const right = s.values.items[r].kind;
    const site: ?OverflowSite = if (source) |i| .{
        .file = s.file,
        .node = s.file.program.data(i).pl_node.src_node.toAbsolute(s.baseline),
        .ty = ty,
        .multiply = operation == .mul,
        .lhs = lhs,
        .rhs = rhs,
    } else null;
    const result = if (left == .constant and right == .constant) folded: {
        // Comptime remainders need no representable quotient, unlike x86 IDIV.
        if ((op == .rem_signed or op == .mod_signed) and right.constant == width.mask())
            return Operand.typed(ty, try s.add(try s.constant(0, ty)));
        const n = op.evalBits(width, bits, left.constant, right.constant) catch |err| {
            if (err == error.Overflow) if (site) |origin| {
                try origin.report(s, s.values.items[lhs].kind.constant, s.values.items[rhs].kind.constant);
                return err;
            };
            s.reason = switch (err) {
                error.Overflow => .{ .overflow = .{ .bits = ty.bits(), .signed = ty.signedness() == .signed } },
                error.DivisionByZero => .division_by_zero,
                error.UnexpectedRemainder => .unexpected_remainder,
            };
            return err;
        };
        break :folded try s.add(.{ .width = width, .kind = .{ .constant = n } });
    } else emitted: {
        const sites = &s.evaluation.overflow_sites;
        if (site) |origin| try sites.append(s.evaluation.scratch, origin);
        break :emitted try s.add(.{ .width = width, .kind = .{ .binary = .{ .op = op, .lhs = l, .rhs = r, .bits = bits, .overflow_site = if (site != null) @intCast(sites.items.len) else 0 } } });
    };
    // Read the aligned operation's flags before shifting its result back.
    if (flag) |out| {
        out.* = if (left == .constant and right == .constant) blk: {
            const bit = op.overflowed(ty.signedness(), width, left.constant, right.constant);
            break :blk try s.add(.{ .width = .byte, .kind = .{ .constant = @intFromBool(bit) } });
        } else try s.add(.{ .width = .byte, .kind = .{ .overflow = ty.signedness() } });
    }
    return Operand.typed(ty, if (scale) try s.restorePadding(ty, result, .high) else result);
}

fn numberLocal(n: Number) Local {
    return switch (n) {
        .small => |x| .{ .integer = .{ .literal = x } },
        .spill => |x| .{ .spill = .{ .ty = null, .number = x } },
    };
}

fn literalNumber(local: Local) ?Number {
    if (local == .integer and local.integer == .literal) return .{ .small = local.integer.literal };
    if (local == .spill and local.spill.ty == null) return .{ .spill = local.spill.number };
    return null;
}

fn bigLiteral(s: *Sema, i: Inst.Index) !Local {
    const p = &s.file.program;
    const str = p.data(i).str;
    const bytes = p.zir.string_bytes[@backingInt(str.start)..][0 .. @as(usize, str.len) * @sizeOf(std.math.big.Limb)];
    return numberLocal(try Number.fromBytes(s.arena, bytes));
}

fn comptimeInteger(s: *const Sema, local: Local) !Number {
    return switch (local) {
        .spill => |v| .{ .spill = v.number },
        .wide_int => |v| .{ .small = v.number },
        .integer => |operand| .{ .small = s.knownInt(operand) orelse return error.RuntimeArgument },
        else => error.TypeMismatch,
    };
}

fn knownInt(s: *const Sema, input: Operand) ?Literal {
    return switch (input) {
        .literal => |n| n,
        // A call or checked cast has already emitted its effects. Its u0
        // result is known regardless of the instruction that produced it.
        .value => |v| if (v.ty == Program.zero_bit) 0 else switch (s.values.items[v.ref].kind) {
            .constant => |n| decode(v.ty, n),
            else => null,
        },
    };
}

// Signed scalars fill their carrier with sign bits. Reversal already puts
// the logical sign bit at the top; a change of signedness must align it first.
fn restorePadding(s: *Sema, ty: Int, ref: ir.Ref, position: enum { high, low }) !ir.Ref {
    if (ty.bits() == @backingInt(Program.storageWidth(ty))) return ref;
    const right: ir.Shift = if (ty.signedness() == .signed) .right_signed else .right;
    const high = if (position == .high) ref else try s.shiftPadding(ty, ref, .left);
    return s.shiftPadding(ty, high, right);
}

fn shiftPadding(s: *Sema, ty: Int, ref: ir.Ref, op: ir.Shift) !ir.Ref {
    const width = Program.storageWidth(ty);
    const padding = @backingInt(width) - ty.bits();
    const input = s.values.items[ref].kind;
    if (input == .constant) {
        return s.add(.{ .width = width, .kind = .{ .constant = try op.eval(width, input.constant, padding) } });
    }
    const count = try s.add(try s.constant(padding, byte));
    return s.add(.{ .width = width, .kind = .{ .shift = .{ .op = op, .operand = ref, .count = count } } });
}

fn intCast(s: *Sema, input: Operand, to: Int, checked: bool) !ir.Ref {
    const width = Program.storageWidth(to);
    if (!checked) {
        if (to == Program.zero_bit) return s.add(try s.constant(0, to));
        if (input == .value and input.value.ty.signedness() != to.signedness()) return error.UnsupportedTruncate;
    }
    const bits: u8 = @intCast(to.bits());
    if (s.knownInt(input)) |n| {
        if (!checked) {
            const low = try s.add(.{ .width = width, .kind = .{ .constant = @intCast(n & ir.lowMask(bits)) } });
            return if (to.signedness() == .signed) s.restorePadding(to, low, .low) else low;
        }
        // A memory-dependent guard may return before this cast. Let the
        // interpreter check a failing narrowing only on the path taken.
        if (input == .literal or s.evaluation.depth == 0 or s.blocks.items.len == 0 or to.fits(n)) return s.add(try s.constant(n, to));
    }
    const from = input.value.ty;
    if (from.canCoerceTo(to)) return s.coerce(input, to);
    const ref = input.value.ref;
    if (checked and to.signedness() == .signed) {
        if (from.signedness() == .signed) return s.add(.{ .width = width, .kind = .{ .narrow_signed = .{ .operand = ref, .bits = bits } } });
        // Only the magnitude bits may be set, even when both carriers match.
        const magnitude = try Int.init(.unsigned, bits - 1);
        const low = try s.add(.{ .width = Program.storageWidth(magnitude), .kind = .{ .narrow = .{ .operand = ref, .bits = bits - 1, .checked = true } } });
        return s.coerce(.typed(magnitude, low), to);
    }
    if (from.bits() <= to.bits()) {
        const positive = try s.add(.{ .width = Program.storageWidth(from), .kind = .{ .nonnegative = ref } });
        if (Program.storageWidth(from) == width) return positive;
        return s.add(.{ .width = width, .kind = .{ .widen = positive } });
    }
    const low = try s.add(.{ .width = width, .kind = .{ .narrow = .{ .operand = ref, .bits = bits, .checked = checked } } });
    return if (to.signedness() == .signed) s.restorePadding(to, low, .low) else low;
}

fn endArm(s: *Sema, value: ir.Ref) !ir.Ref {
    const index = std.math.cast(ir.Ref, s.blocks.items.len) orelse return error.FunctionTooLarge;
    const end = std.math.cast(ir.Ref, s.values.items.len) orelse return error.FunctionTooLarge;
    try s.blocks.append(s.arena, .{ .line = s.debugLine(), .end = end, .exit = .{ .jump = .{ .value = value, .target = undefined } } });
    return index;
}

fn merge(s: *Sema, split: ir.Ref, yes: ir.Ref, no: ir.Ref, width: ir.Width) !ir.Ref {
    const join = std.math.cast(ir.Ref, s.blocks.items.len) orelse return error.FunctionTooLarge;
    s.blocks.items[yes].exit.jump.target = join;
    s.blocks.items[no].exit.jump.target = join;
    return s.add(.{ .width = width, .kind = .{ .merge = .{ .branch = split, .yes = yes, .no = no } } });
}

fn isTypeQuery(p: *const Program, i: Inst.Index) bool {
    return p.tag(i) == .typeof_builtin or (p.tag(i) == .extended and p.data(i).extended.opcode == .typeof_peer);
}

fn typeQuery(s: *Sema, i: Inst.Index) anyerror!Local {
    if (s.query_depth >= 64) return error.ExpressionTooDeep;
    s.query_depth += 1;
    defer s.query_depth -= 1;
    const p = &s.file.program;
    const args = if (p.tag(i) == .typeof_builtin) &[_]Inst.Ref{try p.result(p.blockBody(i))} else blk: {
        const ext = p.data(i).extended;
        const extra = p.zir.extraData(Inst.TypeOfPeer, ext.operand);
        break :blk p.zir.refSlice(extra.end, ext.small);
    };

    // Use ordinary inference for argument checking and constant folding.
    // Only the observations escape this block, never its executable IR.
    const values = s.values.items.len;
    const blocks = s.blocks.items.len;
    const arguments = s.arguments.items.len;
    const bindings = s.bindings.items.len;
    defer s.values.shrinkRetainingCapacity(values);
    defer s.blocks.shrinkRetainingCapacity(blocks);
    defer s.arguments.shrinkRetainingCapacity(arguments);
    defer s.bindings.shrinkRetainingCapacity(bindings);
    var peers: Program.ScalarPeers = .empty;
    var enum_peer: ?*const Enum = null;
    var ptr: ?pointer.Info = null;
    var float_peer: ?ir.Width = null;
    var optional_peer = false;
    for (args, 0..) |arg, index| {
        // Only inspect a bare outer argument's shape. Its runtime operands
        // belong to another frame and cannot enter comptime evaluation.
        if (args.len == 1) if (s.outer) |outer| if (outer.locals.get(arg)) |value| {
            if (try s.structType(value)) |ty| return ty;
        };
        if (args.len == 1) if (arg.toIndex()) |load| if (p.tag(load) == .load) {
            const ptr_ref = p.data(load).un_node.operand;
            const variable = s.variables.get(ptr_ref) orelse if (s.outer) |outer| outer.variables.get(ptr_ref) else null;
            if (variable) |v| if (v.enum_type == null and v.ty != .optional) return .{ .type_value = try scalarTypeValue(v.ty) };
        };
        const local = try s.bindingValue(arg, 0);
        if (local == .undef and args.len == 1) {
            try s.queries.appendSlice(s.arena, s.bindings.items[bindings..]);
            return .{ .type_value = local.undef };
        }
        if (args.len == 1 and local == .type_info) {
            try s.queries.appendSlice(s.arena, s.bindings.items[bindings..]);
            return .info_type;
        }
        if (args.len == 1) if (try s.structType(local)) |ty| {
            try s.queries.appendSlice(s.arena, s.bindings.items[bindings..]);
            return ty;
        };
        if (args.len == 1 and (local == .int_vector or local == .byte_vector)) {
            try s.queries.appendSlice(s.arena, s.bindings.items[bindings..]);
            const child = (try integerTypeValue(vectorInt(local))).type_value;
            return .{ .type_value = .{ .vector = .{ .len = vectorLen(local), .lane = try child.vectorLane() } } };
        }
        if (local == .bool_vector and args.len == 1) {
            try s.queries.appendSlice(s.arena, s.bindings.items[bindings..]);
            const len = @backingInt(s.values.items[local.bool_vector].width);
            return .{ .type_value = .{ .vector = .{ .len = len, .lane = .{ .ref = .bool_type } } } };
        }
        if (args.len == 1 and local == .type_value) {
            try s.queries.appendSlice(s.arena, s.bindings.items[bindings..]);
            return .{ .type_value = .{ .ref = .type_type } };
        }
        if (args.len == 1 and local == .sequence) {
            if (local.sequence.array_ptr or local.sequence.array) {
                const array = try local.sequence.arrayInfo(s);
                try s.queries.appendSlice(s.arena, s.bindings.items[bindings..]);
                if (local.sequence.array) return .{ .type_value = .{ .array = .{ .ty = array.ty, .sentinel = array.sentinel } } };
                return .{ .type_value = .{ .array_pointer = array } };
            }
            ptr = try local.sequence.sliceInfo();
            continue;
        }
        if (args.len == 1 and local == .slice_ptr) {
            ptr = try local.slice_ptr.info();
            continue;
        }
        const float_width = switch (local) {
            .float => |ref| s.values.items[ref].width,
            .undef => |ty| if (ty == .ref) Program.floatWidth(ty.ref) else null,
            else => null,
        };
        if (float_width != null or float_peer != null) {
            if (index != 0 and float_peer == null) return error.UnsupportedSignature;
            const width = float_width orelse return error.UnsupportedSignature;
            float_peer = widerFloat(float_peer orelse width, width);
            continue;
        }
        if (index == 0) optional_peer = local == .optional_literal;
        if (optional_peer) {
            if (local != .optional_literal) return error.TypeMismatch;
            continue;
        }
        if (index == 0 and local == .enum_value) enum_peer = local.enum_value.ty;
        if (enum_peer) |ty| {
            if (local != .enum_value or local.enum_value.ty != ty) return error.TypeMismatch;
            continue;
        }
        switch (local) {
            .undef => |ty| try peers.add(try ty.scalar(), true),
            .boolean => try peers.add(.boolean, false),
            .integer => |n| try peers.add(if (n == .literal) null else .{ .integer = n.value.ty }, s.knownInt(n) != null),
            else => return error.UnsupportedSignature,
        }
    }
    try s.queries.appendSlice(s.arena, s.bindings.items[bindings..]);
    if (float_peer) |width| return .{ .type_value = try scalarTypeValue(.{ .float = width }) };
    if (optional_peer) return .{ .type_value = .optional_comptime_int };
    if (ptr) |info| return .{ .type_value = .{ .pointer = info } };
    if (enum_peer) |ty| return .{ .enum_type = ty };
    const scalar = try peers.result() orelse return .{ .type_value = .{ .ref = .comptime_int_type } };
    if (scalar == .boolean) return .{ .type_value = .{ .ref = .bool_type } };
    return integerTypeValue(scalar.integer);
}

fn scalarTypeValue(ty: Program.Scalar) !Program.TypeValue {
    return switch (ty) {
        .integer => |int| (try integerTypeValue(int)).type_value,
        .boolean => .{ .ref = .bool_type },
        .float => |width| .{ .ref = switch (width) {
            .word => .f16_type,
            .dword => .f32_type,
            .qword => .f64_type,
            .byte => unreachable,
        } },
        .optional => error.UnsupportedSignature,
    };
}

fn reifyInt(signedness: std.lang.Signedness, bits: u16) !Program.TypeValue {
    if (bits > 128 or (signedness == .signed and bits == 0)) return error.UnsupportedSignature;
    const ty = try Int.init(signedness, bits);
    if (bits > 64) return .{ .layout_int = ty };
    return (try integerTypeValue(ty)).type_value;
}

fn integerTypeValue(ty: Int) !Local {
    if (ty.bits() != @backingInt(Program.storageWidth(ty))) return .{ .type_value = .{ .small = ty } };
    return .{ .type_value = .{ .ref = try Program.intRef(ty) } };
}

fn typeIdentity(s: *Sema, value: Local) !ir.Ref {
    return switch (value) {
        .type_id => |id| id,
        .type_value => |ty| s.add(.{ .width = .qword, .kind = .{ .constant = try ty.identity() } }),
        else => error.TypeMismatch,
    };
}

fn structType(s: *Sema, local: Local) !?Local {
    if (local == .tuple) return .{ .struct_type = .{ .tuple = local.tuple.len } };
    if (local != .record or local.record.borrow != .none) return null;
    // Names borrow ZIR. Keep their order in declaration scratch, outside
    // the interpreter's temporary graph, but never in the cached instance.
    const members = local.record.ty.fields;
    const labels = try s.evaluation.scratch.alloc([]const u8, members.len);
    for (members, labels) |member, *label| label.* = member.name;
    return .{ .struct_type = .{ .record = labels } };
}

fn pointerType(s: *Sema, ref: Inst.Ref) anyerror!?pointer.Info {
    const p = &s.file.program;
    if (ref.toIndex()) |i| if (p.tag(i) == .ptr_type and p.data(i).ptr_type.flags.has_align) {
        const info = try s.alignedPointerType(p.data(i).ptr_type);
        return info;
    };
    const ty = try pointer.decode(&p.zir, ref) orelse return null;
    if (!ty.passing.isMany() and !ty.passing.isSlice()) return null;
    const child = try s.findLocal(ty.elem) orelse Local{ .type_value = s.file.program.typeValue(ty.elem) };
    if (child != .type_value or child.type_value != .ref) return null;
    const int = Program.intType(child.type_value.ref) catch return null;
    const info = try pointer.Info.fromPassing(int, ty.passing, null);
    return info;
}

fn factoryLayout(s: *Sema, scope: *const Program.Enclosing) !*const Program.Record {
    if (scope.factory.?.record) |r| return r;
    const active = &s.evaluation.active_layouts;
    for (active.items) |prefix| if (std.mem.eql(u8, scope.prefix, prefix)) return error.DependencyLoop;
    try active.append(s.evaluation.scratch, scope.prefix);
    defer _ = active.pop();
    const file = scope.factory_file.?;
    var params: NamedParams = .{ .sema = s, .file = file, .enclosing = scope.* };
    return scope.factory.?.resolveLayout(s.symbols, &file.program, &params);
}

fn typeArgument(s: *Sema, arg: Inst.Ref, returns_names: bool) !Program.Argument {
    const p = &s.file.program;
    const ref = try Program.generic.castTarget(p.zir, arg);
    if (namespace.structIndex(&p.zir, ref)) |owner| {
        const ordinal = s.localOrdinal(owner) catch return error.UnsupportedSignature;
        const scope = try s.localScope(ordinal);
        const record = if (scope.factory != null)
            try s.factoryLayout(&scope)
        else
            try p.recordType(owner) orelse return error.UnsupportedSignature;
        return .{ .record_type = .{ .record = record, .symbol = scope.prefix } };
    }
    if (ref.toIndex()) |i| {
        // Unlike a result location, a type argument can demand a bare call.
        if (ref == arg and (p.tag(i) == .call or p.tag(i) == .field_call)) try s.bindLocal(ref);
        if (p.tag(i) == .ptr_type or p.tag(i) == .optional_type) try s.bindLocal(ref);
        if (p.tag(i) == .field_ptr_load or p.tag(i) == .decl_val) {
            if (try s.importPath(ref)) |path| {
                if (path.fields.len == 0) if (try s.file.recordTypeArgument(path.start.decl)) |ty| return .{ .record_type = ty };
                if (try s.recordFromPath(path)) |record| {
                    const file = s.files.by_path.get(record.file).?;
                    return .{ .record_type = try file.recordTypeArgument(record.name) orelse return error.UnsupportedSignature };
                }
            }
        }
    }
    const ty = try s.typeBinding(arg);
    return switch (ty) {
        .record_type => |r| .{ .record_type = r },
        .factory => |e| .{ .record_type = .{ .record = try s.factoryLayout(e), .symbol = e.prefix } },
        .struct_type => |fields| if (returns_names) .{ .inline_struct = fields } else error.TypeMismatch,
        .type_value => |value| .{ .type_arg = value },
        else => error.TypeMismatch,
    };
}

fn typeBinding(s: *Sema, target: Inst.Ref) !Local {
    const p = &s.file.program;
    const ref = try Program.generic.castTarget(p.zir, target);
    if (ref.toIndex()) |i| {
        if (p.tag(i) == .typeof or p.tag(i) == .typeof_log2_int_type or p.tag(i) == .elem_type or (p.tag(i) == .extended and p.data(i).extended.opcode == .inplace_arith_result_ty)) {
            if (s.resultLocationPtr(i)) |ptr| {
                if (s.locals.get(ptr)) |local| switch (local) {
                    .comptime_integer => return .{ .type_value = .{ .ref = .comptime_int_type } },
                    .integer_slot => |slot| return .{ .type_value = if (p.tag(i) == .typeof_log2_int_type)
                        .{ .small = slot.ty.shiftCount() }
                    else
                        .{ .layout_int = slot.ty } },
                    else => {},
                };
            } else |_| {}
        }
        const inline_union = p.tag(i) == .extended and p.data(i).extended.opcode == .union_decl;
        switch (p.tag(i)) {
            .decl_val, .field_ptr_load, .elem_ptr_load, .array_type, .array_type_sentinel, .vector_type, .reify_int, .switch_block => try s.bindLocal(ref),
            // A bare call can be the result location of its own argument.
            .call, .field_call => if (ref != target) try s.bindLocal(ref),
            else => if (inline_union or isTypeQuery(p, i) or (p.tag(i) == .extended and p.data(i).extended.opcode == .reify_pointer)) try s.bindLocal(ref),
        }
        if (try s.findLocal(ref)) |local| return local;
    }
    if (try s.pointerType(ref)) |info| return .{ .type_value = .{ .pointer = info } };
    return .{ .type_value = p.typeValue(ref) };
}

fn boundType(s: *Sema, target: Inst.Ref) !Program.TypeValue {
    const local = try s.typeBinding(target);
    return if (local == .type_value) local.type_value else error.TypeMismatch;
}

fn boolType(s: *Sema, ref: Inst.Ref) bool {
    const dest = ref.toIndex() orelse return ref == .bool_type;
    if (s.file.program.tag(dest) != .elem_type) return false;
    const ty = s.resultLocationType(dest, null) catch return false;
    return ty == .boolean;
}

fn floatType(s: *Sema, target: Inst.Ref, expected: ?Program.Scalar) !?ir.Width {
    const ref = s.file.program.floatOperandType(target);
    const dest = ref.toIndex() orelse return Program.floatWidth(ref);
    switch (s.file.program.tag(dest)) {
        .call, .field_call, .ret_type => return if (expected != null and expected.? == .float) expected.?.float else null,
        .elem_type, .typeof => {},
        .extended => if (s.file.program.data(dest).extended.opcode != .inplace_arith_result_ty) return null,
        else => return null,
    }
    const ty = try s.resultLocationType(dest, null);
    return if (ty == .float) ty.float else null;
}

fn resultLocationPtr(s: *const Sema, dest: Inst.Index) !Inst.Ref {
    const p = &s.file.program;
    const data = p.data(dest);
    const operand: Inst.Ref = if (p.tag(dest) != .extended) data.un_node.operand else blk: {
        if (data.extended.opcode != .inplace_arith_result_ty) return error.UnsupportedExpression;
        break :blk @fromBackingInt(data.extended.operand);
    };
    const source = operand.toIndex() orelse return error.UnsupportedExpression;
    const expected: Inst.Tag = if (p.tag(dest) == .elem_type) .typeof else .load;
    if (p.tag(source) != expected) return error.UnsupportedExpression;
    return p.data(source).un_node.operand;
}

fn returnField(s: *Sema, ptr: Inst.Ref) !?struct { record: *const Program.Record, ty: Program.Record.FieldType } {
    const p = &s.file.program;
    const i = ptr.toIndex() orelse return null;
    if (p.tag(i) != .struct_init_field_ptr) return null;
    const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
    const base = field.lhs.toIndex() orelse return null;
    if (p.tag(base) != .opt_eu_base_ptr_init or p.tag(p.data(base).un_node.operand.toIndex() orelse return null) != .ret_ptr) return null;
    const record = (s.body_result orelse return null).recordPayload() orelse return null;
    const index = try record.fieldIndex(p.zir.nullTerminatedString(field.field_name_start));
    return .{ .record = record, .ty = record.fields[index].ty };
}

fn resultLocationType(s: *Sema, dest: Inst.Index, array_elem: ?Int) !Program.Scalar {
    const p = &s.file.program;
    const ptr = try s.resultLocationPtr(dest);
    if (p.tag(dest) == .extended) if (s.cursorAt(ptr)) |cursor| {
        if (cursor.passing.isMany()) return .{ .integer = usize_type };
    };
    if (try s.returnField(ptr)) |field| return if (field.ty == .scalar) field.ty.scalar else error.UnsupportedBody;
    if (s.pointerLocal(ptr)) |v| if (v == .comptime_element) return .{ .integer = v.comptime_element.lane };
    if (try s.fieldTarget(ptr)) |field| return if (field.ty == .scalar) field.ty.scalar else error.UnsupportedBody;
    if (s.pointerAt(ptr)) |value| return .{ .integer = value.ty };
    if (s.variables.get(ptr)) |value| return value.ty;
    if (try s.globalBinding(ptr)) |binding| return .{ .integer = binding.dependency.kind.global.ty };
    const alloc = ptr.toIndex() orelse return error.UnsupportedExpression;
    if (p.tag(alloc) == .array_init_elem_ptr) return .{ .integer = array_elem orelse return error.UnsupportedExpression };
    if (p.tag(alloc) != .alloc_mut and p.tag(alloc) != .alloc) return error.UnsupportedExpression;
    return s.localScalar(try s.boundType(p.data(alloc).un_node.operand));
}

fn variableType(s: *const Sema, target: Program.TypeValue) !Program.Scalar {
    if (target == .ref) if (try s.file.program.privateScalar(target.ref)) |ty| return ty;
    return target.scalar();
}

fn localScalar(s: *const Sema, target: Program.TypeValue) !Program.Scalar {
    const ty = try s.variableType(target);
    if (ty.wideOptional()) return error.UnsupportedSignature;
    return ty;
}

fn castType(s: *Sema, target: Program.TypeValue, arg_type: ?Int) !Int {
    if (target != .ref) return target.integer();
    const ref = target.ref;
    if (ref.toIndex()) |dest| switch (s.file.program.tag(dest)) {
        .from_backing_int_arg_ty => {
            const ty = try s.enumTarget(s.file.program.data(dest).un_node.operand) orelse return error.UnsupportedEnum;
            if (ty.tag.bits() < 8 and ty.tag.signedness() == .signed) return error.UnsupportedExpression;
            return ty.runtimeTag();
        },
        .call, .field_call, .typeof_log2_int_type, .ret_type, .splat_op_result_ty, .array_init_elem_type => return arg_type orelse error.UnsupportedExpression,
        .elem_type, .typeof, .extended => {
            const ty = try s.resultLocationType(dest, arg_type);
            return if (ty == .integer) ty.integer else error.TypeMismatch;
        },
        else => return error.UnsupportedExpression,
    };
    return Program.intType(ref);
}

fn recordOperand(s: *Sema, arg: Inst.Ref, ty: *const Program.Record, depth: u32) !RecordValue {
    const p = &s.file.program;
    const inst = arg.toIndex() orelse return error.TypeMismatch;
    if (p.tag(inst) == .make_ptr_const or p.tag(inst) == .alloc_mut) return error.TypeMismatch;
    const obj = try s.findLocal(s.recordSource(arg)) orelse switch (p.tag(inst)) {
        .decl_literal => blk: {
            const factory = ty.factory orelse return error.TypeMismatch;
            const e = try s.factoryScope(s.files.by_path.get(ty.file).?, factory.*);
            break :blk try s.factoryLiteral(e, try literalName(p, arg), depth + 1);
        },
        .elem_ptr_load => try s.lowerSubscript(inst, depth),
        .decl_val => try s.rootLocal(inst),
        .field_ptr_load => try s.fieldLocal(inst, depth),
        .call, .field_call, .builtin_call => try s.contextualCall(inst, depth, .{ .record = ty }),
        .struct_init, .struct_init_empty => try s.aggregateInit(inst, depth, null),
        else => return error.TypeMismatch,
    };
    if (obj != .record or obj.record.borrow != .none) return error.TypeMismatch;
    if (!ty.sameType(obj.record.ty)) return error.TypeMismatch;
    return obj.record;
}

fn singleResult(s: *Sema, ref: Inst.Ref, call: Emitted) !Local {
    const ty = call.ty.singlePayload().?;
    const ptr = if (call.ty == .single) call.value else try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = call.result_ptr.?, .offset = 0 } } });
    if (ty.array_len) |len| return .{ .sequence = .{
        .elem = .{ .scalar = .{ .integer = ty.child } },
        .array = false,
        .array_ptr = true,
        .ptr = ptr,
        .len = try s.coerce(.{ .literal = len }, usize_type),
        .writer = if (ty.writable) ref else .none,
        .local_storage = call.borrows_local,
    } };
    return .{ .pointer = .{
        .ty = ty.child,
        .writable = ty.writable,
        .ptr = ptr,
        .local_storage = call.borrows_local,
    } };
}

fn sliceResult(s: *Sema, ref: Inst.Ref, call: Emitted) !Local {
    const slice = call.ty.slicePayload().?;
    const ptr = if (call.ty == .error_slice) try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = call.result_ptr.?, .offset = 0 } } }) else call.value;
    if (slice.passing.isMany()) return .{ .slice_ptr = .{ .elem = slice.elem, .ptr = ptr, .writable = slice.passing.isMutableMany(), .is_c = slice.passing.isC(), .alignment = slice.alignment, .local_storage = call.borrows_local } };
    const len = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = call.result_ptr.?, .offset = if (call.ty == .error_slice) 8 else 0 } } });
    var seq: Sequence = .sliceValue(slice, ref, ptr, len);
    seq.local_storage = call.borrows_local;
    // The result may select any input table. Only its own views share this identity.
    if (slice.elem == .slice) seq.table = @fromBackingInt(@intCast(ptr));
    return if (call.ty.hasOptionalSlice()) .{ .optional_slice = seq } else .{ .sequence = seq };
}

fn optionalConstant(s: *Sema, opt: Comptime.OptionalInt) !Local {
    const payload: Program.Payload = .{ .integer = opt.ty };
    if (payload.scalar().storage() == .qword) return .{ .optional = .{
        .ty = payload,
        .ref = try s.add(.{ .width = .qword, .kind = .{ .constant = opt.bits orelse 0 } }),
        .status = try s.coerce(.{ .literal = @intFromBool(opt.bits == null) }, byte),
    } };
    const packed_bits = if (opt.bits) |bits| bits << 8 else 1;
    return .{ .optional = .{ .ty = payload, .ref = try s.add(.{ .width = .qword, .kind = .{ .constant = packed_bits } }) } };
}

fn lowerCall(s: *Sema, i: Inst.Index, depth: u32) anyerror!Local {
    return s.contextualCall(i, depth, .{});
}

fn wideResult(s: *Sema, call: Emitted) !Local {
    return .{ .wide = .{
        .ty = call.ty.wide,
        .lo = call.value,
        .hi = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = call.result_ptr.?, .offset = 0 } } }),
    } };
}

fn contextualCall(s: *Sema, i: Inst.Index, depth: u32, context: CallContext) anyerror!Local {
    if (s.comptime_argument) return s.comptimeValue(i);
    const result = try s.callResult(i, depth, context);
    if (result == .field_names) return .{ .field_names = result.field_names };
    if (result == .widened_bytes) return .{ .widened_bytes = result.widened_bytes };
    if (result == .vector) return s.constantVector(result.vector);
    if (result == .optional_int) return s.optionalConstant(result.optional_int);
    if (result == .function) return .{ .function = .{ .returned = result.function } };
    if (result == .type_value) return .{ .type_value = result.type_value };
    if (result == .factory) return .{ .factory = result.factory };
    if (result == .literal) return numberLocal(result.literal);
    if (result == .float_literal) return .{ .float_literal = result.float_literal };
    if (result == .optional_literal) return .{ .optional_literal = result.optional_literal };
    if (result == .enum_value) return .{ .enum_value = result.enum_value };
    if (result == .optional_enum) return .{ .optional_enum = result.optional_enum };
    const call = result.emitted;
    if (call.ty == .plain_void) return .void_value;
    if (call.ty == .wide) return s.wideResult(call);
    if (call.ty == .array) return .{ .sequence = .{
        .elem = .{ .scalar = call.ty.array.elem },
        .ptr = call.value,
        .len = try s.coerce(.{ .literal = call.ty.array.len }, usize_type),
        .array = true,
        .local_storage = true,
    } };
    if (call.ty == .record) return .{ .record = call.recordValue() };
    if (call.ty == .optional_record) return .{ .optional_record = call.recordValue() };
    if (call.ty == .slice or call.ty == .optional_slice) return s.sliceResult(i.toRef(), call);
    if (call.ty == .single) return s.singleResult(i.toRef(), call);
    if (call.ty == .descriptor_ptr) return .{ .descriptor = .{
        .ptr = call.value,
        .child = call.ty.descriptor_ptr,
        .ownership = .returned,
        .local_storage = call.borrows_local,
    } };
    if (call.ty == .optional_single) return .{ .optional_single = .{
        .ty = call.ty.optional_single,
        .ptr = call.value,
        .present = if (call.result_ptr) |ptr| try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = ptr, .offset = 0 } } }) else null,
        .local_storage = call.borrows_local,
    } };
    if (call.ty == .optional_many) return .{ .optional_many = .{
        .elem = .{ .scalar = .{ .integer = byte } },
        .writable = call.ty.optional_many.isMutableMany(),
        .ptr = call.value,
        .local_storage = call.borrows_local,
    } };
    if (call.ty != .scalar) return error.TypeMismatch;
    if (call.result_ptr) |ptr| {
        const status = try s.loadScalar(ptr, .{ .integer = byte });
        return .{ .optional = .{ .ty = call.ty.scalar.optional, .ref = call.value, .status = status.integer.value.ref } };
    }
    return Local.typed(call.ty.scalar, call.value);
}

// An inner call or a constant initializer takes precedence over its use.
fn conversionFailure(s: *Sema, file: *const Files.File, node: Ast.Node.Index) void {
    if (s.diagnostic != null) return;
    const reason = s.reason orelse return;
    if (!reason.isConversion()) return;
    s.report(file, file.program.tree.nodeToSpan(node), reason);
}

fn report(s: *Sema, file: *const Files.File, span: Ast.Span, reason: Reason) void {
    s.diagnostic = sourceDiagnostic(file, span, reason);
}

fn sourceDiagnostic(file: *const Files.File, span: Ast.Span, reason: Reason) Diagnostic {
    return .{
        .file = file.path,
        .location = file.program.lines.location(span.main).?,
        .span = .{ .start = span.start, .main = span.main, .end = span.end },
        .reason = reason,
    };
}

fn pathFailure(s: *Sema, err: LookupError, file: *const Files.File, expr: ?Ast.Node.Index, origin: Files.Origin) LookupError {
    if (origin.alias) |alias| {
        const owner = &alias.file.program;
        const decl = owner.decls.values()[alias.index];
        const init_node = owner.tree.fullVarDecl(decl.src_node).?.ast.init_node.unwrap().?;
        return s.lookupFailure(err, alias.file, init_node, origin.trailing);
    }
    return s.lookupFailure(err, file, expr orelse return err, origin.trailing);
}

fn lookupFailure(s: *Sema, err: LookupError, file: *const Files.File, expr: Ast.Node.Index, trailing: usize) LookupError {
    const p = &file.program;
    const tree = &p.tree;
    var node = expr;
    var skip = trailing;
    while (true) {
        while (true) switch (tree.nodeTag(node)) {
            .grouped_expression => node = tree.nodeData(node).node_and_token[0],
            .bool_not => node = tree.nodeData(node).node,
            else => break,
        };
        if (skip == 0 or tree.nodeTag(node) != .field_access) break;
        node = tree.nodeData(node).node_and_token[0];
        skip -= 1;
    }
    const token = if (tree.nodeTag(node) == .field_access) tree.nodeData(node).node_and_token[1] else tree.nodeMainToken(node);
    s.report(file, tree.tokenToSpan(token), .{ .lookup = .{ .err = err, .name = tree.tokenSlice(token) } });
    return err;
}

fn tupleInit(s: *Sema, operands: []const Inst.Ref, depth: u32) !Local {
    if (depth >= 64) return error.ExpressionTooDeep;
    const elements = try s.arena.alloc(Local, operands.len);
    for (operands, elements) |operand, *element| {
        element.* = try s.inferArgument(null, operand, depth + 1);
        if (element.* == .sequence) {
            const seq = element.sequence;
            if (seq.array_ptr and seq.elem.same(.{ .scalar = .{ .integer = byte } })) continue;
            if ((try seq.sliceInfo()).child == byte) continue;
        }
        switch (element.*) {
            .integer, .wide_int, .spill, .boolean, .float, .float_literal, .type_value, .tuple => {},
            else => return error.UnsupportedExpression,
        }
    }
    return .{ .tuple = elements };
}

fn checkTuple(s: *Sema, elements: []const Local, is_comptime: bool, borrows_local: *bool, remaining: *usize, depth: u32) !bool {
    if (depth >= 64) return error.ExpressionTooDeep;
    // Aliases can repeat the same subtree exponentially many times.
    if (elements.len > remaining.*) return error.BudgetExceeded;
    remaining.* -= elements.len;
    var nested = false;
    for (elements) |element| switch (element) {
        .tuple => |fields| {
            nested = true;
            _ = try s.checkTuple(fields, is_comptime, borrows_local, remaining, depth + 1);
        },
        .sequence => |seq| {
            if (seq.local_storage) borrows_local.* = true;
            if (!is_comptime) continue;
            const ptr = s.values.items[seq.ptr].kind;
            if (ptr != .data or s.values.items[seq.len].kind != .constant) return error.RuntimeArgument;
            const dep = &s.bindings.items[ptr.data].dependency;
            if (dep.kind != .string) return error.RuntimeArgument;
            dep.observed = .string_bytes;
        },
        .type_value, .float_literal, .wide_int, .spill => {},
        else => {
            if (!is_comptime or literalNumber(element) != null) continue;
            _, const ref = try s.localWord(element);
            if (s.values.items[ref].kind != .constant) return error.RuntimeArgument;
        },
    };
    return nested;
}

// Forward by member name, like a literal, never by revision-local tag bits.
fn comptimeEnum(s: *Sema, call: Inst.Index, ty: *const Enum, value: Local) !Program.Argument {
    const v = (try s.enumValue(call, ty, value)).enum_value;
    const n = s.knownInt(.typed(v.ty.tag, v.ref)) orelse return error.RuntimeArgument;
    const field = std.mem.findScalar(i128, v.ty.fields.values(), @intCast(n)) orelse return error.UnsupportedEnum;
    return .{ .enum_arg = v.ty.fields.keys()[field] };
}

fn enumArgument(s: *Sema, call: Inst.Index, arg: Inst.Ref, depth: u32, expected: ?*const Enum) !Local {
    const p = &s.file.program;
    const i = arg.toIndex() orelse return error.TypeMismatch;
    // AstGen uses the call as the result type of @fromBackingInt and its
    // inner @intCast. Each argument can name a different enum.
    const previous = s.argument_enum;
    defer s.argument_enum = previous;
    if (expected) |ty| s.argument_enum = .{ .call = call.toRef(), .ty = ty };
    switch (p.tag(i)) {
        .call => if (expected) |ty| {
            if (depth >= 64) return error.ExpressionTooDeep;
            if (try s.findLocal(arg)) |value| return value;
            return s.contextualCall(i, depth, .{ .enum_type = ty });
        },
        .decl_val, .field_call => {
            if (try s.platformOperand(arg)) |operand| if (operand.field == .endian) {
                // Preserve nominal identity even when another enum also has a .little tag.
                const ty = try s.resolveType(s.file, .init(.{ .import = "std" }, &.{ "lang", "Endian" }), null);
                if (ty != .enum_type) return error.TypeMismatch;
                return s.enumValue(call, ty.enum_type, .{ .enum_literal = @tagName(operand.field.endian) });
            };
        },
        .decl_literal => {
            const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
            if (field.lhs == call.toRef()) return .{ .enum_literal = p.zir.nullTerminatedString(field.field_name_start) };
        },
        else => {},
    }
    return s.infer(arg, depth, null);
}

fn discardComptimeArgument(s: *Sema, start: usize) !void {
    // A folded result must not hide runtime work in its operands.
    for (s.values.items[start..]) |v| if (v.kind != .constant) return error.RuntimeArgument;
    s.values.shrinkRetainingCapacity(start);
}

fn requireZeroSentinel(s: *Sema, arg: Inst.Ref, depth: u32) !void {
    const n = try s.integerNumber(arg, depth);
    if (n != .small or n.small != 0) return error.UnsupportedSignature;
}

fn integerNumber(s: *Sema, arg: Inst.Ref, depth: u32) !Number {
    const start = s.values.items.len;
    const previous = s.comptime_argument;
    defer s.comptime_argument = previous;
    s.comptime_argument = true;
    const n = try s.comptimeInteger(try s.infer(arg, depth, null));
    try s.discardComptimeArgument(start);
    return n;
}

fn integerArgument(s: *Sema, arg: Inst.Ref, depth: u32, ty: ?Int) !Program.Argument {
    const n = try s.integerNumber(arg, depth);
    if (n == .spill) {
        if (ty) |to| if (!n.spill.fits(to)) {
            s.reason = .{ .wide_out_of_range = .{ .bits = to.bits(), .signed = to.signedness() == .signed } };
            return error.ArgumentOutOfRange;
        };
        // Only retain the final magnitude, never scratch intermediates.
        return .{ .spill = .{ .ty = ty, .number = try n.spill.clone(s.symbols) } };
    }
    const to = ty orelse return .{ .literal = n.small };
    s.checkRange(n.small, to) catch return error.ArgumentOutOfRange;
    return .{ .wide_int = .{ .ty = to, .number = n.small } };
}

fn vectorArgument(s: *Sema, call: Inst.Index, arg: Inst.Ref, depth: u32, ty: Program.Vector) !Program.Argument {
    const p = &s.file.program;
    if (s.locals.get(arg)) |value| {
        if (value != .vector_arg) return error.RuntimeArgument;
        if (!std.meta.eql(value.vector_arg.ty, ty)) return error.TypeMismatch;
        return .{ .vector_arg = value.vector_arg };
    }
    const i = arg.toIndex() orelse return error.TypeMismatch;
    if (p.tag(i) != .array_init and p.tag(i) != .array_init_anon) return error.UnsupportedExpression;
    const array = try aggregate.arrayInit(&p.zir, i);
    if (array.ty != call.toRef() and array.ty != .none) return error.UnsupportedExpression;
    if (array.operands.len != ty.len) return error.TypeMismatch;
    const lanes = try s.symbols.alloc(Number, ty.len);
    const previous = s.comptime_argument;
    defer s.comptime_argument = previous;
    s.comptime_argument = true;
    for (lanes, array.operands) |*lane, operand| {
        if (ty.lane == .layout_int) {
            const value = try s.integerArgument(operand, depth + 1, ty.lane.layout_int);
            lane.* = if (value == .spill) .{ .spill = value.spill.number } else .{ .small = value.wide_int.number };
            continue;
        }
        const scalar = try ty.lane.child().scalar();
        const start = s.values.items.len;
        const input = s.scalarValue(scalar, operand, depth + 1) catch |err| return if (err == error.OutOfRange) error.ArgumentOutOfRange else err;
        const kind = s.values.items[input].kind;
        if (kind != .constant) return error.RuntimeArgument;
        lane.* = .{ .small = kind.constant };
        try s.discardComptimeArgument(start);
    }
    return .{ .vector_arg = .{ .ty = ty, .lanes = lanes } };
}

fn inferArgument(s: *Sema, call: ?Inst.Index, arg: Inst.Ref, depth: u32) anyerror!Local {
    // AstGen gives a dot literal the call as its type, then an element
    // result location for each nested literal. Explicit arrays keep theirs.
    const p = &s.file.program;
    if (arg.toIndex()) |i| literal: {
        const array: aggregate.ArrayInit = switch (p.tag(i)) {
            .array_init => try aggregate.arrayInit(&p.zir, i),
            .struct_init_empty_result => .{ .ty = p.data(i).un_node.operand, .operands = &.{} },
            else => break :literal,
        };
        const ty = array.ty.toIndex() orelse break :literal;
        if (if (call) |c| ty == c else p.tag(ty) == .array_init_elem_type) return s.tupleInit(array.operands, depth);
    }
    return s.infer(arg, depth, null);
}

const Emitted = struct {
    ty: Program.Result,
    value: ir.Ref,
    frozen: ?*const Comptime.RecordOutput = null,
    result_ptr: ?ir.Ref = null,
    borrows_local: bool = false,
    owns_table: bool = false,
    context_owner: ?Inst.Ref = null,
    binding: ?usize = null,

    fn recordValue(call: Emitted) RecordValue {
        const ty = call.ty.recordPayload().?;
        return .{
            .ty = ty,
            .ptr = if (call.ty == .error_record) call.result_ptr.? else call.value,
            .frozen = call.frozen,
            .producer = if (ty.factory != null) call.binding else null,
            .context_owner = call.context_owner,
            .borrows_local = call.borrows_local and ty.hasBorrow(.any),
            .owns_table = call.owns_table,
        };
    }
};
const EnumValue = struct { ty: *const Enum, ref: ir.Ref };
const CallResult = union(enum) {
    emitted: Emitted,
    field_names: Program.StructFields,
    enum_value: EnumValue,
    optional_enum: EnumValue,
    null_value,
    literal: Number,
    float_literal: f128,
    optional_literal: ?Literal,
    optional_int: Comptime.OptionalInt,
    type_value: Program.TypeValue,
    vector: Comptime.Vector,
    widened_bytes: ir.Ref,
    factory: *const Files.Decl.Enclosing,
    function: *const Program.Argument.Callback,

    fn enumResult(ty: *const Enum, result: Program.Result, ref: ir.Ref) CallResult {
        const value: EnumValue = .{ .ty = ty, .ref = ref };
        return if (result.scalar == .optional) .{ .optional_enum = value } else .{ .enum_value = value };
    }
};

fn callbackKey(s: *Sema, value: Callback) !*const Program.Argument.Callback {
    return switch (value) {
        .parameter => |i| s.caller.instance[i].function,
        .returned => |key| key,
        .capture => |slot| (try s.caller.enclosing.?.factory.?.capture(&s.file.program, slot)).function,
    };
}

fn localMethod(p: *const Program, ref: Inst.Ref) ?struct { owner: Inst.Index, ptr: Inst.Ref, name: []const u8 } {
    const load = ref.toIndex() orelse return null;
    if (p.tag(load) != .field_ptr_load) return null;
    const field = p.zir.extraData(Inst.Field, p.data(load).pl_node.payload_index).data;
    const owner = namespace.callOwner(&p.zir, field.lhs) orelse return null;
    return .{ .owner = owner, .ptr = field.lhs, .name = p.zir.nullTerminatedString(field.field_name_start) };
}

fn callback(s: *Sema, key: *const Program.Argument.Callback) !Files.Decl {
    const file = s.files.by_path.get(key.file) orelse return error.UnknownNamespace;
    const p = &file.program;
    if (key.local) |scope| {
        const member = try names.findMember(&p.zir, scope.container().scope, p.zir.typeDecls(scope.owner), key.name) orelse return error.UnknownFunction;
        return s.bindMethod(file, scope.*, member);
    }
    const index = p.decls.getIndex(key.name) orelse return error.UnknownFunction;
    const decl = file.declaration(index);
    const args = key.factory_args;
    if (args.len == 0) return decl;
    // Only a single return of an anonymous struct member. Resolve each
    // capture against this revision's parameters, not its capture order.
    var params: [Program.max_parameters]Program.generic.Parameter = undefined;
    var site: Program.generic.Site = .declaration;
    const spec = (p.genericSignature(decl.decl, &params, null, null, &site) catch |err| return s.signatureFailure(decl, site, err)) orelse return error.UnsupportedSignature;
    if (spec.params.len != args.len or spec.wrapper != .plain or spec.result != .prototype) return error.UnsupportedSignature;
    for (spec.params, args) |param, arg| {
        if (!param.is_comptime or param.isTypeArgument() != (arg == .type_arg)) return error.UnsupportedSignature;
    }
    const info = p.zir.getFnInfo((try p.result(decl.decl.value_body.?)).toIndex().?);
    const body = info.body;
    const last = body[body.len - 1];
    if (p.tag(last) != .ret_node) return error.UnsupportedBody;
    const load = p.data(last).un_node.operand;
    const method = localMethod(p, load) orelse return error.ExpectedFunction;
    const owner = method.owner;
    for (body[0 .. body.len - 1]) |i| switch (p.tag(i)) {
        .ret_type, .dbg_stmt, .restore_err_ret_index_fn_entry => {},
        else => if (i != owner and i.toRef() != load and i.toRef() != method.ptr) return error.UnsupportedBody,
    };
    const ns = p.zir.getStructDecl(owner);
    const factory: Program.Factory = .init(index, owner, info.param_body[0..args.len], args);
    for (0..ns.captures.len) |slot| _ = try factory.capture(p, @intCast(slot));
    const scope = try s.factoryScope(file, factory);
    const member = try names.findMember(&p.zir, scope.container().scope, ns.decls, method.name) orelse return error.UnknownFunction;
    return s.bindMethod(file, scope, member);
}

fn callbackSignature(s: *Sema, key: *const Program.Argument.Callback) !Program.Signature {
    const decl = try s.callback(key);
    var named: NamedParams = .{ .sema = s, .file = decl.file, .enclosing = decl.enclosing };
    var site: Program.generic.Site = .declaration;
    const actual = decl.file.program.resolveFunction(decl.decl, &.{}, null, &named, decl.context(s.symbols), &site) catch |err| return s.signatureFailure(decl, site, err);
    if (named.result != null) return error.UnsupportedSignature;
    return actual.signature;
}

fn functionArgument(s: *Sema, arg: Inst.Ref, depth: u32) !*const Program.Argument.Callback {
    if (arg.toIndex()) |i| if (error_flow.isCall(s.file.program.tag(i)) or localMethod(&s.file.program, arg) != null) {
        const result = try s.infer(arg, depth, null);
        return if (result == .function) s.callbackKey(result.function) else error.TypeMismatch;
    };
    var reached: std.ArrayList(Files.Namespace) = .empty;
    const key = if (try s.findLocal(arg)) |local| blk: {
        if (local != .function) return error.TypeMismatch;
        break :blk try s.callbackKey(local.function);
    } else blk: {
        var fields: [names.max_fields][]const u8 = undefined;
        const target = try names.read(&s.file.program.zir, arg, null, &fields);
        var origin: Files.Origin = .empty;
        const decl = try s.resolve(target, .lexical, &reached, &origin, null);
        if (decl.enclosing != null or decl.decl.linkage != .normal) return error.UnsupportedSignature;
        const key = try s.symbols.create(Program.Argument.Callback);
        key.* = .{ .file = decl.file.path, .name = decl.file.program.zir.nullTerminatedString(decl.decl.name), .factory_args = &.{}, .local = null };
        break :blk key;
    };
    // Recheck aliases and visibility at the passing site. The specialized
    // body can replay by source parameter position.
    try s.visit(reached.items);
    return key;
}

fn optionValue(s: *Sema, body: []const Inst.Index, ref: Inst.Ref) !Program.Option.Value {
    const p = &s.file.program;
    const ty = try p.result(body);
    if (Program.generic.optionalBytes(p.zir, body, ty)) {
        if (ref == .null_value) return .{ .optional_bytes = null };
        const i = ref.toIndex() orelse return error.TypeMismatch;
        if (p.tag(i) != .str) return error.TypeMismatch;
        return .{ .optional_bytes = p.data(i).str.get(p.zir) };
    }
    if (ty.toIndex()) |index| {
        if (body.len != 2 or body[0] != index) return error.UnsupportedSignature;
        if (p.tag(index) == .decl_val) {
            const owner = try p.declName(ty);
            const e = try s.optionEnum(owner);
            const i = ref.toIndex() orelse return error.TypeMismatch;
            if (p.tag(i) != .decl_literal) return error.TypeMismatch;
            const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
            const member = p.zir.nullTerminatedString(field.field_name_start);
            if (!e.fields.contains(member)) return error.MissingMember;
            return .{ .tag = .{ .owner = owner, .member = member } };
        }
    } else if (body.len != 1) return error.UnsupportedSignature;
    return p.scalarOption(try p.typeValue(ty).scalar(), ref);
}

fn optionArgument(s: *Sema, call: Inst.Index, arg: Inst.Ref, owner: Inst.Index) !Program.Argument {
    const p = &s.file.program;
    const decl = p.zir.getStructDecl(owner);
    const count = decl.field_names.len;
    const schema = try aggregate.fields(&p.zir, owner, try s.arena.alloc(aggregate.Field, count));
    const i = arg.toIndex() orelse return error.TypeMismatch;
    const supplied: []const aggregate.InitField = if (p.tag(i) == .struct_init_empty_result and p.data(i).un_node.operand == call.toRef()) &.{} else blk: {
        const literal = try aggregate.structInit(&p.zir, i, try s.arena.alloc(aggregate.InitField, count));
        if (literal.ty != call.toRef()) return error.TypeMismatch;
        break :blk literal.fields;
    };
    const fields = try s.symbols.alloc(Program.Option, count);
    var it = decl.iterateFields();
    var used: usize = 0;
    for (schema, fields) |field, *out| {
        const ty = it.next().?.type_body;
        var value: ?Program.Option.Value = null;
        // Validate the declared default even when the caller replaces it.
        if (field.default_body) |body| {
            for (body[0 .. body.len - 1]) |inst| switch (p.tag(inst)) {
                .int, .negate, .str, .decl_literal => {},
                else => return error.UnsupportedExpression,
            };
            value = try s.optionValue(ty, try p.result(body));
        }
        for (supplied) |item| {
            if (!std.mem.eql(u8, item.name, field.name)) continue;
            value = try s.optionValue(ty, item.operand);
            used += 1;
            break;
        }
        out.* = .{ .name = field.name, .value = value orelse return error.MissingMember };
    }
    if (used != supplied.len) return error.MissingMember;
    return .{ .options = .{ .schema = p.tree.getNodeSource(decl.src_node), .fields = fields } };
}

fn inferredCallback(s: *Sema, arg: Inst.Ref) !?*const Program.Argument.Callback {
    const i = arg.toIndex() orelse return null;
    switch (s.file.program.tag(i)) {
        .decl_val, .field_ptr_load, .param_comptime, .param_anytype_comptime => {},
        .extended => if (s.file.program.data(i).extended.opcode != .closure_get) return null,
        else => return null,
    }
    // A name can also denote a scalar. Leave its initializer and
    // dependencies to ordinary argument inference.
    return s.functionArgument(arg, 0) catch |err| switch (err) {
        error.ExpectedName, error.ExpectedNamespace, error.ExpectedFunction, error.TypeMismatch => null,
        else => return err,
    };
}

fn emitCall(s: *Sema, i: Inst.Index, depth: u32) anyerror!Emitted {
    // Only propagation edges contribute names to the enclosing error set.
    const result = try s.callResult(i, depth, .{});
    return if (result == .emitted) result.emitted else error.TypeMismatch;
}

const CallContext = struct {
    record: ?*const Program.Record = null,
    enum_type: ?*const Enum = null,
    payload: ?ir.Ref = null,
    names: ?*ErrorNames = null,
    dest: ?Program.ErrorSet = null,
};

fn callValue(s: *Sema, target: ?ir.Ref, sig: *const Program.Signature, inputs: []const ir.Ref, signed: std.bit_set.Static(ir.max_arguments)) !ir.Ref {
    // Both direct and indirect calls can write through an alias of a
    // by-value iterable. Only direct calls leave a binding to inspect.
    if (s.snapshot_loop) for (0..sig.count) |arg| {
        if (!sig.runtime(arg) or sig.callbacks.isSet(arg)) continue;
        const param = sig.parameter(arg);
        if (param.elem == .record and param.elem.record.hasBorrow(.writable)) return error.UnsupportedBody;
        const passing = param.passing;
        if (passing == .writable or passing.isWritableSequence() or passing.isMutableMany()) return error.UnsupportedBody;
    };
    const start = std.math.cast(ir.Ref, s.arguments.items.len) orelse return error.FunctionTooLarge;
    try s.arguments.appendSlice(s.arena, inputs);
    return s.add(.{ .width = sig.result.storage(), .kind = .{ .call = .{
        .target = target,
        .start = start,
        .len = @intCast(inputs.len),
        .signed = signed,
        .floats = sig.floats,
    } } });
}

fn contextCast(s: *Sema, i: Inst.Index, dest: Inst.Ref, obj: Local) !Local {
    const p = &s.file.program;
    const ctx = obj.incomplete_pointer;
    if (ctx.identity != null or ctx.optional) return error.TypeMismatch;
    const ptr = try pointer.decode(&p.zir, dest) orelse return error.TypeMismatch;
    if (ptr.passing != .read_only and !(ptr.passing == .writable and ctx.writable)) return error.TypeMismatch;
    const elem = try s.recordElement(ptr.elem);
    if (elem != .record) return error.TypeMismatch;
    try s.observeElement(elem);
    try s.requireAlignment(ctx.ptr, elem.record.layout.alignment);
    var result: Local = .borrowed(.{ .elem = elem, .passing = ptr.passing, .array_len = 0, .optional_c = false }, i, ctx.ptr);
    // The address can be local even when every field points into the caller.
    // Later arguments can still change those fields through the original name.
    result.record.local_projection = ctx.local;
    if (ctx.base) |base| {
        result.record.writer = base;
        result.record.borrows_local = s.locals.get(base).?.record.borrows_local;
    } else result.record.borrows_local = ctx.local;
    return result;
}

const RecordPointer = struct {
    // For an addressable record we can revisit the binding after all args.
    // For an erased pointer or a snapshot only the captured borrow survives.
    base: ?Inst.Ref,
    ty: ?*const Program.Record = null,
    writable: bool,
    local: bool,
    local_address: bool = false,
    owned: bool = false,
    owns_table: bool = false,

    fn snapshot(r: RecordValue) RecordPointer {
        if (r.contextOwner()) |base| return .{ .base = base, .writable = true, .local = false, .local_address = true };
        return .{ .base = null, .ty = r.ty, .writable = false, .local = r.borrows_local };
    }
};

fn incompleteArgument(obj: Local, ty: Program.Parameter) !ir.Ref {
    if (obj != .incomplete_pointer or ty.elem != .incomplete or obj.incomplete_pointer.identity != ty.elem.incomplete) return error.TypeMismatch;
    if (ty.passing == .writable and !obj.incomplete_pointer.writable) return error.TypeMismatch;
    return obj.incomplete_pointer.ptr;
}

fn fieldParentPtr(s: *Sema, i: Inst.Index, depth: u32) !Local {
    const p = &s.file.program;
    const ext = p.data(i).extended;
    const align_cast: Inst.FullPtrCastFlags = .{ .align_cast = true };
    if (ext.small != 0 and ext.small != @as(u5, @bitCast(align_cast))) return error.UnsupportedExpression;
    const args = p.zir.extraData(Inst.FieldParentPtr, ext.operand).data;
    const dest = try pointer.decode(&p.zir, try p.typeOperand(args.parent_ptr_type)) orelse return error.TypeMismatch;
    if (dest.passing != .writable and dest.passing != .read_only) return error.TypeMismatch;
    const elem = try s.recordElement(dest.elem);
    if (elem != .record) return error.TypeMismatch;
    const parent = elem.record;
    _ = try s.observeRecord(parent);
    const name = try s.stringArgument(args.field_name, depth + 1);
    const field = parent.fields[try parent.fieldIndex(name)];
    if (field.ty != .record) return error.TypeMismatch;
    const child = try s.infer(args.field_ptr, depth + 1, null);
    if (child != .record or child.record.borrow == .none or !child.record.ty.sameType(field.ty.record)) return error.TypeMismatch;
    if (dest.passing == .writable and child.record.borrow != .writable) return error.TypeMismatch;

    var ptr = child.record.ptr;
    if (field.offset != 0) ptr = (try s.binary(.sub_wrap, usize_type, .typed(usize_type, ptr), .{ .literal = field.offset })).value.ref;
    // Auto-layout fields only guarantee their own alignment, even at offset zero.
    if (parent.layout.alignment > field.ty.record.layout.alignment) {
        if (ext.small == 0) return error.TypeMismatch;
        try s.requireAlignment(ptr, parent.layout.alignment);
    }
    return .{ .record = .{
        .ty = parent,
        .ptr = ptr,
        .writer = child.record.writer,
        .borrow = if (dest.passing == .writable) .writable else .read_only,
        .local_projection = child.record.local_projection,
        .borrows_local = child.record.borrows_local,
    } };
}

const RecordAddress = struct { ptr: ir.Ref, base: ?Inst.Ref = null, local: bool = false };

fn recordAddress(s: *Sema, arg: Inst.Ref, elem: Program.Element, writable: bool, optional: bool, depth: u32) !RecordAddress {
    if (optional and arg == .null_value) return .{ .ptr = try s.coerce(.{ .literal = 0 }, usize_type) };
    const p = &s.file.program;
    const address = arg.toIndex() orelse return error.TypeMismatch;
    if (elem == .record and (p.tag(address) == .field_ptr or p.tag(address) == .as_node or p.tag(address) == .extended)) {
        const obj = try s.infer(arg, depth + 1, null);
        if (obj != .record or obj.record.borrow == .none or !obj.record.ty.sameType(elem.record)) return error.TypeMismatch;
        if (writable and obj.record.borrow != .writable) return error.TypeMismatch;
        return .{ .ptr = obj.record.ptr, .base = obj.record.writer, .local = obj.record.local_projection or obj.record.borrows_local };
    }
    const base = switch (p.tag(address)) {
        .alloc_mut, .resolve_inferred_alloc, .param, .as_node, .field_ptr_load => arg,
        .make_ptr_const => if (!writable) arg else return error.TypeMismatch,
        .ref => if (!writable) p.data(address).un_tok.operand else return error.TypeMismatch,
        else => return error.TypeMismatch,
    };
    const obj = s.locals.get(base) orelse if (p.tag(address) == .field_ptr_load) try s.infer(arg, depth + 1, null) else return error.TypeMismatch;
    if (obj == .incomplete_pointer) {
        const ctx = obj.incomplete_pointer;
        if (base != arg or elem != .incomplete or ctx.identity != elem.incomplete or (writable and !ctx.writable) or (ctx.optional and !optional)) return error.TypeMismatch;
        return .{ .ptr = ctx.ptr, .base = ctx.base, .local = ctx.local };
    }
    if (obj != .record) return error.TypeMismatch;
    const r = obj.record;
    if (p.tag(address) == .field_ptr_load) {
        if (elem != .record or r.ty != elem.record or r.borrow != .immutable_data or writable) return error.TypeMismatch;
        return .{ .ptr = r.ptr };
    }
    if (if (elem == .record) r.ty != elem.record else elem.incomplete != null) return error.TypeMismatch;
    if ((r.borrow != .none) != (p.tag(address) == .param or p.tag(address) == .as_node)) return error.TypeMismatch;
    if (writable and !r.writable(base)) return error.TypeMismatch;
    return .{ .ptr = r.ptr, .base = r.writer orelse base, .local = r.borrow == .none or r.local_projection or r.borrows_local };
}

const CallBorrow = struct { local: bool, context_owner: ?Inst.Ref, check: ?Location };

const LocalArguments = call_borrow.LocalArguments;

fn includeSequence(s: *const Sema, local: *LocalArguments, arg: Inst.Ref, seq: Sequence) void {
    if (seq.elem == .slice and seq.writer != .none) local.writable_table = true;
    const table = seq.local_storage and seq.nonlocal_children;
    const named = table and s.locals.contains(arg);
    local.include(.{
        .local = seq.local_storage,
        .nonlocal_children = seq.nonlocal_children,
        .named = named,
        .initializer = table and !named and s.file.program.tag(arg.toIndex().?) == .array_init_ref,
    });
}

fn finishBorrows(s: *Sema, records: []RecordPointer, local: LocalArguments, result: ?*const Program.Record) !CallBorrow {
    var sources = local;
    // A later argument may call a setter on an earlier pointer's target,
    // even when the callee reads it through a const pointer.
    for (records) |*arg| {
        if (arg.base) |base| {
            const r = &s.locals.getPtr(base).?.record;
            arg.ty = r.ty;
            arg.local = r.borrows_local;
            arg.owned = r.borrow == .none;
            // A writable call can replace the table. A back edge can make
            // that replacement visible even before the first use we see.
            arg.owns_table = r.owns_table and !s.in_loop;
            if (arg.writable) r.owns_table = false;
        }
        // A callee can return or publish a view of the record's own bytes
        // even when none of its descriptors point into this frame.
        if (arg.local_address and arg.ty != null and arg.ty.?.hasInlineArray()) sources.data = true;
    }
    const plan = try call_borrow.plan(records, sources, result);
    var check: ?Location = null;
    if (plan.check_table and s.query_depth == 0) check = .{ .line = s.debugLine().?, .column = s.location.column };
    var marks = plan.mark.iterator(.{});
    while (marks.next()) |i| {
        s.locals.getPtr(records[i].base.?).?.record.borrowLocal(s.in_loop) catch |err| {
            // A caller-owned record or a loop back edge cannot acquire a
            // local borrow. Delay this decision until every target is known.
            if (s.evaluation.depth != 0) return err;
            if (s.query_depth == 0) check = .{ .line = s.debugLine().?, .column = s.location.column };
        };
    }
    return .{ .local = plan.local, .context_owner = if (plan.owns_context) records[0].base else null, .check = check };
}

const CallOperand = struct {
    call: Inst.Index,
    ref: Inst.Ref,
    index: usize,
    skip: u8 = 0,
    tuple_nodes: []const Ast.Node.Index = &.{},
    enum_type: ?*const Enum = null,
    // Inferring an anytype can already have executed the expression.
    inferred: union(enum) { none, word: ir.Ref, record: RecordValue, sequence: Sequence, many: Many } = .none,

    fn node(op: *const CallOperand, s: *const Sema) Ast.Node.Index {
        const p = &s.file.program;
        var buf: [1]Ast.Node.Index = undefined;
        const src = p.data(op.call).pl_node.src_node.toAbsolute(s.baseline);
        const nodes = if (op.tuple_nodes.len != 0) op.tuple_nodes else p.tree.fullCall(&buf, src).?.ast.params;
        return nodes[op.index - op.skip];
    }

    fn scalar(op: *const CallOperand, s: *Sema, ty: Program.Scalar, depth: u32) !ir.Ref {
        if (op.inferred != .none) return op.inferred.word;
        return s.scalarValue(ty, op.ref, depth + 1) catch |err| {
            s.conversionFailure(s.file, op.node(s));
            if (err == error.OutOfRange) return error.ArgumentOutOfRange;
            return err;
        };
    }
};

// One call owns the words and borrow observations until its last argument
// has run. A nested call can change the contents of earlier pointer arguments.
const CallArguments = struct {
    layout: Program.CallLayout = .empty,
    inputs: [ir.max_arguments]ir.Ref = undefined,
    signed: std.bit_set.Static(ir.max_arguments) = .empty,
    placeholders: std.bit_set.Static(Program.max_parameters) = .empty,
    local: LocalArguments = .empty,
    records: [ir.max_arguments]RecordPointer = undefined,
    record_count: usize = 0,
    descriptor_table: ?Table = null,
    writable_tables: [ir.max_arguments]?Table = undefined,
    table_count: usize = 0,

    fn words(a: *CallArguments) []ir.Ref {
        return a.inputs[0..a.layout.count];
    }

    fn rememberRecord(a: *CallArguments, record: RecordPointer) void {
        a.records[a.record_count] = record;
        a.record_count += 1;
    }

    // Return the table identity for generic specialization, never an IR ref.
    fn lower(a: *CallArguments, s: *Sema, sig: *const Program.Signature, op: *const CallOperand, span: Program.CallLayout.Span, depth: u32) !?Table {
        const index = op.index;
        const arg = op.ref;
        const slot = span.start;
        if (sig.void_params.isSet(index)) {
            if (try s.infer(arg, depth + 1, null) != .void_value) return error.TypeMismatch;
            return null;
        }
        if (sig.callbacks.isSet(index)) {
            a.inputs[slot] = s.callbackArgument(arg, sig.aggregate_info[index].callback, depth) catch |err| {
                if (s.failed_decl == null and s.failed_expr == null) s.failed_expr = .{ .file = s.file, .node = op.node(s) };
                return err;
            };
            return null;
        }
        const ty = sig.parameter(index);
        if (ty.wideInteger()) |int| {
            const value = try s.wideOperand(try s.infer(arg, depth + 1, null), int);
            a.inputs[slot..][0..2].* = .{ value.lo, value.hi };
        } else if (sig.error_params.isSet(index)) {
            a.inputs[slot] = try s.errorIdentity(try s.infer(arg, depth + 1, null));
        } else if (sig.optional_pointers.isSet(index)) {
            if (ty.passing.isSlice()) {
                const seq = try s.optionalSliceValue(.{ .elem = ty.elem, .passing = ty.passing }, arg, depth + 1);
                s.includeSequence(&a.local, arg, seq);
                a.inputs[slot..][0..2].* = .{ seq.ptr, seq.len };
            } else {
                const ptr = try s.optionalSingleValue(ty.singleType(), arg, depth + 1);
                a.local.data = a.local.data or ptr.local_storage;
                a.inputs[slot] = ptr.ptr;
                if (ptr.present) |tag| a.inputs[slot + 1] = tag;
            }
        } else if (ty.passing == .minimal) {
            const value = try s.localAt(arg, depth + 1) orelse return error.TypeMismatch;
            if (value != .process or value.process.field != .minimal) return error.TypeMismatch;
            const ctx = value.process;
            a.inputs[slot..][0..4].* = .{ ctx.ptr, ctx.len, ctx.env_ptr, ctx.env_len };
        } else if (ty.passing == .writable or ty.passing == .read_only) {
            const writable = ty.passing == .writable;
            switch (ty.elem) {
                .slice => |child| {
                    const value = try s.infer(arg, depth + 1, null);
                    if (value != .descriptor) return error.TypeMismatch;
                    const desc = value.descriptor;
                    if (!std.meta.eql(desc.child, child) or (writable and !desc.writable)) return error.TypeMismatch;
                    const table = desc.table orelse return error.UnsupportedBody;
                    if (a.descriptor_table != null and a.descriptor_table != table) return error.UnsupportedBody;
                    a.descriptor_table = table;
                    if (writable) a.local.writable_table = true;
                    a.local.data = a.local.data or desc.local_storage;
                    a.inputs[slot] = desc.ptr;
                },
                .scalar => |child| {
                    const ptr = try s.pointerValue(arg, depth);
                    if (sig.result.borrowsScalar()) a.local.data = a.local.data or ptr.local_storage;
                    a.inputs[slot] = (try ptr.coerceTo(child.integer, writable)).ptr;
                },
                .record, .incomplete => {
                    const address = try s.recordAddress(arg, ty.elem, writable, false, depth);
                    a.rememberRecord(.{ .base = address.base, .writable = writable, .local = address.local, .local_address = address.local });
                    a.inputs[slot] = address.ptr;
                },
                else => return error.UnsupportedSignature,
            }
        } else if (ty.passing == .many_string) {
            const value = try s.infer(arg, depth + 1, null);
            if (value != .many_string) return error.TypeMismatch;
            a.inputs[slot] = value.many_string;
        } else if (ty.passing == .slice_string) {
            const value = try s.infer(arg, depth + 1, null);
            if (value != .process or value.process.field != .vector) return error.TypeMismatch;
            a.inputs[slot..][0..2].* = .{ value.process.ptr, value.process.len };
        } else if (ty.passing.isMany()) {
            const ptr = if (op.inferred != .none) op.inferred.many else (try s.manyArgument(arg, ty.elem, ty.passing, ty.alignment, depth + 1)).slice_ptr;
            a.local.data = a.local.data or ptr.local_storage;
            a.inputs[slot] = ptr.ptr;
        } else if (ty.passing.isSlice() or ty.passing.isArray()) {
            if (ty.elem == .type_value and s.evaluation.depth == 0) return error.RuntimeArgument;
            const seq = if (op.inferred != .none) op.inferred.sequence else if (ty.passing == .array_value)
                try s.arraySource(op.call, arg, ty.elem, ty.array_len, depth + 1)
            else
                try s.sequenceAs(arg, ty.elem, ty.passing, ty.alignment, depth + 1);
            if (seq.elem == .slice and seq.writer != .none) {
                a.writable_tables[a.table_count] = seq.descriptorTable();
                a.table_count += 1;
            }
            s.includeSequence(&a.local, arg, seq);
            a.inputs[slot] = seq.ptr;
            if (ty.passing.isSlice()) {
                a.inputs[slot + 1] = seq.len;
                if (ty.elem == .slice) return seq.descriptorTable();
            } else if (s.knownInt(.typed(usize_type, seq.len)) != ty.array_len) return error.TypeMismatch;
        } else if (ty.elem == .record) {
            const record = if (op.inferred != .none) op.inferred.record else try s.recordInput(op.call, arg, ty.elem, depth + 1);
            if (span.len != 0) {
                a.rememberRecord(.snapshot(record));
                a.inputs[slot] = try s.recordArgument(record);
            }
        } else if (op.enum_type) |e| {
            const value = try s.enumArgument(op.call, arg, depth + 1, e);
            a.inputs[slot] = (try s.enumValue(op.call, e, value)).enum_value.ref;
            if (e.tag.signedness() == .signed) a.signed.set(slot);
        } else if (ty.elem.scalar.wideOptional()) {
            const opt = try s.wideOptionalValue(ty.elem.scalar.optional, arg, depth + 1);
            a.inputs[slot..][0..2].* = .{ opt.ref, opt.status.? };
        } else {
            const scalar = ty.elem.scalar;
            // Only a known declaration can prove a literal undefined is ignored.
            a.inputs[slot] = if (arg == .undef and sig.discarded.isSet(index)) blk: {
                a.placeholders.set(index);
                break :blk try s.add(.{ .width = scalar.storage(), .kind = .{ .constant = 0 } });
            } else try op.scalar(s, scalar, depth);
            if (scalar == .integer and scalar.integer.signedness() == .signed) a.signed.set(slot);
        }
        return null;
    }

    const Output = struct { borrow: CallBorrow, owns_table: bool, result_ptr: ?ir.Ref };

    fn finish(a: *CallArguments, s: *Sema, result: ?Program.Result, payload: ?ir.Ref) !Output {
        const record = if (result) |ty| ty.recordPayload() else null;
        const exposes_table = if (record) |r| r.hasBorrow(.writable_table) else false;
        var owns_table = false;
        // An escaped alias may receive unrelated descriptors after a copy
        // back. Only a unique local table proves record ownership.
        if (exposes_table or (result != null and result.? == .descriptor_ptr)) for (a.writable_tables[0..a.table_count]) |entry| {
            const table = entry orelse continue;
            const scratch = s.scratch_tables.getPtr(table) orelse continue;
            try scratch.write(null);
            owns_table = exposes_table and a.table_count == 1 and a.record_count == 0 and a.descriptor_table == null;
        };
        const records = a.records[0..a.record_count];
        var borrow = try s.finishBorrows(records, a.local, record);
        var result_ptr: ?ir.Ref = null;
        if (result) |ty| {
            // An erased pointer may name the record itself, even when none
            // of its fields borrow local storage.
            if (ty == .optional_single) for (records) |arg| {
                borrow.local = borrow.local or arg.local_address;
            };
            if (ty.indirectLayout()) |layout| {
                const slot = try a.layout.hiddenReturn();
                result_ptr = payload orelse try s.stackSpace(layout);
                a.inputs[slot] = result_ptr.?;
            }
        }
        return .{ .borrow = borrow, .owns_table = owns_table, .result_ptr = result_ptr };
    }
};

fn indirectCall(s: *Sema, callee: FunctionPointer, call: Inst.Index, args: []const Inst.Ref, depth: u32, ctx: CallContext) !CallResult {
    const node = s.file.program.data(call).pl_node.src_node.toAbsolute(s.baseline);
    const params = try s.callbackParams(callee.signature);
    const sig = params.signature;
    const tree = s.file.program.tree;
    if (args.len != sig.count) {
        s.report(s.file, tree.tokenToSpan(tree.firstToken(node)), .{ .argument_count = .{ .expected = sig.count, .found = @intCast(args.len) } });
        return error.ArgumentCount;
    }
    var frame: CallArguments = .{};
    for (args, 0..) |arg, index| {
        const span = try sig.place(&frame.layout, index);
        _ = try frame.lower(s, sig, &.{ .call = call, .ref = arg, .index = index, .enum_type = params.enums[index] }, span, depth);
    }
    const output = try frame.finish(s, sig.result, ctx.payload);
    if (s.query_depth == 0) s.retention.calls_indirect = true;
    if (s.retention.check_indirect == null) s.retention.check_indirect = output.borrow.check;
    const raw = try s.callValue(callee.ptr, sig, frame.words(), frame.signed);
    const value = if (ctx.names != null) try s.translateErrors(sig.result, raw, sig.result.storage(), ctx) else raw;
    return .{ .emitted = .{ .ty = sig.result, .value = value, .result_ptr = output.result_ptr, .borrows_local = output.borrow.local, .context_owner = output.borrow.context_owner, .owns_table = output.owns_table } };
}

fn callResult(s: *Sema, i: Inst.Index, depth: u32, call_context: CallContext) anyerror!CallResult {
    errdefer s.expressionFailure(s.file, s.baseline, i.toRef());
    const p = &s.file.program;
    const d = p.data(i);
    var target: names.Path = undefined;
    var scope: CallScope = .lexical;
    var direct_callee: ?Inst.Ref = null;
    var fields: [names.max_fields][]const u8 = undefined;
    var receiver: ?RecordValue = null;
    var receiver_writable = false;
    var namespace_receiver: ?Local = null;
    var buf: [Program.max_parameters]Inst.Ref = undefined;
    const builtin_call = p.tag(i) == .builtin_call;
    var forced = false;
    const node = d.pl_node.src_node.toAbsolute(s.baseline);
    var builtin_buf: [2]Ast.Node.Index = undefined;
    var tuple_buf: [2]Ast.Node.Index = undefined;
    var tuple_nodes: []const Ast.Node.Index = &.{};
    const args = if (builtin_call) builtin: {
        const call = p.zir.extraData(Inst.BuiltinCall, d.pl_node.payload_index).data;
        const modifier = call.modifier.toIndex() orelse return error.UnsupportedExpression;
        if (p.tag(modifier) != .decl_literal) return error.UnsupportedExpression;
        const field = p.zir.extraData(Inst.Field, p.data(modifier).pl_node.payload_index).data;
        const mode = p.zir.nullTerminatedString(field.field_name_start);
        forced = std.mem.eql(u8, mode, "always_inline");
        if (!forced and !std.mem.eql(u8, mode, "auto")) return error.UnsupportedExpression;
        direct_callee = call.callee;
        if (call.args == .empty_tuple) break :builtin &.{};
        // Only unpack a literal at this call site. Reusing the initializer
        // of a tuple local would evaluate its operands a second time.
        const params = p.tree.builtinCallParams(&builtin_buf, node).?;
        const tuple = p.tree.fullArrayInit(&tuple_buf, params[2]) orelse return error.UnsupportedExpression;
        const tuple_inst = call.args.toIndex() orelse return error.UnsupportedExpression;
        if (p.tag(tuple_inst) != .array_init_anon) return error.UnsupportedExpression;
        tuple_nodes = tuple.ast.elements;
        if (tuple_nodes.len > buf.len) return error.UnsupportedSignature;
        break :builtin (try aggregate.arrayInit(&p.zir, tuple_inst)).operands;
    } else if (p.tag(i) == .call) direct: {
        const call = p.zir.extraData(Inst.Call, d.pl_node.payload_index);
        direct_callee = call.data.callee;
        break :direct try p.arguments(call.end, call.data.flags.args_len, &buf);
    } else field: {
        const call = p.zir.extraData(Inst.FieldCall, d.pl_node.payload_index);
        const member = p.zir.nullTerminatedString(call.data.field_name_start);
        if (try s.infoOwner(call.data.obj_ptr)) |info| {
            if (info == .pointer_info) {
                if (call.data.flags.args_len != 0) return error.ArgumentCount;
                var path: Files.Origin = .empty;
                var imports: std.ArrayList(Files.Namespace) = .empty;
                const ty = try s.files.bind(.scalar, s.arena, s.file, .init(.{ .import = "std" }, &.{ "lang", "Type" }), &imports, &path);
                try s.visit(imports.items);
                const bits = try PointerMethod.call(&ty.file.program, ty.decl, member, info.pointer_info);
                return .{ .optional_int = .{ .ty = info.pointer_info.child, .bits = bits } };
            }
        }
        if (s.namespaceOwner(call.data.obj_ptr)) |owner| {
            scope = .{ .local = try s.localOrdinal(owner) };
            target = .decl(member);
        } else if (try s.localAt(call.data.obj_ptr, depth + 1)) |local| {
            const obj = if (local == .process and local.process.field == .args) try s.processReceiver(local) else local;
            if (obj == .factory) {
                scope = .{ .factory = obj.factory };
                target = .decl(member);
                break :field try p.arguments(call.end, call.data.flags.args_len, &buf);
            }
            if (obj == .enum_type or obj == .enum_value) {
                const ty = if (obj == .enum_type) obj.enum_type else obj.enum_value.ty;
                scope = if (ty.name == null and ty.key.file == s.file) .{ .local = try s.localOrdinal(ty.key.index) } else try ty.scope(s.files);
                if (obj == .enum_value) namespace_receiver = obj;
                target = .decl(member);
                break :field try p.arguments(call.end, call.data.flags.args_len, &buf);
            }
            if (obj == .incomplete_pointer) {
                scope = .{
                    .file_namespace = s.incomplete_types.get(obj.incomplete_pointer.identity orelse return error.TypeMismatch) orelse return error.UnsupportedExpression,
                };
                namespace_receiver = obj;
                target = .decl(member);
                break :field try p.arguments(call.end, call.data.flags.args_len, &buf);
            }
            if (obj != .record) return error.UnsupportedExpression;
            for (obj.record.ty.fields) |f| {
                if (f.ty != .callback or !std.mem.eql(u8, f.name, member)) continue;
                const value = try s.recordField(obj.record, f, call.data.obj_ptr, i.toRef());
                return s.indirectCall(value.function_pointer, i, try p.arguments(call.end, call.data.flags.args_len, &buf), depth, call_context);
            }
            receiver = obj.record;
            // For `const p = &v; p.method()`, AstGen takes a ref to the
            // pointer. Check the same binding localAt found underneath it.
            const addr = call.data.obj_ptr;
            const idx = addr.toIndex() orelse return error.TypeMismatch;
            const base = if (p.tag(idx) == .ref) p.data(idx).un_tok.operand else addr;
            receiver_writable = obj.record.writable(base);
            if (obj.record.ty.local()) |factory| {
                const e = try s.symbols.create(Files.Decl.Enclosing);
                const file = s.files.by_path.get(obj.record.ty.file).?;
                e.* = .{ .source = file.declaration(factory.index).source(), .prefix = factory.local_prefix.?, .owner = factory.owner, .factory = factory, .factory_file = file };
                scope = .{ .factory = e };
                target = .decl(member);
            } else if (obj.record.ty.factory) |factory| {
                if (obj.record.ty.name.len != 0) return error.UnsupportedExpression;
                const self = if (s.caller.context(s.symbols)) |c| c.factory.record else null;
                if (obj.record.producer) |slot| {
                    scope = .{ .producer = slot };
                } else if (self != obj.record.ty) {
                    // Self calls already have the right lexical scope. A literal
                    // elsewhere has no constructor call to replay.
                    const e = try s.symbols.create(Files.Decl.Enclosing);
                    e.* = try s.factoryScope(s.files.by_path.get(obj.record.ty.file).?, factory.*);
                    scope = .{ .factory = e };
                }
                target = .decl(member);
            } else if (obj.record.ty.fileOwned()) {
                scope = .{ .file_record = try s.observeRecord(obj.record.ty) };
                target = .decl(member);
            } else {
                scope = .{ .local = try s.localOrdinal(obj.record.ty.inst) };
                target = .decl(member);
            }
        } else {
            target = try names.readLexical(&p.zir, call.data.obj_ptr, member, &fields);
            // In E.tag.method(), tag supplies the first argument.
            if (target.fields.len >= 2) {
                const tag = target.fields.len - 2;
                if (try s.namedEnum(.init(target.start, target.fields[0..tag]), true)) |ty| {
                    namespace_receiver = try s.enumValue(i, ty, .{ .enum_literal = target.fields[tag] });
                    scope = try ty.scope(s.files);
                    target = .decl(member);
                }
            }
        }
        break :field try p.arguments(call.end, call.data.flags.args_len, &buf);
    };
    if (direct_callee) |ref| {
        if (try s.findLocal(ref)) |value| {
            switch (value) {
                .function_pointer => |fp| {
                    if (builtin_call) return error.UnsupportedExpression;
                    return s.indirectCall(fp, i, args, depth, call_context);
                },
                .function_ref => |name| target = try names.read(&p.zir, name, null, &fields),
                .function => |callback_value| {
                    scope = .{ .callback = callback_value };
                    target = .decl((try s.callbackKey(callback_value)).name);
                },
                else => return error.ExpectedFunction,
            }
        } else if (localMethod(p, ref)) |method| {
            scope = .{ .local = try s.localOrdinal(method.owner) };
            target = .decl(method.name);
        } else if (ref.toIndex() != null and p.tag(ref.toIndex().?) == .decl_literal_no_coerce) {
            const field = p.zir.extraData(Inst.Field, p.data(ref.toIndex().?).pl_node.payload_index).data;
            target = .decl(p.zir.nullTerminatedString(field.field_name_start));
            const record = call_context.record;
            if (call_context.enum_type orelse try s.enumTarget(field.lhs)) |ty| {
                scope = try ty.scope(s.files);
            } else if (record != null and record.?.fileOwned()) {
                scope = .{ .file_record = try s.observeRecord(record.?) };
            } else if (record != null and p.tag(field.lhs.toIndex() orelse return error.UnsupportedExpression) == .ret_type) {
                const factory = record.?.factory orelse return error.UnsupportedExpression;
                if (factory.local_prefix != null or factory.parent != null or !std.mem.eql(u8, record.?.file, s.file.path)) return error.UnsupportedExpression;
                const e = try s.symbols.create(Files.Decl.Enclosing);
                e.* = try s.factoryScope(s.file, factory.*);
                scope = .{ .factory = e };
            } else {
                // `var x: Make(T) = .init(...)` names the factory already bound
                // by the allocation. Don't evaluate the type expression twice.
                const elem = field.lhs.toIndex() orelse return error.UnsupportedExpression;
                if (p.tag(elem) != .elem_type) return error.UnsupportedExpression;
                const alloc = (try s.resultLocationPtr(elem)).toIndex() orelse return error.UnsupportedExpression;
                if (p.tag(alloc) != .alloc_mut and p.tag(alloc) != .alloc) return error.UnsupportedExpression;
                const owner = s.locals.get(try p.typeOperand(p.data(alloc).un_node.operand)) orelse return error.UnsupportedExpression;
                if (owner != .factory) return error.TypeMismatch;
                scope = .{ .factory = owner.factory };
            }
        } else target = try names.read(&p.zir, ref, null, &fields);
    }
    target.fields = try s.arena.dupe([]const u8, target.fields);
    // The callee's namespace is reached before its arguments, even though
    // their calls precede this one in the relocation table.
    var origin: Files.Origin = .empty;
    var reached: std.ArrayList(Files.Namespace) = .empty;
    var decl = s.resolve(target, scope, &reached, &origin, if (direct_callee == null and receiver == null) &receiver else null) catch |err| switch (err) {
        error.PrivateFunction, error.UnknownFunction, error.UnknownNamespace, error.ExpectedNamespace, error.ExpectedFunction, error.NameTooDeep => |failure| {
            // A file receiver's initializer may have diagnosed its own call.
            if (s.diagnostic != null) return failure;
            var call_buf: [1]Ast.Node.Index = undefined;
            const expr = if (builtin_call) p.tree.builtinCallParams(&builtin_buf, node).?[1] else p.tree.fullCall(&call_buf, node).?.ast.fn_expr;
            return s.pathFailure(failure, s.file, expr, origin);
        },
        else => return err,
    };
    const order = s.next_order;
    s.next_order += 1;
    const callee = &decl.file.program;
    var expansion = callee.inlineBody(decl.decl);
    var params: [Program.max_parameters]Program.generic.Parameter = undefined;
    var site: Program.generic.Site = .declaration;
    const context = decl.context(s.symbols);
    const spec = callee.genericSignature(decl.decl, &params, null, context, &site) catch |err| return s.signatureFailure(decl, site, err);
    const instance = try s.symbols.alloc(Program.Argument, if (spec) |g| g.params.len else 0);
    var named: NamedParams = .{ .sema = s, .file = decl.file, .enclosing = decl.enclosing, .call = &reached };
    if (scope == .local and expansion != null and spec == null) named.inline_namespace = scope.local;
    var sig: Program.Signature = if (spec != null)
        .init(instance.len, undefined, instance)
    else
        (callee.resolveFunction(decl.decl, &.{}, expansion, &named, context, &site) catch |err| return s.signatureFailure(decl, site, err)).signature;
    // Inferred sets have no stable name table. Expand through a capture
    // until a runtime callback supplies its declared error codes.
    const fallible = if (spec) |g| g.wrapper == .fallible else sig.result.fallible();
    const codes = if (fallible) call_context.names else null;
    const ordinary = s.evaluation.depth == 0 and !forced and expansion == null;
    const returns_names = if (spec) |g| g.wrapper == .plain and g.result == .slice and g.result.slice.elem == .slice_const_u8_sentinel_0_type else false;
    // An ordinary call returns a runtime slice, not a comptime field name.
    if (returns_names and ordinary) return error.RuntimeArgument;
    const narrow = fallible and call_context.dest != null and (if (spec) |g|
        g.error_set == .none
    else
        (s.inline_depth != 0 or call_context.dest.?.members.len > 1) and sig.result.errors() == null);
    // A declared set already has stable status codes. Translate them at
    // the call site without changing how the producer is lowered.
    const stable_codes = ordinary and (if (spec) |g|
        g.error_set != .none and g.error_set != .anyerror_type
    else
        sig.result.errors() != null);
    if ((forced or (codes != null and !stable_codes) or narrow) and expansion == null) {
        if (decl.decl.linkage != .normal) return error.UnsupportedSignature;
        const func = (try callee.result(decl.decl.value_body.?)).toIndex().?;
        if (s.evaluation.depth == 0 and Program.generic.isNoInline(callee.zir, func)) return error.UnsupportedSignature;
        expansion = callee.zir.getFnInfo(func);
    }
    const skip: u8 = @intFromBool(receiver != null or namespace_receiver != null);
    if (args.len + skip != sig.count) {
        // Point at the callee, not the call node's opening parenthesis.
        s.report(s.file, p.tree.tokenToSpan(p.tree.firstToken(node)), .{ .argument_count = .{ .expected = sig.count, .found = @intCast(args.len + skip) } });
        return error.ArgumentCount;
    }
    // Infer and emit each argument once. Nested calls precede the outer
    // relocation, even when their result determines the instance.
    const argument_start = s.values.items.len;
    var frame: CallArguments = .{};
    var tuples: [Program.max_parameters][]const Local = undefined;
    var first_table: ?struct { index: usize, table: Table } = null;
    var inline_only = false;
    if (namespace_receiver) |obj| {
        if (obj == .incomplete_pointer) {
            if (spec != null or !sig.runtime(0) or sig.callbacks.isSet(0)) return error.UnsupportedSignature;
            const first = sig.parameter(0);
            if (first.passing == .value and first.elem == .record) {
                // The pointer only established namespace identity. Now that
                // the signature supplies a complete layout, snapshot it below.
                const ns = scope.file_namespace;
                const record = first.elem.record;
                if (record.inst != ns.container or !std.mem.eql(u8, record.file, s.files.by_path.keys()[ns.file])) return error.TypeMismatch;
                receiver = .{ .ty = record, .ptr = obj.incomplete_pointer.ptr, .borrow = .read_only };
            } else {
                const span = try sig.place(&frame.layout, 0);
                frame.inputs[span.start] = try incompleteArgument(obj, first);
            }
        } else if (spec) |g| {
            const param = g.params[0];
            if (!Program.Signature.namedComptime(callee, param)) return error.UnsupportedSignature;
            const expected = try s.namedType(decl.file, param.ty.ref, null);
            if (expected != .enum_type) return error.TypeMismatch;
            instance[0] = try s.comptimeEnum(i, expected.enum_type, obj);
            try sig.specialize(callee, decl.decl, param, 0, &named);
        } else {
            const expected = named.enums[0] orelse return error.TypeMismatch;
            const span = try sig.place(&frame.layout, 0);
            frame.inputs[span.start] = (try s.enumValue(i, expected, obj)).enum_value.ref;
            if (expected.tag.signedness() == .signed) frame.signed.set(span.start);
        }
    }
    if (receiver) |obj| {
        if (spec) |g| {
            const param = g.params[0];
            if (param.is_comptime or (param.ty != .ref and (param.ty != .pointer or param.ty.pointer.child != .named))) return error.UnsupportedSignature;
            instance[0] = .fixed;
            try sig.specialize(callee, decl.decl, param, 0, &named);
        }
        if (!sig.runtime(0) or sig.callbacks.isSet(0)) return error.TypeMismatch;
        const first = sig.parameter(0);
        if (first.elem != .record or first.elem.record != obj.ty or first.passing == .slice) return error.TypeMismatch;
        if (first.passing == .writable and !receiver_writable) return error.TypeMismatch;
        const span = try sig.place(&frame.layout, 0);
        if (span.len != 0) {
            frame.rememberRecord(if (first.passing == .value) .snapshot(obj) else .{
                .base = obj.writer,
                .ty = obj.ty,
                .writable = first.passing == .writable,
                .local = obj.borrows_local,
                .local_address = obj.borrow == .none or obj.local_projection,
            });
            frame.inputs[span.start] = if (first.passing == .value) try s.recordArgument(obj) else obj.ptr;
        }
    }
    for (args, skip..) |arg, index| {
        var op: CallOperand = .{ .call = i, .ref = arg, .index = index, .skip = skip, .tuple_nodes = tuple_nodes };
        if (spec) |g| {
            const param = g.params[index];
            instance[index] = if (sig.typeArgument(param)) try s.typeArgument(arg, returns_names) else if (callee.cpuParameter(param)) blk: {
                if (!try s.targetCpu(arg, .value)) return error.TypeMismatch;
                break :blk .target_cpu;
            } else if (param.isStringArgument()) blk: {
                // Computed bytes can live in scratch. The specialization
                // survives a missing file and the caller's analysis arena.
                const bytes = try s.stringArgument(arg, depth + 1);
                break :blk .{ .string = try s.symbols.dupe(u8, bytes) };
            } else if (param.ty == .prototype) blk: {
                const key = try s.functionArgument(arg, depth + 1);
                try sig.checkCallback(callee, param.ty.prototype, &try s.callbackSignature(key));
                break :blk .{ .function = key };
            } else if (Program.Signature.namedComptime(callee, param)) blk: {
                const expected = try s.namedType(decl.file, param.ty.ref, null);
                if (expected != .enum_type) return error.TypeMismatch;
                if (param.optional and arg == .null_value) break :blk .null_enum;
                const start = s.values.items.len;
                const previous = s.comptime_argument;
                defer s.comptime_argument = previous;
                s.comptime_argument = true;
                var value = try s.enumArgument(i, arg, depth + 1, expected.enum_type);
                if (param.optional and value == .optional_enum) {
                    const opt = value.optional_enum;
                    if (opt.ty != expected.enum_type) return error.TypeMismatch;
                    const bits = s.knownInt(.typed(usize_type, opt.ref)) orelse return error.RuntimeArgument;
                    if (bits == 1) {
                        try s.discardComptimeArgument(start);
                        break :blk .null_enum;
                    }
                    value = .{ .enum_value = .{ .ty = opt.ty, .ref = try s.unpackPayload(opt.ref, Program.storageWidth(opt.ty.tag)) } };
                }
                const argument = try s.comptimeEnum(i, expected.enum_type, value);
                try s.discardComptimeArgument(start);
                break :blk argument;
            } else if (param.ty == .enum_decl or callee.pointerSizeParameter(param)) blk: {
                const value = try s.enumArgument(i, arg, depth + 1, null);
                if (value != .enum_literal) return error.TypeMismatch;
                break :blk .{ .enum_arg = value.enum_literal };
            } else if (param.ty == .options) blk: {
                if (!param.is_comptime or callee != p) return error.UnsupportedSignature;
                break :blk try s.optionArgument(i, arg, param.ty.options);
            } else if (sig.isVoid(param.ty)) blk: {
                if (try s.infer(arg, depth + 1, null) != .void_value) return error.TypeMismatch;
                break :blk .void_value;
            } else if (sig.comptimeInt(param.ty))
                try s.integerArgument(arg, depth + 1, null)
            else if (sig.comptimeVector(param)) |ty|
                try s.vectorArgument(i, arg, depth + 1, ty)
            else if (sig.wideInt(callee, param)) |ty| blk: {
                break :blk s.integerArgument(arg, depth + 1, ty) catch |err| {
                    if (err != error.ArgumentOutOfRange) return err;
                    s.conversionFailure(s.file, op.node(s));
                    return err;
                };
            } else if (param.ty == .any_type) blk: {
                if (param.is_comptime) {
                    if (try s.inferredCallback(arg)) |key| break :blk .{ .function = key };
                }
                const start = s.values.items.len;
                const value = try s.inferArgument(i, arg, depth + 1);
                if (param.is_comptime and value == .float) {
                    const input = s.values.items[value.float];
                    if (input.kind != .constant) return error.RuntimeArgument;
                    try s.discardComptimeArgument(start);
                    break :blk .{ .value_arg = .{ .ty = .{ .float = input.width }, .bits = input.kind.constant } };
                }
                if (param.is_comptime and value == .function) break :blk .{ .function = try s.callbackKey(value.function) };
                if (literalNumber(value)) |n| break :blk switch (n) {
                    .small => |x| .{ .literal = x },
                    .spill => |x| .{ .spill = .{ .ty = null, .number = try x.clone(s.symbols) } },
                };
                if (value == .void_value) break :blk .void_value;
                if (param.is_comptime and value != .tuple) return error.UnsupportedSignature;
                if (value == .int_vector) {
                    inline_only = true;
                    var v = value.int_vector;
                    // Inline lanes bypass the ordinary call's runtime input slots.
                    if (ordinary) {
                        const refs = try s.arena.alloc(ir.Ref, v.refs.len);
                        for (refs, v.refs) |*dest, src| dest.* = try s.runtimeValue(src);
                        v.refs = refs;
                    }
                    break :blk .{ .inline_vector = v };
                }
                if (value == .bool_vector) {
                    inline_only = true;
                    break :blk .{ .inline_mask = value.bool_vector };
                }
                if (value == .record) {
                    if (value.record.borrow != .none or expansion != null) return error.UnsupportedSignature;
                    op.inferred = .{ .record = value.record };
                    const record = value.record.ty;
                    const file = s.files.by_path.get(record.file) orelse return error.UnsupportedSignature;
                    const symbol = if (record.factory) |f| identity: {
                        if (f.parent != null) return error.UnsupportedSignature;
                        break :identity f.local_prefix orelse (try s.factoryScope(file, f.*)).prefix;
                    } else (try file.recordTypeArgument(record.name) orelse return error.UnsupportedSignature).symbol;
                    break :blk .{ .inferred_record = .{ .record = record, .symbol = symbol } };
                }
                if (value == .slice_ptr) {
                    op.inferred = .{ .many = value.slice_ptr };
                    break :blk .{ .inferred_pointer = try value.slice_ptr.info() };
                }
                if (value == .sequence) {
                    const seq = value.sequence;
                    op.inferred = .{ .sequence = seq };
                    if (seq.array or seq.array_ptr) break :blk .{ .inferred_array = try seq.arrayInfo(s) };
                    break :blk .{ .inferred_pointer = try seq.sliceInfo() };
                }
                if (value == .tuple) {
                    tuples[index] = value.tuple;
                    var remaining: usize = 4096;
                    const nested = try s.checkTuple(value.tuple, param.is_comptime, &frame.local.data, &remaining, 0);
                    if (expansion != null or param.is_comptime or nested) {
                        inline_only = true;
                        break :blk .inline_tuple;
                    }
                    const shape = try s.symbols.alloc(Program.Argument.Field, value.tuple.len);
                    for (value.tuple, shape) |element, *field| {
                        if (element == .integer and element.integer == .literal) {
                            field.* = .{ .literal = element.integer.literal };
                            _ = try frame.layout.field(.literal);
                            continue;
                        }
                        if (element == .sequence) {
                            const seq = element.sequence;
                            if (seq.array_ptr) {
                                const slot = (try frame.layout.field(.array_ptr)).start;
                                field.* = .{ .array_ptr = try seq.arrayInfo(s) };
                                frame.inputs[slot] = seq.ptr;
                                continue;
                            }
                            const slot = (try frame.layout.field(.slice)).start;
                            field.* = .{ .slice = try seq.sliceInfo() };
                            frame.inputs[slot..][0..2].* = .{ seq.ptr, seq.len };
                            continue;
                        }
                        if (element != .integer and element != .boolean) return error.UnsupportedExpression;
                        const slot = (try frame.layout.field(.runtime)).start;
                        const ty, const ref = try element.scalarArgument();
                        field.* = .{ .runtime = ty };
                        if (ty == .integer and ty.integer.signedness() == .signed) frame.signed.set(slot);
                        frame.inputs[slot] = ref;
                    }
                    break :blk .{ .tuple = shape };
                }
                const ty, const ref = try s.localWord(value);
                op.inferred = .{ .word = ref };
                break :blk .{ .inferred = ty };
            } else if (param.is_comptime) .{ .value_arg = undefined } else .fixed;
            if (instance[index] == .inline_tuple or instance[index] == .inline_struct or instance[index] == .inline_mask or instance[index] == .inline_vector) continue;
            if (instance[index] == .fixed and wordVectorParameter(param.ty, instance)) {
                named.widened.set(index);
                sig.passing[index] = .value;
                sig.scalars[index] = .{ .integer = usize_type };
                sig.aggregate_info[index] = .{ .record = null };
            } else sig.specialize(callee, decl.decl, param, index, &named) catch |err| {
                if (err == error.MissingMember and instance[index] == .enum_arg) try s.enumDiagnostic(i, "enum has no member named '{s}'", .{instance[index].enum_arg});
                if (err != error.UnsupportedSignature) return err;
                if (instance[index] != .type_arg) return s.signatureFailure(decl, .{ .parameter = index }, err);
                // The unsupported type is supplied by the caller, not `T: type`.
                s.failed_expr = .{ .file = s.file, .node = op.node(s) };
                return err;
            };
            if (!sig.runtime(index)) {
                if (instance[index] != .value_arg or param.ty == .any_type) continue;
                // Fold simple operands here. Only calls need the interpreter.
                const scalar = sig.scalars[index];
                const start = s.values.items.len;
                const previous = s.comptime_argument;
                defer s.comptime_argument = previous;
                if (scalar == .boolean or scalar == .integer) s.comptime_argument = true;
                const input = try op.scalar(s, scalar, depth);
                const kind = s.values.items[input].kind;
                if (kind != .constant) return error.RuntimeArgument;
                try s.discardComptimeArgument(start);
                instance[index].value_arg = .{ .ty = scalar, .bits = kind.constant };
                continue;
            }
        }
        if (named.unions[index]) |u| {
            u.value = try s.unionArgument(i, arg, u.fields, depth + 1, ordinary);
            inline_only = true;
            continue;
        }
        const span = sig.place(&frame.layout, index) catch |err|
            return s.signatureFailure(decl, .{ .parameter = index }, err);
        if (named.widened.isSet(index)) {
            frame.inputs[span.start] = (try s.widenBytes(arg, depth + 1)).widened_bytes;
            inline_only = true;
        } else if (named.vectors[index]) |width| {
            const value = try s.infer(arg, depth + 1, null);
            if (value != .byte_vector or !s.matchesVector(value, width, byte)) return error.TypeMismatch;
            const operand = value.byte_vector.operand;
            if (operand.kind == .splat) named.splats.set(index);
            frame.inputs[span.start] = operand.ref;
            inline_only = true;
        } else if (named.records[index]) |record| {
            frame.inputs[span.start] = try s.packedArgument(i, arg, record, depth + 1);
        } else {
            op.enum_type = named.enums[index];
            const table = try frame.lower(s, &sig, &op, span, depth) orelse continue;
            // A generic merge may transfer descriptors in either direction
            // between two views of the same table, including a scratch copy.
            // Keep that proof in the instance key, never the caller's IR refs.
            if (spec != null and instance[index] == .fixed) {
                if (first_table) |first| {
                    if (s.shareTables(first.table, table)) {
                        instance[first.index] = .shared_table;
                        instance[index] = .shared_table;
                    }
                } else first_table = .{ .index = index, .table = table };
            }
        }
    }
    const slots = frame.layout.count;
    const kind: std.meta.Tag(CallResult) = result: {
        const g = spec orelse break :result .emitted;
        if (g.wrapper == .optional and g.result == .type_call) break :result if (slots == 0 and !inline_only) .optional_int else .emitted;
        if (g.wrapper == .optional and sig.comptimeInt(g.result)) break :result .optional_literal;
        if (g.wrapper != .plain) break :result .emitted;
        if (returns_names) break :result .field_names;
        if (g.result == .prototype) break :result .function;
        if (wordVectorParameter(g.result, instance)) {
            inline_only = true;
            break :result .widened_bytes;
        }
        if (g.result == .parameter and instance[g.result.parameter] == .type_arg and instance[g.result.parameter].type_arg == .optional_comptime_int) break :result .optional_literal;
        if (g.result == .ref and g.result.ref == .type_type) break :result .type_value;
        if (g.result == .ref) if (g.result.ref.toIndex()) |v| if (callee.tag(v) == .vector_type) break :result .vector;
        break :result if (sig.comptimeInt(g.result)) .literal else .emitted;
    };
    // Keep masks in their existing SSA carrier. Resolve the result type
    // in the same expansion, after binding the callee's parameters.
    const computed = if (inline_only and kind == .emitted and spec != null and spec.?.wrapper != .fallible and spec.?.result == .type_call) blk: {
        const call = spec.?.result.type_call;
        if (call.count != 1) return error.UnsupportedSignature;
        const arg = try call.typeArgument(callee.zir, 0);
        if (arg != .type_of or instance[arg.type_of] != .inline_mask) return error.UnsupportedSignature;
        break :blk &spec.?;
    } else null;
    if (inline_only and expansion == null) {
        const func = (try callee.result(decl.decl.value_body.?)).toIndex().?;
        if (Program.generic.isNoInline(callee.zir, func)) return error.UnsupportedSignature;
        expansion = callee.zir.getFnInfo(func);
    }
    if (kind == .type_value and decl.enclosing == null and slots == 0 and !inline_only) factory_call: {
        const index = callee.decls.getIndex(callee.zir.nullTerminatedString(decl.decl.name)) orelse break :factory_call;
        const returned = try callee.returnedStruct(index, instance) orelse break :factory_call;
        try checkFactoryArgs(instance);
        const e = try s.symbols.create(Files.Decl.Enclosing);
        e.* = try s.factoryScope(decl.file, returned);
        // Like an inline call, the returned namespace depends on the whole
        // body. Rebuild it on each revision before replaying its methods.
        if (s.evaluations.items.len >= 1024) return error.BudgetExceeded;
        try s.evaluations.append(s.arena, .{ .order = order, .reached = reached.items });
        return .{ .factory = e };
    }
    if (kind != .emitted) {
        if (kind != .widened_bytes) {
            if (slots != 0 and kind != .optional_literal and !(kind == .vector and s.evaluation.depth != 0)) return error.RuntimeArgument;
            for (frame.words()) |input| if (s.values.items[input].kind != .constant) return error.RuntimeArgument;
            for (s.values.items[argument_start..]) |v| if (v.kind != .constant) return error.RuntimeArgument;
        }
        const func = (try callee.result(decl.decl.value_body.?)).toIndex().?;
        expansion = callee.zir.getFnInfo(func);
        decl.instance = instance;
    } else if (spec) |g| {
        if (computed == null) sig.specializeResult(callee, decl.decl, g, &named, context) catch |err| return s.signatureFailure(decl, .result, err);
        if (inline_only) decl.instance = instance else decl.instantiate(s.symbols, instance) catch return error.OutOfMemory;
    }
    const runtime_result = kind == .emitted and computed == null;
    const output = frame.finish(s, if (runtime_result) sig.result else null, if (runtime_result and sig.result.fallible()) call_context.payload else null) catch |err| {
        if (err == error.UnsupportedSignature) return s.signatureFailure(decl, .result, err);
        return err;
    };
    const result_borrow = output.borrow;
    // The interpreter gives inline calls their own frame. A nested call
    // can still decide whether a try returns before a compile error.
    if (expansion != null and (codes != null or kind != .emitted or inline_only or s.evaluation.depth == 0 or s.query_depth != 0)) {
        if (s.retention.check_expanded == null) s.retention.check_expanded = result_borrow.check;
        // As for comptime, a signature alone cannot validate the caller's
        // machine code. Preserve namespace reachability without a relocation.
        if (s.inline_depth >= 16) return error.DepthExceeded;
        if (s.evaluations.items.len >= 1024) return error.BudgetExceeded;
        try s.evaluations.append(s.arena, .{ .order = order, .reached = reached.items });
        if (kind == .function) {
            if (decl.enclosing != null or instance.len == 0 or instance[0] != .type_arg) return error.UnsupportedSignature;
            for (instance[1..]) |arg| if (arg != .value_arg) return error.UnsupportedSignature;
            const key = try s.symbols.create(Program.Argument.Callback);
            key.* = .{ .file = decl.file.path, .name = callee.zir.nullTerminatedString(decl.decl.name), .factory_args = instance, .local = null };
            try sig.checkCallback(callee, spec.?.result.prototype, &try s.callbackSignature(key));
            return .{ .function = key };
        }
        // Expansion must not make ordinary runtime arguments comptime-known.
        const runtime_call = ordinary and (kind == .emitted or kind == .widened_bytes);
        if (runtime_call) {
            for (frame.words()) |*input| input.* = try s.runtimeValue(input.*);
        }
        const payload = if (kind == .optional_int) &spec.? else computed;
        // Expanded calls have no binding for checkPropagation to inspect.
        // Check inferred exits against the destination during expansion.
        if (expansion.?.inferred_error_set) switch (sig.result) {
            .error_scalar => |*r| r.errors = call_context.dest,
            .error_wide => |*r| r.errors = call_context.dest,
            .error_single => |*r| r.errors = call_context.dest,
            .error_slice => |*r| r.errors = call_context.dest,
            .error_record => |*r| r.errors = call_context.dest,
            .error_tagged => |*r| r.errors = call_context.dest,
            .error_void => sig.result.error_void = call_context.dest,
            else => unreachable,
        };
        // Expansion removes the call frame. Keep its quota charge on the
        // executed path, after the arguments and before the callee body.
        if (kind == .emitted and s.evaluation.depth != 0 and s.query_depth == 0)
            _ = try s.add(.{ .width = .byte, .kind = .comptime_call });
        var expanded = try s.expand(decl, expansion.?, &sig, &named, frame.words(), kind, &tuples, codes, payload);
        // An inferred caller also propagates declared errors that the expanded
        // body never emits. Explicit anyerror cannot be exhausted by name.
        if (codes) |set| if (!expansion.?.inferred_error_set) {
            if (sig.result.errors()) |declared| {
                for (declared.members) |name| _ = try set.code(s.evaluation.scratch, name);
            } else set.open = true;
        };
        if (expanded == .emitted) {
            if (runtime_call) expanded.emitted.value = try s.runtimeValue(expanded.emitted.value);
            expanded.emitted.borrows_local = result_borrow.local;
            expanded.emitted.context_owner = result_borrow.context_owner;
            if (named.result) |ty| return .enumResult(ty, sig.result, expanded.emitted.value);
        } else if (expanded != .widened_bytes) s.values.shrinkRetainingCapacity(argument_start);
        return expanded;
    }
    sig.discarded = frame.placeholders;
    try s.bindings.append(s.arena, .{
        .dependency = .{
            .target = target,
            .scope = scope,
            .order = order,
            .observed = .shape,
            .sequence_form = .pointer,
            .inferred_source = null,
            .assigned_from = null,
            .function_address = false,
            .check_retention = result_borrow.check,
            .kind = .{ .call = sig },
        },
        .decl = decl,
        .reached = reached.items,
    });
    const raw = try s.callValue(null, &sig, frame.words(), frame.signed);
    const value = if (codes != null) try s.translateErrors(sig.result, raw, sig.result.storage(), call_context) else raw;
    if (named.result) |ty| return .enumResult(ty, sig.result, value);
    return .{ .emitted = .{ .ty = sig.result, .value = value, .result_ptr = output.result_ptr, .borrows_local = result_borrow.local, .owns_table = output.owns_table, .context_owner = result_borrow.context_owner, .binding = s.bindings.items.len - 1 } };
}

// Only one frame writes the IR and ordered dependencies at a time. Pointer
// identities are revision-wide; bare ZIR references stay local to the file.
fn resumeOutput(s: *Sema, from: *const Sema) void {
    s.snapshot_loop = from.snapshot_loop;
    s.retention = from.retention;
    s.resolved_enums = from.resolved_enums;
    s.incomplete_types = from.incomplete_types;
    s.pointer_layouts = from.pointer_layouts;
    s.values = from.values;
    s.arguments = from.arguments;
    s.blocks = from.blocks;
    s.bindings = from.bindings;
    s.queries = from.queries;
    s.imports = from.imports;
    s.scalars = from.scalars;
    s.evaluations = from.evaluations;
    s.next_order = from.next_order;
}

fn checkFactoryArgs(instance: []const Program.Argument) !void {
    for (instance) |arg| switch (arg) {
        .record_type, .function, .options, .value_arg, .enum_arg, .null_enum => {},
        .type_arg => |ty| switch (ty) {
            .ref => |ref| if (ref.toIndex() != null) return error.UnsupportedSignature,
            .pointer => |ptr| if (ptr.size != .slice) return error.UnsupportedSignature,
            else => return error.UnsupportedSignature,
        },
        else => return error.UnsupportedSignature,
    };
}

fn expand(s: *Sema, decl: Files.Decl, info: frontend.Zir.FnInfo, sig: *Program.Signature, named: *const NamedParams, inputs: []const ir.Ref, kind: std.meta.Tag(CallResult), tuples: []const []const Local, codes: ?*ErrorNames, payload: ?*const Program.generic.Signature) !CallResult {
    var child = init(s.arena, s.symbols, s.files, decl, s.evaluation);
    child.error_names = codes;
    child.inline_depth = s.inline_depth + 1;
    // An expanded body belongs to the caller's atom, even across files.
    child.inline_line = s.debugLine();
    child.resumeOutput(s);
    defer s.resumeOutput(&child);
    const p = &decl.file.program;
    const node = decl.decl.src_node;
    child.baseline = p.tree.nodeData(node).node_and_node[0];
    child.location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(node))).?;
    errdefer {
        s.diagnostic = child.diagnostic;
        s.failed_decl = child.failedDeclaration();
        s.failed_expr = child.failed_expr;
        s.failed_stmt = child.failed_stmt;
        s.reason = child.reason;
        s.location = child.location;
        s.error_file = child.error_file orelse decl.file;
    }
    const params = info.param_body[0..sig.count];
    try child.bindInstance(params, sig, tuples);
    const body_start = child.values.items.len;
    var layout: Program.CallLayout = .empty;
    for (params, 0..) |param, index| {
        // A later argument can force expansion after a tuple already took
        // runtime slots. Bind those inputs just like a separately emitted body.
        if (decl.instance.len != 0 and decl.instance[index] == .tuple) {
            const elements = try s.arena.dupe(Local, tuples[index]);
            for (decl.instance[index].tuple, elements) |field, *element| {
                const slot = (try layout.field(field)).start;
                switch (field) {
                    .literal => {},
                    .runtime => |ty| element.* = .typed(ty, inputs[slot]),
                    .array_ptr, .slice => {
                        element.sequence.ptr = inputs[slot];
                        if (field == .slice) element.sequence.len = inputs[slot + 1];
                    },
                }
            }
            try child.locals.put(s.arena, param.toRef(), .{ .tuple = elements });
            continue;
        }
        if (!sig.runtime(index)) continue;
        if (named.unions[index]) |u| {
            try child.locals.put(s.arena, param.toRef(), u.value);
            continue;
        }
        const span = try sig.place(&layout, index);
        const slot = span.start;
        if (sig.callbacks.isSet(index)) {
            try child.locals.put(s.arena, param.toRef(), .{ .function_pointer = .{ .ptr = inputs[slot], .signature = sig.aggregate_info[index].callback } });
            continue;
        }
        const ty = sig.parameter(index);
        if (sig.optional_pointers.isSet(index)) {
            try child.locals.put(s.arena, param.toRef(), .optionalParameter(ty, param, inputs[slot], if (span.len == 2) inputs[slot + 1] else null));
            continue;
        }
        if (ty.passing == .minimal) {
            try child.locals.put(s.arena, param.toRef(), .minimal(inputs[slot..][0..4].*));
            continue;
        }
        if (ty.passing.isSlice() or ty.passing.isArray()) {
            const fixed = ty.passing.isArray();
            const len = if (fixed) try child.coerce(.{ .literal = ty.array_len }, usize_type) else inputs[slot + 1];
            try child.locals.put(s.arena, param.toRef(), .sequenceParameter(ty, param, inputs[slot], len, sig.sharedTable(index)));
            continue;
        }
        if (ty.elem == .record and ty.passing == .value) {
            const ptr = if (span.len == 0) try child.stackSpace(ty.elem.record.layout) else inputs[slot];
            try child.locals.put(s.arena, param.toRef(), .{ .record = .{ .ty = ty.elem.record, .ptr = ptr } });
            continue;
        }
        if (ty.elem != .scalar and !ty.passing.isMany() and ty.passing != .read_only and ty.passing != .writable) return error.UnsupportedSignature;
        if (ty.wideInteger()) |int| {
            try child.locals.put(s.arena, param.toRef(), .{ .wide = .{ .ty = int, .lo = inputs[slot], .hi = inputs[slot + 1] } });
            continue;
        }
        if (ty.passing == .value and ty.elem.scalar.wideOptional()) {
            try child.locals.put(s.arena, param.toRef(), .{ .optional = .{
                .ty = ty.elem.scalar.optional,
                .ref = inputs[slot],
                .status = inputs[slot + 1],
            } });
            continue;
        }
        const local: Local = if (named.widened.isSet(index))
            .{ .widened_bytes = inputs[slot] }
        else if (named.vectors[index]) |width|
            .{ .byte_vector = .{ .mask_width = width, .operand = .{ .kind = if (named.splats.isSet(index)) .splat else .address, .ref = inputs[slot] } } }
        else if (sig.error_params.isSet(index))
            .{ .error_identity = inputs[slot] }
        else if (named.enums[index]) |e|
            .{ .enum_value = .{ .ty = e, .ref = inputs[slot] } }
        else if (named.records[index]) |record|
            .{ .packed_value = .{ .ty = record, .ref = inputs[slot] } }
        else if (ty.passing == .value) .typed(ty.elem.scalar, inputs[slot]) else .borrowedParameter(ty, param, inputs[slot], sig.result);
        try child.locals.put(s.arena, param.toRef(), local);
    }
    try child.borrowParameters(params);
    if (kind == .emitted and payload != null) {
        const call_inst = payload.?.result.type_call.inst;
        const value = try child.infer(call_inst.toRef(), 0, null);
        if (value != .type_value) return error.UnsupportedSignature;
        const integer = try value.type_value.integer();
        sig.result = .{ .scalar = if (payload.?.wrapper == .optional) .{ .optional = .{ .integer = integer } } else .{ .integer = integer } };
        if (sig.result.wideOptional()) return error.UnsupportedSignature;
    }
    var buf: [2]Ast.Node.Index = undefined;
    const statements = p.tree.blockStatements(&buf, p.tree.nodeData(node).node_and_node[1]) orelse return error.UnsupportedBody;
    if (kind != .emitted) {
        // Folded results never retain references to the child's scratch IR.
        child.optional_literal_result = kind == .optional_literal;
        child.widened_result = kind == .widened_bytes;
        child.field_names_result = kind == .field_names;
        const depth = child.evaluation.depth;
        if (kind != .widened_bytes) child.evaluation.depth = @max(1, depth);
        defer child.evaluation.depth = depth;
        child.type_result = kind == .type_value;
        // Resolve the payload in the callee's scope before selecting a return arm.
        const elem = if (payload) |call| blk: {
            const ty = try child.callResult(call.result.type_call.inst, 0, .{ .names = codes });
            if (ty != .type_value) return error.TypeMismatch;
            break :blk try ty.type_value.integer();
        } else null;
        const vector = if (kind == .vector) blk: {
            const ref = info.ret_ty_body[info.ret_ty_body.len - 2];
            const args = p.storeOperands(ref);
            if (args.rhs.toIndex()) |i| if (error_flow.isCall(p.tag(i))) try child.bindLocal(args.rhs);
            break :blk (try child.boundType(ref.toRef())).vector;
        } else undefined;
        var returned: ?Inst.Ref = null;
        child.folded_return = &returned;
        if (!try child.lowerStatements(statements, info.body, .plain_void, 0)) return error.UnsupportedBody;
        const last = (returned orelse return error.UnsupportedBody).toIndex().?;
        const operand = p.data(last).un_node.operand;
        if (kind == .widened_bytes) return .{ .widened_bytes = (try child.widenBytes(operand, 0)).widened_bytes };
        if (child.type_result) if (operand.toIndex()) |inst| {
            if (error_flow.isCall(p.tag(inst))) try child.bindLocal(operand);
        };
        const result: CallResult = if (kind == .field_names) blk: {
            const value = try child.infer(operand, 0, null);
            if (value != .field_names) return error.TypeMismatch;
            break :blk .{ .field_names = value.field_names };
        } else if (kind == .vector) blk: {
            const lane = try vectorInteger(vector);
            const value = try child.infer(operand, 0, null);
            if (value != .int_vector and value != .byte_vector) return error.TypeMismatch;
            if (vectorLen(value) != vector.len or vectorInt(value) != lane) return error.TypeMismatch;
            const values = try s.arena.alloc(Literal, vector.len);
            for (values, 0..) |*n, j| n.* = child.knownInt(.typed(lane, try child.vectorLane(value, @intCast(j)))) orelse return error.RuntimeArgument;
            break :blk .{ .vector = .{ .lane = lane, .values = values } };
        } else if (kind == .type_value) blk: {
            if (operand.toIndex()) |inst| if (p.tag(inst) == .extended and p.data(inst).extended.opcode == .struct_decl) {
                if (decl.enclosing != null or inputs.len != 0) return error.UnsupportedSignature;
                try checkFactoryArgs(decl.instance);
                const index = p.decls.getIndex(p.zir.nullTerminatedString(decl.decl.name)) orelse return error.UnsupportedSignature;
                const e = try s.symbols.create(Files.Decl.Enclosing);
                e.* = try s.factoryScope(decl.file, .init(index, inst, params, decl.instance));
                break :blk .{ .factory = e };
            };
            const local = try child.typeBinding(operand);
            if (local == .factory) break :blk .{ .factory = local.factory };
            if (local != .type_value) return error.TypeMismatch;
            break :blk .{ .type_value = local.type_value };
        } else if (elem) |ty| blk: {
            const opt: Program.Payload = .{ .integer = ty };
            const bits = try child.optionalBits(try child.optionalValue(opt, operand, 0));
            break :blk .{ .optional_int = .{ .ty = ty, .bits = bits } };
        } else if (kind == .optional_literal)
            .{ .optional_literal = try child.optionalLiteral(operand, 0) }
        else
            .{ .literal = try child.comptimeInteger(try child.infer(operand, 0, null)) };
        if (result == .type_value and result.type_value != .pointer and result.type_value != .array and result.type_value != .array_pointer and result.type_value != .optional_comptime_int and !result.type_value.is(.comptime_int_type)) {
            errdefer {
                const ret = p.data(last).un_node.src_node.toAbsolute(child.baseline);
                if (p.tree.nodeData(ret).opt_node.unwrap()) |expr| child.failed_expr = .{ .file = decl.file, .node = expr };
            }
            _ = try result.type_value.scalar();
        }
        if (child.blocks.items.len != s.blocks.items.len) return error.RuntimeArgument;
        for (child.values.items[body_start..]) |v| if (v.kind != .constant) return error.RuntimeArgument;
        // Byte parameters materialize a data address during binding. A folded
        // return keeps the observation but emits no address or relocation.
        try child.queries.appendSlice(s.arena, child.bindings.items[s.bindings.items.len..]);
        child.bindings.shrinkRetainingCapacity(s.bindings.items.len);
        child.values.shrinkRetainingCapacity(s.values.items.len);
        return result;
    }
    if (sig.result.indirectLayout() != null) child.return_ptr = inputs[try layout.hiddenReturn()];
    assert(layout.count == inputs.len);
    if (sig.result == .record and sig.result.record.fields.len == 0) child.return_ptr = try child.stackSpace(sig.result.record.layout);
    child.return_enum = named.result;
    child.emitBody(statements, info.body, sig.result) catch |err| return if (err == error.UnsupportedTest) error.UnsupportedBody else err;
    try child.joinReturns(0);
    return .{ .emitted = .{ .ty = sig.result, .value = child.inline_result orelse return error.UnsupportedBody, .result_ptr = child.return_ptr } };
}

fn stringArgument(s: *Sema, arg: Inst.Ref, depth: u32) ![]const u8 {
    const p = &s.file.program;
    const i = arg.toIndex() orelse return error.TypeMismatch;
    if (p.tag(i) == .str) return p.data(i).str.get(p.zir);
    if (p.tag(i) == .decl_val) {
        var binding = try s.bindData(.decl(try p.declName(arg)), s.next_order) orelse return error.TypeMismatch;
        if (binding.dependency.kind != .string or binding.dependency.sequence_form == .array) return error.TypeMismatch;
        binding.dependency.observed = .string_bytes;
        try s.queries.append(s.arena, binding);
        s.next_order += 1;
        return binding.dependency.kind.string.bytes();
    }
    const seq = try s.sequenceArgument(arg, .{ .scalar = .{ .integer = byte } }, .slice, depth);
    // sequenceAs gives a borrowed [0]u8 an undefined address, not data.
    if (isAddress(p, i) and s.knownInt(.typed(usize_type, seq.len)) == 0) return "";
    return s.knownBytes(seq);
}

fn knownSlice(s: *Sema, rhs: Inst.Ref) !Sequence {
    const seq = try s.sequenceArgument(rhs, .{ .scalar = .{ .integer = byte } }, .slice, 0);
    _ = try s.knownBytes(seq);
    return seq;
}

fn staticAddress(s: *const Sema, ref: ir.Ref) !?struct { base: ir.Ref, offset: usize } {
    // Each subslice adds a byte offset. A fixed length alone doesn't prove a known start.
    var base = ref;
    var offset: usize = 0;
    while (true) {
        const ptr = s.values.items[base].kind;
        if (ptr == .data or ptr == .constant) return .{ .base = base, .offset = offset };
        if (ptr != .binary or ptr.binary.op != .add) return null;
        const start = s.values.items[ptr.binary.rhs].kind;
        if (start != .constant) return null;
        offset = try std.math.add(usize, offset, start.constant);
        base = ptr.binary.lhs;
    }
}

fn knownBytes(s: *Sema, seq: Sequence) ![]const u8 {
    if (!seq.elem.same(.{ .scalar = .{ .integer = byte } })) return error.TypeMismatch;
    const len = try seq.fixedLen(s);
    const addr = try s.staticAddress(seq.ptr) orelse return error.RuntimeArgument;
    const ptr = s.values.items[addr.base].kind;
    const offset = addr.offset;
    if (ptr != .data) return error.RuntimeArgument;
    const dep = &s.bindings.items[ptr.data].dependency;
    if (dep.kind != .string) return error.TypeMismatch;
    dep.observed = .string_bytes;
    const bytes = dep.kind.string.bytes();
    if (offset > bytes.len or len > bytes.len - offset) return error.IndexOutOfBounds;
    return bytes[offset..][0..len];
}

fn arrayAddress(array: Sequence) Local {
    var seq = array;
    seq.table = array.descriptorTable();
    seq.array = false;
    seq.array_ptr = true;
    return .{ .sequence = seq };
}

fn extendedAlloc(p: *const Program, i: Inst.Index) bool {
    return p.tag(i) == .extended and p.data(i).extended.opcode == .alloc;
}

fn isAddress(p: *const Program, i: Inst.Index) bool {
    return switch (p.tag(i)) {
        .extended => extendedAlloc(p, i),
        .ref, .decl_ref, .field_ptr, .make_ptr_const, .alloc_mut, .alloc_comptime_mut, .resolve_inferred_alloc, .array_init_ref, .struct_init_empty_ref_result => true,
        else => false,
    };
}

fn borrowSource(s: *Sema, arg: Inst.Ref, elem: Program.Element, depth: u32) !Local {
    const p = &s.file.program;
    const i = arg.toIndex() orelse return error.TypeMismatch;
    if (s.returnGuard(arg)) |block| {
        if (try s.guardPayload(block, s.body_result orelse return error.UnsupportedExpression, depth)) return error.UnsupportedBody;
    }
    const address = isAddress(p, i);
    // A named address already holds the pointer, even when AstGen reuses the initializer.
    if (address) if (s.locals.get(arg)) |local| {
        if (local == .sequence and local.sequence.array_ptr) return local;
    };
    // In &.{ ... }, only the destination supplies the element type.
    const value = if (p.tag(i) == .struct_init_empty_ref_result)
        try s.initArray(.{ .elem = elem, .operands = &.{}, .sentinel = null }, null, depth)
    else if (p.tag(i) == .array_init_ref) blk: {
        const init_value = try p.arrayInit(i);
        if (p.tag(init_value.ty.toIndex().?) == .validate_array_init_ref_ty)
            break :blk try s.initArray(.{ .elem = elem, .operands = init_value.operands, .sentinel = null }, null, depth);
        break :blk try s.aggregateInit(i, depth, null);
    } else if (p.tag(i) == .field_ptr_load or p.tag(i) == .as_node or p.tag(i) == .add or p.tag(i) == .sub or p.tag(i) == .array_cat)
        try s.infer(arg, depth, null)
    else
        try s.localAt(arg, depth) orelse return error.TypeMismatch;
    if ((value == .pointer or value == .slice_ptr or value == .optional_slice or value == .optional_single or value == .optional_many) and !address) return value;
    if (value != .sequence or value.sequence.array != address) return error.TypeMismatch;
    return if (address) arrayAddress(value.sequence) else value;
}

fn arrayPointerSource(s: *Sema, arg: Inst.Ref, elem: Program.Element, sentinel: ?u64, depth: u32) !Sequence {
    const single = if (elem == .scalar and elem.scalar == .integer) try s.scalarBorrow(arg, depth) else null;
    const value: Local = if (single) |ptr| .{ .pointer = ptr } else try s.borrowSource(arg, elem, depth);
    if (value == .sequence) return value.sequence;
    if (value != .pointer) return error.TypeMismatch;
    // Only a pointer-to-array destination permits *T to denote one element.
    // Zig checks the length and element type here. A sentinel on the
    // destination describes the same memory, never a new allocation.
    const ptr = value.pointer;
    return .{
        .elem = .{ .scalar = .{ .integer = ptr.ty } },
        .array = false,
        .array_ptr = true,
        .ptr = ptr.ptr,
        .len = try s.coerce(.{ .literal = 1 }, usize_type),
        .sentinel = sentinel,
        .writer = if (ptr.writable) arg else .none,
        .local_storage = ptr.local_storage,
    };
}

fn alignmentBytes(elem: Program.Element, alignment: ?std.mem.Alignment) usize {
    return if (alignment) |a| a.toByteUnits() else elem.layout().alignment;
}

fn checkAlignment(elem: Program.Element, from: ?std.mem.Alignment, to: ?std.mem.Alignment) !void {
    if (alignmentBytes(elem, to) > alignmentBytes(elem, from)) return error.TypeMismatch;
}

fn arrayFromInt(s: *Sema, dest: Inst.Index, op: Inst.Index, depth: u32) !Local {
    const p = &s.file.program;
    const ty = p.data(dest).ptr_type;
    var alignment: ?std.mem.Alignment = null;
    const child = if (ty.flags.has_align) blk: {
        const ptr = try pointer.aligned(&p.zir, ty);
        alignment = try s.explicitAlignment(ptr.alignment);
        break :blk ptr.child;
    } else (try pointer.decode(&p.zir, dest.toRef())).?.elem;
    const array = try p.arrayType(child);
    const query: LayoutQuery = .{ .sema = s, .file = s.file };
    const len = try query.length(array.len, depth);
    const elem = try query.element(array.elem_type);
    const sentinel = try query.sentinel(array, depth);
    _ = try elem.layout().array(try Program.Array.storageCount(len, sentinel));
    return .{ .sequence = .{
        .elem = elem,
        .array = false,
        .array_ptr = true,
        .ptr = try s.addressFromInt(op, if (alignment) |a| a.toByteUnits() else elem.layout().alignment, depth, false),
        .len = try s.coerce(.{ .literal = len }, usize_type),
        .alignment = alignment,
        .sentinel = sentinel,
        .writer = if (ty.flags.is_mutable) op.toRef() else .none,
    } };
}

fn addressFromInt(s: *Sema, op: Inst.Index, required: usize, depth: u32, allow_zero: bool) !ir.Ref {
    const cast = s.file.program.storeOperands(op);
    const address = try s.coerce(try s.expression(cast.rhs, depth + 1, usize_type), usize_type);
    if (!allow_zero) try s.rejectAddress(.eq, address);
    try s.requireAlignment(address, required);
    return address;
}

fn cAddress(s: *Sema, n: Operand) !ir.Ref {
    // A typed signed integer widens to isize before its bits become an address.
    const signed = n == .value and n.value.ty.signedness() == .signed;
    return s.coerce(n, if (signed) try Int.init(.signed, 64) else usize_type);
}

fn cInteger(s: *Sema, arg: Inst.Ref, depth: u32) !?Operand {
    if (arg == .null_value) return .{ .literal = 0 };
    const p = &s.file.program;
    if (p.integer(arg)) |n| return .{ .literal = n } else |_| {}
    if (s.locals.get(arg)) |local| if (local == .integer) return local.integer;
    const i = arg.toIndex() orelse return null;
    if (p.tag(i) != .load) return null;
    const base = p.data(i).un_node.operand;
    if (!s.variables.contains(base) and s.pointerAt(base) == null) return null;
    const value = try s.expression(arg, depth + 1, null);
    return value;
}

fn manyArgument(s: *Sema, arg: Inst.Ref, elem: Program.Element, passing: pointer.Passing, alignment: ?std.mem.Alignment, depth: u32) !Local {
    const writable = passing.isMutableMany();
    const terminated = passing.terminated();
    const p = &s.file.program;
    if (PointerCast.read(p, arg)) |cast| return cast.contextual(s, arg, elem, passing, alignment, depth);
    const required = alignmentBytes(elem, alignment);
    if (passing.isC()) {
        if (elem != .scalar or elem.scalar != .integer) return error.UnsupportedSignature;
        if (try s.cInteger(arg, depth)) |n| {
            const address = try s.cAddress(n);
            return .{ .slice_ptr = .{ .elem = elem, .ptr = address, .writable = writable, .is_c = true, .alignment = alignment } };
        }
        if (try s.scalarBorrow(arg, depth)) |single| {
            const borrow = try single.coerceTo(elem.scalar.integer, writable);
            try checkAlignment(elem, null, alignment);
            return .{ .slice_ptr = .{ .elem = elem, .ptr = borrow.ptr, .writable = writable, .is_c = true, .alignment = alignment, .local_storage = borrow.local_storage } };
        }
    }
    const i = arg.toIndex() orelse return error.TypeMismatch;
    if (p.tag(i) == .ptr_from_int) {
        const address = try s.addressFromInt(i, required, depth, passing.isC());
        return .{ .slice_ptr = .{ .elem = elem, .ptr = address, .writable = writable, .is_c = passing.isC(), .terminated = terminated, .alignment = alignment } };
    }
    const aligned = PointerCast.alignOperand(p, arg);
    const value = try s.borrowSource(aligned orelse arg, elem, depth);
    var ptr = switch (value) {
        .slice_ptr => |many| many,
        .optional_many => |many| if (passing.isC()) many else return error.TypeMismatch,
        .optional_single => |v| if (passing.isC() and !v.ty.is_c) Many{ .elem = v.ty.child, .ptr = v.ptr, .writable = v.ty.writable, .local_storage = v.local_storage } else return error.TypeMismatch,
        .sequence => |seq| blk: {
            // @alignCast alone cannot change a slice or array pointer to [*]T.
            if (aligned != null) return error.TypeMismatch;
            // Zig permits a sentinel slice to decay directly only when the
            // destination many pointer requires its sentinel.
            if (!terminated and !seq.array_ptr) return error.TypeMismatch;
            break :blk seq.many();
        },
        else => return error.TypeMismatch,
    };
    if (!ptr.elem.same(elem) or (writable and !ptr.writable)) return error.TypeMismatch;
    // Zig accepts a C pointer as a sentinel pointer after the non-null check below.
    if (terminated and !ptr.terminated and !ptr.is_c) return error.TypeMismatch;
    if (required > alignmentBytes(elem, ptr.alignment)) {
        if (aligned == null) return error.TypeMismatch;
        try s.requireAlignment(ptr.ptr, required);
    }
    ptr.alignment = alignment;
    ptr.writable = writable;
    ptr.terminated = terminated;
    if (ptr.is_c and !passing.isC()) try s.rejectAddress(.eq, ptr.ptr);
    ptr.is_c = passing.isC();
    return .{ .slice_ptr = ptr };
}

// Zig exempts empty slice-to-slice casts, not pointers to [0]T.
// Check zero on the empty edge without changing the returned address.
fn requireCastAlignment(s: *Sema, address: ir.Ref, slice_len: ?ir.Ref, alignment: usize) !void {
    var checked = address;
    if (slice_len) |len| {
        const zero = try s.coerce(.{ .literal = 0 }, usize_type);
        const empty = try s.compare(.eq, len, zero, usize_type);
        if (empty == .known) {
            if (empty.known) return;
        } else {
            const yes = try s.endArm(zero);
            try s.beginElse(empty.runtime);
            checked = try s.merge(empty.runtime, yes, try s.endArm(address), .qword);
        }
    }
    try s.requireAlignment(checked, alignment);
}

fn requireAlignment(s: *Sema, address: ir.Ref, alignment: usize) !void {
    if (alignment <= 1) return;
    const low = try s.binary(.bit_and, usize_type, .typed(usize_type, address), .{ .literal = alignment - 1 });
    try s.rejectAddress(.neq, try s.coerce(low, usize_type));
}

fn rejectAddress(s: *Sema, op: std.math.CompareOperator, bits: ir.Ref) !void {
    const bad = try s.compare(op, bits, try s.coerce(.{ .literal = 0 }, usize_type), usize_type);
    if (bad == .known) {
        if (bad.known) return error.OutOfRange;
        return;
    }
    try s.endTrap();
    try s.beginElse(bad.runtime);
}

fn checkSlice(src: Program.Element, mutable: bool, elem: Program.Element, writable: bool) !void {
    // Only a read-only outer view can add const to the child: otherwise
    // a store could put a read-only slice into a writable child's slot.
    if (!writable and src == .slice and elem == .slice and !elem.slice.writable and src.slice.elem == elem.slice.elem) return;
    if (!std.meta.eql(src, elem) or (writable and !mutable)) return error.TypeMismatch;
}

fn arraySource(s: *Sema, call: ?Inst.Index, arg: Inst.Ref, elem: Program.Element, len: usize, depth: u32) !Sequence {
    const p = &s.file.program;
    const i = arg.toIndex() orelse return error.TypeMismatch;
    if (isAddress(p, i)) return error.TypeMismatch;
    const value = if (try s.findLocal(arg)) |local| local else switch (p.tag(i)) {
        // A call must capture mutable arguments before evaluating the next
        // argument. A direct copy already snapshots into its destination.
        .load, .deref => blk: {
            if (call != null) break :blk try s.infer(arg, depth, null);
            const base = try s.localAt(p.data(i).un_node.operand, depth + 1) orelse return error.UnsupportedBody;
            if (p.tag(i) == .load) break :blk base;
            if (base != .sequence or !base.sequence.array_ptr or !base.sequence.elem.same(elem)) return error.TypeMismatch;
            return base.sequence;
        },
        .field_ptr_load, .as_node, .array_cat => try s.infer(arg, depth, null),
        .splat => {
            const seq = try s.arrayStorage(elem, len, null);
            try s.fillSplat(seq, i, depth);
            return seq;
        },
        .array_init => blk: {
            const array = try aggregate.arrayInit(&p.zir, i);
            if (if (call) |c| array.ty == c.toRef() else p.tag(array.ty.toIndex() orelse return error.TypeMismatch) == .array_init_elem_type)
                break :blk try s.initArray(.{ .elem = elem, .operands = array.operands, .sentinel = null }, null, depth);
            break :blk try s.aggregateInit(i, depth, null);
        },
        .struct_init_empty_result => try s.initArray(.{ .elem = elem, .operands = &.{}, .sentinel = null }, null, depth),
        else => try s.localAt(arg, depth) orelse return error.TypeMismatch,
    };
    if (value != .sequence or !value.sequence.array or !value.sequence.elem.same(elem)) return error.TypeMismatch;
    return value.sequence;
}

fn optionalSliceValue(s: *Sema, slice: Program.Result.Slice, arg: Inst.Ref, depth: u32) !Sequence {
    // A byte slice has a nonzero pointer even when empty. Initialize the
    // length on null too: callers load both words before testing presence.
    if (arg == .null_value) {
        const zero = try s.coerce(.{ .literal = 0 }, usize_type);
        return Sequence.sliceValue(slice, arg, zero, zero);
    }
    // Array addresses and pointer casts need the payload's destination type.
    if (arg.toIndex()) |i| if (isAddress(&s.file.program, i) or PointerCast.read(&s.file.program, arg) != null)
        return s.sequenceAs(arg, slice.elem, slice.passing, slice.alignment, depth);
    const value = try s.borrowSource(arg, slice.elem, depth);
    return s.coerceSequence(arg, switch (value) {
        .sequence, .optional_slice => |seq| seq,
        else => return error.TypeMismatch,
    }, slice.elem, slice.passing, slice.alignment);
}

fn sequenceArgument(s: *Sema, arg: Inst.Ref, elem: Program.Element, passing: pointer.Passing, depth: u32) !Sequence {
    return s.sequenceAs(arg, elem, passing, null, depth);
}

fn sequenceAs(s: *Sema, arg: Inst.Ref, elem: Program.Element, passing: pointer.Passing, alignment: ?std.mem.Alignment, depth: u32) !Sequence {
    const p = &s.file.program;
    if (arg.toIndex()) |i| if (p.tag(i) == .block and passing.isSlice() and !s.locals.contains(arg) and s.returnGuard(arg) == null) {
        if (depth >= 64) return error.ExpressionTooDeep;
        const value = try s.conditionalValue(i, depth, null, .{ .elem = elem, .passing = passing, .alignment = alignment });
        if (value != .sequence or value.sequence.array) return error.TypeMismatch;
        return s.coerceSequence(arg, value.sequence, elem, passing, alignment);
    };
    if (PointerCast.read(p, arg)) |cast| return (try cast.contextual(s, arg, elem, passing, alignment, depth)).sequence;
    if (passing.isArray()) return s.coerceSequence(arg, try s.arrayPointerSource(arg, elem, null, depth), elem, passing, alignment);
    const aligned = if (passing.isSlice()) PointerCast.alignOperand(p, arg) else null;
    var value = try s.borrowSource(aligned orelse arg, elem, depth);
    if (value != .sequence) return error.TypeMismatch;
    if (aligned != null) {
        const seq = &value.sequence;
        const required = alignmentBytes(elem, alignment);
        if (required > alignmentBytes(seq.elem, seq.alignment))
            try s.requireCastAlignment(seq.ptr, if (seq.array_ptr) null else seq.len, required);
        // The cast produces a slice. Even *const [0]T must retain const.
        seq.array_ptr = false;
        seq.alignment = alignment;
    }
    const writable = passing.isWritableSequence();
    // A pointer to a sentinel-free [0]T needs no storage. Do not let a
    // stack address escape or apply this coercion to an empty subslice.
    if (passing.isSlice() and !passing.terminated() and value.sequence.array_ptr and value.sequence.sentinel == null and isAddress(p, arg.toIndex().?) and
        s.knownInt(.typed(usize_type, value.sequence.len)) == 0 and value.sequence.elem.same(elem))
    {
        // Linux checks the address even for a zero-byte write.
        const boundary = alignmentBytes(elem, alignment);
        return .{
            .elem = elem,
            .array = false,
            .ptr = try s.stackSpace(.{ .size = 0, .alignment = @intCast(boundary) }),
            .len = value.sequence.len,
            .alignment = alignment,
            .writer = if (writable) arg else .none,
        };
    }
    return s.coerceSequence(arg, value.sequence, elem, passing, alignment);
}

fn coerceSequence(s: *Sema, arg: Inst.Ref, source: Sequence, elem: Program.Element, passing: pointer.Passing, alignment: ?std.mem.Alignment) !Sequence {
    const writable = passing.isWritableSequence();
    var seq = source;
    // A plain slice of a [0]T exposes no elements, even when the array
    // has a sentinel. A const slice with a known zero length is still const.
    const empty = seq.array_ptr and passing.isSlice() and !passing.terminated() and
        s.knownInt(.typed(usize_type, seq.len)) == 0;
    if (writable and empty) seq.writer = arg;
    try checkSlice(seq.elem, seq.writer != .none, elem, writable);
    if (passing.isArray() and !source.array_ptr) return error.TypeMismatch;
    seq.elem = elem;
    seq.array_ptr = passing.isArray();
    if (!empty) try checkAlignment(elem, seq.alignment, alignment);
    seq.alignment = alignment;
    if (passing.terminated() and seq.sentinel != 0) return error.TypeMismatch;
    if (!passing.terminated()) seq.sentinel = null;
    if (!writable) seq.writer = .none;
    return seq;
}

fn diagnosticInt(ty: Int) Reason.Integer {
    return .{ .bits = ty.bits(), .signed = ty.signedness() == .signed };
}

fn scalarFailure(s: *Sema, err: anyerror, expected: Program.Scalar, ref: Inst.Ref) anyerror {
    if (s.diagnostic != null or s.error_file != null) return err;
    switch (err) {
        error.UnsupportedCondition, error.UnsupportedExpression, error.TypeMismatch => {
            if (s.scalarMismatch(expected, ref)) |reason| {
                s.reason = reason;
                if (reason == .wide_out_of_range) return error.OutOfRange;
                if (reason == .narrowing) return error.NarrowingReturn;
            }
        },
        else => {},
    }
    return err;
}

// Diagnose only known mismatches. Never evaluate an operand again to
// discover its type, or turn unsupported syntax into a conversion error.
fn scalarMismatch(s: *const Sema, expected: Program.Scalar, ref: Inst.Ref) ?Reason {
    const p = &s.file.program;
    const local = if (s.rejected) |r| (if (r.ref == ref) r.value else return null) else s.locals.get(ref);
    const found: Program.Scalar = if (local) |value| switch (value) {
        .boolean => .boolean,
        .integer => |n| if (n == .value) .{ .integer = n.value.ty } else return .{ .expected_bool = null },
        .wide => |w| if (expected == .integer) return narrowing(w.ty, expected.integer) else .{ .integer = w.ty },
        .spill => return if (expected == .integer) .{ .wide_out_of_range = .{ .bits = expected.integer.bits(), .signed = expected.integer.signedness() == .signed } } else null,
        else => return null,
    } else if (ref.toIndex()) |i| switch (p.tag(i)) {
        .bool_not, .bool_br_and, .bool_br_or, .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte, .has_decl => .boolean,
        .extended => if (p.data(i).extended.opcode == .in_comptime) .boolean else return null,
        .as_node => blk: {
            const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
            break :blk s.localScalar(p.typeValue(cast.dest_type)) catch return null;
        },
        .load => (s.variables.get(p.data(i).un_node.operand) orelse return null).ty,
        .int, .negate => {
            _ = p.integer(ref) catch return null;
            return if (expected == .boolean) .{ .expected_bool = null } else null;
        },
        else => return null,
    } else switch (ref) {
        .bool_true, .bool_false => .boolean,
        .zero, .one, .negative_one => return if (expected == .boolean) .{ .expected_bool = null } else null,
        .zero_u1, .one_u1 => .{ .integer = p.countType(.u1_type).? },
        .zero_u8, .one_u8 => .{ .integer = byte },
        .zero_usize, .one_usize => .{ .integer = usize_type },
        else => return null,
    };
    if (expected == .boolean and found == .integer) return .{ .expected_bool = diagnosticInt(found.integer) };
    if (expected == .integer and found == .boolean) return .{ .found_bool = diagnosticInt(expected.integer) };
    return null;
}

fn pointerAttrs(info: Local) !pointer.Attributes {
    return switch (info) {
        .pointer_info => |ptr| ptr.attrs,
        .array_pointer_info => |array| .{ .is_const = array.mode == .read_only, .allow_zero = false, .alignment = array.alignment },
        else => error.TypeMismatch,
    };
}

fn pointerSize(info: Local) !pointer.Size {
    return switch (info) {
        .pointer_info => |ptr| ptr.size,
        .array_pointer_info => .one,
        else => error.TypeMismatch,
    };
}

fn typeInfoField(s: *Sema, field: Inst.Field) !?Local {
    const p = &s.file.program;
    const name = p.zir.nullTerminatedString(field.field_name_start);
    const lhs = field.lhs.toIndex() orelse return null;
    if (p.tag(lhs) != .ref) return null;
    const binding = if (s.locals.get(p.data(lhs).un_tok.operand)) |local|
        if (local == .type_info) local.type_info.* else return null
    else
        try s.typeBinding(p.typeInfoOperand(field) orelse return null);
    if (!std.mem.eql(u8, name, @tagName(try typeId(binding)))) return error.TypeMismatch;
    const payload = try infoPayload(binding);
    return payload;
}

fn infoPayload(binding: Local) !Local {
    if (binding == .struct_type) return .{ .struct_info = binding.struct_type };
    if (binding != .type_value) return error.UnsupportedExpression;
    return switch (binding.type_value) {
        .vector => |v| .{ .vector_info = v },
        .array => |a| .{ .array_info = a },
        .pointer => |ptr| .{ .pointer_info = ptr },
        .array_pointer => |array| .{ .array_pointer_info = array },
        else => .{ .numeric_info = try NumericInfo.init(binding.type_value) },
    };
}

fn infoOwner(s: *Sema, ref: Inst.Ref) !?Local {
    const ptr = ref.toIndex() orelse return null;
    const p = &s.file.program;
    if (p.tag(ptr) == .field_ptr) return s.typeInfoField(p.zir.extraData(Inst.Field, p.data(ptr).pl_node.payload_index).data);
    if (p.tag(ptr) != .ref) return null;
    const value = try s.findLocal(p.data(ptr).un_tok.operand) orelse return null;
    return if (value == .numeric_info or value == .vector_info or value == .array_info or value == .pointer_info or value == .array_pointer_info or value == .struct_info) value else null;
}

// Startup passes the table in two words. Only a method call needs its
// nominal record type, resolved from the field in the entry declaration.
fn processReceiver(s: *Sema, obj: Local) !Local {
    var reached: std.ArrayList(Files.Namespace) = .empty;
    const decl = try s.files.minimalDecl(s.arena, &reached);
    const p = &decl.file.program;
    const root = try p.result(decl.decl.value_body orelse return error.UnsupportedEntry);
    const owner = namespace.structIndex(&p.zir, root) orelse return error.UnsupportedEntry;
    var it = p.zir.getStructDecl(owner).iterateFields();
    while (it.next()) |field| {
        if (!std.mem.eql(u8, p.zir.nullTerminatedString(field.name), @tagName(obj.process.field))) continue;
        const body = field.type_body;
        if (body.len != 2 or try p.result(body) != body[0].toRef()) return error.UnsupportedSignature;
        var fields: [names.max_fields][]const u8 = undefined;
        const path = try names.read(&p.zir, body[0].toRef(), null, &fields);
        var origin: Files.Origin = .empty;
        const ns = try s.files.bind(.alias, s.arena, decl.file, path, &reached, &origin) orelse return error.UnsupportedSignature;
        if (ns.container != .main_struct_inst) return error.UnsupportedSignature;
        const file = s.files.by_path.values()[ns.file];
        const record = try file.program.recordType(ns.container) orelse return error.UnsupportedSignature;
        if (record.fields.len != 1 or record.fields[0].ty != .slice_string) return error.TypeMismatch;
        try s.visit(reached.items);
        const ptr = try s.stackSpace(record.layout);
        try s.storePair(ptr, 0, obj.process.ptr, obj.process.len);
        return .{ .record = .{ .ty = record, .ptr = ptr } };
    }
    return error.MissingMember;
}

fn processField(obj: Local, name: []const u8) !Local {
    var value = obj.process;
    if (value.field == .vector and std.mem.eql(u8, name, "ptr")) return .{ .many_string = value.ptr };
    value.field = switch (value.field) {
        .minimal => blk: {
            if (std.mem.eql(u8, name, "args")) break :blk .args;
            if (!std.mem.eql(u8, name, "environ")) return error.UnsupportedExpression;
            value.ptr = value.env_ptr;
            value.len = value.env_len;
            break :blk .environ;
        },
        .args => if (std.mem.eql(u8, name, "vector")) .vector else return error.UnsupportedExpression,
        .environ => if (std.mem.eql(u8, name, "block")) .block else return error.UnsupportedExpression,
        .block => if (std.mem.eql(u8, name, "slice")) .slice else return error.UnsupportedExpression,
        .vector, .slice => if (std.mem.eql(u8, name, "len")) return .typed(.{ .integer = usize_type }, value.len) else return error.UnsupportedExpression,
    };
    return .{ .process = value };
}

fn importedData(s: *Sema, ref: Inst.Ref) !?Local {
    var fields: [names.max_fields][]const u8 = undefined;
    var target = names.read(&s.file.program.zir, ref, null, &fields) catch return null;
    var reached: std.ArrayList(Files.Namespace) = .empty;
    const found = try s.importedDecl(target, &reached) orelse return null;
    if (try s.fileLiteral(found, reached.items)) |local| return local;
    var binding = try s.dataBinding(target, .lexical, s.next_order, found.file.declaration(found.index orelse return null), reached) orelse return null;
    target.fields = try s.arena.dupe([]const u8, target.fields);
    binding.dependency.target = target;
    const value = try s.dataLocal(binding);
    return value;
}

fn fieldLocal(s: *Sema, i: Inst.Index, depth: u32) anyerror!Local {
    const p = &s.file.program;
    const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
    if (try s.siblingType(i)) |ty| return ty;
    // Keep the returned namespace in the evaluation that owns its captures.
    // Only the selected value crosses back into the argument list.
    if (s.comptime_argument) if (field.lhs.toIndex()) |lhs| {
        const base = if (p.tag(lhs) == .ref) p.data(lhs).un_tok.operand else field.lhs;
        if (base.toIndex()) |call| if (error_flow.isCall(p.tag(call))) return s.comptimeValue(i);
    };
    if (try s.localMemberValue(i, field)) |value| return value;
    const name = p.zir.nullTerminatedString(field.field_name_start);
    if (std.mem.eql(u8, name, "cpu") and try s.targetCpu(i.toRef(), .value)) return .target_cpu;
    if (try s.typeInfoField(field)) |info| return info;
    if (try s.infoOwner(field.lhs)) |info| {
        if (info == .struct_info) {
            if (std.mem.eql(u8, name, "is_tuple")) return .{ .boolean = try s.add(try s.constant(@intFromBool(info.struct_info == .tuple), byte)) };
            if (std.mem.eql(u8, name, "field_names")) return .{ .field_names = info.struct_info };
            return error.UnsupportedExpression;
        }
        if (info == .pointer_info or info == .array_pointer_info) {
            if (info == .pointer_info and std.mem.eql(u8, name, "child")) return integerTypeValue(info.pointer_info.child);
            if (std.mem.eql(u8, name, "size")) return .{ .pointer_size = try pointerSize(info) };
            if (std.mem.eql(u8, name, "sentinel_ptr")) return .{ .sentinel_ptr = info == .pointer_info and info.pointer_info.terminated };
            if (std.mem.eql(u8, name, "attrs")) return .{ .pointer_attrs = try pointerAttrs(info) };
            return error.UnsupportedExpression;
        }
        if (info == .array_info) {
            const a = info.array_info;
            if (std.mem.eql(u8, name, "len")) return .{ .integer = .{ .literal = a.ty.len } };
            if (std.mem.eql(u8, name, "sentinel_ptr")) return .{ .sentinel_ptr = a.sentinel != null };
            if (!std.mem.eql(u8, name, "child")) return error.UnsupportedExpression;
            return .{ .type_value = try scalarTypeValue(a.ty.elem) };
        }
        if (info == .vector_info) {
            if (std.mem.eql(u8, name, "child")) return .{ .type_value = info.vector_info.lane.child() };
            if (std.mem.eql(u8, name, "len")) return .{ .integer = .{ .literal = info.vector_info.len } };
            return error.UnsupportedExpression;
        }
        const ty = info.numeric_info;
        if (std.mem.eql(u8, name, "signedness")) return .{ .signedness = ty.signedness orelse return error.UnsupportedExpression };
        if (!std.mem.eql(u8, name, "bits")) return error.UnsupportedExpression;
        const bits = try Program.intType(.u16_type);
        return .{ .integer = Operand.typed(bits, try s.add(try s.constant(ty.bits, bits))) };
    }
    if (try s.enumTarget(field.lhs)) |ty| return s.enumValue(i, ty, .{ .enum_literal = name });
    const obj = if (s.variables.contains(field.lhs)) try s.loadVariable(field.lhs) else try s.localAt(field.lhs, depth + 1) orelse return s.rootLocal(i);
    if (obj == .factory) {
        const file = obj.factory.factory_file.?;
        const f = obj.factory.factory.?;
        const owner = &file.program;
        const index = try names.findMember(&owner.zir, f.scope, owner.zir.typeDecls(f.owner), name) orelse return error.MissingMember;
        const decl = owner.zir.getDeclaration(index);
        if (file != s.file and !decl.is_pub) return error.PrivateFunction;
        try owner.checkDecl(decl);
        if (try s.memberType(owner, obj.factory.*, index)) |ty| return ty;
        var walk: ScalarWalk = .specialization(file, f);
        const value = try s.resolveScalar(.{ .file = file, .decl = decl, .index = null, .owner = f.owner }, &walk, 0);
        try s.visit(walk.reached.items);
        return s.scalarLocal(value);
    }
    if (obj == .packed_value) return s.packedMember(obj.packed_value.ty, obj.packed_value.ref, name);
    if (obj == .pointer_attrs) {
        if (std.mem.eql(u8, name, "allowzero")) return .{ .boolean = try s.add(try s.constant(@intFromBool(obj.pointer_attrs.allow_zero), byte)) };
        if (std.mem.eql(u8, name, "volatile")) return .{ .boolean = try s.add(try s.constant(0, byte)) };
        if (std.mem.eql(u8, name, "align")) return .{ .pointer_alignment = obj.pointer_attrs.alignment };
        if (std.mem.eql(u8, name, "const")) return .{ .boolean = try s.add(try s.constant(@intFromBool(obj.pointer_attrs.is_const), byte)) };
        return error.UnsupportedExpression;
    }
    if (obj == .process) return processField(obj, name);
    if (obj == .tuple) return s.tupleMember(obj.tuple, name);
    if (obj == .field_names and std.mem.eql(u8, name, "len")) {
        return .typed(.{ .integer = usize_type }, try s.add(try s.constant(obj.field_names.len(), usize_type)));
    }
    if (obj == .enum_type) return s.enumValue(i, obj.enum_type, .{ .enum_literal = name });
    if (obj == .sequence) {
        const seq = obj.sequence;
        if (std.mem.eql(u8, name, "len")) return .{ .integer = Operand.typed(usize_type, seq.len) };
        if (!seq.array and std.mem.eql(u8, name, "ptr")) return .{ .slice_ptr = seq.many() };
    }
    if (obj == .options) {
        for (obj.options) |item| {
            if (!std.mem.eql(u8, name, item.name)) continue;
            return switch (item.value) {
                .boolean => |v| .{ .boolean = try s.add(try s.constant(@intFromBool(v), byte)) },
                .integer => |v| .{ .integer = .typed(v.ty, try s.add(try s.constant(v.number, v.ty))) },
                .tag => |t| s.enumValue(i, try s.optionEnum(t.owner), .{ .enum_literal = t.member }),
                .optional_bytes => |v| .{ .optional_bytes = v },
            };
        }
        return error.MissingMember;
    }
    if (obj == .comptime_record) {
        const record = obj.comptime_record;
        const values = record.values orelse return error.UndefinedValue;
        return .{ .integer = .{ .literal = values[try record.fieldIndex(name)] } };
    }
    if (obj == .tagged_field or obj == .union_value) return s.loadVariant(obj, name);
    if (obj == .incomplete_pointer) {
        const ptr = obj.incomplete_pointer;
        const f = try s.pointerField(ptr.identity, name);
        if (f.value == .record) return s.recordCopy(.{ .ty = f.value.record, .ptr = try s.fieldPtr(ptr.ptr, f.offset) });
        if (f.enumeration) |e| return s.loadTag(ptr.ptr, f.offset, e);
        const field_type = try f.valueType();
        if (field_type == .optional_error) return s.loadOptionalError(ptr.ptr, f.offset, field_type.optional_error);
        if (field_type == .optional) return s.loadOptional(ptr.ptr, f.offset, field_type.optional);
        const scalar = field_type.scalar;
        return .typed(scalar, try s.add(.{ .width = scalar.storage(), .kind = .{ .load = .{ .ptr = ptr.ptr, .offset = f.offset } } }));
    }
    if (obj == .record_state) {
        const state = obj.record_state.value;
        const index = try state.ty.fieldIndex(name);
        const word = state.words.items[index];
        return .typed(state.ty.fields[index].ty.scalar, try s.add(.{ .width = word.width, .kind = .{ .constant = word.bits } }));
    }
    if (obj != .record) return error.UnsupportedExpression;
    return s.recordMember(obj.record, name, field.lhs, i.toRef());
}

fn recordMember(s: *Sema, record: RecordValue, name: []const u8, base: Inst.Ref, owner: Inst.Ref) !Local {
    const ty = record.ty;
    const member = ty.fields[try ty.fieldIndex(name)];
    const value = try s.recordField(record, member, base, owner);
    if (member.ty == .record) return s.recordCopy(value.record);
    if (value == .sequence and value.sequence.array) return s.arrayCopy(value.sequence);
    return value;
}

fn fieldPtr(s: *Sema, ptr: ir.Ref, offset: u32) !ir.Ref {
    if (offset == 0) return ptr;
    return (try s.binary(.add, usize_type, .typed(usize_type, ptr), .{ .literal = offset })).value.ref;
}

fn taggedField(record: RecordValue, member: Program.Record.Field) Local {
    return .{ .tagged_field = .{
        .ptr = record.ptr,
        .offset = member.offset,
        .ty = member.ty.tagged,
        .frozen = if (record.writer == null) record.frozen else null,
        .borrows_local = record.borrows_local,
    } };
}

fn frozenTag(obj: Local) ?usize {
    const field = obj.tagged_field;
    const output = field.frozen orelse return null;
    return @intCast(output.wordAt(field.offset + field.ty.tag_offset).bits);
}

fn loadVariant(s: *Sema, obj: Local, name: []const u8) !Local {
    if (obj == .union_value) {
        const value = obj.union_value;
        const index = value.fields.getIndex(name) orelse return error.MissingMember;
        if (index != value.active) return error.InactiveUnionField;
        return value.payload.*;
    }
    const field = obj.tagged_field;
    const tagged = field.ty;
    const index = try tagged.index(name);
    const offset = field.offset + tagged.tag_offset;
    if (frozenTag(obj)) |active| {
        if (active != index) return error.InactiveUnionField;
    } else {
        const tag = try s.add(.{ .width = .byte, .kind = .{ .load = .{ .ptr = field.ptr, .offset = offset } } });
        const failed = try s.runtimeCompare(.neq, tag, try s.coerce(.{ .literal = index }, byte), byte);
        try s.endTrap();
        try s.beginElse(failed.runtime);
    }
    return s.variantPayload(obj, index);
}

fn variantPayload(s: *Sema, obj: Local, index: usize) !Local {
    const field = obj.tagged_field;
    const tagged = field.ty;
    const pos = field.offset + tagged.payloadOffset();
    const payload = try tagged.payload(index);
    if (field.frozen) |output| if (payload != .void_value) {
        const word = output.wordAt(pos);
        if (word.bytes) |bytes| return s.comptimeBytes(bytes);
        return .typed(payload.scalar, try s.add(.{ .width = word.width, .kind = .{ .constant = word.bits } }));
    };
    return switch (payload) {
        .void_value => .void_value,
        .scalar => |ty| .typed(ty, try s.add(.{ .width = ty.storage(), .kind = .{ .load = .{ .ptr = field.ptr, .offset = pos } } })),
        .slice => |slice| .{ .sequence = .{
            .elem = slice.elem,
            .array = false,
            .ptr = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = field.ptr, .offset = pos } } }),
            .len = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = field.ptr, .offset = pos + 8 } } }),
            .local_storage = field.borrows_local,
        } },
        else => unreachable,
    };
}

fn recordField(s: *Sema, record: RecordValue, f: Program.Record.Field, base: Inst.Ref, owner: Inst.Ref) !Local {
    if (record.writer == null) if (record.frozen) |output| switch (f.ty) {
        .slice => return s.comptimeBytes(output.wordAt(f.offset).bytes.?),
        .scalar, .tag => {
            const word = output.wordAt(f.offset);
            const ref = try s.add(.{ .width = word.width, .kind = .{ .constant = word.bits } });
            if (f.ty == .scalar) return .typed(f.ty.scalar, ref);
            return .{ .enum_value = .{ .ty = try s.fieldEnum(record.ty, f.ty), .ref = ref } };
        },
        else => {},
    };
    return switch (f.ty) {
        .layout_only, .record_slice => error.UnsupportedBody,
        .tagged => if (record.writer == null) taggedField(record, f) else error.UnsupportedBody,
        .context, .optional_context => |writable| .{ .incomplete_pointer = .{
            .optional = f.ty == .optional_context,
            .identity = null,
            .ptr = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = record.ptr, .offset = f.offset } } }),
            .writable = writable,
            .local = record.borrows_local,
            .base = if (writable) record.contextOwner() else null,
        } },
        .optional_many => error.UnsupportedBody,
        .record_pointer => |pointer_field| .{ .record = .{
            .ty = try s.pointee(record.ty, pointer_field.target),
            .ptr = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = record.ptr, .offset = f.offset } } }),
            .borrow = if (pointer_field.writable) .writable else .immutable_data,
        } },
        .callback => |cb| .{ .function_pointer = .{
            .signature = try s.fieldSignature(record.ty, cb),
            .ptr = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = record.ptr, .offset = f.offset } } }),
        } },
        .record => |child| .{
            .record = .{
                .ty = child,
                .ptr = try s.fieldPtr(record.ptr, f.offset),
                .writer = record.writer,
                .borrow = if (record.writable(base)) .writable else .read_only,
                .local_projection = record.borrow == .none or record.local_projection,
                .borrows_local = record.borrows_local and child.hasBorrow(.any),
            },
        },
        .void_value => .void_value,
        .array => |a| .{ .sequence = .{
            .elem = a.element(),
            .array = true,
            .ptr = try s.fieldPtr(record.ptr, f.offset),
            .len = try s.coerce(.{ .literal = a.rows orelse a.leaf.len }, usize_type),
            .writer = if (record.writable(base)) owner else .none,
            .local_storage = record.borrow == .none or record.local_projection,
        } },
        .tag => |tag| .{ .enum_value = .{
            .ty = try s.fieldEnum(record.ty, f.ty),
            .ref = try s.add(.{ .width = Program.storageWidth(tag.ty), .kind = .{ .load = .{ .ptr = record.ptr, .offset = f.offset } } }),
        } },
        .optional => |int| try s.loadOptional(record.ptr, f.offset, int),
        .optional_error => |codes| try s.loadOptionalError(record.ptr, f.offset, codes),
        .scalar => |ty| .typed(ty, try s.add(.{ .width = ty.storage(), .kind = .{ .load = .{ .ptr = record.ptr, .offset = f.offset } } })),
        .slice_string, .slice => blk: {
            const ptr = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = record.ptr, .offset = f.offset } } });
            const len = try s.add(.{ .width = .qword, .kind = .{ .load = .{ .ptr = record.ptr, .offset = f.offset + 8 } } });
            if (f.ty == .slice_string) break :blk .strings(ptr, len);
            const slice = f.ty.slice;
            const seq: Sequence = .{
                .elem = slice.elem,
                // Separate loads of the same immutable field share a table.
                // High words 0 and 1 belong to IR bases and parameters.
                .table = if (slice.elem == .slice and record.writer == null and record.borrow == .none) @fromBackingInt((@as(u64, f.offset) + 2) << 32 | record.ptr) else null,
                .array = false,
                .ptr = ptr,
                .len = len,
                .writer = if (slice.writable) owner else .none,
                .local_storage = record.borrows_local,
            };
            break :blk if (slice.optional) .{ .optional_slice = seq } else .{ .sequence = seq };
        },
    };
}

fn extrema(s: *const Sema, operand: Operand) IntegerExtrema {
    if (s.knownInt(operand)) |n| return .known(n, operand == .literal);
    return .runtime(operand.value.ty);
}

const Extrema = struct {
    refs: []const Inst.Ref,
    minimum: bool,

    fn read(p: *const Program, i: Inst.Index) ?Extrema {
        switch (p.tag(i)) {
            .min, .max => |tag| return .{ .refs = p.zir.refSlice(p.data(i).pl_node.payload_index, 2), .minimum = tag == .min },
            .extended => {
                const ext = p.data(i).extended;
                if (ext.opcode != .min_multi and ext.opcode != .max_multi) return null;
                const extra = p.zir.extraData(Inst.NodeMultiOp, ext.operand);
                return .{ .refs = p.zir.refSlice(extra.end, ext.small), .minimum = ext.opcode == .min_multi };
            },
            else => return null,
        }
    }
};

// Keep the original bits until all peers have contributed their width. In
// particular, comparing a signaling NaN must not quiet the selected payload.
const ConstantExtrema = struct {
    width: ?ir.Width = null,
    best: ?ScalarValue = null,
    has_float: bool = false,
    untyped_ints: bool = true,

    fn number(value: ScalarValue) !f128 {
        if (value == .float) return ir.floatValue(value.float.width, value.float.bits);
        return floatLiteral(try value.number());
    }

    fn include(f: *ConstantExtrema, value: ScalarValue, minimum: bool) !void {
        if (value == .float) f.width = widerFloat(f.width orelse .word, value.float.width);
        if (value.isFloat()) f.has_float = true;
        if (value == .integer and value.integer.ty != null) f.untyped_ints = false;
        if (f.best) |prev| {
            if (prev == .integer and value == .integer) {
                const a = prev.integer.number;
                const b = value.integer.number;
                if (if (minimum) a > b else a < b) f.best = value;
                return;
            }
            const a = try number(prev);
            const b = try number(value);
            if (!std.math.isNan(a) and (std.math.isNan(b) or (if (minimum) a < b else a > b))) return;
        }
        f.best = value;
    }

    fn result(f: ConstantExtrema) !ScalarValue {
        if (f.width) |w| return .{ .float = .{ .width = w, .bits = try f.best.?.floatBits(w, false) } };
        if (f.has_float) return .literal(try number(f.best.?));
        const n = f.best.?.integer.number;
        return .{ .integer = .{ .number = n, .ty = try IntegerExtrema.known(n, f.untyped_ints).resultType() } };
    }
};

const Peer = union(enum) {
    undef: Program.Scalar,
    integer: Operand,
    float_literal: f128,
    float: ir.Ref,

    fn range(arg: Peer, s: *const Sema) IntegerExtrema {
        return if (arg == .undef) .runtime(arg.undef.integer) else s.extrema(arg.integer);
    }

    fn known(arg: Peer, s: *const Sema) ?ScalarValue {
        return switch (arg) {
            .undef => null,
            .integer => |n| .{ .integer = .{ .number = s.knownInt(n) orelse return null, .ty = null } },
            .float_literal => |x| .literal(x),
            .float => |ref| blk: {
                const v = s.values.items[ref];
                if (v.kind != .constant) return null;
                break :blk .{ .float = .{ .width = v.width, .bits = v.kind.constant } };
            },
        };
    }

    fn asFloat(arg: Peer, s: *Sema, width: ir.Width) !ir.Ref {
        if (arg == .float) return s.coerceFloat(.{ .float = arg.float }, width);
        if (arg.known(s)) |v| return s.add(.{ .width = width, .kind = .{ .constant = try v.floatBits(width, false) } });
        const input = arg.integer.value;
        const precision: u16 = switch (width) {
            inline .dword, .qword => |w| std.math.floatMantissaBits(ir.FloatType(w)) + 1,
            .byte, .word => unreachable,
        };
        const sign = input.ty.signedness();
        if (input.ty.bits() > precision + @as(u16, @intFromBool(sign == .signed))) return error.TypeMismatch;
        return s.add(.{ .width = width, .kind = .{ .float_from_int = .{ .operand = input.ref, .sign = sign } } });
    }
};

fn minMax(s: *Sema, op: Extrema, depth: u32) !Local {
    // Evaluate once, in order, before branching. A later operand may change
    // both the comparison width and whether the final type is representable.
    const args = try s.arena.alloc(Peer, op.refs.len);
    var fold: ConstantExtrema = .{};
    var dynamic = false;
    var has_undef = false;
    for (op.refs, args) |ref, *arg| {
        arg.* = switch (try s.bindingValue(ref, depth + 1)) {
            .undef => |ty| blk: {
                const scalar = try ty.scalar();
                switch (scalar) {
                    .float => |w| fold.width = widerFloat(fold.width orelse .word, w),
                    .integer => |int| if (int.bits() > 64) return error.UnsupportedExpression,
                    else => return error.TypeMismatch,
                }
                has_undef = true;
                break :blk .{ .undef = scalar };
            },
            .float => |r| blk: {
                const v = s.values.items[r];
                fold.width = widerFloat(fold.width orelse .word, v.width);
                break :blk .{ .float = r };
            },
            .float_literal => |x| blk: {
                fold.has_float = true;
                break :blk .{ .float_literal = x };
            },
            .integer => |n| .{ .integer = n },
            else => return error.TypeMismatch,
        };
        if (s.evaluation.depth != 0 and arg.* != .undef and arg.known(s) == null) dynamic = true;
    }
    if (fold.width == null and !fold.has_float) {
        var ranges = args[0].range(s);
        for (args[1..]) |arg| ranges = ranges.combine(arg.range(s), op.minimum);
        // An undefined operand contributes its full range but no comparison bits.
        if (has_undef) return .{ .undef = (try integerTypeValue((try ranges.resultType()).?)).type_value };
        return .{ .integer = try s.integerMinMax(args, ranges, op.minimum) };
    }

    // Zig reduces constants first, then uses that result as the left peer.
    // A nested call in the comptime interpreter is still a constant, so
    // defer the entire reduction to the interpreter in source order.
    var count: usize = 0;
    for (args) |arg| {
        if (arg == .undef) continue;
        const known = (if (dynamic) null else arg.known(s)) orelse {
            args[count] = arg;
            count += 1;
            continue;
        };
        try fold.include(known, op.minimum);
    }
    const width = fold.width orelse {
        if (count != 0) return error.TypeMismatch;
        if (has_undef) return .{ .undef = .{ .ref = .comptime_float_type } };
        return .{ .float_literal = @bitCast((try fold.result()).float_literal) };
    };
    if (width == .word and count != 0) return error.UnsupportedExpression;
    if (has_undef) {
        if (fold.best != null) _ = try fold.result();
        for (args[0..count]) |arg| _ = try arg.asFloat(s, width);
        return .{ .undef = try scalarTypeValue(.{ .float = width }) };
    }
    var best: ?ir.Ref = if (fold.best != null) try s.add(.{ .width = width, .kind = .{ .constant = (try fold.result()).float.bits } }) else null;
    for (args[0..count]) |arg| {
        const next = try arg.asFloat(s, width);
        best = if (best) |lhs| try s.add(.{ .width = width, .kind = .{ .float_binary = .{
            .op = if (op.minimum) .min else .max,
            .lhs = lhs,
            .rhs = next,
        } } }) else next;
    }
    return .{ .float = best.? };
}

fn integerMinMax(s: *Sema, args: []const Peer, ranges: IntegerExtrema, minimum: bool) !Operand {
    const to = try ranges.resultType() orelse return .{ .literal = ranges.result.lo };
    if (ranges.all_known or to == Program.zero_bit) return Operand.typed(to, try s.add(try s.constant(ranges.result.lo, to)));
    const ty = try ranges.inputs.comparisonType();
    const width = Program.storageWidth(ty);
    var best = try s.coerce(args[0].integer, ty);
    for (args[1..]) |arg| {
        const next = try s.coerce(arg.integer, ty);
        switch (try s.compare(if (minimum) .lt else .gt, best, next, ty)) {
            .known => |keep| if (!keep) {
                best = next;
            },
            .runtime => |split| {
                const yes = try s.endArm(best);
                try s.beginElse(split);
                const no = try s.endArm(next);
                best = try s.merge(split, yes, no, width);
            },
        }
    }
    if (width == Program.storageWidth(to)) return Operand.typed(to, best);
    return Operand.typed(to, try s.intCast(Operand.typed(ty, best), to, true));
}

fn assembly(s: *Sema, i: Inst.Index, depth: u32) !Operand {
    const p = &s.file.program;
    const ext = p.data(i).extended;
    const flags: Inst.Asm.Small = @bitCast(ext.small);
    const extra = p.zir.extraData(Inst.Asm, ext.operand);
    const tree = p.tree;
    const node = tree.fullAsm(extra.data.src_node.toAbsolute(s.baseline)) orelse return error.UnsupportedAssembly;
    if (extra.data.output_type_bits != 1) return error.UnsupportedAssembly;
    const output = p.zir.extraData(Inst.Asm.Output, extra.end);
    if (output.data.operand == .usize_type) {
        try syscall_asm.clientRequest(tree, node);
        const addr = p.zir.extraData(Inst.Asm.Input, output.end);
        const fallback = p.zir.extraData(Inst.Asm.Input, addr.end);
        const args = try s.infer(addr.data.operand, depth + 1, null);
        if (args != .sequence or !args.sequence.array_ptr) return error.UnsupportedAssembly;
        const default = try s.coerce(try s.expression(fallback.data.operand, depth + 1, usize_type), usize_type);
        return Operand.typed(usize_type, try s.add(.{ .width = .qword, .kind = .{ .client_request = .{
            .ptr = args.sequence.ptr,
            .default = default,
        } } }));
    }
    const slots = try syscall_asm.decode(tree, node);
    if (output.data.operand != .u64_type) return error.UnsupportedAssembly;

    // Evaluate in source order, then publish a contiguous register tuple.
    var inputs: [syscall_asm.max_inputs]ir.Ref = undefined;
    var cursor = output.end;
    for (slots[0..flags.inputs_len]) |slot| {
        const input = p.zir.extraData(Inst.Asm.Input, cursor);
        cursor = input.end;
        const operand = try s.expression(input.data.operand, depth + 1, null);
        if (operand == .value and operand.value.ty.bits() != 64) return error.UnsupportedAssembly;
        inputs[slot] = if (operand == .value) operand.value.ref else try s.coerce(operand, usize_type);
    }
    const start = std.math.cast(ir.Ref, s.arguments.items.len) orelse return error.FunctionTooLarge;
    try s.arguments.appendSlice(s.arena, inputs[0..flags.inputs_len]);
    return Operand.typed(ir.Width.qword.integer(), try s.add(.{ .width = .qword, .kind = .{ .syscall = .{ .start = start, .len = flags.inputs_len } } }));
}

fn integerOperand(s: *Sema, ref: Inst.Ref, local: Local) !Operand {
    if (local == .integer) return local.integer;
    if (local == .undef) return error.Uninitialized;
    s.rejected = .{ .ref = ref, .value = local };
    if (local == .void_value or local == .optional or local == .optional_literal) return error.TypeMismatch;
    if (ref.toIndex()) |i| switch (s.file.program.tag(i)) {
        .reduce, .@"try", .optional_payload_safe, .optional_payload_unsafe, .field_ptr_named_load => return error.TypeMismatch,
        else => {},
    };
    return error.UnsupportedExpression;
}

fn expression(s: *Sema, ref: Inst.Ref, depth: u32, arg_type: ?Int) anyerror!Operand {
    if (depth >= 64) return error.ExpressionTooDeep;
    if (try s.findLocal(ref)) |local| return if (local == .integer) local.integer else error.UnsupportedExpression;
    errdefer s.expressionFailure(s.file, s.baseline, ref);
    if (ref == .zero or ref == .one) return .{ .literal = @intFromBool(ref == .one) };
    if (ref == .negative_one) return .{ .literal = -1 };
    if (ref == .zero_u1 or ref == .one_u1) return Operand.typed(s.file.program.countType(.u1_type).?, try s.add(.{ .width = .byte, .kind = .{ .constant = @intFromBool(ref == .one_u1) } }));
    if (ref == .zero_u8 or ref == .one_u8) return Operand.typed(byte, try s.add(.{ .width = .byte, .kind = .{ .constant = @intFromBool(ref == .one_u8) } }));
    if (ref == .zero_usize or ref == .one_usize) return Operand.typed(usize_type, try s.add(.{ .width = .qword, .kind = .{ .constant = @intFromBool(ref == .one_usize) } }));
    const p = &s.file.program;
    const i = ref.toIndex() orelse return error.UnsupportedExpression;
    if (Extrema.read(p, i)) |op| {
        const value = try s.minMax(op, depth);
        if (value == .undef) return error.Uninitialized;
        return if (value == .integer) value.integer else error.TypeMismatch;
    }
    const d = p.data(i);
    switch (p.tag(i)) {
        .compile_error => return s.compileError(i),
        .reduce, .@"try", .optional_payload_safe, .optional_payload_unsafe, .field_ptr_named_load => {
            const value = try s.infer(ref, depth, null);
            return if (value == .integer) value.integer else error.TypeMismatch;
        },
        .int => return .{ .literal = d.int },
        .int_big => {
            const value = try s.bigLiteral(i);
            return if (value == .integer) value.integer else error.Overflow;
        },
        .int_from_ptr => {
            // Interpreter addresses are not integer constants in the target.
            if (s.evaluation.depth != 0) return error.RuntimeArgument;
            const operand = d.un_node.operand;
            if (operand.toIndex()) |idx| if (isAddress(p, idx)) {
                if (try s.functionBinding(operand, null)) |binding| return Operand.typed(usize_type, try s.dataAddress(binding));
                if (try s.localAt(operand, depth + 1)) |local| {
                    if (local == .sequence and local.sequence.array) return Operand.typed(usize_type, local.sequence.ptr);
                }
                return Operand.typed(usize_type, (try s.pointerValue(operand, depth + 1)).ptr);
            };
            const value = try s.infer(operand, depth + 1, null);
            return Operand.typed(usize_type, switch (value) {
                .function_pointer => |fp| fp.ptr,
                .slice_ptr => |ptr| ptr.ptr,
                .pointer => |ptr| ptr.ptr,
                .sequence => |seq| if (seq.array_ptr) seq.ptr else return error.TypeMismatch,
                else => return error.TypeMismatch,
            });
        },
        .backing_int, .int_from_enum => {
            const value = try s.infer(d.un_node.operand, depth + 1, null);
            if (value != .enum_value) return error.TypeMismatch;
            return Operand.typed(value.enum_value.ty.tag, value.enum_value.ref);
        },
        .size_of, .align_of, .bit_size_of, .offset_of => {
            const query: LayoutQuery = .{ .sema = s, .file = s.file };
            return .{ .literal = try query.valueOf(i, depth) };
        },
        .decl_val, .field_ptr_load => {
            const local = if (p.tag(i) == .decl_val) try s.rootLocal(i) else try s.fieldLocal(i, depth);
            if (local != .integer) {
                s.rejected = .{ .ref = ref, .value = local };
                s.reason = .constant_type_mismatch;
                return error.TypeMismatch;
            }
            return local.integer;
        },
        .block_comptime => {
            const local = try s.comptimeValue(i);
            return if (local == .integer) local.integer else error.TypeMismatch;
        },
        .load, .deref => |tag| {
            if (tag == .load) if (s.locals.get(d.un_node.operand)) |local| if (local == .integer) return local.integer;
            if (try s.fieldTarget(d.un_node.operand)) |field| {
                if (field.ty != .scalar or field.ty.scalar != .integer) return error.TypeMismatch;
                const load = try s.add(.{ .width = field.ty.scalar.storage(), .kind = .{ .load = .{ .ptr = field.ptr, .offset = field.offset } } });
                return Operand.typed(field.ty.scalar.integer, load);
            }
            if (s.pointerAt(d.un_node.operand)) |ptr| {
                const load = try s.add(.{ .width = Program.storageWidth(ptr.ty), .kind = .{ .load = .{ .ptr = ptr.ptr, .offset = 0 } } });
                return Operand.typed(ptr.ty, load);
            }
            if (tag == .deref) {
                if (s.referencedInteger(d.un_node.operand)) |value| return value;
                const base = try s.derefBase(d.un_node.operand, depth + 1) orelse return error.TypeMismatch;
                if (base != .pointer) return error.TypeMismatch;
                return (try s.loadScalar(base.pointer.ptr, .{ .integer = base.pointer.ty })).integer;
            }
            if (try s.globalAddress(d.un_node.operand)) |addr| return (try s.loadScalar(addr.ptr, addr.ty)).integer;
            const local = try s.loadVariable(d.un_node.operand);
            return if (local == .integer) local.integer else error.TypeMismatch;
        },
        .call, .field_call, .builtin_call, .elem_ptr_load => {
            const local = if (p.tag(i) == .elem_ptr_load) try s.lowerSubscript(i, depth) else try s.lowerCall(i, depth);
            return s.integerOperand(ref, local);
        },
        .extended => {
            const ext = d.extended;
            if (ext.opcode == .ret_addr) {
                // Zig 0.17.1 defines the comptime result as zero_usize.
                const folded = s.comptime_argument or s.evaluation.depth != 0;
                return Operand.typed(usize_type, try s.add(.{ .width = .qword, .kind = if (folded) .{ .constant = 0 } else .return_address }));
            }
            if (ext.opcode == .@"asm") return s.assembly(i, depth);
            return if (ext.opcode == .asm_expr) error.UnsupportedAssembly else error.UnsupportedExpression;
        },
        .int_from_bool => {
            const value = try s.boolValue(d.un_node.operand, depth + 1);
            return Operand.typed(try Int.init(.unsigned, 1), value);
        },
        .shl, .shr, .shl_exact, .shr_exact, .shl_sat => {
            const result = try s.inferShift(i, depth);
            return if (result == .integer) result.integer else error.Overflow;
        },
        .abs => return s.integerAbs(try s.expression(d.un_node.operand, depth + 1, null)),
        .negate, .negate_wrap => |tag| {
            const operand = try s.expression(d.un_node.operand, depth + 1, null);
            return s.negate(operand, tag == .negate_wrap);
        },
        .clz, .ctz, .pop_count => |tag| {
            const operand = try s.expression(d.un_node.operand, depth + 1, null);
            if (operand == .literal) {
                s.reason = .expected_fixed_integer;
                return error.UntypedBitCount;
            }
            if (operand.value.ty == Program.zero_bit) return operand;
            const count: ir.BitCount = .{
                .op = switch (tag) {
                    .clz => .clz,
                    .ctz => .ctz,
                    .pop_count => .pop_count,
                    else => unreachable,
                },
                .operand = operand.value.ref,
                .bits = @intCast(operand.value.ty.bits()),
            };
            const ty = try Int.init(.unsigned, std.math.log2_int(u8, count.bits) + 1);
            const input = s.values.items[count.operand].kind;
            return Operand.typed(ty, try s.add(.{ .width = .byte, .kind = if (input == .constant) .{ .constant = count.eval(input.constant) } else .{ .bit_count = count } }));
        },
        .byte_swap, .bit_reverse => |tag| return s.reverseBits(try s.expression(d.un_node.operand, depth + 1, null), if (tag == .byte_swap) .byte_swap else .bit_reverse),
        .bit_not => {
            const operand = try s.expression(d.un_node.operand, depth + 1, null);
            if (operand == .literal) {
                s.reason = .untyped_bit_not;
                return error.UntypedBitNot;
            }
            const ty = operand.value.ty;
            if (ty == Program.zero_bit) return operand;
            const width = s.values.items[operand.value.ref].width;
            // Signed padding tracks the sign bit, so invert it too.
            const mask = if (ty.signedness() == .signed) width.mask() else ir.lowMask(@intCast(ty.bits()));
            const inverted = try s.binary(.xor, width.integer(), .typed(width.integer(), operand.value.ref), .{ .literal = mask });
            return Operand.typed(ty, inverted.value.ref);
        },
        .add, .sub, .mul, .addwrap, .subwrap, .mulwrap, .add_sat, .sub_sat, .mul_sat, .bit_and, .bit_or, .xor, .div, .div_exact, .div_ceil, .div_floor, .div_trunc, .mod_rem, .mod, .rem => {
            const bin = p.zir.extraData(Inst.Bin, d.pl_node.payload_index).data;
            const lhs = try s.expression(bin.lhs, depth + 1, null);
            const rhs = try s.expression(bin.rhs, depth + 1, null);
            return s.arithmetic(i, p.tag(i), lhs, rhs);
        },
        .int_from_float => {
            const cast = p.zir.extraData(Inst.Bin, d.pl_node.payload_index).data;
            const to = try s.castType(try s.boundType(cast.lhs), arg_type);
            const width = Program.storageWidth(to);
            if (to.bits() != @backingInt(width)) return error.UnsupportedExpression;
            const value = try s.infer(cast.rhs, depth + 1, null);
            const x: f128 = switch (value) {
                .float_literal => |literal| literal,
                .float => |operand| blk: {
                    const input = s.values.items[operand];
                    if (input.kind == .constant) break :blk ir.floatValue(input.width, input.kind.constant);
                    return Operand.typed(to, try s.add(.{ .width = width, .kind = .{ .int_from_float = .{
                        .operand = if (input.width == .word) try s.coerceFloat(value, .dword) else operand,
                        .sign = to.signedness(),
                        .reject_nan = s.evaluation.depth != 0,
                    } } }));
                },
                else => return error.TypeMismatch,
            };
            return Operand.typed(to, try s.add(.{ .width = width, .kind = .{ .constant = try ir.intFromFloat(width, to.signedness(), x) } }));
        },
        .int_cast, .truncate, .bitcast => |tag| {
            const cast = p.zir.extraData(Inst.Bin, d.pl_node.payload_index).data;
            const to = try s.castType(try s.boundType(cast.lhs), arg_type);
            if (tag == .bitcast) return s.integerBitCast(cast.rhs, to, depth + 1);
            const value = try s.infer(cast.rhs, depth + 1, null);
            if (value == .wide) {
                const signed = value.wide.ty.signedness() == .signed;
                const lo: Operand = .typed(if (signed) .isize else usize_type, value.wide.lo);
                if (tag == .int_cast) {
                    // The discarded word must be the extension of the low
                    // word before narrowing that word to the destination.
                    const extra = if (signed and to.signedness() == .signed)
                        try s.wordOp(.xor, value.wide.hi, try s.shiftWord(value.wide.lo, .right_signed, .{ .literal = 63 }))
                    else
                        value.wide.hi;
                    _ = try s.intCast(.typed(usize_type, extra), Program.zero_bit, true);
                    if (signed and to.signedness() == .unsigned) return .typed(to, try s.intCast(.typed(usize_type, value.wide.lo), to, true));
                }
                return .typed(to, try s.intCast(lo, to, tag == .int_cast));
            }
            return Operand.typed(to, try s.intCast(try s.integerOperand(cast.rhs, value), to, tag == .int_cast));
        },
        .as_node, .as_shift_operand => {
            const cast = p.zir.extraData(Inst.As, d.pl_node.payload_index).data;
            const dest = try s.boundType(cast.dest_type);
            if (dest.is(.comptime_int_type)) {
                const value = try s.expression(cast.operand, depth + 1, null);
                return .{ .literal = s.knownInt(value) orelse return error.RuntimeArgument };
            }
            const to = try s.castType(dest, arg_type);
            if (cast.operand == .undef) return error.Uninitialized;
            const value = try s.expression(cast.operand, depth + 1, to);
            return Operand.typed(to, try s.coerce(value, to));
        },
        .block, .loop, .switch_block, .switch_block_err_union => {
            const local = try s.infer(ref, depth, if (arg_type) |ty| .{ .integer = ty } else null);
            return if (local == .integer) local.integer else error.TypeMismatch;
        },
        else => return error.UnsupportedExpression,
    }
}

fn reverseBits(s: *Sema, operand: Operand, op: ir.Unary) !Operand {
    if (operand == .literal) {
        s.reason = .expected_fixed_integer;
        return error.UntypedReversal;
    }
    const ty = operand.value.ty;
    if (op == .byte_swap and ty.bits() % 8 != 0) return error.UnsupportedExpression;
    if (ty == Program.zero_bit or ty.bits() == 1 or (op == .byte_swap and ty.bits() == 8)) return operand;
    const input = s.values.items[operand.value.ref];
    const reversed = try s.add(.{ .width = input.width, .kind = if (input.kind == .constant)
        .{ .constant = op.eval(input.width, input.kind.constant) }
    else
        .{ .unary = .{ .op = op, .operand = operand.value.ref } } });
    return Operand.typed(ty, try s.restorePadding(ty, reversed, .high));
}

fn shiftOperand(p: *const Program, ref: Inst.Ref) Inst.Ref {
    if (ref.toIndex()) |rhs| if (p.tag(rhs) == .as_shift_operand) {
        return p.zir.extraData(Inst.As, p.data(rhs).pl_node.payload_index).data.operand;
    };
    return ref;
}

fn shiftLiteralRight(x: Literal, n: Literal) !Literal {
    if (n < 0) return error.OutOfRange;
    if (n >= @bitSizeOf(Literal)) return if (x < 0) -1 else 0;
    return x >> @intCast(n);
}

fn inferShift(s: *Sema, i: Inst.Index, depth: u32) !Local {
    const p = &s.file.program;
    const tag = p.tag(i);
    const bin = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data;
    const lhs = try s.infer(bin.lhs, depth + 1, null);
    if (lhs == .wide) {
        if (tag == .shl_sat) return .{ .wide = try s.wideShiftSat(lhs.wide, try s.infer(bin.rhs, depth + 1, null)) };
        if (tag != .shl and tag != .shr) return error.UnsupportedExpression;
        const count = try s.shiftCount(lhs.wide.ty, bin.rhs, depth + 1);
        if (tag == .shr) return .{ .wide = try s.wideShiftRight(lhs.wide, count) };
        const result = try s.wideShiftLeft(lhs.wide, count);
        return .{ .wide = try s.maskPair(result.ty, result.lo, result.hi) };
    }
    if (literalNumber(lhs)) |x| {
        if (tag != .shl and tag != .shr and tag != .shl_sat) return error.UnsupportedExpression;
        const count = shiftOperand(p, bin.rhs);
        const n = s.knownInt(try s.expression(count, depth + 1, null)) orelse return error.UnsupportedExpression;
        if (tag != .shr) return numberLocal(try x.shiftLeft(s.arena, n));
        if (x == .spill) return error.UnsupportedExpression;
        return numberLocal(.{ .small = try shiftLiteralRight(x.small, n) });
    }
    if (lhs != .integer) return error.UnsupportedExpression;
    return .{ .integer = try s.typedShift(tag, lhs.integer.value, bin.rhs, depth) };
}

fn typedShift(s: *Sema, tag: Inst.Tag, lhs: Typed, count_ref: Inst.Ref, depth: u32) !Operand {
    const ty = lhs.ty;
    const width = Program.storageWidth(ty);
    const signed = ty.signedness() == .signed;
    const padded = ty.bits() != @backingInt(width);
    if (ty == Program.zero_bit or (padded and !signed and tag != .shl and tag != .shr)) return error.UnsupportedExpression;
    const op: ir.Shift = switch (tag) {
        .shl => .left,
        .shr => if (signed) .right_signed else .right,
        .shl_exact => if (signed) .left_exact_signed else .left_exact,
        .shr_exact => if (signed) .right_exact_signed else .right_exact,
        .shl_sat => if (signed) .left_sat_signed else .left_sat,
        else => unreachable,
    };
    const count = if (op.saturating()) count: {
        // <<| takes any unsigned runtime count, without a result type for @intCast.
        const rhs = try s.expression(count_ref, depth + 1, null);
        if (s.knownInt(rhs)) |n| break :count try s.add(try s.constant(@min(n, ty.bits()), byte));
        if (rhs.value.ty.signedness() == .signed) return error.TypeMismatch;
        break :count rhs.value.ref;
    } else try s.shiftCount(ty, count_ref, depth + 1);
    const right = s.values.items[count].kind;
    // Align left shifts with the carrier's sign bit for exactness and
    // saturation. Arithmetic right shifts already see sign extension.
    const scale = padded and signed and (tag == .shl or tag == .shl_exact or tag == .shl_sat);
    const operand = if (scale) try s.shiftPadding(ty, lhs.ref, .left) else lhs.ref;
    const left = s.values.items[operand].kind;
    const shifted = if (left == .constant and right == .constant) folded: {
        const n = op.eval(width, left.constant, right.constant) catch |err| {
            s.reason = .{ .overflow = .{ .bits = ty.bits(), .signed = signed } };
            return err;
        };
        break :folded try s.add(.{ .width = width, .kind = .{ .constant = n } });
    } else try s.add(.{ .width = width, .kind = .{ .shift = .{ .op = op, .operand = operand, .count = count } } });
    if (scale) return .typed(ty, try s.shiftPadding(ty, shifted, .right_signed));
    return Operand.typed(ty, if (padded and tag == .shl) try s.restorePadding(ty, shifted, .low) else shifted);
}

fn arithmetic(s: *Sema, source: ?Inst.Index, tag: Inst.Tag, lhs: Operand, rhs: Operand) !Operand {
    const peer = try commonType(lhs, rhs);
    const unsigned = peer != null and peer.?.signedness() == .unsigned;
    const op: ir.Op = switch (tag) {
        .add => .add,
        .sub => .sub,
        .mul => .mul,
        .addwrap => .add_wrap,
        .subwrap => .sub_wrap,
        .mulwrap => .mul_wrap,
        .add_sat => .add_sat,
        .sub_sat => .sub_sat,
        .mul_sat => .mul_sat,
        .bit_and => .bit_and,
        .bit_or => .bit_or,
        .xor => .xor,
        .div_ceil => if (unsigned) .div_ceil else .div_ceil_signed,
        .div_floor => if (unsigned) .div else .div_floor_signed,
        .div_exact => if (unsigned) .div_exact else .div_exact_signed,
        .div, .div_trunc => if (unsigned) .div else .div_trunc_signed,
        .mod => if (unsigned) .mod else .mod_signed,
        .mod_rem, .rem => if (unsigned) .mod else .rem_signed,
        else => unreachable,
    };
    if ((op.unsignedDivision() or op.signedDivision()) and s.knownInt(rhs) == 0) {
        s.reason = .division_by_zero;
        return error.DivisionByZero;
    }
    // Zig 0.17.1 truncates signed comptime `/`. For `%` with a
    // negative operand it additionally requires an exact division.
    if (!unsigned and (tag == .div or tag == .mod_rem)) {
        const a = s.knownInt(lhs) orelse return error.UnsupportedSignedDivision;
        const b = s.knownInt(rhs) orelse return error.UnsupportedSignedDivision;
        if (tag == .mod_rem and (a < 0 or b < 0) and b != -1 and @rem(a, b) != 0) return error.UnsupportedSignedDivision;
    }
    const ty = peer orelse {
        // Two comptime integers have no width at which to wrap or saturate.
        const n = switch (op) {
            .add, .add_wrap, .add_sat => try std.math.add(Literal, lhs.literal, rhs.literal),
            .sub, .sub_wrap, .sub_sat => try std.math.sub(Literal, lhs.literal, rhs.literal),
            .mul, .mul_wrap, .mul_sat => try std.math.mul(Literal, lhs.literal, rhs.literal),
            .div, .div_trunc_signed => try std.math.divTrunc(Literal, lhs.literal, rhs.literal),
            .div_exact, .div_exact_signed => std.math.divExact(Literal, lhs.literal, rhs.literal) catch |err| {
                if (err == error.UnexpectedRemainder) s.reason = .unexpected_remainder;
                return err;
            },
            .div_floor_signed => try std.math.divFloor(Literal, lhs.literal, rhs.literal),
            .div_ceil, .div_ceil_signed => try std.math.divCeil(Literal, lhs.literal, rhs.literal),
            .mod, .rem_signed => if (rhs.literal == -1) 0 else @rem(lhs.literal, rhs.literal),
            .mod_signed => if (rhs.literal == -1) 0 else @mod(lhs.literal, rhs.literal),
            .mul_high, .add_signed, .sub_signed, .mul_signed, .add_sat_signed, .sub_sat_signed, .mul_sat_signed => unreachable,
            .bit_and => lhs.literal & rhs.literal,
            .bit_or => lhs.literal | rhs.literal,
            .xor => lhs.literal ^ rhs.literal,
        };
        return .{ .literal = n };
    };
    const site = if (s.evaluation.depth != 0 and (op == .add or op == .mul)) source else null;
    return s.binaryRefs(op, ty, try s.coerce(lhs, ty), try s.coerce(rhs, ty), null, site);
}

fn platformOperand(s: *Sema, ref: Inst.Ref) !?backend.Operand {
    const p = &s.file.program;
    var buffer: [Program.alias_limit]usize = undefined;
    var aliases: std.ArrayList(usize) = .initBuffer(&buffer);
    const operand = (p.platformOperand(s.files.abi, ref, &aliases) catch return null) orelse return null;
    for (aliases.items) |index| try s.reads.append(s.arena, .declSource(p, index));
    if (operand.namespace == .decl) {
        try s.reads.append(s.arena, .{ .owner = "", .name = operand.namespace.decl, .fact = .builtin });
    }
    return operand;
}

fn platformSwitch(s: *Sema, block: frontend.Zir.UnwrappedSwitchBlock) !?switch_cases.Selection {
    const p = &s.file.program;
    if (try s.targetArch(block.main_operand)) {
        const target = backend.target(s.files.abi, s.files.cpu);
        const selected = try switch_cases.selectEnum(p.zir, block, target.cpu.arch);
        return selected;
    }
    const operand = try s.platformOperand(block.main_operand) orelse return null;
    const selected = try switch_cases.selectEnumField(p.zir, block, operand.field);
    return selected;
}

fn comptimeReturn(s: *Sema, block: Inst.Index) !Inst.Index {
    const p = &s.file.program;
    const node = p.data(block).pl_node.src_node.toAbsolute(s.baseline);
    var buf: [2]Ast.Node.Index = undefined;
    if (p.tree.nodeTag(node) != .@"comptime") return error.UnsupportedBody;
    const nodes = p.tree.blockStatements(&buf, p.tree.nodeData(node).node) orelse return error.UnsupportedBody;
    const extra = p.zir.extraData(Inst.BlockComptime, p.data(block).pl_node.payload_index);
    if (extra.data.reason != .comptime_keyword) return error.UnsupportedBody;
    const body = p.zir.bodySlice(extra.end, extra.data.body_len);
    if (nodes.len == 0 or p.tree.nodeTag(nodes[nodes.len - 1]) != .@"return" or body.len < 2) return error.UnsupportedBody;
    const ret = body[body.len - 2];
    if (p.tag(ret) != .ret_node or try p.exitTarget(body[body.len - 1], .break_inline) != block) return error.UnsupportedBody;
    // wrapStatements has no return destination. Never skip an earlier exit.
    for (p.tree.firstToken(node)..p.tree.firstToken(nodes[nodes.len - 1])) |token| switch (p.tree.tokenTag(@intCast(token))) {
        .keyword_return, .keyword_defer, .keyword_errdefer => return error.UnsupportedBody,
        else => {},
    };
    if (try s.wrapStatements(nodes[0 .. nodes.len - 1], body[0 .. body.len - 2], 0)) return error.UnsupportedBody;
    return ret;
}

fn typeSwitch(s: *Sema, i: Inst.Index) !?switch_cases.Selection {
    const p = &s.file.program;
    const block = p.zir.getSwitchBlock(i);
    if (try s.platformSwitch(block)) |selected| return selected;
    const operand = block.main_operand.toIndex() orelse {
        const ty = p.typeValue(block.main_operand);
        _ = typeId(.{ .type_value = ty }) catch return null;
        const selected = try s.selectType(i, ty);
        return selected;
    };
    if (isTypeQuery(p, operand)) try s.bindLocal(block.main_operand);
    if (p.tag(operand) == .field_ptr_load) {
        const field = p.zir.extraData(Inst.Field, p.data(operand).pl_node.payload_index).data;
        const lhs = field.lhs.toIndex() orelse return null;
        const ref = if (p.tag(lhs) == .ref) p.data(lhs).un_tok.operand else field.lhs;
        if (try s.findLocal(ref)) |base| {
            if (base == .record and base.record.frozen != null) try s.bindLocal(block.main_operand);
        }
    }
    const source = if (p.tag(operand) == .load) p.data(operand).un_node.operand else block.main_operand;
    if (try s.findLocal(source)) |local| if (local == .union_value or local == .tagged_field) {
        // An allocation without the load is a pointer, not its contents.
        if (p.tag(operand) == .alloc_mut or p.tag(operand) == .resolve_inferred_alloc or p.tag(operand) == .make_ptr_const) return error.UnsupportedExpression;
        var variants: switch_cases.UnionFields = .empty;
        const fields, const active = if (local == .union_value)
            .{ local.union_value.fields, local.union_value.active }
        else blk: {
            const tag = frozenTag(local) orelse return error.UnsupportedExpression;
            for (local.tagged_field.ty.variants) |v| try variants.put(s.arena, v.name, v.ty);
            break :blk .{ &variants, tag };
        };
        const selected = try switch_cases.selectUnion(s.arena, p.zir, block, fields, active);
        if (selected.captures_payload) {
            const capture = block.payload_capture_placeholder.unwrap() orelse i;
            var payload = if (local == .union_value) local.union_value.payload.* else try s.variantPayload(local, active);
            if (selected.capture_items.len > 1) {
                if (payload != .integer) return error.UnsupportedUnionType;
                var peer = payload.integer.value.ty;
                for (selected.capture_items) |item| {
                    const name = p.zir.nullTerminatedString(item.unwrap().enum_literal);
                    const ty = try p.typeValue(fields.get(name).?).integer();
                    if (ty.canCoerceTo(peer)) continue;
                    if (!peer.canCoerceTo(ty)) return error.UnsupportedMixedSign;
                    peer = ty;
                }
                payload = .typed(.{ .integer = peer }, try s.coerce(payload.integer, peer));
            }
            try s.locals.put(s.arena, capture.toRef(), payload);
        }
        return selected;
    };
    const bound = try s.findLocal(block.main_operand);
    if (bound) |local| {
        if (local == .enum_value) if (Program.generic.captureSlot(p.zir, operand)) |slot| {
            const c = s.caller.context(s.symbols) orelse return null;
            const arg = try c.factory.capture(p, slot);
            const key = local.enum_value.ty.key;
            return p.selectCapturedEnum(s.arena, block, &key.file.program, key.index, arg.enum_arg);
        };
        if (local == .type_value) {
            const selected = try s.selectType(i, local.type_value);
            return selected;
        }
        if (local == .pointer_size) {
            const selected = try switch_cases.selectEnum(p.zir, block, local.pointer_size);
            return selected;
        }
        if (local == .signedness) {
            const selected = try switch_cases.selectEnum(p.zir, block, local.signedness);
            return selected;
        }
    } else if (p.tag(operand) == .field_ptr_load) {
        const field = p.zir.extraData(Inst.Field, p.data(operand).pl_node.payload_index).data;
        if (std.mem.eql(u8, p.zir.nullTerminatedString(field.field_name_start), "size")) {
            if (try s.infoOwner(field.lhs)) |info| {
                const selected = try switch_cases.selectEnum(p.zir, block, try pointerSize(info));
                return selected;
            }
        }
        if (std.mem.eql(u8, p.zir.nullTerminatedString(field.field_name_start), "signedness")) {
            if (try s.infoOwner(field.lhs)) |info| {
                if (info != .numeric_info) return error.TypeMismatch;
                const selected = try switch_cases.selectEnum(p.zir, block, info.numeric_info.signedness orelse return error.UnsupportedExpression);
                return selected;
            }
        }
    }
    const ty = if (bound) |local|
        if (local == .type_info) local.type_info.* else return null
    else if (p.tag(operand) == .type_info) try s.typeBinding(p.data(operand).un_node.operand) else return null;
    var selected = try switch_cases.selectEnum(p.zir, block, try typeId(ty));
    if (selected.captures_payload) {
        const capture = block.payload_capture_placeholder.unwrap() orelse i;
        // Field access may introduce a ref before the payload's debug binding.
        const n: usize = @intFromBool(selected.body.len != 0 and p.tag(selected.body[0]) == .ref);
        if (selected.body.len > n and p.tag(selected.body[n]) == .dbg_var_val and
            p.data(selected.body[n]).str_op.operand == capture.toRef()) selected.body = selected.body[n + 1 ..];
        try s.locals.put(s.arena, capture.toRef(), try infoPayload(ty));
    }
    return selected;
}

fn typeId(local: Local) !std.lang.TypeId {
    const ty = switch (local) {
        .struct_type => return .@"struct",
        .union_type => return .@"union",
        .type_value => |value| value,
        else => return error.TypeMismatch,
    };
    if (ty == .vector) return .vector;
    if (ty == .array) return .array;
    if (ty == .optional_comptime_int) return .optional;
    if (ty == .single_pointer) return if (ty.single_pointer.optional) .optional else .pointer;
    if (ty == .pointer or ty == .array_pointer) return .pointer;
    if (ty.is(.comptime_int_type)) return .comptime_int;
    if (ty.is(.bool_type)) return .bool;
    if (ty == .ref and Program.floatWidth(ty.ref) != null) return .float;
    if (ty == .layout_int) return .int;
    _ = try ty.integer();
    return .int;
}

fn selectType(s: *Sema, i: Inst.Index, ty: Program.TypeValue) !switch_cases.Selection {
    const zir = s.file.program.zir;
    // Only primitive labels are supported. Other integers can still be captured by else.
    const key: Inst.Ref = if (ty == .ref) ty.ref else if (ty != .small) .none else switch (ty.small.bits()) {
        0 => .u0_type,
        1 => .u1_type,
        29 => .u29_type,
        else => .none,
    };
    const selected = try switch_cases.selectType(zir, i, key);
    if (selected.captures_payload) {
        const capture = zir.getSwitchBlock(i).payload_capture_placeholder.unwrap() orelse i;
        try s.locals.put(s.arena, capture.toRef(), .{ .type_value = ty });
    }
    return selected;
}

// AstGen normally reuses the switch result instruction for the arm payload.
fn endSelection(s: *Sema, i: Inst.Index, sel: switch_cases.Selection) void {
    if (!sel.captures_payload) return;
    // expand still has to evaluate the selected return operand in this scope.
    if (s.folded_return) |ret| if (ret.* != null) return;
    const capture = s.file.program.zir.getSwitchBlock(i).payload_capture_placeholder.unwrap() orelse i;
    _ = s.locals.remove(capture.toRef());
}

const IntegerLabels = struct {
    pub const named = false;
    sema: *Sema,

    pub fn qualified(labels: IntegerLabels, ref: Inst.Ref) anyerror!i128 {
        const s = labels.sema;
        const p = &s.file.program;
        if (s.locals.get(ref)) |local| {
            if (local != .integer) return error.TypeMismatch;
            return std.math.cast(i128, s.knownInt(local.integer) orelse return error.RuntimeArgument) orelse error.UnsupportedExpression;
        }
        switch (p.tag(ref.toIndex() orelse return error.UnsupportedExpression)) {
            .decl_val, .field_ptr_load => {},
            else => return error.UnsupportedExpression,
        }
        var fields: [names.max_fields][]const u8 = undefined;
        var target = try names.read(&p.zir, ref, null, &fields);
        target.fields = try s.arena.dupe([]const u8, target.fields);
        const order = s.next_order;
        s.next_order += 1;
        const observation = try s.observe(target, order);
        if (observation.read.value != .integer) return error.TypeMismatch;
        try s.scalars.append(s.arena, observation);
        return std.math.cast(i128, observation.read.value.integer.number) orelse error.UnsupportedExpression;
    }
};

const SwitchLabels = struct {
    pub const named = true;
    sema: *Sema,
    ty: union(enum) { enumeration: *const Enum, errors: *ErrorNames },
    owner: Inst.Index,

    pub fn count(labels: SwitchLabels) ?usize {
        return switch (labels.ty) {
            .enumeration => |e| if (e.nonexhaustive) null else e.fields.count(),
            .errors => |set| set.count(),
        };
    }

    pub fn errorNames(labels: SwitchLabels) []const []const u8 {
        return labels.ty.errors.names.keys();
    }

    pub fn errorValue(labels: SwitchLabels, name: []const u8) !i128 {
        if (labels.ty != .errors) return error.TypeMismatch;
        const set = labels.ty.errors;
        const s = labels.sema;
        const code = if (set.open) try set.code(s.evaluation.scratch, name) else set.lookup(name);
        if (code) |value| return value;
        const p = &s.file.program;
        const node = p.data(labels.owner).pl_node.src_node.toAbsolute(s.baseline);
        try s.missingError(p.tree.nodeToSpan(node), name);
        unreachable;
    }

    pub fn member(labels: SwitchLabels, name: []const u8) !i128 {
        if (labels.ty != .enumeration) return error.TypeMismatch;
        return labels.ty.enumeration.fields.get(name) orelse {
            try labels.sema.enumDiagnostic(labels.owner, "enum has no member named '{s}'", .{name});
            return error.MissingMember;
        };
    }

    pub fn qualified(labels: SwitchLabels, ref: Inst.Ref) anyerror!i128 {
        if (labels.ty != .enumeration) return error.TypeMismatch;
        const s = labels.sema;
        const ty = labels.ty.enumeration;
        const value = try s.enumValue(labels.owner, ty, try s.infer(ref, 0, null));
        return @intCast(s.knownInt(Operand.typed(ty.tag, value.enum_value.ref)) orelse return error.RuntimeArgument);
    }

    fn decode(labels: SwitchLabels, depth: u32, mode: switch_cases.Mode) !switch_cases.Switch {
        const s = labels.sema;
        const i = labels.owner;
        return switch_cases.decodeCases(s.arena, s.file.program.zir, i, 63 - depth, labels, mode) catch |err| {
            switch (err) {
                error.DuplicateSwitchValue => try s.enumDiagnostic(i, "duplicate switch value", .{}),
                error.MissingSwitchCase => if (labels.count() != null)
                    try s.enumDiagnostic(i, "switch must handle all possibilities", .{})
                else switch (labels.ty) {
                    .enumeration => try s.enumDiagnostic(i, "switch on non-exhaustive enum must include 'else' or '_' prong or both", .{}),
                    .errors => try s.enumDiagnostic(i, "else prong required when switching on type 'anyerror'", .{}),
                },
                error.UnreachableElse => try s.enumDiagnostic(i, "unreachable else prong; all cases already handled", .{}),
                else => {},
            }
            return err;
        };
    }
};

fn decodeSwitch(s: *Sema, i: Inst.Index, depth: u32, mode: switch_cases.Mode) !struct { Operand, switch_cases.Switch } {
    const zir = s.file.program.zir;
    const operand = try s.infer(zir.getSwitchBlock(i).main_operand, depth + 1, null);
    return s.typedSwitch(i, depth, mode, operand);
}

fn typedSwitch(s: *Sema, i: Inst.Index, depth: u32, mode: switch_cases.Mode, operand: Local) !struct { Operand, switch_cases.Switch } {
    const zir = s.file.program.zir;
    if (operand == .captured_error) {
        const labels: SwitchLabels = .{ .sema = s, .ty = .{ .errors = operand.captured_error.names }, .owner = i };
        return .{ .typed(byte, operand.captured_error.ref), try labels.decode(depth, if (mode == .statement or mode == .returns) .error_statement else mode) };
    }
    const key = switch (operand) {
        .integer => |n| n,
        .enum_value => |v| Operand.typed(v.ty.tag, v.ref),
        else => return error.UnsupportedExpression,
    };
    const known_statement = (mode == .returns or mode == .statement) and s.knownInt(key) != null;
    if (key != .value and mode != .inline_loop and !known_statement) return error.UnsupportedExpression;
    const arm_mode = if (known_statement) switch_cases.Mode.known_statement else mode;
    const sw = if (operand == .enum_value) blk: {
        const e = operand.enum_value.ty;
        const labels: SwitchLabels = .{ .sema = s, .ty = .{ .enumeration = e }, .owner = i };
        break :blk try labels.decode(depth, arm_mode);
    } else try switch_cases.decodeCases(s.arena, zir, i, 63 - depth, IntegerLabels{ .sema = s }, arm_mode);
    return .{ key, sw };
}

fn armEnd(p: *const Program, block: Inst.Index, arm: switch_cases.Arm) !enum { live, repeat, terminal } {
    const end = arm.body[arm.body.len - 1];
    if (p.tag(end) != .@"break") return .terminal;
    return if (try p.breakTarget(end) == block) .live else .repeat;
}

fn statementSwitch(s: *Sema, block: Inst.Index, stmt: Ast.Node.Index, operand_key: Operand, sw: switch_cases.Switch, result: Program.Result, depth: u32) anyerror!bool {
    // Explicit returns coerce to the function result independently. Only
    // arms breaking to this switch can contribute to an assignment join.
    if (sw.fallback.result != .void_value) {
        for (sw.cases) |case| {
            if (case.arm.result == .void_value) break;
        } else {
            try s.returnSwitch(block, operand_key, sw, result, stmt, depth, null);
            return true;
        }
    }
    if (try s.selectedCase(operand_key, sw)) |arm| {
        const node = try switch_cases.statement(arm.index, s.file.program.tree, stmt);
        return s.selectedStatements(block, node, arm.body, result, depth);
    }
    const key = operand_key.value;
    s.runtime_depth += 1;
    defer s.runtime_depth -= 1;
    const tree = s.file.program.tree;
    const Pending = struct { split: ir.Ref, yes: ir.Ref, vars: Variables };
    const pending = try s.arena.alloc(Pending, sw.cases.len);
    // Leave a live arm last to join earlier assignments. If all paths
    // exit, prefer the repeat that closes the loop over a return or trap.
    var final = sw.fallback;
    var postponed: ?usize = null;
    var end = try armEnd(&s.file.program, block, final);
    for (sw.cases, 0..) |case, i| {
        if (end == .live) break;
        const candidate = try armEnd(&s.file.program, block, case.arm);
        if (candidate == .live or (candidate == .repeat and end == .terminal)) {
            postponed = i;
            end = candidate;
        }
    }
    var n: usize = 0;
    for (sw.cases, 0..) |case, i| {
        if (i == postponed) continue;
        const split = try s.switchBranch(key, case.ranges);
        const target = try switch_cases.statement(case.arm.index, tree, stmt);
        const vars = try s.statementArm(block, target, case.arm.body, result, depth, null) orelse {
            try s.afterGuard(split);
            continue;
        };
        const operand = s.blocks.items[split].exit.branch.lhs;
        pending[n] = .{ .split = split, .yes = try s.endArm(operand), .vars = vars };
        n += 1;
        try s.beginElse(split);
    }
    if (postponed) |i| {
        const case = sw.cases[i];
        const split = try s.switchBranch(key, case.ranges);
        s.invertBranch(split);
        const target = try switch_cases.statement(final.index, tree, stmt);
        if (try s.statementArm(block, target, final.body, result, depth, null) != null) return error.UnsupportedBody;
        try s.afterGuard(split);
        final = case.arm;
    }
    const fallback = try switch_cases.statement(final.index, tree, stmt);
    var right = try s.statementArm(block, fallback, final.body, result, depth, null) orelse {
        if (n != 0) return error.UnsupportedBody;
        return true;
    };
    // Join from the fallback outward, always comparing against the incoming scope.
    const incoming = s.variables;
    if (n == 0) for (s.variables.keys(), s.variables.values()) |key_ref, *variable| {
        variable.* = right.get(key_ref).?;
    };
    while (n != 0) {
        n -= 1;
        const arm = pending[n];
        s.variables = if (n == 0) incoming else try incoming.clone(s.arena);
        const operand = s.blocks.items[arm.split].exit.branch.lhs;
        try s.joinAssignments(arm.split, arm.yes, try s.endArm(operand), arm.vars, right);
        right = s.variables;
    }
    return false;
}

fn switchValue(s: *Sema, key: Operand, sw: switch_cases.Switch, depth: u32, context: ArmContext) anyerror!Local {
    if (try s.selectedCase(key, sw)) |selected| {
        // Preserve the lexical path so call replay follows alias edits, even
        // when both generic functions have the same signature.
        if (context == .scalar and context.scalar == null and try s.tryImport(selected.result, null) == true)
            return .{ .function_ref = selected.result };
        return context.value(s, selected.result, depth + 1);
    }
    return s.switchArms(key, sw, depth, context);
}

// In `if (ok) break :label value; ... return fallback;` only the break
// reaches the binding. Lower the return first, leaving the success edge open.
fn switchInitializer(s: *Sema, i: Inst.Index, node: Ast.Node.Index, sel: switch_cases.Selection, result: Program.Result, depth: u32) !?Local {
    defer s.endSelection(i, sel);
    const p = &s.file.program;
    if (sel.body.len == 0 or p.tag(sel.body[sel.body.len - 1]) != .ret_node) {
        const value = try s.infer(try sel.expression(p.zir, i), depth + 1, null);
        return value;
    }
    const target = try switch_cases.statement(sel.index, p.tree, node);
    var buf: [2]Ast.Node.Index = undefined;
    const stmts = p.tree.blockStatements(&buf, target) orelse return error.UnsupportedBody;
    if (stmts.len < 2 or !iteration.guardedExit(p.tree, stmts[0]) or p.tree.ifSimple(stmts[0]).payload_token != null) return error.UnsupportedBody;
    for (sel.body, 0..) |inst, index| {
        if (p.tag(inst) != .ensure_result_used) continue;
        const guard = try p.ifStatement(inst);
        if (try p.breakTarget(guard.action) != i) return error.UnsupportedBody;
        const fallback = sel.body[index + 1 ..];
        const edge = try s.conditionBranch(inst, guard.condition, depth);
        if (edge == .runtime) {
            if (s.folded_return != null or s.value_block != null) return error.RuntimeArgument;
            s.invertBranch(edge.runtime);
            s.runtime_depth += 1;
            defer s.runtime_depth -= 1;
            if (try s.lowerArm(i, .{ .statements = stmts[1..] }, fallback, result, depth, null) != null) return error.UnsupportedBody;
            try s.afterGuard(edge.runtime);
        } else if (!edge.known) {
            if (!try s.lowerStatements(stmts[1..], fallback, result, depth + 1)) return error.UnsupportedBody;
            return null;
        }
        const value = try s.infer(p.data(guard.action).@"break".operand, depth + 1, null);
        return value;
    }
    return error.UnsupportedBody;
}

fn guardedSwitch(s: *Sema, i: Inst.Index, ret: Inst.Index, result: Program.Result) !bool {
    var sw = try switch_cases.decodeCases(s.arena, s.file.program.zir, i, 63, IntegerLabels{ .sema = s }, .expression);
    const operand = try s.infer(sw.operand, 1, null);
    if (operand != .integer or operand.integer != .value) return error.UnsupportedExpression;
    const key = operand.integer;
    if (try s.selectedCase(key, sw)) |selected| {
        if (selected.result == ret.toRef()) {
            try s.lowerReturn(ret, result);
            return true;
        }
        try s.bindConst(i.toRef(), try s.infer(selected.result, 1, null));
        return false;
    }

    // Keep the return outside the value joins. Once the guard passes, the
    // last case is exhaustive and only the successful arms need a peer type.
    const split = try s.switchBranch(key.value, sw.ranges);
    s.invertBranch(split);
    try s.lowerReturn(ret, result);
    try s.afterGuard(split);
    const last = sw.cases.len - 1;
    sw.fallback = sw.cases[last].arm;
    sw.cases = sw.cases[0..last];
    try s.bindConst(i.toRef(), try s.switchArms(key, sw, 0, .{ .scalar = null }));
    return false;
}

fn selectedCase(s: *Sema, key: Operand, sw: switch_cases.Switch) !?switch_cases.Arm {
    const known = s.knownInt(key);
    var selected = sw.fallback;
    var covered: i128 = 0;
    for (sw.cases) |case| for (case.ranges) |range| {
        if (key == .value) {
            _ = try s.constant(range.first, key.value.ty);
            _ = try s.constant(range.last, key.value.ty);
            covered += range.last - range.first + 1;
        }
        if (known) |n| {
            if (n >= range.first and n <= range.last) selected = case.arm;
        }
    };
    // Disjoint intervals covering the type make the required else unreachable.
    if (key == .value and covered == @as(i128, 1) << @intCast(key.value.ty.bits())) return error.UnsupportedExpression;
    return if (known != null or sw.cases.len == 0) selected else null;
}

const ArmContext = union(enum) {
    scalar: ?Program.Scalar,
    capture: struct { call: *const Emitted, block: Inst.Ref, success: Inst.Ref },
    enum_type: *const Enum,
    array: struct { lhs: Inst.Ref, ty: Int },

    fn value(ctx: ArmContext, s: *Sema, ref: Inst.Ref, depth: u32) anyerror!Local {
        if (ctx == .scalar) return s.infer(ref, depth, ctx.scalar);
        if (ctx == .capture) {
            const c = ctx.capture;
            if (ref == c.success) try s.bindPayload(c.block, c.call.*);
            return s.infer(ref, depth, null);
        }
        if (ctx == .enum_type) return .{ .integer = .typed(ctx.enum_type.tag, try s.enumFieldValue(ctx.enum_type, ref, depth)) };
        // Only reinterpret a bitcast whose result location is this array.
        // Join its bits in a register before touching the borrowed storage.
        const p = &s.file.program;
        const outer = ref.toIndex() orelse return error.TypeMismatch;
        const as = if (p.tag(outer) == .as_node) p.zir.extraData(Inst.As, p.data(outer).pl_node.payload_index).data else null;
        const i = if (as) |a| a.operand.toIndex() orelse return error.TypeMismatch else outer;
        if (p.tag(i) != .bitcast) return error.TypeMismatch;
        const cast = p.storeOperands(i);
        if (as) |a| if (cast.lhs != a.dest_type) return error.TypeMismatch;
        const dest = cast.lhs.toIndex() orelse return error.TypeMismatch;
        if (p.tag(dest) != .elem_type or try s.resultLocationPtr(dest) != ctx.array.lhs) return error.TypeMismatch;
        if (ctx.array.ty.isWordPair() and ctx.array.ty.signedness() == .unsigned) {
            const input = try s.bitCastInput(cast.rhs, depth + 1);
            if (input != .wide or input.wide.ty != ctx.array.ty) return error.InvalidBitCast;
            return input;
        }
        return .{ .integer = try s.integerBitCast(cast.rhs, ctx.array.ty, depth + 1) };
    }
};

fn switchArms(s: *Sema, key: Operand, sw: switch_cases.Switch, depth: u32, context: ArmContext) anyerror!Local {
    const arg_type = if (context == .scalar) context.scalar else null;
    // As for an if expression, reserve literal definitions in their own arms.
    // Any prong (including else) may supply the first concrete peer type.
    const Arm = struct { split: ir.Ref, yes: ir.Ref, integer: ?Operand };
    const arms = try s.arena.alloc(Arm, sw.cases.len);
    var peer: Operand = .{ .literal = 0 };
    var word: ?Program.Scalar = null;
    var enumeration: ?*const Enum = null;
    var has_null = false;
    for (sw.cases, arms) |case, *arm| {
        const split = try s.switchBranch(key.value, case.ranges);
        // A bare null can precede its typed peer. All packed optionals
        // encode absence as the same word, regardless of payload width.
        if (case.arm.result == .null_value) {
            has_null = true;
            const absent = try s.coerce(.{ .literal = 1 }, ir.Width.qword.integer());
            arm.* = .{ .split = split, .yes = try s.endArm(absent), .integer = null };
            try s.beginElse(split);
            continue;
        }
        const value = try context.value(s, case.arm.result, depth + 1);
        const ref = switch (value) {
            .optional_enum => |e| blk: {
                if (enumeration) |prev| if (prev != e.ty) return error.TypeMismatch;
                enumeration = e.ty;
                break :blk e.ref;
            },
            .boolean, .optional => blk: {
                const ty, const ref = try value.scalarArgument();
                if (word) |prev| if (!std.meta.eql(prev, ty)) return error.TypeMismatch;
                word = ty;
                break :blk ref;
            },
            .integer => |n| blk: {
                if (try commonType(peer, n)) |t| {
                    if (n == .value and n.value.ty == t) peer = n;
                }
                break :blk if (n == .literal) try s.add(undefined) else n.value.ref;
            },
            else => return error.UnsupportedExpression,
        };
        arm.* = .{ .split = split, .yes = try s.endArm(ref), .integer = if (value == .integer) value.integer else null };
        try s.beginElse(split);
    }
    if (enumeration != null and word != null) return error.TypeMismatch;
    const result, var ref = fallback: {
        if (word) |ty| if (ty == .optional) break :fallback .{ ty, try s.scalarValue(ty, sw.fallback.result, depth + 1) };
        if (enumeration) |e| if (sw.fallback.result == .null_value)
            break :fallback .{ Program.Scalar{ .optional = .{ .integer = e.tag } }, try s.coerce(.{ .literal = 1 }, usize_type) };
        const other = try context.value(s, sw.fallback.result, depth + 1);
        if (other == .optional_enum) {
            if (word != null or (enumeration != null and enumeration.? != other.optional_enum.ty)) return error.TypeMismatch;
            enumeration = other.optional_enum.ty;
            break :fallback .{ Program.Scalar{ .optional = .{ .integer = enumeration.?.tag } }, other.optional_enum.ref };
        }
        if (enumeration != null) return error.TypeMismatch;
        if (other == .boolean or other == .optional) break :fallback try other.scalarArgument();
        if (other != .integer) return error.UnsupportedExpression;
        const ty = try commonType(peer, other.integer) orelse if (arg_type != null and arg_type.? == .integer) arg_type.?.integer else return error.UnsupportedExpression;
        break :fallback .{ Program.Scalar{ .integer = ty }, try s.coerce(other.integer, ty) };
    };
    if (has_null and result != .optional) return error.TypeMismatch;
    if (word) |ty| if (!std.meta.eql(ty, result)) return error.TypeMismatch;
    var it = std.mem.reverseIterator(arms);
    while (it.next()) |arm| {
        if (arm.integer) |value| {
            if (result != .integer) return error.TypeMismatch;
            const jump = &s.blocks.items[arm.yes].exit.jump;
            switch (value) {
                .literal => |n| s.values.items[jump.value] = try s.constant(n, result.integer),
                .value => |v| jump.sign_extend = Program.storageWidth(v.ty) != result.storage() and v.ty.signedness() == .signed,
            }
        }
        ref = try s.merge(arm.split, arm.yes, try s.endArm(ref), result.storage());
    }
    if (enumeration) |ty| return .{ .optional_enum = .{ .ty = ty, .ref = ref } };
    return .typed(result, ref);
}

// The reader bounds the total number of tests. Short-circuit a list of
// labels through boolean joins so each arm (and its calls) is emitted once.
fn switchBranch(s: *Sema, key: Typed, ranges: []const switch_cases.Range) !ir.Ref {
    if (ranges.len == 1) return s.switchRange(key, ranges[0]);
    const value = try s.switchList(key, ranges);
    return (try s.compare(.neq, value, try s.coerce(.{ .literal = 0 }, byte), byte)).runtime;
}

fn switchList(s: *Sema, key: Typed, ranges: []const switch_cases.Range) !ir.Ref {
    if (ranges.len == 0) return s.coerce(.{ .literal = 0 }, byte);
    const split = try s.switchRange(key, ranges[0]);
    const yes = try s.endArm(try s.coerce(.{ .literal = 1 }, byte));
    try s.beginElse(split);
    const no = try s.endArm(try s.switchList(key, ranges[1..]));
    return s.merge(split, yes, no, .byte);
}

fn switchRange(s: *Sema, key: Typed, range: switch_cases.Range) !ir.Ref {
    const first: Operand = .{ .literal = range.first };
    if (range.first == range.last) return (try s.compare(.eq, key.ref, try s.coerce(first, key.ty), key.ty)).runtime;
    // A range crossing zero may span more than the signed logical maximum.
    // Subtract in the carrier so the distance never acquires sign padding.
    const width = Program.storageWidth(key.ty);
    const unsigned = width.integer();
    const carrier = if (key.ty.signedness() == .signed) width.signedInteger() else unsigned;
    const distance = try s.binary(.sub_wrap, carrier, .{ .value = key }, first);
    const span = try s.coerce(.{ .literal = range.last - range.first }, unsigned);
    return (try s.compare(.lte, distance.value.ref, span, unsigned)).runtime;
}

fn armOperand(s: *Sema, ref: Inst.Ref) Inst.Ref {
    const p = &s.file.program;
    // AstGen pushes the enclosing call or assignment's result location
    // into each arm. The consumer checks the type of the joined value.
    if (ref.toIndex()) |i| if (p.tag(i) == .as_node and !s.locals.contains(ref)) {
        const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
        if (cast.dest_type.toIndex()) |dest| switch (p.tag(dest)) {
            .call, .field_call, .elem_type => return cast.operand,
            else => {},
        };
    };
    return ref;
}

fn conditionalOperand(s: *Sema, ref: Inst.Ref, depth: u32, scalar: ?Program.Scalar, slice: ?Program.Result.Slice) !Local {
    const target = slice orelse return s.infer(ref, depth, scalar);
    return .{ .sequence = try s.sequenceAs(s.armOperand(ref), target.elem, target.passing, target.alignment, depth) };
}

fn valueTarget(p: *const Program, body: []const Inst.Index) ?u32 {
    const last = body[body.len - 1];
    const tag = p.tag(last);
    if (tag != .@"break" and tag != .break_inline) return null;
    return @backingInt(p.exitTarget(last, tag) catch unreachable);
}

// Emit the terminating arm first, with its own bindings and cleanups.
fn valueExit(s: *Sema, block: Inst.Index, node: Ast.Node.Index, edge: Edge, body: []const Inst.Index, on_true: bool, depth: u32) !void {
    if (try s.errorArm(edge, body, on_true)) return;
    const p = &s.file.program;
    if (!on_true and s.returnGuard(block.toRef()) != null) {
        _ = try s.guardReturn(edge, body, s.body_result orelse return error.UnsupportedExpression, false);
        return;
    }
    const target = if (p.tree.fullIf(node)) |stmt|
        if (on_true) stmt.ast.then_expr else stmt.ast.else_expr.unwrap() orelse return error.UnsupportedBody
    else if (!on_true and (p.tree.nodeTag(node) == .@"catch" or p.tree.nodeTag(node) == .@"orelse"))
        p.tree.nodeData(node).node_and_node[1]
    else
        return error.UnsupportedExpression;
    if (!on_true) s.invertBranch(edge.runtime);
    const location = s.location;
    defer s.location = location;
    s.runtime_depth += 1;
    defer s.runtime_depth -= 1;
    try s.terminalStatements(block, target, body, s.body_result orelse return error.UnsupportedBody, depth);
    try s.afterGuard(edge.runtime);
}

fn conditionalValue(s: *Sema, i: Inst.Index, depth: u32, arg_type: ?Program.Scalar, slice: ?Program.Result.Slice) anyerror!Local {
    const p = &s.file.program;
    const node = p.data(i).pl_node.src_node.toAbsolute(s.baseline);
    var buf: [2]Ast.Node.Index = undefined;
    if (p.tree.blockStatements(&buf, node)) |stmts| {
        const body = p.blockBody(i);
        if (stmts.len == 1 and p.tree.fullSwitch(stmts[0]) != null) {
            for (body) |inst| if (p.tag(inst) == .switch_block and p.data(inst).pl_node.src_node.toAbsolute(s.baseline) == stmts[0]) {
                const key, const sw = try s.decodeSwitch(inst, depth, .{ .break_value = i });
                return s.switchValue(key, sw, depth, .{ .scalar = arg_type });
            };
        }
        if (stmts.len < 2 or !iteration.assignment(p.tree, stmts[stmts.len - 2]) or p.tree.nodeTag(stmts[stmts.len - 1]) != .@"break" or body.len == 0 or try p.breakTarget(body[body.len - 1]) != i) return error.UnsupportedExpression;
        const prefix = stmts[0 .. stmts.len - 2];
        for (prefix) |stmt| if (p.tree.nodeTag(stmt) != .simple_var_decl or p.tree.tokenTag(p.tree.simpleVarDecl(stmt).ast.mut_token) != .keyword_const) return error.UnsupportedExpression;
        for (body, 0..) |inst, pos| if (p.tag(inst) == .store_node and p.data(inst).pl_node.src_node.toAbsolute(s.baseline) == stmts[prefix.len]) {
            if (prefix.len != 0 and try s.statementsBeforeReturn(prefix, body[0..pos], s.body_result orelse return error.UnsupportedExpression, depth + 1, null)) return error.UnsupportedExpression;
            try s.assignMemory(p.storeOperands(inst));
            return s.infer(try p.result(body), depth + 1, arg_type);
        };
        return error.UnsupportedExpression;
    }
    const cond = try p.conditional(i);
    const value_branch = try s.valueBranch(i, cond.condition, cond.yes, depth);
    const edge = value_branch.edge;
    const flow = value_flow.plan(if (edge == .known) edge.known else null, @backingInt(i), valueTarget(p, cond.yes), valueTarget(p, cond.no));
    switch (flow.result()) {
        .none => {
            // A selected trap or compile error still owns its diagnostic.
            if (edge == .known) _ = try s.errorArm(edge, if (edge.known) cond.yes else cond.no, edge.known);
            return error.UnsupportedExpression;
        },
        .yes, .no => |arm| {
            if (flow.yes == .exit) try s.valueExit(i, node, edge, cond.yes, true, depth);
            if (flow.no == .exit) try s.valueExit(i, node, edge, cond.no, false, depth);
            if (arm == .yes) try value_branch.bindSuccess(s);
            const selected = try p.result(if (arm == .yes) cond.yes else cond.no);
            if (edge == .known) {
                if (namespace.structIndex(&p.zir, selected)) |owner| {
                    try s.checkLocal(owner);
                    return .{ .type_value = .{ .ref = selected } };
                }
                if (localMethod(p, selected)) |method| try s.checkLocal(method.owner);
            }
            return s.conditionalOperand(selected, depth + 1, arg_type, slice);
        },
        .join => try value_branch.bindSuccess(s),
    }
    const split = edge.runtime;
    var then_ref = try p.result(cond.yes);
    var else_ref = try p.result(cond.no);
    // Lower the typed peer first so a literal can take its optional type.
    if (then_ref == .null_value or ((then_ref == .bool_true or then_ref == .bool_false) and else_ref.toIndex() != null)) {
        s.invertBranch(split);
        std.mem.swap(Inst.Ref, &then_ref, &else_ref);
    }
    var arm_value = try s.conditionalOperand(then_ref, depth + 1, arg_type, slice);
    if (arm_value == .captured_error) {
        const left = arm_value.captured_error;
        const yes = try s.endArm(left.ref);
        try s.beginElse(split);
        s.runtime_depth += 1;
        defer s.runtime_depth -= 1;
        const incoming = s.variables;
        s.variables = try incoming.clone(s.arena);
        const pending = s.early_returns.items.len;
        const other = blk: {
            if (else_ref.toIndex()) |block| if (p.tag(block) == .block and !s.locals.contains(else_ref)) {
                const rhs = p.data(block).pl_node.src_node.toAbsolute(s.baseline);
                if (p.tree.blockStatements(&buf, rhs)) |stmts| {
                    const locals = s.locals;
                    s.locals = try locals.clone(s.arena);
                    defer s.restoreLocals(locals);
                    break :blk try s.valueBlock(block, stmts, s.body_result orelse return error.UnsupportedBody, depth) orelse return error.UnsupportedBody;
                }
            };
            break :blk try s.infer(else_ref, depth + 1, null);
        };
        if (pending != s.early_returns.items.len) return error.UnsupportedBody;
        const right = s.variables;
        s.variables = incoming;
        // Error codes are local to their source set. Preserve the first
        // arm's numbering without extending the field's own error set.
        const codes = try s.arena.create(ErrorNames);
        codes.* = .{ .open = left.names.open, .names = try left.names.names.clone(s.arena) };
        const code = switch (other) {
            .error_literal => |name| try s.coerce(.{ .literal = try codes.code(s.arena, name) }, byte),
            .captured_error => |err| blk: {
                for (err.names.names.keys()) |name| _ = try codes.code(s.arena, name);
                break :blk try s.mapCapture(err, .{ .field = codes });
            },
            else => return error.TypeMismatch,
        };
        const no = try s.endArm(code);
        var plan = try assignment_join.plan(incoming, incoming, right);
        try s.mergeDefinitions(split, yes, no, &plan, .{ left.ref, code });
        return .{ .captured_error = .{ .names = codes, .ref = try s.merge(split, yes, no, .byte) } };
    }
    if (arm_value == .sequence) {
        const a = arm_value.sequence;
        if (a.array) return error.UnsupportedExpression;
        const yes = try s.endArm(a.ptr);
        try s.beginElse(split);
        const other = try s.conditionalOperand(else_ref, depth + 1, null, slice);
        if (other != .sequence or other.sequence.array) return error.TypeMismatch;
        const b = other.sequence;
        if (!a.elem.same(b.elem) or a.alignment != b.alignment) return error.TypeMismatch;
        const no = try s.endArm(b.ptr);
        // A shared constant length needs no transfer. Define it after the
        // join so neither arm's private definition escapes its block.
        const len = s.knownInt(.typed(usize_type, a.len));
        const fixed = len != null and len == s.knownInt(.typed(usize_type, b.len));
        if (!fixed) try s.joinOperands(yes, no, &.{ a.ptr, a.len }, &.{ b.ptr, b.len });
        return .{ .sequence = .{
            .elem = a.elem,
            .ptr = try s.merge(split, yes, no, .qword),
            .len = if (fixed) try s.coerce(.{ .literal = len.? }, usize_type) else try s.merge(split, yes, no, .qword),
            .array = false,
            .array_ptr = fixed and a.array_ptr and b.array_ptr,
            .alignment = a.alignment,
            .sentinel = if (a.exactSentinel(s) == b.exactSentinel(s)) a.sentinel else null,
            .writer = if (a.writer != .none and b.writer != .none) i.toRef() else .none,
            .local_storage = a.local_storage or b.local_storage,
            .table = if (a.table == b.table) a.table else null,
        } };
    }
    if (arg_type != null and arg_type.? == .float) arm_value = .{ .float = try s.coerceFloat(arm_value, arg_type.?.float) };
    if (arm_value == .optional_enum) {
        const yes = try s.endArm(arm_value.optional_enum.ref);
        try s.beginElse(split);
        const other = try s.optionalEnum(i, arm_value.optional_enum.ty, if (else_ref == .null_value) null else try s.infer(else_ref, depth + 1, null));
        arm_value.optional_enum.ref = try s.merge(split, yes, try s.endArm(other.optional_enum.ref), .qword);
        return arm_value;
    }
    if (else_ref == .null_value and arm_value != .optional) {
        const ty, const ref = try arm_value.scalarArgument();
        if (ty.storage() == .qword) return error.UnsupportedSignature;
        const payload = try Program.Payload.fromScalar(ty);
        arm_value = .typed(.{ .optional = payload }, try s.packPayload(ref));
    }
    if (arm_value == .enum_value) {
        const ty = arm_value.enum_value.ty;
        const yes = try s.endArm(arm_value.enum_value.ref);
        try s.beginElse(split);
        const other = try s.enumValue(i, ty, try s.infer(else_ref, depth + 1, null));
        const no = try s.endArm(other.enum_value.ref);
        return .{ .enum_value = .{ .ty = ty, .ref = try s.merge(split, yes, no, Program.storageWidth(ty.tag)) } };
    }
    if (arm_value == .boolean or arm_value == .optional or arm_value == .float) {
        const ty, const ref = try s.localWord(arm_value);
        const yes = try s.endArm(ref);
        try s.beginElse(split);
        const no = try s.endArm(try s.scalarValue(ty, else_ref, depth + 1));
        return .typed(ty, try s.merge(split, yes, no, ty.storage()));
    }
    if (arm_value != .integer) return error.UnsupportedExpression;
    const left = arm_value.integer;
    // An untyped true arm gets its width from the false arm. Reserve
    // its definition here so it stays inside the correct block.
    const first = if (left == .value) left.value.ref else try s.add(undefined);
    const yes = try s.endArm(first);
    try s.beginElse(split);
    const right = try s.expression(else_ref, depth + 1, if (arg_type != null and arg_type.? == .integer) arg_type.?.integer else null);
    const ty = try commonType(left, right) orelse return error.UnsupportedExpression;
    if (left == .literal) s.values.items[first] = try s.constant(left.literal, ty);
    const no = try s.endArm(if (right == .value) right.value.ref else try s.coerce(right, ty));
    for ([_]Operand{ left, right }, [_]ir.Ref{ yes, no }) |arm, block| {
        if (arm == .value and Program.storageWidth(arm.value.ty) != Program.storageWidth(ty) and arm.value.ty.signedness() == .signed) s.blocks.items[block].exit.jump.sign_extend = true;
    }
    return .{ .integer = Operand.typed(ty, try s.merge(split, yes, no, Program.storageWidth(ty))) };
}
