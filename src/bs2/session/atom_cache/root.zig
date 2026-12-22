//! Compiler-local format: declaration order, little endian, u32 slice counts,
//! u64 usize fields and single-byte tags (including presence and trailing).
//! The caller keys by compiler and checks the digest of the complete record.

const std = @import("std");
const testing = std.testing;

const atom = @import("atom");
const Atom = atom.Atom;
const Data = atom.Data;

pub const Image = struct { atoms: []const Atom, data: []const Data };
pub const max_size = 64 << 20;

pub const Input = struct { path: []const u8, len: u32, digest: std.Build.Cache.BinDigest };
pub const Literal = struct {
    bytes: []const u8,
    symbol: []const u8,
    offset: u32,
    prefix: bool,
    fallback: ?Placement,

    /// If this use no longer shares an earlier address, insert its own
    /// cell before the next data definition, breaking ties in use order.
    pub const Placement = struct { symbol: []const u8, index: usize, order: usize };
};
pub const Membership = struct { name: []const u8, present: bool };
pub const Reverse = struct { symbol: []const u8, input: std.Build.Cache.BinDigest, quota: u32 };
pub const Group = struct {
    membership: ?[]const Membership,
    inputs: []const Input,
    literals: []const Literal,
    // Both probes share one image. The second skips fresh specializations
    // and checks the remaining code's references back into that prefix.
    tail: ?struct { inputs: usize, atoms: usize, data: usize, literals: []const Literal, reverse: []const Reverse } = null,
    runtime: u8,
    auxv: ?[]const u8,
    image: Image,

    pub fn write(group: Group, writer: *std.Io.Writer, limit: usize) !void {
        try writeRecord(writer, limit, group);
    }

    pub fn read(arena: std.mem.Allocator, bytes: []const u8) !Group {
        return readRecord(Group, arena, bytes);
    }
};

pub fn writeRecord(writer: *std.Io.Writer, limit: usize, record: anytype) !void {
    var enc: Encoder = .{ .writer = writer, .remaining = @min(limit, max_size) };
    try enc.put(record);
}

/// Discard any partial output on failure.
pub fn encode(writer: *std.Io.Writer, image: Image) !void {
    try writeRecord(writer, max_size, image);
}

const Encoder = struct {
    writer: *std.Io.Writer,
    remaining: usize = max_size,

    inline fn write(e: *Encoder, bytes: []const u8) !void {
        if (bytes.len > e.remaining) return error.RecordTooLarge;
        e.remaining -= bytes.len;
        try e.writer.writeAll(bytes);
    }

    fn put(e: *Encoder, value: anytype) !void {
        const T = @TypeOf(value);
        switch (@typeInfo(T)) {
            .@"struct" => |s| {
                if (T == Atom or T == Data) try value.validate();
                inline for (s.field_names) |name| try e.put(@field(value, name));
            },
            .pointer => {
                if (value.len > max_size) return error.RecordTooLarge;
                try e.put(@as(u32, @intCast(value.len)));
                if (T == []const u8) return e.write(value);
                for (value) |item| try e.put(item);
            },
            .array => try e.write(&value),
            .optional => {
                try e.put(value != null);
                if (value) |v| try e.put(v);
            },
            .bool => try e.put(@as(u8, @intFromBool(value))),
            .@"enum" => try e.put(@as(u8, @backingInt(value))),
            .int => {
                const I = WireInt(T);
                var bytes: [@sizeOf(I)]u8 = undefined;
                std.mem.writeInt(I, &bytes, value, .little);
                try e.write(&bytes);
            },
            else => unreachable,
        }
    }
};

fn WireInt(comptime T: type) type {
    return if (T == usize) u64 else if (T == u3) u8 else T;
}

/// Keep bytes immutable and alive alongside arena. Reset the arena on a miss:
/// even an invalid record may have allocated partial slices.
pub fn decode(arena: std.mem.Allocator, bytes: []const u8) !Image {
    return readRecord(Image, arena, bytes);
}

pub fn readRecord(comptime T: type, arena: std.mem.Allocator, bytes: []const u8) !T {
    if (bytes.len > max_size) return error.InvalidRecord;
    // Even an Atom with every optional absent takes 26 wire bytes. Charge
    // every allocation against one budget so nested counts cannot reuse it.
    var d: Decoder = .{ .arena = arena, .bytes = bytes, .budget = 8 * bytes.len };
    const image = try d.get(T);
    if (d.bytes.len != 0) return error.InvalidRecord;
    return image;
}

const Decoder = struct {
    arena: std.mem.Allocator,
    bytes: []const u8,
    budget: usize,

    inline fn take(d: *Decoder, n: usize) ![]const u8 {
        if (n > d.bytes.len) return error.InvalidRecord;
        const result = d.bytes[0..n];
        d.bytes = d.bytes[n..];
        return result;
    }

    fn get(d: *Decoder, comptime T: type) !T {
        switch (@typeInfo(T)) {
            .@"struct" => |s| {
                var result: T = undefined;
                inline for (s.field_names) |name| {
                    @field(result, name) = try d.get(@TypeOf(@field(result, name)));
                }
                if (T == Atom or T == Data) result.validate() catch return error.InvalidRecord;
                return result;
            },
            .pointer => |p| {
                const n = try d.get(u32);
                if (T == []const u8) return d.take(n);
                if (n > @min(d.budget, 8 * d.bytes.len) / @sizeOf(p.child)) return error.InvalidRecord;
                d.budget -= n * @sizeOf(p.child);
                const items = try d.arena.alloc(p.child, n);
                for (items) |*item| item.* = try d.get(p.child);
                return items;
            },
            .array => |a| return (try d.take(a.len))[0..a.len].*,
            .optional => |o| return if (try d.get(bool)) try d.get(o.child) else null,
            .bool => return switch (try d.get(u8)) {
                0 => false,
                1 => true,
                else => error.InvalidRecord,
            },
            .@"enum" => return std.enums.fromInt(T, try d.get(u8)) orelse error.InvalidRecord,
            .int => {
                const I = WireInt(T);
                const n = @sizeOf(I);
                const value = std.mem.readInt(I, (try d.take(n))[0..n], .little);
                return std.math.cast(T, value) orelse error.InvalidRecord;
            },
            else => unreachable,
        }
    }
};

test "minimal image matches independent wire bytes" {
    const image: Image = .{ .atoms = &.{.{ .name = "f", .code = "\xc3", .calls = &.{}, .file = "", .line = 0x1234 }}, .data = &.{} };
    const zeros = "\x00\x00\x00\x00";
    const wire = "\x01\x00\x00\x00" ++ "\x01\x00\x00\x00f" ++ "\x00\x00" ++
        "\x01\x00\x00\x00\xc3" ++ zeros ++ zeros ++ "\x34\x12\x00\x00" ++ zeros ++ zeros;
    var buf: [wire.len]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buf);
    try encode(&writer, image);
    try testing.expectEqualSlices(u8, wire, writer.buffered());
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = try decode(arena.allocator(), wire);
    try testing.expectEqualDeep(image, result);
    try testing.expect(result.atoms[0].code.ptr == wire[15..].ptr);
    try testing.expect(result.atoms[0].name.ptr == wire[8..].ptr);
    for ([_]usize{ 0, 4, 8, 9, 11, 16, 20, 32 }) |i| {
        buf = wire.*;
        buf[i] = if (i == 8) 0 else 255;
        try testing.expectError(error.InvalidRecord, decode(arena.allocator(), &buf));
    }
}

test "debug info, aliases, weak references, initialized data and TLS survive reuse" {
    var tls = Data.bss("local", 1 << 34, 32);
    tls.is_tls = true;
    var table = Data.initialized("m:table", .data, &@as([20]u8, @splat(0)), 8, &.{
        .{ .offset = 0, .encoding = .abs64, .target = "missing", .target_offset = 7, .weak_addend = -9 },
        .{ .offset = 8, .encoding = .callback64, .target = "f", .target_offset = 0 },
        .{ .offset = 16, .encoding = .pc32, .target = "g", .target_offset = 11 },
    });
    table.public = .{ .name = "table", .weak = true, .order = 1 << 33 };
    table.aliases = &.{ "first", "second" };
    const image: Image = .{ .atoms = &.{
        .{
            .name = "f",
            .code = &@as([32]u8, @splat(0xcc)),
            .calls = &.{
                .call("g", 0),                                                                                                                  .data("table", 4, 3, 7),
                .{ .kind = .abs64, .target = "missing", .offset = 15, .target_offset = 0, .trailing = 0, .weak_addend = std.math.minInt(i64) },
            },
            .file = "a.zig",
            .line = 15,
            .aliases = &.{.{ .name = "entry", .weak = true }},
            .rows = &.{.{ .offset = 2, .line_delta = 17 }},
            .locations = &.{.{ .offset = 24, .file = "b.c", .line = 93 }},
            .undefined_rip = 31,
            .alignment = 16,
        },
        .{ .name = "g", .code = "\xc3", .calls = &.{}, .file = "", .line = 1, .weak = .shadowed, .rows = &.{} },
    }, .data = &.{ table, tls, .rodata("s", "abc", 1) } };
    var buf: [1024]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buf);
    try encode(&writer, image);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = try decode(arena.allocator(), writer.buffered());
    try testing.expectEqualDeep(image, result);
    try testing.expect(result.data[2].bytes.ptr == buf[std.mem.find(u8, writer.buffered(), "abc").?..].ptr);
    for (0..writer.end) |n| {
        _ = arena.reset(.retain_capacity);
        try testing.expectError(error.InvalidRecord, decode(arena.allocator(), buf[0..n]));
    }
    try writer.writeByte(0);
    try testing.expectError(error.InvalidRecord, decode(arena.allocator(), writer.buffered()));
}

test "reject bad tags and fields before linking and impossible counts before allocating" {
    const none = std.testing.failing_allocator;
    try testing.expectError(error.InvalidRecord, decode(none, "\xff\xff\xff\xff"));
    try testing.expectError(error.InvalidRecord, decode(none, "\x00\x00\x00\x00\xff\xff\xff\xff"));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var buf: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buf);
    try encode(&writer, .{ .atoms = &.{}, .data = &.{.rodata("s", "x", 1)} });
    // Kind, TLS flag, BSS size, alignment, pointer count.
    for ([_]usize{ 23, 24, 25, 33, 41 }) |index| {
        const saved = buf[index];
        buf[index] = 3;
        try testing.expectError(error.InvalidRecord, decode(arena.allocator(), writer.buffered()));
        buf[index] = saved;
    }
    writer.end = 0;
    try encode(&writer, .{ .atoms = &.{.{ .name = "f", .code = "abcd", .calls = &.{.call("g", 0)}, .file = "", .line = 1 }}, .data = &.{} });
    // Patch offset, trailing u3, call kind, optional addend.
    for ([_]usize{ 28, 36, 41, 42 }) |index| {
        const saved = buf[index];
        buf[index] = 8;
        try testing.expectError(error.InvalidRecord, decode(arena.allocator(), writer.buffered()));
        buf[index] = saved;
    }
}
