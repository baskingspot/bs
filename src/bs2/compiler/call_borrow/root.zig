//! What a callee may retain, given the final contents of its arguments.
//! The plan names slots in the caller's record list and owns no bindings.

const std = @import("std");
const print = std.debug.print;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const ir = @import("ir");

pub const Frame = @import("Frame.zig");
pub const PrivateCopy = @import("PrivateCopy.zig");
pub const Storage = @import("Storage.zig");
pub const WordOutputs = @import("WordOutputs.zig");

test {
    _ = Frame;
    _ = WordOutputs;
    _ = @import("FrameTests.zig");
    _ = @import("FrameArithmeticTests.zig");
    _ = Storage;
}

pub const Descriptor = enum { constant, input, unknown };

// A slot accessor either projects its pointer argument directly or loads
// the pointer from a by-value receiver. Never treat the copy as the slot.
pub fn returnsSlot(f: ir.Function, indirect: bool) bool {
    var found = false;
    for (f.blocks) |block| {
        if (block.exit != .ret) continue;
        var base = f.values[block.exit.ret].kind;
        if (base == .binary and base.binary.op == .add and f.values[base.binary.rhs].kind == .constant)
            base = f.values[base.binary.lhs].kind;
        if (indirect) {
            if (base != .load or base.load.offset != 0) return false;
            base = f.values[base.load.ptr].kind;
        }
        if (base != .parameter or base.parameter != 0) return false;
        found = true;
    }
    return found;
}

// Follow the receiver's first word only while the copy is private. An
// unrelated constructor can run between its initialization and the call.
pub fn slotInput(values: []const ir.Value, args: []const ir.Ref, blocks: []const ir.Block, receiver: ir.Ref) ?ir.Ref {
    if (blocks.len != 0 and blocks[blocks.len - 1].end > receiver) return null;
    if (values[receiver].kind != .alloc) return null;
    var input: ?ir.Ref = null;
    for (values[receiver + 1 ..]) |v| switch (v.kind) {
        .constant, .alloc, .data => {},
        .store => |st| {
            if (st.value == receiver) return null;
            if (st.ptr != receiver) continue;
            if (input != null or st.offset != 0 or v.width != .qword or values[st.value].kind != .parameter) return null;
            input = st.value;
        },
        .call => |c| {
            if (c.target != null or c.abi.extended_result != null) return null;
            if (std.mem.findScalar(ir.Ref, args[c.start..][0..c.len], receiver) != null) return null;
        },
        else => return null,
    };
    return input;
}

// Check the whole lifetime up to the last call: an earlier argument or
// store could have exposed an alias even before the word was written.
fn privateCursor(values: []const ir.Value, args: []const ir.Ref, slot: ir.Ref) bool {
    if (values[slot].kind != .alloc) return false;
    for (values[slot + 1 ..]) |v| switch (v.kind) {
        .constant, .load, .alloc, .comptime_branch => {},
        .store => |store| if (store.value == slot) return false,
        .binary => |op| if (op.lhs == slot or op.rhs == slot) return false,
        .call => |call| {
            if (call.target == slot) return false;
            for (args[call.start..][0..call.len]) |arg| if (arg == slot) return false;
        },
        else => return false,
    };
    return true;
}

// Forward the stored address or length only within the current block.
pub fn cursorWord(values: []const ir.Value, args: []const ir.Ref, blocks: []const ir.Block, slot: ir.Ref, offset: u32) ?ir.Ref {
    const start = if (blocks.len == 0) 0 else blocks[blocks.len - 1].end;
    var private = false;
    var i = values.len;
    while (i > start) {
        i -= 1;
        switch (values[i].kind) {
            .constant, .load, .binary, .comptime_branch => {},
            .call => |call| {
                // Saving the result writes memory without passing the
                // address to the callee. Check every call since the store.
                if (call.abi.extended_result) |result| if (result.ptr == slot) return null;
                if (private) continue;
                if (slot < start or slot >= i or !privateCursor(values[0 .. i + 1], args, slot)) return null;
                private = true;
            },
            .store => |store| {
                if (values[i].width != .qword or store.is_volatile) return null;
                if (store.ptr != slot or store.offset != offset) return null;
                return store.value;
            },
            else => return null,
        }
    }
    return null;
}

test "cursor word agrees with forward tracking of writes and exposure" {
    const Step = enum { read, address, length, narrow, volatile_store, unrelated, hidden, pass, target, publish, alias_call, boundary };
    const steps = std.enums.values(Step);
    var hidden = ir.CallAbi.empty;
    hidden.extended_result = .{ .ptr = 4, .quad = true };
    var other = ir.CallAbi.empty;
    other.extended_result = .{ .ptr = 3, .quad = false };
    var values: [12]ir.Value = undefined;
    values[0] = .{ .width = .qword, .kind = .{ .parameter = 0 } };
    values[1] = .{ .width = .qword, .kind = .{ .constant = 8 } };
    values[2] = .{ .width = .byte, .kind = .{ .constant = 7 } };
    values[3] = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 16 } } };
    values[4] = values[3];
    values[5] = .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 0, .value = 1 } } };

    for (steps) |a| for (steps) |b| for (steps) |c| {
        const history = [3]Step{ a, b, c };
        // The model remembers only the latest direct write. Rewriting a
        // word can restore it, but cannot revoke an escaped address.
        var private = true;
        var address: ?ir.Ref = 1;
        var length: ?ir.Ref = null;
        for (history) |step| {
            switch (step) {
                .read => continue,
                .unrelated => if (private) continue,
                .pass, .target, .publish, .alias_call, .boundary => private = false,
                .address, .length, .narrow, .volatile_store, .hidden => {},
            }
            address = if (step == .address) 0 else null;
            length = if (step == .length) 1 else null;
        }

        var args: [5]ir.Ref = .{ 4, 1, undefined, undefined, undefined };
        var blocks: [3]ir.Block = undefined;
        var count: usize = 0;
        var n: ir.Ref = 6;
        for (history, 2..) |step, arg| {
            if (step == .alias_call) {
                args[arg] = n;
                values[n] = .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 4, .rhs = 1 } } };
                n += 1;
            }
            values[n] = .{ .width = if (step == .narrow) .byte else .qword, .kind = switch (step) {
                .read => .{ .load = .{ .ptr = 4, .offset = 0 } },
                .address => .{ .store = .{ .ptr = 4, .offset = 0, .value = 0 } },
                .length => .{ .store = .{ .ptr = 4, .offset = 8, .value = 1 } },
                .narrow => .{ .store = .{ .ptr = 4, .offset = 0, .value = 2 } },
                .volatile_store => .{ .store = .{ .ptr = 4, .offset = 8, .value = 1, .is_volatile = true } },
                .unrelated => .{ .call = .{ .start = 1, .len = 1, .abi = &other } },
                .hidden => .{ .call = .{ .start = 1, .len = 1, .abi = &hidden } },
                .pass => .{ .call = .{ .start = 0, .len = 2 } },
                .target => .{ .call = .{ .target = 4, .start = 0, .len = 0 } },
                .publish => .{ .store = .{ .ptr = 3, .offset = 0, .value = 4 } },
                .alias_call => .{ .call = .{ .start = @intCast(arg), .len = 1 } },
                .boundary => blk: {
                    blocks[count] = .{ .end = n, .exit = .{ .jump = .{ .target = @intCast(count + 1), .value = 0 } } };
                    count += 1;
                    break :blk .{ .comptime_branch = 0 };
                },
            } };
            n += 1;
        }
        errdefer print("cursor history: {any}\n", .{history});
        try testing.expectEqual(address, cursorWord(values[0..n], &args, blocks[0..count], 4, 0));
        try testing.expectEqual(length, cursorWord(values[0..n], &args, blocks[0..count], 4, 8));
    };
}

// The hidden result follows the slice's two input words. Each return must
// write both words verbatim. Later fields may call scalar constructors
// or copy subrecords, but cannot overwrite the returned descriptor.
pub fn returnsStorage(f: ir.Function) bool {
    var start: usize = 0;
    var found = false;
    for (f.blocks) |block| {
        defer start = block.end;
        if (block.exit != .ret) continue;
        if (block.exit.ret != 2) return false;
        var pair: u2 = 0;
        for (f.values[start..block.end]) |v| switch (v.kind) {
            .store => |st| {
                if (st.ptr != 2 and f.values[st.ptr].kind != .alloc) {
                    pair = 0;
                } else if (st.ptr == 2 and st.offset < 16) {
                    if (v.width != .qword or st.value > 1 or st.offset != st.value * 8) return false;
                    pair |= @as(u2, 1) << @intCast(st.value);
                }
            },
            .call => |c| {
                if (c.target != null or c.abi.extended_result != null or c.len != 1) return false;
                const arg = f.values[f.arguments[c.start]].kind;
                if (arg == .constant) continue;
                if (arg != .binary or arg.binary.lhs != 1 or f.values[arg.binary.rhs].kind != .constant) return false;
            },
            .copy_bytes => |copy| {
                const dest = f.values[copy.dst].kind;
                if (dest != .binary or dest.binary.op != .add or dest.binary.lhs != 2) return false;
                const offset = f.values[dest.binary.rhs].kind;
                if (offset != .constant or offset.constant < 16) return false;
            },
            .parameter, .load, .constant, .alloc, .binary, .widen => {},
            else => pair = 0,
        };
        if (pair != 3) return false;
        found = true;
    }
    return found;
}

// A freshly initialized one-element stack slice. The call result must
// still be untouched when its first word supplies the indexed address.
pub fn freshStorage(values: []const ir.Value, args: []const ir.Ref, blocks: []const ir.Block, ptr: ir.Ref, size: u64) ?struct { call: ir.Ref, storage: ir.Ref } {
    const addr = values[ptr].kind;
    if (addr != .binary or addr.binary.pointer_check != .offset or addr.binary.op != .add) return null;
    const base = addr.binary.lhs;
    const load = values[base].kind;
    if (load != .load or load.load.offset != 0) return null;
    const ref = load.load.ptr;
    const init = values[ref].kind;
    if (init != .call or init.call.target != null or init.call.len != 3) return null;
    const inputs = args[init.call.start..][0..3];
    const storage = inputs[0];
    for (blocks) |block| if (block.end > storage and block.end <= base) return null;
    if (storage >= ref or values[storage].kind != .alloc or values[storage].kind.alloc.size != size) return null;
    if (values[inputs[1]].kind != .constant or values[inputs[1]].kind.constant != 1) return null;
    if (inputs[2] <= storage or values[inputs[2]].kind != .alloc) return null;
    for (values[storage + 1 .. base], storage + 1..) |v, i| switch (v.kind) {
        .alloc, .constant, .copy, .load => {},
        .binary => |b| if (b.op != .add or values[b.rhs].kind != .constant) return null,
        .call => if (i != ref) return null,
        .store => |st| {
            // Copying a later slice field can use a separate field address.
            // The entire write must stay inside a post-call allocation.
            const dst = (ir.baseAddress(values, st.ptr) catch return null) orelse return null;
            if (dst.base <= ref or values[dst.base].kind != .alloc) return null;
            const end = dst.offset +| st.offset +| (@backingInt(v.width) / 8);
            if (end > values[dst.base].kind.alloc.size) return null;
        },
        else => return null,
    };
    return .{ .call = ref, .storage = storage };
}

// Look for writeSliceField's complete pair in the current block. A call
// or an indirect store may have replaced either word through an alias.
pub fn replacedSlice(values: []const ir.Value, blocks: []const ir.Block, ptr: ir.Ref, offset: u32) bool {
    if (values[ptr].kind != .alloc) return false;
    const start = if (blocks.len == 0) 0 else blocks[blocks.len - 1].end;
    var i = values.len;
    while (i > start) {
        i -= 1;
        switch (values[i].kind) {
            .alloc, .constant, .load, .binary, .data => {},
            .store => |st| {
                if (st.ptr != ptr) {
                    if (values[st.ptr].kind != .alloc) return false;
                    continue;
                }
                if (i == start or st.offset != offset + 8 or values[i].width != .qword) return false;
                const prev = values[i - 1];
                if (prev.kind != .store or prev.width != .qword) return false;
                const address = prev.kind.store;
                return address.ptr == ptr and address.offset == offset and address.nonlocal_pointer;
            },
            else => return false,
        }
    }
    return false;
}

// Forwarding an input can publish a caller address, but not this frame's.
// Check both words and exclude aliases, overlapping stores and back edges.
pub fn descriptor(values: []const ir.Value, blocks: []const ir.Block, ptr: ir.Ref, offset: u32) Descriptor {
    if (blocks.len != 0 and blocks[blocks.len - 1].end > ptr) return .unknown;
    const base = values[ptr].kind;
    if (base != .alloc or offset > base.alloc.size or base.alloc.size - offset < 16) return .unknown;
    var source: Descriptor = .constant;
    var address = false;
    var length = false;
    for (values[ptr + 1 ..]) |v| switch (v.kind) {
        .constant, .data => {},
        .store => |st| {
            if (st.ptr != ptr) return .unknown;
            switch (values[st.value].kind) {
                .constant => {},
                .parameter => source = .input,
                else => return .unknown,
            }
            if (st.offset >= offset + 16 or st.offset +| (@backingInt(v.width) / 8) <= offset) continue;
            if (v.width != .qword) return .unknown;
            if (st.offset == offset and !address) {
                address = true;
            } else if (st.offset == offset + 8 and !length) {
                length = true;
            } else return .unknown;
        },
        else => return .unknown,
    };
    return if (address and length) source else .unknown;
}

test "a literal descriptor needs both words and an unaliased allocation" {
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 24, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .constant = 16 } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 8, .value = 2 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 16, .value = 3 } } },
        .{ .width = .qword, .kind = .{ .copy = 1 } },
    };
    try testing.expectEqual(.constant, descriptor(values[0..6], &.{}, 1, 8));
    try testing.expectEqual(.unknown, descriptor(values[0..5], &.{}, 1, 8));
    try testing.expectEqual(.unknown, descriptor(&values, &.{}, 1, 8));
    values[4].kind.store.value = 0;
    try testing.expectEqual(.input, descriptor(values[0..6], &.{}, 1, 8));
    values[4].kind.store.value = 1;
    try testing.expectEqual(.unknown, descriptor(values[0..6], &.{}, 1, 8));
    values[4].kind.store.value = 2;
    values[4].kind.store.offset = 4;
    try testing.expectEqual(.unknown, descriptor(values[0..6], &.{}, 1, 8));
}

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

pub const Inputs = std.bit_set.Static(ir.max_arguments);

// A private integer-to-pointer conversion can preserve a caller's slice
// borrow. The base must survive each offset and the final alignment mask.
pub fn alignedBase(values: []const ir.Value, address: ir.Ref) ?ir.Ref {
    const value = values[address].kind;
    if (value != .binary or value.binary.op != .bit_and) return null;
    const mask = values[value.binary.rhs].kind;
    if (mask != .constant or mask.constant == 0 or !std.math.isPowerOfTwo(0 -% mask.constant)) return null;
    return value.binary.lhs;
}

// Recover the two loads in alignDown(pointer) + pointer.index * stride.
// A variable stride must use the same index that selected the pointer.
pub fn indexedField(values: []const ir.Value, blocks: []const ir.Block, address: ir.Ref) ?struct { owner: ir.Ref, pointer: ir.Ref } {
    const sum = values[address].kind;
    if (sum != .binary or sum.binary.op != .add) return null;
    const ptr = alignedBase(values, sum.binary.lhs) orelse return null;
    const source = values[ptr].kind;
    if (source != .load or source.load.is_volatile or source.load.numeric_field) return null;
    const offset = values[sum.binary.rhs].kind;
    if (offset != .binary or offset.binary.op != .mul) return null;
    var index = offset.binary.lhs;
    while (true) switch (values[index].kind) {
        .widen => |word| index = word,
        .shift => |shift| {
            if (values[shift.count].kind != .constant) return null;
            index = shift.operand;
        },
        .load => |field| {
            if (field.ptr != ptr or !field.numeric_field or field.is_volatile or values[index].width == .qword) return null;
            break;
        },
        else => return null,
    };
    var owner = source.load.ptr;
    const stride = values[offset.binary.rhs].kind;
    if (checkedElement(values, blocks, ptr)) |element| {
        owner = element.base;
        if (stride != .constant) {
            if (stride != .shift or stride.shift.op != .left or values[stride.shift.operand].kind != .constant) return null;
            const count = values[stride.shift.count].kind;
            if (count != .narrow or !count.narrow.checked or count.narrow.operand != element.index) return null;
        }
    } else if (stride != .constant) return null;
    const field = values[owner].kind;
    if (field == .binary and field.binary.op == .add and values[field.binary.rhs].kind == .constant) owner = field.binary.lhs;
    if (values[owner].kind != .parameter) return null;
    return .{ .owner = owner, .pointer = ptr };
}

pub fn alignedResult(values: []const ir.Value, args: []const ir.Ref, bindings: anytype, address: ir.Ref) bool {
    var base = alignedBase(values, address) orelse return false;
    while (values[base].kind == .binary) {
        const op = values[base].kind.binary;
        if (op.op != .add_wrap and op.op != .sub_wrap) return false;
        var offset = values[op.rhs].kind;
        if (offset == .call) {
            const call = offset.call;
            if (call.target != null or call.len != 1) return false;
            const binding = bindingIndex(bindings, op.rhs) orelse return false;
            bindings[binding].dependency.require_arithmetic = true;
            offset = values[args[call.start]].kind;
        }
        if (offset != .constant and !(offset == .parameter and offset.parameter == 1)) return false;
        base = op.lhs;
    }
    return values[base].kind == .parameter and values[base].kind.parameter == 0;
}

// A displacement helper must not introduce an address from a different
// frame or a memory read. Session checks its direct callees on each edit.
pub fn arithmeticOnly(f: ir.Function) bool {
    if (f.naked != null) return false;
    for (f.values) |v| switch (v.kind) {
        .parameter, .constant, .binary, .unary, .shift, .bit_count, .merge, .loop_param, .overflow, .check_overflow, .widen, .widen_signed, .narrow, .narrow_signed, .nonnegative, .copy => {},
        .call => |c| if (c.target != null or c.variadic) return false,
        else => return false,
    };
    return true;
}

pub const Displacement = union(enum) { unknown, length, table: struct { binding: u32, bytes: u32 } };

// A raw many-pointer offset also has .offset. Require a dominating bounds
// check for the exact index and a stride matching the loaded word.
fn checkedElement(values: []const ir.Value, blocks: []const ir.Block, ref: ir.Ref) ?struct { base: ir.Ref, index: ir.Ref, bytes: u32 } {
    const load = values[ref].kind.load;
    if (load.offset != 0 or load.is_volatile) return null;
    const ptr = values[load.ptr].kind;
    if (ptr != .binary or ptr.binary.op != .add or ptr.binary.pointer_check != .offset) return null;
    const scaled = values[ptr.binary.rhs].kind;
    if (scaled != .binary or scaled.binary.op != .mul) return null;
    const stride = values[scaled.binary.rhs].kind;
    if (stride != .constant or stride.constant != @backingInt(values[ref].width) / 8) return null;
    var start: ir.Ref = 0;
    for (blocks) |block| {
        if (block.end > load.ptr) break;
        start = block.end;
    }
    for (values[start..load.ptr]) |v| {
        if (v.kind != .bounds or v.kind.bounds.inclusive or v.kind.bounds.index != scaled.binary.lhs) continue;
        const limit = values[v.kind.bounds.len].kind;
        if (limit != .constant or limit.constant > std.math.maxInt(u32) / stride.constant) continue;
        return .{ .base = ptr.binary.lhs, .index = scaled.binary.lhs, .bytes = @intCast(limit.constant * stride.constant) };
    }
    return null;
}

// The index picks a value, not an address. Only accept a typed indexed
// load and integer widening or masking of its value. The final image must
// still place the table in read-only storage without relocations.
pub fn displacement(values: []const ir.Value, blocks: []const ir.Block, word: ir.Ref, len: ?ir.Ref) Displacement {
    if (word == len) return .length;
    var ref = word;
    while (true) switch (values[ref].kind) {
        .binary => |op| return if (op.op == .mul and op.lhs == len and values[op.rhs].kind == .constant) .length else .unknown,
        .widen => |src| ref = src,
        .shift => |shift| {
            if (values[shift.count].kind != .constant) return .unknown;
            ref = shift.operand;
        },
        .load => |load| {
            if (!load.numeric_field) return .unknown;
            const element = checkedElement(values, blocks, ref) orelse return .unknown;
            const base = values[element.base].kind;
            if (base != .data) return .unknown;
            return .{ .table = .{ .binding = base.data, .bytes = element.bytes } };
        },
        else => return .unknown,
    };
}

// A static address alone is insufficient: a mutable global can contain
// caller-owned pointers. String storage has no such outgoing references.
pub fn staticInputs(values: []const ir.Value, args: []const ir.Ref, bindings: anytype) Inputs {
    var result: Inputs = .empty;
    for (args, 0..) |arg, slot| switch (values[arg].kind) {
        .constant => result.set(slot),
        .data => |index| if (bindings[index].dependency.kind == .string) {
            result.set(slot);
        },
        else => {},
    };
    return result;
}

// Integer casts lose provenance, but a leaf with only stack writes and a
// narrow result has nowhere to publish a pointer. For calls, distinguish a
// closed frame lending its own storage from a helper linking those inputs.
pub const Writes = enum { unknown, private, frame, inputs, reader, forwarding };

pub fn classifyWrites(f: ir.Function, pointer_result: bool) Writes {
    var calls = false;
    var frame = true;
    var inputs = true;
    var forwards = false;
    var direct = true;
    var through_input = false;
    for (f.values) |v| switch (v.kind) {
        .constant, .loop_param, .merge, .binary, .bounds, .shift, .widen, .narrow, .copy => {},
        // A failure records the site's PC, never the status operand.
        .trace_push => {},
        .parameter => frame = false,
        .load => |load| if (f.values[load.ptr].kind != .alloc) {
            frame = false;
        },
        .alloc => inputs = false,
        .store => |st| {
            const ptr = f.values[st.ptr].kind;
            if (ptr != .parameter) direct = false;
            const base = if (ptr == .binary and ptr.binary.pointer_check == .offset) ptr.binary.lhs else st.ptr;
            switch (f.values[base].kind) {
                .alloc => {},
                .parameter => through_input = true,
                else => return .unknown,
            }
        },
        .call => |call| {
            if (call.target != null or call.variadic or call.abi.extended_result != null) return .unknown;
            calls = true;
            // A helper forwarding a pointer needs a separate proof.
            for (f.arguments[call.start..][0..call.len]) |arg| if (f.values[arg].width == .qword) {
                forwards = true;
                break;
            };
        },
        else => return .unknown,
    };
    // A word can carry an address back to the caller. Keep it guarded
    // unless the entire caller frame and the forwarded calls are closed.
    if (direct and inputs and forwards and f.result == .qword) return .forwarding;
    if (through_input) return if (inputs and !forwards) .inputs else .unknown;
    // A returned pointer inherits the inputs' lifetime at the call site.
    // Without a stack slot or a call there is no new storage to escape.
    if (pointer_result and inputs and !calls) return .private;
    if (f.result == .qword) return if (inputs and !calls) .reader else .unknown;
    if (!calls) return .private;
    return if (frame) .frame else .unknown;
}

// Only preserve facts needed to distinguish a new Linux mapping from an
// arbitrary word. Parameter slots refer to the immediately enclosing call.
const Word = enum(u8) { unknown = ir.max_arguments, nonfixed, mmap, _ };
const map_fixed = 0x10 | 0x100000; // Linux x86_64 MAP_FIXED and MAP_FIXED_NOREPLACE.
pub const Words = [7]Word;
pub const unknown: Words = @splat(.unknown);

pub fn words(values: []const ir.Value, args: []const ir.Ref) Words {
    var out = unknown;
    for (args[0..@min(args.len, out.len)], 0..) |arg, i| {
        const v = values[arg];
        const source = if (v.kind == .widen) values[v.kind.widen] else v;
        if (source.width != .qword and source.width != .dword) continue;
        out[i] = switch (source.kind) {
            .parameter => |slot| if (slot < out.len) @fromBackingInt(slot) else .unknown,
            .constant => |n| if (n == @backingInt(std.os.linux.syscalls.X64.mmap)) .mmap else if (n & map_fixed == 0) .nonfixed else .unknown,
            else => .unknown,
        };
    }
    return out;
}

pub const Origin = union(enum) {
    unknown,
    static,
    call: struct { binding: u32, args: Words },
    syscall: Words,

    pub fn resolve(args: Words, inputs: Words) Words {
        var out = args;
        for (&out) |*w| if (@backingInt(w.*) < inputs.len) {
            w.* = inputs[@backingInt(w.*)];
        };
        return out;
    }

    pub fn mapping(args: Words) bool {
        // x86_64 Linux mmap(addr, len, prot, flags, fd, offset). MAP_FIXED
        // can replace an existing mapping instead of treating addr as a hint.
        return args[0] == .mmap and (args[4] == .nonfixed or args[4] == .mmap);
    }
};

pub fn addressBase(values: []const ir.Value, ref: ir.Ref) ir.Ref {
    const v = values[ref];
    if (v.kind == .binary and v.kind.binary.op == .add) {
        const rhs = values[v.kind.binary.rhs].kind;
        if (rhs == .constant and rhs.constant == 0) return v.kind.binary.lhs;
    }
    return ref;
}

// The high lane contains every bit above the tag, without a gap. The
// caller and the method can perform the two shifts in different frames.
pub fn highLane(values: []const ir.Value, ref: ir.Ref) ?struct { word: ir.Ref, shift: u8 } {
    const lane = values[ref].kind;
    if (lane != .narrow or lane.narrow.bits >= 64) return null;
    const right = values[lane.narrow.operand];
    if (right.width != .qword or right.kind != .shift or right.kind.shift.op != .right) return null;
    const count = values[right.kind.shift.count].kind;
    const shift = 64 - lane.narrow.bits;
    if (count != .constant or count.constant != shift) return null;
    return .{ .word = right.kind.shift.operand, .shift = shift };
}

// A packed projection can reload the previous atomic value from a
// private scalar spill. No intervening operation may alter or alias it.
pub fn atomicReceiver(values: []const ir.Value, ref: ir.Ref) ?u8 {
    const lane = highLane(values, ref) orelse return null;
    const word = values[lane.word];
    if (word.width != .qword or word.kind != .load or word.kind.load.offset != 0) return null;
    const ptr = word.kind.load.ptr;
    const slot = values[ptr].kind;
    if (slot != .alloc or !slot.alloc.scalar or slot.alloc.size != 8 or ptr + 1 >= lane.word) return null;
    const init = values[ptr + 1];
    if (init.width != .qword or init.kind != .store or init.kind.store.ptr != ptr or init.kind.store.offset != 0) return null;
    for (values[ptr + 2 .. lane.word]) |v| switch (v.kind) {
        .constant, .narrow => {},
        else => return null,
    };
    const old = values[init.kind.store.value];
    if (old.width != .qword or old.kind != .atomic_rmw or old.kind.atomic_rmw.op != .Or) return null;
    var base = values[old.kind.atomic_rmw.ptr].kind;
    if (base == .binary and base.binary.op == .add and values[base.binary.rhs].kind == .constant)
        base = values[base.binary.lhs].kind;
    return if (base == .parameter) lane.shift else null;
}

pub fn bindingIndex(bindings: anytype, ref: ir.Ref) ?u32 {
    for (bindings, 0..) |*b, i| if (b.call_ref == ref) return @intCast(i);
    return null;
}

// A fallible slice writes its address to the hidden output on success.
// Reject multiple writers and calls that could initialize it themselves.
pub fn resultOrigin(f: ir.Function, output: ?ir.Ref, bindings: anytype) Origin {
    var source: ?ir.Ref = null;
    if (output) |ptr| {
        for (f.arguments) |arg| if (arg == ptr) return .unknown;
        for (f.values) |v| if (v.kind == .store) {
            const st = v.kind.store;
            if (st.ptr != ptr or st.offset >= 8) continue;
            if (source != null or st.offset != 0 or v.width != .qword) return .unknown;
            source = st.value;
        };
    } else for (f.blocks) |block| {
        if (block.exit != .ret) continue;
        if (source != null) return .unknown;
        source = block.exit.ret;
    }
    const ref = addressBase(f.values, source orelse return .unknown);
    if (f.values[ref].width != .qword) return .unknown;
    return switch (f.values[ref].kind) {
        .data => .static,
        .call => |c| if (c.target == null and c.abi.extended_result == null) .{ .call = .{
            .binding = bindingIndex(bindings, ref) orelse return .unknown,
            .args = words(f.values, f.arguments[c.start..][0..c.len]),
        } } else .unknown,
        .syscall => |c| if (c.len == 7) .{ .syscall = words(f.values, f.arguments[c.start..][0..c.len]) } else .unknown,
        else => .unknown,
    };
}

// A writable receiver can lend its own storage only beside an incoming
// context. With an external receiver the loan covers a single byte address.
pub const AddressSource = union(enum) {
    receiver: u8,
    bytes: struct { local: Inputs, literals: Inputs },

    pub fn loan(source: AddressSource, values: []const ir.Value, args: []const ir.Ref, context: u8, destinations: Inputs, read_only: Inputs, result: ?ir.Ref) ?u8 {
        if (destinations.count() != 1 or !destinations.isSet(context)) return null;
        const slot = switch (source) {
            .receiver => |slot| blk: {
                if (result != null or values[args[context]].kind != .parameter) return null;
                break :blk slot;
            },
            .bytes => |bytes| blk: {
                const candidates = read_only.intersectWith(bytes.local).unionWith(bytes.literals);
                if (candidates.count() != 1) return null;
                break :blk candidates.findFirstSet().?;
            },
        };
        if (values[args[slot]].kind != .alloc) return null;
        // Exempt the argument slot, not its aliases. Only the hidden
        // result is identified by its value rather than its position.
        for (args, 0..) |word, i| {
            if (i == slot or i == context or word == result) continue;
            switch (values[word].kind) {
                .constant, .parameter => {},
                .data => if (!read_only.isSet(i)) return null,
                else => return null,
            }
        }
        return @intCast(slot);
    }
};

test "address loan covers exactly one private word beside the sole context" {
    const values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .constant = 8 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .data = 0 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } },
    };
    // Two potential sources flank the context. Describe each position
    // independently, then enumerate legal assignments of the loan to a side.
    const Side = struct {
        word: ir.Ref,
        local: bool = false,
        literal: bool = false,
        read_only: bool = false,
        role: enum { safe, loan, reject },
    };
    const sides = [_]Side{
        .{ .word = 0, .role = .safe },
        .{ .word = 1, .role = .safe },
        .{ .word = 2, .role = .reject }, // unmarked alias
        .{ .word = 2, .local = true, .role = .reject },
        .{ .word = 2, .literal = true, .role = .loan },
        .{ .word = 2, .local = true, .read_only = true, .role = .loan },
        .{ .word = 2, .local = true, .literal = true, .read_only = true, .role = .loan },
        .{ .word = 3, .role = .reject },
        .{ .word = 3, .read_only = true, .role = .safe },
        .{ .word = 0, .local = true, .read_only = true, .role = .reject }, // marked but not allocated
    };
    for (sides) |left| for (sides) |right| {
        var bytes: AddressSource = .{ .bytes = .{ .local = .empty, .literals = .empty } };
        var read_only: Inputs = .empty;
        for ([_]Side{ left, right }, [_]u8{ 0, 2 }) |side, slot| {
            if (side.literal) bytes.bytes.literals.set(slot);
            if (side.local) bytes.bytes.local.set(slot);
            if (side.read_only) read_only.set(slot);
        }
        for ([_]ir.Ref{ 0, 2 }) |context| for ([_]?ir.Ref{ null, 4 }) |result| {
            const refs = [_]ir.Ref{ left.word, context, right.word, 4 };
            const args: []const ir.Ref = if (result == null) refs[0..3] else &refs;
            for (0..4) |mask| {
                var destinations: Inputs = .empty;
                if (mask & 1 != 0) destinations.set(1);
                if (mask & 2 != 0) destinations.set(2);
                var expected: ?u8 = null;
                if (mask == 1) {
                    if (left.role == .loan and right.role == .safe) expected = 0;
                    if (right.role == .loan and left.role == .safe) expected = 2;
                }
                try testing.expectEqual(expected, bytes.loan(&values, args, 1, destinations, read_only, result));
                const receiver: AddressSource = .{ .receiver = 0 };
                const writable = mask == 1 and context == 0 and result == null and left.word == 2 and (right.role == .safe or right.word == 0);
                try testing.expectEqual(@as(?u8, if (writable) 0 else null), receiver.loan(&values, args, 1, destinations, read_only, result));
            }
        };
    };
}

// Instead of proving that a destination is unused, close over every word
// that could carry an address from this frame. Only incoming parameters
// and constants predate it. In particular a loop phi, a second alias, and
// a dynamically computed length all need their own proof.
pub const Sources = struct {
    bytes: Inputs,
    records: Inputs,
    unused: Inputs,
    // A graph without descriptor stores suffices if these destinations
    // are unused. Null requires the source proof even on such a graph.
    fallback: ?Inputs,

    pub const empty: Sources = .{ .bytes = .empty, .records = .empty, .unused = .empty, .fallback = .empty };

    pub fn collect(values: []const ir.Value, args: []const ir.Ref, byte_slices: Inputs, snapshots: Inputs, destinations: Inputs) ?Sources {
        var result: Sources = .empty;
        for (args, 0..) |ref, slot| {
            const kind = values[ref].kind;
            if (kind == .parameter) continue;
            if (destinations.isSet(slot)) return null;
            if (kind == .constant) continue;
            if (byte_slices.isSet(slot)) {
                result.bytes.set(slot);
            } else if (kind == .alloc and snapshots.isSet(slot)) {
                result.records.set(slot);
            } else result.unused.set(slot);
        }
        return if (result.bytes.count() != 0 or result.records.count() != 0) result else null;
    }
};

test "each alias and back edge word needs a proof, even next to incoming destinations" {
    const values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .constant = 2 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 2, .alignment = 1 } } },
        .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } },
    };
    var destinations: Inputs = .empty;
    destinations.set(0);
    var bytes: Inputs = .empty;
    bytes.set(1);
    bytes.set(3);
    const proof = Sources.collect(&values, &.{ 0, 2, 1, 2, 3, 2 }, bytes, .empty, destinations).?;
    try testing.expectEqual(bytes, proof.bytes);
    try testing.expectEqual(2, proof.unused.count());
    try testing.expect(proof.unused.isSet(4) and proof.unused.isSet(5));
    try testing.expect(Sources.collect(&values, &.{ 3, 2, 1 }, bytes, .empty, destinations) == null);
}

// Check the prefix through the last integer-to-pointer store, including
// every back edge that can feed it. Stack addresses may only name memory
// operands, never values. Exclude incoming words too: a caller can pass a
// borrow through an integer. Check transfers rather than chasing cyclic phis.
pub fn privateStack(f: ir.Function, store: usize, output: ?ir.Ref) bool {
    if (store >= f.blocks.len) return false;
    var last = store;
    for (f.blocks[store..], store..) |block, i| {
        if (block.exit == .repeat and block.exit.repeat.target <= last) last = i;
    }
    for (f.blocks[0 .. last + 1]) |block| switch (block.exit) {
        .enter, .repeat => |edge| {
            for (f.arguments[edge.start..][0..edge.len]) |ref| if (addressSource(f, ref)) return false;
        },
        .jump => |edge| {
            if (edge.len != 1 or addressSource(f, edge.value)) return false;
        },
        .branch => |br| if (addressSource(f, br.lhs) or addressSource(f, br.rhs)) return false,
        .ret, .trap => {},
    };
    for (f.values[0..f.blocks[last].end]) |v| switch (v.kind) {
        .parameter, .constant, .alloc, .loop_param, .merge => {},
        .load => |l| if (f.values[l.ptr].kind == .parameter) return false,
        .store => |st| if ((st.ptr != output and f.values[st.ptr].kind != .alloc) or addressSource(f, st.value)) return false,
        .trace_push => |status| if (addressSource(f, status)) return false,
        .binary => |b| if (addressSource(f, b.lhs) or addressSource(f, b.rhs)) return false,
        .widen => |ref| if (addressSource(f, ref)) return false,
        .call => |call| {
            if (call.target != null or call.abi.extended_result != null) return false;
            for (f.arguments[call.start..][0..call.len]) |ref| if (f.values[ref].kind != .constant) return false;
        },
        else => return false,
    };
    return true;
}

fn addressSource(f: ir.Function, ref: ir.Ref) bool {
    return f.values[ref].kind == .alloc or f.values[ref].kind == .parameter;
}

pub const Projection = struct {
    base: ir.Ref,
    region: union(enum) { field: u32, descriptors },

    // Only one checked index, in units of complete descriptors, can
    // produce an alias. The scan rejects any other address calculation.
    fn names(p: Projection, f: ir.Function, ref: ir.Ref) bool {
        if (ref == p.base) return true;
        if (p.region == .field or ref < p.base) return false;
        const k = f.values[ref].kind;
        return k == .binary and k.binary.lhs == p.base;
    }

    fn passed(p: Projection, f: ir.Function, args: []const ir.Ref) bool {
        for (args) |arg| if (p.names(f, arg)) return true;
        return false;
    }

    fn index(p: Projection, f: ir.Function, b: @FieldType(@FieldType(ir.Value, "kind"), "binary")) bool {
        if (p.region != .descriptors or b.lhs != p.base or b.op != .add or b.pointer_check != .offset) return false;
        const offset = f.values[b.rhs].kind;
        if (offset == .constant) return offset.constant % 16 == 0;
        if (offset != .binary or offset.binary.op != .mul) return false;
        const stride = f.values[offset.binary.rhs].kind;
        return stride == .constant and stride.constant == 16;
    }
};

// A mixed record may hold both stack and caller pointers. Check every
// use of its allocation, including writes on back edges. A direct call
// also needs the resolved callee's retention check on each revision.
pub fn externalField(f: ir.Function, p: Projection, bindings: anytype, site: anytype) bool {
    return checkField(f, p, bindings, site, null, false);
}

// The caller snapshots the slice outside any enclosing loop. The
// initializer must dominate the load and no alias may replace the pointer.
pub fn initialTable(f: ir.Function, ptr: ir.Ref, bindings: anytype) ?ir.Ref {
    const load = f.values[ptr].kind;
    if (load != .load or load.load.offset != 0 or load.load.is_volatile) return null;
    const base = load.load.ptr;
    if (base + 1 >= ptr or f.values[base].kind != .alloc) return null;
    const init = f.values[base + 1].kind;
    if (init != .store or init.store.ptr != base or init.store.offset != 0) return null;
    for (bindings) |b| {
        if (b.local_table == init.store.value) break;
    } else return null;
    for (f.blocks) |block| if (block.end == base + 1) return null;
    const p: Projection = .{ .base = base, .region = .{ .field = 0 } };
    if (!checkField(f, p, bindings, null, init.store.value, false)) return null;
    return init.store.value;
}

fn checkField(f: ir.Function, p: Projection, bindings: anytype, site: anytype, initial: ?ir.Ref, comptime by_value: bool) bool {
    const base = p.base;
    if (f.values[base].kind != .alloc) return false;
    var found = false;
    var binding: usize = 0;
    for (f.values, 0..) |v, i| switch (v.kind) {
        .data, .tls_address => binding += 1,
        .call => |c| {
            const index = binding;
            if (c.target == null) binding += 1;
            if (i < base) continue;
            if (c.target) |target| if (p.names(f, target)) return false;
            if (c.abi.extended_result) |result| if (p.names(f, result.ptr)) return false;
            const args = f.arguments[c.start..][0..c.len];
            if (!p.passed(f, args)) continue;
            if (c.target != null or index >= bindings.len) return false;
            const dep = &bindings[index].dependency;
            if (dep.kind != .call or dep.function_address or dep.kind.call.c_abi) return false;
            if (initial != null) {
                if (!by_value or bindings[index].call_ref != @as(ir.Ref, @intCast(i))) return false;
                for (args, 0..) |arg, slot| if (arg == base and !dep.kind.call.recordValueSlot(slot)) return false;
                continue;
            }
            // A non-retaining body can still copy the sibling pointer over
            // this word as bytes. Require proof for every occurrence.
            if (site) |location| {
                dep.check_retention = location;
                for (args, 0..) |arg, slot| if (p.names(f, arg)) {
                    // Linux x86_64 recvmsg updates lengths and flags, never
                    // the control pointer. Keep other obligations on this
                    // same input separate: they still require non-use.
                    if (slot == 1 and args.len == 3 and !c.variadic and p.region == .field and
                        p.region.field == @offsetOf(std.os.linux.msghdr, "control") and
                        f.values[base].kind.alloc.size == @sizeOf(std.os.linux.msghdr))
                    {
                        dep.require_control = true;
                    } else dep.require_unused.set(slot);
                };
            }
        },
        else => if (i > base) switch (v.kind) {
            .constant, .alloc, .loop_param, .merge, .load, .overflow, .return_address, .thread_pointer => {},
            .store => |st| {
                if (p.names(f, st.value)) return false;
                if (!p.names(f, st.ptr)) continue;
                const offset = switch (p.region) {
                    .field => |offset| offset,
                    .descriptors => blk: {
                        if (st.offset % 8 != 0 or v.width != .qword) return false;
                        break :blk st.offset & ~@as(u32, 15);
                    },
                };
                if (st.offset >= offset + 8 or st.offset + @backingInt(v.width) / 8 <= offset) continue;
                if (st.offset != offset or v.width != .qword) return false;
                if (initial) |value| {
                    if (st.value != value) return false;
                } else if (!st.nonlocal_pointer) return false;
                found = true;
            },
            .binary => |b| if (p.names(f, b.rhs) or (p.names(f, b.lhs) and !p.index(f, b))) return false,
            .shift => |b| if (p.names(f, b.operand) or p.names(f, b.count)) return false,
            .bounds => |b| if (p.names(f, b.index) or p.names(f, b.len)) return false,
            inline .narrow, .narrow_signed, .unary => |n| if (p.names(f, n.operand)) return false,
            .copy, .widen, .widen_signed, .nonnegative, .check_exact, .check_overflow => |ref| if (p.names(f, ref)) return false,
            // A failed try records the return site in the separate error trace.
            .trace_save, .error_trace => {},
            .trace_push, .trace_restore => |ref| if (p.names(f, ref)) return false,
            .copy_bytes => |c| if (p.names(f, c.src) or p.names(f, c.dst)) return false,
            .poison => |c| if (p.names(f, c.dst) or p.names(f, c.bytes)) return false,
            else => return false,
        },
    };
    for (f.blocks) |block| switch (block.exit) {
        .enter, .repeat => |t| if (p.passed(f, f.arguments[t.start..][0..t.len])) return false,
        .jump => |j| if (j.len == 1) {
            if (p.names(f, j.value)) return false;
        } else if (p.passed(f, f.arguments[j.value..][0..j.len])) return false,
        .ret => |ref| if (p.names(f, ref)) return false,
        .branch, .trap => {},
    };
    return found;
}

// Each bit certifies that the address itself is never used except to access
// bytes or as an input of the sole call. Keep every occurrence of a
// forwarded input: a wrapper can pass the same slice to two different slots.
pub const ByteUses = struct {
    safe: Inputs,
    len: u8,
    from: [ir.max_arguments]u8,
    indirect: bool,

    const not_parameter = ir.max_arguments;

    pub const empty: ByteUses = .{ .safe = .empty, .len = 0, .from = undefined, .indirect = false };

    pub fn forwarded(uses: *const ByteUses, sources: Inputs) ?Inputs {
        if (!sources.subsetOf(uses.safe)) return null;
        var next: Inputs = .empty;
        for (uses.from[0..uses.len], 0..) |slot, i| {
            if (slot != not_parameter and sources.isSet(slot)) next.set(i);
        }
        return next;
    }

    // Stop at the indirect edge. Every possible callback must consume
    // these inputs itself, without forwarding them to another call.
    pub fn consumed(uses: *const ByteUses) Inputs {
        var result = uses.safe;
        for (uses.from[0..uses.len]) |slot| {
            if (slot != not_parameter) result.unset(slot);
        }
        return result;
    }
};

// Parameters are the leading definitions, numbered by ABI slot. A null
// or alignment check can trap but cannot pass the address on.
pub fn unusedInputs(f: ir.Function) Inputs {
    return scanInputs(f, .unused, null);
}

// A constructor may copy a handle into its borrowed result without using
// it as a destination. A leaf may stage the result on its stack. Nested
// calls taking a handle must themselves construct into private storage.
// The snapshot rechecks those callees before granting the proof.
pub fn constructorHandles(f: ir.Function, output: ir.Ref, handles: Inputs) Storage.Source {
    if (f.values[output].kind != .parameter or f.blocks.len != 1 or
        f.blocks[0].exit != .ret or f.blocks[0].exit.ret != output) return .unknown;
    var nested = false;
    var private_outputs = true;
    for (f.values) |v| switch (v.kind) {
        .parameter, .constant, .data, .alloc, .load => {},
        .binary => |b| if (b.op != .add or f.values[b.rhs].kind != .constant) return .unknown,
        .store => |st| {
            var ptr = st.ptr;
            while (f.values[ptr].kind == .binary) ptr = f.values[ptr].kind.binary.lhs;
            if (ptr != output and (f.arguments.len != 0 or f.values[ptr].kind != .alloc)) return .unknown;
        },
        .copy_bytes => |copy| if (copy.dst != output or f.values[copy.src].kind != .alloc) return .unknown,
        .call => |c| {
            if (c.target != null or c.variadic or c.abi.extended_result != null) return .unknown;
            const args = f.arguments[c.start..][0..c.len];
            if (args.len != 2 or f.values[args[1]].kind != .alloc) private_outputs = false;
            for (args) |arg| switch (f.values[arg].kind) {
                .alloc, .constant => {},
                .parameter => |slot| {
                    if (arg == output) return .unknown;
                    if (handles.isSet(slot)) nested = true;
                },
                else => return .unknown,
            };
        },
        else => return .unknown,
    };
    if (!nested) return .{ .constructor = handles };
    return if (private_outputs) .{ .nested = handles } else .unknown;
}

// A by-value scalar record can supply a word across a back edge only
// when its address never leaves direct loads, including after the call.
pub fn scalarInputs(f: ir.Function) Inputs {
    return scanInputs(f, .scalar, null);
}

pub fn recordInputs(f: ir.Function) Inputs {
    return scanInputs(f, .record, null);
}

// Keep all occurrences, even repeated arguments. A dispatch changes the
// obligation from the intact handle to the callback's first pointer.
pub const Handles = struct {
    pub const Edge = struct { from: ?u8, to: ?u8, target: union(enum) { direct: u32, callback: u32 } };
    safe: Inputs,
    context: bool,
    private_copy: ?PrivateCopy = null,
    edges: []const Edge,

    pub const empty: Handles = .{ .safe = .empty, .context = false, .edges = &.{} };

    // A single straight-line constructor writes the receiver and a static
    // table to fresh result storage. Keep the binding, never the table bytes.
    pub fn tableBinding(f: ir.Function) ?u32 {
        const v = f.values;
        if (f.blocks.len != 1 or f.blocks[0].exit != .ret or f.blocks[0].exit.ret != 1 or v.len != 5) return null;
        if (v[0].kind != .parameter or v[1].kind != .parameter or v[3].kind != .data) return null;
        for ([_]usize{ 2, 4 }, [_]ir.Ref{ 0, 3 }, [_]u32{ 0, 8 }) |i, value, offset| {
            if (v[i].width != .qword or v[i].kind != .store) return null;
            const st = v[i].kind.store;
            if (st.ptr != 1 or st.offset != offset or st.value != value) return null;
        }
        return v[3].kind.data;
    }

    // Until this use, neither spelling of the fresh result may escape.
    // Only after the entire interval checks out, require each earlier
    // direct user to consume the same handle on every replay. Repeated
    // arguments share the factory but must each pass the read check.
    pub fn factory(f: ir.Function, bindings: anytype, site: ir.Ref, input: usize) ?u32 {
        const maker = findFactory(f, bindings, site, input, false) orelse return null;
        const ref = bindings[maker].call_ref.?;
        const proof = bindings[bindingIndex(bindings, site).?].dependency.require_reads.?;
        for (bindings) |*b| {
            const use = b.call_ref orelse continue;
            if (use <= ref or use >= site or b.dependency.require_reads != null) continue;
            const c = f.values[use].kind.call;
            var handles: Inputs = .empty;
            for (f.arguments[c.start..][0..c.len], 0..) |arg, slot| {
                if (arg == ref) handles.set(slot);
            }
            if (handles.count() == 0) continue;
            b.dependency.require_reads = .{ .site = proof.site, .slots = .empty, .handles = handles, .writer = null, .factory = maker };
        }
        return maker;
    }

    pub fn findFactory(f: ir.Function, bindings: anytype, site: ir.Ref, input: usize, comptime loan: bool) ?u32 {
        const values = f.values;
        const args = f.arguments;
        if (values[site].kind != .call) return null;
        const call = values[site].kind.call;
        const ref = args[call.start..][0..call.len][input];
        const k = values[ref].kind;
        if (k != .call or k.call.target != null or k.call.len != 2) return null;
        const dst = args[k.call.start + 1];
        if (dst + 1 != ref or values[dst].kind != .alloc or values[dst].kind.alloc.size != 16) return null;
        const first = ref + 1;
        // A later use on a back edge can precede the next execution.
        var end = site + 1;
        for (f.blocks) |block| {
            if (block.end <= site or block.exit != .repeat) continue;
            const target = block.exit.repeat.target;
            if (target == 0 or f.blocks[target - 1].end <= site) end = block.end;
        }
        var required: Inputs = .empty;
        required.set(0);
        required.set(1);
        const uses: Expansion = .{ .values = values[first..end], .first = first, .arguments = args, .blocks = f.blocks, .inputs = &.{ ref, dst }, .required = required, .result = null };
        if (!required.subsetOf(scanInputs(uses, .factory, null))) return null;
        for (uses.values, first..) |v, i| {
            if (v.kind != .call) continue;
            const c = v.kind.call;
            for (args[c.start..][0..c.len], 0..) |arg, slot| {
                if (arg == dst) return null;
                if (arg != ref) continue;
                const binding = bindingIndex(bindings, @intCast(i)) orelse return null;
                if (loan) {
                    if (i == site and input == slot) continue;
                    if (slot == 1 and bindings[binding].dependency.dispatch_loan) continue;
                    return null;
                }
                if (bindings[binding].dependency.require_reads) |proof| {
                    if (!proof.handles.isSet(slot)) return null;
                } else if (i >= site or c.variadic) return null;
            }
        }
        return bindingIndex(bindings, ref);
    }

    // Only transfer the context to a method loaded from this same handle.
    // Resolution still has to prove both the table and the selected body.
    pub fn methodCall(f: ir.Function, ref: ir.Ref) ?struct { handle: ir.Ref, offset: u32 } {
        const c = f.values[ref].kind.call;
        if (c.len == 0 or c.variadic or c.abi.extended_result != null) return null;
        const method = f.values[c.target orelse return null];
        const ctx = f.values[f.arguments[c.start]];
        if (method.kind != .load or ctx.kind != .load or ctx.width != .qword or ctx.kind.load.offset != 0) return null;
        const table = f.values[method.kind.load.ptr];
        if (table.kind != .load or table.width != .qword or table.kind.load.offset != 8 or table.kind.load.ptr != ctx.kind.load.ptr) return null;
        return .{ .handle = ctx.kind.load.ptr, .offset = method.kind.load.offset };
    }

    pub fn allocatorMethod(f: ir.Function, ref: ir.Ref, op: Callbacks.AllocatorMethod) ?Callbacks.AllocatorMethod {
        const m = methodCall(f, ref) orelse return null;
        const c = f.values[ref].kind.call;
        return switch (op) {
            .alloc => if (m.offset == @offsetOf(Allocator.VTable, "alloc") and c.len == 4) op else null,
            .remap => if (m.offset == @offsetOf(Allocator.VTable, "remap") and c.len == 6) op else null,
            .free => if (m.offset == @offsetOf(Allocator.VTable, "free") and c.len == 5) op else null,
            .resize => if (m.offset == @offsetOf(Allocator.VTable, "resize") and c.len == 6) op else null,
        };
    }

    // Frame and Sema record indirect calls in emission order. Count back
    // from the end of the prefix, usually just past the allocation.
    pub fn allocatorResult(f: ir.Function, indirect: []const Callbacks.Call, ref: ir.Ref, op: Callbacks.AllocatorMethod) bool {
        if (f.values[ref].kind != .call or allocatorMethod(f, ref, op) == null) return false;
        var index = indirect.len;
        for (f.values[ref..]) |v| if (v.kind == .call and v.kind.call.target != null) {
            if (index == 0) return false;
            index -= 1;
        };
        return indirect[index].allocator == op;
    }

    // Only ptr[0..new_len] denotes the full remap result. A range from
    // another call or with a different bound cannot inherit its storage.
    pub fn remappedRange(f: ir.Function, indirect: []const Callbacks.Call, ptr: ir.Ref, len: ir.Ref) bool {
        const base = addressBase(f.values, ptr);
        if (!allocatorResult(f, indirect, base, .remap)) return false;
        const requested = f.arguments[f.values[base].kind.call.start + 4];
        if (len == requested) return true;
        const size = f.values[len].kind;
        if (size != .binary or size.binary.op != .sub or size.binary.lhs != requested) return false;
        const start = f.values[size.binary.rhs].kind;
        return start == .constant and start.constant == 0;
    }

    pub fn dispatch(f: ir.Function, ref: ir.Ref) ?struct { slot: u8, offset: u32 } {
        const method = methodCall(f, ref) orelse return null;
        const base = f.values[method.handle].kind;
        if (base != .parameter) return null;
        return .{ .slot = base.parameter, .offset = method.offset };
    }

    fn contextArg(values: []const ir.Value, arg: ir.Ref) bool {
        if (arg == 0) return true;
        const k = values[arg].kind;
        return k == .binary and k.binary.op == .add and k.binary.lhs == 0 and values[k.binary.rhs].kind == .constant;
    }

    pub fn analyze(a: Allocator, f: ir.Function, bindings: anytype, candidates: Inputs, receiver: bool) !Handles {
        var safe = candidates;
        if (safe.count() != 0) safe.setIntersection(scanInputs(f, .handle, null));
        const context = receiver and scanInputs(f, .context, null).isSet(0);
        if (safe.count() == 0 and !context) return .empty;
        var edges: std.ArrayList(Edge) = .empty;
        for (f.values, 0..) |v, i| {
            if (v.kind != .call) continue;
            const c = v.kind.call;
            if (c.target != null) {
                const d = dispatch(f, @intCast(i)) orelse continue;
                if (safe.isSet(d.slot)) try edges.append(a, .{ .from = d.slot, .to = null, .target = .{ .callback = d.offset } });
                continue;
            }
            for (f.arguments[c.start..][0..c.len], 0..) |arg, slot| {
                if (context and slot == 0 and contextArg(f.values, arg)) {
                    const binding = bindingIndex(bindings, @intCast(i)) orelse return .empty;
                    try edges.append(a, .{ .from = null, .to = null, .target = .{ .direct = binding } });
                }
                const k = f.values[arg].kind;
                if (k != .parameter or !safe.isSet(k.parameter)) continue;
                const binding = bindingIndex(bindings, @intCast(i)) orelse return .empty;
                try edges.append(a, .{ .target = .{ .direct = binding }, .from = k.parameter, .to = @intCast(slot) });
            }
        }
        return .{ .safe = safe, .context = context, .edges = edges.items };
    }
};

// Only the address is private. The caller checks the contents separately.
// Charge every incoming edge before an address can lose its identity in
// a merge or loop parameter.
pub fn readAddresses(f: ir.Function) Inputs {
    return scanInputs(f, .address, null);
}

// Only direct stores or a single forwarded call may touch an output.
// Propagate missing stores down both arms, excluding error returns. A
// forwarded store remains conditional on the current callee's proof.
pub const Output = struct {
    slot: u8,
    all_returns: bool = false,
    source: union(enum) { store: ir.Width, forward: struct { binding: u32, slot: u8 } },

    pub fn analyze(scratch: Allocator, arena: Allocator, f: ir.Function, bindings: anytype, writable: Inputs, arrays: Inputs, error_void: bool) ![]const Output {
        const safe = scanInputs(f, .output, null);
        // A mutable array may accompany the word only as a destination.
        // Reading or forwarding it could supply an undefined word.
        if (!error_void and arrays.differenceWith(safe).count() != 0) return &.{};
        var candidates = writable.intersectWith(safe);
        // A loop may reload its output in a state reached only after a
        // store. Check that path just as for an expanded call.
        if (candidates.count() == 0 and writable.count() == 1 and arrays.count() == 0) {
            for (f.values) |v| {
                if (v.kind != .load) continue;
                const ptr = v.kind.load.ptr;
                const dest = f.values[ptr].kind;
                if (dest != .parameter or !writable.isSet(dest.parameter)) continue;
                if (!try WordOutputs.definiteStore(scratch, f.values, f.blocks, f.arguments, ptr, v.width)) return &.{};
                return arena.dupe(Output, &.{.{ .slot = dest.parameter, .all_returns = true, .source = .{ .store = v.width } }});
            }
        }
        // A second writable parameter may actually supply the first one's
        // value. Never certify a copy from a potentially undefined input.
        if (!error_void and candidates.count() != writable.count()) return &.{};
        if (candidates.count() == 0) return &.{};
        var all_returns = candidates;
        var sources: [ir.max_arguments]?Output = @splat(null);
        const missing = try scratch.alloc(Inputs, f.blocks.len);
        @memset(missing, .empty);
        missing[0] = candidates;
        const on_success = try scratch.alloc(Inputs, f.blocks.len);
        @memset(on_success, .empty);
        var first: ir.Ref = 0;
        for (f.blocks, 0..) |block, i| {
            var pending = missing[i];
            for (f.values[first..block.end], first..) |v, index| switch (v.kind) {
                .store => |store| {
                    const ptr = f.values[store.ptr].kind;
                    if (ptr != .parameter or store.offset != 0) continue;
                    const slot = ptr.parameter;
                    if (sources[slot]) |old| if (old.source != .store or old.source.store != v.width) candidates.unset(slot);
                    sources[slot] = .{ .slot = slot, .source = .{ .store = v.width } };
                    pending.unset(slot);
                },
                .call => |c| for (f.arguments[c.start..][0..c.len], 0..) |arg, dest| {
                    const ptr = f.values[arg].kind;
                    if (!error_void and ptr == .parameter and arrays.isSet(ptr.parameter)) return &.{};
                    if (ptr != .parameter or !candidates.isSet(ptr.parameter)) continue;
                    const slot = ptr.parameter;
                    const binding = bindingIndex(bindings, @intCast(index));
                    if (sources[slot] != null or binding == null) {
                        candidates.unset(slot);
                        continue;
                    }
                    const b = bindings[binding.?];
                    const split = b.try_split orelse b.catch_split orelse {
                        candidates.unset(slot);
                        continue;
                    };
                    sources[slot] = .{ .slot = slot, .source = .{ .forward = .{ .binding = binding.?, .slot = @intCast(dest) } } };
                    // Remapping error codes can put branches between the call
                    // and its status test. Only the zero edge proves a write.
                    on_success[split].set(slot);
                },
                else => {},
            };
            first = block.end;
            switch (block.exit) {
                .ret => |ref| {
                    const status = f.values[ref].kind;
                    all_returns = all_returns.differenceWith(pending);
                    if (!error_void or (!block.returns_error and (status != .constant or status.constant == 0))) candidates = candidates.differenceWith(pending);
                },
                .branch => |b| {
                    missing[b.no].setUnion(pending.differenceWith(on_success[i]));
                    missing[b.yes].setUnion(pending);
                },
                .jump => |j| missing[j.target].setUnion(pending),
                .enter => |e| missing[e.target].setUnion(pending),
                // A back edge can only remove missing bits. The first entry
                // already covers the zero-trip path and every later trip.
                .repeat, .trap => {},
            }
        }
        var outputs: std.ArrayList(Output) = .empty;
        var slots = candidates.iterator(.{});
        while (slots.next()) |slot| if (sources[slot]) |*source| {
            source.all_returns = all_returns.isSet(slot);
            try outputs.append(arena, source.*);
        };
        return outputs.items;
    }
};

// A borrowed address can be split and forwarded more than once. Keep the
// binding and destination slot for every occurrence, not the old body.
pub const Loans = struct {
    pub const Edge = struct { binding: u32, from: u8, to: u8 };
    addresses: Inputs,
    exact: Inputs,
    edges: []const Edge,

    pub const empty: Loans = .{ .addresses = .empty, .exact = .empty, .edges = &.{} };

    fn source(scan: InputScan, ref: ir.Ref) ?u8 {
        const value = scan.values[ref];
        return if (value.kind == .parameter) value.kind.parameter else scan.derivedInput(value);
    }

    // Address loans allow offsets and writes through the pointer. Dispatch
    // arguments must stay read-only and forward the exact parameter word.
    pub fn analyze(a: Allocator, f: ir.Function, bindings: anytype, candidates: Inputs, records: bool) !Loans {
        var addresses = candidates;
        if (addresses.count() != 0) addresses.setIntersection(scanInputs(f, .address_loan, null));
        const exact = if (records) scanInputs(f, .exact_loan, null) else Inputs.empty;
        const safe = addresses.unionWith(exact);
        if (safe.count() == 0) return .empty;
        const scan: InputScan = .{ .values = f.values, .mode = .address };
        var edges: std.ArrayList(Edge) = .empty;
        for (f.values, 0..) |v, i| {
            if (v.kind != .call) continue;
            const c = v.kind.call;
            if (c.target != null or c.variadic) continue;
            for (f.arguments[c.start..][0..c.len], 0..) |arg, slot| {
                const from = source(scan, arg) orelse continue;
                if (!safe.isSet(from)) continue;
                const binding = bindingIndex(bindings, @intCast(i)) orelse return .empty;
                try edges.append(a, .{ .binding = binding, .from = from, .to = @intCast(slot) });
            }
        }
        return .{ .addresses = addresses, .exact = exact, .edges = edges.items };
    }
};

// A thin method passes the receiver after the context, preserving the
// remaining words (including the hidden output) in their original slots.
pub fn receiverDispatch(f: ir.Function, count: usize) ?u32 {
    if (count < 3 or f.blocks.len != 1 or f.values.len != count + 5) return null;
    const site: ir.Ref = @intCast(count + 3);
    for (f.values[count..site]) |v| if (v.kind != .load) return null;
    if (f.values[site].kind != .call or f.values[site + 1].kind != .trace_push or f.values[site + 1].kind.trace_push != site) return null;
    const c = f.values[site].kind.call;
    const d = Handles.dispatch(f, site) orelse return null;
    if (d.slot != 1 or c.len != count or f.arguments[c.start + 1] != 0) return null;
    for (f.arguments[c.start..][2..count], 2..) |arg, i| if (arg != i) return null;
    return d.offset;
}

pub fn byteUses(f: ir.Function) ByteUses {
    var uses: ByteUses = .empty;
    uses.safe = scanInputs(f, .bytes, &uses);
    return uses;
}

// Walk just the words reaching this edge. A copied or offset incoming
// slice still predates the frame. Never infer that from instruction order:
// loads, call results, merges and loop parameters can all carry aliases.
pub fn independentCall(values: []const ir.Value, arguments: []const ir.Ref, ref: ir.Ref, allow_parameters: bool) bool {
    const call = values[ref].kind.call;
    if (call.target != null or call.abi.extended_result != null) return false;
    for (arguments[call.start..][0..call.len]) |arg| {
        var word = arg;
        while (true) switch (values[word].kind) {
            .constant, .data => break,
            .parameter => if (allow_parameters) break else return false,
            .copy => |source| word = source,
            .binary => |op| {
                if (op.op != .add or values[op.rhs].kind != .constant) return false;
                word = op.lhs;
            },
            else => return false,
        };
    }
    return true;
}

// Expansion has no parameter definitions or final ret. Match actual caller
// refs (including aliases) in just the new values and exits. Argument ranges
// still index the caller's full argument list.
pub const Expansion = struct {
    values: []const ir.Value,
    first: usize,
    blocks: []const ir.Block,
    arguments: []const ir.Ref,
    inputs: []const ir.Ref,
    required: Inputs,
    result: ?ir.Ref,

    pub fn unused(f: Expansion) bool {
        return f.required.subsetOf(scanInputs(f, .unused, null));
    }

    // The expansion may read local slices, but only bytes can accompany the
    // original records into direct calls. Replay checks those callees again.
    pub fn forwardsBytes(f: Expansion, handle: ir.Ref, writer: ir.Ref) bool {
        if (!f.required.subsetOf(scanInputs(f, .forward, null))) return false;
        for (f.values) |v| switch (v.kind) {
            .store, .copy_bytes => return false,
            .call => |c| {
                if (c.variadic or c.abi.extended_result != null) return false;
                for (f.arguments[c.start..][0..c.len]) |arg| {
                    if (arg == writer or arg == handle) continue;
                    if (arg < f.first) return false;
                    const word = f.values[arg - f.first];
                    if (word.width != .byte or (word.kind != .constant and word.kind != .load)) return false;
                }
            },
            else => {},
        };
        return true;
    }

    // Direct calls keep their replay checks. An indirect call has no
    // binding to check, so require both its target and arguments to come
    // from the live inputs, never the address of the handle copy itself.
    pub fn lendsInputs(f: Expansion, handle: ir.Ref) bool {
        if (f.required.subsetOf(scanInputs(f, .forward, null))) return true;
        if (f.result == handle) return false;
        var indirect = false;
        for (f.values) |v| switch (v.kind) {
            .load, .constant, .data, .bounds => {},
            .binary => |op| if (op.lhs == handle or op.rhs == handle) return false,
            .call => |c| {
                if (c.variadic or c.abi.extended_result != null or !f.inputField(c.target orelse return false)) return false;
                for (f.arguments[c.start..][0..c.len]) |arg| {
                    if (arg == handle) return false;
                    if (std.mem.findScalar(ir.Ref, f.inputs, arg) != null or f.inputField(arg)) continue;
                    if (arg < f.first) return false;
                    switch (f.values[arg - f.first].kind) {
                        .constant, .data => {},
                        else => return false,
                    }
                }
                indirect = true;
            },
            // Allow recording a byte returned by the callback, not
            // publishing an address loaded from another input.
            .store => |st| {
                if (v.width != .byte or st.value < f.first) return false;
                const source = f.values[st.value - f.first];
                if (source.width != .byte or source.kind != .call) return false;
            },
            else => return false,
        };
        return indirect;
    }

    fn inputField(f: Expansion, ref: ir.Ref) bool {
        const base = f.loadBase(ref) orelse return false;
        return std.mem.findScalar(ir.Ref, f.inputs, base) != null;
    }

    pub fn readsAddress(f: Expansion, slot: usize) bool {
        if (f.inputs[slot] >= f.first) return false;
        var read = f;
        read.required = .empty;
        read.required.set(slot);
        return scanInputs(read, .address, null).isSet(slot);
    }

    pub const Dispatch = struct { start: usize, end: usize, handle: ir.Ref };

    // The nested expansion already proved the callback's receiver and
    // handle. Check all other instructions, block edges and the result.
    pub fn onlyDispatch(f: Expansion, dispatch: Dispatch, slots: []const usize) bool {
        const first = f.first;
        if (dispatch.start < first or dispatch.end > first + f.values.len) return false;
        if (f.required.count() != 1 or f.inputs[f.required.findFirstSet().?] != dispatch.handle) return false;
        var rest = f;
        for (slots) |slot| {
            if (f.inputs[slot] == dispatch.handle or f.inputs[slot] >= first) return false;
            rest.required.set(slot);
        }
        if (slots.len == 2 and f.inputs[slots[0]] == f.inputs[slots[1]]) return false;
        // Each borrowed pointer may initialize one field of the same fresh
        // record. Charge every other use, including edges and later stores.
        const before = f.values[0 .. dispatch.start - first];
        var owner: ?ir.Ref = null;
        var offset: ?u32 = null;
        var start: usize = 0;
        for (slots) |slot| {
            for (before[start..], start..) |v, index| {
                if (v.kind != .store or v.kind.store.value != f.inputs[slot]) continue;
                const dst = v.kind.store.ptr;
                if (dst < first or before[dst - first].kind != .alloc or v.width != .qword) return false;
                if (owner != null and (owner != dst or offset == v.kind.store.offset)) return false;
                owner = dst;
                offset = v.kind.store.offset;
                rest.values = before[start..index];
                if (!rest.unused()) return false;
                rest.blocks = &.{};
                start = index + 1;
                break;
            } else return false;
        }
        rest.values = before[start..];
        if (!rest.unused()) return false;
        rest.values = f.values[dispatch.end - first ..];
        return rest.unused();
    }

    // The handle is copied, but the receiver must reach the callback by its
    // original address. Sema checks that any remaining arguments are passed
    // by value. Only their private construction may write memory here.
    pub fn dispatches(f: Expansion, site: ir.Ref, receiver: ir.Ref, handle: ir.Ref) bool {
        const first = f.first;
        if (site < first or site - first >= f.values.len or receiver == handle) return false;
        for (f.values, first..) |v, index| switch (v.kind) {
            .alloc, .constant, .load, .merge, .trace_push => {},
            .store => |st| {
                if (st.ptr < first or f.values[st.ptr - first].kind != .alloc) return false;
                if (st.value < first) return false;
                switch (f.values[st.value - first].kind) {
                    .constant, .load => {},
                    else => return false,
                }
            },
            .call => |call| {
                if (index != site or call.len < 2 or call.abi.extended_result != null) return false;
                const args = f.arguments[call.start..][0..call.len];
                if (args[1] != receiver or f.loadBase(args[0]) != handle) return false;
                const table = f.loadBase(call.target orelse return false) orelse return false;
                if (f.loadBase(table) != handle) return false;
            },
            else => return false,
        };
        return f.values[site - first].kind == .call;
    }

    fn loadBase(f: Expansion, ref: ir.Ref) ?ir.Ref {
        if (ref < f.first) return null;
        const v = f.values[ref - f.first];
        return if (v.kind == .load and v.width == .qword) v.kind.load.ptr else null;
    }
};

// Keep the forwarding edge, not the result of checking the scratch writer.
// It can be recompiled without either of its callers changing.
pub const Gather = struct {
    binding: u32,
    from: u8,
    to: u8,

    pub fn analyze(f: ir.Function, bindings: anytype, slot: u8) ?Gather {
        if (!scanInputs(f, .table, null).isSet(slot)) return null;
        var edge: ?Gather = null;
        for (f.values, 0..) |v, i| {
            if (v.kind != .call) continue;
            const c = v.kind.call;
            for (f.arguments[c.start..][0..c.len], 0..) |arg, j| {
                if (arg != slot) continue;
                if (edge != null or c.target != null or c.variadic) return null;
                const binding = bindingIndex(bindings, @intCast(i)) orelse return null;
                const scratch = bindings[binding].dependency.scratch_input orelse return null;
                if (scratch == j) return null;
                edge = .{ .binding = binding, .from = slot, .to = @intCast(j) };
            }
        }
        return edge;
    }
};

// A synchronous callback can receive the original table in a by-value
// message. Before dispatch, only private copies may be written. Afterwards
// only the callback's scalar result can be copied out, never the message.
pub fn dispatchesTable(f: ir.Function, slot: ir.Ref, handle: ir.Ref, output: ir.Ref, message: ir.Ref) bool {
    var result: ?ir.Ref = null;
    var table: ?ir.Ref = null;
    var length_store: ?usize = null;
    var copied = false;
    for (f.values, 0..) |v, i| switch (v.kind) {
        .parameter, .alloc, .constant, .load, .merge, .narrow, .trace_push => {},
        .binary => |b| if (b.op != .add or f.values[b.rhs].kind != .constant) return false,
        .store => |st| {
            const source = f.values[st.value].kind;
            if (result) |payload| {
                if (st.ptr != output or st.offset != 0 or source != .load or source.load.ptr != payload) return false;
                copied = true;
                continue;
            }
            if (i == length_store) continue;
            const dst = (ir.baseAddress(f.values, st.ptr) catch return false) orelse return false;
            if (f.values[dst.base].kind != .alloc) return false;
            if (dst.base == table and dst.offset < 16 and st.offset < 16 - dst.offset) return false;
            if (source == .constant) continue;
            if (source != .parameter and source != .load) return false;
            // Follow both words of the slice through private record copies.
            if (st.value == slot or (source == .load and source.load.ptr == table and source.load.offset == 0)) {
                if (i + 1 >= message or st.offset != 0 or v.width != .qword or f.values[st.ptr].kind != .alloc) return false;
                const next = f.values[i + 1];
                if (next.kind != .store or next.width != .qword) return false;
                const len = next.kind.store;
                if (len.ptr != st.ptr or len.offset != 8) return false;
                if (table) |prev| {
                    const n = f.values[len.value].kind;
                    if (source != .load or n != .load or n.load.ptr != prev or n.load.offset != 8) return false;
                } else if (len.value != slot + 1) return false;
                table = st.ptr;
                length_store = i + 1;
            }
        },
        .call => |c| {
            if (i != message or c.len != 3 or c.variadic or c.abi.extended_result != null or i >= f.blocks[0].end) return false;
            const args = f.arguments[c.start..][0..3];
            const target = f.values[c.target orelse return false].kind;
            if (target != .load) return false;
            const ops = f.values[target.load.ptr].kind;
            const context = f.values[args[0]].kind;
            if (ops != .load or ops.load.ptr != handle or context != .load or context.load.ptr != handle) return false;
            if (args[1] != table or args[1] == args[2] or f.values[args[2]].kind != .alloc) return false;
            result = args[2];
        },
        .copy_bytes => |copy| {
            if (copy.src != result or copy.dst != output or copy.bytes > 8) return false;
            copied = true;
        },
        else => return false,
    };
    return copied;
}

// A fresh record can lend its address independently of the descriptors
// loaded from it. Follow every use of the address, including calls before
// the guarded site and calls reachable on a back edge. Preserve word zero
// so dispatch can only use the constructor's immutable table.
pub const Receiver = struct {
    pub const Edge = union(enum) { direct: u32, method: u32, other: ?u32 };
    pub const Loan = struct { factory: u32, edges: []const Edge };

    // No store can make the hidden output reachable through a field.
    pub fn table(f: ir.Function, output: ir.Ref) ?u32 {
        if (f.blocks.len != 1 or f.blocks[0].exit != .ret or f.blocks[0].exit.ret != output) return null;
        var binding: ?u32 = null;
        for (f.values) |v| switch (v.kind) {
            .parameter, .constant, .data => {},
            .store => |st| {
                if (st.ptr != output or st.value == output) return null;
                const value = f.values[st.value].kind;
                if (value == .store) return null;
                if (st.offset >= 8) continue;
                if (binding != null or st.offset != 0 or v.width != .qword or value != .data) return null;
                binding = value.data;
            },
            else => return null,
        };
        return binding;
    }

    fn destination(values: []const ir.Value, arguments: []const ir.Ref, ref: ir.Ref) ?ir.Ref {
        const init = values[ref].kind;
        if (init != .call) return null;
        const c = init.call;
        if (c.target != null or c.len == 0 or c.variadic or c.abi.extended_result != null) return null;
        const args = arguments[c.start..][0..c.len];
        const dst = args[c.len - 1];
        if (dst + 1 != ref or values[dst].kind != .alloc) return null;
        for (args[0 .. c.len - 1]) |arg| if (arg == dst) return null;
        return dst;
    }

    // A constructor returns its hidden output argument. Check both names
    // for the receiver against calls, stores, block edges and the result.
    pub fn reads(f: Expansion, other: ir.Ref) bool {
        const ref = f.inputs[0];
        if (ref >= f.first or ref == other) return false;
        var uses = f;
        uses.values = f.values[f.first..];
        if (f.values[ref].kind == .alloc) return uses.readsAddress(0);
        const dst = destination(f.values, f.arguments, ref) orelse return false;
        if (dst == other) return false;
        uses.inputs = &.{ ref, dst };
        uses.required.set(0);
        uses.required.set(1);
        return uses.required.subsetOf(scanInputs(uses, .address, null));
    }

    // Before and during expansion both spellings must stay private. Only
    // the expanded calls themselves can borrow the constructor result.
    pub fn factory(f: Expansion, bindings: anytype) ?u32 {
        if (f.inputs.len != 1) return null;
        const ref = f.inputs[0];
        if (ref >= f.first) return null;
        const dst = destination(f.values, f.arguments, ref) orelse return null;
        var uses = f;
        uses.first = ref + 1;
        uses.values = f.values[uses.first..];
        uses.inputs = &.{ dst, ref };
        uses.required.set(0);
        uses.required.set(1);
        if (!uses.required.subsetOf(scanInputs(uses, .factory, null))) return null;
        for (uses.values, uses.first..) |v, i| {
            if (v.kind != .call) continue;
            const c = v.kind.call;
            if (i < f.first or c.variadic or c.abi.extended_result != null or c.len == 0) return null;
            const args = f.arguments[c.start..][0..c.len];
            if (args[0] != ref) return null;
            for (args[1..]) |arg| if (arg == ref or arg == dst) return null;
        }
        return bindingIndex(bindings, ref);
    }

    pub fn loan(a: Allocator, f: ir.Function, bindings: anytype, ref: ir.Ref) !?Loan {
        const dst = destination(f.values, f.arguments, ref) orelse return null;
        if (f.values[ref].kind.call.len != 3) return null;
        const maker = bindingIndex(bindings, ref) orelse return null;
        const edges = try analyze(a, f, bindings, &.{ ref, dst }) orelse return null;
        return .{ .factory = maker, .edges = edges };
    }

    // Only the first spelling may be forwarded. Check the hidden output
    // as well, since it aliases the constructor's returned pointer.
    pub fn analyze(a: Allocator, f: ir.Function, bindings: anytype, inputs: []const ir.Ref) !?[]const Edge {
        const ref = inputs[0];
        var required: Inputs = .empty;
        for (0..inputs.len) |i| required.set(i);
        const first = ref + 1;
        const uses: Expansion = .{ .values = f.values[first..], .first = first, .arguments = f.arguments, .blocks = f.blocks, .inputs = inputs, .required = required, .result = null };
        if (!required.subsetOf(scanInputs(uses, .receiver, null))) return null;
        var edges: std.ArrayList(Edge) = .empty;
        for (uses.values, first..) |v, i| {
            if (v.kind != .call) continue;
            const c = v.kind.call;
            if (c.len == 0 or f.arguments[c.start] != ref) {
                // For a borrowed parameter, expanded callers also need to
                // check unrelated calls for publication of the contents.
                if (inputs.len == 1) try edges.append(a, .{ .other = if (c.target == null) bindingIndex(bindings, @intCast(i)) else null });
                continue;
            }
            if (c.variadic or c.abi.extended_result != null) return null;
            if (c.target) |target| {
                const method = f.values[target];
                if (method.kind != .load or method.width != .qword) return null;
                const base = f.values[method.kind.load.ptr];
                if (base.kind != .load or base.width != .qword or base.kind.load.ptr != ref or base.kind.load.offset != 0) return null;
                try edges.append(a, .{ .method = method.kind.load.offset });
            } else {
                const binding = bindingIndex(bindings, @intCast(i)) orelse return null;
                try edges.append(a, .{ .direct = binding });
            }
        }
        return edges.items;
    }
};

const Scan = enum { unused, output, bytes, scalar, record, handle, context, address, forward, factory, table, receiver, address_loan, exact_loan };

fn scanInputs(f: anytype, comptime purpose: Scan, bytes: ?*ByteUses) Inputs {
    const mode = switch (purpose) {
        .address_loan, .exact_loan => Scan.address,
        .output => Scan.unused,
        else => purpose,
    };
    const expanded = @TypeOf(f) == Expansion;
    var scan = if (expanded)
        ExpandedScan{ .inputs = f.inputs, .unused = f.required, .first = f.first, .values = if (mode == .address) f.values else &.{} }
    else
        InputScan{ .values = f.values, .mode = if (purpose == .output) .output else mode };
    if (expanded) if (f.result) |ref| scan.use(ref);
    for (f.values, 0..) |v, index| switch (v.kind) {
        .parameter => |slot| if (mode == .receiver) continue else if (expanded) return .empty else scan.unused.set(slot),
        .constant, .alloc, .data, .merge, .loop_param => {},
        .return_address => if (mode != .handle and mode != .context and mode != .receiver and purpose != .address_loan) return .empty,
        .poison => |p| {
            if (mode != .handle and mode != .context and mode != .receiver and mode != .address and purpose != .output) return .empty;
            // Poison yields its destination. An expansion can defer a direct
            // input to uses of that result, just as for a single offset.
            if (!expanded or mode != .address or p.dst >= f.first) scan.use(p.dst);
            scan.use(p.bytes);
        },
        .atomic_load => if (mode != .context) return .empty,
        .atomic_rmw => |a| if (mode == .context) scan.use(a.value) else return .empty,
        .cmpxchg => |a| {
            if (mode != .context) return .empty;
            scan.use(a.expected);
            scan.use(a.value);
        },
        .call => |c| {
            if (expanded and mode != .receiver and c.target != null) return .empty;
            if (c.abi.extended_result) |result| scan.use(result.ptr);
            if (mode == .forward or mode == .factory) continue;
            if (!expanded) if (bytes) |uses| {
                if (c.variadic or c.len == 0 or uses.len != 0) return .empty;
                if (c.target) |target| {
                    scan.use(target);
                    uses.indirect = true;
                }
                for (f.arguments[c.start..][0..c.len], 0..) |arg, i| {
                    const value = f.values[arg].kind;
                    if (value == .parameter) {
                        uses.from[i] = value.parameter;
                    } else {
                        // A projected context may accompany the slice. Charge
                        // derived addresses here rather than losing their base.
                        scan.use(arg);
                        uses.from[i] = ByteUses.not_parameter;
                    }
                }
                uses.len = c.len;
                continue;
            };
            if (c.target) |target| scan.use(target);
            for (f.arguments[c.start..][0..c.len], 0..) |arg, slot| {
                if (mode == .receiver and slot == 0 and arg == f.inputs[0]) continue;
                if ((mode == .handle or mode == .table or ((purpose == .exact_loan or purpose == .output) and !c.variadic)) and c.target == null and f.values[arg].kind == .parameter) continue;
                if (purpose == .address_loan and c.target == null and !c.variadic and Loans.source(scan, arg) != null) continue;
                if (mode == .handle and slot == 0 and Handles.dispatch(f, @intCast(index)) != null) continue;
                if (mode == .context and slot == 0 and c.target == null and Handles.contextArg(f.values, arg)) continue;
                scan.use(arg);
            }
        },
        .load => |l| {
            if (mode == .address or mode == .context or mode == .receiver) continue;
            if (mode == .scalar and f.values[l.ptr].kind == .parameter) continue;
            if ((mode == .record or mode == .handle) and (f.values[l.ptr].kind == .parameter or v.width == .byte)) continue;
            if (mode == .handle and scan.fieldInput(f.values[l.ptr]) != null) {
                for (f.values[index + 1 ..], index + 1..) |next, i| {
                    if (next.kind == .call and next.kind.call.target == @as(ir.Ref, @intCast(index)) and Handles.dispatch(f, @intCast(i)) != null) break;
                } else scan.use(l.ptr);
                continue;
            }
            if (bytes != null and v.width == .byte) continue;
            scan.use(l.ptr);
        },
        .store => |s| {
            // A store yields the stored word, never its destination. Unlike
            // copy_bytes, it cannot expose the destination through its result.
            const through = purpose == .output or mode == .context or (!expanded and mode == .address and purpose != .exact_loan) or (bytes != null and v.width == .byte);
            if (!through and !(mode == .receiver and s.offset >= 8)) scan.use(s.ptr);
            scan.use(s.value);
        },
        .copy_bytes => |c| {
            if (mode != .address) scan.use(c.src);
            // Address loans permit writing through the destination. The
            // copy also yields that address; charge it at its uses below.
            if (purpose != .address_loan) scan.use(c.dst);
        },
        .binary => |b| {
            // checkCopy compares (dst -| src) | (src -| dst) only to trap.
            // Charge both operands if the distance reaches any other use.
            if (!expanded and mode == .address and (b.op == .sub_sat or b.op == .bit_or)) continue;
            if (expanded) {
                if (mode != .address or b.op != .add or b.lhs >= f.first) scan.use(b.lhs);
            } else if (scan.derivedInput(v) == null) scan.use(b.lhs);
            scan.use(b.rhs);
        },
        // The preceding binary already accounted for both inputs to this flag.
        .overflow => if (purpose != .output) return .empty,
        .check_overflow => |ref| if (purpose == .output) scan.use(ref) else return .empty,
        // The bound can trap but only the index flows to the result.
        .bounds => |b| scan.use(b.index),
        .shift => |shift| {
            if (mode != .forward and mode != .handle and mode != .context and mode != .address and mode != .factory and mode != .receiver and mode != .unused) return .empty;
            scan.use(shift.operand);
            scan.use(shift.count);
        },
        .float_unary => |u| if (purpose == .output) scan.use(u.operand) else return .empty,
        inline .float_binary, .float_compare => |b| if (purpose == .output) {
            scan.use(b.lhs);
            scan.use(b.rhs);
        } else return .empty,
        .unary => |u| if (mode == .address or mode == .factory or mode == .receiver or mode == .handle) scan.use(u.operand) else return .empty,
        .narrow => |n| scan.use(n.operand),
        .nonnegative => |ref| if (!expanded and mode == .address) scan.use(ref) else return .empty,
        .trace_push, .trace_restore => |ref| if (expanded or mode == .scalar or mode == .address or mode == .handle or mode == .context or mode == .table or mode == .unused) scan.use(ref) else return .empty,
        .trace_save => if (!expanded and mode != .scalar and mode != .address and mode != .handle and mode != .context and mode != .table and mode != .unused) return .empty,
        .copy, .widen, .widen_signed, .check_exact => |ref| scan.use(ref),
        else => return .empty,
    };
    for (f.blocks) |b| switch (b.exit) {
        .trap => {},
        .enter, .repeat => |t| {
            if (mode == .record) return .empty;
            // Charge every incoming address before it can lose its identity
            // in a loop parameter, including each early continue.
            for (f.arguments[t.start..][0..t.len]) |arg| scan.use(arg);
        },
        .jump => |j| {
            // Optional captures carry the pointer through a dead merge.
            // Charge all merged values at their uses instead.
            if (mode == .record) continue;
            if (j.len == 1) scan.use(j.value) else for (f.arguments[j.value..][0..j.len]) |arg| scan.use(arg);
        },
        .ret => |ref| scan.use(ref),
        .branch => |br| {
            if (mode == .record) continue;
            if (!expanded) {
                const yes = f.blocks[br.yes];
                if (yes.exit == .trap and yes.end == b.end) continue;
            }
            scan.use(br.lhs);
            scan.use(br.rhs);
        },
    };
    return scan.unused;
}

const ExpandedScan = struct {
    inputs: []const ir.Ref,
    unused: Inputs,
    first: usize,
    values: []const ir.Value,

    fn use(s: *ExpandedScan, ref: ir.Ref) void {
        // Defer at most one operation on a caller address. A second
        // operation charges the first before it loses its identity.
        const base = if (ref >= s.first and ref - s.first < s.values.len) blk: {
            const v = s.values[ref - s.first];
            if (v.kind == .poison) break :blk v.kind.poison.dst;
            if (v.kind == .binary and v.kind.binary.op == .add) break :blk v.kind.binary.lhs;
            break :blk ref;
        } else ref;
        var slots = s.unused.iterator(.{});
        while (slots.next()) |slot| if (s.inputs[slot] == base) s.unused.unset(slot);
    }
};

const InputScan = struct {
    values: []const ir.Value,
    mode: Scan,
    unused: Inputs = .empty,

    // Treat every field word as an address, even the length.
    fn fieldInput(s: InputScan, v: ir.Value) ?u8 {
        if (v.kind != .load) return null;
        const ptr = s.values[v.kind.load.ptr].kind;
        return if (ptr == .parameter) ptr.parameter else null;
    }

    // Delay charging a mask (alignment check) or an offset (byte load)
    // until its result is used. The index itself is always charged.
    fn derivedInput(s: InputScan, v: ir.Value) ?u8 {
        if (s.mode == .scalar or s.mode == .table) return null;
        if (s.mode == .record or s.mode == .handle) {
            if (v.kind == .binary and (v.kind.binary.op == .add or (s.mode == .handle and v.kind.binary.op == .bit_and))) return s.fieldInput(s.values[v.kind.binary.lhs]);
            return s.fieldInput(v);
        }
        if (v.kind != .binary) return null;
        const b = v.kind.binary;
        if (s.mode == .context and b.op == .add and Handles.contextArg(s.values, b.lhs) and s.values[b.rhs].kind == .constant) return 0;
        if (b.op != (if (s.mode == .bytes or s.mode == .address or s.mode == .output) ir.Op.add else ir.Op.bit_and)) return null;
        if (s.values[b.rhs].kind != .constant and !((s.mode == .bytes or s.mode == .address) and b.pointer_check == .offset)) return null;
        // An inline array can have a field offset, slice start and index.
        // A fourth addition charges the first three at its definition.
        var lhs = s.values[b.lhs].kind;
        if (s.mode == .address) for (0..2) |_| {
            if (lhs != .binary or lhs.binary.op != .add) break;
            lhs = s.values[lhs.binary.lhs].kind;
        };
        return if (lhs == .parameter) lhs.parameter else null;
    }

    fn use(s: *InputScan, ref: ir.Ref) void {
        s.charge(ref, 2);
    }

    fn charge(s: *InputScan, ref: ir.Ref, depth: u8) void {
        const v = s.values[ref];
        if (s.mode == .address and v.kind == .copy_bytes) {
            if (depth == 0) {
                s.unused = .empty;
                return;
            }
            return s.charge(v.kind.copy_bytes.dst, depth - 1);
        }
        if (s.mode == .address and v.kind == .binary) {
            const b = v.kind.binary;
            if (b.op == .sub_sat or b.op == .bit_or) {
                if (depth == 0) {
                    s.unused = .empty;
                    return;
                }
                s.charge(b.lhs, depth - 1);
                s.charge(b.rhs, depth - 1);
                return;
            }
        }
        if (s.mode == .record and v.kind == .merge) s.unused = .empty;
        if (v.kind == .parameter) s.unused.unset(v.kind.parameter);
        if (s.derivedInput(v)) |slot| s.unused.unset(slot);
    }
};

test "writing through a loan does not publish it unless the copy result escapes" {
    const values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
        .{ .width = .qword, .kind = .{ .copy_bytes = .{ .dst = 0, .src = 1, .bytes = 16 } } },
    };
    for ([_]ir.Ref{ 2, 3 }) |result| {
        const f: ir.Function = .{
            .values = &values,
            .arguments = &.{},
            .blocks = &.{.{ .end = 4, .exit = .{ .ret = result } }},
            .result = .qword,
        };
        const safe = scanInputs(f, .address_loan, null);
        try testing.expectEqual(result == 2, safe.isSet(0));
        try testing.expect(safe.isSet(1));
        try testing.expect(!scanInputs(f, .exact_loan, null).isSet(0));
    }
}

test "a copy overlap trap consumes neither address but returning the distance consumes both" {
    const values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .sub_sat, .lhs = 0, .rhs = 1 } } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .sub_sat, .lhs = 1, .rhs = 0 } } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .bit_or, .lhs = 2, .rhs = 3 } } },
        .{ .width = .qword, .kind = .{ .constant = 4 } },
    };
    for ([_]ir.Ref{ 2, 3, 4, 5 }) |result| {
        const reads = readAddresses(.{
            .values = &values,
            .arguments = &.{},
            .blocks = &.{
                .{ .end = 6, .exit = .{ .branch = .{ .op = .lt, .signed = false, .lhs = 4, .rhs = 5, .yes = 1, .no = 2 } } },
                .{ .end = 6, .exit = .trap },
                .{ .end = 6, .exit = .{ .ret = result } },
            },
            .result = .qword,
        });
        for (0..2) |slot| try testing.expectEqual(result == 5, reads.isSet(slot));
    }
}

test "expanded words keep caller refs across aliases, transfers and a bare result" {
    var body: Expansion = .{
        .inputs = &.{ 21, 15, 21, 34 },
        .required = .empty,
        .values = &.{},
        .first = 40,
        .arguments = &.{ 34, 15, 9 },
        .blocks = &.{.{ .end = 40, .exit = .{ .jump = .{ .target = 5, .value = 1, .len = 2 } } }},
        .result = 21,
    };
    for (0..4) |slot| {
        body.required = .empty;
        body.required.set(slot);
        try testing.expectEqual(slot == 3, body.unused());
    }
    body.required.set(2);
    try testing.expect(!body.unused());
    body.result = null;
    try testing.expect(body.unused());
}

test "a dispatch uses one handle for the table and context and the original receiver" {
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = 8 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 10, .offset = 24 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = 0 } } },
        .{ .width = .word, .kind = .{ .call = .{ .start = 1, .len = 2, .target = 11 } } },
        .{ .width = .word, .kind = .{ .constant = 0 } },
    };
    var args = [_]ir.Ref{ 0, 12, 7 };
    const body: Expansion = .{ .inputs = &.{ 7, 2 }, .required = .empty, .values = &values, .first = 10, .arguments = &args, .blocks = &.{}, .result = 13 };
    for ([_]ir.Ref{ 4, 2 }) |table| for ([_]ir.Ref{ 4, 2 }) |context| for ([_]ir.Ref{ 6, 7 }) |receiver| {
        values[0].kind.load.ptr = table;
        values[2].kind.load.ptr = context;
        args[2] = receiver;
        try testing.expectEqual(table == 2 and context == 2 and receiver == 7, body.dispatches(13, 7, 2));
    };
    try testing.expect(!body.dispatches(12, 7, 2));
    values[4] = values[3];
    try testing.expect(!body.dispatches(13, 7, 2));
    values[4] = .{ .width = .qword, .kind = .{ .store = .{ .ptr = 7, .offset = 0, .value = 12 } } };
    try testing.expect(!body.dispatches(13, 7, 2));
}

test "an expanded receiver and its hidden slot can be read but not forwarded" {
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 1, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 1, .len = 2 } } },
    };
    var args = [_]ir.Ref{ 0, 2, 3 };
    var body: Expansion = .{ .inputs = &.{ 1, 2 }, .required = .empty, .values = &values, .first = 3, .arguments = &args, .blocks = &.{}, .result = 4 };
    try testing.expect(Receiver.reads(body, 2));
    for ([_]ir.Ref{ 0, 1 }) |alias| {
        args[2] = alias;
        try testing.expect(!Receiver.reads(body, 2));
        args[2] = 3;
        body.result = alias;
        try testing.expect(!Receiver.reads(body, 2));
        body.result = 4;
        values[3].kind = .{ .poison = .{ .dst = alias, .bytes = 2 } };
        try testing.expect(!Receiver.reads(body, 2));
        args[2] = 2;
        try testing.expect(Receiver.reads(body, 2));
        values[3].kind = .{ .load = .{ .ptr = 1, .offset = 0 } };
    }
}

test "a checked address is still used if its bits reach a call" {
    const values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .constant = 7 } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .bit_and, .lhs = 0, .rhs = 2 } } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
        .{ .width = .qword, .kind = .{ .call = .{ .target = 1, .start = 0, .len = 1 } } },
    };
    for ([_]ir.Ref{ 0, 2, 3 }) |arg| {
        const unused = unusedInputs(.{
            .values = &values,
            .arguments = &.{arg},
            .blocks = &.{
                .{ .end = 5, .exit = .{ .branch = .{ .op = .neq, .signed = false, .lhs = 3, .rhs = 4, .yes = 1, .no = 2 } } },
                .{ .end = 5, .exit = .trap },
                .{ .end = 6, .exit = .{ .ret = 5 } },
            },
            .result = .qword,
        });
        try testing.expectEqual(arg == 2, unused.isSet(0));
        try testing.expect(!unused.isSet(1));
    }
}

test "a byte load consumes the address but storing its offset publishes it" {
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .constant = 3 } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 1, .rhs = 2 } } },
        .{ .width = .byte, .kind = .{ .load = .{ .ptr = 3, .offset = 0 } } },
        undefined,
    };
    for ([_]ir.Ref{ 1, 3, 4 }) |value| {
        values[5] = .{ .width = values[value].width, .kind = .{ .store = .{ .ptr = 0, .value = value, .offset = 0 } } };
        const f: ir.Function = .{ .values = &values, .arguments = &.{}, .blocks = &.{.{ .end = values.len, .exit = .{ .ret = 4 } }}, .result = .byte };
        try testing.expectEqual(value == 4, byteUses(f).safe.isSet(1));
        try testing.expect(!unusedInputs(f).isSet(1));
    }
}

test "storing through an indexed field keeps its address private unless the stored word carries it" {
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 1, .pointer_check = .offset } } },
        .{ .width = .qword, .kind = .{ .constant = 8 } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 2, .rhs = 3 } } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 4, .rhs = 1, .pointer_check = .offset } } },
        undefined,
    };
    for ([_]ir.Ref{ 0, 2, 3, 4, 5 }) |word| {
        values[6] = .{ .width = .qword, .kind = .{ .store = .{ .ptr = 5, .offset = 0, .value = word } } };
        const reads = readAddresses(.{ .values = &values, .arguments = &.{}, .blocks = &.{.{ .end = values.len, .exit = .{ .ret = 6 } }}, .result = .qword });
        try testing.expectEqual(word == 3, reads.isSet(0));
        try testing.expect(!reads.isSet(1));
    }
}

test "a checked byte offset may feed a load but neither loop edge may carry the address" {
    const values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
        .{ .width = .qword, .kind = .{ .constant = 2 } },
        .{ .width = .qword, .kind = .{ .loop_param = .{ .entry = 0, .guard = 1, .back = 2 } } },
        .{ .width = .qword, .kind = .{ .bounds = .{ .index = 4, .len = 1 } } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 5, .pointer_check = .offset } } },
        .{ .width = .byte, .kind = .{ .load = .{ .ptr = 6, .offset = 0 } } },
    };
    for ([_]ir.Ref{ 0, 1, 2 }) |entry| for ([_]ir.Ref{ 0, 1, 3, 6 }) |back| {
        const f: ir.Function = .{
            .values = &values,
            .arguments = &.{ entry, back },
            .blocks = &.{
                .{ .end = 4, .exit = .{ .enter = .carry(1, 0, 1) } },
                .{ .end = 5, .exit = .{ .branch = .{ .op = .lt, .lhs = 4, .rhs = 3, .signed = false, .yes = 2, .no = 3 } } },
                .{ .end = 8, .exit = .{ .repeat = .carry(1, 1, 1) } },
                .{ .end = 8, .exit = .{ .ret = 2 } },
            },
            .result = .qword,
        };
        try f.validate();
        try testing.expectEqual(entry != 0 and back != 0 and back != 6, byteUses(f).safe.isSet(0));
        try testing.expectEqual(entry != 1 and back != 1, unusedInputs(f).isSet(1));
    };
}

test "unused leaf inputs exclude each store operand and the return independently" {
    var values: [ir.max_arguments + 1]ir.Value = undefined;
    for (values[0..ir.max_arguments], 0..) |*v, i| v.* = .{ .width = .qword, .kind = .{ .parameter = @intCast(i) } };
    const slots = [_]ir.Ref{ 0, 2, ir.max_arguments - 1 };
    for (slots) |ptr| for (slots) |value| for (slots) |ret| {
        values[ir.max_arguments] = .{ .width = .qword, .kind = .{ .store = .{ .ptr = ptr, .value = value, .offset = 0 } } };
        const unused = unusedInputs(.{
            .values = &values,
            .arguments = &.{},
            .blocks = &.{.{ .end = values.len, .exit = .{ .ret = ret } }},
            .result = .qword,
        });
        for (0..ir.max_arguments) |i| try testing.expectEqual(i != ptr and i != value and i != ret, unused.isSet(i));
    };
}

pub const Plan = struct {
    require_unused: Inputs,
    mark: std.bit_set.Static(ir.max_arguments),
    local: bool,
    owns_context: bool,
    check_table: bool,
    check_context: bool,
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
        .require_unused = .empty,
        .mark = .empty,
        .local = sources != 0 or local.table,
        .owns_context = false,
        .check_table = local.writable_table and sources != 0,
        .check_context = false,
    };
    if (p.local) for (records, 0..) |arg, i| {
        // A lone erased context cannot introduce a new borrow of itself.
        const other = local.table or sources > @intFromBool(arg.local);
        if (arg.ty) |ty| {
            if (ty.hasBorrow(.writable_context) and (other or ty.hasBorrow(.slice))) {
                // A borrowed receiver cannot absorb a local lifetime. Mark
                // its binding to require a non-retaining call graph. Erased
                // arguments and snapshots must be unused as destinations,
                // even when a constructor copies them into its result.
                if (arg.value_slot) |slot| {
                    p.require_unused.set(slot);
                } else if (arg.local_sequence or (arg.base != null and arg.owned)) {
                    // The context can outlive an owned receiver even when
                    // its inline bytes are the only local source.
                    p.check_context = true;
                } else if (arg.base == null and arg.local_address and !other) {
                    // An unbound record pointer can lend its own slice only
                    // if the resolved callee cannot retain it in the context.
                    p.mark.set(i);
                } else if (arg.base != null and !arg.owned and !arg.local_address and !arg.local) {
                    p.mark.set(i);
                } else return error.UnsupportedBody;
            }
            // Owning the receiver does not imply owning the backing table.
            // Even one argument can supply both the table and local bytes.
            if (sources != 0 and ty.hasBorrow(.writable_table) and !arg.owns_table and
                (sources > @intFromBool(arg.local) or !ty.onlyTable())) p.check_table = true;
            // The children may outlive the temporary table. Even a read-only
            // table field can retain the table itself.
            // A caller-owned integer field can save either address.
            const stores = ty.mayStoreDescriptor(arg.writable);
            if ((sources != 0 and stores) or
                (local.table and ty.hasBorrow(.table) and (arg.writable or stores)) or
                (arg.writable and !arg.owned and ty.hasBorrow(.address_word)))
            {
                p.mark.set(i);
            }
        } else if (arg.writable and other) {
            // No binding to mark. Only the resolved body's unused slot
            // proves this address cannot receive the other local source.
            p.require_unused.set(arg.value_slot orelse return error.UnsupportedBody);
        } else if (other) {
            // An unresolved const pointer can still contain a mutable slice.
            p.mark.set(i);
        }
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
    const Node = struct { first: ?usize = null, next: ?usize = null, retains: bool = false, retains_local: bool = false };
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
        g.nodes[i].retains_local = true;
        g.forward(i);
    }

    pub fn forward(g: *Retention, i: usize) void {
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

    pub fn retainsLocal(g: Retention, i: usize) bool {
        return g.nodes[i].retains_local;
    }
};

// Intern only shapes actually called in this revision. Unknown targets
// overlap every shape; a call without a matching body reaches all targets.
pub const Callbacks = struct {
    pub const Shape = struct { words: u8, params: u8, result: u8, records: u32, first_slice: u8, pointers: Inputs, optional_pointers: Inputs = .empty };
    pub const AllocatorMethod = enum { alloc, resize, remap, free };
    pub const Call = struct {
        shape: ?Callbacks.Shape,
        guarded: bool,
        auto: bool,
        allocator: ?AllocatorMethod,
        record_receiver: bool = false,
        target: ?ir.Ref = null,
        method: ?Method = null,
    };
    pub const Method = struct { binding: u32, offset: u32 };

    // Keep the binding, not the symbol: a reused body may get a new table.
    // The entry store dominates the load. Check every use, including back
    // edges, so only by-value copies can leave the frame.
    pub fn method(f: ir.Function, bindings: anytype, ref: ir.Ref) ?Method {
        const target = f.values[ref];
        if (target.kind != .load or target.width != .qword or target.kind.load.is_volatile) return null;
        const load = target.kind.load;
        const table = f.values[load.ptr];
        if (table.kind == .data) return .{ .binding = table.kind.data, .offset = load.offset };
        if (table.kind != .load or table.width != .qword or table.kind.load.is_volatile) return null;
        const field = table.kind.load;
        if (f.values[field.ptr].kind != .alloc or field.ptr >= f.blocks[0].end) return null;
        for (f.values[field.ptr..@min(load.ptr, f.blocks[0].end)]) |v| {
            if (v.kind != .store or v.kind.store.ptr != field.ptr or v.kind.store.offset != field.offset) continue;
            const source = f.values[v.kind.store.value].kind;
            if (source != .data) return null;
            const p: Projection = .{ .base = field.ptr, .region = .{ .field = field.offset } };
            if (!checkField(f, p, bindings, null, v.kind.store.value, true)) return null;
            return .{ .binding = source.data, .offset = load.offset };
        }
        return null;
    }
    // A cast can supply any target, but only through the destination
    // prototype. Its word count is not available until call lowering.
    pub const Cast = struct { params: u8, shape: ?Callbacks.Shape, direct: bool };

    all: usize,
    matched: std.array_hash_map.Auto(Callbacks.Shape, bool),
    has_target: bool,
    casts: std.ArrayList(Cast),

    pub fn init(first: usize) Callbacks {
        return .{ .all = first, .matched = .empty, .has_target = false, .casts = .empty };
    }

    pub fn erased(c: *const Callbacks, shape: ?Callbacks.Shape) bool {
        var key = shape orelse return true;
        key.words = 0;
        for (c.casts.items) |cast| {
            if (cast.params != key.params) continue;
            if (std.meta.eql(cast.shape orelse return true, key)) return true;
        }
        return false;
    }

    pub fn end(c: *const Callbacks) usize {
        return c.all + 2 + c.matched.count();
    }

    pub fn add(c: *Callbacks, g: *Retention, scratch: Allocator, shape: ?Callbacks.Shape, target: ?usize) !void {
        c.has_target = true;
        const slot = if (shape) |key| blk: {
            const index = c.matched.getIndex(key) orelse break :blk c.all;
            c.matched.values()[index] = true;
            break :blk c.all + 2 + index;
        } else c.all + 1;
        if (target) |to| {
            try g.call(scratch, slot, to);
        } else g.publish(slot);
    }

    pub fn connect(c: *const Callbacks, g: *Retention, scratch: Allocator) !void {
        const wildcard = c.all + 1;
        try g.call(scratch, c.all, wildcard);
        if (!c.has_target) g.publish(c.all);
        for (c.matched.values(), c.all + 2..) |found, slot| {
            if (found) {
                try g.call(scratch, c.all, slot);
                try g.call(scratch, slot, wildcard);
            } else try g.call(scratch, slot, c.all);
        }
    }

    pub fn node(c: *const Callbacks, shape: ?Callbacks.Shape) usize {
        if (c.erased(shape)) return c.all;
        return c.all + 2 + c.matched.getIndex(shape orelse return c.all).?;
    }

    pub fn retains(c: *const Callbacks, g: Retention, calls: []const Call) bool {
        for (calls) |call| if (call.guarded and g.retains(c.node(call.shape))) return true;
        return false;
    }
};

test "callback publication agrees with filtering the current address list" {
    const classes = [_]?Callbacks.Shape{
        .{ .words = 3, .params = 2, .result = 0, .records = 0, .first_slice = 0, .pointers = .empty },
        .{ .words = 3, .params = 3, .result = 0, .records = 0, .first_slice = 0, .pointers = .empty },
        .{ .words = 3, .params = 2, .result = 1, .records = 0, .first_slice = 0, .pointers = .empty },
        .{ .words = 4, .params = 2, .result = 0, .records = 0, .first_slice = 0, .pointers = .empty },
        .{ .words = 3, .params = 2, .result = 0, .records = 1, .first_slice = 0, .pointers = .empty },
        .{ .words = 3, .params = 2, .result = 0, .records = 0, .first_slice = 2, .pointers = .empty },
        .{ .words = 3, .params = 3, .result = 0, .records = 0, .first_slice = 0, .pointers = .{ .mask = 0b010 } },
        null,
    };
    var buf: [16384]u8 = undefined;
    for (classes) |first| for (classes) |second| for (0..4) |writes| {
        var storage = std.heap.FixedBufferAllocator.init(&buf);
        const scratch = storage.allocator();
        var callbacks: Callbacks = .init(2);
        const calls = classes[0..3].* ++ classes[4..].*;
        for (calls) |call| if (call) |key| try callbacks.matched.put(scratch, key, false);
        var g = try Retention.init(scratch, callbacks.end());
        const targets = [_]?Callbacks.Shape{ first, second };
        for (targets, 0..) |shape, i| {
            if (writes & (@as(usize, 1) << @intCast(i)) != 0) g.publish(i);
            try callbacks.add(&g, scratch, shape, i);
        }
        try callbacks.connect(&g, scratch);
        g.propagate();
        for (calls) |call| {
            const use_all = call == null or (!std.meta.eql(call, first) and !std.meta.eql(call, second));
            var retained = false;
            for (targets, 0..) |shape, i| {
                if (!use_all and shape != null and !std.meta.eql(call, shape)) continue;
                retained = retained or writes & (@as(usize, 1) << @intCast(i)) != 0;
            }
            const guarded = [_]Callbacks.Call{.{ .shape = call, .guarded = true, .auto = true, .allocator = null }};
            try testing.expectEqual(retained, callbacks.retains(g, &guarded));
            if (call) |key| {
                var cast = key;
                cast.words = 0;
                try callbacks.casts.append(scratch, .{ .params = key.params, .shape = cast, .direct = false });
            }
            try testing.expectEqual(writes != 0, callbacks.retains(g, &guarded));
            callbacks.casts.clearRetainingCapacity();
        }
    };
}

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

test "forwarded descriptors guard callers including recursive calls" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const scratch = arena.allocator();
    var g = try Retention.init(scratch, 3);
    try g.call(scratch, 0, 1);
    try g.call(scratch, 2, 2);
    g.forward(1);
    g.forward(2);
    g.propagate();
    try testing.expect(g.retains(1));
    try testing.expect(!g.retainsLocal(1));
    try testing.expect(g.retainsLocal(0));
    try testing.expect(g.retainsLocal(2));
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

    pub fn mayStoreDescriptor(self: Shape, writable: bool) bool {
        return writable and self.hasBorrow(.descriptor);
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
    value_slot: ?u8 = null,
    writable: bool = false,
    base: ?usize = null,
    owned: bool = false,
    owns_table: bool = false,
    local: bool = false,
    local_sequence: bool = false,
    local_address: bool = false,
};

const Sequence = enum { external, writable_table, bytes, temporary_table, named_table, projection, local_child };

fn transfer(expected: *Plan, records: []const Argument, source: ?usize, kind: enum { data, table }) !void {
    expected.local = true;
    for (records, 0..) |dest, i| {
        if (dest.ty == null) {
            if (dest.writable and source != i) expected.require_unused.set(dest.value_slot orelse return error.UnsupportedBody);
            if (!dest.writable and source != i) expected.mark.set(i);
            continue;
        }
        switch (dest.ty.?) {
            .scalar, .const_handle, .tagged_slice => {},
            .address_word => if (dest.writable and !dest.owned) expected.mark.set(i),
            .handle, .handle_with_slice => if (source != i or dest.ty == .handle_with_slice) {
                if (dest.value_slot) |slot| {
                    expected.require_unused.set(slot);
                } else if (dest.local_sequence or (dest.base != null and dest.owned)) {
                    expected.check_context = true;
                } else if (source == i and dest.base == null and dest.local_address) {
                    expected.mark.set(i);
                } else {
                    if (dest.base == null or dest.local_address or dest.local) return error.UnsupportedBody;
                    expected.mark.set(i);
                }
            },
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
    var expected: Plan = .{ .require_unused = .empty, .mark = .empty, .local = false, .owns_context = false, .check_table = false, .check_context = false };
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
        if (ty != null and local) {
            var projected = a;
            projected.local_address = true;
            for (inputs) |seq| try check(&.{projected}, seq, null);
        }
        if (!local and ty != null) {
            var sequence = a;
            sequence.local_sequence = true;
            try check(&.{sequence}, &.{.projection}, null);
        }
        if ((!writable and ty != null) or (writable and ty == null)) {
            var value = a;
            value.value_slot = 3;
            for (inputs) |seq| try check(&.{ value, .{ .ty = .handle, .value_slot = 5 } }, seq, null);
        }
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
