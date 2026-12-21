//! Disposable native syntax for the same compiler binary. Like executable
//! entries, these require a trusted local build cache. The checksum detects
//! damage, not a malicious writer. Never persist pointers or semantic indexes.

const std = @import("std");
const mem = std.mem;

const frontend = @import("frontend");
const Ast = frontend.Ast;
const Zir = frontend.Zir;
const import_path = @import("import_path");

const Syntax = @import("Program.zig").Syntax;

const Instructions = std.MultiArrayList(Zir.Inst);
const Digest = std.Build.Cache.BinDigest;

pub const Slot = struct { index: usize, limit: usize };

/// Resolve collisions in discovery order without probing the filesystem.
/// Different graphs may evict each other but never within one compilation.
pub const Slots = struct {
    used: std.bit_set.Static(256 + 32) = .empty,

    pub fn take(slots: *Slots, name: []const u8, size: usize) ?Slot {
        if (size < 8192 or size > 1 << 20 or import_path.stdRelative(name) == null) return null;
        const large = size >= 96 << 10;
        const count: usize = if (large) 32 else 256;
        const base: usize = if (large) 256 else 0;
        const start = std.hash.Wyhash.hash(0, name) % count;
        for (0..count) |i| {
            const index = base + (start + i) % count;
            if (slots.used.isSet(index)) continue;
            slots.used.set(index);
            return .{ .index = index, .limit = if (large) 8 << 20 else 1 << 20 };
        }
        return null;
    }
};

const Counts = extern struct {
    tokens: u32,
    nodes: u32,
    ast_extra: u32,
    instructions: u32,
    zir_extra: u32,
    strings: u32,
};

const Header = extern struct {
    checksum: u64,
    source_len: u64,
    compiler: Digest,
    counts: Counts,
};

// Borrow ZIR and both extra arrays directly. The tail holds token start
// deltas (255 escapes to an absolute u32) and only the used node payloads.
// Expanding those two columns costs less space on disk than saving the
// native lists, where even an identifier occupies eight payload bytes.
const Layout = struct {
    ast_extra: usize,
    zir_extra: usize,
    strings: usize,
    source: usize,
    tags: usize,
    nodes: usize,
    main: usize,
    tail: usize,
    expanded: usize,

    // On the 64-bit host even maximal u32 counts fit in usize. Check the
    // complete extent before turning any bytes into typed views.
    fn init(n: Counts, len: usize) Layout {
        const ast_extra = mem.alignForward(usize, @sizeOf(Header) + Instructions.capacityInBytes(n.instructions), 4);
        const zir_extra = ast_extra + @as(usize, n.ast_extra) * 4;
        const strings = zir_extra + @as(usize, n.zir_extra) * 4;
        const source = strings + n.strings;
        const tags = source + len + 1;
        const nodes = tags + n.tokens;
        const main = nodes + n.nodes;
        const tail = main + @as(usize, n.nodes) * 4;
        return .{
            .ast_extra = ast_extra,
            .zir_extra = zir_extra,
            .strings = strings,
            .source = source,
            .tags = tags,
            .nodes = nodes,
            .main = main,
            .tail = tail,
            .expanded = Ast.TokenList.capacityInBytes(n.tokens) + mem.alignForward(usize, Ast.NodeList.capacityInBytes(n.nodes), 4),
        };
    }

    fn zir(l: Layout, n: Counts, bytes: []align(8) u8) Zir {
        return .{
            .instructions = columns(Instructions, bytes[@sizeOf(Header)..], n.instructions),
            .extra = @ptrCast(@alignCast(bytes[l.zir_extra..l.strings])),
            .string_bytes = bytes[l.strings..l.source],
        };
    }
};

fn columns(comptime List: type, bytes: []u8, count: usize) List.Slice {
    return (List{ .bytes = bytes.ptr, .len = count, .capacity = count }).slice();
}

fn checksum(bytes: []const u8) u64 {
    // This only detects damage. Identity still compares the full compiler
    // digest and source bytes, independently of the checksum.
    return std.hash.Wyhash.hash(0, bytes[@sizeOf(u64)..]);
}

// In safety builds Zig puts a one-byte active field after the eight-byte
// payload (also used by upstream Zcu). Never copy the trailing alignment gap.
const safety: comptime_int = if (@sizeOf(Ast.Node.Data) != 8) 1 else 0;
comptime {
    std.debug.assert(@sizeOf(Ast.Node.Data) == 8 + 4 * safety);
    std.debug.assert(@sizeOf(Zir.Inst.Data) == 8 + 8 * safety);
    std.debug.assert(@sizeOf(frontend.Token.Tag) == 1);
    std.debug.assert(@sizeOf(Ast.Node.Tag) == 1);
}

fn nodeBytes(tag: Ast.Node.Tag) usize {
    return switch (tag) {
        .identifier, .char_literal, .number_literal, .string_literal, .unreachable_literal, .anyframe_literal, .enum_literal, .error_value => 0,
        .@"comptime", .@"nosuspend", .@"suspend", .@"resume", .@"defer", .@"errdefer", .@"return", .bool_not, .negation, .bit_not, .negation_wrap, .address_of, .@"try", .optional_type, .deref => 4,
        else => 8,
    };
}

fn copyInstruction(tag: Zir.Inst.Tag, dst: *Zir.Inst.Data, src: *const Zir.Inst.Data) void {
    const out = mem.asBytes(dst);
    const in = mem.asBytes(src);
    if (safety != 0) out[8] = in[8];
    switch (Zir.Inst.Tag.data_tags[@backingInt(tag)]) {
        .node, .tok, .@"unreachable", .save_err_ret_index => @memcpy(out[0..4], in[0..4]),
        .ptr_type => {
            dst.ptr_type.flags = src.ptr_type.flags;
            dst.ptr_type.size = src.ptr_type.size;
            dst.ptr_type.payload_index = src.ptr_type.payload_index;
        },
        .int_type => {
            dst.int_type.src_node = src.int_type.src_node;
            dst.int_type.signedness = src.int_type.signedness;
            dst.int_type.bit_count = src.int_type.bit_count;
        },
        .extended => {
            const op = src.extended.opcode;
            dst.extended.opcode = op;
            switch (op) {
                .dbg_empty_stmt, .value_placeholder, .astgen_error => return,
                .struct_decl, .enum_decl, .union_decl, .opaque_decl, .tuple_decl, .alloc, .@"asm", .asm_expr, .compile_log, .typeof_peer, .min_multi, .max_multi, .round_op, .reify_slice_arg_ty, .reify_struct, .reify_union, .reify_enum, .cmpxchg, .ptr_cast_full, .ptr_cast_no_dest, .closure_get, .field_parent_ptr, .std_lang_value, .inplace_arith_result_ty => dst.extended.small = src.extended.small,
                else => {},
            }
            dst.extended.operand = src.extended.operand;
        },
        else => @memcpy(out[0..8], in[0..8]),
    }
}

pub fn encode(gpa: mem.Allocator, compiler: Digest, syntax: Syntax, limit: usize) !?[]align(8) u8 {
    const tree = syntax.tree;
    const zir = syntax.zir;
    if (tree.errors.len != 0 or zir.hasCompileErrors()) return null;
    const n: Counts = .{
        .tokens = @intCast(tree.tokens.len),
        .nodes = @intCast(tree.nodes.len),
        .ast_extra = @intCast(tree.extra_data.len),
        .instructions = @intCast(zir.instructions.len),
        .zir_extra = @intCast(zir.extra.len),
        .strings = @intCast(zir.string_bytes.len),
    };
    const l: Layout = .init(n, tree.source.len);
    var len = l.tail + n.tokens;
    var previous: u32 = 0;
    for (tree.tokens.items(.start)) |start| {
        if (start - previous >= 255) len += 4;
        previous = start;
    }
    for (tree.nodes.items(.tag)) |tag| len += nodeBytes(tag) + safety;
    if (len > limit) return null;
    const bytes = try gpa.alignedAlloc(u8, .@"8", len);
    @memset(bytes[0..l.ast_extra], 0);
    const header: *Header = @ptrCast(bytes.ptr);
    header.source_len = tree.source.len;
    header.compiler = compiler;
    header.counts = n;
    const out = l.zir(n, bytes);
    @memcpy(out.instructions.items(.tag), zir.instructions.items(.tag));
    for (zir.instructions.items(.tag), out.instructions.items(.data), zir.instructions.items(.data)) |tag, *dst, *src| copyInstruction(tag, dst, src);
    @memcpy(bytes[l.ast_extra..l.zir_extra], mem.sliceAsBytes(tree.extra_data));
    @memcpy(out.extra, zir.extra);
    @memcpy(out.string_bytes, zir.string_bytes);
    @memcpy(bytes[l.source..l.tags], tree.source[0 .. tree.source.len + 1]);
    @memcpy(bytes[l.tags..l.nodes], mem.sliceAsBytes(tree.tokens.items(.tag)));
    @memcpy(bytes[l.nodes..l.main], mem.sliceAsBytes(tree.nodes.items(.tag)));
    @memcpy(bytes[l.main..l.tail], mem.sliceAsBytes(tree.nodes.items(.main_token)));
    var tail = bytes[l.tail..];
    previous = 0;
    for (tree.tokens.items(.start)) |start| {
        const delta = start - previous;
        tail[0] = @intCast(@min(delta, 255));
        tail = tail[1..];
        if (delta >= 255) {
            tail[0..4].* = @bitCast(start);
            tail = tail[4..];
        }
        previous = start;
    }
    for (tree.nodes.items(.tag), tree.nodes.items(.data)) |tag, *data| {
        const size = nodeBytes(tag);
        @memcpy(tail[0..size], mem.asBytes(data)[0..size]);
        if (safety != 0) tail[size] = if (size == 0) 0 else mem.asBytes(data)[8];
        tail = tail[size + safety ..];
    }
    header.checksum = checksum(bytes);
    return bytes;
}

/// The caller owns the entire buffer, including the sentinel-terminated
/// source. Only the current bytes can authorize reuse, never a stat match.
pub fn decode(compiler: Digest, source: []const u8, bytes: []align(8) u8, arena: mem.Allocator, remaining: *usize) ?Syntax {
    if (bytes.len < @sizeOf(Header)) return null;
    const header: *const Header = @ptrCast(bytes.ptr);
    if (header.source_len != source.len or !mem.eql(u8, &header.compiler, &compiler)) return null;
    const n = header.counts;
    const l: Layout = .init(n, source.len);
    if (l.tail > bytes.len or l.expanded > remaining.* or bytes[l.tags - 1] != 0 or !mem.eql(u8, bytes[l.source .. l.tags - 1], source)) return null;
    if (checksum(bytes) != header.checksum) return null;
    const storage = arena.alignedAlloc(u8, .@"4", l.expanded) catch return null;
    remaining.* -= storage.len;
    const nodes = columns(Ast.NodeList, storage, n.nodes);
    const tokens = columns(Ast.TokenList, storage[l.expanded - Ast.TokenList.capacityInBytes(n.tokens) ..], n.tokens);
    @memcpy(mem.sliceAsBytes(tokens.items(.tag)), bytes[l.tags..l.nodes]);
    @memcpy(mem.sliceAsBytes(nodes.items(.tag)), bytes[l.nodes..l.main]);
    @memcpy(mem.sliceAsBytes(nodes.items(.main_token)), bytes[l.main..l.tail]);
    var tail = bytes[l.tail..];
    var previous: u32 = 0;
    for (tokens.items(.start)) |*start| {
        if (tail.len == 0) return null;
        const delta = tail[0];
        tail = tail[1..];
        if (delta == 255) {
            if (tail.len < 4) return null;
            previous = @bitCast(tail[0..4].*);
            tail = tail[4..];
        } else previous += delta;
        start.* = previous;
    }
    for (nodes.items(.tag), nodes.items(.data)) |tag, *data| {
        const size = nodeBytes(tag);
        if (tail.len < size + safety) return null;
        @memset(mem.asBytes(data), 0);
        @memcpy(mem.asBytes(data)[0..size], tail[0..size]);
        if (safety != 0) mem.asBytes(data)[8] = tail[size];
        tail = tail[size + safety ..];
    }
    if (tail.len != 0) return null;
    return .{
        .tree = .{
            .source = bytes[l.source .. l.tags - 1 :0],
            .tokens = tokens,
            .nodes = nodes,
            .extra_data = @ptrCast(@alignCast(bytes[l.ast_extra..l.zir_extra])),
            .errors = &.{},
        },
        .zir = l.zir(n, bytes),
    };
}

test "syntax records reject every truncation and single-byte damage" {
    const testing = std.testing;
    const gpa = testing.allocator;
    const compiler: Digest = @splat(42);
    const source = "//" ++ @as([260]u8, @splat('x')) ++ "\npub fn add(x: *u19) u19 { return x.* + 3; }";
    var pool = std.heap.ArenaAllocator.init(gpa);
    defer pool.deinit();
    var remaining: usize = 8192;
    var tree = try Ast.parse(gpa, source, .{});
    defer tree.deinit(gpa);
    var zir = try frontend.AstGen.generateWithoutSourceHashes(gpa, tree);
    defer zir.deinit(gpa);
    const parsed: Syntax = .{ .tree = tree, .zir = zir };
    const bytes = (try encode(gpa, compiler, parsed, 8192)).?;
    defer gpa.free(bytes);
    try testing.expect(try encode(gpa, compiler, parsed, bytes.len - 1) == null);
    try testing.expect(decode(compiler, source ++ "\x00", bytes, pool.allocator(), &remaining) == null);
    for (bytes, 0..) |*byte, i| {
        try testing.expect(decode(compiler, source, bytes[0..i], pool.allocator(), &remaining) == null);
        byte.* ^= 1;
        try testing.expect(decode(compiler, source, bytes, pool.allocator(), &remaining) == null);
        byte.* ^= 1;
    }
    const restored = decode(compiler, source, bytes, pool.allocator(), &remaining).?;
    try testing.expectEqualStrings(source, restored.tree.source);
    try testing.expectEqualSlices(u32, tree.extra_data, restored.tree.extra_data);
    try testing.expectEqualSlices(u32, zir.extra, restored.zir.extra);
    try testing.expectEqualSlices(u8, zir.string_bytes, restored.zir.string_bytes);
    inline for (.{ .tag, .start }) |f| try testing.expectEqualSlices(u8, mem.sliceAsBytes(tree.tokens.items(f)), mem.sliceAsBytes(restored.tree.tokens.items(f)));
    inline for (.{ .tag, .main_token }) |f| try testing.expectEqualSlices(u8, mem.sliceAsBytes(tree.nodes.items(f)), mem.sliceAsBytes(restored.tree.nodes.items(f)));
    // The parser leaves every identifier payload undefined. Vary the bytes
    // deliberately so that raw copies fail even with a zeroing allocator.
    for (tree.nodes.items(.tag), tree.nodes.items(.data)) |tag, *data| {
        if (tag == .identifier) @memset(mem.asBytes(data), 0x76);
    }
    for (zir.instructions.items(.tag), zir.instructions.items(.data)) |tag, *data| {
        if (tag == .int_type) {
            const T = @FieldType(Zir.Inst.Data, "int_type");
            const end = @offsetOf(T, "signedness") + 1;
            @memset(mem.asBytes(data)[end..8], 0x76);
        }
    }
    const poisoned = (try encode(gpa, compiler, parsed, 8192)).?;
    defer gpa.free(poisoned);
    try testing.expectEqualSlices(u8, bytes, poisoned);
    const again = (try encode(gpa, compiler, restored, 8192)).?;
    defer gpa.free(again);
    try testing.expectEqualSlices(u8, bytes, again);
}

test "syntax slots are exclusive and bounded across collisions" {
    const expect = std.testing.expect;
    var slots: Slots = .{};
    try expect(slots.take("std.zig", 8192) == null);
    try expect(slots.take("std:a", 8191) == null);
    try expect(slots.take("std:a", (1 << 20) + 1) == null);
    var seen: std.bit_set.Static(288) = .empty;
    for ([_]usize{ 8192, 1 << 20 }, [_]usize{ 256, 32 }) |size, count| {
        for (0..count) |_| {
            const slot = slots.take("std:a", size).?;
            try expect(!seen.isSet(slot.index));
            seen.set(slot.index);
        }
        try expect(slots.take("std:a", size) == null);
    }
}
