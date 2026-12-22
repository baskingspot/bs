//! One interpreter invocation borrows the caller's cells exclusively. Addresses
//! belong to that Memory only, until reset. Failed operations change nothing.

const std = @import("std");
const print = std.debug.print;
const Allocator = std.mem.Allocator;
const testing = std.testing;

pub const Cell = struct {
    value: ?u8,
    /// Exclusive cell index of the owning allocation, zero in padding.
    end: u32 align(1),
    read_only: bool,
};

pub const Memory = struct {
    // A graph can hold the immutable inputs, working copy and result of
    // the same large table. Grow on demand, independently of fixed buffers.
    const arena_limit = 4 * 1024 * 1024;

    cells: []Cell,
    base: u64,
    used: usize,
    // Comptime pointers carry the allocation end in the high word. A
    // displaced address must still belong to that same allocation, even
    // after the pointer itself has been stored and reloaded.
    tagged: bool,
    seals: ?*Seals,
    arena: ?Allocator = null,

    pub const Seals = struct {
        arena: Allocator,
        types: std.AutoHashMapUnmanaged(u64, u32),

        pub fn init(arena: Allocator) Seals {
            return .{ .arena = arena, .types = .empty };
        }
    };

    /// Tagged addresses above this boundary name storage available only at runtime.
    pub const runtime_start: u64 = 1 << 63;

    pub fn init(cells: []Cell) Memory {
        return .{ .cells = cells, .base = 1, .used = 0, .tagged = false, .seals = null };
    }

    pub fn initComptime(cells: []Cell) Memory {
        return .{ .cells = cells, .base = 1, .used = 0, .tagged = true, .seals = null };
    }

    pub fn initArena(arena: Allocator) Memory {
        var m = initComptime(&.{});
        m.arena = arena;
        return m;
    }

    /// Reuse storage, never virtual addresses. Reserve maxInt(u64) as the
    /// highest possible exclusive end so even the last reset cannot wrap.
    pub fn reset(m: *Memory) void {
        m.base += m.used;
        m.used = 0;
        if (m.seals) |s| s.types.clearRetainingCapacity();
    }

    /// Allocate uninitialized bytes. Only padding between objects costs cells.
    pub fn alloc(m: *Memory, size: usize, alignment: usize) !u64 {
        const address = try m.reserve(size, alignment);
        @memset(m.cells[m.used - size .. m.used], .{ .value = null, .end = @intCast(m.used), .read_only = false });
        return address;
    }

    // Initialize padding here. The caller fills every cell of the object once.
    fn reserve(m: *Memory, size: usize, alignment: usize) !u64 {
        if (size == 0) return error.InvalidSize;
        if (@popCount(alignment) != 1) return error.InvalidAlignment;
        const next = m.base + m.used;
        const padding = (0 -% next) & (alignment - 1);
        const address = std.math.add(u64, next, padding) catch return error.Exhausted;
        if (size > std.math.maxInt(u64) - address) return error.Exhausted;
        const start = if (m.used == 0) 0 else address - m.base;
        const end = std.math.cast(u32, start + size) orelse return error.Exhausted;
        if (m.tagged and (end >= 1 << 31 or address + size > 1 << 32)) return error.Exhausted;
        if (end > m.cells.len) {
            const arena = m.arena orelse return error.Exhausted;
            if (end > arena_limit) return error.Exhausted;
            m.cells = try arena.realloc(m.cells, @max(end, 4096, @min(arena_limit, m.cells.len * 2)));
        }

        if (m.used == 0) m.base = address;
        @memset(m.cells[m.used..start], .{ .value = null, .end = 0, .read_only = false });
        m.used = end;
        return if (m.tagged) (@as(u64, end) << 32) | address else address;
    }

    /// Copy immutable bytes (u8) or a snapshot with holes (?u8).
    pub fn input(m: *Memory, bytes: anytype, alignment: usize) !u64 {
        const address = try m.reserve(bytes.len, alignment);
        for (m.cells[m.used - bytes.len .. m.used], bytes) |*cell, byte| {
            cell.* = .{ .value = byte, .end = @intCast(m.used), .read_only = true };
        }
        return address;
    }

    /// An immutable run of byte-aligned inputs. Tagged ends and addresses
    /// are meaningful only at the same offset in a fresh execution.
    pub const Inputs = struct {
        base: u64,
        start: usize,
        cells: []const Cell,

        pub fn save(m: *const Memory, a: Allocator, start: usize) !Inputs {
            std.debug.assert(m.tagged);
            std.debug.assert(start < m.used);
            const cells = m.cells[start..m.used];
            for (cells) |cell| std.debug.assert(cell.read_only);
            return .{ .base = m.base, .start = start, .cells = try a.dupe(Cell, cells) };
        }

        pub fn restore(inputs: Inputs, m: *Memory) !bool {
            if (!m.tagged or m.base != inputs.base or m.used != inputs.start) return false;
            _ = try m.reserve(inputs.cells.len, 1);
            @memcpy(m.cells[inputs.start..m.used], inputs.cells);
            return true;
        }
    };

    /// Seal a fresh copy. The source and any pointers in its contents
    /// retain their original permissions.
    pub fn seal(m: *Memory, src: u64, len: usize, alignment: usize, ty: u32) !u64 {
        const s = m.seals orelse return error.InvalidSize;
        if (len == 0) return error.InvalidSize;
        try s.types.ensureUnusedCapacity(s.arena, 1);
        const dst = try m.immutableCopy(src, len, alignment);
        s.types.putAssumeCapacity(dst, ty);
        return dst;
    }

    pub fn immutableCopy(m: *Memory, src: u64, len: usize, alignment: usize) !u64 {
        return m.immutableConcat(.{ src, 0 }, .{ len, 0 }, alignment);
    }

    pub fn immutableConcat(m: *Memory, src: [2]u64, lengths: [2]usize, alignment: usize) !u64 {
        const len = try std.math.add(usize, lengths[0], lengths[1]);
        if (len == 0) return m.input(&[_]?u8{null}, alignment);
        // Validate before allocating, but don't retain a slice across growth.
        for (src, lengths) |ptr, n| if (n != 0) {
            _ = try m.range(ptr, n);
        };
        const dst = try m.alloc(len, alignment);
        var pos = m.used - len;
        for (src, lengths) |ptr, n| {
            if (n == 0) continue;
            for (m.cells[pos..][0..n], try m.range(ptr, n)) |*cell, source| {
                cell.value = source.value;
                cell.read_only = true;
            }
            pos += n;
        }
        return dst;
    }

    /// End an allocation's lifetime. Its addresses fail from here on, and
    /// no later allocation reuses them.
    pub fn expire(m: *Memory, address: u64, len: usize) !void {
        @memset(try m.range(address, len), .{ .value = null, .end = 0, .read_only = false });
    }

    /// Copy storage without interpreting undefined bytes as reads.
    pub fn snapshot(m: *const Memory, address: u64, bytes: []?u8) !void {
        for (try m.range(address, bytes.len), bytes) |cell, *byte| byte.* = cell.value;
    }

    /// A view can start one past its allocation, but never beyond that.
    pub fn allocation(m: *const Memory, address: u64) ?struct { u64, usize } {
        std.debug.assert(m.tagged);
        const end = address >> 32;
        if (end == 0 or end > m.used or m.cells[end - 1].end != end) return null;
        const offset = (address & 0xffffffff) -% m.base;
        if (offset > end) return null;
        // Only this allocation has this end tag. Find its first cell without
        // scanning the whole backing for each view of a large table.
        var start: usize = 0;
        var limit = end - 1;
        while (start < limit) {
            const mid = start + (limit - start) / 2;
            if (m.cells[mid].end == end) limit = mid else start = mid + 1;
        }
        if (offset < start) return null;
        return .{ end << 32 | (m.base + start), @intCast(end - start) };
    }

    pub fn anyUndefined(m: *const Memory, address: u64, len: usize) !bool {
        if (len == 0) return false;
        for (try m.range(address, len)) |cell| if (cell.value == null) return true;
        return false;
    }

    pub fn allUndefined(m: *const Memory, address: u64, len: usize) !bool {
        for (try m.range(address, len)) |cell| if (cell.value != null) return false;
        return true;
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

    /// Consult the allocation tag, since an empty slice can point one past the end.
    pub fn immutableBacking(m: *const Memory, address: u64) bool {
        std.debug.assert(m.tagged);
        const end = address >> 32;
        return end != 0 and end <= m.used and m.cells[end - 1].read_only;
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

test "saved inputs require the same virtual placement and retain separate bounds" {
    var cells: [16]Cell = undefined;
    var m: Memory = .initComptime(&cells);
    _ = try m.alloc(2, 4);
    const first = try m.input("ab", 1);
    const second = try m.input("xyz", 1);
    const saved = try Memory.Inputs.save(&m, testing.allocator, 2);
    defer testing.allocator.free(saved.cells);
    m = .initComptime(&cells);
    _ = try m.alloc(2, 1);
    try testing.expect(!try saved.restore(&m));
    try testing.expectEqual(2, m.used);
    m = .initComptime(&cells);
    const prefix = try m.alloc(1, 4);
    try testing.expect(!try saved.restore(&m));
    _ = try m.alloc(1, 1);
    try m.store(prefix, 1, 42);
    try testing.expect(try saved.restore(&m));
    try testing.expectEqual(42, try m.load(prefix, 1));
    try testing.expectEqual('b', try m.load(first + 1, 1));
    try testing.expectError(error.OutOfBounds, m.load(first + 2, 1));
    try testing.expectEqual('x', try m.load(second, 1));
    try testing.expectError(error.ReadOnly, m.store(second, 1, 0));
    for ([_]u64{ first, second }, [_]usize{ 2, 3 }) |base, size| {
        try testing.expect(m.allocation(base - 1) == null);
        for (0..size + 1) |i| {
            const found, const extent = m.allocation(base + i).?;
            try testing.expectEqual(base, found);
            try testing.expectEqual(size, extent);
        }
        try testing.expect(m.allocation(base + size + 1) == null);
    }
    try m.expire(first, 2);
    try testing.expect(m.allocation(first + 2) == null);
    try testing.expectEqual(second, m.allocation(second + 1).?[0]);
}

test "arena growth preserves tagged addresses and sealed snapshots" {
    var m: Memory = .initArena(testing.allocator);
    defer testing.allocator.free(m.cells);
    var seals: Memory.Seals = .init(testing.allocator);
    defer seals.types.deinit(testing.allocator);
    m.seals = &seals;
    const src = try m.alloc(40000, 8);
    try m.store(src + 39999, 1, 42);
    const dst = try m.seal(src, 40000, 16, 7);
    try m.store(src + 39999, 1, 13);
    try testing.expectEqual(42, try m.load(dst + 39999, 1));
    try testing.expectError(error.ReadOnly, m.store(dst, 1, 1));
    try testing.expectError(error.OutOfBounds, m.load(src + 40000, 1));
    _ = try m.alloc(1024 * 1024, 1);
    try testing.expectError(error.Exhausted, m.alloc(Memory.arena_limit - m.used + 1, 1));
    try testing.expectEqual(13, try m.load(src + 39999, 1));
}

test "sealed snapshots own exact bases across repeated execution and failure" {
    var cells: [16]Cell = undefined;
    var m: Memory = .initComptime(&cells);
    var seals: Memory.Seals = .init(testing.allocator);
    defer seals.types.deinit(testing.allocator);
    m.seals = &seals;
    const src = try m.alloc(3, 1);
    try m.store(src, 1, 9);
    const a = try m.seal(src, 3, 4, 17);
    try m.store(src, 1, 10);
    const b = try m.seal(src, 3, 4, 17);
    try testing.expect(a != b and a % 4 == 0 and b % 4 == 0);
    try testing.expectEqual(9, try m.load(a, 1));
    try testing.expectEqual(10, try m.load(b, 1));
    try testing.expectEqual(17, seals.types.get(a).?);
    try testing.expect(!seals.types.contains(src) and !seals.types.contains(a + 1));
    try testing.expectError(error.ReadOnly, m.store(a + 1, 1, 0));
    try testing.expectError(error.Uninitialized, m.load(a + 1, 1));
    const used = m.used;
    try testing.expectError(error.OutOfBounds, m.seal(src + 1, 3, 1, 42));
    try testing.expectEqual(used, m.used);
    try testing.expectEqual(2, seals.types.count());
    m.reset();
    try testing.expectEqual(0, seals.types.count());
}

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

        fn range(obj: *Object, offset: isize, len: u8, write: bool) ![]?u8 {
            if (offset < 0 or offset + len > obj.size) return error.OutOfBounds;
            if (write and obj.immutable) return error.ReadOnly;
            return obj.bytes[@intCast(offset)..][0..len];
        }

        fn scalar(obj: *Object, offset: isize, width: u8, write: ?u64) !u64 {
            const bytes = try obj.range(offset, width, write != null);
            var data: [8]u8 = @splat(0);
            if (write) |value| {
                std.mem.writeInt(u64, &data, value, .little);
                for (bytes, 0..) |*byte, i| byte.* = data[i];
                return 0;
            }
            for (bytes, 0..) |byte, i| data[i] = byte orelse return error.Uninitialized;
            return std.mem.readInt(u64, &data, .little);
        }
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
            return obj.scalar(@intCast(address - obj.address), width, write);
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

// Object identity comes from the choice of allocation, never from decoding
// a pointer. Only the interpreter sees the displaced virtual addresses.
const Operation = struct {
    kind: enum { load, store, poison, move },
    dst: usize,
    offset: isize,
    src: usize,
    from: isize,
    len: u8,
    value: u64,

    fn predict(op: Operation, objects: []Model.Object) !u64 {
        const dst = &objects[op.dst];
        switch (op.kind) {
            .load => return dst.scalar(op.offset, op.len, null),
            .store => return dst.scalar(op.offset, op.len, op.value),
            .poison => if (op.len != 0) {
                @memset(try dst.range(op.offset, op.len, true), null);
            },
            .move => if (op.len != 0) {
                var snapshot = objects[op.src];
                const bytes = try snapshot.range(op.from, op.len, false);
                @memcpy(try dst.range(op.offset, op.len, true), bytes);
            },
        }
        return 0;
    }

    fn run(op: Operation, m: *Memory, pointers: []const u64) !u64 {
        const dst = pointers[op.dst] +% @as(u64, @bitCast(op.offset));
        const src = pointers[op.src] +% @as(u64, @bitCast(op.from));
        switch (op.kind) {
            .load => return m.load(dst, op.len),
            .store => try m.store(dst, op.len, op.value),
            .poison => try m.poison(dst, op.len),
            .move => try m.move(dst, src, op.len),
        }
        return 0;
    }
};

test "comptime traces preserve object identity, holes and failed operations" {
    for (0..64) |seed| {
        var rng: std.Random.DefaultPrng = .init(seed);
        const random = rng.random();
        var cells: [48]Cell = undefined;
        var m: Memory = .initComptime(&cells);
        var pointers: [3]u64 = undefined;
        for (0..2) |epoch| {
            errdefer print("seed {d}, epoch {d}\n", .{ seed, epoch });
            var model: Model = .{};
            const input = "0123456789abcdef";
            for (&pointers, 0..) |*ptr, i| {
                const alignment: usize = if (i == 0) 32 else 1;
                _ = try model.add(16, alignment, if (i == 2) input else null);
                const fresh = if (i == 2) try m.input(input, alignment) else try m.alloc(16, alignment);
                if (epoch != 0) try testing.expectError(error.OutOfBounds, m.load(ptr.*, 1));
                ptr.* = fresh;
            }
            const objects = model.objects[0..model.count];
            try testing.expectError(error.Uninitialized, m.load(pointers[0], 8));
            try m.move(pointers[0], pointers[2], input.len);
            objects[0].bytes = objects[2].bytes;
            const full = m;
            const initial = cells;
            try testing.expectError(error.Exhausted, m.alloc(1, 1));
            try testing.expectEqual(full, m);
            try testing.expectEqualSlices(Cell, &initial, &cells);
            for (0..24) |step| {
                const kind = random.enumValue(@FieldType(Operation, "kind"));
                const dst = random.uintLessThan(usize, objects.len);
                const op: Operation = .{
                    .kind = kind,
                    .dst = dst,
                    .offset = random.intRangeAtMost(isize, -3, 18),
                    .src = if (random.boolean()) dst else random.uintLessThan(usize, objects.len),
                    .from = random.intRangeAtMost(isize, -3, 18),
                    .len = switch (kind) {
                        .load, .store => @as(u8, 1) << random.int(u2),
                        .poison, .move => random.intRangeAtMost(u8, 0, 16),
                    },
                    .value = random.int(u64),
                };
                errdefer print("step {d}: {any}\n", .{ step, op });
                const before = cells;
                const expected: anyerror!u64 = op.predict(objects);
                try testing.expectEqual(expected, op.run(&m, &pointers));
                try testing.expectEqual(full, m);
                if (std.meta.isError(expected)) try testing.expectEqualSlices(Cell, &before, &cells);
                for (objects, pointers) |obj, ptr| {
                    for (obj.bytes, 0..) |byte, i| {
                        const value: anyerror!u64 = byte orelse error.Uninitialized;
                        try testing.expectEqual(value, m.load(ptr + i, 1));
                    }
                }
            }
            m.reset();
        }
    }
}
