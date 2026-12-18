//! What a callee may retain, given the final contents of its arguments.
//! The plan names slots in the caller's record list and owns no bindings.

const std = @import("std");
const print = std.debug.print;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const ir = @import("ir");

pub const LocalArguments = struct {
    data: bool,
    table: bool,

    pub const empty: LocalArguments = .{ .data = false, .table = false };

    pub fn include(self: *LocalArguments, seq: struct {
        local: bool,
        nonlocal_children: bool = false,
        named: bool = false,
        initializer: bool = false,
    }) void {
        if (!seq.local) return;
        // Only a fresh unnamed table still has its initial children.
        if (seq.nonlocal_children and !seq.named and seq.initializer) self.table = true else self.data = true;
    }
};

pub const Plan = struct {
    mark: std.bit_set.Static(ir.max_arguments),
    local: bool,
    owns_context: bool,
};

/// At most ir.max_arguments records. Query types lazily: calls without
/// local sources need no field walk. A missing type is an erased pointer.
pub fn plan(records: anytype, local: LocalArguments, result: anytype) !Plan {
    var sources: usize = @intFromBool(local.data);
    var address = false;
    for (records) |arg| {
        sources += @intFromBool(arg.local);
        address = address or arg.local_address;
    }
    var p: Plan = .{ .mark = .empty, .local = sources != 0 or local.table, .owns_context = false };
    if (p.local) for (records, 0..) |arg, i| {
        // A lone erased context cannot introduce a new borrow of itself.
        const other = local.table or sources > @intFromBool(arg.local);
        if (arg.ty) |ty| {
            if (ty.hasBorrow(.writable_context) and (other or ty.hasBorrow(.slice))) return error.UnsupportedBody;
            // An integer slice field can retain a child, never the table.
            if (sources != 0 and arg.writable and ty.hasBorrow(.descriptor)) {
                if (arg.base == null) return error.UnsupportedBody;
                p.mark.set(i);
            }
        } else if (arg.writable and other) return error.UnsupportedBody;
    };
    if (address and result != null and result.?.hasBorrow(.context)) {
        p.local = true;
        // Only a unique writable owner without another erased source
        // lets later setters follow the returned handle back to its base.
        if (records.len == 1) {
            const arg = records[0];
            p.owns_context = arg.writable and arg.owned and !arg.ty.?.hasBorrow(.context) and
                result.?.hasBorrow(.writable_context) and !result.?.hasBorrow(.slice);
        }
    }
    return p;
}

/// A descriptor store through a borrowed receiver can be reached through
/// several calls, including recursion. Build reverse edges in revision
/// scratch, then visit each caller at most once. Nothing survives reset.
pub const Retention = struct {
    const Node = struct { first: ?usize = null, next: ?usize = null, retains: bool = false };
    const Edge = struct { caller: usize, next: ?usize };

    nodes: []Node,
    edges: std.ArrayList(Edge),
    pending: ?usize,

    pub fn init(scratch: Allocator, count: usize) !Retention {
        const nodes = try scratch.alloc(Node, count);
        @memset(nodes, .{});
        return .{ .nodes = nodes, .edges = .empty, .pending = null };
    }

    pub fn call(g: *Retention, scratch: Allocator, caller: usize, callee: usize) !void {
        const to = &g.nodes[callee];
        try g.edges.append(scratch, .{ .caller = caller, .next = to.first });
        to.first = g.edges.items.len - 1;
    }

    pub fn publish(g: *Retention, i: usize) void {
        const node = &g.nodes[i];
        if (node.retains) return;
        node.retains = true;
        node.next = g.pending;
        g.pending = i;
    }

    pub fn propagate(g: *Retention) void {
        while (g.pending) |i| {
            g.pending = g.nodes[i].next;
            var edge = g.nodes[i].first;
            while (edge) |j| {
                const entry = g.edges.items[j];
                g.publish(entry.caller);
                edge = entry.next;
            }
        }
    }

    pub fn retains(g: Retention, i: usize) bool {
        return g.nodes[i].retains;
    }
};

test "retention follows exactly those paths that reach a descriptor store" {
    // Enumerate every graph on three functions. A simple path needs at
    // most two calls, even if the graph also has cycles and self calls.
    var buf: [1024]u8 = undefined;
    for (0..512) |calls| for (0..8) |writes| {
        var storage = std.heap.FixedBufferAllocator.init(&buf);
        const scratch = storage.allocator();
        var g = try Retention.init(scratch, 3);
        var next: [3]usize = undefined;
        for (0..3) |i| {
            if (writes & (@as(usize, 1) << @intCast(i)) != 0) g.publish(i);
            next[i] = (calls >> @intCast(i * 3)) & 7;
            for (0..3) |j| if (next[i] & (@as(usize, 1) << @intCast(j)) != 0) try g.call(scratch, i, j);
        }
        g.propagate();
        for (0..3) |i| {
            var reached = (@as(usize, 1) << @intCast(i)) | next[i];
            for (0..3) |j| {
                if (next[i] & (@as(usize, 1) << @intCast(j)) != 0) reached |= next[j];
            }
            try testing.expectEqual(reached & writes != 0, g.retains(i));
        }
    };
}

const Shape = enum {
    scalar,
    descriptor,
    tagged_slice,
    const_handle,
    handle,
    handle_with_slice,

    pub fn hasBorrow(self: Shape, access: enum { descriptor, slice, context, writable_context }) bool {
        return switch (access) {
            .descriptor => self == .descriptor,
            .slice => self == .descriptor or self == .tagged_slice or self == .handle_with_slice,
            .context => self == .const_handle or self == .handle or self == .handle_with_slice,
            .writable_context => self == .handle or self == .handle_with_slice,
        };
    }
};

const Argument = struct {
    ty: ?Shape,
    writable: bool = false,
    base: ?usize = null,
    owned: bool = false,
    local: bool = false,
    local_address: bool = false,
};

const Sequence = enum { external, bytes, temporary_table, named_table, projection, local_child };

fn transfer(expected: *Plan, records: []const Argument, source: ?usize, kind: enum { data, table }) !void {
    expected.local = true;
    for (records, 0..) |dest, i| {
        if (dest.ty == null) {
            if (dest.writable and source != i) return error.UnsupportedBody;
            continue;
        }
        switch (dest.ty.?) {
            .scalar, .const_handle, .tagged_slice => {},
            .handle => if (source != i) return error.UnsupportedBody,
            .handle_with_slice => return error.UnsupportedBody,
            .descriptor => if (dest.writable and kind == .data) {
                if (dest.base == null) return error.UnsupportedBody;
                expected.mark.set(i);
            },
        }
    }
}

// Try each possible transfer separately, without counting local sources.
// The table itself fits an erased target but not an integer slice field.
fn model(records: []const Argument, sequences: []const Sequence, result: ?Shape) !Plan {
    var expected: Plan = .{ .mark = .empty, .local = false, .owns_context = false };
    for (sequences) |seq| switch (seq) {
        .external => {},
        .temporary_table => try transfer(&expected, records, null, .table),
        .bytes, .local_child, .named_table, .projection => try transfer(&expected, records, null, .data),
    };
    for (records, 0..) |src, j| {
        if (src.local_address) switch (result orelse .scalar) {
            .handle, .const_handle, .handle_with_slice => {
                expected.local = true;
                if (result == .handle and records.len == 1 and src.owned and src.writable) switch (src.ty.?) {
                    .scalar, .descriptor, .tagged_slice => expected.owns_context = true,
                    else => {},
                };
            },
            else => {},
        };
        if (src.local) try transfer(&expected, records, j, .data);
    }
    return expected;
}

fn check(records: []const Argument, sequences: []const Sequence, result: ?Shape) !void {
    errdefer print("records={any} sequences={any} result={any}\n", .{ records, sequences, result });
    var local: LocalArguments = .empty;
    for (sequences) |seq| switch (seq) {
        .external => local.include(.{ .local = false }),
        .bytes => local.include(.{ .local = true }),
        .temporary_table => local.include(.{ .local = true, .nonlocal_children = true, .initializer = true }),
        .named_table => local.include(.{ .local = true, .nonlocal_children = true, .initializer = true, .named = true }),
        .projection => local.include(.{ .local = true, .nonlocal_children = true }),
        .local_child => local.include(.{ .local = true, .initializer = true }),
    };
    const actual = plan(records, local, result);
    const expected = model(records, sequences, result) catch |err| return testing.expectError(err, actual);
    try testing.expectEqualDeep(expected, try actual);
}

test "call effects match every possible source to destination transfer" {
    const shapes = [_]?Shape{ null, .scalar, .descriptor, .tagged_slice, .const_handle, .handle, .handle_with_slice };
    const inputs = [_][]const Sequence{
        &.{},
        &.{.external},
        &.{.bytes},
        &.{.temporary_table},
        &.{.named_table},
        &.{.projection},
        &.{.local_child},
        &.{ .bytes, .temporary_table },
        &.{ .temporary_table, .bytes },
    };
    const flags = [_]bool{ false, true };
    for (inputs) |seq| try check(&.{}, seq, null);
    for (shapes) |ty| for (flags) |writable| for (flags) |local| {
        var a: Argument = .{ .ty = ty, .writable = writable, .local = local };
        for (inputs) |seq| try check(&.{a}, seq, null);
        if (ty != null) a.base = 0;
        for (flags) |address| for (flags) |owned| {
            var single = a;
            single.local_address = address;
            single.owned = owned and ty != null;
            for (shapes) |result| for (inputs) |seq| try check(&.{single}, seq, result);
        };
        a.local_address = true;
        a.owned = ty != null;
        for (shapes) |other| for (flags) |mutable| for (flags) |borrowed| {
            const b: Argument = .{ .ty = other, .writable = mutable, .base = if (other != null) 1 else null, .local = borrowed };
            for (inputs) |seq| try check(&.{ a, b }, seq, .handle);
        };
    };
}
