//! Invalidation, not reachability. A caller reads a callee's signature and
//! demands its code. Only the first relation belongs here. The work queue
//! follows current demands, including those of newly analyzed declarations.
//!
//! One graph per successful generation. Indices never cross generations.
//! The attempt arena owns all storage. Drop the graph on a recording error
//! or a malformed record, without rejecting the program.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

pub const Graph = struct {
    pub const Digest = std.Build.Cache.BinDigest;
    const Node = struct { input: Digest, first: ?u32 = null, dirty: bool = false, reused: bool = false };
    const Edge = struct { reader: u32, next: ?u32 };
    const node_size = 2 * @sizeOf(Digest) + 4;
    const limit = 1 << 20;

    nodes: std.array_hash_map.Auto(Digest, Node) = .empty,
    edges: std.ArrayList(Edge) = .empty,

    fn size(g: *const Graph) usize {
        return 4 + g.nodes.count() * node_size + g.edges.items.len * 4;
    }

    /// Identity includes the kind of observation, so a body and its public
    /// signature can change independently. Each input has one owner.
    pub fn add(g: *Graph, arena: Allocator, id: Digest, input: Digest) !u32 {
        if (g.size() > limit - node_size) return error.RecordTooLarge;
        const slot = try g.nodes.getOrPut(arena, id);
        if (slot.found_existing) return error.DuplicateInput;
        slot.value_ptr.* = .{ .input = input };
        return @intCast(slot.index);
    }

    pub fn depend(g: *Graph, arena: Allocator, reader: u32, fact: u32) !void {
        if (g.size() > limit - 4) return error.RecordTooLarge;
        const node = &g.nodes.values()[fact];
        try g.edges.append(arena, .{ .reader = reader, .next = node.first });
        node.first = @intCast(g.edges.items.len - 1);
    }

    /// Serialize reverse edges by fact. The outer manifest covers the checksum.
    pub fn encode(g: *const Graph, arena: Allocator) ![]const u8 {
        var w = std.Io.Writer.fixed(try arena.alloc(u8, g.size()));
        try w.writeInt(u32, @intCast(g.nodes.count()), .little);
        for (g.nodes.keys(), g.nodes.values()) |id, node| {
            try w.writeAll(&id);
            try w.writeAll(&node.input);
            const start = w.end;
            try w.writeInt(u32, 0, .little);
            var cursor = node.first;
            while (cursor) |i| {
                const edge = g.edges.items[i];
                try w.writeInt(u32, edge.reader, .little);
                cursor = edge.next;
            }
            std.mem.writeInt(u32, w.buffer[start..][0..4], @intCast((w.end - start - 4) / 4), .little);
        }
        return w.buffered();
    }

    /// Compare by stable identity, then visit each dirty fact at most once,
    /// including for mutually recursive definitions. A removed input is dirty;
    /// a new one cannot be a hit. Negative lookups need a namespace fact.
    pub fn restore(arena: Allocator, bytes: []const u8, current: *const Graph) !Graph {
        if (bytes.len < 4 or bytes.len > limit) return error.InvalidRecord;
        var r = std.Io.Reader.fixed(bytes);
        const count = try r.takeInt(u32, .little);
        if (count > r.bufferedLen() / node_size) return error.InvalidRecord;
        var old: Graph = .{};
        try old.nodes.ensureTotalCapacity(arena, count);
        try old.edges.ensureTotalCapacityPrecise(arena, (r.bufferedLen() - count * node_size) / 4);
        const queue = try arena.alloc(u32, count);
        var end: usize = 0;
        for (0..count) |_| {
            if (r.bufferedLen() < node_size) return error.InvalidRecord;
            const id = (try r.takeArray(@sizeOf(Digest))).*;
            const input = (try r.takeArray(@sizeOf(Digest))).*;
            const fact = try old.add(arena, id, input);
            const n = try r.takeInt(u32, .little);
            if (n > r.bufferedLen() / 4) return error.InvalidRecord;
            for (0..n) |_| {
                const reader = try r.takeInt(u32, .little);
                if (reader >= count) return error.InvalidRecord;
                try old.depend(arena, reader, fact);
            }
            if (current.nodes.get(id)) |node| if (std.mem.eql(u8, &node.input, &input)) continue;
            old.nodes.values()[fact].dirty = true;
            queue[end] = fact;
            end += 1;
        }
        if (r.bufferedLen() != 0) return error.InvalidRecord;
        var i: usize = 0;
        while (i < end) : (i += 1) {
            var cursor = old.nodes.values()[queue[i]].first;
            while (cursor) |slot| {
                const edge = old.edges.items[slot];
                cursor = edge.next;
                const node = &old.nodes.values()[edge.reader];
                if (node.dirty) continue;
                node.dirty = true;
                queue[end] = edge.reader;
                end += 1;
            }
        }
        return old;
    }

    pub fn reusable(g: *const Graph, id: Digest) bool {
        const node = g.nodes.get(id) orelse return false;
        return !node.dirty;
    }

    pub fn index(g: *const Graph, id: Digest) ?u32 {
        return @intCast(g.nodes.getIndex(id) orelse return null);
    }

    /// Mark only successful hits. A miss records its new read set instead.
    pub fn reused(g: *Graph, id: Digest) void {
        std.debug.assert(g.reusable(id));
        g.nodes.getPtr(id).?.reused = true;
    }

    pub fn inherit(g: *Graph, arena: Allocator, prior: *const Graph) !void {
        for (prior.nodes.keys(), prior.nodes.values()) |id, node| {
            if (node.dirty) continue;
            var cursor = node.first;
            while (cursor) |i| {
                const edge = prior.edges.items[i];
                cursor = edge.next;
                if (!prior.nodes.values()[edge.reader].reused) continue;
                try g.depend(arena, g.index(prior.nodes.keys()[edge.reader]).?, g.index(id).?);
            }
        }
    }
};

test "all three-node fact graphs agree with forward transitive closure" {
    var backing = std.heap.ArenaAllocator.init(testing.allocator);
    defer backing.deinit();
    const arena = backing.allocator();
    const ids = [_]Graph.Digest{ @splat(1), @splat(2), @splat(3) };
    var revisions: [8]Graph = @splat(.{});
    for (&revisions, 0..) |*current, mask| {
        // Change the order, remove input zero, edit the others and add one.
        _ = try current.add(arena, @splat(4), @splat(0));
        for (0..3) |k| {
            const i = 2 - k;
            const edited = (mask >> @intCast(i)) & 1 != 0;
            if (i == 0 and edited) continue;
            _ = try current.add(arena, ids[i], @splat(@intFromBool(edited)));
        }
    }
    var pass = std.heap.ArenaAllocator.init(testing.allocator);
    defer pass.deinit();
    for (0..512) |bits| {
        _ = pass.reset(.retain_capacity);
        const a = pass.allocator();
        var graph: Graph = .{};
        for (ids) |id| _ = try graph.add(a, id, @splat(0));
        var closure = [_]usize{ 1, 2, 4 };
        for (0..3) |i| {
            const reads = (bits >> @intCast(i * 3)) & 7;
            closure[i] |= reads;
            for (0..3) |j| if (reads >> @intCast(j) & 1 != 0) try graph.depend(a, @intCast(i), @intCast(j));
        }
        for (0..3) |k| for (&closure) |*reachable| {
            if (reachable.* >> @intCast(k) & 1 != 0) reachable.* |= closure[k];
        };
        const bytes = try graph.encode(a);
        for (&revisions, 0..) |*current, mask| {
            const prior = try Graph.restore(a, bytes, current);
            for (ids, closure) |id, reachable| try testing.expectEqual(reachable & mask == 0, prior.reusable(id));
            try testing.expect(!prior.reusable(@splat(4)));
        }
    }
}

test "truncated and out-of-range edges cannot certify a hit" {
    var backing = std.heap.ArenaAllocator.init(testing.allocator);
    defer backing.deinit();
    const a = backing.allocator();
    var g: Graph = .{};
    _ = try g.add(a, @splat(0), @splat(9));
    try testing.expectError(error.DuplicateInput, g.add(a, @splat(0), @splat(9)));
    try g.depend(a, 0, 0);
    const bytes = try a.dupe(u8, try g.encode(a));
    for (0..bytes.len) |n| try testing.expectError(error.InvalidRecord, Graph.restore(a, bytes[0..n], &g));
    bytes[bytes.len - 4] = 1;
    try testing.expectError(error.InvalidRecord, Graph.restore(a, bytes, &g));
}
