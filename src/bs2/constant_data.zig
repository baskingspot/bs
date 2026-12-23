//! Encode globals, arrays and tables into the snapshot arena. Names borrow
//! snapshot symbols; field scratch is temporary. Never copy host struct padding.

const std = @import("std");
const Allocator = std.mem.Allocator;

const aggregate = @import("aggregate");
const Data = @import("atom").Data;
const Pointer = @import("atom").Pointer;
const Diagnostic = @import("diagnostic").Diagnostic;
const Inst = @import("frontend").Zir.Inst;
const Ref = Inst.Ref;
const names = @import("names");
const Layout = @import("types").Layout;

const Files = @import("Files.zig");
const pointer = @import("pointer.zig");
const Program = @import("Program.zig");
const Sema = @import("Sema.zig");

/// Replay resolves callback queries against the current declarations.
/// Evaluated units always rebuild, so their slots can name snapshot symbols.
pub const Table = struct {
    pub const Slot = struct {
        offset: u32,
        target: union(enum) {
            callback: usize,
            evaluated: []const u8,
            interior: u32,
            named: struct { table: *const Table, offset: u32 = 0 },
            data: struct { symbol: []const u8, offset: u32 },
            // A function's other constant, rebound by dependency order on replay.
            sibling: struct { order: u32, offset: u32, named: bool },
        },
        string_descriptor: bool = false,
    };

    bytes: []const u8,
    alignment: u32,
    slots: []const Slot,
    // Repeated reads of one file constant must address the same table.
    symbol: ?[]const u8 = null,
    public: ?Data.Export = null,

    /// Zig may merge equal unnamed constants, so their contents can name them.
    /// Every reader of one constant then finds the same copy.
    pub fn contentName(table: *const Table, arena: Allocator) ![]const u8 {
        std.debug.assert(table.selfContained());
        var hash: std.crypto.hash.Blake3 = .init(.{});
        var word: [8]u8 = undefined;
        writeBits(&word, table.bytes.len);
        hash.update(&word);
        hash.update(table.bytes);
        for (table.slots) |slot| for ([_]u64{ slot.offset, slot.target.interior, @intFromBool(slot.string_descriptor) }) |n| {
            writeBits(&word, n);
            hash.update(&word);
        };
        var digest: [32]u8 = undefined;
        hash.final(&digest);
        return arena.print(":backing:{d}:{x}", .{ table.alignment, &digest });
    }

    pub fn selfContained(table: Table) bool {
        for (table.slots) |slot| if (slot.target != .interior) return false;
        return true;
    }

    // Evaluated callbacks have symbols, not query indices in the caller.
    pub fn capturable(table: Table) bool {
        for (table.slots) |slot| if (slot.target != .interior and slot.target != .evaluated) return false;
        return true;
    }

    /// Place the strings after their pointers in a single read-only atom.
    /// Even the empty string has an addressable trailing zero.
    pub fn strings(arena: Allocator, p: *const Program, array: Program.Array) !?Table {
        const layout = try array.layout();
        const operands = array.storage.operands;
        var size = layout.size;
        for (operands) |op| {
            const i = op.toIndex() orelse return null;
            if (p.tag(i) != .str) return null;
            const len = p.data(i).str.get(p.zir).len;
            if (array.elem.address.passing == .const_array and len != array.elem.address.len) return error.ArrayLengthMismatch;
            size = std.math.cast(u32, size + @as(usize, len) + 1) orelse return error.OutOfRange;
        }
        const bytes = try arena.alloc(u8, @max(1, size));
        @memset(bytes, 0);
        if (array.sentinel) |bits| writeBits(bytes[layout.size - 8 ..][0..8], bits);
        const slots = try arena.alloc(Slot, operands.len);
        var cursor = layout.size;
        for (operands, slots, 0..) |op, *slot, index| {
            const str = p.data(op.toIndex().?).str.get(p.zir);
            slot.* = .{ .offset = @intCast(index * 8), .target = .{ .interior = cursor } };
            @memcpy(bytes[cursor..][0..str.len], str);
            cursor += @intCast(str.len + 1);
        }
        return .{ .bytes = bytes, .alignment = layout.alignment, .slots = slots };
    }

    pub fn encodeTable(t: Table, arena: Allocator, symbol: []const u8, pointers: []Pointer) !Data {
        std.mem.sort(Pointer, pointers, {}, lessThan);
        const d = Data.initialized(symbol, .rodata, try arena.dupe(u8, t.bytes), t.alignment, pointers);
        try d.validate();
        return d;
    }

    fn emitEvaluated(table: Table, arena: Allocator, atoms: *std.array_hash_map.String(Data), target: []const u8) !void {
        // Insert children before taking a slot that growth could invalidate.
        for (table.slots) |entry| if (entry.target == .named) {
            const child = entry.target.named.table;
            try child.emitEvaluated(arena, atoms, child.symbol.?);
        };
        const slot = try atoms.getOrPut(arena, target);
        if (!slot.found_existing) {
            const callbacks = try arena.alloc(Pointer, table.slots.len);
            for (callbacks, table.slots) |*ptr, entry| ptr.* = switch (entry.target) {
                .evaluated => |symbol| .{ .offset = entry.offset, .target = symbol, .target_offset = 0, .encoding = .callback64 },
                .data => |data| .{ .offset = entry.offset, .target = data.symbol, .target_offset = data.offset, .encoding = .abs64 },
                .interior => |offset| .{ .offset = entry.offset, .target = target, .target_offset = offset, .encoding = .abs64 },
                .named => |child| .{ .offset = entry.offset, .target = child.table.symbol.?, .target_offset = child.offset, .encoding = .abs64 },
                .callback, .sibling => return error.UnsupportedSignature,
            };
            slot.value_ptr.* = try table.encodeTable(arena, target, callbacks);
        }
    }

    pub fn lessThan(_: void, lhs: Pointer, rhs: Pointer) bool {
        return lhs.offset < rhs.offset;
    }
};

pub const GlobalTable = struct {
    owner: Files.Decl,
    symbol: ?[]const u8, // An overridden default is checked but never emitted.
    record: *const Program.Record,
    literal: Inst.Index,
    named: bool,
};

pub const Address = union(enum) {
    named: NamedAddress,
    evaluated: Evaluated,

    pub const Evaluated = struct { offset: u32, binding: *const Sema.Binding, target_offset: u32 = 0 };
};

const NamedAddress = struct {
    field: Program.Record.Field,
    name: []const u8,
    cell: ?*const Cell = null,
    string: ?[]const u8 = null,
    literal: ?struct { index: Inst.Index, table: *const Program.Record, source: Files.Decl, named: bool = false } = null,
};

pub const Cell = struct {
    decl: Files.Decl,
    global: Program.Global,
    sema: ?*Sema = null,

    // The destination owns the symbol and storage class, but the initializer
    // owns the ZIR, source locations and names used by its relocations.
    pub fn initializer(cell: Cell, files: *Files) Cell {
        const source = cell.global.initializer orelse return cell;
        const record = cell.global.ty.record;
        const file = files.by_path.get(record.file).?;
        var result = cell;
        switch (source) {
            .file => |index| {
                result.decl = file.declaration(index);
                result.global.owner = null;
            },
            .member => |index| {
                result.decl.file = file;
                result.decl.decl = file.program.zir.getDeclaration(index);
            },
        }
        return result;
    }

    fn resolve(cell: Cell, arena: Allocator, address: NamedAddress) !Cell {
        const file = cell.decl.file;
        const p = &file.program;
        const scope: ?names.Container = if (cell.global.owner) |owner| .{ .owner = owner, .scope = .checked } else null;
        const binding = try names.lookup(&p.zir, &p.decls, scope, address.name);
        const decl = switch (binding) {
            .file => |index| file.declaration(index),
            .sibling => |index| blk: {
                // Keep the defining namespace's prefix, even after inlining
                // into another file. The prefix can itself contain colons.
                const symbol = cell.decl.symbol;
                const len = p.zir.nullTerminatedString(cell.decl.decl.name).len;
                const sibling = try arena.print("{s}{s}", .{ symbol[0 .. symbol.len - len], address.name });
                break :blk Files.Decl.init(file, p.zir.getDeclaration(index), sibling);
            },
            .missing => return error.MissingMember,
        };
        try p.checkDecl(decl.decl);
        if (decl.decl.is_threadlocal) return error.RuntimeArgument;
        const writable = switch (address.field.ty) {
            .record_pointer => |ptr| ptr.writable,
            .context, .optional_context => |access| access,
            else => return error.UnsupportedSignature,
        };
        if (decl.decl.kind != .@"var" and (writable or decl.decl.kind != .@"const")) return error.TypeMismatch;
        const target = try p.global(decl.decl, if (binding == .sibling) cell.global.owner else null, null);
        if (address.field.ty == .record_pointer) {
            const expected = if (address.field.ty.record_pointer.target) |name| blk: {
                if (name.start != .decl or name.fields.len != 0) return error.UnsupportedSignature;
                break :blk try p.argumentRecord(name.start.decl) orelse return error.UnsupportedSignature;
            } else cell.global.ty.record;
            if (target.ty != .record or !target.ty.record.sameType(expected)) return error.TypeMismatch;
            if (address.field.ty.record_pointer.alignment) |required| {
                const actual = if (target.alignment) |a| a.toByteUnits() else expected.layout.alignment;
                if (actual < required.toByteUnits()) return error.TypeMismatch;
            }
        }
        return .{ .decl = decl, .global = target, .sema = cell.sema };
    }
};

/// Rebuild the reachable data even on a code hit. Mark each symbol before
/// following its edges so cycles need neither recursion nor placeholder bytes.
pub fn globals(arena: Allocator, scratch: Allocator, files: *Files, atoms: *std.array_hash_map.String(Data), tables: *std.ArrayList(GlobalTable), root: Cell) !void {
    var pending: std.ArrayList(Cell) = .empty;
    var addresses: std.ArrayList(Address) = .empty;
    const empty = ":empty-slice";
    var needs_empty = false;
    var current = root;
    while (true) : (current = pending.pop() orelse break) {
        const symbol = current.decl.symbol;
        const slot = try atoms.getOrPut(arena, symbol);
        if (slot.found_existing) continue;
        addresses.clearRetainingCapacity();
        const kind: Data.Kind = if (current.decl.decl.kind == .@"const") .rodata else .data;
        if (current.global.element_address) |address| {
            const pointers = try arena.alloc(Pointer, 1);
            pointers[0] = .{ .offset = 0, .target = address.symbol, .target_offset = address.offset, .encoding = .abs64 };
            slot.value_ptr.* = .initialized(symbol, kind, &@as([8]u8, @splat(0)), 8, pointers);
            slot.value_ptr.is_tls = files.usesTls(current.decl.decl.is_threadlocal);
            try slot.value_ptr.validate();
            const target = try atoms.getOrPut(arena, address.symbol);
            if (!target.found_existing) {
                const section: Data.Kind = if (address.writable) .data else .rodata;
                target.value_ptr.* = try encode(arena, scratch, &current.decl.file.program, address.symbol, section, address.array);
            }
            continue;
        }
        const initializer = current.initializer(files);
        var data = try storage(arena, scratch, files, initializer, symbol, kind, &addresses, tables);
        data.is_tls = files.usesTls(current.decl.decl.is_threadlocal);
        if (current.global.alignment) |alignment| data.alignment = alignment.toByteUnits();
        const pointers = try arena.alloc(Pointer, addresses.items.len);
        for (addresses.items, pointers) |entry, *ptr| {
            if (entry == .evaluated) {
                const binding = entry.evaluated.binding;
                const target = switch (binding.dependency.kind) {
                    .data => |array| blk: {
                        const base = binding.decl;
                        if (!atoms.contains(base.symbol)) {
                            const section: Data.Kind = if (base.decl.kind == .@"var") .data else .rodata;
                            if (array.storage == .frozen) for (array.storage.frozen.table.slots) |link| {
                                if (link.target != .named) continue;
                                const child = link.target.named.table;
                                try child.emitEvaluated(arena, atoms, child.symbol.?);
                            };
                            try atoms.put(arena, base.symbol, try encode(arena, scratch, &base.file.program, base.symbol, section, array));
                        }
                        break :blk base.symbol;
                    },
                    .global => |g| blk: {
                        if (binding.decl.decl.is_threadlocal) return error.RuntimeArgument;
                        try pending.append(scratch, .{ .decl = binding.decl, .global = g, .sema = current.sema });
                        break :blk binding.decl.symbol;
                    },
                    .literal_aggregate => |table| blk: {
                        const symbol_name = if (binding.dependency.target != null) binding.decl.symbol else table.symbol orelse return error.UnsupportedSignature;
                        try table.emitEvaluated(arena, atoms, symbol_name);
                        break :blk symbol_name;
                    },
                    else => return error.UnsupportedSignature,
                };
                ptr.* = .{ .offset = entry.evaluated.offset, .target = target, .target_offset = entry.evaluated.target_offset, .encoding = .abs64 };
                continue;
            }
            const address = entry.named;
            if (address.string) |bytes| {
                const target = try arena.print(":string:{d}:{s}", .{ address.field.offset, symbol });
                const storage_bytes = try arena.alloc(u8, bytes.len + 1);
                @memcpy(storage_bytes[0..bytes.len], bytes);
                storage_bytes[bytes.len] = 0;
                try atoms.put(arena, target, .rodata(target, storage_bytes, 1));
                ptr.* = .{ .offset = address.field.offset, .target = target, .target_offset = 0, .encoding = .abs64 };
                continue;
            }
            if (address.field.ty == .slice or address.field.ty == .sentinel_slice) {
                needs_empty = true;
                ptr.* = .{ .offset = address.field.offset, .target = empty, .target_offset = 0, .encoding = .abs64 };
                continue;
            }
            if (address.literal) |literal| {
                const source = literal.source;
                // One literal in a factory has a table for each specialization.
                if (!literal.named) if (source.enclosing) |scope| if (scope.factory != null) return error.UnsupportedSignature;
                // Copies of the same constant point at the same literal.
                const target = if (literal.named) source.symbol else try arena.print(":table:{d}:{s}", .{ @backingInt(literal.index), source.file.path });
                try tables.append(scratch, .{ .owner = source, .symbol = target, .record = literal.table, .literal = literal.index, .named = literal.named });
                ptr.* = .{ .offset = address.field.offset, .target = target, .target_offset = 0, .encoding = .abs64 };
                continue;
            }
            const target = if (address.cell) |cell| cell.* else try initializer.resolve(arena, address);
            ptr.* = .{ .offset = address.field.offset, .target = target.decl.symbol, .target_offset = 0, .encoding = .abs64 };
            try pending.append(scratch, target);
        }
        std.mem.sort(Pointer, pointers, {}, Table.lessThan);
        if (pointers.len != 0) data.pointers = pointers;
        try data.validate();
        // Inserting literal storage may have moved the cell's slot.
        atoms.getPtr(symbol).?.* = data;
    }
    // A present empty slice needs a non-null pointer. A zero word also
    // supplies the addressable sentinel for both bytes and nullable pointers.
    if (needs_empty) try atoms.put(arena, empty, .rodata(empty, &@as([8]u8, @splat(0)), 8));
}

fn storage(arena: Allocator, scratch: Allocator, files: *Files, cell: Cell, symbol: []const u8, kind: Data.Kind, addresses: *std.ArrayList(Address), tables: *std.ArrayList(GlobalTable)) !Data {
    const p = &cell.decl.file.program;
    const global = cell.global;
    if (global.storage == .optional_records) {
        const layout = global.storage.optional_records;
        return .bss(symbol, @max(1, layout.size), layout.alignment);
    }
    if (global.storage == .error_union) {
        const eu = global.storage.error_union;
        const bytes = try arena.alloc(u8, eu.layout.size);
        @memset(bytes, if (global.operand == .undef) 0xaa else 0);
        if (global.operand.toIndex()) |i| if (p.tag(i) == .error_value) {
            const code = try (try files.errorCodes(arena)).encode(p.data(i).str_tok.get(p.zir));
            writeBits(bytes[eu.error_offset..][0..2], code);
            return .initialized(symbol, kind, bytes, eu.layout.alignment, &.{});
        };
        try write(p, bytes[eu.payload_offset..], global.ty.scalar, global.operand);
        return .initialized(symbol, kind, bytes, eu.layout.alignment, &.{});
    }
    const layout: Layout = if (global.storage == .pointer)
        .{ .size = if (global.storage.pointer.passing.isSlice()) 16 else 8, .alignment = 8 }
    else
        global.ty.layout();
    if (global.storage == .optional_record or global.storage == .optional_integer) return .bss(symbol, try std.math.add(u32, layout.size, layout.alignment), layout.alignment);
    if (global.storage == .tag) {
        const bytes = try arena.alloc(u8, layout.size);
        writeBits(bytes, global.tags[0]);
        return .initialized(symbol, kind, bytes, layout.alignment, &.{});
    }
    if (global.storage == .direct and global.ty == .callback) {
        if (global.operand == .null_value) return .bss(symbol, 8, 8);
        const writer = cell.sema orelse return error.UnsupportedSignature;
        const pointers = try arena.alloc(Pointer, 1);
        pointers[0] = .{ .offset = 0, .target = try writer.globalCallback(global), .target_offset = 0, .encoding = .callback64 };
        return .initialized(symbol, kind, &@as([8]u8, @splat(0)), 8, pointers);
    }
    if (global.storage == .pointer and global.operand == .null_value) return .bss(symbol, layout.size, layout.alignment);
    if (kind == .data and global.operand == .zero and global.ty == .scalar and cell.decl.decl.linksection_body == null) return .bss(symbol, layout.size, layout.alignment);
    if (global.operand == .undef) {
        const bytes = try arena.alloc(u8, layout.size);
        @memset(bytes, 0xaa);
        return .initialized(symbol, kind, bytes, layout.alignment, &.{});
    }
    if (global.storage == .pointer and global.storage.pointer.passing.isSlice()) {
        const i = global.operand.toIndex().?;
        const string = if (p.tag(i) == .str) p.data(i).str.get(p.zir) else null;
        if (string == null and global.ty.layout().alignment > 8) return error.UnsupportedSignature;
        const bytes = try arena.alloc(u8, layout.size);
        @memset(bytes, 0);
        if (string) |literal| writeBits(bytes[8..16], literal.len);
        const ty: Program.Record.FieldType = .{ .slice = .{ .elem = global.ty, .writable = global.storage.pointer.passing == .mutable_slice } };
        try addresses.append(scratch, .{ .named = .{ .field = .{ .name = "", .ty = ty, .offset = 0, .default_body = null, .fixed = false, .empty_slice_default = false }, .name = "", .string = string } });
        return .initialized(symbol, kind, bytes, layout.alignment, &.{});
    }
    if (global.storage == .pointer) {
        const writer = cell.sema orelse return error.UnsupportedSignature;
        const ptr = global.storage.pointer;
        try addresses.append(scratch, .{ .evaluated = try writer.globalTarget(cell.decl, global.ty, .{
            .passing = ptr.passing,
            .optional = ptr.optional,
            .alignment = ptr.alignment,
            .operand = global.operand,
            .offset = 0,
        }) });
        return .initialized(symbol, kind, try arena.dupe(u8, &@as([8]u8, @splat(0))), 8, &.{});
    }
    if (global.ty == .scalar or global.ty == .union_storage) return encode(arena, scratch, p, symbol, kind, .literal(global.ty, &.{global.operand}, null));
    const bytes = try arena.alloc(u8, layout.size);
    @memset(bytes, 0);
    if (global.ty == .vector) {
        const lane = try global.ty.vector.storageLane();
        const stride = lane.layout().size;
        const init = try p.arrayInit(global.operand.toIndex().?);
        for (init.operands, 0..) |operand, i| try write(p, bytes[i * stride ..][0..stride], lane, operand);
        return .initialized(symbol, kind, bytes, layout.alignment, &.{});
    }
    const record = global.ty.record;
    const defaults = files.by_path.get(record.file).?;
    const writer: GlobalWriter = .{ .files = files, .decl = cell.decl, .addresses = addresses, .tables = tables, .tags = .{ .root = global.tags }, .sema = cell.sema, .scope = if (global.initializer != null) record else null };
    // Only factory constructors need the captured arguments. A literal
    // initializes the resolved fields just like a non-generic record.
    const operand = global.operand.toIndex();
    const tag = if (operand) |i| p.tag(i) else null;
    if (record.factory != null and global.initializer == null and (tag == .call or tag == .field_call)) {
        try writer.factoryInit(scratch, bytes, record, defaults, operand.?);
    } else if (tag == .field_call) {
        const i = operand.?;
        const call = p.zir.extraData(Inst.FieldCall, p.data(i).pl_node.payload_index).data;
        // Preserve the empty slice relocation instead of copying a borrowed slice.
        const empty_string = if (call.flags.args_len == 1 and record.hasBorrow(.slice)) blk: {
            const arg = (try names.setCall(&p.zir, i)).argument;
            break :blk arg.len == 2 and p.tag(arg[0]) == .str and p.data(arg[0]).str.get(p.zir).len == 0 and try Program.generic.operand(p.zir, i, arg[1]) == arg[0].toRef();
        } else false;
        if (call.flags.args_len != 0 and !empty_string) {
            try writer.evaluateRecord(scratch, bytes, record, i, null);
        } else {
            const method = try writer.member(defaults, record, p.zir.nullTerminatedString(call.field_name_start));
            try writer.construct(scratch, bytes, record, defaults, method, if (empty_string) .empty_slice else .none);
        }
    } else if (tag == .call) {
        try writer.evaluateRecord(scratch, bytes, record, operand.?, null);
    } else {
        const init = global.evaluated orelse try p.recordFields(global.ty, global.operand, try scratch.alloc(aggregate.InitField, record.fields.len), global.owner);
        if (operand != null and try addressInit(writer, &defaults.program, record, init)) {
            try writer.evaluateRecord(scratch, bytes, record, operand.?, null);
        } else try writeRecord(scratch, p, &defaults.program, bytes, record, init, writer);
    }
    return .initialized(symbol, kind, bytes, layout.alignment, &.{});
}

// Fixed rows store their string descriptors inline. Only nested slices
// need a leading table of row pointers and lengths.
fn stringRows(arena: Allocator, scratch: Allocator, p: *const Program, symbol: []const u8, operands: []const Ref, shape: union(enum) { flat, nested, fixed: u32 }, alignment: u32) !Data {
    const rows = try scratch.alloc([]const Ref, if (shape == .flat) 1 else operands.len);
    const outer = if (shape == .nested) operands.len else 0;
    var count: usize = outer;
    var size: usize = 0;
    for (rows, 0..) |*row, i_row| {
        row.* = switch (shape) {
            .flat => operands,
            .nested => try aggregate.referenceOperands(&p.zir, operands[i_row].toIndex() orelse return error.UnsupportedSignature) orelse return error.UnsupportedSignature,
            .fixed => |width| blk: {
                const init = try p.arrayInit(operands[i_row].toIndex() orelse return error.TypeMismatch);
                if (p.tag(init.ty.toIndex() orelse return error.TypeMismatch) != .array_init_elem_type) {
                    const ty = try p.arrayType(init.ty);
                    if (ty.sentinel != .none or try p.integer(ty.len) != width) return error.TypeMismatch;
                    const child = if (ty.elem_type.toIndex() != null and p.tag(ty.elem_type.toIndex().?) == .decl_val) named: {
                        const alias = p.decls.get(try p.declName(ty.elem_type)) orelse return error.TypeMismatch;
                        if (alias.kind != .@"const" or alias.type_body != null) return error.TypeMismatch;
                        break :named try p.scalarBody(alias.value_body orelse return error.TypeMismatch);
                    } else ty.elem_type;
                    const ptr = try pointer.decode(&p.zir, child) orelse return error.TypeMismatch;
                    if (!(try Program.Element.sliceType(ptr)).same(Sema.string_element)) return error.TypeMismatch;
                }
                if (init.operands.len != width) return error.ArrayLengthMismatch;
                break :blk init.operands;
            },
        };
        count += row.len;
        for (row.*) |item| {
            const i = item.toIndex() orelse return error.UnsupportedSignature;
            if (p.tag(i) != .str) return error.UnsupportedSignature;
            size += p.data(i).str.get(p.zir).len + 1;
        }
    }
    const total = std.math.cast(u32, count * 16 + size) orelse return error.OutOfRange;
    const bytes = try arena.alloc(u8, @max(total, 1));
    @memset(bytes, 0);
    const pointers = try arena.alloc(Pointer, count);
    var next = outer;
    var cursor = count * 16;
    for (rows, 0..) |row, index| {
        if (shape == .nested) {
            pointers[index] = .{ .offset = @intCast(index * 16), .target = symbol, .target_offset = if (row.len == 0) 0 else @intCast(next * 16), .encoding = .abs64 };
            writeBits(bytes[index * 16 + 8 ..][0..8], row.len);
        }
        for (row) |item| {
            const str = p.data(item.toIndex().?).str.get(p.zir);
            pointers[next] = .{ .offset = @intCast(next * 16), .target = symbol, .target_offset = @intCast(cursor), .encoding = .abs64 };
            writeBits(bytes[next * 16 + 8 ..][0..8], str.len);
            @memcpy(bytes[cursor..][0..str.len], str);
            cursor += str.len + 1;
            next += 1;
        }
    }
    return .initialized(symbol, .rodata, bytes, alignment, pointers);
}

/// Whether rows of bytes are written as integers instead of as strings.
fn byteRows(p: *const Program, operands: []const Ref) bool {
    for (operands) |operand| if ((aggregate.referenceOperands(&p.zir, operand.toIndex() orelse return false) catch null) == null) return false;
    return operands.len != 0;
}

/// Slice descriptors first, then each literal's integers.
fn integerRows(arena: Allocator, scratch: Allocator, p: *const Program, symbol: []const u8, operands: []const Ref, scalar: Program.Scalar, alignment: u32) !Data {
    const child = scalar.layout();
    var bytes: std.ArrayList(u8) = .empty;
    try bytes.appendNTimes(scratch, 0, operands.len * 16);
    const pointers = try arena.alloc(Pointer, operands.len);
    for (operands, pointers, 0..) |operand, *ptr, index| {
        const items = try aggregate.referenceOperands(&p.zir, operand.toIndex() orelse return error.UnsupportedSignature) orelse return error.UnsupportedSignature;
        const start = std.mem.alignForward(usize, bytes.items.len, child.alignment);
        const end = start + items.len * child.size;
        ptr.* = .{ .offset = @intCast(index * 16), .target = symbol, .target_offset = if (items.len == 0) 0 else std.math.cast(u32, start) orelse return error.OutOfRange, .encoding = .abs64 };
        writeBits(bytes.items[index * 16 + 8 ..][0..8], items.len);
        if (items.len == 0) continue;
        try bytes.appendNTimes(scratch, 0, end - bytes.items.len);
        for (items, 0..) |item, n| try write(p, bytes.items[start + n * child.size ..][0..child.size], scalar, item);
    }
    return .initialized(symbol, .rodata, try arena.dupe(u8, bytes.items), alignment, pointers);
}

pub fn encode(arena: Allocator, scratch: Allocator, p: *const Program, symbol: []const u8, kind: Data.Kind, array: Program.Array) !Data {
    return encodeArray(arena, scratch, p, symbol, kind, array, null);
}

pub fn needsWriter(array: Program.Array) bool {
    if (array.storage != .operands) return false;
    if (array.elem == .named_address) return true;
    if (array.elem != .record) return false;
    if (array.elem.record.factory != null) return true;
    for (array.elem.record.fields) |field| {
        if (field.ty == .record_pointer or field.ty == .tag or field.ty == .scalar) return true;
    }
    return false;
}

pub fn linkedArray(s: *Sema, addresses: *std.ArrayList(Address), tables: *std.ArrayList(GlobalTable), array: Program.Array) !Data {
    const decl = s.caller;
    const writer: GlobalWriter = .{ .files = s.files, .decl = decl, .sema = s, .addresses = addresses, .tables = tables, .tags = .{ .nested = array.owner }, .source = .array };
    const kind: Data.Kind = if (decl.decl.kind == .@"var") .data else .rodata;
    var data = try encodeArray(s.symbols, s.arena, &decl.file.program, decl.symbol, kind, array, writer);
    data.is_tls = s.files.usesTls(decl.decl.is_threadlocal);
    return data;
}

fn encodeArray(arena: Allocator, scratch: Allocator, p: *const Program, symbol: []const u8, kind: Data.Kind, array: Program.Array, writer: ?GlobalWriter) !Data {
    const elem = array.elem;
    const stride = elem.layout();
    var layout = try array.layout();
    // SysV AMD64 gives array variables of at least 16 bytes a 16-byte
    // minimum alignment. This affects placement, not the array type.
    if (kind == .data and layout.size >= 16) layout.alignment = @max(16, layout.alignment);
    if (array.alignment) |a| layout.alignment = @intCast(@max(layout.alignment, a.toByteUnits()));
    // An empty computed slice still needs an addressable backing symbol.
    if (kind == .rodata and layout.size == 0 and array.len() == 0)
        return .initialized(symbol, kind, "\x00", layout.alignment, &.{});
    const operands = switch (array.storage) {
        .operands => |items| items,
        .evaluated => |bytes| return .initialized(symbol, kind, bytes, layout.alignment, &.{}),
        .frozen => |f| {
            if (kind != .rodata) return error.UnsupportedBody;
            const pointers = try arena.alloc(Pointer, f.table.slots.len);
            for (pointers, f.table.slots) |*ptr, slot| {
                ptr.* = switch (slot.target) {
                    .interior => |offset| .{ .offset = slot.offset, .target = symbol, .target_offset = offset, .encoding = .abs64 },
                    .evaluated => |target| .{ .offset = slot.offset, .target = target, .target_offset = 0, .encoding = .callback64 },
                    .data => |target| .{ .offset = slot.offset, .target = target.symbol, .target_offset = target.offset, .encoding = .abs64 },
                    .named => |child| .{ .offset = slot.offset, .target = child.table.symbol.?, .target_offset = child.offset, .encoding = .abs64 },
                    else => return error.UnsupportedSignature,
                };
            }
            var table = f.table.*;
            table.alignment = @max(table.alignment, layout.alignment);
            return table.encodeTable(arena, symbol, pointers);
        },
        .snapshot => |cells| {
            const image = try arena.alloc(u8, cells.len);
            for (cells, image) |cell, *byte| byte.* = cell orelse 0xaa;
            return .initialized(symbol, kind, image, layout.alignment, &.{});
        },
        .uninitialized => return .bss(symbol, @max(1, layout.size), layout.alignment),
    };
    if (kind == .rodata and elem == .slice and array.sentinel == null) {
        const nested = elem.slice.child == .nested and elem.slice.child.nested == Program.Element.byte.scalar.integer;
        if (nested or (elem.same(Sema.string_element) and !byteRows(p, operands))) return stringRows(arena, scratch, p, symbol, operands, if (nested) .nested else .flat, layout.alignment);
        const row = elem.slice;
        if (row.child == .integer and !row.writable and !row.optional and row.sentinel == null and row.alignment == null)
            return integerRows(arena, scratch, p, symbol, operands, .{ .integer = row.child.integer }, layout.alignment);
    }
    if (kind == .rodata and elem == .slice_row and array.sentinel == null and elem.rowInfo().?.elem.same(Sema.string_element))
        return stringRows(arena, scratch, p, symbol, operands, .{ .fixed = elem.slice_row.len }, layout.alignment);
    // Even a zero-length slice needs an aligned address for the relocation.
    const bytes = try arena.alloc(u8, @max(1, layout.size));
    @memset(bytes, 0);
    var strings: std.ArrayList(RecordString) = .empty;
    const fields = try scratch.alloc(aggregate.InitField, if (elem == .record) elem.record.fields.len else 0);
    for (operands, 0..) |operand, i| {
        const row = bytes[i * stride.size ..][0..stride.size];
        switch (elem) {
            .comptime_record, .prototype, .optional_record, .optional_tagged, .slice_row => return error.UnsupportedSignature,
            .type_value, .slice, .incomplete, .wide_row, .enum_row, .record_row, .packed_row, .vector_row, .vector, .callback, .address, .record_address, .optional_record_address, .const_indirect, .optional_address, .extended, .enumeration, .packed_record => return error.UnsupportedSignature,
            .wide_integer => |wide| {
                const value = try p.globalOperand(operand);
                if (value == .undef) @memset(row, 0xaa) else try (try p.integerLiteral(scratch, value)).writeField(row, 0, wide.ty);
            },
            .named_address => |target| {
                const w = writer orelse return error.UnsupportedSignature;
                if (target.writable) return error.UnsupportedSignature;
                const binding = try w.sema.?.arrayPointerBinding(.{ .incomplete = target.identity }, null, operand);
                try w.addresses.append(scratch, .{ .evaluated = .{ .offset = @intCast(i * stride.size), .binding = binding } });
            },
            .row => |ty| try writeRow(p, row, ty, operand),
            .wide_optional => |payload| try writeOptional(p, row, payload, operand),
            .optional_vector => |v| if (operand != .null_value) {
                try writeVectorSplat(p, row, v, operand);
                row[(try v.layout()).size] = 1;
            },
            .error_record => return error.UnsupportedSignature,
            .error_vector => |v| {
                const value = operand.toIndex() orelse return error.UnsupportedExpression;
                if (p.tag(value) == .error_value) {
                    row[v.storage.error_offset] = try v.errors.status(p.data(value).str_tok.get(p.zir));
                } else try writeVectorSplat(p, row[v.storage.payload_offset..], v.payload, operand);
            },
            .scalar => |ty| try write(p, row, ty, operand),
            .union_storage => |u| try writeTagged(p, row, u.tagged orelse return error.UnsupportedSignature, operand, null),
            .record => |record| {
                var context = writer;
                if (context) |*w| w.offset = @intCast(i * stride.size);
                if (record.factory != null) if (operand.toIndex()) |call| if (p.tag(call) == .call) {
                    const w = context orelse return error.UnsupportedSignature;
                    try w.factoryInit(scratch, row, record, w.files.by_path.get(record.file).?, call);
                    continue;
                };
                const init = try p.recordFields(elem, operand, fields, array.owner);
                const start = strings.items.len;
                try writeRecordRow(scratch, p, p, row, record, init, context, if (kind == .rodata) &strings else null);
                for (strings.items[start..]) |*str| str.offset += @intCast(i * stride.size);
            },
        }
    }
    if (array.sentinel) |bits| writeBits(bytes[layout.size - stride.size ..], bits);
    if (strings.items.len != 0) {
        // Keep the row stride fixed. Place aligned slice descriptors after
        // the records, before the variable-length terminated strings.
        var descriptors = layout.size;
        for (0..strings.items.len) |index| {
            const field = &strings.items[index];
            if (field.target != .items) continue;
            const items = field.target.items;
            field.target = .{ .interior = if (items.len == 0) 0 else descriptors };
            for (items) |operand| {
                const i = operand.toIndex() orelse return error.TypeMismatch;
                if (p.tag(i) != .str) return error.UnsupportedExpression;
                try strings.append(scratch, .{ .offset = descriptors, .target = .{ .bytes = p.data(i).str.get(p.zir) } });
                descriptors = std.math.add(u32, descriptors, 16) catch return error.OutOfRange;
            }
        }
        var size = descriptors;
        for (strings.items) |str| if (str.target == .bytes) {
            size = std.math.cast(u32, size + str.target.bytes.len + 1) orelse return error.OutOfRange;
        };
        const image = try arena.realloc(bytes, size);
        @memset(image[layout.size..descriptors], 0);
        const pointers = try arena.alloc(Pointer, strings.items.len);
        var cursor = descriptors;
        for (strings.items, pointers) |str, *ptr| {
            ptr.* = .{ .offset = str.offset, .target = symbol, .target_offset = cursor, .encoding = .abs64 };
            if (str.target == .interior) {
                ptr.target_offset = str.target.interior;
                continue;
            }
            const text = str.target.bytes;
            if (str.offset >= layout.size) writeBits(image[str.offset + 8 ..][0..8], text.len);
            @memcpy(image[cursor..][0..text.len], text);
            cursor += @intCast(text.len);
            image[cursor] = 0;
            cursor += 1;
        }
        std.mem.sort(Pointer, pointers, {}, Table.lessThan);
        return .initialized(symbol, kind, image, layout.alignment, pointers);
    }
    return .initialized(symbol, kind, bytes, layout.alignment, &.{});
}

pub fn recordSplat(arena: Allocator, scratch: Allocator, p: *const Program, record: *const Program.Record, len: u64, operand: Ref, owner: ?Inst.Index) !Program.Array {
    const stride = record.layout.size;
    if (stride == 0 or len == 0) return error.UnsupportedSignature;
    const bytes = try arena.alloc(u8, (try record.layout.array(len)).size);
    const row = bytes[0..stride];
    @memset(row, 0);
    const fields = try scratch.alloc(aggregate.InitField, record.fields.len);
    const init = try p.recordFields(.{ .record = record }, operand, fields, owner);
    try writeRecord(scratch, p, p, row, record, init, null);
    repeatFirst(bytes, stride, len);
    return .{ .elem = .{ .record = record }, .storage = .{ .evaluated = bytes }, .sentinel = null, .owner = owner };
}

fn repeatFirst(bytes: []u8, stride: usize, len: usize) void {
    for (1..len) |i| @memcpy(bytes[i * stride ..][0..stride], bytes[0..stride]);
}

// A length-only read still checks the initializer, without allocating its storage.
pub fn validateLiteral(p: *const Program, array: Program.Array) !void {
    if (array.elem != .scalar and array.elem != .row) return error.UnsupportedSignature;
    try writeElements(p, null, array.elem, array.storage.operands);
}

fn writeRow(p: *const Program, dest: ?[]u8, ty: Program.Element.Row, operand: Ref) !void {
    if (operand == .undef) {
        if (dest) |bytes| @memset(bytes, 0xaa);
        return;
    }
    const i = operand.toIndex() orelse return error.TypeMismatch;
    if (p.tag(i) == .array_init_ref) return error.TypeMismatch;
    const init = try p.arrayInit(i);
    if (init.operands.len != ty.len()) return error.ArrayLengthMismatch;
    if (p.tag(init.ty.toIndex() orelse return error.TypeMismatch) != .array_init_elem_type) {
        var expected: Program.Element = .{ .row = ty };
        var actual = init.ty;
        while (expected == .row) {
            const explicit = try p.arrayType(actual);
            if (explicit.sentinel != .none or try p.integer(explicit.len) != expected.row.len()) return error.TypeMismatch;
            expected = expected.row.element();
            actual = explicit.elem_type;
        }
        if (!expected.same(try p.element(actual))) return error.TypeMismatch;
    }
    try writeElements(p, dest, ty.element(), init.operands);
}

fn writeElements(p: *const Program, dest: ?[]u8, child: Program.Element, operands: []const Ref) anyerror!void {
    const stride = child.layout().size;
    if (child == .scalar and stride > @sizeOf(u64)) return error.UnsupportedSignature;
    var scratch: [8]u8 = undefined;
    for (operands, 0..) |item, i| {
        const bytes = if (dest) |out| out[i * stride ..][0..stride] else null;
        if (child == .row) try writeRow(p, bytes, child.row, item) else try write(p, bytes orelse scratch[0..stride], child.scalar, item);
    }
}

// A runtime field initializer may use the same constant constructor as a global.
// Only return one scalar: no relocations or padding belong in the store.
pub fn factoryWord(s: *Sema, scope: ?*const Program.Record, child: *const Program.Record, name: []const u8, call: Inst.Index, argument: []const Inst.Index) !u64 {
    const owner = s.files.by_path.get(child.file).?;
    var addresses: std.ArrayList(Address) = .empty;
    var tables: std.ArrayList(GlobalTable) = .empty;
    var writer: GlobalWriter = .{ .files = s.files, .decl = s.caller, .sema = s, .addresses = &addresses, .tables = &tables, .tags = .{ .nested = null } };
    if (scope) |record| {
        writer.decl.file = s.files.by_path.get(record.file).?;
        writer.decl.decl.src_node = record.baseline;
        writer.source = .nested_literal;
        writer.scope = record;
    }
    const decl = try writer.member(owner, child, name);
    var bytes: [8]u8 = @splat(0);
    try writer.construct(s.arena, bytes[0..child.layout.size], child, owner, decl, try argumentValue(&writer.decl.file.program, call, argument));
    if (writer.addresses.items.len != 0 or writer.tables.items.len != 0) return error.UnsupportedExpression;
    return std.mem.readInt(u64, &bytes, .little);
}

const Poison = struct { offset: u32, size: u32 };

pub fn recordDefault(s: *Sema, record: *const Program.Record, child: *const Program.Record, body: []const Inst.Index, bytes: []u8) !struct { []const Address, []const Poison } {
    var addresses: std.ArrayList(Address) = .empty;
    var tables: std.ArrayList(GlobalTable) = .empty;
    var poison: std.ArrayList(Poison) = .empty;
    const writer: GlobalWriter = .{ .files = s.files, .decl = s.caller, .sema = s, .addresses = &addresses, .tables = &tables, .tags = .{ .nested = record.inst }, .poison = &poison };
    @memset(bytes, 0);
    try writer.nestedDefault(s.arena, bytes, record, child, body, 0);
    if (tables.items.len != 0) return error.UnsupportedExpression;
    return .{ addresses.items, poison.items };
}

const GlobalWriter = struct {
    poison: ?*std.ArrayList(Poison) = null,
    files: *Files,
    decl: Files.Decl,
    sema: ?*Sema,
    addresses: *std.ArrayList(Address),
    tables: *std.ArrayList(GlobalTable),
    tags: union(enum) { root: []const u64, nested: ?Inst.Index },
    source: enum { root, nested_literal, file_decl, array } = .root,
    scope: ?*const Program.Record = null,
    empty_slice: ?Ref = null,
    stores: ?*aggregate.Stores = null,
    offset: u32 = 0,

    fn emptySliceAddress(w: GlobalWriter, scratch: Allocator, field: Program.Record.Field) !void {
        if (field.ty == .slice and field.ty.slice.elem.layout().alignment > 8) return error.UnsupportedSignature;
        var slot = field;
        slot.offset += w.offset;
        try w.addresses.append(scratch, .{ .named = .{ .field = slot, .name = "" } });
    }

    // The record that `&.{...}` initializes, declared in the file or in a container.
    fn pointedTable(w: GlobalWriter, path: []const u8, defaults: *const Program, ptr: @FieldType(Program.Record.FieldType, "record_pointer")) !?*const Program.Record {
        const child = ptr.local_child orelse {
            const target = ptr.target orelse return null;
            if (target.start != .decl or target.fields.len != 0) return null;
            return defaults.argumentRecord(target.start.decl);
        };
        if (try defaults.recordType(child)) |table| return table;
        const s = w.sema orelse return null;
        return s.nestedRecord(path, child);
    }

    fn evaluateRecord(w: GlobalWriter, scratch: Allocator, bytes: []u8, child: *const Program.Record, i: Inst.Index, factory_receiver: ?Ref) !void {
        const sema = w.sema orelse return error.UnsupportedDeclaration;
        const value = try sema.evaluation.evaluate(sema, w.decl, i, .{ .record = .{ .ty = child, .local = false, .static_slices = true, .factory_receiver = factory_receiver } });
        const record = value.result.record;
        if (!record.ty.sameType(child)) return error.TypeMismatch;
        for (record.words.items) |word| {
            if (word.bytes != null or word.interior != null) return error.UnsupportedSignature;
            if (word.global) |binding| {
                try w.addresses.append(scratch, .{ .evaluated = .{ .offset = w.offset + word.offset, .binding = binding, .target_offset = @intCast(word.bits) } });
                continue;
            }
            const dest = bytes[word.offset..][0 .. @backingInt(word.width) / 8];
            if (word.poison) @memset(dest, 0xaa) else writeBits(dest, word.bits);
        }
    }

    fn checkType(w: GlobalWriter, scratch: Allocator, file: *const Files.File, scope: ?names.Container, ref: Ref, child: *const Program.Record) !void {
        const zir = &file.program.zir;
        if (names.isThis(zir, ref) and scope != null) {
            if (scope.?.owner != child.inst or !std.mem.eql(u8, file.path, child.file)) return error.TypeMismatch;
            return;
        }
        var fields: [names.max_fields][]const u8 = undefined;
        const path = try names.read(zir, ref, null, &fields);
        var reached: std.ArrayList(Files.Namespace) = .empty;
        var origin: Files.Origin = .empty;
        const actual = try w.files.memberType(scratch, file, scope, path, &reached, &origin);
        if (actual.ref != child.inst.toRef() or !std.mem.eql(u8, actual.file.path, child.file)) return error.TypeMismatch;
    }

    fn nestedDefault(w: GlobalWriter, scratch: Allocator, bytes: []u8, record: *const Program.Record, child: *const Program.Record, body: []const Inst.Index, offset: u32) !void {
        var writer = w;
        writer.decl.file = writer.files.by_path.get(record.file).?;
        writer.decl.decl.src_node = record.baseline;
        writer.source = .nested_literal;
        writer.scope = record;
        const file = writer.decl.file;
        const source = &file.program;
        // zeroes writes an extern struct through its bytes. A comptime byte
        // view cannot replace C pointer fields, so clear the image directly.
        if (child.kind == .@"extern") if (try source.zeroesArgument(body)) |argument| {
            const container: ?names.Container = if (record.inst == .main_struct_inst) null else .{ .owner = record.inst, .scope = .file };
            try writer.checkType(scratch, file, container, try source.result(argument), child);
            @memset(bytes[0..child.layout.size], 0);
            return;
        };
        // In Factory(T).method(...) the inner call supplies the receiver
        // type. It is not a second runtime initializer for the field.
        if (body.len >= 4) if ((try source.result(body)).toIndex()) |call| {
            if (source.tag(call) == .field_call) {
                const method = source.zir.extraData(Inst.FieldCall, source.data(call).pl_node.payload_index).data;
                const receiver = method.obj_ptr;
                const ref = receiver.toIndex() orelse return error.TypeMismatch;
                if (child.factory == null and method.flags.packed_modifier == 0 and
                    (source.tag(ref) == .field_ptr or (source.tag(ref) == .decl_ref and method.flags.args_len != 0)))
                {
                    // Arguments live inside the call. Only the namespace path
                    // may precede a qualified constructor in the default.
                    for (body[0 .. body.len - 2]) |step| switch (source.tag(step)) {
                        .decl_ref, .field_ptr, .dbg_stmt => {},
                        else => return error.UnsupportedExpression,
                    };
                    if (body[body.len - 2] != call) return error.UnsupportedExpression;
                    writer.offset += offset;
                    return writer.evaluateRecord(scratch, bytes, child, call, null);
                }
                if (child.factory != null and source.tag(ref) == .ref) {
                    const tail = try names.setPrefix(&source.zir, body, source.data(ref).un_tok.operand);
                    if (tail.len != 4 or tail[0] != ref or source.tag(tail[1]) != .dbg_stmt or tail[2] != call) return error.UnsupportedExpression;
                    writer.offset += offset;
                    return writer.evaluateRecord(scratch, bytes, child, call, receiver);
                }
            }
        };
        const operand = blk: {
            if (body.len == 2 and source.tag(body[0]) == .block and try source.result(body) == body[0].toRef()) {
                const inner = source.blockBody(body[0]);
                if (inner.len != 0 and source.tag(inner[inner.len - 1]) == .condbr) {
                    const sema = writer.sema orelse return error.UnsupportedExpression;
                    const arm = try sema.globalDefaultOperand(file, record, body[0].toRef());
                    // AstGen converts each arm to the field's type.
                    const i = arm.toIndex() orelse break :blk arm;
                    if (source.tag(i) != .as_node) break :blk arm;
                    const cast = source.zir.extraData(Inst.As, source.data(i).pl_node.payload_index).data;
                    const value = cast.operand.toIndex() orelse break :blk arm;
                    break :blk if (source.tag(value) == .field_ptr_load) cast.operand else arm;
                }
            }
            break :blk (try source.globalInit(body, null, child)).operand;
        };
        if (operand.toIndex()) |i| if (source.tag(i) == .decl_val) {
            const scope: ?names.Container = if (record.inst == .main_struct_inst) null else .{ .owner = record.inst, .scope = .file };
            const binding = try names.lookup(&source.zir, &source.decls, scope, try source.declName(operand));
            if (binding == .sibling) {
                const member_decl = source.zir.getDeclaration(binding.sibling);
                try source.checkDecl(member_decl);
                if (member_decl.kind != .@"const" or member_decl.linkage != .normal or member_decl.type_body != null) return error.UnsupportedExpression;
                const sema = writer.sema orelse return error.UnsupportedExpression;
                const initial = try source.scalarBody(member_decl.value_body orelse return error.UnsupportedExpression);
                const selected = try sema.globalDefaultOperand(file, record, initial);
                const expr = selected.toIndex() orelse return error.TypeMismatch;
                if (source.tag(expr) != .field_ptr_load) return error.UnsupportedExpression;
                writer.decl.decl.src_node = member_decl.src_node;
                writer.offset += offset;
                return writer.evaluateRecord(scratch, bytes, child, expr, null);
            }
            if (binding != .file) return error.UnsupportedExpression;
            writer.decl = file.declaration(binding.file);
            const decl = writer.decl.decl;
            try source.checkDecl(decl);
            if (decl.kind != .@"const" or decl.linkage != .normal) return error.UnsupportedExpression;
            const annotation = try source.scalarBody(decl.type_body orelse return error.UnsupportedExpression);
            const init = try source.globalInit(decl.value_body orelse return error.UnsupportedExpression, null, child);
            const expr = init.operand.toIndex() orelse return error.TypeMismatch;
            var receiver: ?Ref = null;
            if (child.factory != null) {
                if (source.tag(expr) != .field_call) return error.UnsupportedExpression;
                receiver = source.zir.extraData(Inst.FieldCall, source.data(expr).pl_node.payload_index).data.obj_ptr;
                if (!std.mem.eql(u8, try source.declName(annotation), try source.declName(receiver.?))) return error.TypeMismatch;
            } else try w.checkType(scratch, file, null, annotation, child);
            writer.offset += offset;
            return writer.evaluateRecord(scratch, bytes, child, expr, receiver);
        };
        // A factory method can compute the default from its captured arguments
        // before returning a literal. Evaluate it in the field's declaring file.
        if (operand.toIndex()) |i| if (child.factory != null and w.sema != null and source.tag(i) == .call) {
            writer.offset += offset;
            return writer.evaluateRecord(scratch, bytes, child, i, null);
        };
        try writer.nested(scratch, bytes, child, operand, record.inst, offset);
    }

    fn nested(w: GlobalWriter, scratch: Allocator, bytes: []u8, child: *const Program.Record, operand: Ref, default_owner: ?Inst.Index, offset: u32) anyerror!void {
        const owner = w.files.by_path.get(child.file) orelse return error.UnsupportedSignature;
        const defaults = &owner.program;
        var next = w;
        next.tags = .{ .nested = default_owner };
        if (next.source == .root) next.source = .nested_literal;
        next.empty_slice = null;
        next.offset += offset;
        const file = w.decl.file;
        const source = &file.program;
        var value = try source.globalOperand(operand);
        var evaluated: ?[]aggregate.InitField = null;
        if (value == .undef) {
            // The interpreter must not treat the Debug fill pattern as a pointer.
            if (w.poison) |ranges| try ranges.append(scratch, .{ .offset = next.offset, .size = child.layout.size });
            @memset(bytes, 0xaa);
            return;
        }
        const i = value.toIndex() orelse return error.TypeMismatch;
        if (source.tag(i) == .field_ptr_load) return next.evaluateRecord(scratch, bytes, child, i, null);
        if (source.tag(i) == .validate_ptr_struct_init) {
            const stores = w.stores orelse return error.UnsupportedExpression;
            const items = try stores.record(&source.zir, i, try scratch.alloc(aggregate.InitField, child.fields.len));
            return writeRecord(scratch, source, defaults, bytes, child, items, next);
        }
        if (source.tag(i) == .field_call) {
            const call = source.zir.extraData(Inst.FieldCall, source.data(i).pl_node.payload_index).data;
            if (call.flags.args_len == 0) {
                if (call.flags.packed_modifier != 0 or child.factory != null) return error.UnsupportedSignature;
                const receiver = try w.receiverCell(scratch, call.obj_ptr);
                const record = receiver.global.ty.record;
                const method_file = w.files.by_path.get(record.file).?;
                const method = try w.member(method_file, record, source.zir.nullTerminatedString(call.field_name_start));
                const start = w.addresses.items.len;
                return next.construct(scratch, bytes, child, method_file, method, .{ .receiver = receiver }) catch |err| {
                    if (err != error.UnsupportedExpression) return err;
                    // A method can forward the receiver to another constructor.
                    w.addresses.shrinkRetainingCapacity(start);
                    return next.evaluateRecord(scratch, bytes, child, i, null);
                };
            }
            const c = try names.setCall(&source.zir, i);
            const arg = c.argument;
            var fields: [names.max_fields][]const u8 = undefined;
            const path = try names.read(&source.zir, c.callee, c.field, &fields);
            // std.mem.zeroes(T) clears every byte of an extern struct, null pointers included.
            if (child.kind == .@"extern" and child.factory == null and source.stdNamespace(path.start) and path.fields.len == 2 and
                std.mem.eql(u8, path.fields[0], "mem") and std.mem.eql(u8, path.fields[1], "zeroes"))
            {
                try w.checkType(scratch, file, null, try source.scalarBody(arg), child);
                @memset(bytes, 0);
                return;
            }
            if (arg.len != 3 or source.tag(arg[0]) != .validate_ref_ty or source.tag(arg[1]) != .struct_init_empty_ref_result or
                try Program.generic.operand(source.zir, i, arg[2]) != arg[1].toRef()) return error.UnsupportedExpression;
            var reached: std.ArrayList(Files.Namespace) = .empty;
            var origin: Files.Origin = .empty;
            const fn_ref = try w.files.bind(.call, scratch, file, path, &reached, &origin);
            if (fn_ref.member != null or fn_ref.factory_method != null or fn_ref.receiver != null) return error.UnsupportedSignature;
            if (child.factory != null) return error.UnsupportedSignature;
            next.source = .file_decl;
            next.scope = null;
            next.decl = fn_ref.file.declaration(fn_ref.index);
            return next.construct(scratch, bytes, child, fn_ref.file, next.decl.decl, .empty_slice);
        }
        if (source.tag(i) == .call and source.zir.extraData(Inst.Call, source.data(i).pl_node.payload_index).data.flags.args_len > 1)
            return next.evaluateRecord(scratch, bytes, child, i, null);
        const call = if (source.tag(i) == .call) try names.inferredCall(&source.zir, i) else null;
        const callee = if (call) |c| c.callee else i;
        if (call != null or source.tag(i) == .decl_literal) {
            const literal = source.zir.extraData(Inst.Field, source.data(callee).pl_node.payload_index).data;
            const lhs = literal.lhs.toIndex() orelse return error.TypeMismatch;
            switch (source.tag(lhs)) {
                .extended, .struct_init_field_type => {},
                else => try w.checkType(scratch, file, null, literal.lhs, child),
            }
            const name = source.zir.nullTerminatedString(literal.field_name_start);
            const decl = try w.member(owner, child, name);
            if (call) |c| {
                const argument = c.argument orelse return next.construct(scratch, bytes, child, owner, decl, .none);
                if (child.factory == null and w.sema != null) return next.evaluateRecord(scratch, bytes, child, i, null);
                return w.construct(scratch, bytes, child, owner, decl, try argumentValue(source, i, argument));
            }
            const ty = decl.type_body orelse return error.UnsupportedDeclaration;
            const ref = try defaults.scalarBody(ty);
            if (child.factory) |factory| {
                if (!try factory.isSelf(defaults, ref)) return error.TypeMismatch;
            } else try w.checkType(scratch, owner, .{ .owner = child.inst, .scope = .file }, ref, child);
            next.tags = .{ .nested = child.inst };
            const body = decl.value_body orelse return error.UnsupportedDeclaration;
            if (w.sema) |s| {
                value, evaluated = try s.globalRecordInit(owner, child, decl.src_node, body);
            } else value = (try defaults.globalInit(body, null, child)).operand;
            next.scope = child;
            if (child.inst == .main_struct_inst) {
                next.source = .file_decl;
                next.decl = owner.declaration(defaults.decls.getIndex(name) orelse return error.MissingMember);
            } else {
                next.source = .nested_literal;
                next.decl = .init(owner, decl, w.decl.symbol);
            }
        }
        if (child.factory != null and child.factory.?.nominal != null) return error.TypeMismatch;
        const p = &next.decl.file.program;
        const items = evaluated orelse items: {
            const fields = try scratch.alloc(aggregate.InitField, child.fields.len);
            const init = try p.recordFields(.{ .record = child }, value, fields, if (source.tag(i) == .decl_literal) null else default_owner);
            break :items fields[0..init.len];
        };
        if (next.scope) |scope| for (items) |*item| {
            const index = item.operand.toIndex() orelse continue;
            if (p.tag(index) != .block) continue;
            const sema = next.sema orelse return error.UnsupportedExpression;
            item.operand = try sema.globalDefaultOperand(next.decl.file, scope, item.operand);
        };
        try writeRecord(scratch, p, defaults, bytes, child, items, next);
    }

    fn factoryInit(w: GlobalWriter, scratch: Allocator, bytes: []u8, record: *const Program.Record, defaults: *const Files.File, i: Inst.Index) !void {
        const p = &w.decl.file.program;
        const call = try names.setCall(&p.zir, i);
        const name = call.field orelse blk: {
            const callee = call.callee.toIndex() orelse return error.UnsupportedDeclaration;
            if (p.tag(callee) != .decl_literal_no_coerce) return error.UnsupportedDeclaration;
            const literal = p.zir.extraData(Inst.Field, p.data(callee).pl_node.payload_index).data;
            break :blk p.zir.nullTerminatedString(literal.field_name_start);
        };
        const method = try w.member(defaults, record, name);
        try w.construct(scratch, bytes, record, defaults, method, try argumentValue(p, i, call.argument));
    }

    fn member(w: GlobalWriter, owner: *const Files.File, child: *const Program.Record, name: []const u8) !Program.Decl {
        const p = &owner.program;
        const index = try names.findMember(&p.zir, .file, p.zir.typeDecls(child.inst), name) orelse return error.MissingMember;
        const decl = p.zir.getDeclaration(index);
        if (owner != w.decl.file and !decl.is_pub) return error.PrivateFunction;
        try p.checkDecl(decl);
        if (decl.kind != .@"const" or decl.linkage != .normal) return error.TypeMismatch;
        return decl;
    }

    fn receiverCell(w: GlobalWriter, scratch: Allocator, ref: Ref) !*const Cell {
        const sema = w.sema orelse return error.UnsupportedSignature;
        const file = w.decl.file;
        const p = &file.program;
        if (p.tag(ref.toIndex() orelse return error.TypeMismatch) != .decl_ref) return error.UnsupportedExpression;
        const name = try p.declName(ref);
        const binding = try w.decl.lookup(name);
        const decl = file.declaration(if (binding == .file) binding.file else return error.UnsupportedSignature);
        try p.checkDecl(decl.decl);
        if (decl.decl.is_threadlocal) return error.RuntimeArgument;
        if (decl.decl.linkage != .normal or (decl.decl.kind != .@"var" and decl.decl.kind != .@"const")) return error.UnsupportedDeclaration;
        var fields: [names.max_fields][]const u8 = undefined;
        const ty = try p.scalarBody(decl.decl.type_body orelse return error.UnsupportedDeclaration);
        const record = try sema.globalTargetRecord(file, null, try names.read(&p.zir, ty, null, &fields));
        if (record.layout.size == 0) return error.UnsupportedSignature;
        const cell = try scratch.create(Cell);
        const init = decl.decl.value_body orelse return error.UnsupportedDeclaration;
        var global = try p.recordGlobal(record, init, null, null, decl.decl.kind == .@"const", null);
        global.alignment = try p.declAlignment(decl.decl);
        if (global.alignment) |a| if (a.toByteUnits() < record.layout.alignment) return error.TypeMismatch;
        cell.* = .{ .decl = decl, .global = global, .sema = sema };
        return cell;
    }

    // Resolve the pointer type in the result record, the address in the
    // initializer and the callbacks in the table's declaring file.
    fn namedTable(w: GlobalWriter, scratch: Allocator, owner: *const Files.File, receiver: Inst.Index, child: *const Program.Record, field: Program.Record.Field, operand: Ref) !void {
        const sema = w.sema orelse return error.UnsupportedSignature;
        if (field.ty != .record_pointer) return error.TypeMismatch;
        const link = field.ty.record_pointer;
        if (link.writable or link.optional_child != null or link.array_len != null or link.alignment != null) return error.UnsupportedSignature;
        switch (owner.program.tag(operand.toIndex() orelse return error.TypeMismatch)) {
            .decl_ref, .field_ptr => {},
            else => return error.TypeMismatch,
        }
        var fields: [names.max_fields][]const u8 = undefined;
        const path = try names.read(&owner.program.zir, operand, null, &fields);
        const scope: ?names.Container = if (receiver == .main_struct_inst) null else .{ .owner = receiver, .scope = .file };
        var reached: std.ArrayList(Files.Namespace) = .empty;
        var origin: Files.Origin = .empty;
        const binding = try w.files.bindScoped(.scalar, sema.arena, owner, scope, path, &reached, &origin);
        try sema.visit(reached.items);
        const source = binding.file.declaration(binding.index orelse return error.UnsupportedSignature);
        const p = &source.file.program;
        if (source.decl.kind != .@"const" or source.decl.linkage != .normal or source.decl.is_threadlocal or source.decl.align_body != null) return error.UnsupportedDeclaration;
        const result_scope: ?names.Container = if (child.inst == .main_struct_inst) null else .{ .owner = child.inst, .scope = .file };
        const table = try sema.globalTargetRecord(w.files.by_path.get(child.file).?, result_scope, link.target orelse return error.UnsupportedSignature);
        try w.checkType(scratch, source.file, null, try p.scalarBody(source.decl.type_body orelse return error.TypeMismatch), table);
        const value = try p.scalarBody(source.decl.value_body orelse return error.UnsupportedDeclaration);
        const literal = value.toIndex() orelse return error.TypeMismatch;
        if (p.tag(literal) != .struct_init) return error.TypeMismatch;
        try w.addresses.append(scratch, .{ .named = .{ .field = field, .name = source.symbol, .literal = .{ .source = source, .index = literal, .table = table, .named = true } } });
    }

    const Argument = union(enum) { operand: Ref, receiver: *const Cell, empty_slice, none };

    // Evaluate a single return of an anonymous record, possibly selected by target.
    // Parameter operands belong to the caller; all other stores use the callee.
    fn construct(w: GlobalWriter, scratch: Allocator, bytes: []u8, child: *const Program.Record, owner: *const Files.File, decl: Program.Decl, argument: Argument) !void {
        const p = &owner.program;
        const definition = decl.value_body orelse return error.UnsupportedSignature;
        const arity: usize = @intFromBool(argument != .none);
        if (definition.len != arity + 2 or (arity == 1 and p.tag(definition[0]) != .param) or p.tag(definition[arity]) != .func or
            try p.result(definition) != definition[arity].toRef()) return error.UnsupportedSignature;
        const func = definition[arity];
        const info = p.zir.getFnInfo(func);
        if (info.total_params_len != arity or info.ret_ty_body.len < 2) return error.UnsupportedSignature;
        const ret = try p.result(info.ret_ty_body);
        if (ret != info.ret_ty_body[info.ret_ty_body.len - 2].toRef()) return error.UnsupportedSignature;
        for (info.ret_ty_body[0 .. info.ret_ty_body.len - 2]) |step| switch (p.tag(step)) {
            .decl_ref, .field_ptr, .dbg_stmt => {},
            else => return error.UnsupportedSignature,
        };
        if (child.factory) |factory| {
            if (!try factory.isSelf(p, ret)) return error.TypeMismatch;
        } else if (argument == .receiver) {
            try w.checkType(scratch, owner, .{ .owner = argument.receiver.global.ty.record.inst, .scope = .file }, ret, child);
        } else try w.checkType(scratch, owner, if (argument == .empty_slice) null else .{ .owner = child.inst, .scope = .file }, ret, child);
        var stores: aggregate.Stores = .empty;
        const items = if (info.body.len >= 5 and p.tag(info.body[info.body.len - 1]) == .ret_node) blk: {
            // Explicitly typed literals return a value instead of initializing ret_ptr.
            const end = info.body[info.body.len - 3 ..];
            if (p.tag(info.body[0]) != .ret_type or p.tag(end[0]) != .restore_err_ret_index_unconditional or p.tag(end[1]) != .dbg_stmt) return error.UnsupportedExpression;
            for (info.body[1 .. info.body.len - 3]) |step| switch (p.tag(step)) {
                .dbg_stmt, .block_comptime, .validate_struct_init_ty, .struct_init_field_type, .int, .struct_init, .struct_init_empty_result => {},
                .validate_ref_ty, .array_type, .struct_init_empty, .coerce_ptr_elem_ty, .ref => if (child.factory == null) return error.UnsupportedExpression,
                else => return error.UnsupportedExpression,
            };
            break :blk try p.recordFields(.{ .record = child }, p.data(end[2]).un_node.operand, try scratch.alloc(aggregate.InitField, child.fields.len), child.inst);
        } else try constructorFields(scratch, p, info.body, child.fields.len, w.files, &stores);
        if (argument == .none) {
            var callee = w;
            callee.decl = .init(owner, decl, w.decl.symbol);
            callee.scope = child;
            callee.tags = .{ .nested = child.inst };
            callee.stores = &stores;
            try writeRecord(scratch, p, p, bytes, child, items, callee);
            if (stores.values.count() != 0) return error.UnsupportedExpression;
            return;
        }
        if (stores.values.count() != 0) return error.UnsupportedExpression;
        const param = info.param_body[0];
        if (param != definition[0]) return error.UnsupportedSignature;
        const ty = p.zir.extraData(Inst.Param, p.data(param).pl_tok.payload_index);
        const body = p.zir.bodySlice(ty.end, ty.data.type.body_len);
        const ref = try p.result(body);
        if (argument == .receiver) {
            const receiver = argument.receiver;
            const record = receiver.global.ty.record;
            if (body.len != 3 or body[1].toRef() != ref) return error.UnsupportedSignature;
            const ptr = try pointer.decode(&p.zir, ref) orelse return error.TypeMismatch;
            if (ptr.elem != body[0].toRef()) return error.UnsupportedSignature;
            if (ptr.passing != .writable and ptr.passing != .read_only) return error.TypeMismatch;
            if (ptr.passing == .writable and receiver.global.read_only) return error.TypeMismatch;
            try w.checkType(scratch, owner, .{ .owner = record.inst, .scope = .file }, ptr.elem, record);
            if (items.len != child.fields.len) return error.MissingMember;
            var used = false;
            for (items, 0..) |item, index| {
                var field = try child.initField(items, index);
                if (field.fixed or field.default_body != null) return error.UnsupportedSignature;
                field.offset += w.offset;
                if (item.operand == param.toRef()) {
                    if (field.ty != .context or (field.ty.context and ptr.passing != .writable)) return error.TypeMismatch;
                    try w.addresses.append(scratch, .{ .named = .{ .field = field, .name = "", .cell = receiver } });
                    used = true;
                    continue;
                }
                try w.namedTable(scratch, owner, record.inst, child, field, item.operand);
            }
            if (!used) return error.UnsupportedExpression;
            return;
        }
        if (argument == .empty_slice) {
            const slice = try p.sliceField(body, ref) orelse return error.UnsupportedSignature;
            if (slice != .slice) return error.UnsupportedSignature;
            var next = w;
            for (items, 0..) |item, index| {
                if (item.operand != param.toRef()) continue;
                const field = try child.initField(items, index);
                if (field.ty != .slice or !field.ty.slice.elem.same(.byte) or field.ty.slice.optional or
                    (field.ty.slice.writable and !slice.slice.writable)) return error.TypeMismatch;
                next.empty_slice = param.toRef();
            }
            if (next.empty_slice == null) return error.UnsupportedExpression;
            const defaults = &w.files.by_path.get(child.file).?.program;
            return writeRecord(scratch, p, defaults, bytes, child, items, next);
        }
        const arg = argument.operand;
        const record_param = body.len == 2 and p.tag(body[0]) == .decl_val;
        var nominal: ?Program.Factory.Nominal = null;
        const scalar: ?Program.Scalar = if (body.len == 1) try .fromRef(ref) else blk: {
            if (body.len != 2 or body[0].toRef() != ref) return error.UnsupportedSignature;
            const factory = child.factory orelse return error.UnsupportedSignature;
            if (record_param) break :blk null;
            const slot = Program.generic.captureSlot(p.zir, body[0]) orelse return error.UnsupportedSignature;
            const captured = try factory.capture(p, slot);
            if (captured != .type_arg) return error.UnsupportedSignature;
            nominal = factory.nominal;
            if (captured.type_arg != .single_pointer) break :blk try captured.type_arg.scalar();
            const ptr = captured.type_arg.single_pointer;
            if (!ptr.optional or ptr.child != .incomplete) return error.UnsupportedSignature;
            if (arg != .null_value) return error.TypeMismatch;
            break :blk null;
        };
        if (items.len != child.fields.len) return error.MissingMember;
        var used = false;
        for (items, 0..) |item, index| {
            const field = try child.initField(items, index);
            if (field.fixed or field.default_body != null) return error.UnsupportedSignature;
            if (item.operand == param.toRef()) {
                used = true;
                if (record_param) {
                    if (field.ty != .record) return error.TypeMismatch;
                    const nested_ty = field.ty.record;
                    try w.checkType(scratch, owner, .{ .owner = child.inst, .scope = .file }, ref, nested_ty);
                    var caller = w;
                    var value = arg;
                    const source = &w.decl.file.program;
                    const target = bytes[field.offset..][0..nested_ty.layout.size];
                    if (arg.toIndex()) |i| switch (source.tag(i)) {
                        .decl_val, .field_ptr_load => {
                            const sema = w.sema orelse return error.UnsupportedExpression;
                            const init = try sema.constructorRecord(w.decl, arg, nested_ty);
                            caller.decl = init.decl;
                            if (init.decl.enclosing == null) caller.source = .file_decl;
                            value = init.value;
                        },
                        .struct_init => {
                            const literal = try aggregate.structInit(&source.zir, i, try scratch.alloc(aggregate.InitField, nested_ty.fields.len));
                            if (source.tag(literal.ty.toIndex() orelse return error.TypeMismatch) != .field_call) return error.TypeMismatch;
                            caller.tags = .{ .nested = null };
                            caller.source = .nested_literal;
                            caller.offset += field.offset;
                            const defaults = w.files.by_path.get(nested_ty.file) orelse return error.UnsupportedSignature;
                            try writeRecord(scratch, source, &defaults.program, target, nested_ty, literal.fields, caller);
                            continue;
                        },
                        else => return error.UnsupportedExpression,
                    };
                    try caller.nested(scratch, target, nested_ty, value, null, field.offset);
                } else if (nominal) |target| {
                    if (field.ty != .layout_only) return error.TypeMismatch;
                    const sema = w.sema orelse return error.UnsupportedSignature;
                    const bits = try sema.constructorBits(w.decl, target, arg);
                    writeBits(bytes[field.offset..][0..scalar.?.layout().size], bits);
                } else if (scalar) |t| {
                    if (field.ty != .scalar or !std.meta.eql(field.ty.scalar, t)) return error.TypeMismatch;
                    try writeField(w, &w.decl.file.program, bytes[field.offset..], field, arg, null);
                } else {
                    // Only the direct optional-pointer capture has this layout
                    // in a specialized extern record. Never infer it from size.
                    if (child.kind != .@"extern" or field.ty != .layout_only) return error.TypeMismatch;
                    @memset(bytes[field.offset..][0..8], 0);
                }
            } else if (field.ty == .slice) {
                // &[_]T{} uses the factory's captured element type, not the caller's namespace.
                const factory = child.factory orelse return error.UnsupportedSignature;
                const addr = item.operand.toIndex() orelse return error.TypeMismatch;
                if (p.tag(addr) != .ref) return error.UnsupportedExpression;
                const cast = p.data(addr).un_tok.operand.toIndex() orelse return error.TypeMismatch;
                if (p.tag(cast) != .coerce_ptr_elem_ty) return error.UnsupportedExpression;
                const literal = p.storeOperands(cast).rhs.toIndex() orelse return error.TypeMismatch;
                if (p.tag(literal) != .struct_init_empty) return error.UnsupportedExpression;
                const array = try p.arrayType(p.data(literal).un_node.operand);
                if (try p.integer(array.len) != 0 or array.sentinel != .none) return error.UnsupportedSignature;
                const elem = (try p.typeOperand(array.elem_type)).toIndex() orelse return error.TypeMismatch;
                const captured = try factory.capture(p, Program.generic.captureSlot(p.zir, elem) orelse return error.TypeMismatch);
                if (captured != .type_arg or captured.type_arg != .ref or !field.ty.slice.elem.same(try p.element(captured.type_arg.ref))) return error.TypeMismatch;
                try w.emptySliceAddress(scratch, field);
            } else {
                var callee = w;
                callee.decl = .init(owner, decl, w.decl.symbol);
                callee.scope = child;
                switch (field.ty) {
                    .scalar => try writeField(callee, p, bytes[field.offset..], field, item.operand, null),
                    .record => |r| try callee.nested(scratch, bytes[field.offset..][0..r.layout.size], r, item.operand, child.inst, field.offset),
                    else => return error.TypeMismatch,
                }
            }
        }
        if (!used) return error.UnsupportedExpression;
    }
};

fn argumentValue(p: *const Program, i: Inst.Index, argument: []const Inst.Index) !GlobalWriter.Argument {
    for (argument[0 .. argument.len - 1]) |step| switch (p.tag(step)) {
        .int, .negate, .decl_val, .decl_ref, .field_ptr, .field_ptr_load, .decl_literal, .validate_struct_init_result_ty, .struct_init_field_type, .struct_init => {},
        else => return error.UnsupportedExpression,
    };
    return .{ .operand = try Program.generic.operand(p.zir, i, argument[argument.len - 1]) };
}

fn constructorFields(scratch: Allocator, p: *const Program, body: []const Inst.Index, count: usize, files: *Files, stores: *aggregate.Stores) ![]const aggregate.InitField {
    if (body.len < 10 or p.tag(body[0]) != .ret_type or p.tag(body[1]) != .dbg_stmt or
        p.tag(body[2]) != .ret_ptr) return error.UnsupportedExpression;
    const end = body[body.len - 4 ..];
    const ptr = body[2].toRef();
    if (p.tag(end[3]) != .ret_load or p.data(end[3]).un_node.operand != ptr) return error.UnsupportedExpression;
    const sw = body[body.len - 5];
    const init = if (p.tag(sw) == .switch_block) blk: {
        if (p.tag(end[0]) != .dbg_stmt or p.tag(end[1]) != .load or p.data(end[1]).un_node.operand != ptr or
            p.tag(end[2]) != .restore_err_ret_index_fn_entry) return error.UnsupportedExpression;
        try p.checkSelector(body[3 .. body.len - 4], sw);
        const arm = try p.targetArm(files.platform(), sw);
        if (arm.len < 2 or try p.breakTarget(arm[arm.len - 1]) != sw) return error.UnsupportedExpression;
        break :blk arm[0 .. arm.len - 1];
    } else blk: {
        if (p.tag(end[1]) != .restore_err_ret_index_unconditional or p.tag(end[2]) != .dbg_stmt) return error.UnsupportedExpression;
        break :blk body[3 .. body.len - 3];
    };
    const validation = init[init.len - 1];
    // For .{} AstGen stores the entire value instead of emitting field pointers.
    if (init.len == 4 and p.tag(init[0]) == .typeof and p.tag(init[1]) == .elem_type and
        p.tag(init[2]) == .struct_init_empty_result and p.tag(validation) == .store_node)
    {
        const store = p.zir.extraData(Inst.Bin, p.data(validation).pl_node.payload_index).data;
        if (store.lhs != ptr or store.rhs != init[2].toRef()) return error.UnsupportedExpression;
        return &.{};
    }
    if (p.tag(init[0]) != .opt_eu_base_ptr_init or p.data(init[0]).un_node.operand != ptr or
        p.tag(validation) != .validate_ptr_struct_init or aggregate.Stores.destination(&p.zir, validation) != ptr) return error.UnsupportedExpression;
    for (init[1 .. init.len - 1]) |step| switch (p.tag(step)) {
        .opt_eu_base_ptr_init, .struct_init_field_ptr, .decl_ref, .field_ptr, .field_ptr_load, .dbg_stmt => {},
        .int, .negate, .typeof, .elem_type, .validate_ref_ty, .validate_struct_init_result_ty, .struct_init_field_type, .decl_val, .struct_init_ref => {},
        .store_node, .validate_ptr_struct_init => if (!try stores.collect(scratch, &p.zir, step)) return error.UnsupportedExpression,
        else => return error.UnsupportedExpression,
    };
    return stores.record(&p.zir, validation, try scratch.alloc(aggregate.InitField, count));
}

fn writeFailure(p: *const Program, row: []u8, field: Program.Record.Field, operand: Ref) !void {
    if (field.ty == .optional_error and operand == .null_value) return;
    if (operand == .undef) {
        const size = if (field.ty == .error_union) field.ty.error_union.layout.size else Program.ErrorSet.layout.size;
        @memset(row[field.offset..][0..size], 0xaa);
        return;
    }
    const codes = switch (field.ty) {
        .bare_error, .optional_error => |codes| codes,
        .error_union => |eu| eu.codes,
        else => unreachable,
    };
    const i = operand.toIndex() orelse return error.TypeMismatch;
    if (p.tag(i) != .error_value) return error.TypeMismatch;
    const code = codes.lookup(p.data(i).str_tok.get(p.zir)) orelse return error.TypeMismatch;
    const offset = field.offset + if (field.ty == .error_union) field.ty.error_union.error_offset else 0;
    writeBits(row[offset..][0..Program.ErrorSet.layout.size], code);
}

// AstGen pushes the field coercion into the selected arm. Accept only
// the literal and that coercion, even when the field occupies no bytes.
fn fieldLiteral(p: *const Program, owner: Inst.Index, body: []const Inst.Index) !Ref {
    const result = try p.result(body);
    if (body.len == 1) return result;
    if (body.len != 2 or body[0].toRef() != result) return error.UnsupportedExpression;
    if (p.tag(body[0]) != .block) return result;
    const arm = try p.invariantBody(body);
    if (arm.len < 2 or try p.breakTarget(arm[arm.len - 1]) != body[0]) return error.UnsupportedExpression;
    const i = (try p.result(arm)).toIndex() orelse return error.UnsupportedExpression;
    if (p.tag(i) != .as_node or arm[arm.len - 2] != i) return error.UnsupportedExpression;
    const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
    if (cast.dest_type != owner.toRef()) return error.TypeMismatch;
    if (arm.len != 2 and (arm.len != 3 or arm[0].toRef() != cast.operand)) return error.UnsupportedExpression;
    return cast.operand;
}

fn writeVariant(p: *const Program, row: []u8, field: Program.Record.Field, value: Ref, owner: ?Inst.Index) !void {
    if (field.ty == .error_union or field.ty == .bare_error or field.ty == .optional_error) return writeFailure(p, row, field, value);
    if (field.ty == .array_storage) {
        if (value != .undef) return error.UnsupportedSignature;
        @memset(row[field.offset..][0..field.ty.array_storage.layout.size], 0xaa);
        return;
    }
    if (field.ty == .void_value) {
        if (value != .void_value and value != .undef) return error.TypeMismatch;
        return;
    }
    const tagged = field.ty.tagged;
    const bytes = row[field.offset..][0..tagged.layout.size];
    try writeTagged(p, bytes, tagged, value, owner);
}

fn writeTagged(p: *const Program, bytes: []u8, tagged: *const Program.Record.Tagged, value: Ref, owner: ?Inst.Index) !void {
    if (value == .undef) {
        @memset(bytes, 0xaa);
        return;
    }
    const i = value.toIndex() orelse return error.TypeMismatch;
    var operand: ?Ref = null;
    const name = switch (p.tag(i)) {
        .struct_init => blk: {
            var fields: [1]aggregate.InitField = undefined;
            const init = try aggregate.structInit(&p.zir, i, &fields);
            if (init.fields.len != 1) return error.TypeMismatch;
            const ty = init.ty.toIndex() orelse return error.TypeMismatch;
            if (p.tag(ty) != .struct_init_field_type and p.tag(ty) != .array_init_elem_type and p.tag(ty) != .declaration) return error.UnsupportedSignature;
            operand = init.fields[0].operand;
            break :blk init.fields[0].name;
        },
        .enum_literal => p.data(i).str_tok.get(p.zir),
        .decl_literal => blk: {
            const literal = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
            const lhs = literal.lhs.toIndex() orelse return error.TypeMismatch;
            if (lhs != owner and p.tag(lhs) != .struct_init_field_type and p.tag(lhs) != .array_init_elem_type and p.tag(lhs) != .declaration) return error.TypeMismatch;
            break :blk p.zir.nullTerminatedString(literal.field_name_start);
        },
        else => return error.TypeMismatch,
    };
    const index = try tagged.index(name);
    // An explicit initializer can replace a checked default, including its unused bytes.
    @memset(bytes, 0);
    if (operand) |ref| {
        switch (try tagged.payload(index)) {
            .scalar => |scalar| try write(p, bytes[tagged.payloadOffset()..], scalar, try p.globalOperand(ref)),
            .vector => |v| try writeVectorSplat(p, bytes[tagged.payloadOffset()..], v, ref),
            .void_value => if (ref != .void_value and ref != .undef) return error.TypeMismatch,
            else => return error.UnsupportedSignature,
        }
    } else if (tagged.variants[index].ty != .void_type) {
        return error.TypeMismatch;
    }
    if (tagged.tag_offset) |pos| writeBits(bytes[pos..][0 .. @backingInt(tagged.tag_width) / 8], tagged.tagValue(index));
}

fn writeField(global: ?GlobalWriter, p: *const Program, dest: []u8, field: Program.Record.Field, ref: Ref, default: ?*const Program.Record) !void {
    const ty = field.ty.scalar;
    if (global) |w| if (w.sema) |s| if (ref.toIndex()) |i| switch (p.tag(i)) {
        .extended, .decl_val, .field_ptr_load, .call, .field_call, .block, .add, .sub, .mul, .div => {
            const bits = try s.globalScalarBits(w.decl, default orelse w.scope, field, i, default != null);
            return writeBits(dest[0..ty.layout().size], bits);
        },
        else => {},
    };
    try write(p, dest, ty, ref);
}

fn writeVectorSplat(p: *const Program, bytes: []u8, v: Program.Vector, ref: Ref) !void {
    const lane = try v.storageLane();
    const stride = lane.layout().size;
    const splat = ref.toIndex() orelse return error.UnsupportedExpression;
    if (p.tag(splat) != .splat) return error.UnsupportedExpression;
    try write(p, bytes, lane, p.splatOperand(p.storeOperands(splat).rhs));
    repeatFirst(bytes, stride, v.len);
}

// A literal can supply operands from the caller while omitted fields still
// refer to instructions in the record's defining file.
fn writeRecord(scratch: Allocator, p: *const Program, defaults: *const Program, row: []u8, record: *const Program.Record, init: []const aggregate.InitField, global: ?GlobalWriter) !void {
    return writeRecordRow(scratch, p, defaults, row, record, init, global, null);
}

const RecordString = struct {
    offset: u32,
    target: union(enum) { bytes: []const u8, items: []const Ref, interior: u32 },
};

fn writeRecordRow(scratch: Allocator, p: *const Program, defaults: *const Program, row: []u8, record: *const Program.Record, init: []const aggregate.InitField, global: ?GlobalWriter, strings: ?*std.ArrayList(RecordString)) !void {
    // Zig checks defaults even when the initializer overrides them.
    var missing: usize = 0;
    var tag_index: usize = 0;
    for (record.fields, 0..) |field, index| {
        if (field.fixed) return error.UnsupportedSignature;
        if (try cPointerField(global, record, index)) {
            const body = field.default_body orelse {
                missing += 1;
                continue;
            };
            // The zeroed row already holds a null default, and an initializer
            // replaces any other.
            if (body.len == 1 and try defaults.result(body) == .null_value) continue;
            for (init) |item| {
                if (std.mem.eql(u8, item.name, field.name)) break;
            } else return error.UnsupportedSignature;
            continue;
        }
        if (field.ty == .optional) {
            if (field.default_body) |body| {
                try writeOptional(defaults, row[field.offset..], field.ty.optional, try defaults.scalarBody(body));
            } else missing += 1;
            continue;
        }
        if (field.ty.globalVariant()) {
            if (field.default_body) |body| {
                const value = try fieldLiteral(defaults, record.inst, body);
                if (field.ty == .void_value and record.factory != null and value.toIndex() != null and defaults.tag(value.toIndex().?) == .decl_val) {
                    const writer = global orelse return error.UnsupportedSignature;
                    const sema = writer.sema orelse return error.UnsupportedSignature;
                    try sema.checkFactoryVoidDefault(record, value);
                } else try writeVariant(defaults, row, field, value, record.inst);
            } else missing += 1;
            continue;
        }
        if (field.ty == .tag) {
            const writer = global orelse return error.UnsupportedSignature;
            const bits = switch (writer.tags) {
                .root => |tags| if (tag_index < tags.len) tags[tag_index] else return error.UnsupportedSignature,
                .nested => |owner| blk: {
                    const sema = writer.sema orelse return error.UnsupportedSignature;
                    break :blk try sema.globalTagBits(record, writer.decl.file, field, init, .{ .nested = owner });
                },
            };
            const size = (Program.Scalar{ .integer = field.ty.tag.ty }).layout().size;
            writeBits(row[field.offset..][0..size], bits);
            tag_index += 1;
            continue;
        }
        // Only materialized records need field encoders. An undefined child
        // consumes its whole layout without visiting any of its fields.
        switch (field.ty) {
            .scalar => |ty| if (ty != .integer and ty != .boolean and ty != .float and ty != .void_value) return error.UnsupportedSignature,
            .many => |ptr| if (!ptr.passing.isC()) return error.UnsupportedSignature,
            .wide, .vector => {},
            .record => if (global == null and field.default_body != null) return error.UnsupportedSignature,
            .array => |a| if (global == null and a.elem != .vector) return error.UnsupportedSignature,
            .slice => if (global == null and strings == null) return error.UnsupportedSignature,
            .record_pointer => |ptr| if (global == null) {
                const elem = ptr.array_scalar orelse return error.UnsupportedSignature;
                if (strings == null or ptr.writable or ptr.optional or !std.meta.eql(elem, Program.Element.byte.scalar)) return error.UnsupportedSignature;
            },
            .packed_record, .context, .optional_context, .optional_many, .optional_storage, .sentinel_slice => if (global == null) return error.UnsupportedSignature,
            else => return error.UnsupportedSignature,
        }
        // A checked null default is already present in the zeroed row.
        if (field.ty == .optional_storage or field.ty == .optional_many or (field.ty == .record_pointer and field.ty.record_pointer.optional)) {
            const body = field.default_body orelse {
                missing += 1;
                continue;
            };
            const value = try defaults.result(body);
            if (field.ty != .record_pointer or value == .null_value) continue;
            if (value == .undef) {
                for (init) |item| {
                    if (std.mem.eql(u8, item.name, field.name)) break;
                } else @memset(row[field.offset..][0..8], 0xaa);
                continue;
            }
        }
        if (field.ty == .record and field.default_body != null) {
            const child = field.ty.record;
            const writer = global.?;
            const start = writer.addresses.items.len;
            try writer.nestedDefault(scratch, row[field.offset..][0..child.layout.size], record, child, field.default_body.?, field.offset);
            for (init) |item| if (std.mem.eql(u8, item.name, field.name)) {
                for (writer.addresses.items[start..]) |address| {
                    if (address != .named) continue;
                    const literal = address.named.literal orelse continue;
                    try writer.tables.append(scratch, .{ .owner = literal.source, .symbol = null, .record = literal.table, .literal = literal.index, .named = literal.named });
                }
                writer.addresses.shrinkRetainingCapacity(start);
                break;
            };
            continue;
        }
        const body = field.default_body orelse {
            missing += 1;
            continue;
        };
        if (optionalSlice(field.ty) and body.len == 1 and try defaults.result(body) == .null_value) continue;
        if (field.ty == .array) {
            const a = field.ty.array;
            if (a.sentinel != null or a.len == 0) return error.UnsupportedSignature;
            const value = try defaults.result(body);
            if (value == .undef and body.len == 1) {
                const layout = try a.elem.layout().array(a.len);
                @memset(row[field.offset..][0..layout.size], 0xaa);
                continue;
            }
            const splat = defaults.literalSplat(body, value);
            if (a.elem == .optional_record_address and splat == .null_value) continue;
            const operand = (if (a.elem == .scalar) splat else null) orelse {
                const sema = if (global) |writer| writer.sema else null;
                if (sema == null) return error.UnsupportedSignature;
                const file = sema.?.files.by_path.get(record.file).?;
                const layout = try a.elem.layout().array(a.len);
                try sema.?.fieldElements(file, record.inst, record.baseline, row[field.offset..][0..layout.size], a, value);
                continue;
            };
            const stride = a.elem.layout().size;
            const bytes = row[field.offset..];
            try write(defaults, bytes, a.elem.scalar, operand);
            repeatFirst(bytes, stride, a.len);
            continue;
        }
        if (field.ty == .record_pointer) {
            const writer = global orelse return error.UnsupportedSignature;
            const sema = writer.sema orelse return error.UnsupportedSignature;
            var decl = writer.decl;
            decl.file = writer.files.by_path.get(record.file).?;
            decl.enclosing = if (record.inst == .main_struct_inst) null else .{ .source = null, .prefix = record.name, .owner = record.inst, .factory = record.factory };
            const target = try sema.globalUnionField(decl, record, field, try defaults.result(body), writer.offset) orelse return error.UnsupportedSignature;
            for (init) |item| {
                if (std.mem.eql(u8, item.name, field.name)) break;
            } else try writer.addresses.append(scratch, .{ .evaluated = target });
            continue;
        }
        if (field.ty != .scalar) return error.UnsupportedSignature;
        try writeField(global, defaults, row[field.offset..], field, try defaults.scalarBody(body), record);
    }
    for (init, 0..) |item, j| {
        const field = try record.initField(init, j);
        if (field.ty == .tag) continue;
        if (field.default_body == null) missing -= 1;
        if (item.operand == .null_value and try cPointerField(global, record, try record.fieldIndex(field.name))) continue;
        if (field.ty == .array_storage and item.operand != .undef) {
            const writer = global orelse return error.UnsupportedSignature;
            const sema = writer.sema orelse return error.UnsupportedSignature;
            const i = item.operand.toIndex() orelse return error.TypeMismatch;
            if (p.tag(i) != .splat) return error.UnsupportedSignature;
            const array = try sema.recordArrayField(record, try record.fieldIndex(field.name));
            if (array.elem != .record) return error.UnsupportedBody;
            const child = array.elem.record;
            const stride = child.layout.size;
            if (array.len == 0 or stride == 0) return error.UnsupportedSignature;
            const bytes = row[field.offset..][0..field.ty.array_storage.layout.size];
            const start = writer.addresses.items.len;
            try writer.nested(scratch, bytes[0..stride], child, p.splatOperand(p.storeOperands(i).rhs), null, field.offset);
            // Copying the bytes alone would drop relocations in later elements.
            if (writer.addresses.items.len != start) return error.UnsupportedSignature;
            repeatFirst(bytes, stride, array.len);
        } else if (field.ty.globalVariant()) {
            try writeVariant(p, row, field, item.operand, null);
        } else if (field.ty == .optional) {
            try writeOptional(p, row[field.offset..], field.ty.optional, try p.globalOperand(item.operand));
        } else if (field.ty == .scalar) {
            try writeField(global, p, row[field.offset..], field, try p.globalOperand(item.operand), null);
        } else if (field.ty == .vector) {
            try writeVectorSplat(p, row[field.offset..], field.ty.vector, item.operand);
        } else if (field.ty == .record and global == null) {
            const child = field.ty.record;
            const fields = try scratch.alloc(aggregate.InitField, child.fields.len);
            const items = try p.recordFields(.{ .record = child }, item.operand, fields, null);
            try writeRecordRow(scratch, p, defaults, row[field.offset..][0..child.layout.size], child, items, null, null);
        } else if (field.ty == .packed_record) {
            const ty = field.ty.packed_record;
            const bytes = row[field.offset..][0..(Program.Scalar{ .integer = ty.int }).layout().size];
            if (item.operand == .undef) {
                @memset(bytes, 0xaa);
                continue;
            }
            const sema = global.?.sema orelse return error.UnsupportedSignature;
            const bits = try sema.constructorBits(global.?.decl, .{ .file = ty.file, .inst = ty.inst }, item.operand);
            writeBits(bytes, bits);
        } else if (field.ty == .many) {
            const operand = try p.globalOperand(item.operand);
            if (operand != .null_value) try write(p, row[field.offset..], .{ .integer = .usize }, operand);
        } else if (field.ty == .wide) {
            const bytes = row[field.offset..][0..Program.Record.wide_layout.size];
            const operand = try p.globalOperand(item.operand);
            if (operand == .undef) {
                @memset(bytes, 0xaa);
                continue;
            }
            const n = try p.integerLiteral(scratch, operand);
            try n.writeField(bytes, 0, field.ty.wide);
        } else if (field.ty == .slice or field.ty == .sentinel_slice) {
            if (item.operand == .undef) {
                if (global == null) return error.UnsupportedSignature;
                @memset(row[field.offset..][0..16], 0xaa);
                continue;
            }
            if (item.operand == .null_value and optionalSlice(field.ty)) continue;
            const i = item.operand.toIndex() orelse return error.TypeMismatch;
            if (p.tag(i) == .str) {
                if (field.ty != .slice or field.ty.slice.writable or !field.ty.slice.elem.same(.byte) or field.ty.slice.alignment != null) return error.TypeMismatch;
                const bytes = p.data(i).str.get(p.zir);
                writeBits(row[field.offset + 8 ..][0..8], bytes.len);
                if (strings) |list| {
                    try list.append(scratch, .{ .offset = field.offset, .target = .{ .bytes = bytes } });
                    continue;
                }
                const writer = global.?;
                var slot = field;
                slot.offset += writer.offset;
                try writer.addresses.append(scratch, .{ .named = .{ .field = slot, .name = "", .string = bytes } });
                continue;
            }
            if (strings != null and field.ty == .slice and field.ty.slice.elem.same(Sema.string_element)) {
                if (field.ty.slice.writable or field.ty.slice.alignment != null) return error.TypeMismatch;
                const items = try aggregate.referenceOperands(&p.zir, i) orelse return error.UnsupportedExpression;
                writeBits(row[field.offset + 8 ..][0..8], items.len);
                try strings.?.append(scratch, .{ .offset = field.offset, .target = .{ .items = items } });
                continue;
            }
            const writer = global orelse return error.UnsupportedSignature;
            if (p.tag(i) == .decl_ref and field.ty == .slice and writer.source == .root and writer.decl.enclosing == null) {
                const slice = field.ty.slice;
                const sema = writer.sema orelse return error.UnsupportedSignature;
                const binding = try scratch.create(Sema.Binding);
                binding.* = try sema.globalArrayBinding(writer.decl.file, try p.declName(item.operand));
                const array = binding.dependency.kind.data;
                if (slice.writable and binding.decl.decl.kind != .@"var") return error.TypeMismatch;
                if (array.elem != .scalar or !array.elem.same(slice.elem)) return error.TypeMismatch;
                if (slice.alignment) |required| {
                    const actual = if (array.alignment) |a| a.toByteUnits() else array.elem.layout().alignment;
                    if (actual < required.toByteUnits()) return error.TypeMismatch;
                }
                writeBits(row[field.offset + 8 ..][0..8], array.len());
                try writer.addresses.append(scratch, .{ .evaluated = .{ .offset = writer.offset + field.offset, .binding = binding } });
                continue;
            }
            if (writer.empty_slice != item.operand and p.tag(i) != .struct_init_empty_ref_result) return error.UnsupportedExpression;
            if (field.ty == .slice and field.ty.slice.elem == .incomplete) {
                // A zero-length array needs no backing bytes. Use a non-null
                // address aligned for every representable element layout.
                writeBits(row[field.offset..][0..8], 1 << 31);
                continue;
            }
            try writer.emptySliceAddress(scratch, field);
        } else if (field.ty == .record) {
            const child = field.ty.record;
            const bytes = row[field.offset..][0..child.layout.size];
            if (field.default_body != null) @memset(bytes, 0);
            try global.?.nested(scratch, bytes, child, item.operand, if (global.?.scope) |scope| scope.inst else null, field.offset);
        } else if (field.ty == .array) {
            const array = field.ty.array;
            if (array.sentinel != null) return error.UnsupportedSignature;
            const layout = try array.elem.layout().array(array.len);
            const bytes = row[field.offset..][0..layout.size];
            if (item.operand == .undef) {
                @memset(bytes, 0xaa);
                continue;
            }
            if (array.elem != .vector) {
                const writer = global.?;
                const sema = writer.sema orelse return error.UnsupportedSignature;
                const owner = if (writer.scope) |scope| scope.inst else if (writer.decl.enclosing) |e| e.owner else null;
                try sema.fieldElements(writer.decl.file, owner, writer.decl.decl.src_node, bytes, array, item.operand);
                continue;
            }
            const literal = try p.arrayInit(item.operand.toIndex() orelse return error.TypeMismatch);
            if (p.tag(literal.ty.toIndex() orelse return error.TypeMismatch) != .struct_init_field_type) return error.UnsupportedSignature;
            if (literal.operands.len != array.len) return error.ArrayLengthMismatch;
            const stride = array.elem.layout().size;
            for (literal.operands, 0..) |operand, i| try writeVectorSplat(p, bytes[i * stride ..][0..stride], array.elem.vector, operand);
        } else if (field.ty == .optional_storage) {
            if (item.operand == .undef) {
                @memset(row[field.offset..][0..field.ty.optional_storage.layout.size], 0xaa);
            } else if (item.operand != .null_value) return error.UnsupportedSignature;
        } else if (item.operand == .undef) {
            @memset(row[field.offset..][0..8], 0xaa);
        } else if (item.operand == .null_value) {
            if (field.ty != .optional_context and field.ty != .optional_many and !(field.ty == .record_pointer and field.ty.record_pointer.optional)) return error.TypeMismatch;
        } else if (field.ty == .record_pointer and global == null) {
            const i = item.operand.toIndex() orelse return error.TypeMismatch;
            if (p.tag(i) != .str) return error.UnsupportedExpression;
            const bytes = p.data(i).str.get(p.zir);
            const ptr = field.ty.record_pointer;
            if (bytes.len != ptr.array_len.? or (ptr.array_sentinel orelse 0) != 0) return error.TypeMismatch;
            try strings.?.append(scratch, .{ .offset = field.offset, .target = .{ .bytes = bytes } });
        } else {
            const writer = global orelse return error.UnsupportedSignature;
            const addresses = writer.addresses;
            if (field.ty == .record_pointer) if (writer.sema) |sema| {
                if (try sema.globalUnionField(writer.decl, record, field, item.operand, writer.offset)) |target| {
                    try addresses.append(scratch, .{ .evaluated = target });
                    continue;
                }
            };
            if (writer.source == .array) {
                const binding = try writer.sema.?.arrayRecordPointer(record, field, item.operand);
                try addresses.append(scratch, .{ .evaluated = .{ .offset = writer.offset + field.offset, .binding = binding } });
                continue;
            }
            const i = item.operand.toIndex() orelse return error.TypeMismatch;
            if (p.tag(i) == .struct_init_ref) {
                if (field.ty != .record_pointer or field.ty.record_pointer.writable) return error.TypeMismatch;
                var slot = field;
                slot.offset += writer.offset;
                // The result type names the table; the constructor names its callbacks.
                const table = try writer.pointedTable(record.file, defaults, field.ty.record_pointer) orelse return error.UnsupportedSignature;
                var source = writer.decl;
                if (writer.source == .nested_literal) {
                    const scope = writer.scope orelse return error.UnsupportedSignature;
                    source.enclosing = if (scope.inst == .main_struct_inst) null else .{
                        .owner = scope.inst,
                        .prefix = try scratch.print("{s}:{s}", .{ scope.file, scope.name }),
                        .source = null,
                        .factory = scope.factory,
                    };
                }
                try addresses.append(scratch, .{ .named = .{ .field = slot, .name = "", .literal = .{ .index = i, .table = table, .source = source } } });
                continue;
            }
            if (writer.source == .nested_literal) return error.UnsupportedSignature;
            if (writer.source == .file_decl) {
                var slot = field;
                slot.offset += writer.offset;
                try writer.namedTable(scratch, writer.decl.file, .main_struct_inst, record, slot, item.operand);
                continue;
            }
            if (p.tag(i) != .decl_ref) return error.TypeMismatch;
            const path = try names.read(&p.zir, item.operand, null, &.{});
            try addresses.append(scratch, .{ .named = .{ .field = field, .name = path.start.decl } });
        }
    }
    if (missing != 0) return error.MissingMember;
}

fn writeOptional(p: *const Program, dest: []u8, payload: Program.Payload, ref: Ref) !void {
    if (payload != .integer and payload != .boolean) return error.UnsupportedSignature;
    const bytes = dest[0..(try payload.optionalLayout()).size];
    @memset(bytes, if (ref == .undef) 0xaa else 0);
    if (ref == .null_value or ref == .undef) return;
    if (payload == .integer and (ref == .bool_true or ref == .bool_false)) return error.TypeMismatch;
    try writePayload(p, bytes, payload.scalar(), ref);
    bytes[payload.scalar().layout().size] = 1;
}

// The evaluator checks a C pointer's pointee and finds the symbol it names.
// A null or integer initializer needs neither. A single pointer needs it only
// for a default, which names its pointee from the declaring namespace.
fn addressInit(writer: GlobalWriter, defaults: *const Program, record: *const Program.Record, init: []const aggregate.InitField) !bool {
    for (record.fields, 0..) |field, index| {
        if (field.fixed) continue;
        if (!try cPointerField(writer, record, index)) {
            for (init) |item| {
                if (std.mem.eql(u8, item.name, field.name)) break;
            } else {
                const body = field.default_body orelse continue;
                const sema = writer.sema orelse continue;
                if (defaults.directAddressBody(body, try defaults.result(body)) and try sema.singlePointerField(record, index)) return true;
            }
            continue;
        }
        const p, const value = for (init) |item| {
            if (std.mem.eql(u8, item.name, field.name)) break .{ &writer.decl.file.program, item.operand };
        } else .{ defaults, try defaults.result(field.default_body orelse continue) };
        const i = value.toIndex() orelse continue;
        if (p.tag(i) != .int) return true;
    }
    return false;
}

fn cPointerField(global: ?GlobalWriter, record: *const Program.Record, index: usize) !bool {
    return switch (record.fields[index].ty) {
        .many => |ptr| ptr.passing.isC(),
        .record_many => |ptr| ptr.passing.isC(),
        // The layout kept only the address word. Its declaration has the type.
        .layout_only => {
            const writer = global orelse return false;
            const sema = writer.sema orelse return false;
            return record.factory == null and record.reified == null and try sema.cPointerField(record, index);
        },
        else => false,
    };
}

fn optionalSlice(ty: Program.Record.FieldType) bool {
    return switch (ty) {
        .slice => |slice| slice.optional,
        .sentinel_slice => |slice| slice.optional,
        else => false,
    };
}

pub fn write(p: *const Program, dest: []u8, ty: Program.Scalar, operand: Ref) !void {
    if (operand == .undef) {
        @memset(dest[0..ty.layout().size], 0xaa);
        return;
    }
    if (ty == .optional) return writeOptional(p, dest, ty.optional, operand);
    try writePayload(p, dest, ty, operand);
}

fn writePayload(p: *const Program, dest: []u8, ty: Program.Scalar, operand: Ref) !void {
    if (ty == .void_value) return if (operand == .void_value) {} else error.TypeMismatch;
    if (ty == .boolean) {
        dest[0] = switch (operand) {
            .bool_true => 1,
            .bool_false => 0,
            else => return error.TypeMismatch,
        };
        return;
    }
    if (ty == .float) return writeBits(dest[0..ty.layout().size], try Sema.floatDataBits(p, operand, ty.float));
    if (ty != .integer) return error.UnsupportedSignature;
    const n = try p.integer(operand);
    if (!ty.integer.fits(n)) return error.OutOfRange;
    writeBits(dest[0..ty.layout().size], @intCast(n & std.math.maxInt(u64)));
}

pub fn writeBits(dest: []u8, bits: u64) void {
    var buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &buf, bits, .little);
    @memcpy(dest, buf[0..dest.len]);
}

test "constant data matches little-endian fields, row stride and zero padding without codegen" {
    const testing = std.testing;
    const gpa = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var failure: ?Diagnostic = null;
    var p = try Program.parse(gpa, a, "data.zig",
        \\const Row = extern struct { tag: u8, n: u32, v: u16 };
        \\const rows: [2]Row = .{ .{ .v = 0x4321, .n = 0x87654321, .tag = 1 }, Row{ .tag = 2, .v = 0, .n = 3 } };
        \\const wide = [_]u64{0xfedcba9876543210};
        \\const Pair = struct { tag: u8, n: u128 };
        \\const pairs = [_]Pair{.{ .tag = 42, .n = 0xfedcba9876543210_0123456789abcdef }};
        \\const signed = [_]i16{ -32768, -1, 32767 };
        \\const flags = [3]bool{true, false, true};
        \\const tuples = [2]struct { u32, u8, void }{ .{ 0x12345678, 9, {} }, .{ 10, 11, {} } };
        \\const empty: [0]u64 = .{};
    , .{ .first = &failure });
    defer p.deinit();
    const cases = [_]struct { []const u8, usize, []const u8 }{
        .{ "rows", 4, &.{ 1, 0, 0, 0, 0x21, 0x43, 0x65, 0x87, 0x21, 0x43, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0 } },
        .{ "wide", 8, &.{ 0x10, 0x32, 0x54, 0x76, 0x98, 0xba, 0xdc, 0xfe } },
        .{ "pairs", 16, &.{ 0xef, 0xcd, 0xab, 0x89, 0x67, 0x45, 0x23, 0x01, 0x10, 0x32, 0x54, 0x76, 0x98, 0xba, 0xdc, 0xfe, 42, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 } },
        .{ "signed", 2, &.{ 0, 128, 255, 255, 255, 127 } },
        .{ "flags", 1, &.{ 1, 0, 1 } },
        .{ "tuples", 4, &.{ 0x78, 0x56, 0x34, 0x12, 9, 0, 0, 0, 10, 0, 0, 0, 11, 0, 0, 0 } },
        .{ "empty", 8, &.{0} },
    };
    for (cases) |case| {
        const array = (try p.constantArray(p.decls.get(case[0]).?)).?.init;
        const ty = try p.arrayType(array.ty);
        const data = try encode(a, a, &p, case[0], .rodata, .literal(try p.element(ty.elem_type), array.operands, null));
        try testing.expectEqual(case[1], data.alignment);
        try testing.expectEqualSlices(u8, case[2], data.bytes);
    }
}
