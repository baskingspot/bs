//! One declaration's comptime calls share an analysis budget. Each invocation
//! owns a temporary graph and virtual memory. Only values, ordered namespace
//! visits and queried declarations escape into the caller.

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

const Diagnostic = @import("diagnostic").Diagnostic;
const Inst = @import("frontend").Zir.Inst;
const ir = @import("ir");
const memory = @import("memory");
const Int = @import("types").Int;
const Literal = Int.Literal;

const constant_data = @import("constant_data.zig");
const Files = @import("Files.zig");
const Program = @import("Program.zig");
const Sema = @import("Sema.zig");

const Comptime = @This();
pub const max_values = 65536;

// Folded literals can exceed a machine word. Only the wrapper's status
// travels through the interpreter in that case.
pub const OptionalInt = struct { ty: Int, bits: ?u64 };
pub const Result = union(enum) { word: Program.Result, literal: Literal, float_literal: f128, optional_literal: ?Literal, optional_int: OptionalInt, type_value: Program.TypeValue, array: struct { lane: Int, bytes: []u8 } };
pub const Value = struct { result: Result, bits: u64 };

gpa: Allocator,
scratch: Allocator,
symbols: Allocator,
queries: std.ArrayList(Files.Decl),
depth: usize,
remaining: usize,
quota: u32,
branches_left: u32,

pub fn init(gpa: Allocator, scratch: Allocator, symbols: Allocator) Comptime {
    const quota = 1000;
    return .{
        .gpa = gpa,
        .scratch = scratch,
        .symbols = symbols,
        .queries = .empty,
        .depth = 0,
        .remaining = 1024,
        .quota = quota,
        .branches_left = quota,
    };
}

pub fn raiseQuota(ctx: *Comptime, requested: u32) void {
    if (requested <= ctx.quota) return;
    ctx.branches_left += requested - ctx.quota;
    ctx.quota = requested;
}

pub const RecordOutput = struct {
    ty: *const Program.Record,
    words: std.ArrayList(struct { offset: u32, width: ir.Width, bits: u64 }),

    // Extract initialized words only, never padding or virtual addresses.
    fn read(out: *RecordOutput, arena: Allocator, mem: *const memory.Memory, address: u64) !void {
        for (out.ty.fields) |field| {
            if (field.ty == .void_value) continue;
            const width = if (field.ty == .array) field.ty.array.elem.storage() else try field.ty.storage();
            const count = if (field.ty == .array) field.ty.array.len else 1;
            if (count > max_values / 2 -| out.words.items.len) return error.NoSpaceLeft;
            const size = @backingInt(width) / 8;
            for (0..count) |j| {
                const offset = field.offset + @as(u32, @intCast(j)) * size;
                try out.words.append(arena, .{ .offset = offset, .width = width, .bits = try mem.load(address + offset, size) });
            }
            if (field.ty == .optional and field.ty.optional.bits() == 64)
                try out.words.append(arena, .{ .offset = field.offset + 8, .width = .byte, .bits = try mem.load(address + field.offset + 8, 1) });
        }
    }
};

pub fn evaluate(ctx: *Comptime, parent: *Sema, owner: Files.Decl, root: Inst.Index, output: ?*RecordOutput) anyerror!Value {
    // Nested explicit expressions recurse through Sema. Ordinary recursion
    // uses the interpreter's bounded frame stack instead of the host stack.
    if (ctx.depth == 8) return error.DepthExceeded;
    ctx.depth += 1;
    defer ctx.depth -= 1;
    var arena = std.heap.ArenaAllocator.init(ctx.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var graph: Graph = .{ .arena = a };
    var ty: Result = undefined;
    const wrapper = if (output) |out|
        try graph.lower(parent, owner, .{ .record = .{ .root = root, .ty = out.ty } })
    else
        try graph.lower(parent, owner, .{ .wrapper = .{ .root = root, .ty = &ty } });
    const frames = try a.alloc(ir.Frame, 4);
    const scratch = try a.alloc(u64, @min(max_values, @max(64, wrapper.body.values.len + ir.max_arguments)));
    var machine = try ir.Machine.init(0, wrapper.body, wrapper.data, &.{}, frames, scratch, .{ .blocks = 8192, .branches_left = &ctx.branches_left }, &graph.mem);
    const bits = while (true) switch (machine.step() catch |err| {
        if (err == error.ReachedUnreachable) {
            const frame = machine.frames[machine.depth - 1];
            if (graph.failures.get(&frame.body.blocks[frame.block])) |d| {
                parent.diagnostic = d;
                return error.ComptimeError;
            }
        }
        return err;
    }) {
        .done => |value| break value,
        .call => |call| {
            if (call.target != null) return error.UnsupportedExpression;
            const caller = if (call.caller == 0) wrapper else graph.instances.values()[call.caller - 1];
            const target = try caller.target(call.site);
            const decl = graph.decls.values()[target];
            if (decl.decl.linkage == .@"extern") return error.ComptimeExtern;
            var key: Graph.Key = .{ .target = target, .words = @splat(0) };
            @memcpy(key.words[0..call.arguments.len], call.arguments);
            const slot = try graph.instances.getOrPut(a, key);
            if (!slot.found_existing) slot.value_ptr.* = try graph.lower(parent, decl, .{ .arguments = call.arguments });
            const def = slot.value_ptr.*;
            // Keep room for the next suspension's staged arguments. No
            // frame holds a pointer into either workspace across a call.
            if (machine.depth + 1 == machine.frames.len and machine.frames.len < 1024)
                machine.frames = try a.realloc(machine.frames, machine.frames.len * 2);
            const needed = @min(max_values, machine.used + def.body.values.len + ir.max_arguments);
            if (needed > machine.scratch.len)
                machine.scratch = try a.realloc(machine.scratch, @min(max_values, @max(needed, machine.scratch.len * 2)));
            try machine.enter(@intCast(slot.index + 1), def.body, def.data);
        },
    };
    // Even an empty evaluation prevents replay without re-evaluating it.
    try parent.visit(try parent.arena.dupe(Files.Namespace, graph.reached.items));
    if (output) |out| {
        try out.read(parent.arena, &graph.mem, bits);
        return .{ .result = .{ .word = .plain_void }, .bits = 0 };
    }
    if (ty == .array) {
        for (ty.array.bytes, 0..) |*byte, i| byte.* = @intCast(try graph.mem.load(bits + i, 1));
        return .{ .result = ty, .bits = 0 };
    }
    return .{ .result = ty, .bits = bits };
}

const Graph = struct {
    // Each interned signature fixes the number and widths of the words.
    // Cache only IR. The machine executes every call with fresh locals.
    const Key = struct { target: ir.Ref, words: [ir.max_arguments]u64 };
    const Input = union(enum) {
        wrapper: struct { root: Inst.Index, ty: *Result },
        record: struct { root: Inst.Index, ty: *const Program.Record },
        arguments: []const u64,
    };

    arena: Allocator,
    decls: std.array_hash_map.String(Files.Decl) = .empty,
    instances: std.array_hash_map.Auto(Key, ir.Program.Definition) = .empty,
    failures: std.AutoHashMapUnmanaged(*const ir.Block, Diagnostic) = .empty,
    mem: memory.Memory = .init(&.{}),
    errors: std.array_hash_map.String(u64) = .empty,
    targets: std.ArrayList(Sema.Target) = .empty,
    reached: std.ArrayList(Files.Namespace) = .empty,

    fn lower(g: *Graph, parent: *Sema, owner: Files.Decl, request: Input) !ir.Program.Definition {
        const a = g.arena;
        const ctx = parent.evaluation;
        if (ctx.remaining == 0) return error.BudgetExceeded;
        ctx.remaining -= 1;
        var sema = Sema.init(a, a, parent.files, owner, ctx);
        const body = (switch (request) {
            .wrapper => |w| sema.wrapComptime(parent, w.root, w.ty),
            .record => |r| sema.wrapRecord(r.root, r.ty),
            .arguments => |words| sema.analyze(words),
        }) catch |err| {
            // Locations and diagnostic names borrow the revision's source.
            parent.diagnostic = sema.diagnostic;
            parent.failed_decl = sema.failedDeclaration();
            parent.failed_expr = sema.failed_expr;
            parent.failed_stmt = sema.failed_stmt;
            if (sema.reason) |reason| {
                parent.reason = reason;
                parent.location = sema.location;
                parent.error_file = sema.error_file orelse sema.file;
            }
            return err;
        };
        // Block addresses are stable once lowering finishes, through evaluation.
        for (sema.failures.items) |failure| try g.failures.put(a, &body.blocks[failure.block], failure.diagnostic);
        try sema.orderedTargets(&g.targets);
        for (g.targets.items) |target| try g.reached.appendSlice(a, target);
        // @TypeOf demands the callee's body without executing a call. Its
        // instance and generated name must outlive this temporary graph.
        for (sema.queries.items) |binding| {
            if (binding.dependency.kind != .call or binding.decl.decl.linkage == .@"extern") continue;
            var decl = binding.decl;
            decl.symbol = try ctx.symbols.dupe(u8, decl.symbol);
            decl.instance = try Program.Argument.clone(ctx.symbols, decl.instance);
            try ctx.queries.append(ctx.scratch, decl);
        }
        var calls: std.ArrayList(ir.Program.Target) = .empty;
        var data: []u64 = &.{};
        var cursor: usize = 0;
        for (body.values, 0..) |v, i| {
            if ((v.kind == .alloc or v.kind == .data) and g.mem.cells.len == 0)
                g.mem = .init(try a.alloc(memory.Cell, 65536));
            if (v.kind != .data and v.kind != .call) continue;
            if (v.kind == .call and v.kind.call.target != null) continue;
            const binding = sema.bindings.items[cursor];
            const decl = binding.decl;
            const kind = binding.dependency.kind;
            if (v.kind == .call) {
                assert(kind == .call);
                const slot = try g.decls.getOrPut(a, decl.symbol);
                if (!slot.found_existing) slot.value_ptr.* = decl;
                try calls.append(a, .{ .site = @intCast(i), .function = @intCast(slot.index) });
            } else {
                assert(v.kind.data == cursor);
                if (data.len == 0) data = try a.alloc(u64, sema.bindings.items.len);
                data[cursor] = switch (kind) {
                    .call, .global => unreachable,
                    .literal_record => |literal| try g.mem.input(literal.bytes, literal.alignment),
                    .error_name => |name| blk: {
                        const slot = try g.errors.getOrPut(a, name);
                        if (!slot.found_existing) slot.value_ptr.* = try g.mem.input(&.{0}, 1);
                        break :blk slot.value_ptr.*;
                    },
                    .data => |array| blk: {
                        const input = try constant_data.encode(a, a, &decl.file.program, decl.symbol, .rodata, array);
                        break :blk try g.mem.input(input.bytes, input.alignment);
                    },
                    .string => |str| blk: {
                        const terminated = try str.terminated(a);
                        break :blk try g.mem.input(terminated[0 .. terminated.len + 1], 1);
                    },
                };
            }
            cursor += 1;
        }
        assert(cursor == sema.bindings.items.len);
        return .{ .body = body, .calls = calls.items, .data = data };
    }
};
