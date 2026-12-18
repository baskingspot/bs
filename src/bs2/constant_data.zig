//! Encode globals, arrays and tables into the snapshot arena. Names borrow
//! snapshot symbols; field scratch is temporary. Never copy host struct padding.

const std = @import("std");
const Allocator = std.mem.Allocator;

const aggregate = @import("aggregate");
const Data = @import("atom").Data;
const Pointer = @import("atom").Pointer;
const Diagnostic = @import("diagnostic").Diagnostic;
const Ref = @import("frontend").Zir.Inst.Ref;

const Files = @import("Files.zig");
const Program = @import("Program.zig");

/// Current revision's resolved initializer. Fields can arrive in source
/// order. Only symbols, never declaration handles, survive in the atom.
pub const Table = struct {
    pub const Function = struct { offset: usize, decl: Files.Decl };

    bytes: []const u8,
    alignment: usize,
    functions: []const Function,

    pub fn encodeTable(t: Table, arena: Allocator, symbol: []const u8) !Data {
        const pointers = try arena.alloc(Pointer, t.functions.len);
        for (pointers, t.functions) |*p, field| {
            p.* = .{ .offset = field.offset, .target = field.decl.symbol, .target_offset = 0, .encoding = .callback64 };
        }
        std.mem.sort(Pointer, pointers, {}, lessThan);
        const d = Data.initialized(symbol, .rodata, try arena.dupe(u8, t.bytes), t.alignment, pointers);
        try d.validate();
        return d;
    }

    fn lessThan(_: void, lhs: Pointer, rhs: Pointer) bool {
        return lhs.offset < rhs.offset;
    }
};

pub fn mutable(arena: Allocator, scratch: Allocator, p: *const Program, symbol: []const u8, global: Program.Global) !Data {
    const layout = global.ty.layout();
    if (global.operand == .zero and global.ty == .scalar) return .bss(symbol, layout.size, layout.alignment);
    if (global.operand == .undef) {
        const bytes = try arena.alloc(u8, layout.size);
        @memset(bytes, 0xaa);
        return .initialized(symbol, .data, bytes, layout.alignment, &.{});
    }
    return encode(arena, scratch, p, symbol, .data, .literal(global.ty, &.{global.operand}, null));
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
    // Even a zero-length slice needs an aligned address for the relocation.
    const bytes = try arena.alloc(u8, @max(1, layout.size));
    @memset(bytes, 0);
    const fields = try scratch.alloc(aggregate.InitField, if (elem == .record) elem.record.fields.len else 0);
    for (operands, 0..) |operand, i| {
        const row = bytes[i * stride.size ..][0..stride.size];
        switch (elem) {
            .type_value, .slice, .incomplete, .row, .callback => return error.UnsupportedSignature,
            .scalar => |ty| try write(p, row, ty, operand),
            .record => |record| {
                const init = try p.recordFields(elem, operand, fields);
                try writeRecord(p, row, record, init);
            },
        }
    }
    if (array.sentinel) |bits| writeBits(bytes[layout.size - stride.size ..], bits);
    return .initialized(symbol, kind, bytes, layout.alignment, &.{});
}

fn writeRecord(p: *const Program, row: []u8, record: *const Program.Record, init: []const aggregate.InitField) !void {
    // Zig checks defaults even when the initializer overrides them.
    var missing: usize = 0;
    for (record.fields) |field| {
        if (field.ty != .scalar) return error.UnsupportedSignature;
        const body = field.default_body orelse {
            missing += 1;
            continue;
        };
        try write(p, row[field.offset..], field.ty.scalar, try p.scalarBody(body));
    }
    for (init, 0..) |item, j| {
        const field = try record.initField(init, j);
        if (field.default_body == null) missing -= 1;
        try write(p, row[field.offset..], field.ty.scalar, item.operand);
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
