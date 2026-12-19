//! What a callee may retain, given the final contents of its arguments.
//! The plan names slots in the caller's record list and owns no bindings.

const std = @import("std");
const print = std.debug.print;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const ir = @import("ir");

// Ordinary tables use their 32-bit IR base. The caller proves the two
// parameter families separately from those bases.
pub const Table = enum(u64) { parameters = 1 << 32, shared = (1 << 32) + 1, _ };

/// All views and control-flow paths contribute writes. Once descriptors
/// can escape, even a later loop iteration must respect the same source.
pub const ScratchTable = union(enum) {
    fresh,
    single: Table,
    mixed,
    published: Table,

    pub fn write(t: *ScratchTable, source: ?Table) error{UnsupportedBody}!void {
        switch (t.*) {
            .fresh => t.* = if (source) |table| .{ .single = table } else .mixed,
            .single => |table| if (source != table) {
                t.* = .mixed;
            },
            .mixed => {},
            .published => |table| if (source != table) return error.UnsupportedBody,
        }
    }

    // A generic helper may copy in either direction, including the first
    // write. A failed proof leaves the arguments unshared.
    pub fn share(t: *ScratchTable, source: Table) bool {
        switch (t.*) {
            .fresh => {},
            .mixed => return false,
            .single, .published => |table| if (table != source) return false,
        }
        t.* = .{ .published = source };
        return true;
    }

    pub fn copyBack(t: *ScratchTable, dst: Table) error{UnsupportedBody}!void {
        if (t.* == .fresh or !t.share(dst)) return error.UnsupportedBody;
    }
};

pub const LocalArguments = struct {
    data: bool,
    table: bool,
    writable_table: bool,

    pub const empty: LocalArguments = .{ .data = false, .table = false, .writable_table = false };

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
    check_table: bool,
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
    var p: Plan = .{
        .mark = .empty,
        .local = sources != 0 or local.table,
        .owns_context = false,
        .check_table = local.writable_table and sources != 0,
    };
    if (p.local) for (records, 0..) |arg, i| {
        // A lone erased context cannot introduce a new borrow of itself.
        const other = local.table or sources > @intFromBool(arg.local);
        if (arg.ty) |ty| {
            if (ty.hasBorrow(.writable_context) and (other or ty.hasBorrow(.slice))) return error.UnsupportedBody;
            // Owning the receiver does not imply owning the backing table.
            // Even one argument can supply both the table and local bytes.
            if (sources != 0 and ty.hasBorrow(.writable_table) and !arg.owns_table and
                (sources > @intFromBool(arg.local) or !ty.onlyTable())) p.check_table = true;
            // The children may outlive the temporary table. Even a read-only
            // table field can retain the table itself.
            // A caller-owned integer field can save either address.
            if (arg.writable and ((sources != 0 and ty.hasBorrow(.descriptor)) or
                (local.table and ty.hasBorrow(.table)) or
                (!arg.owned and ty.hasBorrow(.address_word))))
            {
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

const Action = union(enum) {
    write: ?Table,
    share: Table,
    copy_back: Table,

    // Compare against every accepted action, without summarizing the history.
    fn allowed(next: Action, history: []const Action) bool {
        switch (next) {
            .write => |source| for (history) |past| switch (past) {
                .write => {},
                .share, .copy_back => |dst| if (source != dst) return false,
            },
            .share, .copy_back => |dst| {
                if (next == .copy_back and history.len == 0) return false;
                for (history) |past| switch (past) {
                    .write => |source| if (source != dst) return false,
                    .share, .copy_back => |other| if (other != dst) return false,
                };
            },
        }
        return true;
    }
};

test "scratch publication agrees with all four-action histories" {
    const actions = [_]Action{
        .{ .write = .parameters }, .{ .write = .shared }, .{ .write = null },
        .{ .share = .parameters }, .{ .share = .shared }, .{ .copy_back = .parameters },
        .{ .copy_back = .shared },
    };
    for (0..std.math.pow(usize, actions.len, 4)) |code| {
        var remaining = code;
        var t: ScratchTable = .fresh;
        var history: [4]Action = undefined;
        var len: usize = 0;
        for (0..history.len) |_| {
            const next = actions[remaining % actions.len];
            remaining /= actions.len;
            errdefer print("history {any}, next {any}\n", .{ history[0..len], next });
            const before = t;
            const allowed = next.allowed(history[0..len]);
            switch (next) {
                .share => |source| try testing.expectEqual(allowed, t.share(source)),
                .write, .copy_back => {
                    const result = if (next == .write) t.write(next.write) else t.copyBack(next.copy_back);
                    if (allowed) try result else try testing.expectError(error.UnsupportedBody, result);
                },
            }
            if (!allowed) {
                try testing.expectEqualDeep(before, t);
                continue;
            }
            history[len] = next;
            len += 1;
        }
    }
}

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
    address_word,
    descriptor,
    table,
    table_with_slice,
    tagged_slice,
    const_handle,
    handle,
    handle_with_slice,

    pub fn onlyTable(self: Shape) bool {
        return self == .table;
    }

    pub fn hasBorrow(self: Shape, access: enum { descriptor, address_word, slice, context, writable_context, table, writable_table }) bool {
        return switch (access) {
            .address_word => self == .address_word,
            .descriptor => self == .descriptor or self == .table or self == .table_with_slice,
            .table, .writable_table => self == .table or self == .table_with_slice,
            .slice => self == .descriptor or self == .table or self == .table_with_slice or self == .tagged_slice or self == .handle_with_slice,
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
    owns_table: bool = false,
    local: bool = false,
    local_address: bool = false,
};

const Sequence = enum { external, writable_table, bytes, temporary_table, named_table, projection, local_child };

fn transfer(expected: *Plan, records: []const Argument, source: ?usize, kind: enum { data, table }) !void {
    expected.local = true;
    for (records, 0..) |dest, i| {
        if (dest.ty == null) {
            if (dest.writable and source != i) return error.UnsupportedBody;
            continue;
        }
        switch (dest.ty.?) {
            .scalar, .const_handle, .tagged_slice => {},
            .address_word => if (dest.writable and !dest.owned) expected.mark.set(i),
            .handle => if (source != i) return error.UnsupportedBody,
            .handle_with_slice => return error.UnsupportedBody,
            .descriptor, .table, .table_with_slice => {
                if (kind == .data and !dest.owns_table and (dest.ty == .table_with_slice or (dest.ty == .table and source != i))) expected.check_table = true;
                if (dest.writable and (kind == .data or dest.ty != .descriptor)) expected.mark.set(i);
            },
        }
    }
}

// Try each possible transfer separately, without counting local sources.
// The table itself fits an erased target but not an integer slice field.
fn model(records: []const Argument, sequences: []const Sequence, result: ?Shape) !Plan {
    var expected: Plan = .{ .mark = .empty, .local = false, .owns_context = false, .check_table = false };
    for (sequences) |seq| switch (seq) {
        .external => {},
        .writable_table => {
            for (records) |src| if (src.local) {
                expected.check_table = true;
            };
            for (sequences) |src| switch (src) {
                .bytes, .local_child, .named_table, .projection => expected.check_table = true,
                else => {},
            };
        },
        .temporary_table => try transfer(&expected, records, null, .table),
        .bytes, .local_child, .named_table, .projection => try transfer(&expected, records, null, .data),
    };
    for (records, 0..) |src, j| {
        if (src.local_address) switch (result orelse .scalar) {
            .handle, .const_handle, .handle_with_slice => {
                expected.local = true;
                if (result == .handle and records.len == 1 and src.owned and src.writable) switch (src.ty.?) {
                    .scalar, .address_word, .descriptor, .table, .table_with_slice, .tagged_slice => expected.owns_context = true,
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
        .writable_table => local.writable_table = true,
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
    const shapes = [_]?Shape{ null, .scalar, .address_word, .descriptor, .table, .table_with_slice, .tagged_slice, .const_handle, .handle, .handle_with_slice };
    const inputs = [_][]const Sequence{
        &.{},
        &.{.external},
        &.{.writable_table},
        &.{ .writable_table, .bytes },
        &.{ .temporary_table, .writable_table },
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
        for (flags) |address| for (flags) |owned| for (flags) |owns_table| {
            var single = a;
            single.owns_table = owns_table;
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
