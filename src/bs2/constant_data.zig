//! Encode globals and arrays into the snapshot arena. Names borrow the caller's symbol;
//! only the field scratch is temporary. Never copy host struct padding.

const std = @import("std");
const Allocator = std.mem.Allocator;

const aggregate = @import("aggregate");
const Data = @import("atom").Data;
const Diagnostic = @import("diagnostic").Diagnostic;
const Ref = @import("frontend").Zir.Inst.Ref;

const Program = @import("Program.zig");

pub fn mutable(arena: Allocator, p: *const Program, symbol: []const u8, global: Program.Global) !Data {
    const size = @divExact(global.ty.bits(), 8);
    if (global.operand == .zero) return .bss(symbol, size, size);
    const bytes = try arena.alloc(u8, size);
    try write(p, bytes, .{ .integer = global.ty }, global.operand);
    return .initialized(symbol, .data, bytes, size, &.{});
}

pub fn encode(arena: Allocator, scratch: Allocator, p: *const Program, symbol: []const u8, kind: Data.Kind, array: Program.Array) !Data {
    const elem = array.elem;
    const stride = elem.layout();
    const layout = try array.layout();
    if (array.evaluated) |bytes| return .initialized(symbol, kind, bytes, layout.alignment, &.{});
    // Even a zero-length slice needs an aligned address for the relocation.
    const bytes = try arena.alloc(u8, @max(1, layout.size));
    @memset(bytes, 0);
    const fields = try scratch.alloc(aggregate.InitField, if (elem == .record) elem.record.fields.len else 0);
    for (array.operands, 0..) |operand, i| {
        const row = bytes[i * stride.size ..][0..stride.size];
        switch (elem) {
            .type_value, .slice => return error.UnsupportedSignature,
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

pub fn writeRecord(p: *const Program, row: []u8, record: *const Program.Record, init: []const aggregate.InitField) !void {
    if (init.len != record.fields.len) return error.MissingMember;
    for (init, 0..) |item, j| {
        const field = try record.initField(init, j);
        if (field.ty != .scalar) return error.UnsupportedSignature;
        try write(p, row[field.offset..], field.ty.scalar, item.operand);
    }
}

fn write(p: *const Program, dest: []u8, ty: Program.Scalar, operand: Ref) !void {
    if (ty == .boolean) {
        dest[0] = switch (operand) {
            .bool_true => 1,
            .bool_false => 0,
            else => return error.TypeMismatch,
        };
        return;
    }
    const n = try p.integer(operand);
    if (!ty.integer.fits(n)) return error.OutOfRange;
    writeBits(dest[0..ty.layout().size], @intCast(n & std.math.maxInt(u64)));
}

fn writeBits(dest: []u8, bits: u64) void {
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
        const array = (try p.constantArray(p.decls.get(case[0]).?)).?;
        const ty = try p.arrayType(array.ty);
        const data = try encode(a, a, &p, case[0], .rodata, .{ .elem = try p.element(ty.elem_type), .operands = array.operands, .sentinel = null });
        try testing.expectEqual(case[1], data.alignment);
        try testing.expectEqualSlices(u8, case[2], data.bytes);
    }
}
