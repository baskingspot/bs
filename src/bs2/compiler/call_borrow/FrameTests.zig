//! Inspect the words that survive concrete executions to decide frame privacy.

const std = @import("std");
const print = std.debug.print;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const ir = @import("ir");

const Frame = @import("Frame.zig");
const Callbacks = @import("root.zig").Callbacks;
const Inputs = @import("root.zig").Inputs;

const Place = enum { caller, global, local };
const Edit = struct { field: u1, use: enum { discard, store, return_pointer } };

// Only the root allocates. Inspect the surviving words and the result,
// without tracking any intermediate address relationships.
fn closed(fields: [2]Place, destination: Place, edit: Edit) bool {
    var caller: ?Place = null;
    var global: ?Place = null;
    var local: ?Place = null;
    const out = switch (destination) {
        .caller => &caller,
        .global => &global,
        .local => &local,
    };
    const result: ?Place = switch (edit.use) {
        .discard => null,
        .store => blk: {
            out.* = fields[edit.field];
            break :blk null;
        },
        .return_pointer => fields[edit.field],
    };
    return caller != .local and global != .local and result != .local;
}

fn analyze(a: Allocator, values: []const ir.Value, args: []const ir.Ref, result: ir.Ref) !*const Frame {
    const end: ir.Ref = @intCast(values.len);
    const f: ir.Function = .{
        .values = values,
        .arguments = args,
        .blocks = &.{.{ .end = end, .exit = .{ .ret = result } }},
        .result = .qword,
    };
    try f.validate();
    const Binding = struct { call_ref: ?ir.Ref };
    const bindings: []const Binding = if (args.len == 0) &.{} else &.{.{ .call_ref = end - 1 }};
    return try Frame.analyze(a, a, f, bindings, &.{}) orelse error.MissingFrame;
}

test "copying between two fields takes both from the selected receiver" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The cell can hold either a global or a local receiver. Only the
    // local one contains the stack address. The second argument is global.
    const caller = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .data = 0 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
    }, &.{ 6, 0 }, 7);
    for ([_]ir.Ref{ 0, 1 }) |dest| {
        const helper = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = dest, .offset = 8, .value = 2 } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
        }, &.{}, 4);
        const summaries = try Frame.solve(a, testing.allocator, &.{ .init(helper, &.{}), .init(caller, &.{&.{0}}) });
        try testing.expectEqual(dest == 0, summaries[1].closed());
    }
}

test "joined writes to trailing fields leave earlier links alone" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const helper = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 72, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 64, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
    }, &.{}, 5);
    for ([_]u32{ 56, 64, 72 }) |offset| {
        const f: ir.Function = .{ .values = &.{
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 80, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 1 } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 56, .value = 3 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 1, .offset = offset } } },
        }, .arguments = &.{ 0, 0 }, .blocks = &.{.{ .end = 7, .exit = .{ .ret = 6 } }}, .result = .qword };
        try f.validate();
        const caller = try Frame.analyze(a, a, f, &[_]struct { call_ref: ?ir.Ref }{.{ .call_ref = 5 }}, &.{});
        const summaries = try Frame.solve(a, testing.allocator, &.{ .init(helper, &.{}), .init(caller, &.{&.{0}}) });
        try testing.expectEqual(offset == 56, summaries[1].closed());
    }
}

test "a scoped link does not turn a private list into an external destination" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const waiter: ir.Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
        },
        .arguments = &.{ 0, 1 },
        .blocks = &.{.{ .end = 3, .exit = .{ .ret = 2 } }},
        .result = .qword,
    };
    try waiter.validate();
    for ([_]bool{ false, true }) |scoped| {
        const bindings = [_]struct { call_ref: ?ir.Ref, scoped_link: bool }{.{ .call_ref = 2, .scoped_link = scoped }};
        const helper = try Frame.analyze(a, a, waiter, &bindings, &.{});
        for ([_]bool{ false, true }) |external| {
            // A second write of a global pointer survives even when the
            // node itself is removed. Replay against the same helper.
            const append = try analyze(a, &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .parameter = 1 } },
                .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 1 } } },
                .{ .width = .qword, .kind = if (external) .{ .data = 0 } else .{ .constant = 0 } },
                .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 3 } } },
                .{ .width = .qword, .kind = .{ .constant = 0 } },
            }, &.{}, 5);
            const caller: ir.Function = .{
                .values = &.{
                    .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } },
                    .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
                    .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
                    .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
                    .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 1 } } },
                },
                .arguments = &.{0},
                .blocks = &.{.{ .end = 5, .exit = .{ .ret = 2 } }},
                .result = .qword,
            };
            try caller.validate();
            const root = try Frame.analyze(a, a, caller, &[_]struct { call_ref: ?ir.Ref }{.{ .call_ref = 2 }}, &.{});
            const summaries = try Frame.solve(a, testing.allocator, &.{ .init(append, &.{}), .init(helper, &.{&.{0}}), .init(root, &.{&.{1}}) });
            try testing.expectEqual(scoped and !external, summaries[2].closed());
        }
    }
}

test "a group can borrow an older record unless it reaches an iteration's stack slot" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]ir.Ref{ 0, 1, 2, 3, 4 }) |source| {
        const body = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .data = 0 } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 0, .value = 0 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = source } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
        }, &.{}, 7);
        var group: Frame.Node = .init(body, &.{});
        group.group_context = .{ .tuples = &.{ 4, 3 }, .slot = 2, .stable_end = 2 };
        var straight = group;
        straight.group_context = .{ .tuples = &.{4}, .slot = 2, .stable_end = 4 };
        const summaries = try Frame.solve(a, testing.allocator, &.{ .init(body, &.{}), group, straight });
        try testing.expect(summaries[0].closed());
        try testing.expectEqual(source == 0 or source == 1, summaries[1].closed());
        try testing.expectEqual(source != 2 and source != 4, summaries[2].closed());
    }
}

test "checked byte casts reject whole interior stack addresses but not masked fragments" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const helper = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .byte, .kind = .{ .narrow = .{ .operand = 0, .bits = 8, .checked = true } } },
        .{ .width = .qword, .kind = .{ .widen = 1 } },
    }, &.{}, 2);
    for ([_]ir.Op{ .add, .bit_and }) |op| {
        const caller = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 24, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .constant = 8 } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = op, .lhs = 0, .rhs = 1 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        }, &.{2}, 3);
        const summaries = try Frame.solve(a, testing.allocator, &.{ .init(helper, &.{}), .init(caller, &.{&.{0}}) });
        try testing.expectEqual(op == .add, summaries[1].closed());
    }
}

test "a bounded slice length excludes only a whole address checked in this block" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]ir.Op{ .add, .bit_and }) |op| for ([_]ir.Ref{ 1, 2 }) |index| {
        const body = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 24, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .constant = 8 } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = op, .lhs = 0, .rhs = 1 } } },
            .{ .width = .qword, .kind = .{ .constant = 255 } },
            .{ .width = .qword, .kind = .{ .bounds = .{ .index = index, .len = 3, .inclusive = true } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .sub, .lhs = 2, .rhs = 1 } } },
        }, &.{}, 5);
        const summaries = try Frame.solve(a, testing.allocator, &.{.init(body, &.{})});
        try testing.expectEqual(op == .add and index == 2, summaries[0].closed());
    };
}

test "a checked union projection rules out only a different arm in the caller" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const caller = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 0, .variant = 3 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
    }, &.{1}, 3);
    for ([_]bool{ false, true }) |typed| for ([_]?u8{ null, 2, 3 }) |arm| {
        const helper = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .copy_bytes = .{ .src = 0, .dst = 1, .bytes = 16, .union_copy = typed } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 1, .offset = 0, .variant = arm } } },
        }, &.{}, 3);
        const summaries = try Frame.solve(a, testing.allocator, &.{ .init(helper, &.{}), .init(caller, &.{&.{0}}) });
        try testing.expectEqual(typed and arm == 2, summaries[1].closed());
    };
    // Passing &arg.array to a reader keeps the original payload address.
    // Returning its first word leaks the stack pointer only for arm 3 or
    // an unchecked projection. Returning the address itself always leaks.
    for ([_]?u8{ null, 3, 2 }) |arm| {
        const project = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 1, .variant = arm } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        }, &.{2}, 3);
        for (0..2) |ret| {
            const reader = try analyze(a, &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            }, &.{}, @intCast(ret));
            const summaries = try Frame.solve(a, testing.allocator, &.{ .init(reader, &.{}), .init(project, &.{&.{0}}), .init(caller, &.{&.{1}}) });
            try testing.expectEqual(ret == 1 and arm == 2, summaries[2].closed());
        }
    }
}

test "a copied argument closes a publication only for the field with static storage" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A private helper saves one field to a global. Its caller copies a
    // record containing three addresses with different lifetimes.
    const fields = [_]Place{ .global, .local, .caller };
    const caller = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .data = 0 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 24, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 2 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 8, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 16, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
    }, &.{3}, 7);
    for (fields, 0..) |saved, i| {
        const helper = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = @intCast(i * 8) } } },
            .{ .width = .qword, .kind = .{ .data = 0 } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = 1 } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
        }, &.{}, 4);
        const summaries = try Frame.solve(a, testing.allocator, &.{ .init(helper, &.{}), .init(caller, &.{&.{0}}) });
        try testing.expect(summaries[0].published(null).isSet(0));
        try testing.expectEqual(saved == .global, summaries[1].closesCall(caller, 0));
        try testing.expect(!summaries[1].closesCall(caller, 1));
    }
}

test "a recursive walk follows link fields without publishing adjacent storage" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const caller = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 24, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .data = 0 } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 8, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 16, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
    }, &.{0}, 5);
    for ([_]u32{ 16, 0, 8 }) |field| {
        const helper = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 1, .offset = 8 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = field } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 0 } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
        }, &.{}, 5);
        const solved = try Frame.solve(a, testing.allocator, &.{ .init(caller, &.{&.{1}}), .init(helper, &.{}) });
        try testing.expectEqual(field != 16, solved[0].closed());
    }
}

test "a forwarded walk keeps the final link without enumerating every subset" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const offsets = [_]u32{ 0, 0, 0, 0, 8, 16, 24, 32, 40, 48 };
    var path: [offsets.len + 1]ir.Value = undefined;
    path[0] = .{ .width = .qword, .kind = .{ .parameter = 0 } };
    for (offsets, 0..) |offset, i| path[i + 1] = .{ .width = .qword, .kind = .{ .load = .{ .ptr = @intCast(i), .offset = offset } } };
    const walk = try analyze(a, &path, &.{}, offsets.len);
    const forward = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
    }, &.{1}, 3);
    // Every link points back to the same node, so the result has its lifetime.
    for ([_]Place{ .global, .local }) |place| {
        var root: [9]ir.Value = undefined;
        root[0] = if (place == .global) .{ .width = .qword, .kind = .{ .data = 0 } } else .{ .width = .qword, .kind = .{ .alloc = .{ .size = 56, .alignment = 8 } } };
        for (offsets[3..], 1..) |offset, i| root[i] = .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = offset, .value = 0 } } };
        root[8] = .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } };
        const caller = try analyze(a, &root, &.{0}, 8);
        const solved = try Frame.solve(a, testing.allocator, &.{ .init(walk, &.{}), .init(forward, &.{&.{0}}), .init(caller, &.{&.{1}}) });
        try testing.expect(solved[1].closed());
        try testing.expectEqual(place == .global, solved[2].closed());
    }
}

test "a three-load path selects the row before the column" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pair: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } };
    // Both rows carry one private pointer and one global pointer.
    const matrix = [2][2]Place{ .{ .local, .global }, .{ .global, .local } };
    const caller = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .data = 0 } },
        pair,
        pair,
        pair,
        pair,
        pair,
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 2 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = 3 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 8, .value = 4 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 5 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 8, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 0, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 8, .value = 5 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
    }, &.{1}, 13);
    for (matrix, 0..) |row, i| for (row, 0..) |value, j| {
        const path = [_]ir.Value{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 1, .offset = @intCast(i * 8) } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = @intCast(j * 8) } } },
        };
        const helper = try analyze(a, &path, &.{}, 3);
        const solved = try Frame.solve(a, testing.allocator, &.{ .init(caller, &.{&.{1}}), .init(helper, &.{}) });
        try testing.expectEqual(value == .global, solved[0].closed());

        // Two stores to opposite corners do not touch the other diagonal.
        const stores = try analyze(a, &(path ++ [_]ir.Value{
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 1, .offset = @intCast((1 - i) * 8) } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 4, .offset = @intCast((1 - j) * 8) } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 0 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 5, .offset = 0, .value = 0 } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
        }), &.{}, 8);
        const written = try Frame.solve(a, testing.allocator, &.{ .init(caller, &.{&.{1}}), .init(stores, &.{}) });
        try testing.expectEqual(value == .local and matrix[1 - i][1 - j] == .local, written[0].closed());
    };
}

test "two indirect reads do not publish a third field's context" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Only the middle field points to a wrapper containing a stack address.
    const root = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .data = 0 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 24, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 0, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 8, .value = 2 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 16, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
    }, &.{4}, 8);
    for ([_]u32{ 16, 8 }) |offset| {
        const helper = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .data = 0 } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 3 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = offset } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 5, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 6 } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
        }, &.{}, 8);
        const actual = try Frame.solve(a, testing.allocator, &.{ .init(helper, &.{}), .init(root, &.{&.{0}}) });
        try testing.expectEqual(offset == 16, actual[1].closed());
    }
}

test "a saved slice length does not publish the slice or hide a neighboring pointer" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var slices: Inputs = .empty;
    slices.set(0);
    slices.set(2);
    for (0..5) |slot| {
        const body = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .parameter = 2 } },
            .{ .width = .qword, .kind = .{ .parameter = 3 } },
            .{ .width = .qword, .kind = .{ .parameter = 4 } },
            .{ .width = .qword, .kind = .{ .data = 0 } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 5, .offset = 0, .value = @intCast(slot) } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
        }, &.{}, 7);
        const summaries = try Frame.solve(a, testing.allocator, &.{.init(body, &.{})});
        try testing.expectEqual(slot != 1 and slot != 3, summaries[0].publishedLoans(null, slices, .empty).isSet(slot));
        try testing.expect(summaries[0].published(null).isSet(slot));
    }
}

test "a copied slice record lends its pointer but not its length" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var records: Inputs = .empty;
    records.set(0);
    for ([_]u32{ 0, 4, 8 }) |offset| {
        const body = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .copy_bytes = .{ .src = 0, .dst = 1, .bytes = 16 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 1, .offset = offset } } },
            .{ .width = .qword, .kind = .{ .data = 0 } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 0, .value = 3 } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
        }, &.{}, 6);
        const summaries = try Frame.solve(a, testing.allocator, &.{.init(body, &.{})});
        try testing.expectEqual(offset != 8, summaries[0].publishedLoans(null, .empty, records).isSet(0));
        try testing.expect(summaries[0].published(null).isSet(0));
    }
}

test "copying input bytes and saving the input address have different loan effects" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var bytes: Inputs = .empty;
    bytes.set(0);
    for ([_]ir.Ref{ 2, 0 }) |saved| {
        const body = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = saved } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
        }, &.{}, 4);
        const summaries = try Frame.solve(a, testing.allocator, &.{.init(body, &.{})});
        try testing.expectEqual(saved == 0, summaries[0].publishedLoans(null, bytes, .empty).isSet(0));
        try testing.expect(summaries[0].published(null).isSet(0));
    }
}

test "float comparison returns a boolean but arithmetic and casts can still carry borrowed bits" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .dword, .kind = .{ .float_cast = 0 } },
        .{ .width = .qword, .kind = .{ .float_cast = 1 } },
        .{ .width = .byte, .kind = .{ .float_compare = .{ .lhs = 0, .rhs = 2, .op = .eq } } },
        .{ .width = .qword, .kind = .{ .widen = 3 } },
        .{ .width = .qword, .kind = .{ .float_from_int = .{ .operand = 0, .sign = .unsigned } } },
        .{ .width = .qword, .kind = .{ .int_from_float = .{ .operand = 5, .sign = .unsigned } } },
        .{ .width = .qword, .kind = .{ .float_unary = .{ .operand = 5, .op = .floor } } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
        .{ .width = .qword, .kind = .{ .float_binary = .{ .op = .add, .lhs = 5, .rhs = 8 } } },
        .{ .width = .qword, .kind = .{ .float_binary = .{ .op = .add, .lhs = 8, .rhs = 5 } } },
        .{ .width = .qword, .kind = .{ .mul_add = .{ 8, 8, 5 } } },
        .{ .width = .qword, .kind = .{ .float_binary = .{ .op = .add, .lhs = 8, .rhs = 8 } } },
    };
    for ([_]ir.Ref{ 4, 2, 5, 6, 7, 9, 10, 11, 12 }) |result| {
        const body = try analyze(a, &values, &.{}, result);
        const summaries = try Frame.solve(a, testing.allocator, &.{.init(body, &.{})});
        try testing.expectEqual(result == 4 or result == 12, summaries[0].closed());
    }
}

test "only parent recovery requires a matching field and room before a callback receiver" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]u32{ 8, 16, 16, 16, 24, 24 }, [_]u8{ 0, 0, 1, 2, 0, 2 }) |prefix, field| {
        const values = [_]ir.Value{
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 32, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = prefix - 8, .value = 0 } } },
            .{ .width = .qword, .kind = .{ .constant = prefix } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 1, .rhs = 3, .field_key = field } } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 5, .offset = 0, .value = 4 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        };
        const root = try analyze(a, &values, &.{4}, 7);
        const wrapper = try analyze(a, &values, &.{5}, 7);
        const outer = try analyze(a, &(values[0..7].* ++ [_]ir.Value{
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 7, .offset = 0, .value = 5 } } },
            values[7],
        }), &.{7}, 9);
        for ([_]bool{ false, true }) |parent| {
            const recover = [_]ir.Value{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .constant = 16 } },
                .{ .width = .qword, .kind = .{ .binary = .{ .op = .sub_wrap, .lhs = 0, .rhs = 1, .pointer_check = if (parent) .parent else .none, .field_key = if (parent) 1 else 0 } } },
            };
            const leaf = try analyze(a, &(recover ++ [_]ir.Value{
                .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = 8, .numeric_field = true } } },
            }), &.{}, 3);
            const summaries = try Frame.solve(a, testing.allocator, &.{ .init(root, &.{&.{1}}), .init(leaf, &.{}) });
            try testing.expectEqual(parent and (prefix < 16 or field == 2), summaries[0].closed());
            // The method can also project its receiver from an argument
            // before the caller supplies the concrete stack allocation.
            if (prefix >= 16) {
                const caller = try analyze(a, &values, &.{1}, 7);
                const method = try analyze(a, &.{
                    .{ .width = .qword, .kind = .{ .parameter = 0 } },
                    values[3],
                    .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 1, .field_key = field } } },
                    values[7],
                }, &.{2}, 3);
                const forwarded = try Frame.solve(a, testing.allocator, &.{ .init(caller, &.{&.{1}}), .init(method, &.{&.{2}}), .init(leaf, &.{}) });
                try testing.expectEqual(parent and field == 2, forwarded[0].closed());
            }
            if (field != 0) continue;
            const forward = try analyze(a, &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
                .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
            }, &.{1}, 2);
            const nested = try Frame.solve(a, testing.allocator, &.{ .init(wrapper, &.{&.{1}}), .init(forward, &.{&.{2}}), .init(leaf, &.{}) });
            try testing.expectEqual(parent and prefix < 16, nested[0].closed());
            const twice = try Frame.solve(a, testing.allocator, &.{ .init(outer, &.{&.{1}}), .init(forward, &.{&.{2}}), .init(forward, &.{&.{3}}), .init(leaf, &.{}) });
            try testing.expectEqual(parent and prefix < 16, twice[0].closed());
            // The receiver still needs room when the callback returns the
            // parent itself rather than loading another word through it.
            const address = try analyze(a, &recover, &.{}, 2);
            const once_ptr = try Frame.solve(a, testing.allocator, &.{ .init(wrapper, &.{&.{1}}), .init(forward, &.{&.{2}}), .init(address, &.{}) });
            try testing.expectEqual(parent and prefix < 16, once_ptr[0].closed());
            const twice_ptr = try Frame.solve(a, testing.allocator, &.{ .init(outer, &.{&.{1}}), .init(forward, &.{&.{2}}), .init(forward, &.{&.{3}}), .init(address, &.{}) });
            try testing.expectEqual(parent and prefix < 16, twice_ptr[0].closed());
        }
    }
}

test "extended arithmetic carries borrowed bits to either result word" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]ir.Ref{ 0, 1 }) |src| {
        const values = [_]ir.Value{
            .{ .width = .qword, .kind = .{ .constant = 0 } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .extended_binary = .{ .op = .add, .quad = true, .args = .{ 0, 0, 0, src } } } },
            .{ .width = .qword, .kind = .pair_high },
            .{ .width = .qword, .kind = .{ .extended_unary = .{ .op = .round, .quad = true, .args = .{ 2, 3 } } } },
            .{ .width = .qword, .kind = .pair_high },
        };
        for ([_]ir.Ref{ 4, 5 }) |result| {
            const body = try analyze(a, &values, &.{}, result);
            const summaries = try Frame.solve(a, testing.allocator, &.{.init(body, &.{})});
            try testing.expectEqual(src == 0, summaries[0].closed());
        }
    }
}

test "a callback can publish through a trailing field only when the receiver has room" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const noop = try analyze(a, &.{.{ .width = .qword, .kind = .{ .constant = 0 } }}, &.{}, 0);
    // A callback for a larger owner saves the argument in its trailing
    // field and publishes that field. Both callbacks have the same ABI.
    const save = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 8, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 8 } } },
        .{ .width = .qword, .kind = .{ .data = 0 } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 0, .value = 3 } } },
    }, &.{}, 4);
    const forward = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
    }, &.{ 0, 1 }, 2);
    for ([_]u32{ 8, 16 }) |size| {
        const root = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = size, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
        }, &.{ 0, 1 }, 2);
        const summaries = try Frame.solve(a, testing.allocator, &.{ .init(root, &.{&.{ 1, 2 }}), .init(noop, &.{}), .init(save, &.{}) });
        try testing.expectEqual(size == 8, summaries[0].closed());
        // Reach both callbacks through a recursive forwarder, but not
        // another caller of that same forwarder.
        var nodes = [_]Frame.Node{
            .init(root, &.{&.{1}}),
            .{ .body = forward, .root = false, .library = false, .targets = &.{&.{ 1, 2, 3 }} },
            .{ .body = noop, .root = false, .library = false, .targets = &.{} },
            .{ .body = save, .root = false, .library = false, .targets = &.{} },
            .{ .body = root, .root = false, .library = false, .targets = &.{&.{1}} },
        };
        const selected = try Frame.solve(a, testing.allocator, &nodes);
        try testing.expectEqual(size == 8, selected[0].closed());
        for (selected[1..4]) |callee| try testing.expect(!callee.unknown);
        try testing.expect(selected[4].unknown);
        nodes[4].targets = &.{&.{}};
        try testing.expect(try Frame.canReuse(a, &nodes, &.{4}));
        const disconnected = try Frame.solve(a, testing.allocator, &nodes);
        try testing.expectEqual(selected[0].closed(), disconnected[0].closed());
        nodes[1].targets = &.{&.{}};
        try testing.expect(!try Frame.canReuse(a, &nodes, &.{ 4, 1 }));
        const erased = try Frame.solve(a, testing.allocator, &nodes);
        try testing.expect(!erased[0].closed());
    }
}

test "a callback cannot reload an indexed store beyond the receiver" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const reader = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 32 } } },
    }, &.{}, 1);
    for ([_]u32{ 32, 40 }) |size| {
        const caller = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = size, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 1, .rhs = 0, .pointer_check = .offset } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = 1 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        }, &.{1}, 4);
        const summaries = try Frame.solve(a, testing.allocator, &.{ .init(caller, &.{&.{1}}), .init(reader, &.{}) });
        try testing.expectEqual(size == 32, summaries[0].closed());
    }
}

test "a nested receiver returns only the selected word of the borrowed record" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 8, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 5, .offset = 0, .value = 2 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
    }, &.{5}, 7);
    // Only the last aligned word excludes every byte of the local pointer.
    for ([_]u32{ 8, 0, 7, 8 }) |offset| {
        const leaf = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 1, .offset = offset } } },
        }, &.{}, 2);
        const summaries = try Frame.solve(a, testing.allocator, &.{ .init(root, &.{&.{1}}), .init(leaf, &.{}) });
        try testing.expectEqual(offset == 8, summaries[0].closed());
    }
}

test "masking then widening copies the contents, not the address of the vector" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const slot: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } };
    for ([_]ir.Ref{ 0, 1 }) |source| {
        const body = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            slot,
            slot,
            slot,
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = source } } },
            .{ .width = .byte, .kind = .{ .constant = 255 } },
            .{ .width = .qword, .kind = .{ .and_bytes = .{
                .lhs = .{ .kind = .splat, .ref = 5 },
                .rhs = .{ .kind = .address, .ref = 2 },
                .dst = 3,
                .mask_width = .byte,
            } } },
            .{ .width = .qword, .kind = .{ .store_widened_bytes = .{ .dst = 0, .src = 6 } } },
        }, &.{}, 7);
        const summary = (try Frame.solve(a, testing.allocator, &.{.init(body, &.{})}))[0];
        try testing.expect(!summary.unknown);
        try testing.expectEqual(source == 0, summary.closed());
    }
}

test "a data address is independent of a published local but its contents may alias it" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const slot: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } };
    for ([_]ir.Ref{ 0, 1, 3 }) |source| {
        const body = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .data = 0 } },
            slot,
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 1 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            slot,
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 0, .value = source } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 4, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
        }, &.{}, 7);
        var node: Frame.Node = .init(body, &.{});
        node.loan_roots = &.{.{ .storage = 6 }};
        const summary = (try Frame.solve(a, testing.allocator, &.{node}))[0];
        try testing.expect(!summary.unknown and !summary.closed());
        try testing.expectEqual(source != 0, summary.loan_escapes);
    }
}

test "a fallible slice from an expansion may borrow its caller but not its own storage" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const allocation: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } };
    for ([_]ir.Ref{ 0, 1, 2, 3 }) |source| {
        const body = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            allocation, // caller buffer
            allocation, // fresh result slot
            allocation, // callee buffer
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = source } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
        }, &.{}, 5);
        var node: Frame.Node = .init(body, &.{});
        node.loan_roots = &.{.{ .expanded_slice = 2 }};
        const summary = (try Frame.solve(a, testing.allocator, &.{node}))[0];
        try testing.expect(!summary.unknown);
        try testing.expectEqual(source == 2 or source == 3, summary.loan_escapes);
    }
}

test "a descriptor backed by an incoming field is independent of an unrelated stack escape" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const slot: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } };
    for ([_]ir.Ref{ 4, 1 }) |destination| {
        const body = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .data = 0 } },
            slot, // scratch
            slot, // descriptor
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = destination, .offset = 0, .value = 2 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 4, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 6 } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
        }, &.{}, 8);
        var node: Frame.Node = .init(body, &.{});
        node.loan_roots = &.{.{ .descriptor = 3 }};
        const summary = (try Frame.solve(a, testing.allocator, &.{node}))[0];
        try testing.expect(!summary.unknown and !summary.closed());
        try testing.expectEqual(destination == 4, summary.loan_escapes);
    }
}

test "a storage loan escapes alone only without sibling or nested stack addresses" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const slot: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } };
    for ([_]ir.Ref{ 0, 1, 2 }) |destination| {
        const body = try analyze(a, &.{
            slot, // borrowed context
            slot, // another local
            .{ .width = .qword, .kind = .{ .data = 0 } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = 0 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = destination, .offset = 8, .value = 1 } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
        }, &.{}, 5);
        var node: Frame.Node = .init(body, &.{});
        node.loan_roots = &.{.{ .storage = 0 }};
        const summary = (try Frame.solve(a, testing.allocator, &.{node}))[0];
        try testing.expect(summary.loan_escapes);
        try testing.expectEqual(@as(?ir.Ref, if (destination == 1) 0 else null), summary.sole_escape);
    }
}

test "a published container reaches a loan through a later store only when the pointees alias" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const slot: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } };
    for ([_]ir.Ref{ 0, 1, 2 }) |link| {
        const body = try analyze(a, &.{
            slot, // borrowed backing
            slot, // unrelated backing
            slot, // descriptor
            slot, // published container
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = 0 } } },
            .{ .width = .qword, .kind = .{ .data = 0 } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 5, .offset = 0, .value = 3 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = link } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
        }, &.{}, 8);
        var node: Frame.Node = .init(body, &.{});
        node.loan_roots = &.{.{ .descriptor = 2 }};
        const summary = (try Frame.solve(a, testing.allocator, &.{node}))[0];
        try testing.expect(!summary.unknown and !summary.closed());
        try testing.expectEqual(link != 1, summary.loan_escapes);
    }
}

// Each of four local words points to another word or to external storage.
// Four visits see every distinct local, even on a cycle. Compare the two
// walks directly, without propagating escape marks through the frame.
fn sharesWord(words: [4]ir.Ref, root: ir.Ref, published: ir.Ref, descriptor: bool) bool {
    if (published == 4) return false;
    if (root >= 4 or (descriptor and words[root] == 4)) return true;
    var left = root;
    for (0..4) |_| {
        if (left == 4) break;
        var right = published;
        for (0..4) |_| {
            if (right == 4) break;
            if (left == right) return true;
            right = words[right];
        }
        left = words[left];
    }
    return false;
}

fn checkLoan(words: [4]ir.Ref, published: ir.Ref, second: ?ir.Ref) !void {
    errdefer print("words={any} published={d} second={?d}\n", .{ words, published, second });
    var buf: [32768]u8 = undefined;
    var storage = std.heap.FixedBufferAllocator.init(&buf);
    const a = storage.allocator();
    var values: [12]ir.Value = undefined;
    @memset(values[0..4], .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } });
    values[4] = .{ .width = .qword, .kind = .{ .data = 0 } };
    values[5] = .{ .width = .qword, .kind = .{ .constant = 0 } };
    values[6] = .{ .width = .qword, .kind = .{ .copy = 0 } };
    values[7] = .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 0, .value = published } } };
    for (words, 0..) |word, i| {
        values[8 + i] = .{ .width = .qword, .kind = .{ .store = .{ .ptr = @intCast(i), .offset = 0, .value = word } } };
    }
    var node: Frame.Node = .init(try analyze(a, &values, &.{}, 5), &.{});
    for ([_]Frame.Loan{ .{ .descriptor = 6 }, .{ .storage = 6 } }) |first| {
        const mark = storage.end_index;
        defer storage.end_index = mark;
        node.loan_roots = if (second) |root| &.{ first, .{ .descriptor = root } } else &.{first};
        const summary = (try Frame.solve(a, a, &.{node}))[0];
        try testing.expect(!summary.unknown);
        try testing.expectEqual(published != 4, summary.escapes);
        const expected = sharesWord(words, 0, published, first == .descriptor) or (second != null and sharesWord(words, second.?, published, true));
        try testing.expectEqual(expected, summary.loan_escapes);
    }
}

test "descriptor and inline storage loans intersect published words after all stores" {
    for (0..625) |graph| {
        var n = graph;
        var words: [4]ir.Ref = undefined;
        for (&words) |*word| {
            word.* = @intCast(n % 5);
            n /= 5;
        }
        try checkLoan(words, 3, null);
        try checkLoan(words, 3, 1);
    }
    // Publish the descriptor itself, then try an external, empty or
    // missing second root with and without an unrelated publication.
    const disjoint = [4]ir.Ref{ 1, 4, 4, 2 };
    try checkLoan(disjoint, 0, null);
    for ([_]ir.Ref{ 4, 5, 12 }) |root| {
        try checkLoan(disjoint, 3, root);
        try checkLoan(disjoint, 4, root);
    }
}

test "scalar transfers need no retained storage and differ from an unknown call" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f: ir.Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .constant = 7 } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 1, .rhs = 1 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 2 } } },
        },
        .arguments = &.{},
        .blocks = &.{.{ .end = 4, .exit = .{ .ret = 2 } }},
        .result = .qword,
    };
    try f.validate();
    const bindings: []const struct { call_ref: ?ir.Ref } = &.{};
    const leaf = try Frame.analyze(a, testing.failing_allocator, f, bindings, &.{}) orelse return error.MissingFrame;
    const caller = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
    }, &.{0}, 1);
    const actual = try Frame.solve(a, testing.allocator, &.{
        .init(try leaf.clone(testing.failing_allocator), &.{}),
        .init(caller, &.{&.{0}}),
        .init(caller, &.{&.{}}),
        .init(caller, &.{&.{4}}),
        .init(null, &.{}),
    });
    try testing.expect(actual[1].closed());
    try testing.expect(!actual[2].closed());
    try testing.expect(!actual[3].closed());
}

test "a copy through external storage cannot save a later allocation" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // saved = *source
    const copy = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .data = 1 } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
    }, &.{}, 4);
    const alloc: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } };
    const call: ir.Value = .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } };
    const Binding = struct { call_ref: ?ir.Ref, dependency: struct { check_expanded: ?void = {}, check_retention: ?void = null, expanded_borrow: ?void = null } = .{} };
    for ([_]bool{ false, true }) |copy_first| {
        const store: ir.Value = .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = if (copy_first) 2 else 1 } } };
        const f: ir.Function = .{
            .values = &.{
                .{ .width = .qword, .kind = .{ .data = 0 } },
                if (copy_first) call else alloc,
                if (copy_first) alloc else store,
                if (copy_first) store else call,
                .{ .width = .qword, .kind = .{ .constant = 0 } },
            },
            .arguments = &.{0},
            .blocks = &.{.{ .end = 5, .exit = .{ .ret = 4 } }},
            .result = .qword,
        };
        try f.validate();
        const bindings: []const Binding = &.{.{ .call_ref = if (copy_first) 1 else 3 }};
        const body = try Frame.analyze(a, a, f, bindings, &.{}) orelse return error.MissingFrame;
        const actual = try Frame.solve(a, testing.allocator, &.{ .init(copy, &.{}), .init(body, &.{&.{0}}) });
        try testing.expectEqual(copy_first, actual[1].consumes(false));
        try testing.expect(!actual[1].closed());
    }

    // Moving the copy inside the loop lets its second execution observe
    // the first store. A copy before the loop only sees the original word.
    const counter: ir.Value = .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } };
    for ([_]bool{ false, true }) |inside| {
        const n: ir.Ref = if (inside) 3 else 4;
        const f: ir.Function = .{
            .values = &.{
                .{ .width = .qword, .kind = .{ .data = 0 } },
                .{ .width = .qword, .kind = .{ .constant = 2 } },
                .{ .width = .qword, .kind = .{ .constant = 1 } },
                if (inside) counter else call,
                if (inside) call else counter,
                alloc,
                .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 5 } } },
                .{ .width = .qword, .kind = .{ .binary = .{ .op = .sub, .lhs = n, .rhs = 2 } } },
            },
            .arguments = &.{ 0, 1, 7 },
            .blocks = &.{
                .{ .end = n, .exit = .{ .enter = .carry(1, 1, 1) } },
                .{ .end = n + 1, .exit = .{ .branch = .{ .op = .gte, .lhs = n, .rhs = 2, .signed = false, .yes = 2, .no = 3 } } },
                .{ .end = 8, .exit = .{ .repeat = .carry(1, 2, 1) } },
                .{ .end = 8, .exit = .{ .ret = 2 } },
            },
            .result = .qword,
        };
        try f.validate();
        const bindings: []const Binding = &.{.{ .call_ref = if (inside) 4 else 3 }};
        const body = try Frame.analyze(a, a, f, bindings, &.{}) orelse return error.MissingFrame;
        const actual = try Frame.solve(a, testing.allocator, &.{ .init(copy, &.{}), .init(body, &.{&.{0}}) });
        try testing.expect(!actual[1].unknown and actual[1].escapes);
        try testing.expectEqual(!inside, actual[1].consumes(false));
    }
}

test "a repeated field transfer sees a new pointer in the same receiver" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // *record.out = record.value
    const leaf = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 8 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 2 } } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
    }, &.{}, 4);
    for ([_]bool{ false, true }) |save_local| {
        const f: ir.Function = .{
            .values = &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } },
                .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 0 } } },
                .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 8, .value = 0 } } },
                .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
                .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 8, .value = if (save_local) 1 else 0 } } },
                .{ .width = .qword, .kind = .{ .call = .{ .start = 1, .len = 1 } } },
            },
            .arguments = &.{ 1, 1 },
            .blocks = &.{.{ .end = 7, .exit = .{ .ret = 6 } }},
            .result = .qword,
        };
        try f.validate();
        const bindings: []const struct { call_ref: ?ir.Ref } = &.{ .{ .call_ref = 4 }, .{ .call_ref = 6 } };
        const body = try Frame.analyze(a, a, f, bindings, &.{}) orelse return error.MissingFrame;
        const actual = try Frame.solve(a, testing.allocator, &.{ .init(leaf, &.{}), .init(body, &.{ &.{0}, &.{0} }) });
        try testing.expectEqual(!save_local, actual[1].closed());
    }
}

test "frame privacy ignores a trapping store but includes a store before repeat" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const leaf = try analyze(a, &.{.{ .width = .qword, .kind = .{ .constant = 0 } }}, &.{}, 0);
    // One arm stores the local and traps. The other counts from zero to
    // one, so the caller sees exactly the word stored before the repeat.
    for ([_]bool{ false, true }) |save_local| {
        const f: ir.Function = .{
            .values = &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                .{ .width = .qword, .kind = .{ .parameter = 1 } },
                .{ .width = .qword, .kind = .{ .constant = 0 } },
                .{ .width = .qword, .kind = .{ .constant = 1 } },
                .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
                .{ .width = .qword, .kind = .{ .data = 0 } },
                .{ .width = .qword, .kind = .{ .store = .{ .ptr = 5, .offset = 0, .value = 4 } } },
                .{ .width = .qword, .kind = .{ .call = .{ .target = 1, .start = 0, .len = 0 } } },
                .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 2, .guard = 3, .back = 4 } } },
                .{ .width = .qword, .kind = .{ .store = .{ .ptr = 5, .offset = 0, .value = if (save_local) 4 else 2 } } },
                .{ .width = .qword, .kind = .{ .call = .{ .target = 1, .start = 2, .len = 0 } } },
            },
            .arguments = &.{ 2, 3 },
            .blocks = &.{
                .{ .end = 6, .exit = .{ .branch = .{ .op = .eq, .lhs = 0, .rhs = 2, .signed = false, .yes = 1, .no = 2 } } },
                .{ .end = 8, .exit = .trap },
                .{ .end = 8, .exit = .{ .enter = .carry(3, 0, 1) } },
                .{ .end = 9, .exit = .{ .branch = .{ .op = .lt, .lhs = 8, .rhs = 3, .signed = false, .yes = 4, .no = 5 } } },
                .{ .end = 10, .exit = .{ .repeat = .carry(3, 1, 1) } },
                .{ .end = 11, .exit = .{ .ret = 2 } },
            },
            .result = .qword,
        };
        try f.validate();
        const bindings: []const struct { call_ref: ?ir.Ref } = &.{};
        const body = try Frame.analyze(a, a, f, bindings, &.{
            .{ .shape = null, .guarded = false, .auto = true, .allocator = null },
            .{ .shape = null, .guarded = true, .auto = true, .allocator = null },
        }) orelse return error.MissingFrame;
        try testing.expectEqual(1, body.calls.len);
        try testing.expect(body.calls[0].guarded);
        const actual = try Frame.solve(a, testing.allocator, &.{
            .init(leaf, &.{}),
            .init(body, &.{&.{0}}),
        });
        try testing.expectEqual(!save_local, actual[1].closed());
    }
}

fn check(fields: [2]Place, destination: Place, swap: bool) !void {
    errdefer print("fields={any} destination={t} swap={}\n", .{ fields, destination, swap });
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // The local pointee and the local output slot are distinct objects.
    const pointers = [3]ir.Ref{ 0, 1, 2 };
    const slots = [3]ir.Ref{ 0, 1, 3 };
    const root = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .data = 0 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 24, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 0, .value = pointers[@backingInt(fields[0])] } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 16, .value = pointers[@backingInt(fields[1])] } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
    }, &.{ 4, slots[@backingInt(destination)] }, 7);
    const relay = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
    }, if (swap) &.{ 1, 0 } else &.{ 0, 1 }, 2);

    // Reuse both callers. Number them last so the initial worklist sees
    // the root before either callee has a summary.
    const record: ir.Ref = @intFromBool(swap);
    const edits = [_]Edit{
        .{ .field = 0, .use = .discard },
        .{ .field = 0, .use = .store },
        .{ .field = 1, .use = .store },
        .{ .field = 0, .use = .store },
        .{ .field = 0, .use = .return_pointer },
        .{ .field = 1, .use = .return_pointer },
        .{ .field = 1, .use = .discard },
    };
    for (edits, 0..) |edit, revision| {
        errdefer print("revision={d} edit={any}\n", .{ revision, edit });
        const leaf = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = record, .offset = @as(u32, edit.field) * 16 } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1 - record, .offset = 0, .value = if (edit.use == .store) 2 else 3 } } },
        }, &.{}, if (edit.use == .return_pointer) 2 else 3);
        const actual = try Frame.solve(a, testing.allocator, &.{
            .init(leaf, &.{}),
            .init(relay, &.{&.{0}}),
            .init(root, &.{&.{1}}),
        });
        try testing.expect(actual[0].closed() and actual[1].closed());
        try testing.expectEqual(closed(fields, destination, edit), actual[2].closed());
        try testing.expectEqual(edit.use == .store, actual[0].published(null).isSet(record));
        try testing.expectEqual(edit.use == .store, actual[1].published(null).isSet(0));
        try testing.expect(!actual[1].published(null).isSet(1));
        try testing.expect(!actual[1].published(1).isSet(0));
    }
}

test "frame privacy agrees with the surviving words after each direct call edit" {
    const places = [_]Place{ .caller, .global, .local };
    for (places) |first| for (places) |second| for (places) |destination| {
        try check(.{ first, second }, destination, false);
        try check(.{ first, second }, destination, true);
    };
}

test "mutual calls carry returns and publications around the back edge" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A returns its first input or calls B. B can publish the first input
    // and swap the pair on the way back to A.
    const f: ir.Function = .{
        .values = &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .data = 0 } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = 0, .is_volatile = true } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
        },
        .arguments = &.{ 0, 1 },
        .blocks = &.{
            .{ .end = 5, .exit = .{ .branch = .{ .op = .eq, .lhs = 3, .rhs = 4, .signed = false, .yes = 1, .no = 2 } } },
            .{ .end = 5, .exit = .{ .ret = 0 } },
            .{ .end = 6, .exit = .{ .ret = 5 } },
        },
        .result = .qword,
    };
    try f.validate();
    const bindings = [_]struct { call_ref: ?ir.Ref }{.{ .call_ref = 5 }};
    const first = try Frame.analyze(a, a, f, &bindings, &.{}) orelse return error.MissingFrame;
    const choices = [_]bool{ false, true };
    for (choices) |swap| for (choices) |publish| {
        const second = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .data = 1 } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = if (publish) 0 else 2 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
        }, if (swap) &.{ 1, 0 } else &.{ 0, 1 }, 4);
        // Walk concrete argument orders until one repeats. Every visit to
        // A can terminate, or continue to B with that same first argument.
        var reachable = [2]bool{ false, false };
        var slot: usize = 0;
        while (!reachable[slot]) {
            reachable[slot] = true;
            if (swap) slot = 1 - slot;
        }
        for (choices) |keep| {
            const root = try analyze(a, &.{
                .{ .width = .qword, .kind = .{ .data = 2 } },
                .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
                .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
            }, &.{ 0, 1 }, if (keep) 2 else 0);
            const actual = try Frame.solve(a, testing.allocator, &.{
                .init(first, &.{&.{1}}),
                .init(second, &.{&.{0}}),
                .init(root, &.{&.{0}}),
            });
            for (actual[0..2]) |helper| {
                try testing.expect(helper.closed());
                for (reachable, 0..) |seen, i| try testing.expectEqual(publish and seen, helper.published(null).isSet(i));
            }
            try testing.expectEqual(reachable[1] and (publish or keep), actual[2].escapes);
        }
    };
}

test "a wide switch shares repeated transfers but preserves a last-arm publication" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Every arm writes four words. Only the final arm can store the third
    // input, and an unknown tag must include that possibility.
    const save = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 8, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 16, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 24, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
    }, &.{}, 6);
    const count = 129;
    var values: [4 + count * 2]ir.Value = undefined;
    var blocks: [count * 2 + 1]ir.Block = undefined;
    var bindings: [count]struct { call_ref: ?ir.Ref } = undefined;
    for (0..3) |i| values[i] = .{ .width = .qword, .kind = .{ .parameter = @intCast(i) } };
    values[3] = .{ .width = .byte, .kind = .{ .load = .{ .ptr = 0, .offset = 32 } } };
    for (0..count) |i| {
        const tag: ir.Ref = @intCast(4 + 2 * i);
        const b: ir.Ref = @intCast(2 * i);
        values[tag] = .{ .width = .byte, .kind = .{ .constant = i } };
        values[tag + 1] = .{ .width = .qword, .kind = .{ .call = .{ .start = if (i == count - 1) 2 else 0, .len = 2 } } };
        blocks[b] = .{ .end = tag + 1, .exit = .{ .branch = .{ .op = .eq, .signed = false, .lhs = 3, .rhs = tag, .yes = b + 1, .no = b + 2 } } };
        blocks[b + 1] = .{ .end = tag + 2, .exit = .{ .ret = tag + 1 } };
        bindings[i] = .{ .call_ref = tag + 1 };
    }
    blocks[2 * count] = .{ .end = values.len, .exit = .{ .ret = 0 } };
    const f: ir.Function = .{ .values = &values, .blocks = &blocks, .arguments = &.{ 0, 1, 0, 2 }, .result = .qword };
    try f.validate();
    const body = try Frame.analyze(a, a, f, &bindings, &.{}) orelse return error.MissingFrame;
    const targets: [count][]const usize = @splat(&.{0});
    const actual = try Frame.solve(a, testing.allocator, &.{ .init(save, &.{}), .init(body, &targets) });
    try testing.expect(actual[1].closed());
    const published = actual[1].published(null);
    try testing.expectEqual(2, published.count());
    try testing.expect(published.isSet(1) and published.isSet(2));
}

test "a wide recursive caller sees a publication discovered on the back edge" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fields = 257;
    var values: [fields + 3]ir.Value = undefined;
    values[0] = .{ .width = .qword, .kind = .{ .parameter = 0 } };
    values[1] = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } };
    for (0..fields) |i| values[i + 2] = .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = @intCast(i * 8), .value = 0 } } };
    values[fields + 2] = .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } };
    const wide = try analyze(a, &values, &.{ 0, 1 }, fields + 2);
    for ([_]ir.Ref{ 0, 1 }) |saved| {
        const back = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = saved } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        }, &.{0}, 3);
        const actual = try Frame.solve(a, testing.allocator, &.{ .init(wide, &.{&.{1}}), .init(back, &.{&.{0}}) });
        try testing.expectEqual(saved == 1, actual[0].escapes);
    }
}

test "repeated pointer fields preserve the last local escape and its caller-owned neighbor" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const words = 258;
    var values: [words + 4]ir.Value = undefined;
    values[0] = .{ .width = .qword, .kind = .{ .parameter = 0 } };
    values[1] = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } };
    values[2] = .{ .width = .qword, .kind = .{ .alloc = .{ .size = words * 8, .alignment = 8 } } };
    for (0..words) |i| values[3 + i] = .{ .width = .qword, .kind = .{ .store = .{
        .ptr = 2,
        .offset = @intCast(i * 8),
        .value = @intCast(i % 2),
    } } };
    for ([_]u32{ words - 2, words - 1 }) |word| {
        values[words + 3] = .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = word * 8 } } };
        const body = try analyze(a, &values, &.{}, words + 3);
        const actual = try Frame.solve(a, testing.allocator, &.{.init(body, &.{})});
        try testing.expectEqual(word == words - 2, actual[0].closed());
    }
}

test "dense copies preserve a local pointer in the last word and leave its neighbor private" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const words = 64;
    const paths = 17;
    const record: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = words * 8, .alignment = 8 } } };
    var values: [paths + 3 + paths * words + 3]ir.Value = undefined;
    for (0..paths) |i| values[i] = .{ .width = .qword, .kind = .{ .parameter = @intCast(i) } };
    @memset(values[paths..][0..3], record);
    for (0..words * paths) |i| values[paths + 3 + i] = .{ .width = .qword, .kind = .{ .store = .{
        .ptr = paths,
        .offset = @intCast(i / paths * 8),
        .value = @intCast(i % paths),
    } } };
    values[values.len - 3] = .{ .width = .qword, .kind = .{ .store = .{ .ptr = paths, .offset = 504, .value = paths + 1 } } };
    values[values.len - 2] = .{ .width = .qword, .kind = .{ .copy_bytes = .{ .dst = paths + 2, .src = paths, .bytes = words * 8 } } };
    for ([_]u32{ 496, 497, 504 }) |offset| {
        values[values.len - 1] = .{ .width = .qword, .kind = .{ .load = .{ .ptr = paths + 2, .offset = offset } } };
        const body = try analyze(a, &values, &.{}, values.len - 1);
        const actual = try Frame.solve(a, testing.allocator, &.{.init(body, &.{})});
        try testing.expect(!actual[0].unknown);
        try testing.expectEqual(offset == 496, actual[0].closed());
    }
}

test "a caller's last local survives both field widening and memory exhaustion" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fields = 257;
    const root = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 32768 + 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = (fields - 1) * 8, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
    }, &.{0}, 3);
    // The last store always wins. Either a widened destination or an
    // initial read of any field keeps the 257 writes within the budget.
    // A large displacement now has a lower bound. Use a bitwise operation
    // to lose the offset entirely without changing the actual address.
    for ([_]u32{ 32768, 0, 0 }, [_]u32{ 0, 0, 32768 }) |offset, first| {
        var values: [fields * 2 + 5]ir.Value = undefined;
        values[0] = .{ .width = .qword, .kind = .{ .parameter = 0 } };
        values[1] = .{ .width = .qword, .kind = .{ .alloc = .{ .size = offset + 8, .alignment = 8 } } };
        values[2] = .{ .width = .qword, .kind = .{ .constant = 0 } };
        values[3] = .{ .width = .qword, .kind = .{ .binary = .{ .op = .bit_or, .lhs = if (offset != 0) 1 else 0, .rhs = 2 } } };
        for (0..fields) |i| {
            const load = 4 + 2 * i;
            values[load] = .{ .width = .qword, .kind = .{ .load = .{ .ptr = if (i == 0 and first != 0) 3 else 0, .offset = if (i == 0) first else @intCast(i * 8) } } };
            values[load + 1] = .{ .width = .qword, .kind = .{ .store = .{ .ptr = if (offset != 0) 3 else 1, .offset = offset, .value = @intCast(load) } } };
        }
        values[values.len - 1] = .{ .width = .qword, .kind = .{ .load = .{ .ptr = 1, .offset = offset } } };
        const leaf = try analyze(a, &values, &.{}, values.len - 1);
        const actual = try Frame.solve(a, testing.allocator, &.{
            .init(leaf, &.{}),
            .init(root, &.{&.{0}}),
        });
        try testing.expectEqual(offset == 0 and first == 0, actual[0].unknown);
        try testing.expectEqual(offset != 0 or first != 0, actual[0].closed());
        try testing.expect(actual[1].escapes);
    }
}

const Use = enum { return_pointer, store_through };

fn nestedClosed(alias: bool, use: Use) bool {
    var global: ?*u8 = null;
    var local: ?*u8 = null;
    var other = &global;
    var slot: *?*u8 = undefined;
    const link = if (alias) &slot else &other;
    const arg = &link;
    var payload: u8 = 0;

    slot = &local;
    const loaded = arg.*.*;
    switch (use) {
        .return_pointer => return loaded != &local,
        .store_through => loaded.* = &payload,
    }
    return global == null;
}

fn checkNested(alias: bool, use: Use) !void {
    errdefer print("alias={} use={t}\n", .{ alias, use });
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const word: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } };
    const root = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .data = 0 } },
        word, // local
        word, // other
        word, // slot
        word, // link
        word, // payload
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 0, .value = if (alias) 3 else 2 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 4 } } },
    }, &.{ 4, 3, 1, 5 }, 8);
    // *slot = local; loaded = **link; return loaded or *loaded = payload.
    const values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .parameter = 2 } },
        .{ .width = .qword, .kind = .{ .parameter = 3 } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 2 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 5, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 6, .offset = 0, .value = 3 } } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
    };
    const leaf = switch (use) {
        .return_pointer => try analyze(a, values[0..7], &.{}, 6),
        .store_through => try analyze(a, &values, &.{}, 8),
    };
    const actual = try Frame.solve(a, testing.allocator, &.{
        .init(leaf, &.{}),
        .init(root, &.{&.{0}}),
    });
    try testing.expect(actual[0].closed());
    try testing.expectEqual(nestedClosed(alias, use), actual[1].closed());
}

test "returning a nested pointer observes a store through an aliased argument" {
    try checkNested(false, .return_pointer);
    try checkNested(true, .return_pointer);
}

test "storing through a nested pointer observes a store through an aliased argument" {
    try checkNested(false, .store_through);
    try checkNested(true, .store_through);
}

fn checkChain(depth: ir.Ref, cycle: bool, publish: bool) !void {
    errdefer print("depth={d} cycle={} publish={}\n", .{ depth, cycle, publish });
    // Execute the walk on concrete words. Only the payload and the caller's
    // output slot outlive the three links in the root frame.
    const Word = struct {
        const Self = @This();
        next: *Self,
    };
    var payload: Word = undefined;
    var tail: Word = undefined;
    var middle: Word = .{ .next = &tail };
    var head: Word = .{ .next = &middle };
    tail.next = if (cycle) &head else &payload;
    var loaded = &head;
    for (0..depth) |_| loaded = loaded.next;
    const out = if (publish) loaded else &payload;
    const result = if (publish) &payload else loaded;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const word: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } };
    const root = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } }, // payload
        .{ .width = .qword, .kind = .{ .parameter = 1 } }, // out
        word, // head
        word, // middle
        word, // tail
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = 3 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 4 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 0, .value = if (cycle) 2 else 0 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 3 } } },
    }, &.{ 2, 1, 0 }, 8);
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .parameter = 2 } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 3, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 4, .offset = 0 } } },
        undefined,
    };
    const last = 2 + depth;
    values[last + 1] = .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = if (publish) last else 2 } } };
    const leaf = try analyze(a, values[0 .. last + 2], &.{}, if (publish) 2 else last);
    const actual = try Frame.solve(a, testing.allocator, &.{
        .init(leaf, &.{}),
        .init(root, &.{&.{0}}),
    });
    try testing.expect(actual[0].closed());
    try testing.expect(!actual[1].unknown);
    try testing.expectEqual(out == &payload and result == &payload, actual[1].closed());
}

test "a third load can return the payload or publish a link back into the frame" {
    for ([_]ir.Ref{ 2, 3 }) |depth| {
        for ([_]bool{ false, true }) |cycle| {
            try checkChain(depth, cycle, false);
            try checkChain(depth, cycle, true);
        }
    }
}

fn checkCopy(bytes: u32, field: u32, load: u32) !void {
    errdefer print("copy {d}, pointer +{d}, load +{d}\n", .{ bytes, field, load });
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const buffer: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = @max(bytes, 880), .alignment = 8 } } };
    const body = try analyze(a, &.{
        buffer,
        buffer,
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = field, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .copy_bytes = .{ .src = 0, .dst = 1, .bytes = bytes } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 3, .offset = load } } },
    }, &.{}, 4);
    const actual = try Frame.solve(a, testing.allocator, &.{.init(body, &.{})});
    // Inspect each returned byte for a copied byte of the local pointer.
    const escapes = for (load..load + 8) |i| {
        if (i < bytes and i >= field and i < field + 8) break true;
    } else false;
    try testing.expect(!actual[0].unknown);
    try testing.expectEqual(!escapes, actual[0].closed());
}

test "indexed snapshot copies retain the last pointer and exclude earlier fields" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = 171 * 8;
    const buffer: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = bytes, .alignment = 8 } } };
    for ([_]u32{ 0, 24 }) |read| {
        const helper = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            buffer,
            .{ .width = .qword, .kind = .{ .copy_bytes = .{ .dst = 2, .src = 0, .bytes = bytes } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 2, .rhs = 1, .pointer_check = .offset } } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 32, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .constant = 8 } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 5, .rhs = 6 } } },
            .{ .width = .qword, .kind = .{ .copy_bytes = .{ .dst = 7, .src = 4, .bytes = 8 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 7, .rhs = 6 } } },
            .{ .width = .qword, .kind = .{ .copy_bytes = .{ .dst = 9, .src = 4, .bytes = 8 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 9, .rhs = 6 } } },
            .{ .width = .qword, .kind = .{ .copy_bytes = .{ .dst = 11, .src = 4, .bytes = 8 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 5, .offset = read } } },
        }, &.{}, 13);
        for ([_]ir.Ref{ 0, 1 }) |saved| {
            const caller = try analyze(a, &.{
                .{ .width = .qword, .kind = .{ .data = 0 } },
                buffer,
                .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = bytes - 8, .value = saved } } },
                .{ .width = .qword, .kind = .{ .constant = bytes - 8 } },
                .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
            }, &.{ 1, 3 }, 4);
            const actual = try Frame.solve(a, testing.allocator, &.{ .init(helper, &.{}), .init(caller, &.{&.{0}}) });
            try testing.expect(actual[0].closed());
            try testing.expectEqual(read == 0 or saved == 0, actual[1].closed());
        }
    }
}

test "a large copy keeps neighboring pointers separate" {
    try checkCopy(880, 0, 16);
    try checkCopy(880, 872, 872);
    try checkCopy(880, 7, 15);
    try checkCopy(880, 7, 14);
    try checkCopy(32776, 32768, 32760);
    try checkCopy(32776, 32768, 32761);
    try checkCopy(131072, 98304, 8);
    try checkCopy(131072, 98304, 98304);
    try checkCopy(std.math.maxInt(u32), 0, 0);
}

test "a copy includes pointer fragments up to its last byte" {
    try checkCopy(0, 0, 0);
    try checkCopy(7, 6, 6);
    try checkCopy(7, 7, 6);
    try checkCopy(9, 8, 8);
    try checkCopy(9, 7, 9);
}

test "word math moves operand contents across limbs without publishing storage or status" {
    const word: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 32, .alignment = 8 } } };
    for ([_]bool{ false, true }) |swap| for ([_]bool{ false, true }) |address| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        // Multiply a low word by 2^128. The third limb must reproduce
        // that word, while the overflow flag is always zero.
        const values = [_]ir.Value{
            word,
            word,
            word,
            .{ .width = .qword, .kind = .{ .constant = 1 } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = if (address) 0 else 3 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 8, .value = 4 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 16, .value = 4 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 24, .value = 4 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 4 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 8, .value = 4 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 16, .value = 3 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 24, .value = 4 } } },
            .{ .width = .qword, .kind = .{ .word_math = .{
                .args = if (swap) .{ 2, 1, 0 } else .{ 2, 0, 1 },
                .plan = .{ .bits = 256, .signed = false, .op = .mul_overflow },
            } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = 16 } } },
        };
        const status = try analyze(a, &values, &.{}, values.len - 2);
        const product = try analyze(a, &values, &.{}, values.len - 1);
        const actual = try Frame.solve(a, testing.allocator, &.{
            .init(status, &.{}),
            .init(product, &.{}),
        });
        try testing.expect(actual[0].closed());
        try testing.expect(!actual[1].unknown);
        try testing.expectEqual(!address, actual[1].closed());
    };
}

test "restoring an advanced cursor cannot expose a preceding pointer" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const advance = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 2, .rhs = 1, .pointer_check = .offset } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 3 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 2 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 6, .offset = 0 } } },
    }, &.{}, 7);
    for ([_]u32{ 8, 9, 24 }) |field| {
        const caller = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 32, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = field, .value = 1 } } },
            .{ .width = .qword, .kind = .{ .constant = 16 } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 1, .rhs = 3 } } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 5, .offset = 0, .value = 4 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
        }, &.{ 5, 0 }, 7);
        const actual = try Frame.solve(a, testing.allocator, &.{ .init(advance, &.{}), .init(caller, &.{&.{0}}) });
        try testing.expectEqual(field == 8, actual[1].closed());
    }
}

test "an indexed read through a tail slice cannot publish a preceding pointer" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const reader = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 1, .pointer_check = .offset } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = 0 } } },
    }, &.{}, 3);
    // The caller passes bytes 16..32. Even a single byte of the local
    // pointer in that span must keep the frame open.
    for ([_]u32{ 0, 8, 9, 16, 24 }) |field| {
        const caller = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 32, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = field, .value = 1 } } },
            .{ .width = .qword, .kind = .{ .constant = 16 } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 1, .rhs = 3 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
        }, &.{ 4, 0 }, 5);
        const actual = try Frame.solve(a, testing.allocator, &.{ .init(reader, &.{}), .init(caller, &.{&.{0}}) });
        try testing.expect(!actual[1].unknown);
        try testing.expectEqual(field + 8 <= 16, actual[1].closed());
    }
}

test "an indexed pointer in a copied array escapes only from the selected field" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const count = 24;
    const stride = 16;
    const buffer: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = count * stride, .alignment = 8 } } };
    const helper = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        buffer,
        .{ .width = .qword, .kind = .{ .copy_bytes = .{ .src = 0, .dst = 2, .bytes = count * stride } } },
        .{ .width = .qword, .kind = .{ .constant = stride } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .mul, .lhs = 1, .rhs = 4 } } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 2, .rhs = 5 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 6, .offset = 8 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 7, .offset = 0, .value = 7 } } },
    }, &.{}, 7);
    // The helper returns the second pointer of any element. Move the
    // caller's only local pointer between the two fields of the last one.
    for ([_]u32{ 0, 8 }) |field| {
        const caller = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            buffer,
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = (count - 1) * stride + field, .value = 1 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
        }, &.{ 1, 0 }, 3);
        const actual = try Frame.solve(a, testing.allocator, &.{
            .init(helper, &.{}),
            .init(caller, &.{&.{0}}),
        });
        try testing.expect(actual[0].closed());
        try testing.expect(!actual[1].unknown);
        try testing.expectEqual(field == 0, actual[1].closed());
    }
}

test "large copies through a pointer and its descendants retain both destinations" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = 256 * 8;
    // Two copies of every word plus the return used to exhaust the summary.
    const helper = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = 32768 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 3, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .copy_bytes = .{ .src = 1, .dst = 3, .bytes = bytes } } },
        .{ .width = .qword, .kind = .{ .copy_bytes = .{ .src = 1, .dst = 4, .bytes = bytes } } },
        .{ .width = .qword, .kind = .{ .data = 0 } },
    }, &.{}, 7);
    const buffer: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = bytes, .alignment = 8 } } };
    for ([_]ir.Ref{ 0, 1, 2 }) |external| {
        const caller = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .data = 0 } },
            buffer,
            buffer,
            buffer,
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 32776, .alignment = 8 } } },
            buffer,
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 5, .offset = 0, .value = 4 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 32768, .value = if (external == 1) 0 else 1 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = if (external == 2) 0 else 2 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = bytes - 8, .value = 3 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
        }, &.{ 5, 3 }, 10);
        const actual = try Frame.solve(a, testing.allocator, &.{ .init(helper, &.{}), .init(caller, &.{&.{0}}) });
        try testing.expect(actual[0].closed());
        try testing.expect(!actual[1].unknown);
        try testing.expectEqual(external == 0, actual[1].closed());
    }
}

test "indirect stores to many fields preserve the last source loan" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const count = 144;
    var values: [3 + count * 9]ir.Value = undefined;
    values[0] = .{ .width = .qword, .kind = .{ .parameter = 0 } };
    values[1] = .{ .width = .qword, .kind = .{ .parameter = 1 } };
    values[2] = .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } };
    for (0..count) |i| {
        const src: ir.Ref = @intCast(3 + i * 9);
        values[src] = .{ .width = .qword, .kind = .{ .load = .{ .ptr = 1, .offset = @intCast(i * 8) } } };
        for (0..8) |j| values[src + 1 + j] = .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = @intCast(j * 8), .value = src } } };
    }
    const helper = try analyze(a, &values, &.{}, 2);
    for ([_]ir.Ref{ 0, 1 }) |saved| {
        const caller = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .data = 1 } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = count * 8, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = (count - 1) * 8, .value = saved } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
        }, &.{ 0, 1 }, 3);
        const actual = try Frame.solve(a, testing.allocator, &.{ .init(helper, &.{}), .init(caller, &.{&.{0}}) });
        try testing.expect(actual[0].closed());
        try testing.expectEqual(saved == 0, actual[1].closed());
    }
}

test "three wide input copies publish the last word but not the source address" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = 192 * 8;
    const helper = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .parameter = 2 } },
        .{ .width = .qword, .kind = .{ .data = 0 } },
        .{ .width = .qword, .kind = .{ .copy_bytes = .{ .src = 0, .dst = 3, .bytes = bytes } } },
        .{ .width = .qword, .kind = .{ .copy_bytes = .{ .src = 1, .dst = 3, .bytes = bytes } } },
        .{ .width = .qword, .kind = .{ .copy_bytes = .{ .src = 2, .dst = 3, .bytes = bytes } } },
    }, &.{}, 3);
    for ([_]ir.Ref{ 0, 1 }) |saved| {
        const caller = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .data = 1 } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = bytes, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = bytes - 8, .value = saved } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 3 } } },
        }, &.{ 0, 0, 1 }, 3);
        const actual = try Frame.solve(a, testing.allocator, &.{ .init(helper, &.{}), .init(caller, &.{&.{0}}) });
        try testing.expectEqual(saved == 0, actual[1].closed());
    }
}

test "a fifth snapshot publishes the last word only with an external destination" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = 2048;
    var values: [11]ir.Value = undefined;
    for (0..6) |i| values[i] = .{ .width = .qword, .kind = .{ .parameter = @intCast(i) } };
    for (1..6) |i| values[5 + i] = .{ .width = .qword, .kind = .{ .copy_bytes = .{ .src = 0, .dst = @intCast(i), .bytes = bytes } } };
    const helper = try analyze(a, &values, &.{}, 1);
    const buffer: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = bytes, .alignment = 8 } } };
    for ([_]ir.Ref{ 0, 2 }) |last| {
        const caller = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            buffer,
            buffer,
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = bytes - 8, .value = 1 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 6 } } },
        }, &.{ 1, 2, 2, 2, 2, last }, 0);
        const actual = try Frame.solve(a, testing.allocator, &.{ .init(helper, &.{}), .init(caller, &.{&.{0}}) });
        try testing.expect(actual[0].closed());
        try testing.expectEqual(last == 2, actual[1].closed());
    }
}

test "two adjacent input snapshots distinguish their last words" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = 2048;
    const buffer: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = bytes, .alignment = 8 } } };
    const helper = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 2 * bytes, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .copy_bytes = .{ .src = 0, .dst = 2, .bytes = bytes } } },
        .{ .width = .qword, .kind = .{ .constant = bytes } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 2, .rhs = 4, .pointer_check = .offset } } },
        .{ .width = .qword, .kind = .{ .copy_bytes = .{ .src = 1, .dst = 5, .bytes = bytes } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = 2 * bytes - 8 } } },
    }, &.{}, 7);
    for ([_]ir.Ref{ 0, 1 }) |source| {
        const caller = try analyze(a, &.{
            buffer,
            buffer,
            buffer,
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = source, .offset = bytes - 8, .value = 2 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
        }, &.{ 0, 1 }, 4);
        const actual = try Frame.solve(a, testing.allocator, &.{ .init(helper, &.{}), .init(caller, &.{&.{0}}) });
        try testing.expect(actual[0].closed());
        try testing.expectEqual(source == 0, actual[1].closed());
    }
}

test "a helper copies the caller's pointer only into the corresponding field" {
    for ([_]u32{ 880, 880, 7, std.math.maxInt(u32) }, [_]u32{ 16, 0, 0, 0 }) |bytes, load| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const buffer: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = @max(bytes, 880), .alignment = 8 } } };
        const caller = try analyze(a, &.{
            buffer,
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 0 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        }, &.{0}, 2);
        const helper = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            buffer,
            .{ .width = .qword, .kind = .{ .copy_bytes = .{ .src = 0, .dst = 1, .bytes = bytes } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 1, .offset = load } } },
        }, &.{}, 3);
        const actual = try Frame.solve(a, testing.allocator, &.{
            .init(helper, &.{}),
            .init(caller, &.{&.{0}}),
        });
        try testing.expect(actual[0].closed());
        try testing.expect(!actual[1].unknown);
        try testing.expectEqual(load == 16, actual[1].closed());
    }
}

fn allocatorCall(a: Allocator, method: Callbacks.AllocatorMethod, values: []const ir.Value, args: []const ir.Ref, result: ir.Ref) !*const Frame {
    const f: ir.Function = .{
        .values = values,
        .arguments = args,
        .blocks = &.{.{ .end = @intCast(values.len), .exit = .{ .ret = result } }},
        .result = .qword,
    };
    try f.validate();
    const bindings: []const struct { call_ref: ?ir.Ref } = &.{};
    return try Frame.analyze(a, a, f, bindings, &.{.{ .shape = null, .guarded = true, .auto = true, .allocator = method }}) orelse error.MissingFrame;
}

test "Allocator.free requires one handle, the free slot and five arguments, and only trusts library targets" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const save = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
    }, &.{}, 3);
    const Case = enum { standard, other_handle, other_slot, short, custom, unresolved, missing_body };
    for (std.enums.values(Case)) |case| for ([_]Place{ .local, .caller }) |buffer| {
        errdefer print("case={t} buffer={t}\n", .{ case, buffer });
        const slot: u32 = if (case == .other_slot) @offsetOf(Allocator.VTable, "resize") else @offsetOf(Allocator.VTable, "free");
        const len: u8 = if (case == .short) 4 else 5;
        const args = [_]ir.Ref{ 3, if (buffer == .local) 6 else 2, 7, 7, 7 };
        const root = try allocatorCall(a, .free, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .parameter = 2 } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = if (case == .other_handle) 1 else 0, .offset = 8 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 4, .offset = slot } } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .constant = 0 } },
            .{ .width = .qword, .kind = .{ .call = .{ .target = 5, .start = 0, .len = len } } },
        }, args[0..len], 7);
        const targets: []const usize = switch (case) {
            .custom => &.{ 0, 1 },
            .unresolved => &.{},
            .missing_body => &.{2},
            else => &.{0},
        };
        const actual = try Frame.solve(a, testing.allocator, &.{
            .{ .body = null, .library = true, .targets = &.{} },
            .init(save, &.{}),
            .init(null, &.{}),
            .init(root, &.{targets}),
        });
        // Without the library contract, *ctx = buffer is a possible execution.
        var caller: ?Place = null;
        if (case != .standard) caller = buffer;
        try testing.expect(!actual[3].unknown);
        try testing.expectEqual(caller != .local, actual[3].closed());
    };
}

test "a guarded helper can store an arena handle in the arena's own allocation" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The factory writes the receiver into the caller's allocator record.
    const factory = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
        .{ .width = .qword, .kind = .{ .data = 0 } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 8, .value = 4 } } },
    }, &.{}, 3);
    const pool = try analyze(a, &.{.{ .width = .qword, .kind = .{ .parameter = 0 } }}, &.{}, 0);
    const buffer: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } };
    const f: ir.Function = .{
        .values = &.{
            buffer,
            buffer,
            buffer,
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 2, .len = 2 } } },
        },
        .arguments = &.{ 0, 1, 1, 2 },
        .blocks = &.{.{ .end = 5, .exit = .{ .ret = 4 } }},
        .result = .qword,
    };
    try f.validate();
    const bindings: []const struct { call_ref: ?ir.Ref } = &.{ .{ .call_ref = 3 }, .{ .call_ref = 4 } };
    const caller = try Frame.analyze(a, a, f, bindings, &.{}) orelse return error.MissingFrame;
    const Case = enum { own, unrelated, global, return_handle, return_clean };
    for (std.enums.values(Case)) |case| {
        errdefer print("case={t}\n", .{case});
        const stored: ir.Ref = switch (case) {
            .unrelated => 1,
            .return_clean => 5,
            else => 2,
        };
        const helper = try allocatorCall(a, .alloc, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .parameter = 1 } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 8 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 3, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .constant = 1 } },
            .{ .width = .qword, .kind = .{ .call = .{ .target = 4, .start = 0, .len = 4 } } },
            .{ .width = .qword, .kind = .{ .data = 0 } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = if (case == .global) 7 else 6, .offset = 0, .value = stored } } },
        }, &.{ 2, 5, 5, 5 }, if (case == .return_clean or case == .return_handle) 6 else 5);
        // Replay the same bodies after changing each target and restoring it.
        const Target = enum { arena, other_factory, custom };
        for ([_]Target{ .arena, .other_factory, .custom, .arena }) |target| {
            const actual = try Frame.solve(a, testing.allocator, &.{
                .{ .body = null, .library = target != .custom, .targets = &.{} },
                .{ .body = factory, .library = true, .targets = &.{}, .allocator_factory = if (target != .other_factory) .arena else .none },
                .init(helper, &.{&.{0}}),
                .init(caller, &.{ &.{1}, &.{2} }),
            });
            const clean = case == .return_clean and target != .custom;
            try testing.expectEqual(clean or (case == .own and target == .arena), actual[3].consumes(false));
            try testing.expectEqual(clean, actual[3].closed());
        }
        // A second compatible callback returns its own inline buffer. Only
        // a known library table excludes that route back to the stack.
        if (case != .return_clean) continue;
        var replaced = f;
        replaced.values = f.values[0..3] ++ &[_]ir.Value{
            f.values[3],
            .{ .width = .qword, .kind = .{ .data = 1 } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 8, .value = 4 } } },
            f.values[4],
        };
        replaced.blocks = &.{.{ .end = 7, .exit = .{ .ret = 6 } }};
        try replaced.validate();
        const changed = try Frame.analyze(a, a, replaced, @as(@TypeOf(bindings), &.{ .{ .call_ref = 3 }, .{ .call_ref = 6 } }), &.{}) orelse return error.MissingFrame;
        for (std.enums.values(@FieldType(Frame.Node, "allocator_factory"))) |kind| {
            const actual = try Frame.solve(a, testing.allocator, &.{
                .{ .body = null, .library = true, .targets = &.{} },
                .{ .body = factory, .library = kind != .none, .targets = &.{}, .allocator_factory = kind },
                .init(helper, &.{&.{ 0, 4 }}),
                .init(caller, &.{ &.{1}, &.{2} }),
                .init(pool, &.{}),
                .init(changed, &.{ &.{1}, &.{2} }),
            });
            try testing.expectEqual(kind != .none, actual[3].closed());
            try testing.expect(!actual[5].closed());
        }
    }
}

test "Allocator.alloc can return a pointer into the buffer supplied by its caller" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The handle and context die here. Only the backing buffer outlives them.
    const helper = try allocatorCall(a, .alloc, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 3, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .data = 0 } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 8, .value = 6 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 3, .offset = 8 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 8, .offset = @offsetOf(Allocator.VTable, "alloc") } } },
        .{ .width = .qword, .kind = .{ .constant = 1 } },
        .{ .width = .qword, .kind = .{ .call = .{ .target = 9, .start = 0, .len = 4 } } },
    }, &.{ 5, 10, 10, 10 }, 11);
    for ([_]Place{ .local, .caller }) |buffer| {
        const root = try analyze(a, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        }, &.{if (buffer == .local) 1 else 0}, 2);
        const actual = try Frame.solve(a, testing.allocator, &.{
            .{ .body = null, .library = true, .targets = &.{} },
            .init(helper, &.{&.{0}}),
            .init(root, &.{&.{1}}),
        });
        try testing.expect(actual[1].closed());
        try testing.expectEqual(buffer != .local, actual[2].closed());
    }
}

test "advancing an allocated cursor in place converges without losing a late local" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]bool{ false, true }) |publish| {
        const body = try allocatorCall(a, .alloc, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 8 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .constant = 64 } },
            .{ .width = .qword, .kind = .{ .call = .{ .target = 3, .start = 0, .len = 4 } } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 6, .offset = 0, .value = 5 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 6, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .constant = 1 } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 8, .rhs = 9, .pointer_check = .offset } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 6, .offset = 0, .value = 10 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 6, .offset = if (publish) 0 else 8, .value = 6 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 6, .offset = 0 } } },
        }, &.{ 1, 4, 4, 4 }, 13);
        const actual = try Frame.solve(a, testing.allocator, &.{
            .{ .body = null, .library = true, .targets = &.{} },
            .init(body, &.{&.{0}}),
        });
        try testing.expect(!actual[1].unknown);
        try testing.expectEqual(!publish, actual[1].closed());
    }
}

test "a header points into its own extent on both stack and fallback paths" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const up = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .constant = 1 } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .sub, .lhs = 1, .rhs = 2 } } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 3 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
    }, &.{ 4, 1 }, 5);
    const down = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .constant = 1 } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .sub, .lhs = 1, .rhs = 2 } } },
        .{ .width = .qword, .kind = .{ .constant = std.math.maxInt(u64) } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .xor, .lhs = 3, .rhs = 4 } } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .bit_and, .lhs = 0, .rhs = 5 } } },
    }, &.{}, 6);
    const edited = try analyze(a, &.{.{ .width = .qword, .kind = .{ .constant = 8 } }}, &.{}, 0);
    const Case = enum { self, separate, raw_buffer, publish, reload, payload, overlap, raw_load };
    for (std.enums.values(Case)) |case| {
        errdefer print("case={t}\n", .{case});
        const values = [_]ir.Value{
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 128, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 0 } } },
            .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 1 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 3, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 3, .offset = 8 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 6, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .constant = 32 } },
            .{ .width = .qword, .kind = .{ .call = .{ .target = 7, .start = 0, .len = 4 } } },
            .{ .width = .qword, .kind = .{ .call = .{ .target = 7, .start = 0, .len = 4 } } },
            .{ .width = .qword, .kind = .{ .constant = if (case == .overlap) 8 else 16 } },
            .{ .width = .qword, .kind = .{ .constant = 8 } },
            .{ .width = .qword, .kind = .{ .call = .{ .start = 4, .len = 2 } } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = switch (case) {
                .separate => 10,
                .raw_buffer => 0,
                else => 9,
            }, .rhs = 13, .pointer_check = .offset } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 9, .offset = 8, .value = 14 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 9, .offset = 8 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = if (case == .raw_load) 0 else 16, .offset = if (case == .raw_load) 8 else 0 } } },
        };
        const f: ir.Function = .{
            .values = &values,
            .arguments = &.{ 5, 8, 8, 8, 11, 12 },
            .blocks = &.{.{ .end = values.len, .exit = .{ .ret = switch (case) {
                .publish => 9,
                .reload => 16,
                .payload, .overlap, .raw_load => 17,
                else => 8,
            } } }},
            .result = .qword,
        };
        try f.validate();
        const bindings: []const struct { call_ref: ?ir.Ref } = &.{.{ .call_ref = 13 }};
        const call: Callbacks.Call = .{ .shape = null, .guarded = true, .auto = true, .allocator = .alloc };
        const root = try Frame.analyze(a, a, f, bindings, &.{ call, call }) orelse return error.MissingFrame;
        for ([_]*const Frame{ down, edited, down }) |round| {
            const actual = try Frame.solve(a, testing.allocator, &.{
                .{ .body = null, .library = true, .targets = &.{} },
                .init(root, &.{ &.{0}, &.{0}, &.{2} }),
                .init(up, &.{&.{3}}),
                .init(round, &.{}),
            });
            try testing.expect(!actual[1].unknown);
            try testing.expectEqual(case == .self or (case == .payload and round == down), actual[1].closed());
        }
    }
}

test "a private allocation may hold a stack-backed pointer until the table is published" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A handle points at a context containing the caller's stack buffer.
    const root = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
    }, &.{3}, 5);
    for ([_]bool{ false, true }) |publish| {
        const values = [_]ir.Value{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 8 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = @offsetOf(Allocator.VTable, "alloc") } } },
            .{ .width = .qword, .kind = .{ .constant = 16 } },
            .{ .width = .qword, .kind = .{ .call = .{ .target = 3, .start = 0, .len = 4 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 5, .offset = 0, .value = 5 } } },
            .{ .width = .qword, .kind = .{ .data = 0 } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 7, .offset = 0, .value = 5 } } },
        };
        const helper = try allocatorCall(a, .alloc, values[0..if (publish) values.len else 7], &.{ 1, 4, 4, 4 }, 4);
        const actual = try Frame.solve(a, testing.allocator, &.{
            .{ .body = null, .library = true, .targets = &.{} },
            .{ .body = helper, .library = false, .allocator_input = true, .targets = &.{&.{0}} },
            .init(root, &.{&.{1}}),
        });
        try testing.expectEqual(!publish, actual[2].closed());
        if (publish) {
            try testing.expect(!actual[2].closesCall(root, 0));
            // The same publication can close over a global handle, but an
            // incoming handle may still point at its caller's stack buffer.
            for ([_]ir.Ref{ 0, 1 }) |handle| {
                const caller = try analyze(a, &.{
                    .{ .width = .qword, .kind = .{ .parameter = 0 } },
                    .{ .width = .qword, .kind = .{ .data = 1 } },
                    .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
                }, &.{handle}, 2);
                const summaries = try Frame.solve(a, testing.allocator, &.{
                    .{ .body = null, .library = true, .targets = &.{} },
                    .init(helper, &.{&.{0}}),
                    .init(caller, &.{&.{1}}),
                });
                try testing.expectEqual(handle == 1, summaries[2].closesCall(caller, 0));
            }
        }
    }
    // Without a private-table proof the caller has to substitute the
    // backing alternatives. A second store of the raw buffer through the
    // same field must not inherit the first store's shared-base fact.
    for ([_]bool{ false, true }) |overwrite| {
        const values = [_]ir.Value{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 8 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .constant = 16 } },
            .{ .width = .qword, .kind = .{ .call = .{ .target = 3, .start = 0, .len = 4 } } },
            .{ .width = .qword, .kind = .{ .constant = 8 } },
            .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 5, .rhs = 6, .pointer_check = .offset } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 5, .offset = 0, .value = 7 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 1, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .store = .{ .ptr = 5, .offset = 0, .value = 9 } } },
        };
        const helper = try allocatorCall(a, .alloc, values[0..if (overwrite) values.len else 9], &.{ 1, 4, 4, 4 }, 4);
        const actual = try Frame.solve(a, testing.allocator, &.{
            .{ .body = null, .library = true, .targets = &.{} },
            .init(helper, &.{&.{0}}),
            .init(root, &.{&.{1}}),
        });
        try testing.expectEqual(!overwrite, actual[2].closed());
    }
}

test "a wrapped allocator's buffer and the word read from it have different lifetimes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const wrap = try analyze(a, &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 0 } } },
    }, &.{}, 1);
    const Result = enum { buffer, external_word, local_word };
    for (std.enums.values(Result)) |result| {
        errdefer print("result={t}\n", .{result});
        const get = try allocatorCall(a, .alloc, &.{
            .{ .width = .qword, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 8 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = 0 } } },
            .{ .width = .qword, .kind = .{ .constant = 8 } },
            .{ .width = .qword, .kind = .{ .call = .{ .target = 3, .start = 0, .len = 4 } } },
            .{ .width = .qword, .kind = .{ .load = .{ .ptr = 5, .offset = 0 } } },
        }, &.{ 1, 4, 4, 4 }, if (result == .buffer) 5 else 6);
        // handle -> wrapper -> pool -> buffer -> word
        const slot: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } };
        const f: ir.Function = .{
            .values = &.{
                .{ .width = .qword, .kind = .{ .parameter = 0 } },
                slot,
                slot,
                slot,
                slot,
                slot,
                .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = if (result == .local_word) 1 else 0 } } },
                .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 2 } } },
                .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
                .{ .width = .qword, .kind = .{ .store = .{ .ptr = 5, .offset = 0, .value = 4 } } },
                .{ .width = .qword, .kind = .{ .call = .{ .start = 2, .len = 1 } } },
            },
            .arguments = &.{ 3, 4, 5 },
            .blocks = &.{.{ .end = 11, .exit = .{ .ret = 10 } }},
            .result = .qword,
        };
        try f.validate();
        const bindings: []const struct { call_ref: ?ir.Ref } = &.{ .{ .call_ref = 8 }, .{ .call_ref = 10 } };
        const root = try Frame.analyze(a, a, f, bindings, &.{}) orelse return error.MissingFrame;
        const actual = try Frame.solve(a, testing.allocator, &.{
            .{ .body = null, .library = true, .targets = &.{} },
            .{ .body = wrap, .library = false, .allocator_wrapper = 1, .targets = &.{} },
            .init(get, &.{&.{0}}),
            .init(root, &.{ &.{1}, &.{2} }),
        });
        try testing.expectEqual(result == .external_word, actual[3].closed());
    }
}
