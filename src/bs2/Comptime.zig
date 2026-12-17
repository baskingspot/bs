//! One declaration's explicit comptime calls share an analysis budget. Each
//! invocation owns a temporary graph and virtual memory. Only the scalar
//! result and ordered namespace visits escape into the caller.

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

const Inst = @import("frontend").Zir.Inst;
const ir = @import("ir");
const memory = @import("memory");

const constant_data = @import("constant_data.zig");
const Files = @import("Files.zig");
const Program = @import("Program.zig");
const Sema = @import("Sema.zig");

const Comptime = @This();
pub const Value = struct { ty: Program.Result, bits: u64 };

gpa: Allocator,
depth: usize,
remaining: usize,
quota: u32,
branches_left: u32,

pub fn init(gpa: Allocator) Comptime {
    const quota = 1000;
    return .{ .gpa = gpa, .depth = 0, .remaining = 1024, .quota = quota, .branches_left = quota };
}

pub fn raiseQuota(ctx: *Comptime, requested: u32) void {
    if (requested <= ctx.quota) return;
    ctx.branches_left += requested - ctx.quota;
    ctx.quota = requested;
}

pub fn evaluate(ctx: *Comptime, parent: *Sema, root: Inst.Index) anyerror!Value {
    // Nested explicit expressions recurse through Sema. Ordinary recursion
    // uses the interpreter's bounded frame stack instead of the host stack.
    if (ctx.depth == 8) return error.DepthExceeded;
    ctx.depth += 1;
    defer ctx.depth -= 1;
    var arena = std.heap.ArenaAllocator.init(ctx.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var graph: Graph = .{ .arena = a };
    var ty: Program.Result = undefined;
    const wrapper = try graph.lower(parent, parent.caller, .{ .root = root, .ty = &ty });
    const frames = try a.alloc(ir.Frame, 4);
    const scratch = try a.alloc(u64, @min(65536, @max(64, wrapper.body.values.len + ir.max_arguments)));
    var machine = try ir.Machine.init(0, wrapper.body, wrapper.data, &.{}, frames, scratch, .{ .blocks = 8192, .branches_left = &ctx.branches_left }, &graph.mem);
    const bits = while (true) switch (try machine.step()) {
        .done => |value| break value,
        .call => |call| {
            const caller = if (call.caller == 0) wrapper else graph.work.values()[call.caller - 1].definition.?;
            const id = try caller.target(call.site);
            const entry = graph.work.values()[id - 1];
            const def = entry.definition orelse blk: {
                if (entry.decl.decl.linkage == .@"extern") return error.ComptimeExtern;
                const lowered = try graph.lower(parent, entry.decl, null);
                // Lowering may have interned more callees and moved the table.
                graph.work.values()[id - 1].definition = lowered;
                break :blk lowered;
            };
            // Keep room for the next suspension's staged arguments. No
            // frame holds a pointer into either workspace across a call.
            if (machine.depth + 1 == machine.frames.len and machine.frames.len < 1024)
                machine.frames = try a.realloc(machine.frames, machine.frames.len * 2);
            const needed = @min(65536, machine.used + def.body.values.len + ir.max_arguments);
            if (needed > machine.scratch.len)
                machine.scratch = try a.realloc(machine.scratch, @min(65536, @max(needed, machine.scratch.len * 2)));
            try machine.enter(id, def.body, def.data);
        },
    };
    try parent.evaluations.append(parent.arena, .{
        .order = parent.next_order,
        .reached = try parent.arena.dupe(usize, graph.reached.items),
    });
    parent.next_order += 1;
    return .{ .ty = ty, .bits = bits };
}

const Graph = struct {
    arena: Allocator,
    // Zero is the wrapper. Bind signatures now, demand bodies on entry.
    work: std.array_hash_map.String(struct { decl: Files.Decl, definition: ?ir.Program.Definition }) = .empty,
    mem: memory.Memory = .init(&.{}),
    targets: std.ArrayList([]const usize) = .empty,
    reached: std.ArrayList(usize) = .empty,

    fn lower(g: *Graph, parent: *Sema, owner: Files.Decl, wrapper: ?struct { root: Inst.Index, ty: *Program.Result }) !ir.Program.Definition {
        const a = g.arena;
        const ctx = parent.evaluation;
        if (ctx.remaining == 0) return error.BudgetExceeded;
        ctx.remaining -= 1;
        var sema = Sema.init(a, a, parent.files, owner, ctx);
        const body = (if (wrapper) |w| sema.wrapComptime(parent, w.root, w.ty) else sema.analyze()) catch |err| {
            // Locations and diagnostic names borrow the revision's source.
            parent.diagnostic = sema.diagnostic;
            if (sema.reason) |reason| {
                parent.reason = reason;
                parent.location = sema.location;
                parent.error_file = sema.error_file orelse sema.file;
            }
            return err;
        };
        try sema.orderedTargets(&g.targets);
        for (g.targets.items) |path| try g.reached.appendSlice(a, path);
        var calls: std.ArrayList(ir.Program.Target) = .empty;
        var data: []u64 = &.{};
        var cursor: usize = 0;
        for (body.values, 0..) |v, i| {
            if ((v.kind == .alloc or v.kind == .data) and g.mem.cells.len == 0)
                g.mem = .init(try a.alloc(memory.Cell, 65536));
            if (v.kind != .data and v.kind != .call) continue;
            const binding = sema.bindings.items[cursor];
            const decl = binding.decl;
            const kind = binding.dependency.kind;
            if (v.kind == .call) {
                assert(kind == .call);
                const slot = try g.work.getOrPut(a, decl.symbol);
                if (!slot.found_existing) slot.value_ptr.* = .{ .decl = decl, .definition = null };
                try calls.append(a, .{ .site = @intCast(i), .function = @intCast(slot.index + 1) });
            } else {
                assert(v.kind.data == cursor);
                if (data.len == 0) data = try a.alloc(u64, sema.bindings.items.len);
                data[cursor] = switch (kind) {
                    .call => unreachable,
                    .data => |array| blk: {
                        const input = try constant_data.encode(a, a, &decl.file.program, decl.symbol, array);
                        break :blk try g.mem.input(input.bytes, input.alignment);
                    },
                    .string => |bytes| blk: {
                        const terminated = try a.dupeSentinel(u8, bytes, 0);
                        break :blk try g.mem.input(terminated[0 .. bytes.len + 1], 1);
                    },
                };
            }
            cursor += 1;
        }
        assert(cursor == sema.bindings.items.len);
        return .{ .body = body, .calls = calls.items, .data = data };
    }
};
