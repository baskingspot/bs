//! A two-word handle can travel in the prefix of a private aggregate.
//! Its embedded receiver has a second, static method table. Follow both
//! receivers, including recovery of the enclosing record from its field.

const std = @import("std");

const ir = @import("ir");

const bindingIndex = @import("root.zig").bindingIndex;

const PrivateCopy = @This();
const Allocator = std.mem.Allocator;

pub const Role = union(enum) {
    // The caller supplies fresh storage to this binding. The constructor
    // supplies the binding for the embedded receiver's method table.
    caller: u32,
    constructor: u32,
    owner,
    child,
};
pub const Edge = union(enum) { owner: u32, child: u32, method: u32, callback: u32 };
role: Role,
edges: []const Edge,

const Tag = union(enum) {
    plain,
    address: u32,
    context,
    table,
    methods,
    callback: u32,
    method: u32,
};

fn clear(tags: []const Tag, args: []const ir.Ref) bool {
    for (args) |arg| if (tags[arg] != .plain) return false;
    return true;
}

// The only entry to the private graph is a call with an unaliased hidden
// result. A fallible aggregate call returns status, not another address.
pub fn caller(f: ir.Function, bindings: anytype) ?Role {
    for (bindings, 0..) |*binding, i| {
        const site = binding.call_ref orelse continue;
        const k = f.values[site].kind;
        if (k != .call or k.call.target != null or k.call.len < 2) continue;
        const args = f.arguments[k.call.start..][0..k.call.len];
        const dst = args[args.len - 1];
        if (args[0] != 0 or dst + 1 != site or f.values[dst].kind != .alloc) continue;
        if (f.values[dst].kind.alloc.size < 24) continue;
        if (binding.dependency.kind != .call or binding.dependency.kind.call.result != .error_record) continue;
        return .{ .caller = @intCast(i) };
    }
    return null;
}

pub fn analyze(scratch: Allocator, a: Allocator, f: ir.Function, bindings: anytype, role: Role) !?PrivateCopy {
    const tags = try scratch.alloc(Tag, f.values.len);
    defer scratch.free(tags);
    @memset(tags, .plain);
    var edges: std.ArrayList(Edge) = .empty;
    defer edges.deinit(scratch);
    var table: ?u32 = null;
    switch (role) {
        .constructor => |output| {
            tags[0] = .{ .address = 0 };
            tags[output] = .{ .address = 0 };
        },
        .caller => |binding| tags[bindings[binding].call_ref.? - 1] = .{ .address = 0 },
        .owner => tags[0] = .{ .address = 0 },
        .child => tags[0] = .{ .address = 16 },
    }
    for (f.values, 0..) |v, i| switch (v.kind) {
        .parameter, .constant, .data, .alloc, .loop_param, .merge, .return_address, .trace_save => {},
        .binary => |op| {
            if (tags[op.rhs] != .plain) return null;
            const lhs = tags[op.lhs];
            if (lhs == .plain) continue;
            const rhs = f.values[op.rhs].kind;
            if (lhs != .address or rhs != .constant or rhs.constant > std.math.maxInt(u32) or v.width != .qword) return null;
            const delta: u32 = @intCast(rhs.constant);
            tags[i] = .{ .address = switch (op.op) {
                .add => std.math.add(u32, lhs.address, delta) catch return null,
                .sub_wrap => std.math.sub(u32, lhs.address, delta) catch return null,
                else => return null,
            } };
        },
        .load => |l| {
            const base = tags[l.ptr];
            if (base == .plain) continue;
            if (base == .address and @as(u64, base.address) + l.offset >= 24) continue;
            if (v.width != .qword) return null;
            tags[i] = switch (base) {
                .address => |off| switch (@as(u64, off) + l.offset) {
                    0 => .context,
                    8 => .table,
                    16 => .methods,
                    else => return null,
                },
                .table => .{ .callback = l.offset },
                .methods => .{ .method = l.offset },
                else => return null,
            };
        },
        .store => |st| {
            const value = tags[st.value];
            // Record copies start with a load and store of the context
            // immediately after allocation. No earlier alias can exist.
            if (value == .context and st.offset == 0 and f.values[st.ptr].kind == .alloc and
                st.ptr + 2 == i and st.value + 1 == i and f.values[st.value].kind == .load)
                tags[st.ptr] = .{ .address = 0 };
            const base = tags[st.ptr];
            if (base == .plain and value == .plain) continue;
            if (base == .address and @as(u64, base.address) + st.offset >= 24 and value == .plain) continue;
            if (base != .address or v.width != .qword) return null;
            switch (@as(u64, base.address) + st.offset) {
                0 => if (value != .context) return null,
                8 => if (value != .table) return null,
                16 => {
                    if (role == .constructor) {
                        const src = f.values[st.value].kind;
                        if (st.ptr != role.constructor or table != null or src != .data) return null;
                        table = src.data;
                    } else if (value != .methods) return null;
                },
                else => return null,
            }
            tags[i] = value;
        },
        .call => |c| {
            if (c.variadic or c.abi.extended_result != null) return null;
            const args = f.arguments[c.start..][0..c.len];
            if (role == .caller and bindings[role.caller].call_ref.? == i) {
                if (!clear(tags, args[0 .. args.len - 1])) return null;
                continue;
            }
            const target = if (c.target) |ref| tags[ref] else .plain;
            if (target == .plain and clear(tags, args)) continue;
            if (args.len == 0 or !clear(tags, args[1..])) return null;
            const receiver = tags[args[0]];
            const edge: Edge = switch (target) {
                .callback => |off| if (receiver == .context) .{ .callback = off } else return null,
                .method => |off| if (receiver == .address and receiver.address == 16) .{ .method = off } else return null,
                .plain => blk: {
                    if (c.target != null or receiver != .address or role == .constructor) return null;
                    const binding = bindingIndex(bindings, @intCast(i)) orelse return null;
                    break :blk switch (receiver.address) {
                        0 => .{ .owner = binding },
                        16 => .{ .child = binding },
                        else => return null,
                    };
                },
                else => return null,
            };
            try edges.append(scratch, edge);
        },
        .poison => |p| {
            if (tags[p.bytes] != .plain) return null;
            if (tags[p.dst] == .plain) continue;
            // Destruction can invalidate the prefix, not replace part of
            // a known table pointer and keep using the result.
            const size = f.values[p.bytes].kind;
            if (role != .owner or p.dst != 0 or size != .constant or size.constant < 24) return null;
            tags[i] = tags[p.dst];
        },
        .bounds => |b| if (tags[b.index] != .plain or tags[b.len] != .plain) return null,
        .shift => |s| if (tags[s.operand] != .plain or tags[s.count] != .plain) return null,
        .narrow => |n| if (tags[n.operand] != .plain) return null,
        .widen, .trace_push, .trace_restore => |r| if (tags[r] != .plain) return null,
        else => return null,
    };
    // No private word may lose its identity through a join or loop.
    for (f.blocks) |block| switch (block.exit) {
        .ret => |r| if (tags[r] != .plain) return null,
        .branch => |b| if (tags[b.lhs] != .plain or tags[b.rhs] != .plain) return null,
        .jump => |j| {
            if (j.len == 1) {
                if (tags[j.value] != .plain) return null;
            } else if (!clear(tags, f.arguments[j.value..][0..j.len])) return null;
        },
        .enter, .repeat => |t| if (!clear(tags, f.arguments[t.start..][0..t.len])) return null,
        .trap => {},
    };
    return .{
        .role = if (role == .constructor) .{ .constructor = table orelse return null } else role,
        .edges = try a.dupe(Edge, edges.items),
    };
}
