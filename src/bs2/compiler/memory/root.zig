//! One interpreter invocation borrows the caller's cells exclusively. Addresses
//! belong to that Memory only, until reset. Failed operations change nothing.

const std = @import("std");
const print = std.debug.print;
const testing = std.testing;

pub const Cell = struct {
    value: ?u8,
    /// Exclusive cell index of the owning allocation, zero in padding.
    end: u32,
    read_only: bool,
};

pub const Memory = struct {
    cells: []Cell,
    base: u64,
    used: usize,
    // Comptime pointers carry the allocation end in the high word. A
    // displaced address must still belong to that same allocation, even
    // after the pointer itself has been stored and reloaded.
    tagged: bool,

    /// Tagged addresses above this boundary name storage available only at runtime.
    pub const runtime_start: u64 = 1 << 63;

    pub fn init(cells: []Cell) Memory {
        return .{ .cells = cells, .base = 1, .used = 0, .tagged = false };
    }

    pub fn initComptime(cells: []Cell) Memory {
        return .{ .cells = cells, .base = 1, .used = 0, .tagged = true };
    }

    /// Reuse storage, never virtual addresses. Reserve maxInt(u64) as the
    /// highest possible exclusive end so even the last reset cannot wrap.
    pub fn reset(m: *Memory) void {
        m.base += m.used;
        m.used = 0;
    }

    /// Allocate uninitialized bytes. Only padding between objects costs cells.
    pub fn alloc(m: *Memory, size: usize, alignment: usize) !u64 {
        if (size == 0) return error.InvalidSize;
        if (@popCount(alignment) != 1) return error.InvalidAlignment;
        const next = m.base + m.used;
        const padding = (0 -% next) & (alignment - 1);
        const address = std.math.add(u64, next, padding) catch return error.Exhausted;
        if (size > std.math.maxInt(u64) - address) return error.Exhausted;
        const start = if (m.used == 0) 0 else address - m.base;
        if (start > m.cells.len or size > m.cells.len - start) return error.Exhausted;
        const end = std.math.cast(u32, start + size) orelse return error.Exhausted;
        if (m.tagged and (end >= 1 << 31 or address + size > 1 << 32)) return error.Exhausted;

        if (m.used == 0) m.base = address;
        @memset(m.cells[m.used..start], .{ .value = null, .end = 0, .read_only = false });
        m.used = end;
        @memset(m.cells[start..end], .{ .value = null, .end = end, .read_only = false });
        return if (m.tagged) (@as(u64, end) << 32) | address else address;
    }

    /// Copy an immutable input. The source need not survive this call.
    pub fn input(m: *Memory, bytes: []const u8, alignment: usize) !u64 {
        const address = try m.alloc(bytes.len, alignment);
        for (m.cells[m.used - bytes.len .. m.used], bytes) |*cell, byte| {
            cell.value = byte;
            cell.read_only = true;
        }
        return address;
    }

    fn access(m: *const Memory, address: u64, width: u8) ![]Cell {
        switch (width) {
            1, 2, 4, 8 => {},
            else => return error.InvalidWidth,
        }
        return m.range(address, width);
    }

    /// A large displacement must not carry into a different allocation tag.
    pub fn checkOffset(m: *const Memory, base: u64, address: u64) !void {
        if (m.tagged and base >> 32 != address >> 32) return error.OutOfBounds;
    }

    fn range(m: *const Memory, address: u64, width: usize) ![]Cell {
        if (m.tagged and address >= runtime_start) return error.RuntimeArgument;
        const raw = if (m.tagged) address & 0xffffffff else address;
        const offset = raw -% m.base;
        if (offset >= m.used) return error.OutOfBounds;
        const end = m.cells[offset].end;
        if (end == 0 or width > end - offset or (m.tagged and address >> 32 != end)) return error.OutOfBounds;
        return m.cells[offset..][0..width];
    }

    pub fn poison(m: *Memory, dst: u64, len: usize) !void {
        if (len == 0) return;
        const cells = try m.range(dst, len);
        if (cells[0].read_only) return error.ReadOnly;
        for (cells) |*cell| cell.value = null;
    }

    /// Copy storage, including undefined bytes, without moving the allocation's
    /// bounds or permissions. Validate both ranges before the first write.
    pub fn move(m: *Memory, dst: u64, src: u64, len: usize) !void {
        if (len == 0) return;
        const from = try m.range(src, len);
        const to = try m.range(dst, len);
        if (to[0].read_only) return error.ReadOnly;
        if (dst > src) {
            var i = len;
            while (i != 0) {
                i -= 1;
                to[i].value = from[i].value;
            }
        } else {
            for (to, from) |*d, s| d.value = s.value;
        }
    }

    pub fn loadBytes(m: *const Memory, address: u64, comptime len: u8) !@Vector(len, u8) {
        var bytes: [len]u8 = undefined;
        for (&bytes, try m.range(address, len)) |*byte, cell| byte.* = cell.value orelse return error.Uninitialized;
        return bytes;
    }

    /// Unaligned little-endian reads zero-extend to u64.
    pub fn load(m: *const Memory, address: u64, width: u8) !u64 {
        const cells = try m.access(address, width);
        var value: u64 = 0;
        for (cells, 0..) |cell, i| {
            const byte = cell.value orelse return error.Uninitialized;
            value |= @as(u64, byte) << @intCast(i * 8);
        }
        return value;
    }

    /// Store the low width bytes, least significant first.
    pub fn store(m: *Memory, address: u64, width: u8, value: u64) !void {
        const cells = try m.access(address, width);
        if (cells[0].read_only) return error.ReadOnly;
        for (cells, 0..) |*cell, i| cell.value = @truncate(value >> @intCast(i * 8));
    }
};

test "adjacent objects, partial writes and reuse" {
    var cells: [10]Cell = undefined;
    var m: Memory = .init(&cells);
    const a = try m.alloc(9, 8);
    const b = try m.input("b", 1);
    try testing.expectEqual(a + 9, b);
    try m.store(a + 1, 8, 0xfedcba9876543210);
    try testing.expectError(error.Uninitialized, m.load(a, 8));
    try testing.expectEqual(0x98765432, try m.load(a + 2, 4));
    try testing.expectError(error.OutOfBounds, m.store(b - 1, 2, 0));
    try testing.expectError(error.OutOfBounds, m.load(b - 1, 2));
    try testing.expectError(error.ReadOnly, m.store(b, 1, 0));
    try m.poison(b + 1, 0);
    try testing.expectError(error.OutOfBounds, m.poison(b - 1, 2));
    try testing.expectError(error.ReadOnly, m.poison(b, 1));
    try testing.expectEqual(0xfe, try m.load(b - 1, 1));
    try testing.expectEqual('b', try m.load(b, 1));
    m.reset();
    const c = try m.alloc(10, 1);
    try testing.expectError(error.OutOfBounds, m.load(b, 1));
    try testing.expectError(error.OutOfBounds, m.store(a, 1, 0));
    try testing.expectError(error.Uninitialized, m.load(c + 9, 1));
}

test "displaced comptime pointers cannot access adjacent storage" {
    var cells: [12]Cell = undefined;
    var m: Memory = .initComptime(&cells);
    const a = try m.alloc(4, 4);
    const b = try m.alloc(8, 4);
    try m.store(a, 4, 0x12345678);
    try m.store(b, 8, 0xfedcba9876543210);
    try testing.expectError(error.OutOfBounds, m.load(a + 4, 8));
    try testing.expectError(error.OutOfBounds, m.store(b - 1, 1, 0));
    try testing.expectError(error.OutOfBounds, m.move(a + 6, a, 2));
    try testing.expectError(error.OutOfBounds, m.poison(b - 4, 4));
    try testing.expectError(error.OutOfBounds, m.checkOffset(a, b));
    try testing.expectEqual(0x12345678, try m.load(a, 4));
    try testing.expectEqual(0xfedcba9876543210, try m.load(b, 8));
}

test "moves preserve holes and allocation boundaries" {
    var cells: [80]Cell = undefined;
    var m: Memory = .init(&cells);
    const a = try m.alloc(32, 1);
    const b = try m.alloc(16, 1);
    const c = try m.input("0123456789abcdef", 1);
    try m.store(a, 2, 0xabcd);
    try m.store(a + 3, 1, 0xff);
    try m.move(a + 1, a, 31);
    try testing.expectEqual(0xabcd, try m.load(a + 1, 2));
    try testing.expectError(error.Uninitialized, m.load(a + 3, 1));
    try m.move(a, a + 1, 31);
    try testing.expectEqual(0xabcd, try m.load(a, 2));
    try testing.expectError(error.Uninitialized, m.load(a + 2, 1));
    try testing.expectEqual(0xff, try m.load(a + 3, 1));
    try m.move(b, c, 16);
    try testing.expectError(error.ReadOnly, m.move(c, b, 16));
    try testing.expectError(error.OutOfBounds, m.move(b, a, 17));
    try testing.expectError(error.OutOfBounds, m.move(a, b, 17));
    try testing.expectEqual('0', try m.load(b, 1));
    try testing.expectEqual(0xabcd, try m.load(a, 2));
    try m.store(b, 1, 1);
    try testing.expectError(error.OutOfBounds, m.move(a, b - 1, 2));
}

test "invalid requests and virtual exhaustion do not consume capacity" {
    var cells: [2]Cell = undefined;
    var m: Memory = .init(&cells);
    try testing.expectError(error.InvalidSize, m.alloc(0, 1));
    try testing.expectError(error.InvalidAlignment, m.alloc(1, 0));
    try testing.expectError(error.InvalidAlignment, m.alloc(1, 3));
    try testing.expectError(error.Exhausted, m.alloc(std.math.maxInt(usize), 1));
    const a = try m.alloc(1, 1 << 63);
    try testing.expectError(error.Exhausted, m.alloc(1, 1 << 63));
    try testing.expectEqual(a + 1, try m.alloc(1, 1));
    try testing.expectError(error.InvalidWidth, m.store(a, 0, 1));
    try testing.expectError(error.InvalidWidth, m.load(a, 3));
    try testing.expectError(error.OutOfBounds, m.load(std.math.maxInt(u64), 8));
}

// Reference objects have separate storage. Find a containing interval by
// scanning, and encode values with the standard library rather than shifts.
const Model = struct {
    const Object = struct {
        address: u64,
        size: usize,
        immutable: bool,
        bytes: [16]?u8 = @splat(null),
    };
    objects: [48]Object = undefined,
    count: usize = 0,
    next: u64 = 1,

    fn add(model: *Model, size: usize, alignment: usize, source: ?[]const u8) !u64 {
        var address = model.next;
        while (address % alignment != 0) address += 1;
        if (model.count != 0 and address + size > model.objects[0].address + 48) return error.Exhausted;
        const obj = &model.objects[model.count];
        obj.* = .{ .address = address, .size = size, .immutable = source != null };
        if (source) |bytes| {
            for (bytes, 0..) |byte, i| obj.bytes[i] = byte;
        }
        model.count += 1;
        model.next = address + size;
        return address;
    }

    fn apply(model: *Model, address: u64, width: u8, write: ?u64) !u64 {
        for (model.objects[0..model.count]) |*obj| {
            if (address < obj.address or address + width > obj.address + obj.size) continue;
            const bytes = obj.bytes[address - obj.address ..][0..width];
            var data: [8]u8 = @splat(0);
            if (write) |value| {
                if (obj.immutable) return error.ReadOnly;
                std.mem.writeInt(u64, &data, value, .little);
                for (bytes, 0..) |*byte, i| byte.* = data[i];
                return 0;
            }
            for (bytes, 0..) |byte, i| data[i] = byte orelse return error.Uninitialized;
            return std.mem.readInt(u64, &data, .little);
        }
        return error.OutOfBounds;
    }
};

test "generated trace agrees with independent bounded objects" {
    const seed = 0xb52;
    var rng: std.Random.DefaultPrng = .init(seed);
    const random = rng.random();
    var cells: [48]Cell = undefined;
    var m: Memory = .init(&cells);
    var model: Model = .{};
    for (0..10000) |step| {
        errdefer print("seed {x}, step {d}\n", .{ seed, step });
        if (random.int(u6) == 0) {
            model.count = 0;
            m.reset();
        } else if (model.count == 0 or random.int(u3) == 0) {
            const size = random.intRangeAtMost(usize, 1, 16);
            const alignment = @as(usize, 1) << random.int(u2);
            var buf: [16]u8 = undefined;
            random.bytes(&buf);
            const source = if (random.boolean()) buf[0..size] else null;
            const actual = if (source) |bytes| m.input(bytes, alignment) else m.alloc(size, alignment);
            try testing.expectEqual(@as(anyerror!u64, model.add(size, alignment, source)), actual);
        } else {
            const address = model.objects[0].address - 1 + random.intRangeAtMost(u64, 0, 49);
            const width = @as(u8, 1) << random.int(u2);
            if (random.boolean()) {
                const value = random.int(u64);
                const actual: anyerror!u64 = if (m.store(address, width, value)) 0 else |err| err;
                try testing.expectEqual(@as(anyerror!u64, model.apply(address, width, value)), actual);
            } else {
                try testing.expectEqual(@as(anyerror!u64, model.apply(address, width, null)), m.load(address, width));
            }
        }
    }
}
