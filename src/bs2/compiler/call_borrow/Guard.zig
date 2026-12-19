//! A necessary equality on one byte of an argument at function entry.
//! Only a different known value at the same slot and offset rules it out.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const ir = @import("ir");

const Guard = @This();

slot: u8,
offset: u32,
value: u8,

const Address = struct { base: ir.Ref, offset: u32 };

fn address(f: ir.Function, ptr: ir.Ref, offset: u32) ?Address {
    var a: Address = .{ .base = ptr, .offset = offset };
    while (f.values[a.base].kind == .binary) {
        const b = f.values[a.base].kind.binary;
        const delta = f.values[b.rhs];
        if (f.values[a.base].width != .qword or b.op != .add or b.bits != 0 or delta.width != .qword or delta.kind != .constant) return null;
        if (delta.kind.constant > std.math.maxInt(u32) - a.offset) return null;
        a.offset += @intCast(delta.kind.constant);
        a.base = b.lhs;
    }
    return if (f.values[a.base].width == .qword) a else null;
}

fn equality(f: ir.Function, clean: usize, lhs: ir.Ref, rhs: ir.Ref) ?Guard {
    const v = f.values[lhs];
    const c = f.values[rhs];
    if (lhs >= clean or v.width != .byte or v.kind != .load or v.kind.load.is_volatile) return null;
    if (c.width != .byte or c.kind != .constant or c.kind.constant > 255) return null;
    const a = address(f, v.kind.load.ptr, v.kind.load.offset) orelse return null;
    const base = f.values[a.base].kind;
    if (base != .parameter) return null;
    return .{ .slot = base.parameter, .offset = a.offset, .value = @intCast(c.kind.constant) };
}

const Incoming = struct {
    seen: bool = false,
    guard: ?Guard = null,

    fn join(in: *Incoming, g: ?Guard) void {
        if (!in.seen) in.guard = g else if (!std.meta.eql(in.guard, g)) in.guard = null;
        in.seen = true;
    }
};

/// Caller owns the returned table. In forward-only control flow the pure
/// prefix reads entry memory, even across checks with cold trap arms.
pub fn conditions(scratch: Allocator, f: ir.Function) ![]const ?Guard {
    const result = try scratch.alloc(?Guard, f.values.len);
    errdefer scratch.free(result);
    for (f.blocks) |block| if (block.exit == .repeat or block.exit == .enter) {
        @memset(result, null);
        return result;
    };
    const clean = for (f.values, 0..) |v, i| switch (v.kind) {
        .parameter, .constant, .alloc, .binary => {},
        .load => |l| if (l.is_volatile) break i,
        else => break i,
    } else f.values.len;
    const incoming = try scratch.alloc(Incoming, f.blocks.len);
    defer scratch.free(incoming);
    @memset(incoming, .{});
    var start: usize = 0;
    for (f.blocks, incoming) |block, in| {
        @memset(result[start..block.end], in.guard);
        start = block.end;
        switch (block.exit) {
            .branch => |b| {
                const g = equality(f, clean, b.lhs, b.rhs) orelse equality(f, clean, b.rhs, b.lhs) orelse in.guard;
                incoming[b.yes].join(if (b.op == .eq) g else in.guard);
                incoming[b.no].join(if (b.op == .neq) g else in.guard);
            },
            .jump => |j| incoming[j.target].join(in.guard),
            .ret, .trap => {},
            .enter, .repeat => unreachable,
        }
    }
    return result;
}

/// Follow a straight-line constructor in the entry block. Restrict stores
/// to local destinations and data that cannot expose a local address.
pub fn known(f: ir.Function, call: ir.Ref, slot: u8) ?Guard {
    if (f.blocks.len == 0 or call >= f.blocks[0].end or f.values[call].kind != .call) return null;
    const c = f.values[call].kind.call;
    if (slot >= c.len) return null;
    const arg = address(f, f.arguments[c.start + slot], 0) orelse return null;
    const base = f.values[arg.base].kind;
    if (base != .alloc) return null;
    var fact: ?Guard = null;
    for (f.values[arg.base + 1 .. call]) |v| switch (v.kind) {
        .constant, .parameter, .alloc, .binary => {},
        .load => |l| if (l.is_volatile) return null,
        .store => |s| {
            const dst = address(f, s.ptr, s.offset) orelse return null;
            const src = f.values[s.value];
            if (s.is_volatile or f.values[dst.base].kind != .alloc) return null;
            if (src.kind != .constant and src.kind != .load and src.kind != .parameter) return null;
            // A displaced store can reach another local even with a different base.
            const bytes = @backingInt(v.width) / 8;
            if (@as(u64, dst.offset) + bytes > f.values[dst.base].kind.alloc.size) return null;
            if (dst.base != arg.base) continue;
            if (fact) |g| {
                const pos = arg.offset + g.offset;
                if (pos >= dst.offset and pos - dst.offset < bytes) fact = null;
            }
            if (dst.offset >= arg.offset and v.width == .byte and src.width == .byte and src.kind == .constant and src.kind.constant <= 255)
                fact = .{ .slot = slot, .offset = dst.offset - arg.offset, .value = @intCast(src.kind.constant) };
        },
        else => return null,
    };
    return fact;
}

test "only the equality arm requires the entry byte" {
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .byte, .kind = .{ .constant = 5 } },
        .{ .width = .byte, .kind = .{ .constant = 0 } },
        .{ .width = .byte, .kind = .{ .load = .{ .ptr = 0, .offset = 7 } } },
        .{ .width = .byte, .kind = .{ .store = .{ .ptr = 0, .offset = 7, .value = 2 } } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 0 } } },
        .{ .width = .byte, .kind = .{ .merge = .{ .branch = 0, .yes = 1, .no = 2 } } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 0 } } },
    };
    const f: ir.Function = .{ .values = &values, .arguments = &.{}, .result = .byte, .blocks = &.{
        .{ .end = 4, .exit = .{ .branch = .{ .op = .eq, .signed = false, .lhs = 3, .rhs = 1, .yes = 1, .no = 2 } } },
        .{ .end = 6, .exit = .{ .jump = .{ .target = 3, .value = 5 } } },
        .{ .end = 6, .exit = .{ .jump = .{ .target = 3, .value = 2 } } },
        .{ .end = 8, .exit = .{ .ret = 7 } },
    } };
    const g: Guard = .{ .slot = 0, .offset = 7, .value = 5 };
    const table = try conditions(testing.allocator, f);
    defer testing.allocator.free(table);
    try testing.expectEqualSlices(?Guard, &.{ null, null, null, null, g, g, null, null }, table);

    values[3].kind.load.is_volatile = true;
    const volatile_load = try conditions(testing.allocator, f);
    defer testing.allocator.free(volatile_load);
    try testing.expect(volatile_load[5] == null);
    values[3].kind.load.is_volatile = false;
    values[2].kind = .{ .store = .{ .ptr = 0, .offset = 7, .value = 1 } };
    const clobbered = try conditions(testing.allocator, f);
    defer testing.allocator.free(clobbered);
    try testing.expect(clobbered[5] == null);
}

test "a private byte survives adjacent stores but not overlaps, unknown writes or escapes" {
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 24, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .constant = 8 } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 1, .rhs = 2 } } },
        .{ .width = .byte, .kind = .{ .constant = 9 } },
        .{ .width = .byte, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 4 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 0 } } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
    };
    const f: ir.Function = .{ .values = &values, .arguments = &.{ 0, 1 }, .result = .byte, .blocks = &.{
        .{ .end = 8, .exit = .{ .ret = 7 } },
    } };
    try testing.expectEqual(Guard{ .slot = 1, .offset = 8, .value = 9 }, known(f, 7, 1).?);
    try testing.expect(known(f, 7, 0) == null);
    try testing.expect(known(f, 7, 2) == null);
    values[6].kind.store.offset = 1;
    try testing.expect(known(f, 7, 1) == null);
    values[6].kind.store = .{ .ptr = 0, .offset = 0, .value = 2 };
    try testing.expect(known(f, 7, 1) == null);
    values[6].kind.store = .{ .ptr = 1, .offset = 0, .value = 3 };
    try testing.expect(known(f, 7, 1) == null);
    values[6] = values[7];
    try testing.expect(known(f, 7, 1) == null);

    // With adjacent locals, the first local + 16 names the second's byte 8.
    values[0].kind = .{ .alloc = .{ .size = 8, .alignment = 8 } };
    values[6] = .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 2 } } };
    try testing.expectEqual(Guard{ .slot = 1, .offset = 8, .value = 9 }, known(f, 7, 1).?);
    values[6].kind.store.offset = 16;
    try testing.expect(known(f, 7, 1) == null);
}
