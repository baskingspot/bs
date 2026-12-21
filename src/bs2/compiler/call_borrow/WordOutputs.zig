//! Index the emitted prefix once, on demand. A word can cross other calls
//! and stores only if its address stayed private from allocation to read.

const std = @import("std");

const ir = @import("ir");

const WordOutputs = @This();

const Slot = struct {
    binding: ?usize = null,
    uses: u2 = 0,
    private: bool = true,
    poisoned: usize = 0,
    first_load: usize = std.math.maxInt(usize),
};

slots: std.AutoHashMapUnmanaged(ir.Ref, Slot) = .empty,
values_seen: usize = 0,
args_seen: usize = 0,
bindings_seen: usize = 0,
// An unknown effect ends all proofs. A direct call or unrelated store
// ends only the short proof that starts at the writer.
barrier: usize = 0,
effect: usize = 0,

// Poison returns its destination. A second level already ends the proof
// because only poisoning a direct allocation is transparent.
fn address(values: []const ir.Value, ref: ir.Ref) ir.Ref {
    return switch (values[ref].kind) {
        .poison => |fill| fill.dst,
        else => ref,
    };
}

fn expose(w: *WordOutputs, values: []const ir.Value, ref: ir.Ref) void {
    if (w.slots.getPtr(address(values, ref))) |slot| slot.private = false;
}

pub fn advance(w: *WordOutputs, arena: std.mem.Allocator, values: []const ir.Value, args: []const ir.Ref, bindings: anytype) !void {
    for (values[w.values_seen..], w.values_seen..) |v, i| switch (v.kind) {
        .constant => {},
        .alloc => |a| if (a.scalar) try w.slots.put(arena, @intCast(i), .{}),
        .poison => |fill| {
            if (values[fill.dst].kind != .alloc) w.barrier = i + 1;
            w.expose(values, fill.bytes);
            if (w.slots.getPtr(fill.dst)) |slot| slot.poisoned = i + 1;
        },
        .load => |load| if (w.slots.getPtr(address(values, load.ptr))) |slot| {
            slot.first_load = @min(slot.first_load, i);
        },
        .store => |store| {
            w.effect = i + 1;
            w.expose(values, store.ptr);
            w.expose(values, store.value);
        },
        .binary => |op| {
            w.expose(values, op.lhs);
            w.expose(values, op.rhs);
        },
        .shift => |op| {
            w.expose(values, op.operand);
            w.expose(values, op.count);
        },
        .copy, .widen, .widen_signed => |ref| w.expose(values, ref),
        .narrow => |op| w.expose(values, op.operand),
        .call => |call| {
            if (call.target != null or call.abi.extended_result != null) w.barrier = i + 1;
            w.effect = i + 1;
        },
        else => w.barrier = i + 1,
    };
    for (args[w.args_seen..]) |arg| if (w.slots.getPtr(address(values, arg))) |slot| {
        slot.uses +|= 1;
    };
    for (bindings[w.bindings_seen..], w.bindings_seen..) |*binding, index| {
        const ref = binding.call_ref orelse continue;
        if (values[ref].kind != .call) continue;
        const call = values[ref].kind.call;
        for (args[call.start..][0..call.len]) |arg| if (w.slots.getPtr(arg)) |slot| {
            slot.binding = index;
        };
    }
    w.values_seen = values.len;
    w.args_seen = args.len;
    w.bindings_seen = bindings.len;
}

pub fn writer(w: *const WordOutputs, ref: ir.Ref, start: ir.Ref, bindings: anytype) ?usize {
    const slot = w.slots.get(ref) orelse return null;
    const index = slot.binding orelse return null;
    const binding = &bindings[index];
    const after = if (binding.try_split != null) start else binding.call_ref.? + 1;
    if (after < w.barrier or after < slot.poisoned) return null;
    if (binding.try_split == null and (after <= start or slot.uses != 1 or slot.first_load < after)) return null;
    if (after < w.effect and (binding.try_split != null or ref < start or ref < w.barrier or !slot.private)) return null;
    return index;
}

pub fn rewind(w: *WordOutputs, len: usize) void {
    if (w.values_seen <= len) return;
    w.slots.clearRetainingCapacity();
    w.* = .{ .slots = w.slots };
}

// In an expansion there is no call to summarize. Follow only paths still
// missing a full store. The loop's return/break flags and switch tags can
// exclude paths even when the store and read occur in different iterations.
const Tags = u64;
const any_tag = std.math.maxInt(Tags);

fn tag(value: u64) Tags {
    return if (value < 64) @as(Tags, 1) << @intCast(value) else any_tag;
}

const Path = struct {
    ref: ?ir.Ref = null,
    tags: Tags = 0,

    fn include(p: *Path, ref: ?ir.Ref, tags: Tags) void {
        if (tags == 0) return;
        if (p.tags == 0) p.ref = ref;
        if (p.ref != ref) p.* = .{ .tags = any_tag } else p.tags |= tags;
    }

    fn possible(p: Path, facts: []const Tags, ref: ir.Ref) Tags {
        return if (p.ref == ref) p.tags else facts[ref];
    }
};

pub fn expanded(arena: std.mem.Allocator, values: []const ir.Value, blocks: []const ir.Block, args: []const ir.Ref, slot: ir.Ref, width: ir.Width) !bool {
    // Only exact private stores count. A later discard or an alias could
    // invalidate a store even on a path we stopped following.
    if (std.mem.findScalar(ir.Ref, args, slot) != null) return false;
    var stored = false;
    var poisoned = false;
    for (values[slot..]) |v| switch (v.kind) {
        .alloc, .constant, .data, .merge, .loop_param, .load, .trace_push, .trace_restore, .trace_save, .bounds, .overflow, .check_overflow => {},
        .store => |st| {
            if (st.value == slot) return false;
            if (st.ptr == slot) {
                if (st.offset != 0 or v.width != width) return false;
                stored = true;
            }
        },
        .poison => |p| if (p.dst == slot) {
            if (poisoned or stored or p.local != null) return false;
            poisoned = true;
        },
        .binary => |b| if (b.lhs == slot or b.rhs == slot) return false,
        .shift => |b| if (b.operand == slot or b.count == slot) return false,
        .narrow => |n| if (n.operand == slot) return false,
        .copy, .widen, .widen_signed => |r| if (r == slot) return false,
        .copy_bytes => |c| if (c.dst == slot or c.src == slot) return false,
        .call => |c| if (c.target == slot or c.abi.extended_result != null) return false,
        else => return false,
    };
    if (!stored) return false;
    const origin = for (blocks, 0..) |b, i| {
        if (b.end > slot) break i;
    } else blocks.len;
    for (blocks[origin..]) |b| if (b.exit == .jump and b.exit.jump.len == 1 and b.exit.jump.value == slot) return false;
    const incoming = try arena.alloc(Path, blocks.len + 1);
    defer arena.free(incoming);
    const facts = try arena.alloc(Tags, values.len);
    defer arena.free(facts);
    for (values, facts, 0..) |v, *set, i| set.* = switch (v.kind) {
        .constant => |c| tag(c),
        // The prefix doesn't include the inputs of earlier joins, or the
        // future back edges of a loop whose body is still being lowered.
        .merge => if (i < slot) any_tag else 0,
        .loop_param => |p| if (i < slot or p.back == 0) any_tag else 0,
        else => any_tag,
    };
    // Back edges only add possibilities. Give up rather than rely on a
    // partial fixed point if the loop has a long chain of states.
    for (0..64) |_| {
        @memset(incoming, .{});
        incoming[origin].tags = any_tag;
        var changed = false;
        var first: usize = slot;
        for (origin..blocks.len + 1) |i| {
            const path = incoming[i];
            const end = if (i == blocks.len) values.len else blocks[i].end;
            defer first = end;
            if (path.tags == 0) continue;
            for (values[first..end]) |v| switch (v.kind) {
                .store => |st| if (st.ptr == slot) break,
                .load => |l| if (l.ptr == slot) return false,
                else => {},
            } else {
                if (i == blocks.len) return false;
                switch (blocks[i].exit) {
                    .ret, .trap => {},
                    .branch => |b| {
                        const lhs = path.possible(facts, b.lhs);
                        const rhs = facts[b.rhs];
                        if ((b.op == .eq or b.op == .neq) and lhs != any_tag and @popCount(rhs) == 1) {
                            incoming[if (b.op == .eq) b.yes else b.no].include(b.lhs, lhs & rhs);
                            incoming[if (b.op == .eq) b.no else b.yes].include(b.lhs, lhs & ~rhs);
                        } else {
                            incoming[b.yes].include(null, any_tag);
                            incoming[b.no].include(null, any_tag);
                        }
                    },
                    .jump => |j| {
                        if (j.target == 0) continue; // open arm
                        const base = blocks[j.target - 1].end;
                        for (0..j.len) |k| {
                            const arg = if (j.len == 1) j.value else args[j.value + k];
                            facts[base + k] |= path.possible(facts, arg);
                        }
                        incoming[j.target].include(null, any_tag);
                    },
                    .enter, .repeat => |t| {
                        if (t.target <= origin) continue;
                        const base = blocks[t.target - 1].end;
                        for (args[t.start..][0..t.len], 0..) |arg, k| {
                            const old = facts[base + k];
                            facts[base + k] |= path.possible(facts, arg);
                            if (t.target <= i and old != facts[base + k]) changed = true;
                        }
                        incoming[t.target].include(null, any_tag);
                    },
                }
            }
        }
        if (!changed) return true;
    }
    return false;
}

const TestBinding = struct { call_ref: ?ir.Ref, try_split: ?ir.Ref = null };
const word: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .scalar = true, .size = 8, .alignment = 8 } } };

test "private outputs survive unrelated stores but not address publication or reuse" {
    var w: WordOutputs = .{};
    defer w.slots.deinit(std.testing.allocator);
    const bindings = [_]TestBinding{.{ .call_ref = 4 }};
    const args = [_]ir.Ref{0};
    var values = [_]ir.Value{
        word,
        .{ .width = .qword, .kind = .{ .constant = 8 } },
        .{ .width = .qword, .kind = .{ .poison = .{ .dst = 0, .bytes = 1 } } },
        word,
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 1 } } },
    };
    try w.advance(std.testing.allocator, &values, &args, &bindings);
    try std.testing.expectEqual(0, w.writer(0, 0, &bindings));
    try std.testing.expectEqual(null, w.writer(0, 1, &bindings));
    for ([_]ir.Value{
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = 1 } } },
        values[2],
    }) |replacement| {
        w.rewind(5);
        values[5] = replacement;
        try w.advance(std.testing.allocator, &values, &args, &bindings);
        try std.testing.expectEqual(null, w.writer(0, 0, &bindings));
    }
}

test "incremental queries retain every independent writer in a long block" {
    var w: WordOutputs = .{};
    defer w.slots.deinit(std.testing.allocator);
    var bindings: [512]TestBinding = undefined;
    var args: [bindings.len]ir.Ref = undefined;
    var values: [2 * bindings.len]ir.Value = undefined;
    for (&bindings, &args, 0..) |*binding, *arg, i| {
        arg.* = @intCast(2 * i);
        values[2 * i] = word;
        values[2 * i + 1] = .{ .width = .qword, .kind = .{ .call = .{ .start = @intCast(i), .len = 1 } } };
        binding.* = .{ .call_ref = arg.* + 1 };
        try w.advance(std.testing.allocator, values[0 .. 2 * i + 2], args[0 .. i + 1], bindings[0 .. i + 1]);
        try std.testing.expectEqual(i, w.writer(arg.*, 0, &bindings));
    }
    for (args, 0..) |arg, i| try std.testing.expectEqual(i, w.writer(arg, 0, &bindings));
}

test "rewriting a call suffix forgets alias uses and early reads" {
    var w: WordOutputs = .{};
    defer w.slots.deinit(std.testing.allocator);
    const bindings = [_]TestBinding{ .{ .call_ref = 5 }, .{ .call_ref = 6 } };
    var args = [_]ir.Ref{ 0, 1 };
    var values = [_]ir.Value{
        word,
        word,
        .{ .width = .qword, .kind = .{ .constant = 8 } },
        .{ .width = .qword, .kind = .{ .poison = .{ .dst = 0, .bytes = 2 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 3, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 1, .len = 1 } } },
    };
    try w.advance(std.testing.allocator, &values, &args, &bindings);
    try std.testing.expectEqual(null, w.writer(0, 0, &bindings));
    try std.testing.expectEqual(1, w.writer(1, 0, &bindings));

    w.rewind(4);
    values[4] = values[2];
    // Only the independent destination leaves both calls as unique writers.
    for ([_]ir.Ref{ 3, 0, 1 }) |dest| {
        args[1] = dest;
        try w.advance(std.testing.allocator, &values, &args, &bindings);
        for ([_]ir.Ref{ 0, 1 }) |slot| {
            const expected: ?usize = if (dest == 1) slot else null;
            try std.testing.expectEqual(expected, w.writer(slot, 0, &bindings));
        }
        w.rewind(6);
    }
}
