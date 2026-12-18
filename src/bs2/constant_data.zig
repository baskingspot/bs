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

const Files = @import("Files.zig");
const Program = @import("Program.zig");

/// Slots retain only offsets and query indices across revisions. The
/// session resolves callbacks against the current declarations on replay.
pub const Table = struct {
    pub const Slot = struct { offset: u32, target: union(enum) { callback: usize, interior: u32 } };

    bytes: []const u8,
    alignment: u32,
    slots: []const Slot,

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
            size = std.math.cast(u32, size + @as(usize, len) + 1) orelse return error.OutOfRange;
        }
        const bytes = try arena.alloc(u8, @max(1, size));
        @memset(bytes, 0);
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

    fn lessThan(_: void, lhs: Pointer, rhs: Pointer) bool {
        return lhs.offset < rhs.offset;
    }
};

const Address = struct { field: Program.Record.Field, name: []const u8 };

pub const Cell = struct {
    decl: Files.Decl,
    global: Program.Global,

    fn resolve(cell: Cell, arena: Allocator, address: Address) !Cell {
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
        const writable = switch (address.field.ty) {
            .record_pointer => |ptr| ptr.writable,
            .context, .optional_context => |access| access,
            else => unreachable,
        };
        if (decl.decl.kind != .@"var" and (writable or decl.decl.kind != .@"const")) return error.TypeMismatch;
        const target = try p.global(decl.decl, if (binding == .sibling) cell.global.owner else null, null);
        if (address.field.ty == .record_pointer) {
            const expected = if (address.field.ty.record_pointer.target) |name| blk: {
                if (name.start != .decl or name.fields.len != 0) return error.UnsupportedSignature;
                break :blk try p.argumentRecord(name.start.decl) orelse return error.UnsupportedSignature;
            } else cell.global.ty.record;
            if (target.ty != .record or !target.ty.record.sameType(expected)) return error.TypeMismatch;
        }
        return .{ .decl = decl, .global = target };
    }
};

/// Rebuild the reachable data even on a code hit. Mark each symbol before
/// following its edges so cycles need neither recursion nor placeholder bytes.
pub fn globals(arena: Allocator, scratch: Allocator, files: *Files, atoms: *std.array_hash_map.String(Data), root: Cell) !void {
    var pending: std.ArrayList(Cell) = .empty;
    var addresses: std.ArrayList(Address) = .empty;
    var current = root;
    while (true) : (current = pending.pop() orelse break) {
        const symbol = current.decl.symbol;
        const slot = try atoms.getOrPut(arena, symbol);
        if (slot.found_existing) continue;
        addresses.clearRetainingCapacity();
        const kind: Data.Kind = if (current.decl.decl.kind == .@"const") .rodata else .data;
        var data = try storage(arena, scratch, files, current, kind, &addresses);
        if (current.global.alignment) |alignment| data.alignment = alignment.toByteUnits();
        const pointers = try arena.alloc(Pointer, addresses.items.len);
        for (addresses.items, pointers) |address, *ptr| {
            const target = try current.resolve(arena, address);
            ptr.* = .{ .offset = address.field.offset, .target = target.decl.symbol, .target_offset = 0, .encoding = .abs64 };
            try pending.append(scratch, target);
        }
        std.mem.sort(Pointer, pointers, {}, Table.lessThan);
        data.pointers = pointers;
        try data.validate();
        slot.value_ptr.* = data;
    }
}

fn storage(arena: Allocator, scratch: Allocator, files: *Files, cell: Cell, kind: Data.Kind, addresses: *std.ArrayList(Address)) !Data {
    const p = &cell.decl.file.program;
    const symbol = cell.decl.symbol;
    const global = cell.global;
    var layout = global.ty.layout();
    if (global.indirect) |passing| layout = .{ .size = if (passing.isSlice()) 16 else 8, .alignment = 8 };
    if (kind == .data and global.operand == .zero and global.ty == .scalar and cell.decl.decl.linksection_body == null) return .bss(symbol, layout.size, layout.alignment);
    if (global.operand == .undef) {
        const bytes = try arena.alloc(u8, layout.size);
        @memset(bytes, 0xaa);
        return .initialized(symbol, kind, bytes, layout.alignment, &.{});
    }
    if (global.ty == .scalar) return encode(arena, scratch, p, symbol, kind, .literal(global.ty, &.{global.operand}, null));
    const bytes = try arena.alloc(u8, layout.size);
    @memset(bytes, 0);
    const record = global.ty.record;
    const fields = try scratch.alloc(aggregate.InitField, record.fields.len);
    const init = try p.recordFields(global.ty, global.operand, fields);
    try writeRecord(scratch, p, p, bytes, record, init, .{ .files = files, .file = cell.decl.file, .addresses = addresses, .tags = global.tags });
    return .initialized(symbol, kind, bytes, layout.alignment, &.{});
}

// Keep both levels of slice descriptors ahead of their string bytes. The
// pointers then arrive in relocation order, with naturally aligned rows.
fn stringRows(arena: Allocator, scratch: Allocator, p: *const Program, symbol: []const u8, operands: []const Ref) !Data {
    const rows = try scratch.alloc([]const Ref, operands.len);
    var count: usize = operands.len;
    var size: usize = 0;
    for (operands, rows) |op, *row| {
        row.* = try aggregate.referenceOperands(&p.zir, op.toIndex() orelse return error.UnsupportedSignature) orelse return error.UnsupportedSignature;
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
    var next = rows.len;
    var cursor = count * 16;
    for (rows, 0..) |row, index| {
        pointers[index] = .{ .offset = @intCast(index * 16), .target = symbol, .target_offset = if (row.len == 0) 0 else @intCast(next * 16), .encoding = .abs64 };
        writeBits(bytes[index * 16 + 8 ..][0..8], row.len);
        for (row) |item| {
            const str = p.data(item.toIndex().?).str.get(p.zir);
            pointers[next] = .{ .offset = @intCast(next * 16), .target = symbol, .target_offset = @intCast(cursor), .encoding = .abs64 };
            writeBits(bytes[next * 16 + 8 ..][0..8], str.len);
            @memcpy(bytes[cursor..][0..str.len], str);
            cursor += str.len + 1;
            next += 1;
        }
    }
    return .initialized(symbol, .rodata, bytes, 8, pointers);
}

pub fn encode(arena: Allocator, scratch: Allocator, p: *const Program, symbol: []const u8, kind: Data.Kind, array: Program.Array) !Data {
    const elem = array.elem;
    const stride = elem.layout();
    const layout = try array.layout();
    const operands = switch (array.storage) {
        .operands => |items| items,
        .evaluated => |bytes| return .initialized(symbol, kind, bytes, layout.alignment, &.{}),
        .uninitialized => return .bss(symbol, @max(1, layout.size), layout.alignment),
    };
    if (kind == .rodata and elem == .slice and elem.slice.nested and elem.slice.elem == Program.Element.byte.scalar.integer)
        return stringRows(arena, scratch, p, symbol, operands);
    // Even a zero-length slice needs an aligned address for the relocation.
    const bytes = try arena.alloc(u8, @max(1, layout.size));
    @memset(bytes, 0);
    const fields = try scratch.alloc(aggregate.InitField, if (elem == .record) elem.record.fields.len else 0);
    for (operands, 0..) |operand, i| {
        const row = bytes[i * stride.size ..][0..stride.size];
        switch (elem) {
            .type_value, .slice, .incomplete, .row, .vector, .callback, .address, .extended => return error.UnsupportedSignature,
            .scalar => |ty| try write(p, row, ty, operand),
            .record => |record| {
                const init = try p.recordFields(elem, operand, fields);
                try writeRecord(scratch, p, p, row, record, init, null);
            },
        }
    }
    if (array.sentinel) |bits| writeBits(bytes[layout.size - stride.size ..], bits);
    return .initialized(symbol, kind, bytes, layout.alignment, &.{});
}

const GlobalWriter = struct {
    files: *Files,
    file: *const Files.File,
    addresses: *std.ArrayList(Address),
    tags: []const u64,

    fn checkType(w: GlobalWriter, scratch: Allocator, file: *const Files.File, scope: ?names.Container, ref: Ref, child: *const Program.Record) !void {
        const zir = &file.program.zir;
        if (names.isThis(zir, ref) and scope != null) return;
        var fields: [names.max_fields][]const u8 = undefined;
        const path = try names.read(zir, ref, null, &fields);
        var reached: std.ArrayList(Files.Namespace) = .empty;
        var origin: Files.Origin = .empty;
        const actual = try w.files.memberType(scratch, file, scope, path, &reached, &origin);
        if (actual.ref != child.inst.toRef() or !std.mem.eql(u8, actual.file.path, child.file)) return error.TypeMismatch;
    }

    fn nested(w: GlobalWriter, scratch: Allocator, bytes: []u8, child: *const Program.Record, operand: Ref) anyerror!void {
        const owner = w.files.by_path.get(child.file) orelse return error.UnsupportedSignature;
        const defaults = &owner.program;
        var source = &w.file.program;
        var value = try source.globalOperand(operand);
        if (value == .undef) {
            @memset(bytes, 0xaa);
            return;
        }
        const i = value.toIndex() orelse return error.TypeMismatch;
        if (source.tag(i) == .decl_literal) {
            if (child.factory != null) return error.UnsupportedSignature;
            const literal = source.zir.extraData(Inst.Field, source.data(i).pl_node.payload_index).data;
            const lhs = literal.lhs.toIndex() orelse return error.TypeMismatch;
            switch (source.tag(lhs)) {
                .extended, .struct_init_field_type => {},
                else => try w.checkType(scratch, w.file, null, literal.lhs, child),
            }
            const name = source.zir.nullTerminatedString(literal.field_name_start);
            const member = try names.findMember(&defaults.zir, .file, defaults.zir.typeDecls(child.inst), name) orelse return error.MissingMember;
            const decl = defaults.zir.getDeclaration(member);
            if (owner != w.file and !decl.is_pub) return error.PrivateFunction;
            try defaults.checkDecl(decl);
            if (decl.kind != .@"const" or decl.linkage != .normal) return error.TypeMismatch;
            const ty = decl.type_body orelse return error.UnsupportedDeclaration;
            try w.checkType(scratch, owner, .{ .owner = child.inst, .scope = .file }, try defaults.scalarBody(ty), child);
            source = defaults;
            value = try source.globalInit(decl.value_body orelse return error.UnsupportedDeclaration);
        }
        const fields = try scratch.alloc(aggregate.InitField, child.fields.len);
        const items = try source.recordFields(.{ .record = child }, value, fields);
        try writeRecord(scratch, source, defaults, bytes, child, items, null);
    }
};

// A literal can supply operands from the caller while omitted fields still
// refer to instructions in the record's defining file.
fn writeRecord(scratch: Allocator, p: *const Program, defaults: *const Program, row: []u8, record: *const Program.Record, init: []const aggregate.InitField, global: ?GlobalWriter) !void {
    // Zig checks defaults even when the initializer overrides them.
    var missing: usize = 0;
    var tag_index: usize = 0;
    for (record.fields) |field| {
        if (field.fixed) return error.UnsupportedSignature;
        if (field.ty == .tag) {
            const tags = (global orelse return error.UnsupportedSignature).tags;
            if (tag_index == tags.len) return error.UnsupportedSignature;
            const size = (Program.Scalar{ .integer = field.ty.tag.ty }).layout().size;
            writeBits(row[field.offset..][0..size], tags[tag_index]);
            tag_index += 1;
            continue;
        }
        // A checked null default is already present in the zeroed row.
        if (field.ty == .optional_error or (field.ty == .record_pointer and field.ty.record_pointer.optional)) {
            if (field.default_body == null) missing += 1;
            continue;
        }
        if (field.ty == .record and field.default_body != null and global != null) {
            const child = field.ty.record;
            try global.?.nested(scratch, row[field.offset..][0..child.layout.size], child, try defaults.globalInit(field.default_body.?));
            continue;
        }
        if (field.ty != .scalar and (global == null or field.default_body != null)) return error.UnsupportedSignature;
        const body = field.default_body orelse {
            missing += 1;
            continue;
        };
        try write(defaults, row[field.offset..], field.ty.scalar, try defaults.scalarBody(body));
    }
    for (init, 0..) |item, j| {
        const field = try record.initField(init, j);
        if (field.ty == .tag) continue;
        if (field.default_body == null) missing -= 1;
        if (field.ty == .scalar) {
            try write(p, row[field.offset..], field.ty.scalar, try p.globalOperand(item.operand));
        } else if (field.ty == .optional_error) {
            if (item.operand == .null_value) continue;
            const bytes = row[field.offset..][0..Program.ErrorSet.layout.size];
            if (item.operand == .undef) {
                @memset(bytes, 0xaa);
                continue;
            }
            const i = item.operand.toIndex() orelse return error.TypeMismatch;
            if (p.tag(i) != .error_value) return error.TypeMismatch;
            const code = field.ty.optional_error.lookup(p.data(i).str_tok.get(p.zir)) orelse return error.TypeMismatch;
            writeBits(bytes, code);
        } else if (field.ty == .record) {
            const child = field.ty.record;
            const bytes = row[field.offset..][0..child.layout.size];
            if (field.default_body != null) @memset(bytes, 0);
            try global.?.nested(scratch, bytes, child, item.operand);
        } else if (item.operand == .undef) {
            @memset(row[field.offset..][0..8], 0xaa);
        } else if (item.operand == .null_value) {
            if (field.ty != .optional_context and !(field.ty == .record_pointer and field.ty.record_pointer.optional)) return error.TypeMismatch;
        } else {
            if (p.tag(item.operand.toIndex() orelse return error.TypeMismatch) != .decl_ref) return error.TypeMismatch;
            const path = try names.read(&p.zir, item.operand, null, &.{});
            try (global orelse return error.UnsupportedSignature).addresses.append(scratch, .{ .field = field, .name = path.start.decl });
        }
    }
    if (missing != 0) return error.MissingMember;
}

pub fn write(p: *const Program, dest: []u8, ty: Program.Scalar, operand: Ref) !void {
    if (operand == .undef) {
        @memset(dest[0..ty.layout().size], 0xaa);
        return;
    }
    if (ty == .boolean) {
        dest[0] = switch (operand) {
            .bool_true => 1,
            .bool_false => 0,
            else => return error.TypeMismatch,
        };
        return;
    }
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
        \\const signed = [_]i16{ -32768, -1, 32767 };
        \\const flags = [3]bool{true, false, true};
        \\const empty: [0]u64 = .{};
    , &failure);
    defer p.deinit(gpa);
    const cases = [_]struct { []const u8, usize, []const u8 }{
        .{ "rows", 4, &.{ 1, 0, 0, 0, 0x21, 0x43, 0x65, 0x87, 0x21, 0x43, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0 } },
        .{ "wide", 8, &.{ 0x10, 0x32, 0x54, 0x76, 0x98, 0xba, 0xdc, 0xfe } },
        .{ "signed", 2, &.{ 0, 128, 255, 255, 255, 127 } },
        .{ "flags", 1, &.{ 1, 0, 1 } },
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
