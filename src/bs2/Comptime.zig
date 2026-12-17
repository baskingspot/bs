//! One declaration's explicit comptime calls share an analysis budget. Each
//! invocation owns a temporary graph and virtual memory. Only the scalar
//! result and ordered namespace visits escape into the caller.

const std = @import("std");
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
depth: usize = 0,
remaining: usize = 1024,
quota: u32 = 1000,
branches_left: u32 = 1000,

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
    while (graph.defs.items.len <= graph.work.count()) {
        if (ctx.remaining == 0) return error.BudgetExceeded;
        ctx.remaining -= 1;
        const index = graph.defs.items.len;
        const decl = if (index == 0) parent.caller else graph.work.values()[index - 1];
        var sema = Sema.init(a, a, parent.files, decl, ctx);
        const body = (if (index == 0) sema.wrapComptime(parent, root, &ty) else sema.analyze()) catch |err| {
            // Locations and diagnostic names borrow the revision's source.
            parent.diagnostic = sema.diagnostic;
            if (sema.reason) |reason| {
                parent.reason = reason;
                parent.location = sema.location;
                parent.error_file = sema.error_file orelse sema.file;
            }
            return err;
        };
        try graph.add(&sema, body);
    }
    const program: ir.Program = .{ .functions = graph.defs.items };
    // Forward-only call edges cannot nest deeper than the definition count.
    const frames = try a.alloc(ir.Frame, if (graph.has_back_edge) 1024 else graph.defs.items.len);
    const scratch = try a.alloc(u64, @min(65536, frames.len * graph.largest));
    const bits = try program.execute(0, &.{}, frames, scratch, .{ .blocks = 8192, .branches_left = &ctx.branches_left }, &graph.mem);
    try parent.evaluations.append(parent.arena, .{
        .order = parent.next_order,
        .reached = try parent.arena.dupe(usize, graph.reached.items),
    });
    parent.next_order += 1;
    return .{ .ty = ty, .bits = bits };
}

const Graph = struct {
    arena: Allocator,
    // Definition zero is the wrapper. Reserve a callee's index before
    // analyzing it so recursive calls resolve to that same definition.
    work: std.array_hash_map.String(Files.Decl) = .empty,
    defs: std.ArrayList(ir.Program.Definition) = .empty,
    largest: usize = 0,
    has_back_edge: bool = false,
    mem: memory.Memory = .init(&.{}),
    targets: std.ArrayList([]const usize) = .empty,
    reached: std.ArrayList(usize) = .empty,

    fn add(g: *Graph, sema: *Sema, body: ir.Function) !void {
        const a = g.arena;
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
                std.debug.assert(kind == .call);
                if (decl.decl.linkage == .@"extern") return error.ComptimeExtern;
                const slot = try g.work.getOrPut(a, decl.symbol);
                if (!slot.found_existing) slot.value_ptr.* = decl;
                if (slot.index + 1 <= g.defs.items.len) g.has_back_edge = true;
                try calls.append(a, .{ .site = @intCast(i), .function = @intCast(slot.index + 1) });
            } else {
                std.debug.assert(v.kind.data == cursor);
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
        std.debug.assert(cursor == sema.bindings.items.len);
        g.largest = @max(g.largest, body.values.len);
        try g.defs.append(a, .{ .body = body, .calls = calls.items, .data = data });
    }
};
