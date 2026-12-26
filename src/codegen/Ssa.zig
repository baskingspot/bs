//! The shared SSA form of one function, which every architecture's backend
//! lowers (docs/slop/architecture.md, "Optimizing backend").
//!
//! A function is a list of basic blocks in layout order; a block is a list
//! of values followed by a terminator. A value is one IR instruction,
//! which the architecture lowers with its per-instruction code; a block's
//! result is the IR `block` value's memory, written by each `br`.
//!
//! An `Ssa` is reused for every function a worker compiles: `build` clears
//! it and keeps its capacity, so building allocates only while it grows.

const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const InternPool = @import("../InternPool.zig");
const Ir = @import("../Ir.zig");
const Inst = Ir.Inst;
const Type = @import("../Type.zig");

const Ssa = @This();

values: std.MultiArrayList(Value),
blocks: std.ArrayList(Block),
/// Blocks in the structured IR's order, which numbers positions for
/// liveness, allocation, and slot sharing.
layout: std.ArrayList(Block.Index),
/// Blocks in the order their code is emitted (`place`, passes 3 and 4):
/// `layout` without the bypassed blocks and with the cold blocks moved to
/// the end, `order[cold_start..]`.
order: std.ArrayList(Block.Index),
cold_start: u32,
/// Per block: whether it is cold, and the block a branch to it goes to:
/// itself, or where it jumps if it is bypassed (`place`).
cold: std.ArrayList(bool),
fwd: std.ArrayList(Block.Index),
/// Per block, from `liveness`: for a block from which every path ends the
/// function's execution (doomed), where the clobber points that matter
/// to its uses lie (`Doom`); `from` is `no_tie` for the other blocks.
doom: std.ArrayList(Doom),
/// Per block, from `place`: no branch reaches it after jump threading
/// (`thread`), so it is not emitted.
unreached: std.ArrayList(bool),
/// Per block, from `place` with `cover` (`-ffuzz`): whether it is a
/// coverage point, whose code starts by setting its counter.
covered: std.ArrayList(bool),
/// Switch successors: per switch, its case blocks in IR order.
extra: std.ArrayList(Block.Index),
/// For each IR instruction that a `br` or `repeat` targets (`block`,
/// `loop`), the block those jump to; indexed by IR instruction.
targets: std.ArrayList(Block.Index),
/// Loops, outer ones before the loops they contain, and per block the
/// innermost loop containing it (an index into `loops`, or `no_loop`).
loops: std.ArrayList(Loop),
block_loop: std.ArrayList(u32),
/// No value gets a register and no variable is promoted: aarch64 sets it
/// for functions that use the preserve_none convention.
no_regs: bool,

/// Liveness and register allocation, per IR instruction (each value is
/// one). Positions number the
/// values and terminators in layout order: value `i` is at `2 * i + 2`,
/// and the terminator of a block whose values end before value `i` at
/// `2 * i + 1`.
live: std.MultiArrayList(Live),
/// Frame-slot sharing, filled as the architecture emits values in layout
/// order (see `takeSlot`).
slots: Slots,
/// Clobber points in `liveness`: per position, how many lie at or before
/// it in blocks that continue, and in blocks that do not (`ret`,
/// `unreachable`, a noreturn call).
clobbers: std.ArrayList([2]u32),
/// Overflow operations whose results only their `struct_field_val`s read
/// (`Fate.pair`), and those two values (or `no_tie`), from `plan`.
pairs: std.AutoHashMapUnmanaged(u32, [2]u32),
/// Scratch for `plan`: the allocs it considers promoting, and their loads.
candidates: std.ArrayList(u32),
var_loads: std.ArrayList(u32),
/// Their stores of undefined values, which go with a forwarded variable.
var_undefs: std.ArrayList(u32),
/// The innermost loop around each of `var_loads`.
var_load_loops: std.ArrayList(u32),
/// Scratch for `deadFills`.
fills: Fills,
/// Per narrowing `intcast` that follows its safety check in the same body
/// (`build`): the check's condition, for `heldRec`. A cast without its
/// check (runtime safety off) has none.
checked_casts: std.AutoHashMapUnmanaged(u32, Inst.Ref),

pub const no_loop = std.math.maxInt(u32);

/// A loop's blocks are contiguous in the layout: positions `start` (its
/// header's first value) through `end` (its last block's terminator).
pub const Loop = struct { start: u32, end: u32, parent: u32 };

pub const Live = struct {
    /// Uses as an operand, by values and terminators.
    uses: u32,
    /// The interval the value occupies a register for: from its
    /// definition through its last use, and through the end of every loop
    /// that uses it without defining it.
    def: u32,
    end: u32,
    /// Before `allocate`: `want` for a value the architecture would keep in
    /// a register, else `no_reg`. After: the register's index in the
    /// architecture's list, or `no_reg`.
    reg: u8,
    /// Set by the architecture with `want`: the operand (an IR instruction
    /// index, or `no_tie`) whose register the value may take when the
    /// operand's last use is the value's definition, because the lowering
    /// reads the other operands before writing the result over it; both
    /// registers, for a `want_pair` value and operand.
    tie: u32,
    /// A clobber point (`liveness`) lies inside the interval, where the
    /// value is still needed afterwards.
    crosses: bool,
    /// From `liveness`: its uses weighted by loop depth, 8 per level (up
    /// to 6), which `allocate` keeps in registers first.
    weight: u32,
    /// After `allocate`, for a value marked `want_pair` that got registers:
    /// the register of its high eightbyte (`reg` holds the low one); else
    /// `no_reg`.
    reg2: u8,
    /// Set by the architecture before `allocate`: the registers (low and
    /// high eightbyte) the value is best computed in, such as an
    /// argument's, taken when free; else `no_reg`. `allocate` sets
    /// `hint_saved` on its own.
    hint: [2]u8,
    /// How the value is computed, from `plan`.
    fate: Fate,
    /// From `plan`, for a load of a promoted variable: the variable (an IR
    /// instruction index, or `no_tie`), whose register the load may share
    /// for its whole interval: the variable's interval contains it, and no
    /// store to the variable lies in it. The variable then crosses a
    /// clobber point if the load does.
    share: u32,
    /// From `plan`, for a load of a constant that is forwarded: the value
    /// it reads (an IR instruction index), whose home the load shares;
    /// else `no_tie`.
    fwd: u32,
};

/// What `plan` decided for a value, beside its register.
pub const Fate = enum(u8) {
    /// Lowered into its register or its memory.
    normal,
    /// Nothing reads the value and computing it has no effect: it is not
    /// emitted.
    dead,
    /// A condition its block's branch computes, or an overflow bit the
    /// branch reads from the flags its operation set.
    fused,
    /// An overflow result that is not stored: its operation writes its
    /// fields' values (see `pairs`).
    pair,
};

pub const no_tie = std.math.maxInt(u32);

pub const no_reg: u8 = 0xff;
/// A `Live.hint` for a value whose tied user crosses a clobber point: it
/// prefers a register in `survives`.
pub const hint_saved: u8 = 0xfe;
/// A second `Live.hint` for a single-register value that no other value
/// may evict: spilling it would cost far more than a register's value
/// (a by-reference argument, copied in whole).
pub const hint_pinned: u8 = 0xfc;
pub const want_reg: u8 = 0xfe;
/// Like `want_reg`, for a value that needs two registers: a 9- to 16-byte
/// value as its two eightbytes (`reg` the low, `reg2` the high one).
pub const want_pair: u8 = 0xfd;
/// Like `want_reg`, for a value in a floating-point register.
pub const want_float: u8 = 0xfc;
/// Like `want_float`, for a vector, which only a call-clobbered register
/// can hold (one of `allocate`'s floats outside `survives`): it gets none
/// when it crosses a clobber point, unless it is split.
pub const want_vec: u8 = 0xfb;
/// For an address its users may read as an offset from another value
/// (`allocate`'s `fold`): no register if that value has one or is itself
/// folded, else like `want_reg`. Not one of the `want` markers.
pub const want_fold: u8 = 0xfa;
/// What `allocate` leaves for a `want_fold` value that took no register.
pub const folded: u8 = 0xf9;

/// Whether `r` is one of the `want` markers.
pub fn wants(r: u8) bool {
    return r >= want_vec and r != no_reg;
}

pub const Value = struct {
    /// The IR instruction this value comes from.
    inst: Inst.Index,
};

pub const Block = struct {
    /// The block's values are `values[start..][0..len]`.
    start: u32,
    len: u32,
    term: Term,

    pub const Index = enum(u32) {
        none = std.math.maxInt(u32),
        _,
    };
};

// ast-grep-ignore: public-struct-field-default -- record: successors written with it
pub const Term = struct {
    tag: Tag,
    /// The IR instruction the terminator lowers, for its operands; for
    /// `fallthrough` and `noreturn`, the instruction that ended the block.
    inst: Inst.Index,
    /// `jump`, `fallthrough`: the target. `branch`: the block taken when
    /// the condition is true (which follows in the layout before jump
    /// threading) and the one taken when it is false. `switch_br`: the
    /// start in `extra` of the case blocks, and the else block (which
    /// follows in the layout).
    succ: [2]u32 = .{ 0, 0 },

    pub const Tag = enum(u8) {
        /// `br` (which also writes the target block's result) or `repeat`.
        /// After jump threading (`thread`), the target may be another
        /// block than the `br`'s or `repeat`'s.
        jump,
        /// Continues into the next block in the layout without code: the
        /// entry of a loop, or the end of an empty body.
        fallthrough,
        /// On a condition (`branchCond`): a `cond_br`'s, or after jump
        /// threading a `br`'s operand, which the `br` also writes to its
        /// block's result.
        branch,
        switch_br,
        ret,
        /// `unreach` or `trap`.
        unreach,
        /// The block's last value does not return (a call of a noreturn
        /// function, or a block or loop that no branch leaves).
        noreturn,
    };
};

pub fn deinit(f: *Ssa, gpa: Allocator) void {
    f.values.deinit(gpa);
    f.blocks.deinit(gpa);
    f.layout.deinit(gpa);
    f.order.deinit(gpa);
    f.cold.deinit(gpa);
    f.fwd.deinit(gpa);
    f.doom.deinit(gpa);
    f.unreached.deinit(gpa);
    f.covered.deinit(gpa);
    f.extra.deinit(gpa);
    f.targets.deinit(gpa);
    f.loops.deinit(gpa);
    f.block_loop.deinit(gpa);
    f.live.deinit(gpa);
    for (&f.slots.free) |*l| l.deinit(gpa);
    f.slots.active.deinit(gpa);
    f.clobbers.deinit(gpa);
    f.pairs.deinit(gpa);
    f.candidates.deinit(gpa);
    f.var_loads.deinit(gpa);
    f.var_undefs.deinit(gpa);
    f.var_load_loops.deinit(gpa);
    f.fills.deinit(gpa);
    f.checked_casts.deinit(gpa);
    f.* = undefined;
}

pub fn blockInsts(f: *const Ssa, block: Block.Index) []const Inst.Index {
    const b = f.blocks.items[@backingInt(block)];
    return f.values.items(.inst)[b.start..][0..b.len];
}

pub fn switchCases(f: *const Ssa, term: Term, len: usize) []const Block.Index {
    return f.extra.items[term.succ[0]..][0..len];
}

/// The condition of a `branch` terminator: its `cond_br`'s, or a threaded
/// `br`'s operand (`thread`).
pub fn branchCond(ir: *const Ir, term: Term) Inst.Ref {
    const data = ir.instructions.items(.data)[@backingInt(term.inst)];
    return if (ir.instructions.items(.tag)[@backingInt(term.inst)] == .br) data.br.operand else data.pl_op.operand;
}

/// Builds `f` from `ir`, replacing what it held.
pub fn build(f: *Ssa, gpa: Allocator, ir: *const Ir) Allocator.Error!void {
    f.values.clearRetainingCapacity();
    f.blocks.clearRetainingCapacity();
    f.layout.clearRetainingCapacity();
    f.extra.clearRetainingCapacity();
    f.targets.clearRetainingCapacity();
    f.loops.clearRetainingCapacity();
    f.block_loop.clearRetainingCapacity();
    f.checked_casts.clearRetainingCapacity();
    try f.targets.appendNTimes(gpa, .none, ir.instructions.len);
    // At most one value per IR instruction.
    try f.values.ensureTotalCapacity(gpa, ir.instructions.len);
    var b: Builder = .{ .f = f, .gpa = gpa, .ir = ir };
    try b.body(ir.mainBody());
    f.no_regs = false;
}

/// Per position (as `clobbers`), how many inline assembly statements
/// that are not dead come at or before it, for `allocate`'s
/// `Restriction.counts`; null without any.
pub fn asmCounts(f: *const Ssa, gpa: Allocator, ir: *const Ir, out: *std.ArrayList(u32)) Allocator.Error!?[]const u32 {
    const tags = ir.instructions.items(.tag);
    const fate = f.live.items(.fate);
    try out.resize(gpa, 2 * f.values.len + 3);
    const cl = out.items;
    var count: u32 = 0;
    cl[0] = 0;
    cl[1] = 0;
    for (f.layout.items) |block| {
        const b = f.blocks.items[@backingInt(block)];
        for (b.start..b.start + b.len) |i| {
            const inst = f.values.items(.inst)[i];
            if (tags[@backingInt(inst)] == .assembly and fate[@backingInt(inst)] != .dead) count += 1;
            cl[2 * i + 2] = count;
            cl[2 * i + 3] = count;
        }
        cl[2 * (b.start + b.len) + 1] = count;
        cl[2 * (b.start + b.len) + 2] = count;
    }
    return if (count == 0) null else cl;
}

/// Passes 3 and 4: bypasses blocks that only jump (`fwd`) and orders the
/// rest for emission (`order`). A block without values whose terminator
/// only jumps (a `repeat`, a `br` without a result, a fallthrough) is
/// bypassed: branches to it go where it goes. A block that ends with a
/// call of a noreturn function (a failing check's panic, `@panic`) is
/// cold and moves to the end, so the hot path falls through its checks
/// and their branches jump out of line. The entry block stays first.
///
/// Positions stay in `layout` order. A cold block ends the function's
/// execution and defines nothing another block reads, so running it at
/// the end, with the registers `allocate` gave it in place, is the same
/// as running it in place: no value defined after it in `layout` order
/// exists on its path. Slot sharing (`takeSlot`) assumes emission in
/// position order, so the architecture gives the values of cold blocks
/// slots of their own.
///
/// With `cover` (`-ffuzz`), it also picks the coverage points (`covered`;
/// docs/slop/architecture.md, "Fuzzing"): the entry, and each arm of a `branch`
/// that Sema marked (`Ir.CondBr.cover`, the branches the user wrote) and
/// that is not cold. Switch cases get none, as upstream's. A covered block
/// is not bypassed.
pub fn place(f: *Ssa, gpa: Allocator, ir: *const Ir, ip: *const InternPool, cover: bool) Allocator.Error!void {
    const n = f.blocks.items.len;
    f.order.clearRetainingCapacity();
    try f.order.ensureTotalCapacity(gpa, f.layout.items.len);
    try f.unreached.resize(gpa, n);
    @memset(f.unreached.items, false);
    if (!cover) try f.thread(gpa, ir, ip);
    try f.cold.resize(gpa, n);
    @memset(f.cold.items, false);
    try f.fwd.resize(gpa, n);
    for (f.fwd.items, 0..) |*t, i| t.* = @fromBackingInt(@intCast(i));
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    try f.covered.resize(gpa, n);
    @memset(f.covered.items, false);
    if (cover) {
        const covered = f.covered.items;
        covered[@backingInt(f.layout.items[0])] = true;
        for (f.layout.items) |block| {
            const term = f.blocks.items[@backingInt(block)].term;
            switch (term.tag) {
                .branch => {
                    const arms = ir.extraData(Ir.CondBr, datas[@backingInt(term.inst)].pl_op.payload).data.cover;
                    for (term.succ, [2]bool{ arms.then, arms.@"else" }) |succ, on| {
                        if (on and !f.endsCold(ir, succ)) covered[succ] = true;
                    }
                },
                else => {},
            }
        }
    }
    // Each bypassable block points at its successor; then chains are
    // followed, and a block on a cycle of them (an empty endless loop)
    // keeps its code.
    for (f.layout.items[1..]) |block| {
        const b = f.blocks.items[@backingInt(block)];
        if (b.len != 0 or f.covered.items[@backingInt(block)]) continue;
        const only_jumps = switch (b.term.tag) {
            .fallthrough => true,
            .jump => tags[@backingInt(b.term.inst)] == .repeat or datas[@backingInt(b.term.inst)].br.operand == Inst.Ref.void_value,
            else => false,
        };
        if (only_jumps) f.fwd.items[@backingInt(block)] = @fromBackingInt(b.term.succ[0]);
    }
    for (f.layout.items) |block| {
        var t = block;
        var steps: usize = 0;
        while (f.fwd.items[@backingInt(t)] != t and steps <= n) : (steps += 1) t = f.fwd.items[@backingInt(t)];
        f.fwd.items[@backingInt(block)] = if (steps > n) block else t;
    }
    for (f.layout.items, 0..) |block, i| {
        if (!f.emits(i, block)) continue;
        const cold = i != 0 and f.endsCold(ir, @backingInt(block));
        f.cold.items[@backingInt(block)] = cold;
        if (!cold) f.order.appendAssumeCapacity(block);
    }
    f.cold_start = @intCast(f.order.items.len);
    for (f.layout.items) |block| {
        if (f.cold.items[@backingInt(block)]) f.order.appendAssumeCapacity(block);
    }
}

/// After `plan`: a block without values whose `br` writes a result
/// nothing reads (after jump threading, a constant for a bool the code
/// only branched on) only jumps, so branches to it go where it goes, as
/// for the blocks `place` bypasses, and it is not emitted.
pub fn bypassUnread(f: *Ssa, ir: *const Ir) void {
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    const uses = f.live.items(.uses);
    var any = false;
    for (f.order.items[1..]) |block| {
        const b = f.blocks.items[@backingInt(block)];
        if (b.len != 0 or b.term.tag != .jump or tags[@backingInt(b.term.inst)] != .br or f.covered.items[@backingInt(block)]) continue;
        if (uses[@backingInt(datas[@backingInt(b.term.inst)].br.block_inst)] != 0) continue;
        f.fwd.items[@backingInt(block)] = @fromBackingInt(b.term.succ[0]);
        any = true;
    }
    if (!any) return;
    const n = f.blocks.items.len;
    for (f.layout.items) |block| {
        var t = block;
        var steps: usize = 0;
        while (f.fwd.items[@backingInt(t)] != t and steps <= n) : (steps += 1) t = f.fwd.items[@backingInt(t)];
        f.fwd.items[@backingInt(block)] = if (steps > n) block else t;
    }
    var kept: u32 = 0;
    var cold_start = f.cold_start;
    for (f.order.items, 0..) |block, i| {
        if (i != 0 and f.fwd.items[@backingInt(block)] != block) {
            if (i < f.cold_start) cold_start -= 1;
            continue;
        }
        f.order.items[kept] = block;
        kept += 1;
    }
    f.order.shrinkRetainingCapacity(kept);
    f.cold_start = cold_start;
}

/// Jump threading (part of pass 3): a branch whose outcome a predecessor
/// already knows goes straight to its target from there.
/// - A block whose result is a bool that the code after it only branches
///   on (`a and b`, `a or b`): each `br` to it with a constant goes to the
///   side the constant selects, and any other `br` becomes a branch on its
///   operand, so the bool is never tested. The `br`s still write the
///   result, which is then dead unless something else reads it, and the
///   block after the body, which nothing reaches any more, is not emitted
///   (`unreached`).
/// - A block whose result is an error union that the code after it only
///   tests (`try` of an inlined call, `std.math.add`): a `br` to it with
///   a result known to hold an error or a payload goes to the side the
///   test selects. The block after the body is not emitted when every
///   `br` to it was threaded.
/// - A loop whose header only loads a local and switches on it (a labeled
///   switch's dispatch, `continue :sw .x`): a `repeat` right after a store
///   of a constant to the local goes to the case holding it, when nothing
///   else reads the load. The store stays.
/// Values are IR instructions with one register each, so a jump may skip
/// only blocks whose values nothing past them reads; liveness then
/// follows the new edges, which stay within the loops of the old ones.
fn thread(f: *Ssa, gpa: Allocator, ir: *const Ir, ip: *const InternPool) Allocator.Error!void {
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    const insts = f.values.items(.inst);
    // Loop headers checked for the switch dispatch, and whether they have it.
    var headers: std.AutoHashMapUnmanaged(u32, bool) = .empty;
    defer headers.deinit(gpa);
    // Blocks after an error union's body that only test it: whether every
    // `br` to them is threaded.
    var tests: std.AutoHashMapUnmanaged(u32, bool) = .empty;
    defer tests.deinit(gpa);
    // Their tests' reads, which must be only their branches'.
    var reads: std.AutoHashMapUnmanaged(Inst.Ref, u32) = .empty;
    defer reads.deinit(gpa);
    for (f.layout.items) |block| {
        const b = f.blocks.items[@backingInt(block)];
        if (b.term.tag != .jump or tags[@backingInt(b.term.inst)] != .br) continue;
        const br = datas[@backingInt(b.term.inst)].br;
        const x = @backingInt(f.targets.items[@backingInt(br.block_inst)]);
        const known = errKnown(ir, ip, br.operand) != null;
        if (tests.getPtr(x)) |all| {
            all.* = all.* and known;
        } else if (f.testsResult(ir, x, br.block_inst)) {
            try tests.put(gpa, x, known);
            try reads.put(gpa, branchCond(ir, f.blocks.items[x].term), 0);
        }
    }
    if (reads.count() != 0) {
        const Count = struct {
            reads: *std.AutoHashMapUnmanaged(Inst.Ref, u32),
            const Self = @This();
            pub fn use(c: *Self, ref: Inst.Ref) void {
                if (c.reads.getPtr(ref)) |n| n.* += 1;
            }
        };
        var count: Count = .{ .reads = &reads };
        for (insts) |v| forEachOperand(ir, v, &count);
        for (f.layout.items) |block| {
            const b = f.blocks.items[@backingInt(block)];
            switch (b.term.tag) {
                .jump => if (tags[@backingInt(b.term.inst)] == .br) count.use(datas[@backingInt(b.term.inst)].br.operand),
                .branch => count.use(branchCond(ir, b.term)),
                .switch_br => count.use(datas[@backingInt(b.term.inst)].pl_op.operand),
                .ret => count.use(datas[@backingInt(b.term.inst)].un_op),
                .fallthrough, .noreturn, .unreach => {},
            }
        }
    }
    for (f.layout.items) |block| {
        const b = &f.blocks.items[@backingInt(block)];
        if (b.term.tag != .jump) continue;
        const ti = @backingInt(b.term.inst);
        switch (tags[ti]) {
            .br => {
                const br = datas[ti].br;
                const blk = @backingInt(br.block_inst);
                const tested = @backingInt(f.targets.items[blk]);
                if (tests.get(tested)) |all| {
                    const is_err = errKnown(ir, ip, br.operand) orelse continue;
                    const tb = f.blocks.items[tested];
                    if (reads.get(branchCond(ir, tb.term)).? != 1) continue;
                    b.term.succ[0] = tb.term.succ[@intFromBool(is_err)];
                    if (all) f.unreached.items[tested] = true;
                    continue;
                }
                if (tags[blk] != .block or datas[blk].ty_pl.ty != .bool_type) continue;
                const x = f.targets.items[blk];
                const xb = &f.blocks.items[@backingInt(x)];
                if (f.unreached.items[@backingInt(x)]) {
                    // Done for an earlier `br`.
                } else if (xb.len != 0 or xb.term.tag != .branch or branchCond(ir, xb.term) != br.block_inst.toRef()) {
                    continue;
                } else {
                    f.unreached.items[@backingInt(x)] = true;
                }
                const succ = f.blocks.items[@backingInt(x)].term.succ;
                if (br.operand.toInterned() == .bool_true) {
                    b.term.succ[0] = succ[0];
                } else if (br.operand.toInterned() == .bool_false) {
                    b.term.succ[0] = succ[1];
                } else {
                    b.term = .{ .tag = .branch, .inst = b.term.inst, .succ = succ };
                }
            },
            .repeat => {
                const h = f.targets.items[@backingInt(datas[ti].repeat.loop_inst)];
                const hb = f.blocks.items[@backingInt(h)];
                if (hb.len != 1 or hb.term.tag != .switch_br) continue;
                const l = insts[hb.start];
                if (tags[@backingInt(l)] != .load or datas[@backingInt(hb.term.inst)].pl_op.operand != l.toRef()) continue;
                const ptr = datas[@backingInt(l)].ty_op.operand;
                // The last value before the `repeat` stores a constant to
                // the local.
                const k: Inst.Index = for (0..b.len) |j| {
                    const v = insts[b.start + b.len - 1 - j];
                    if (tags[@backingInt(v)] != .dbg_stmt) break v;
                } else continue;
                if (tags[@backingInt(k)] != .store or datas[@backingInt(k)].bin_op.lhs != ptr) continue;
                const val = datas[@backingInt(k)].bin_op.rhs.toInterned() orelse continue;
                if (ip.keyTag(val) == .undef) continue;
                const gop = try headers.getOrPut(gpa, @backingInt(h));
                if (!gop.found_existing) gop.value_ptr.* = f.dispatches(ir, ip, @backingInt(h));
                if (!gop.value_ptr.*) continue;
                b.term.succ[0] = f.switchTarget(ir, ip, hb.term, val);
            },
            else => {},
        }
    }
    // Every `br` to a threaded block's exit was threaded: none is left.
    for (f.layout.items) |block| {
        if (f.unreached.items[@backingInt(block)]) f.blocks.items[@backingInt(block)].term.tag = .unreach;
    }
}

/// Whether `ref`, a `br`'s result, is known to hold an error (true) or a
/// payload (false).
fn errKnown(ir: *const Ir, ip: *const InternPool, ref: Inst.Ref) ?bool {
    if (ref.toInterned()) |v| {
        if (ip.keyTag(v) != .error_union) return null;
        return ip.indexToKey(v).error_union.val == .err_name;
    }
    return switch (ir.instructions.items(.tag)[@backingInt(ref.toIndex().?)]) {
        .wrap_errunion_err => true,
        .wrap_errunion_payload => false,
        else => null,
    };
}

/// Whether block `x` only tests error union `result` (`is_non_err`) and
/// branches on the test (`thread`).
fn testsResult(f: *const Ssa, ir: *const Ir, x: u32, result: Inst.Index) bool {
    const tags = ir.instructions.items(.tag);
    const xb = f.blocks.items[x];
    if (xb.term.tag != .branch or tags[@backingInt(xb.term.inst)] != .cond_br) return false;
    const cond = branchCond(ir, xb.term).toIndex() orelse return false;
    if (tags[@backingInt(cond)] != .is_non_err) return false;
    if (ir.instructions.items(.data)[@backingInt(cond)].un_op != result.toRef()) return false;
    // Besides the test, only the start of the block the `try` branches
    // in, which emits nothing; no statement, whose line a `br` that skips
    // it would skip.
    for (f.values.items(.inst)[xb.start..][0..xb.len]) |v| {
        if (v == cond) continue;
        if (tags[@backingInt(v)] != .block or ir.instructions.items(.data)[@backingInt(v)].ty_pl.ty != .void_type) return false;
    }
    return true;
}

/// Whether loop header `h` (one load and a switch on it, `thread`) loads
/// a local that is not volatile, and nothing but the switch reads the load.
fn dispatches(f: *const Ssa, ir: *const Ir, ip: *const InternPool, h: u32) bool {
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    const hb = f.blocks.items[h];
    const l = f.values.items(.inst)[hb.start];
    const ptr = datas[@backingInt(l)].ty_op.operand.toIndex() orelse return false;
    if (tags[@backingInt(ptr)] != .alloc or Type.ptrInfo(ip, datas[@backingInt(ptr)].ty).flags.is_volatile) return false;
    const Find = struct {
        x: Inst.Ref,
        found: bool = false,
        const Self = @This();
        pub fn use(c: *Self, ref: Inst.Ref) void {
            if (ref == c.x) c.found = true;
        }
    };
    var find: Find = .{ .x = l.toRef() };
    // The load dominates only what follows it in the layout.
    for (f.values.items(.inst)[hb.start + 1 ..]) |v| forEachOperand(ir, v, &find);
    for (f.layout.items) |block| {
        const b = f.blocks.items[@backingInt(block)];
        if (b.start < hb.start or @backingInt(block) == h) continue;
        switch (b.term.tag) {
            .jump => if (tags[@backingInt(b.term.inst)] == .br) find.use(datas[@backingInt(b.term.inst)].br.operand),
            .branch => find.use(branchCond(ir, b.term)),
            .switch_br => find.use(datas[@backingInt(b.term.inst)].pl_op.operand),
            .ret => find.use(datas[@backingInt(b.term.inst)].un_op),
            .fallthrough, .noreturn, .unreach => {},
        }
    }
    return !find.found;
}

/// The block switch `term` goes to for constant `val`.
fn switchTarget(f: *const Ssa, ir: *const Ir, ip: *const InternPool, term: Term, val: InternPool.Index) u32 {
    const payload = ir.instructions.items(.data)[@backingInt(term.inst)].pl_op.payload;
    const x = ir.extraData(Ir.SwitchBr, payload);
    var it = ir.switchCases(payload);
    for (f.switchCases(term, x.data.cases_len)) |case_block| {
        const c = it.next().?;
        for (c.items) |item| {
            if (item.toInterned() == val) return @backingInt(case_block);
        }
        // Ranges hold integers of at most 64 bits (Sema).
        var k: usize = 0;
        while (k < c.ranges.len) : (k += 2) {
            const v = ip.intValue(i128, val).?;
            if (v >= ip.intValue(i128, c.ranges[k].toInterned().?).? and v <= ip.intValue(i128, c.ranges[k + 1].toInterned().?).?) return @backingInt(case_block);
        }
    }
    return term.succ[1];
}

/// Whether the `i`th block of the layout, `block`, has code: it is the
/// entry, or neither bypassed nor unreached.
pub fn emits(f: *const Ssa, i: usize, block: Block.Index) bool {
    return i == 0 or (f.fwd.items[@backingInt(block)] == block and !f.unreached.items[@backingInt(block)]);
}

/// Whether block `index` ends with a call of a noreturn function (a
/// failing check's panic, `@panic`).
fn endsCold(f: *const Ssa, ir: *const Ir, index: u32) bool {
    const b = f.blocks.items[index];
    return b.len != 0 and (b.term.tag == .noreturn or b.term.tag == .unreach) and
        ir.instructions.items(.tag)[@backingInt(f.values.items(.inst)[b.start + b.len - 1])] == .call;
}

/// Computes each value's uses and live interval (`live`). A value that is
/// the condition of its own block's `branch` is read at the terminator:
/// the architecture may fuse it into the branch, so its operands live until
/// there.
///
/// `ctx.clobbers(inst)` and `ctx.termClobbers(block)` say which values
/// and terminators may overwrite the registers that do not survive a
/// call; a clobbering value writes its own result last. `live` must have
/// one entry per IR instruction already; `reg` and `tie` are the
/// architecture's, which may mark them in `ctx.clobbers`. A value crosses a
/// clobber point that lies after its definition and at or before its last
/// use, except one in a doomed block (`doom`), which matters only to the
/// uses after it in the doomed blocks it reaches. A block is doomed when
/// it does not continue (`deadEnd`) or when each of its successors
/// follows it in the layout and is doomed: a failing check's call of
/// `returnError` before the `br` to the block that returns.
pub fn liveness(f: *Ssa, gpa: Allocator, ir: *const Ir, ctx: anytype) Allocator.Error!void {
    assert(f.live.len == ir.instructions.len);
    const s = f.live.slice();
    @memset(s.items(.uses), 0);
    @memset(s.items(.crosses), false);
    @memset(s.items(.weight), 0);
    try f.doom.resize(gpa, f.blocks.items.len);
    const doom = f.doom.items;
    {
        @memset(doom, .{ .from = no_tie, .reach = 0, .clobbers = 0 });
        var k = f.layout.items.len;
        // Each block's index in the layout, until `doom` holds its reach.
        for (f.layout.items, 0..) |block, i| doom[@backingInt(block)].reach = @intCast(i);
        while (k > 0) {
            k -= 1;
            const block = @backingInt(f.layout.items[k]);
            const b = f.blocks.items[block];
            const succ = b.term.succ;
            const doomed = switch (b.term.tag) {
                .ret, .unreach, .noreturn => true,
                .jump, .fallthrough => doom[succ[0]].from != no_tie,
                .branch => doom[succ[0]].from != no_tie and doom[succ[1]].from != no_tie,
                .switch_br => false,
            };
            if (!doomed) continue;
            var reach: u32 = @intCast(k);
            for (b.term.succ[0..termSuccs(b.term.tag)]) |t| reach = @max(reach, doom[t].reach);
            doom[block] = .{ .from = b.start, .reach = reach, .clobbers = 0 };
        }
        // Successors marked doomed follow in the layout.
        for (f.layout.items) |block| {
            const b = f.blocks.items[@backingInt(block)];
            const from = doom[@backingInt(block)].from;
            if (from == no_tie) continue;
            for (b.term.succ[0..termSuccs(b.term.tag)]) |t| doom[t].from = @min(doom[t].from, from);
        }
    }
    // Prefix counts of the clobber points by position.
    try f.clobbers.resize(gpa, 2 * f.values.len + 3);
    const cl = f.clobbers.items;
    {
        var counts: [2]u32 = .{ 0, 0 };
        cl[0] = counts;
        cl[1] = counts;
        for (f.layout.items) |block| {
            const b = f.blocks.items[@backingInt(block)];
            const k: usize = @intFromBool(doom[@backingInt(block)].from != no_tie);
            const before = counts[k];
            for (b.start..b.start + b.len) |i| {
                if (ctx.clobbers(f.values.items(.inst)[i])) counts[k] += 1;
                cl[2 * i + 2] = counts;
                cl[2 * i + 3] = counts; // until the next value or terminator
            }
            if (ctx.termClobbers(block)) counts[k] += 1;
            if (k == 1) doom[@backingInt(block)].clobbers = counts[1] - before;
            cl[2 * (b.start + b.len) + 1] = counts;
            cl[2 * (b.start + b.len) + 2] = counts;
        }
    }
    for (&f.slots.free) |*l| l.clearRetainingCapacity();
    f.slots.active.clearRetainingCapacity();
    // Where each value's register starts to hold it, for `crosses`: its
    // definition, or a block result's first `br`.
    const born = try gpa.alloc(u32, ir.instructions.len);
    defer gpa.free(born);
    var arms: DeadArms = try .init(gpa, f);
    defer arms.deinit(gpa);
    var w: LiveWalk = .{ .uses = s.items(.uses), .weight = s.items(.weight), .def = s.items(.def), .end = s.items(.end), .born = born, .crosses = s.items(.crosses), .clobbers = cl, .arms = &arms, .loops = f.loops.items, .loop = no_loop, .pos = 0, .dead_start = null };
    const insts = f.values.items(.inst);
    const datas = ir.instructions.items(.data);
    const tags = ir.instructions.items(.tag);
    for (f.layout.items, 0..) |block, k| {
        const b = f.blocks.items[@backingInt(block)];
        w.loop = f.block_loop.items[@backingInt(block)];
        const from = doom[@backingInt(block)].from;
        w.dead_start = if (from != no_tie) 2 * from + 1 else null;
        arms.enter(k);
        for (b.start..b.start + b.len) |i| {
            const inst = insts[i];
            const p = valuePos(i);
            w.def[@backingInt(inst)] = p;
            w.end[@backingInt(inst)] = p;
            born[@backingInt(inst)] = if (tags[@backingInt(inst)] == .block) no_tie else p;
        }
        f.blockUses(ir, block, &w);
        if (tags[@backingInt(b.term.inst)] == .br) switch (b.term.tag) {
            // The `br` writes the block's result.
            .jump, .branch => {
                const blk = @backingInt(datas[@backingInt(b.term.inst)].br.block_inst);
                const term_pos = 2 * (b.start + b.len) + 1;
                w.end[blk] = @max(w.end[blk], term_pos);
                born[blk] = @min(born[blk], term_pos);
            },
            else => {},
        };
    }
    for (f.values.items(.inst)) |inst| {
        const i = @backingInt(inst);
        if (cl[w.end[i]][0] != cl[w.bornAt(i)][0]) w.crosses[i] = true;
    }
}

/// Decisions after `liveness` that are the same on every architecture,
/// recorded in `Live.fate`, `pairs`, and `reg`:
/// - Pass 2: values that nothing reads and whose computation has no effect
///   (`removable`) are `dead`. Their operands lose a use, so chains of them
///   go in the same backward sweep (operands come first in the layout).
///   Intervals stay as `liveness` computed them, which is only longer.
/// - An overflow operation whose fields only `struct_field_val`s later in
///   its block read is a `pair`: the fields' intervals start at the
///   operation, which writes them, and `allocate` takes them there. Its
///   bit is `fused` when only its block's branch tests it, if nothing
///   between sets the flags and `ctx.ovfFlagsOnly(tag, bits)`.
/// - A condition only its block's branch reads is `fused` if
///   `ctx.fusable(inst)`.
/// - Arguments are all moved at the entry, so an unused one, whose interval
///   ends there, takes no register.
/// - Promotion: a non-volatile alloc whose type is in a general-purpose
///   register (`ctx.inGpr`), two (`ctx.inPair`), a floating-point one
///   (`ctx.inFloat`), or a vector one (`ctx.inVec`) and whose address is
///   only loaded from and stored to, so it is never taken, gets `want_reg`
///   (`want_pair`, `want_float`, `want_vec`), and its loads and
///   stores are moves. This is mem2reg without renaming: the variable
///   keeps one register for its interval, which `liveness` extends over
///   the loops that use it, so it needs no phis. A load may share the
///   variable's register (`Live.share`).
/// - Forwarding: a candidate whose only store of a value comes before its
///   loads in the layout, and, for a variable, dominates them, is not
///   emitted, nor are its stores; each load is that value (`Live.fwd`).
///   A `*const` alloc's store dominates its loads by Sema's scoping. A
///   load that may read a store of undefined, one after the value's or on
///   another path, keeps the alloc: Debug shows its 0xaa.
/// With inline assembly only pass 2 runs. `ctx.inGpr(ty)` says whether
/// an overflow operation on `ty` runs in general-purpose registers.
pub fn plan(f: *Ssa, gpa: Allocator, ir: *const Ir, ip: *const InternPool, ctx: anytype) Allocator.Error!void {
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    const insts = f.values.items(.inst);
    const live = f.live.slice();
    const uses = live.items(.uses);
    const reg = live.items(.reg);
    const def = live.items(.def);
    const fate = live.items(.fate);
    const share = live.items(.share);
    @memset(live.items(.reg2), no_reg);
    @memset(fate, .normal);
    @memset(share, no_tie);
    const fwd = live.items(.fwd);
    @memset(fwd, no_tie);
    f.pairs.clearRetainingCapacity();
    try f.deadFills(gpa, ir, ip);
    {
        const Uses = struct {
            uses: []u32,
            const Self = @This();
            pub fn use(c: Self, ref: Inst.Ref) void {
                if (ref.toIndex()) |i| c.uses[@backingInt(i)] -= 1;
            }
        };
        var i = insts.len;
        while (i > 0) {
            i -= 1;
            const inst = insts[i];
            if (uses[@backingInt(inst)] != 0 or !removable(ir, ip, inst)) continue;
            fate[@backingInt(inst)] = .dead;
            reg[@backingInt(inst)] = no_reg;
            forEachOperand(ir, inst, Uses{ .uses = uses });
        }
    }
    if (f.no_regs) return;
    // Promotion counts each candidate's loads and stores in `share`, free
    // until the loads' entries are set.
    const count = share;
    const candidate = no_tie - 1;
    f.candidates.clearRetainingCapacity();
    f.var_loads.clearRetainingCapacity();
    f.var_undefs.clearRetainingCapacity();
    f.var_load_loops.clearRetainingCapacity();
    // A candidate's `fwd` holds its only store while forwarding is
    // possible, then `no_fwd`.
    const no_fwd = no_tie - 1;
    for (f.layout.items) |block| {
        const b = f.blocks.items[@backingInt(block)];
        // A threaded `br` that writes a result something reads needs its
        // condition as a value.
        const cond: ?Inst.Index = if (b.term.tag != .branch) null else if (tags[@backingInt(b.term.inst)] == .br) cond: {
            const br = datas[@backingInt(b.term.inst)].br;
            break :cond if (uses[@backingInt(br.block_inst)] == 0) br.operand.toIndex() else null;
        } else datas[@backingInt(b.term.inst)].pl_op.operand.toIndex();
        const values = insts[b.start..][0..b.len];
        for (values, 0..) |inst, k| {
            const i = @backingInt(inst);
            switch (tags[i]) {
                .add_with_overflow, .sub_with_overflow, .mul_with_overflow => {
                    const op_ty = ir.typeOf(ir.extraData(Ir.Bin, datas[i].ty_pl.payload).data.lhs, ip);
                    if (!ctx.inGpr(op_ty) and !ctx.inPair(op_ty)) continue;
                    var fields: [2]u32 = .{ no_tie, no_tie };
                    var n: u32 = 0;
                    // The fields' reads anywhere later in the block: the
                    // tuple does not change, and a field that now lives
                    // across a clobber point is marked so below.
                    for (values[k + 1 ..]) |next| {
                        if (n == uses[i]) break;
                        const j = @backingInt(next);
                        if (tags[j] != .struct_field_val or fate[j] == .dead) continue;
                        const sf = ir.extraData(Ir.StructField, datas[j].ty_pl.payload).data;
                        if (sf.operand != inst.toRef()) continue;
                        if (fields[sf.index] != no_tie) break;
                        fields[sf.index] = j;
                        n += 1;
                    }
                    if (n == 0 or n != uses[i]) continue;
                    fate[i] = .pair;
                    for (fields) |j| if (j != no_tie) {
                        // A store between the operation and the field's read
                        // may be a clobber point the field now lives across.
                        const cl = f.clobbers.items;
                        if (cl[def[j]][0] != cl[def[i]][0] or cl[def[j]][1] != cl[def[i]][1]) live.items(.crosses)[j] = true;
                        def[j] = def[i];
                    };
                    try f.pairs.put(gpa, i, fields);
                    const bit = fields[1];
                    if (bit != no_tie and uses[bit] == 1 and cond != null and uses[@backingInt(cond.?)] == 1 and
                        ovfBitCmp(ir, ip, cond.?, bit) != null and ctx.ovfFlagsOnly(tags[i], Type.intInfo(ip, op_ty).bits) and
                        for (values[k + 1 ..]) |next| switch (tags[@backingInt(next)]) {
                            .dbg_stmt, .block => {},
                            .struct_field_val => if (ir.extraData(Ir.StructField, datas[@backingInt(next)].ty_pl.payload).data.operand != inst.toRef()) break false,
                            else => if (next != cond.?) break false,
                        } else true)
                    {
                        fate[bit] = .fused;
                        reg[bit] = no_reg;
                    }
                },
                .arg => if (uses[i] == 0) {
                    reg[i] = no_reg;
                },
                .alloc => {
                    const ty = datas[i].ty;
                    if (ty == .none) continue;
                    const info = Type.ptrInfo(ip, ty);
                    if (info.flags.is_volatile) continue;
                    // Class 3: only forwarded, never promoted.
                    const class: u32 = if (ctx.inGpr(info.child)) 0 else if (ctx.inPair(info.child)) 1 else if (ctx.inFloat(info.child)) 2 else if (ctx.inVec(info.child)) 4 else if (info.flags.is_const) 3 else continue;
                    count[i] = candidate;
                    try f.candidates.append(gpa, i | class << 29);
                },
                .load => if (fate[i] != .dead) {
                    const v = @backingInt(datas[i].ty_op.operand.toIndex() orelse continue);
                    if (count[v] == no_tie) continue;
                    count[v] -%= 1;
                    try f.var_loads.append(gpa, i);
                    try f.var_load_loops.append(gpa, f.block_loop.items[@backingInt(block)]);
                },
                .store => if (fate[i] != .dead) {
                    const bin = datas[i].bin_op;
                    const v = @backingInt(bin.lhs.toIndex() orelse continue);
                    if (count[v] != no_tie and bin.rhs != bin.lhs) count[v] -%= 1;
                    const undef = if (bin.rhs.toInterned()) |c| ip.keyTag(c) == .undef else false;
                    if (count[v] != no_tie and !undef) fwd[v] = if (fwd[v] == no_tie and bin.rhs.toIndex() != null) i else no_fwd;
                    if (count[v] != no_tie and undef) try f.var_undefs.append(gpa, i);
                },
                else => if (cond != null and cond.? == inst and uses[i] == 1 and ctx.fusable(inst)) {
                    fate[i] = .fused;
                    reg[i] = no_reg;
                    // So is the condition a `not` negates, in this block
                    // and read only by it: the branch tests the negated
                    // flags.
                    if (tags[i] == .not) if (datas[i].ty_op.operand.toIndex()) |x| {
                        const xi = @backingInt(x);
                        if (uses[xi] == 1 and fate[xi] == .normal and tags[xi] != .not and def[xi] > 2 * b.start and ctx.fusable(x)) {
                            fate[xi] = .fused;
                            reg[xi] = no_reg;
                        }
                    };
                },
            }
        }
    }
    // Forwarding needs the store before every load in the layout, and
    // dominating them: a `*const` alloc's does.
    var doms: ?Doms = null;
    defer if (doms) |*d| d.deinit(gpa);
    for (f.var_loads.items) |l| {
        const v = @backingInt(datas[l].ty_op.operand.toIndex().?);
        if (fwd[v] >= no_fwd) continue;
        if (def[l] < def[fwd[v]]) {
            fwd[v] = no_fwd;
            continue;
        }
        if (Type.ptrInfo(ip, datas[v].ty).flags.is_const) continue;
        if (doms == null) doms = try f.dominators(gpa, ir);
        if (!doms.?.dominates(valueIndex(def[fwd[v]]), valueIndex(def[l]))) fwd[v] = no_fwd;
    }
    // Nor may an undefined value replace the one stored before a load:
    // `deadFills` leaves such a store, and one the value's store dominates
    // is no variable's `= undefined` before its first value.
    for (f.var_undefs.items) |st| {
        const v = @backingInt(datas[st].bin_op.lhs.toIndex().?);
        if (fwd[v] >= no_fwd) continue;
        if (!Type.ptrInfo(ip, datas[v].ty).flags.is_const) {
            if (def[st] < def[fwd[v]]) continue;
            if (doms == null) doms = try f.dominators(gpa, ir);
            if (!doms.?.dominates(valueIndex(def[fwd[v]]), valueIndex(def[st]))) continue;
        }
        fwd[v] = no_fwd;
    }
    // A candidate whose every use is a load or a store's address is
    // forwarded or promoted (see `plan`).
    const tie = live.items(.tie);
    for (f.candidates.items) |c| {
        const v = c & ~(@as(u32, 7) << 29);
        if (candidate - count[v] == uses[v]) {
            if (fwd[v] < no_fwd) {
                fate[v] = .dead;
                fate[fwd[v]] = .dead;
                reg[v] = no_reg;
            } else if (c >> 29 != 3) {
                reg[v] = switch (c >> 29) {
                    0 => want_reg,
                    1 => want_pair,
                    2 => want_float,
                    else => want_vec,
                };
                tie[v] = no_tie;
            }
        }
        count[v] = no_tie;
        // Only a forwarded alloc keeps its store (read below); `fwd` of
        // any other value is a forwarded load's.
        if (fate[v] != .dead) fwd[v] = no_tie;
    }
    for (f.var_undefs.items) |st| {
        if (fate[@backingInt(datas[st].bin_op.lhs.toIndex().?)] == .dead) fate[st] = .dead;
    }
    const crosses = live.items(.crosses);
    const end = live.items(.end);
    const cl = f.clobbers.items;
    for (f.var_loads.items, f.var_load_loops.items) |l, loop| {
        const v = datas[l].ty_op.operand.toIndex().?;
        if (fate[@backingInt(v)] == .dead and fwd[@backingInt(v)] < no_fwd) {
            // The load is the value stored, which lives through the
            // load's interval and every loop around the load that does
            // not contain its definition.
            var w = @backingInt(datas[fwd[@backingInt(v)]].bin_op.rhs.toIndex().?);
            if (fwd[w] != no_tie and tags[w] == .load) w = fwd[w];
            fwd[l] = w;
            reg[l] = no_reg;
            var e = end[l];
            var lp = loop;
            while (lp != no_loop and f.loops.items[lp].start > def[w]) : (lp = f.loops.items[lp].parent) e = @max(e, f.loops.items[lp].end);
            end[w] = @max(end[w], e);
            // The load's `crosses` covers its uses; a clobber point between
            // the definition and the load counts too, also in a block that
            // does not continue.
            crosses[w] = crosses[w] or crosses[l] or cl[end[w]][0] != cl[def[w]][0] or cl[def[l]][1] != cl[def[w]][1];
        }
    }
    // The architecture may lengthen intervals too, before they decide
    // what may share a register.
    ctx.lengthenIntervals();
    // After forwarding, which lengthens the intervals of values stored.
    for (f.var_loads.items) |l| {
        const v = datas[l].ty_op.operand.toIndex().?;
        if (reg[@backingInt(v)] != reg[l] or !wants(reg[l])) continue;
        share[l] = f.shareable(ir, @fromBackingInt(l), v);
        // The load may cross a clobber point the variable does not: one in
        // a block that does not continue, with the load read after it.
        if (share[l] != no_tie and crosses[l]) crosses[@backingInt(v)] = true;
    }
    // A value whose only use stores it to a promoted variable may be
    // computed in the variable's register (`Live.share`), so the store is
    // no move. The store is in the value's block, or in an arm of its
    // block's branch that follows past dead ends (the failing check of an
    // overflowing `+=`). So may a value whose only use is its block's
    // `br`, in the register of the block's result, which nothing reads
    // before the block ends.
    for (f.layout.items, 0..) |block, k| {
        const b = f.blocks.items[@backingInt(block)];
        if (b.term.tag == .jump and tags[@backingInt(b.term.inst)] == .br) br: {
            const br = datas[@backingInt(b.term.inst)].br;
            const v = @backingInt(br.block_inst);
            const w = @backingInt(br.operand.toIndex() orelse break :br);
            if (reg[v] != reg[w] or (reg[w] != want_reg and reg[w] != want_float and reg[w] != want_vec)) break :br;
            if (uses[w] != 1 or fate[w] != .normal or share[w] != no_tie or end[w] != valuePos(b.start + b.len) - 1) break :br;
            if (tags[w] == .block or def[w] < valuePos(b.start)) break :br;
            f.shareTies(ir, @fromBackingInt(w), @fromBackingInt(v), valuePos(b.start));
        }
        if (f.var_loads.items.len != 0) for (insts[b.start..][0..b.len], b.start..) |inst, idx| {
            const i = @backingInt(inst);
            if (tags[i] != .store) continue;
            const bin = datas[i].bin_op;
            const v = @backingInt(bin.lhs.toIndex() orelse continue);
            const w = @backingInt(bin.rhs.toIndex() orelse continue);
            if (tags[v] != .alloc or reg[v] != reg[w] or (reg[w] != want_reg and reg[w] != want_float and reg[w] != want_vec)) continue;
            if (uses[w] != 1 or fate[w] != .normal or share[w] != no_tie or end[w] != valuePos(idx) or def[w] <= def[v]) continue;
            if (tags[w] == .block) continue;
            var start = valuePos(b.start);
            if (def[w] < start) {
                // Every block between runs no further or only jumps here,
                // and no terminator on the way reads the variable's
                // register. The branch leaves for this block or for a dead
                // end between.
                var j = k;
                const ok = while (j > 0 and k - j < 4) {
                    j -= 1;
                    const pi = f.layout.items[j];
                    const pb = f.blocks.items[@backingInt(pi)];
                    if (f.termReadsShared(ir, pb.term, @fromBackingInt(v))) break false;
                    if (def[w] >= valuePos(pb.start)) {
                        start = valuePos(pb.start);
                        // A check proven to pass continues into the block
                        // of its passing side (`prove`).
                        if (pb.term.tag == .fallthrough or (pb.term.tag == .jump and f.fwd.items[pb.term.succ[0]] == block)) break true;
                        if (pb.term.tag != .branch) break false;
                        var here = false;
                        for (pb.term.succ) |succ| {
                            const t = f.fwd.items[succ];
                            if (t == block) {
                                here = true;
                            } else {
                                const tb = f.blocks.items[@backingInt(t)];
                                if (!deadEnd(tb.term.tag) or valuePos(tb.start) < def[w] or tb.start >= b.start) break;
                            }
                        } else break here;
                        break false;
                    }
                    if (!deadEnd(pb.term.tag) and f.fwd.items[@backingInt(pi)] != block) break false;
                } else false;
                if (!ok) continue;
            }
            if (f.storeShares(ir, @fromBackingInt(w), @fromBackingInt(v), idx)) f.shareTies(ir, @fromBackingInt(w), @fromBackingInt(v), start);
        };
    }
    for (f.candidates.items) |c| fwd[c & ~(@as(u32, 7) << 29)] = no_tie;
}

/// `v` if load `load` of promoted variable `v` may share its register
/// (`Live.share`), else `no_tie`. A store of the load itself writes back
/// what the register holds.
fn shareable(f: *const Ssa, ir: *const Ir, load: Inst.Index, v: Inst.Index) u32 {
    const live = f.live.slice();
    const def = live.items(.def);
    const end = live.items(.end);
    const l = @backingInt(load);
    if (end[l] > end[@backingInt(v)]) return no_tie;
    // Value `i` is at position `2 * i + 2`: scan the values after the load
    // up to its interval's end, which is usually close.
    const first = (def[l] - 2) / 2 + 1;
    const stop = @min(end[l] / 2, f.values.len);
    if (stop > first + 64) return no_tie;
    const insts = f.values.items(.inst);
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    for (insts[@min(first, stop)..stop]) |inst| {
        if (tags[@backingInt(inst)] != .store) continue;
        const bin = datas[@backingInt(inst)].bin_op;
        if (bin.lhs == v.toRef() and bin.rhs != load.toRef()) return no_tie;
    }
    return @backingInt(v);
}

/// Lets value `w` share `v`'s register (`Live.share`), and so the chain
/// of tied operands that compute it from position `start` on, each read
/// only by the next, while nothing between reads the register.
fn shareTies(f: *Ssa, ir: *const Ir, w: Inst.Index, v: Inst.Index, start: u32) void {
    const live = f.live.slice();
    const share = live.items(.share);
    const uses = live.items(.uses);
    const def = live.items(.def);
    const end = live.items(.end);
    const reg = live.items(.reg);
    const tie = live.items(.tie);
    const fate = live.items(.fate);
    // `v` holds what is computed in its register: a block's result, which
    // crosses only the clobber points after its first `br` (`liveness`),
    // crosses those the values before it cross.
    const crosses = live.items(.crosses);
    share[@backingInt(w)] = @backingInt(v);
    crosses[@backingInt(v)] = crosses[@backingInt(v)] or crosses[@backingInt(w)];
    var x = @backingInt(w);
    while (true) {
        const u = tie[x];
        if (u == no_tie or uses[u] != 1 or end[u] != def[x] or def[u] < start or fate[u] != .normal) break;
        if (reg[u] != reg[@backingInt(w)] or share[u] != no_tie or ir.instructions.items(.tag)[u] == .block) break;
        if (!f.storeShares(ir, @fromBackingInt(u), v, (def[x] - 2) / 2)) break;
        // `u` holds the register when `x` reads its other operands (a
        // call's arguments, with `u` its callee), so none may share it.
        // The value of an overflow operation that writes its fields
        // (`Fate.pair`) is computed from the operation's operands.
        var op: Inst.Index = @fromBackingInt(x);
        if (ir.instructions.items(.tag)[x] == .struct_field_val) {
            const from = ir.extraData(Ir.StructField, ir.instructions.items(.data)[x].ty_pl.payload).data.operand;
            if (from.toIndex()) |o| if (fate[@backingInt(o)] == .pair) {
                op = o;
            };
        }
        var c: SharedReads = .{ .f = f, .ir = ir, .v = v, .tie = u };
        forEachOperand(ir, op, &c);
        if (c.other) break;
        share[u] = @backingInt(v);
        crosses[@backingInt(v)] = crosses[@backingInt(v)] or crosses[u];
        x = u;
    }
}

/// Whether value `w`, stored to promoted variable `v` by the value at
/// index `store` and by nothing else, may be computed in `v`'s register:
/// nothing from `w`'s definition up to the store reads that register (a
/// load of `v`, or a use of a load that shares it), except an operand that
/// `w`'s lowering reads before writing its result (its tied operand, a
/// call's arguments, an overflow operation's operands for its fields).
/// Nor may another store to `v` write it: `const old = x; x = 9; x = old;`.
/// The terminators on the way are the caller's.
fn storeShares(f: *const Ssa, ir: *const Ir, w: Inst.Index, v: Inst.Index, store: usize) bool {
    const live = f.live.slice();
    const def = live.items(.def);
    const fate = live.items(.fate);
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    const first = (def[@backingInt(w)] - 2) / 2 + 1;
    if (store > first + 64) return false;
    const reads_all = switch (tags[@backingInt(w)]) {
        .call => true,
        .struct_field_val => blk: {
            const op = ir.extraData(Ir.StructField, datas[@backingInt(w)].ty_pl.payload).data.operand.toIndex() orelse break :blk false;
            break :blk fate[@backingInt(op)] == .pair;
        },
        else => false,
    };
    // With its tied operand in the register too, the lowering writes the
    // register only after reading every operand.
    const t = live.items(.tie)[@backingInt(w)];
    if (!reads_all and (t == no_tie or live.items(.share)[t] != @backingInt(v))) {
        var c: SharedReads = .{ .f = f, .ir = ir, .v = v, .tie = t };
        forEachOperand(ir, w, &c);
        if (c.other) return false;
    }
    for (f.values.items(.inst)[first..store]) |inst| {
        const i = @backingInt(inst);
        if (fate[i] == .dead) continue;
        if (tags[i] == .load and datas[i].ty_op.operand == v.toRef()) return false;
        if (tags[i] == .store and datas[i].bin_op.lhs == v.toRef()) return false;
        var c: SharedReads = .{ .f = f, .ir = ir, .v = v, .tie = no_tie };
        forEachOperand(ir, inst, &c);
        if (c.other) return false;
    }
    return true;
}

/// Whether terminator `term` reads promoted variable `v`'s register
/// (`SharedReads`).
fn termReadsShared(f: *const Ssa, ir: *const Ir, term: Term, v: Inst.Index) bool {
    const data = ir.instructions.items(.data)[@backingInt(term.inst)];
    var c: SharedReads = .{ .f = f, .ir = ir, .v = v, .tie = no_tie };
    switch (term.tag) {
        .jump => if (ir.instructions.items(.tag)[@backingInt(term.inst)] == .br) c.use(data.br.operand),
        .branch => c.use(branchCond(ir, term)),
        .switch_br => c.use(data.pl_op.operand),
        .ret => c.use(data.un_op),
        .fallthrough, .noreturn, .unreach => {},
    }
    return c.other;
}

/// For `forEachOperand`: finds operands other than `tie` that are read from
/// promoted variable `v`'s register: loads that share it, and values
/// without a register, which their users compute from such loads: an
/// address or part of a slice folded into them (`want_fold`), and a
/// condition fused into its branch (`Fate.fused`).
const SharedReads = struct {
    f: *const Ssa,
    ir: *const Ir,
    v: Inst.Index,
    tie: u32,
    other: bool = false,

    fn use(c: *SharedReads, ref: Inst.Ref) void {
        const l = @backingInt(ref.toIndex() orelse return);
        if (l == c.tie or c.other) return;
        // A forwarded load reads the value stored (`Live.fwd`), which may
        // be a load sharing the register: `temp.b` of `const temp = gcd`
        // reads `gcd.b`'s register.
        const live = c.f.live.slice();
        const fwd = live.items(.fwd)[l];
        const r = if (fwd != no_tie and c.ir.instructions.items(.tag)[l] == .load) fwd else l;
        if (live.items(.share)[r] == @backingInt(c.v)) {
            c.other = true;
        } else if (live.items(.reg)[r] == want_fold or live.items(.fate)[r] == .fused) {
            forEachOperand(c.ir, @fromBackingInt(r), c);
        }
    }
};

/// The most allocs `deadFills` considers in one function.
const max_fill_allocs = 16;
/// The most sweeps its dataflow takes before it keeps every fill.
const max_fill_sweeps = 16;

/// Scratch for `deadFills`, reused for the next function.
// ast-grep-ignore: public-struct-field-default -- accumulator: the fill pass starts empty
pub const Fills = struct {
    allocs: std.ArrayList(FillAlloc) = .empty,
    /// Per IR instruction: the candidate alloc a pointer points into, and
    /// where (`FillPtr.none` for any other, which every entry is again
    /// once `deadFills` returns).
    ptrs: std.ArrayList(FillPtr) = .empty,
    /// The pointers into candidates (`FillPtr.slot`), and how many of
    /// their uses `deadFills` followed: a pointer with another use
    /// escapes.
    family: std.ArrayList(u32) = .empty,
    seen: std.ArrayList(u32) = .empty,
    /// The candidates' reads and writes in layout order, and per block its
    /// range of them.
    events: std.ArrayList(FillEvent) = .empty,
    spans: std.ArrayList([2]u32) = .empty,
    /// What `for` loops write (`loopWrites`), as writes at the start of
    /// the blocks their exit branches go to.
    pending: std.ArrayList(Pending) = .empty,
    /// Per block and candidate (`ok[block * n + c]`): the chunks that every
    /// path from the block's start writes before it reads them.
    ok: std.ArrayList(u64) = .empty,

    fn deinit(s: *Fills, gpa: Allocator) void {
        s.allocs.deinit(gpa);
        s.ptrs.deinit(gpa);
        s.family.deinit(gpa);
        s.seen.deinit(gpa);
        s.events.deinit(gpa);
        s.spans.deinit(gpa);
        s.pending.deinit(gpa);
        s.ok.deinit(gpa);
        s.* = undefined;
    }

    const Pending = struct { block: u32, event: FillEvent };

    /// The pointer `ref` is, if it points into a candidate; counts the
    /// use.
    fn ptrOf(s: *Fills, ref: Inst.Ref) ?FillPtr {
        const i = ref.toIndex() orelse return null;
        const p = s.ptrs.items[@backingInt(i)];
        if (p.cand == FillPtr.none.cand) return null;
        s.seen.items[p.slot] += 1;
        return p;
    }

    /// Records `p` as the pointer instruction `inst` computes.
    fn derive(s: *Fills, gpa: Allocator, inst: u32, p: FillPtr) Allocator.Error!void {
        var q = p;
        q.slot = @intCast(s.family.items.len);
        try s.family.append(gpa, inst);
        try s.seen.append(gpa, 0);
        s.ptrs.items[inst] = q;
    }

    fn add(s: *Fills, gpa: Allocator, p: FillPtr, kind: FillEvent.Kind, mask: u64, inst: Inst.Index) Allocator.Error!void {
        if (mask == 0) return;
        try s.events.append(gpa, .{ .mask = mask, .cover = mask, .inst = @backingInt(inst), .cand = p.cand, .kind = kind });
    }
};

/// An alloc a fill stores into. Its bytes are tracked in up to 64 chunks
/// of `chunk` bytes each.
const FillAlloc = struct {
    alloc: u32,
    size: u64,
    chunk: u64,
    escaped: bool,

    fn bits(lo: u64, hi: u64) u64 {
        if (hi <= lo) return 0;
        const ones: u64 = if (hi - lo == 64) ~@as(u64, 0) else (@as(u64, 1) << @intCast(hi - lo)) - 1;
        return ones << @intCast(lo);
    }

    /// The chunks that lie wholly inside bytes `lo..hi`.
    fn cover(a: FillAlloc, lo: u64, hi_in: u64) u64 {
        const hi = @min(hi_in, a.size);
        if (lo >= hi) return 0;
        const end = if (hi == a.size) std.math.divCeil(u64, a.size, a.chunk) catch unreachable else hi / a.chunk;
        return bits(std.math.divCeil(u64, lo, a.chunk) catch unreachable, end);
    }

    /// The chunks that bytes `lo..hi` touch.
    fn touch(a: FillAlloc, lo: u64, hi_in: u64) u64 {
        const hi = @min(hi_in, a.size);
        if (lo >= hi) return 0;
        return bits(lo / a.chunk, std.math.divCeil(u64, hi, a.chunk) catch unreachable);
    }

    fn all(a: FillAlloc) u64 {
        return a.touch(0, a.size);
    }

    /// The chunks a store of a `ty` at `off` surely writes (`write`), or
    /// that a load of one may read: the bytes of its value, not its
    /// padding. Unknown layouts write nothing and read everything.
    fn typeMask(a: FillAlloc, ip: *const InternPool, ty: InternPool.Index, off: u64, comptime write: bool, budget: *u32) u64 {
        const size = Type.abiSize(ip, ty);
        if (size == 0) return 0;
        const full = if (write) a.cover(off, off + size) else a.touch(off, off + size);
        if (budget.* == 0) return if (write) 0 else full;
        budget.* -= 1;
        switch (Type.class(ip, ty)) {
            .@"struct" => if (!Type.isPacked(ip, ty)) {
                var m: u64 = 0;
                const info = ip.structInfo(ty);
                for (info.field_types, 0..) |ft, i| {
                    if (info.fieldIsComptime(i) or !Type.hasRuntimeBits(ip, ft)) continue;
                    m |= a.typeMask(ip, ft, off + info.field_offsets[i], write, budget);
                }
                return m;
            } else if (write) {
                return a.cover(off, off + (@as(u64, Type.intInfo(ip, ip.structInfo(ty).tag_type).bits) + 7) / 8);
            },
            .tuple => {
                var m: u64 = 0;
                const t = ip.keyPayload(.tuple_type, ty);
                for (t.types, t.values, 0..) |ft, fv, i| {
                    if (fv != .none or !Type.hasRuntimeBits(ip, ft)) continue;
                    m |= a.typeMask(ip, ft, off + Type.tupleOffset(ip, ty, i), write, budget);
                }
                return m;
            },
            else => if (!write) return full,
        }
        // What a store surely writes of the rest.
        return switch (Type.class(ip, ty)) {
            .int, .@"enum", .error_set => a.cover(off, off + (@as(u64, Type.intInfo(ip, ty).bits) + 7) / 8),
            .float => a.cover(off, off + Type.floatBits(ip, ty) / 8),
            .bool, .pointer => full,
            .array => blk: {
                const arr = ip.keyPayload(.array_type, ty);
                if (arr.len > 64) break :blk 0;
                const es = Type.abiSize(ip, arr.child);
                var m: u64 = 0;
                for (0..arr.len) |i| m |= a.typeMask(ip, arr.child, off + i * es, true, budget);
                break :blk m;
            },
            .vector => blk: {
                const v = ip.keyPayload(.vector_type, ty);
                if (v.child == .bool_type) break :blk 0;
                const es = Type.abiSize(ip, v.child);
                if (Type.class(ip, v.child) == .float and Type.floatBits(ip, v.child) != es * 8) break :blk 0;
                if (Type.class(ip, v.child) == .int and Type.intInfo(ip, v.child).bits != es * 8) break :blk 0;
                break :blk a.cover(off, off + v.len * es);
            },
            .optional => blk: {
                const child = Type.childType(ip, ty);
                if (Type.optionalReprIsPayload(ip, child)) break :blk a.typeMask(ip, child, off, true, budget);
                const flag = Type.optionalFlagOffset(ip, ty);
                break :blk a.typeMask(ip, child, off, true, budget) | a.cover(off + flag, off + flag + 1);
            },
            .error_union => blk: {
                const l = Type.errorUnionLayout(ip, ty);
                const payload = ip.keyPayload(.error_union_type, ty).payload_type;
                break :blk a.cover(off + l.err_offset, off + l.err_offset + 2) | a.typeMask(ip, payload, off + l.payload_offset, true, budget);
            },
            else => 0,
        };
    }
};

/// A pointer into candidate alloc `cand`, `off` bytes in (`unknown` when
/// not constant).
const FillPtr = packed struct(u64) {
    cand: u8,
    /// Its index in `Fills.family`.
    slot: u24 = 0,
    off: u32,

    const unknown = std.math.maxInt(u32);
    const none: FillPtr = .{ .cand = 0xff, .off = 0 };

    fn plus(p: FillPtr, n: ?u64) FillPtr {
        const k = n orelse return .{ .cand = p.cand, .off = unknown };
        if (p.off == unknown or k >= unknown - p.off) return .{ .cand = p.cand, .off = unknown };
        return .{ .cand = p.cand, .off = @intCast(p.off + k) };
    }
};

/// A read of the chunks `mask`, a write of them, or a fill of bytes that
/// touch `mask` and wholly write `cover`.
const FillEvent = struct {
    mask: u64,
    cover: u64,
    inst: u32,
    cand: u8,
    kind: Kind,

    const Kind = enum(u8) { read, write, fill };
};

/// An address: alloc `root`, plus `off` bytes, plus each term's index
/// times its stride (innermost first).
const FillAddr = struct {
    root: u32,
    off: u64,
    terms: [3]Index = undefined,
    n: u8 = 0,

    const Index = struct { idx: Inst.Ref, stride: u64 };

    fn of(ir: *const Ir, ip: *const InternPool, ptr: Inst.Ref) ?FillAddr {
        const tags = ir.instructions.items(.tag);
        const datas = ir.instructions.items(.data);
        var a: FillAddr = .{ .root = undefined, .off = 0 };
        var r = ptr;
        while (true) {
            const i = @backingInt(r.toIndex() orelse return null);
            switch (tags[i]) {
                .alloc => {
                    a.root = i;
                    return a;
                },
                .ptr_elem_ptr => {
                    const bin = ir.extraData(Ir.Bin, datas[i].ty_pl.payload).data;
                    const stride = Type.abiSize(ip, Type.ptrInfo(ip, datas[i].ty_pl.ty).child);
                    if (bin.rhs.toInterned()) |k| {
                        a.off = std.math.add(u64, a.off, std.math.mul(u64, ip.intValue(u64, k) orelse return null, stride) catch return null) catch return null;
                    } else {
                        if (a.n == a.terms.len) return null;
                        a.terms[a.n] = .{ .idx = bin.rhs, .stride = stride };
                        a.n += 1;
                    }
                    r = bin.lhs;
                },
                .struct_field_ptr => {
                    const sf = ir.extraData(Ir.StructField, datas[i].ty_pl.payload).data;
                    const container = Type.ptrInfo(ip, ir.typeOf(sf.operand, ip)).child;
                    switch (ip.keyTag(container)) {
                        .struct_type, .tuple_type => {},
                        else => return null,
                    }
                    if (Type.isPacked(ip, container)) return null;
                    a.off = std.math.add(u64, a.off, Type.fieldOffset(ip, container, sf.index)) catch return null;
                    r = sf.operand;
                },
                .bitcast => {
                    if (ip.keyTag(datas[i].ty_op.ty) != .ptr_type or Type.isSlice(ip, datas[i].ty_op.ty)) return null;
                    r = datas[i].ty_op.operand;
                },
                else => return null,
            }
        }
    }
};

/// Bytes `lo..hi` of `addr` (and its terms, which outer loops index).
const FillSpan = struct { addr: FillAddr, lo: u64, hi: u64 };

/// Whether a store of a `ty` writes all of its bytes: it has no padding.
fn denseType(ip: *const InternPool, ty: InternPool.Index) bool {
    const size = Type.abiSize(ip, ty);
    return switch (Type.class(ip, ty)) {
        .int, .@"enum", .error_set => @as(u64, Type.intInfo(ip, ty).bits) == size * 8,
        .float => @as(u64, Type.floatBits(ip, ty)) == size * 8,
        .bool, .pointer => true,
        .array => denseType(ip, ip.keyPayload(.array_type, ty).child) and ip.keyPayload(.array_type, ty).sentinel == .none,
        .vector => blk: {
            const v = ip.keyPayload(.vector_type, ty);
            break :blk v.child != .bool_type and denseType(ip, v.child) and v.len * Type.abiSize(ip, v.child) == size;
        },
        else => false,
    };
}

/// What `block` `x` surely writes when control leaves it normally, if it
/// is a `for` loop over a counter that writes one element per iteration:
///
///     store(c, lo)                    // `init`
///     x = block { loop {
///         h = load(c)
///         block { cond_br(cmp_lt(h, hi), { ...; W; ... }, { br x }) }
///         store(c, add_wrap(h, 1))
///         repeat
///     } }
///
/// where counter `c` has no other use, nothing before `W` in the body
/// leaves it but by returning or not returning, `W` writes element `h` of
/// an alloc wholly (a store of a type without padding, or an inner such
/// loop over its bytes), and only the exit branch goes to `x`. Every
/// iteration that reaches the increment passed `W`, so leaving through
/// `x` follows the iterations of `lo` through `hi - 1`.
fn loopWrites(ir: *const Ir, ip: *const InternPool, uses: []const u32, x: Inst.Index, init: Inst.Index, depth: u32) ?FillSpan {
    if (depth > 3) return null;
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    const Body = struct {
        insts: []const Inst.Index,
        i: usize = 0,
        const Self = @This();
        fn next(b: *Self, t: []const Inst.Tag) ?Inst.Index {
            while (b.i < b.insts.len) {
                const inst = b.insts[b.i];
                b.i += 1;
                if (t[@backingInt(inst)] != .dbg_stmt) return inst;
            }
            return null;
        }
        fn of(irr: *const Ir, inst: Inst.Index) Self {
            const e = irr.extraData(Ir.Block, irr.instructions.items(.data)[@backingInt(inst)].ty_pl.payload);
            return .{ .insts = irr.bodySlice(e.end, e.data.body_len) };
        }
    };
    var xb: Body = .of(ir, x);
    const l = xb.next(tags) orelse return null;
    if (tags[@backingInt(l)] != .loop or xb.next(tags) != null) return null;
    var lb: Body = .of(ir, l);
    const h = lb.next(tags) orelse return null;
    if (tags[@backingInt(h)] != .load) return null;
    const c = datas[@backingInt(h)].ty_op.operand.toIndex() orelse return null;
    if (tags[@backingInt(c)] != .alloc or uses[@backingInt(c)] != 3) return null;
    const y = lb.next(tags) orelse return null;
    const inc = lb.next(tags) orelse return null;
    const st = lb.next(tags) orelse return null;
    const rep = lb.next(tags) orelse return null;
    if (tags[@backingInt(y)] != .block or tags[@backingInt(inc)] != .add_wrap or tags[@backingInt(st)] != .store or tags[@backingInt(rep)] != .repeat) return null;
    if (datas[@backingInt(inc)].bin_op.lhs != h.toRef() or datas[@backingInt(inc)].bin_op.rhs.toInterned() == null) return null;
    if (ip.intValue(u64, datas[@backingInt(inc)].bin_op.rhs.toInterned().?) != 1) return null;
    if (datas[@backingInt(st)].bin_op.lhs != c.toRef() or datas[@backingInt(st)].bin_op.rhs != inc.toRef()) return null;
    if (tags[@backingInt(init)] != .store or datas[@backingInt(init)].bin_op.lhs != c.toRef()) return null;
    const lo = ip.intValue(u64, datas[@backingInt(init)].bin_op.rhs.toInterned() orelse return null) orelse return null;

    var yb: Body = .of(ir, y);
    const cmp = yb.next(tags) orelse return null;
    const cb = yb.next(tags) orelse return null;
    if (tags[@backingInt(cmp)] != .cmp_lt or tags[@backingInt(cb)] != .cond_br or yb.next(tags) != null) return null;
    if (datas[@backingInt(cmp)].bin_op.lhs != h.toRef() or datas[@backingInt(cb)].pl_op.operand != cmp.toRef()) return null;
    const hi = ip.intValue(u64, datas[@backingInt(cmp)].bin_op.rhs.toInterned() orelse return null) orelse return null;
    if (lo >= hi) return null;
    const cx = ir.extraData(Ir.CondBr, datas[@backingInt(cb)].pl_op.payload);
    const then_body = ir.bodySlice(cx.end, cx.data.then_body_len);
    var eb: Body = .{ .insts = ir.bodySlice(cx.end + then_body.len, cx.data.else_body_len) };
    const exit = eb.next(tags) orelse return null;
    if (tags[@backingInt(exit)] != .br or datas[@backingInt(exit)].br.block_inst != x or eb.next(tags) != null) return null;
    if (brsTo(ir, then_body, x)) return null;

    // `W`, and what one iteration writes: `span` of the address with
    // term `h` at 0.
    var prev: ?Inst.Index = null;
    const w: FillSpan = for (then_body) |t| {
        const ti = @backingInt(t);
        switch (tags[ti]) {
            .dbg_stmt => continue,
            .store => if (FillAddr.of(ir, ip, datas[ti].bin_op.lhs)) |a| {
                const rhs = datas[ti].bin_op.rhs;
                const ty = ir.typeOf(rhs, ip);
                const undef = if (rhs.toInterned()) |v| ip.keyTag(v) == .undef else false;
                if (!undef and a.n != 0 and a.terms[0].idx == h.toRef() and denseType(ip, ty))
                    break .{ .addr = a, .lo = a.off, .hi = a.off + Type.abiSize(ip, ty) };
            },
            .block => if (prev) |p| if (loopWrites(ir, ip, uses, t, p, depth + 1)) |inner| {
                if (inner.addr.n != 0 and inner.addr.terms[0].idx == h.toRef()) break inner;
            },
            else => {},
        }
        if (!staysInside(ir, t)) return null;
        prev = t;
    } else return null;
    const stride = w.addr.terms[0].stride;
    if (w.hi - w.lo < stride) return null;
    var addr = w.addr;
    @memmove(addr.terms[0 .. addr.n - 1], addr.terms[1..addr.n]);
    addr.n -= 1;
    const first = std.math.mul(u64, lo, stride) catch return null;
    const last = std.math.mul(u64, hi - 1, stride) catch return null;
    return .{ .addr = addr, .lo = std.math.add(u64, w.lo, first) catch return null, .hi = std.math.add(u64, w.hi, last) catch return null };
}

/// Whether every `br` and `repeat` in the bodies `inst` holds goes to a
/// block or loop among them: control leaves `inst` only by finishing it,
/// by returning, or by not returning.
fn staysInside(ir: *const Ir, inst: Inst.Index) bool {
    var stack: [16]Inst.Index = undefined;
    return switch (ir.instructions.items(.tag)[@backingInt(inst)]) {
        .br, .repeat => false,
        .block, .loop, .cond_br, .switch_br => scanInside(ir, inst, &stack, 0),
        else => true,
    };
}

fn scanInside(ir: *const Ir, inst: Inst.Index, stack: *[16]Inst.Index, depth: usize) bool {
    var d = depth;
    switch (ir.instructions.items(.tag)[@backingInt(inst)]) {
        .block, .loop => {
            if (d == stack.len) return false;
            stack[d] = inst;
            d += 1;
        },
        else => {},
    }
    var ok = true;
    forEachBody(ir, inst, struct {
        stack: *[16]Inst.Index,
        d: usize,
        ok: *bool,
        const Self = @This();
        fn visit(c: Self, irr: *const Ir, body: []const Inst.Index) void {
            const datas = irr.instructions.items(.data);
            for (body) |b| {
                const target = switch (irr.instructions.items(.tag)[@backingInt(b)]) {
                    .br => datas[@backingInt(b)].br.block_inst,
                    .repeat => datas[@backingInt(b)].repeat.loop_inst,
                    .block, .loop, .cond_br, .switch_br => {
                        if (!scanInside(irr, b, c.stack, c.d)) c.ok.* = false;
                        continue;
                    },
                    else => continue,
                };
                if (std.mem.findScalar(Inst.Index, c.stack[0..c.d], target) == null) c.ok.* = false;
            }
        }
    }{ .stack = stack, .d = d, .ok = &ok });
    return ok;
}

/// Whether a `br` in `body` (or the bodies it holds) goes to block `x`.
fn brsTo(ir: *const Ir, body: []const Inst.Index, x: Inst.Index) bool {
    const datas = ir.instructions.items(.data);
    for (body) |b| switch (ir.instructions.items(.tag)[@backingInt(b)]) {
        .br => if (datas[@backingInt(b)].br.block_inst == x) return true,
        .block, .loop, .cond_br, .switch_br => {
            var found = false;
            forEachBody(ir, b, struct {
                x: Inst.Index,
                found: *bool,
                const Self = @This();
                fn visit(c: Self, irr: *const Ir, inner: []const Inst.Index) void {
                    if (brsTo(irr, inner, c.x)) c.found.* = true;
                }
            }{ .x = x, .found = &found });
            if (found) return true;
        },
        else => {},
    };
    return false;
}

/// Calls `ctx.visit(ir, body)` for each body instruction `inst` holds.
fn forEachBody(ir: *const Ir, inst: Inst.Index, ctx: anytype) void {
    const data = ir.instructions.items(.data)[@backingInt(inst)];
    switch (ir.instructions.items(.tag)[@backingInt(inst)]) {
        .block, .loop => {
            const extra = ir.extraData(Ir.Block, data.ty_pl.payload);
            ctx.visit(ir, ir.bodySlice(extra.end, extra.data.body_len));
        },
        .cond_br => {
            const extra = ir.extraData(Ir.CondBr, data.pl_op.payload);
            ctx.visit(ir, ir.bodySlice(extra.end, extra.data.then_body_len));
            ctx.visit(ir, ir.bodySlice(extra.end + extra.data.then_body_len, extra.data.else_body_len));
        },
        .switch_br => {
            var it = ir.switchCases(data.pl_op.payload);
            while (it.next()) |c| ctx.visit(ir, c.body);
            ctx.visit(ir, it.elseBody());
        },
        else => {},
    }
}

/// The alloc a fill's pointer points into, through field and element
/// pointers and pointer casts, if the pointer is not volatile.
fn fillBase(ir: *const Ir, ip: *const InternPool, ptr: Inst.Ref) ?u32 {
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    if (Type.ptrInfo(ip, ir.typeOf(ptr, ip)).flags.is_volatile) return null;
    var r = ptr;
    while (true) {
        const i = @backingInt(r.toIndex() orelse return null);
        r = switch (tags[i]) {
            .alloc => return if (datas[i].ty == .none) null else i,
            .struct_field_ptr => ir.extraData(Ir.StructField, datas[i].ty_pl.payload).data.operand,
            .ptr_elem_ptr, .ptr_add => ir.extraData(Ir.Bin, datas[i].ty_pl.payload).data.lhs,
            .bitcast => datas[i].ty_op.operand,
            else => return null,
        };
    }
}

/// Fill elimination: a store of `undefined` (the 0xaa fill, upstream's
/// Debug aid) into a local whose address only its loads, its stores, and
/// the field and element pointers of these see is `dead` when, on every
/// path from it, each byte it fills is written again before anything
/// reads it (or nothing reads it before the function returns or ends in a
/// panic, which reads no local). Then nothing can observe the fill. A
/// backward dataflow over the blocks, per alloc, of the bytes written
/// before they are read, from the end of each path; loops take sweeps to
/// the greatest fixpoint, so a path through a loop that does not touch
/// the alloc keeps what holds after it. Bytes are tracked in up to 64
/// chunks; a store covers the chunks it writes wholly, a load kills those
/// it touches. A load reads its value's bytes, not its padding, which
/// holds no value in Zig. Removing one dead fill keeps the others dead:
/// the bytes it fills are written again before any read on every path.
fn deadFills(f: *Ssa, gpa: Allocator, ir: *const Ir, ip: *const InternPool) Allocator.Error!void {
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    const insts = f.values.items(.inst);
    const s = &f.fills;
    s.allocs.clearRetainingCapacity();
    for (insts) |inst| {
        const i = @backingInt(inst);
        if (tags[i] != .store) continue;
        const bin = datas[i].bin_op;
        const v = bin.rhs.toInterned() orelse continue;
        if (ip.keyTag(v) != .undef) continue;
        const base = fillBase(ir, ip, bin.lhs) orelse continue;
        if (for (s.allocs.items) |c| {
            if (c.alloc == base) break true;
        } else false) continue;
        const size = Type.abiSize(ip, Type.ptrInfo(ip, datas[base].ty).child);
        if (size == 0) continue;
        try s.allocs.append(gpa, .{ .alloc = base, .size = size, .chunk = std.math.divCeil(u64, size, 64) catch unreachable, .escaped = false });
        if (s.allocs.items.len == max_fill_allocs) break;
    }
    if (s.allocs.items.len == 0) return;

    // The candidates' accesses, in layout order: definitions come before
    // their uses there.
    if (s.ptrs.items.len < ir.instructions.len) {
        const old = s.ptrs.items.len;
        try s.ptrs.resize(gpa, ir.instructions.len);
        @memset(s.ptrs.items[old..], FillPtr.none);
    }
    s.family.clearRetainingCapacity();
    s.seen.clearRetainingCapacity();
    defer for (s.family.items) |i| {
        s.ptrs.items[i] = FillPtr.none;
    };
    for (s.allocs.items, 0..) |c, k| try s.derive(gpa, c.alloc, .{ .cand = @intCast(k), .off = 0 });
    s.events.clearRetainingCapacity();
    s.pending.clearRetainingCapacity();
    // Every block is in the layout, which sets its span.
    try s.spans.resize(gpa, f.blocks.items.len);
    const uses = f.live.items(.uses);
    for (f.layout.items) |block| {
        const b = f.blocks.items[@backingInt(block)];
        const first: u32 = @intCast(s.events.items.len);
        for (s.pending.items) |pe| {
            if (pe.block == @backingInt(block)) try s.events.append(gpa, pe.event);
        }
        var prev: ?Inst.Index = null;
        for (insts[b.start..][0..b.len]) |inst| {
            const i = @backingInt(inst);
            const data = datas[i];
            defer if (tags[i] != .dbg_stmt) {
                prev = inst;
            };
            switch (tags[i]) {
                .block => if (prev) |p| if (loopWrites(ir, ip, uses, inst, p, 0)) |span| {
                    if (span.addr.n != 0) continue;
                    // Not a use: the loop's own stores are counted.
                    const ptr = s.ptrs.items[span.addr.root];
                    if (ptr.cand == FillPtr.none.cand or ptr.off == FillPtr.unknown) continue;
                    const a = s.allocs.items[ptr.cand];
                    const mask = a.cover(std.math.add(u64, ptr.off, span.lo) catch continue, std.math.add(u64, ptr.off, span.hi) catch continue);
                    if (mask == 0) continue;
                    try s.pending.append(gpa, .{ .block = @backingInt(f.targets.items[i]), .event = .{ .mask = mask, .cover = mask, .inst = i, .cand = ptr.cand, .kind = .write } });
                },
                .struct_field_ptr => {
                    const sf = ir.extraData(Ir.StructField, data.ty_pl.payload).data;
                    const p = s.ptrOf(sf.operand) orelse continue;
                    const container = Type.ptrInfo(ip, ir.typeOf(sf.operand, ip)).child;
                    try s.derive(gpa, i, switch (ip.keyTag(container)) {
                        .struct_type, .union_type, .tuple_type => p.plus(Type.fieldOffset(ip, container, sf.index)),
                        else => p.plus(null),
                    });
                },
                .ptr_elem_ptr, .ptr_add => {
                    const bin = ir.extraData(Ir.Bin, data.ty_pl.payload).data;
                    const p = s.ptrOf(bin.lhs) orelse continue;
                    const es = Type.abiSize(ip, Type.ptrInfo(ip, data.ty_pl.ty).child);
                    const idx = if (bin.rhs.toInterned()) |k| ip.intValue(u64, k) else null;
                    try s.derive(gpa, i, p.plus(if (idx) |n| std.math.mul(u64, n, es) catch null else null));
                },
                .bitcast => {
                    // A cast to another kind of value is not followed: it
                    // escapes.
                    if (ip.keyTag(data.ty_op.ty) != .ptr_type or Type.isSlice(ip, data.ty_op.ty)) continue;
                    const p = s.ptrOf(data.ty_op.operand) orelse continue;
                    try s.derive(gpa, i, p);
                },
                .load => {
                    const ptr = data.ty_op.operand;
                    const p = s.ptrOf(ptr) orelse continue;
                    const a = s.allocs.items[p.cand];
                    const info = Type.ptrInfo(ip, ir.typeOf(ptr, ip));
                    var budget: u32 = 256;
                    const mask = if (p.off == FillPtr.unknown or info.packed_offset.host_size != 0 or info.flags.vector_index != 0)
                        a.all()
                    else
                        a.typeMask(ip, ir.typeOfIndex(inst, ip), p.off, false, &budget);
                    try s.add(gpa, p, .read, mask, inst);
                },
                .store => {
                    const bin = data.bin_op;
                    const p = s.ptrOf(bin.lhs) orelse continue;
                    const a = s.allocs.items[p.cand];
                    const info = Type.ptrInfo(ip, ir.typeOf(bin.lhs, ip));
                    // A bit pointer's store reads the rest of its host.
                    if (info.packed_offset.host_size != 0 or info.flags.vector_index != 0) {
                        try s.add(gpa, p, .read, a.all(), inst);
                        continue;
                    }
                    if (p.off == FillPtr.unknown) continue;
                    const ty = ir.typeOf(bin.rhs, ip);
                    const undef = if (bin.rhs.toInterned()) |v| ip.keyTag(v) == .undef else false;
                    const size = Type.abiSize(ip, ty);
                    if (undef and !info.flags.is_volatile and size != 0) {
                        try s.events.append(gpa, .{ .mask = a.touch(p.off, p.off + size), .cover = a.cover(p.off, p.off + size), .inst = i, .cand = p.cand, .kind = .fill });
                    } else {
                        var budget: u32 = 256;
                        try s.add(gpa, p, .write, a.typeMask(ip, ty, p.off, true, &budget), inst);
                    }
                },
                .vector_store_elem => {
                    const bin = ir.extraData(Ir.Bin, data.pl_op.payload).data;
                    const p = s.ptrOf(data.pl_op.operand) orelse continue;
                    // Bools are bits; another element's store leaves the
                    // other elements as they were.
                    const ety = ir.typeOf(bin.rhs, ip);
                    if (ety == .bool_type or p.off == FillPtr.unknown) continue;
                    const es = Type.abiSize(ip, ety);
                    const idx = ip.intValue(u64, bin.lhs.toInterned() orelse continue) orelse continue;
                    const q = p.plus(std.math.mul(u64, idx, es) catch continue);
                    if (q.off == FillPtr.unknown) continue;
                    var budget: u32 = 256;
                    try s.add(gpa, q, .write, s.allocs.items[p.cand].typeMask(ip, ety, q.off, true, &budget), inst);
                },
                else => {},
            }
        }
        s.spans.items[@backingInt(block)] = .{ first, @intCast(s.events.items.len) };
    }
    // Any use of a pointer not followed above (a call's argument, a
    // stored value, a terminator's operand) lets its alloc escape.
    for (s.family.items, s.seen.items) |i, k| {
        if (k != uses[i]) s.allocs.items[s.ptrs.items[i].cand].escaped = true;
    }
    // The dataflow runs for the candidates left with a fill, numbered
    // from 0.
    var remap: [max_fill_allocs]u8 = @splat(0xff);
    var n: u8 = 0;
    for (s.events.items) |e| {
        if (e.kind == .fill and !s.allocs.items[e.cand].escaped and remap[e.cand] == 0xff) {
            remap[e.cand] = n;
            n += 1;
        }
    }
    if (n == 0) return;

    try s.ok.resize(gpa, f.blocks.items.len * n);
    @memset(s.ok.items, ~@as(u64, 0));
    var sweeps: u32 = 0;
    while (true) : (sweeps += 1) {
        if (sweeps == max_fill_sweeps) return;
        var changed = false;
        var li = f.layout.items.len;
        while (li > 0) {
            li -= 1;
            const block = @backingInt(f.layout.items[li]);
            var cur: [max_fill_allocs]u64 = undefined;
            f.fillsOut(ir, block, n, &cur);
            const span = s.spans.items[block];
            var k = span[1];
            while (k > span[0]) {
                k -= 1;
                const e = s.events.items[k];
                const c = remap[e.cand];
                if (c == 0xff) continue;
                if (e.kind == .read) cur[c] &= ~e.mask else cur[c] |= e.cover;
            }
            for (s.ok.items[block * n ..][0..n], cur[0..n]) |*in, c| {
                if (in.* != c) changed = true;
                in.* = c;
            }
        }
        if (!changed) break;
    }

    const live = f.live.slice();
    const fate = live.items(.fate);
    const reg = live.items(.reg);
    for (f.layout.items) |blk| {
        const block = @backingInt(blk);
        var cur: [max_fill_allocs]u64 = undefined;
        f.fillsOut(ir, block, n, &cur);
        const span = s.spans.items[block];
        var k = span[1];
        while (k > span[0]) {
            k -= 1;
            const e = s.events.items[k];
            const c = remap[e.cand];
            if (c == 0xff) continue;
            switch (e.kind) {
                .read => cur[c] &= ~e.mask,
                .write => cur[c] |= e.cover,
                .fill => {
                    if (e.mask & ~cur[c] == 0) {
                        fate[e.inst] = .dead;
                        reg[e.inst] = no_reg;
                        if (datas[e.inst].bin_op.lhs.toIndex()) |p| uses[@backingInt(p)] -= 1;
                    }
                    cur[c] |= e.cover;
                },
            }
        }
    }
}

/// The chunks every path from the end of `block` writes before reading
/// them, per candidate: what holds at the start of all its successors,
/// everything at an end of the function.
fn fillsOut(f: *const Ssa, ir: *const Ir, block: u32, n: usize, out: *[max_fill_allocs]u64) void {
    const ok = f.fills.ok.items;
    for (out[0..n]) |*o| o.* = ~@as(u64, 0);
    const term = f.blocks.items[block].term;
    const meet = struct {
        fn call(o: *[max_fill_allocs]u64, in: []const u64) void {
            for (o[0..in.len], in) |*x, y| x.* &= y;
        }
    }.call;
    switch (term.tag) {
        .jump, .fallthrough => meet(out, ok[term.succ[0] * n ..][0..n]),
        .branch => for (term.succ) |succ| meet(out, ok[succ * n ..][0..n]),
        .switch_br => {
            const cases = ir.extraData(Ir.SwitchBr, ir.instructions.items(.data)[@backingInt(term.inst)].pl_op.payload).data.cases_len;
            for (f.switchCases(term, cases)) |c| meet(out, ok[@backingInt(c) * n ..][0..n]);
            meet(out, ok[term.succ[1] * n ..][0..n]);
        },
        .ret, .unreach, .noreturn => {},
    }
}

/// For `inst`, an operation on unsigned integers of at most 64 bits: how
/// many low bits its result may have before the lowering normalizes it to
/// its type. The normalization changes nothing when this is at most the
/// type's width.
pub fn rawBits(f: *const Ssa, ir: *const Ir, ip: *const InternPool, inst: Inst.Index) u8 {
    return f.rawRec(ir, ip, inst, 6);
}

/// How many low bits of the register holding unsigned integer `r` may be
/// set, at most 64: the backends hold an integer extended to 64 bits and
/// normalize one after an operation that may set bits above its type
/// (`rawBits`), so a normalization `rawBits` shows to change nothing can
/// be left out. A load of memory may find any bits in the bytes it reads
/// (a `u3` written through a `@ptrCast` pointer), so it is bounded by its
/// width, not its type.
fn heldRec(f: *const Ssa, ir: *const Ir, ip: *const InternPool, r: Inst.Ref, depth: u8) u8 {
    if (r.toInterned()) |v| {
        if (ip.keyTag(v) != .int) return 64;
        const k = ip.intValue(u64, v) orelse return 64;
        return @intCast(64 - @clz(k));
    }
    const inst = r.toIndex().?;
    const i = @backingInt(inst);
    switch (ir.instructions.items(.tag)[i]) {
        .bit_and, .bit_or, .xor, .load, .struct_field_val, .int_from_bool, .intcast, .trunc, .add_wrap, .sub_wrap, .mul_wrap, .shl, .shr, .not => {},
        else => return 64,
    }
    const ty = ir.typeOfIndex(inst, ip);
    if (!Type.isInt(ip, ty)) return 64;
    const info = Type.intInfo(ip, ty);
    if (info.signedness == .signed or info.bits > 64) return 64;
    const bits: u8 = @intCast(info.bits);
    const raw_bits = f.rawRec(ir, ip, inst, depth);
    return switch (ir.instructions.items(.tag)[i]) {
        // Not normalized after: their result is the raw one.
        .bit_and, .bit_or, .xor, .load, .struct_field_val, .int_from_bool => raw_bits,
        // A widening cast keeps its operand's register; a narrowing one
        // normalizes unless that changes nothing.
        .intcast, .trunc => blk: {
            const src_ty = ir.typeOf(ir.instructions.items(.data)[i].ty_op.operand, ip);
            if (Type.isInt(ip, src_ty)) {
                const src = Type.intInfo(ip, src_ty);
                if (src.signedness == .unsigned and src.bits <= bits) break :blk raw_bits;
            }
            break :blk @min(raw_bits, bits);
        },
        .add_wrap, .sub_wrap, .mul_wrap, .shl, .shr, .not => @min(raw_bits, bits),
        else => 64,
    };
}

fn rawRec(f: *const Ssa, ir: *const Ir, ip: *const InternPool, inst: Inst.Index, depth: u8) u8 {
    if (depth == 0) return 64;
    const i = @backingInt(inst);
    const data = ir.instructions.items(.data)[i];
    const ty = ir.typeOfIndex(inst, ip);
    if (!Type.isInt(ip, ty)) return 64;
    const info = Type.intInfo(ip, ty);
    if (info.signedness == .signed or info.bits > 64) return 64;
    const bits: u8 = @intCast(info.bits);
    const d = depth - 1;
    return switch (ir.instructions.items(.tag)[i]) {
        .load => @intCast(@min(64, 8 * Type.abiSize(ip, ty))),
        .int_from_bool => 1,
        .bit_and => @min(f.heldRec(ir, ip, data.bin_op.lhs, d), f.heldRec(ir, ip, data.bin_op.rhs, d)),
        .bit_or, .xor => @max(f.heldRec(ir, ip, data.bin_op.lhs, d), f.heldRec(ir, ip, data.bin_op.rhs, d)),
        // An unsigned shift right never sets a bit above its operand's.
        .shr => blk: {
            const a = f.heldRec(ir, ip, data.bin_op.lhs, d);
            const k = constShift(ip, data.bin_op.rhs) orelse break :blk a;
            break :blk a -| k;
        },
        .shl => blk: {
            const k = constShift(ip, data.bin_op.rhs) orelse break :blk 64;
            break :blk @intCast(@min(64, @as(u32, f.heldRec(ir, ip, data.bin_op.lhs, d)) + k));
        },
        .add_wrap => @min(64, @max(f.heldRec(ir, ip, data.bin_op.lhs, d), f.heldRec(ir, ip, data.bin_op.rhs, d)) + 1),
        .mul_wrap => @intCast(@min(64, @as(u32, f.heldRec(ir, ip, data.bin_op.lhs, d)) + f.heldRec(ir, ip, data.bin_op.rhs, d))),
        .intcast, .trunc => blk: {
            const src = data.ty_op.operand;
            const src_ty = ir.typeOf(src, ip);
            if (!Type.isInt(ip, src_ty) or Type.intInfo(ip, src_ty).signedness == .signed) break :blk 64;
            const h = f.heldRec(ir, ip, src, d);
            // Past its check, a narrowing cast's operand is at most the
            // type's maximum, which the check compared it with as held,
            // when its register holds no bits above its type.
            if (h > bits and h <= Type.intInfo(ip, src_ty).bits) if (f.checked_casts.get(i)) |c| {
                const cmp = ir.instructions.items(.data)[@backingInt(c.toIndex().?)].bin_op;
                const k = if (cmp.rhs.toInterned()) |v| (if (ip.keyTag(v) == .int) ip.intValue(u64, v) else null) else null;
                if (k) |max| {
                    const lim = if (ir.instructions.items(.tag)[@backingInt(c.toIndex().?)] == .cmp_lt) max -| 1 else max;
                    const top: u8 = @intCast(64 - @clz(lim));
                    if (top <= bits) break :blk top;
                }
            };
            break :blk h;
        },
        // An overflow bit is 0 or 1.
        .struct_field_val => blk: {
            const sf = ir.extraData(Ir.StructField, data.ty_pl.payload).data;
            const op = sf.operand.toIndex() orelse break :blk 64;
            break :blk switch (ir.instructions.items(.tag)[@backingInt(op)]) {
                .add_with_overflow, .sub_with_overflow, .mul_with_overflow => if (sf.index == 1) 1 else bits,
                else => 64,
            };
        },
        .sub_wrap, .not => 64,
        else => 64,
    };
}

/// Whether the register holding bool `r` is surely 0 or 1. Any other bool
/// may come from memory, where an undefined one is any byte (0xaa): its
/// integer must be masked, since `prove` drops the check of an index that
/// is one.
pub fn isBit(ir: *const Ir, r: Inst.Ref) bool {
    const inst = r.toIndex() orelse return true;
    return switch (ir.instructions.items(.tag)[@backingInt(inst)]) {
        .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq, .is_non_null, .is_non_err, .cmp_lt_errors_len => true,
        else => false,
    };
}

/// The amount of a shift by a constant.
fn constShift(ip: *const InternPool, r: Inst.Ref) ?u8 {
    const v = r.toInterned() orelse return null;
    if (ip.keyTag(v) != .int) return null;
    const k = ip.intValue(u64, v) orelse return null;
    return if (k < 64) @intCast(k) else null;
}

/// Whether value `inst` may go unemitted when nothing reads it: it reads
/// no volatile memory, writes nothing but its own result, cannot trap, and
/// requests nothing from the linker that its users would not.
pub fn removable(ir: *const Ir, ip: *const InternPool, inst: Inst.Index) bool {
    const data = ir.instructions.items(.data)[@backingInt(inst)];
    return switch (ir.instructions.items(.tag)[@backingInt(inst)]) {
        .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor, .shl, .shr, .not => true,
        // Sema's checks keep integer divisors non-zero and quotients in range.
        .div_trunc, .div_floor, .div_ceil, .rem, .mod => true,
        .add_with_overflow, .sub_with_overflow, .mul_with_overflow => true,
        .add_float, .sub_float, .mul_float, .div_float, .min_float, .max_float, .neg_float, .abs_float, .min_int, .max_int => true,
        .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq => true,
        .intcast, .trunc, .float_cast, .bitcast, .clz, .ctz, .popcount, .byte_swap, .bit_reverse => true,
        .int_from_bool, .int_from_ptr, .ptr_from_int, .ret_addr, .frame_addr, .save_err_return_trace_index => true,
        .struct_field_ptr, .struct_field_val, .ptr_elem_ptr, .slice_elem_ptr, .ptr_add, .slice_ptr, .slice_len, .slice => true,
        .is_non_null, .is_non_err, .cmp_lt_errors_len, .optional_payload, .wrap_optional => true,
        .unwrap_errunion_payload, .unwrap_errunion_err, .wrap_errunion_payload, .wrap_errunion_err => true,
        .aggregate_init, .union_init, .get_union_tag, .array_elem_val => true,
        .cmp_vector, .reduce, .select, .shuffle => true,
        .load => !Type.ptrInfo(ip, ir.typeOf(data.ty_op.operand, ip)).flags.is_volatile,
        else => false,
    };
}

/// For compare `cmp` of overflow bit `bit` with a constant: whether the
/// compare is true when the operation overflowed (`cmp_eq(bit, 1)`,
/// `cmp_neq(bit, 0)`) or not; null for another compare.
pub fn ovfBitCmp(ir: *const Ir, ip: *const InternPool, cmp: Inst.Index, bit: u32) ?bool {
    const tag = ir.instructions.items(.tag)[@backingInt(cmp)];
    if (tag != .cmp_eq and tag != .cmp_neq) return null;
    const bin = ir.instructions.items(.data)[@backingInt(cmp)].bin_op;
    const lhs = bin.lhs.toIndex() orelse return null;
    if (@backingInt(lhs) != bit) return null;
    const rhs = bin.rhs.toInterned() orelse return null;
    // An enum in a struct's second field is compared with a tag.
    if (ip.keyTag(rhs) != .int) return null;
    const v = ip.intValue(u64, rhs) orelse return null;
    return (tag == .cmp_eq) == (v == 1);
}

/// The magic number for unsigned division by constant `d` of every
/// `bits`-bit value, where `d` is not a power of two and at most
/// `2^(bits - 1)` (Granlund and Montgomery, 1994): the smallest `p` from 64
/// with `m = ceil(2^p / d)` and `m * d - 2^p <= 2^(p - bits)` gives
/// `x / d = (x * m) >> p`. An `m` of 65 bits takes the add-and-halve fixup
/// `(t + ((x - t) >> 1)) >> (p - 65)`, `t = (x * (m - 2^64)) >> 64`. Both
/// backends lower division by a constant with it.
pub fn divMagic(d: u64, bits: u16) struct { m: u128, p: u8 } {
    var p: u8 = 64;
    while (true) : (p += 1) {
        const two_p = @as(u128, 1) << @intCast(p);
        const m = (two_p + d - 1) / d;
        if (m * d - two_p <= @as(u128, 1) << @intCast(p - bits)) return .{ .m = m, .p = p };
    }
}

/// Whether a block with this terminator ends the function's execution.
pub fn deadEnd(tag: Term.Tag) bool {
    return switch (tag) {
        .ret, .unreach, .noreturn => true,
        else => false,
    };
}

pub fn valuePos(i: usize) u32 {
    return @intCast(2 * i + 2);
}

fn termSuccs(tag: Term.Tag) usize {
    return switch (tag) {
        .jump, .fallthrough => 1,
        .branch => 2,
        else => 0,
    };
}

pub const Doom = struct {
    /// The first value index of the doomed blocks that reach this one,
    /// which a clobber point must follow to matter to its uses.
    from: u32,
    /// The last layout index of a block this one reaches: its own or a
    /// doomed successor's, since those follow it in the layout.
    reach: u32,
    /// Its clobber points, counted in `clobbers[..][1]`.
    clobbers: u32,
};

/// The clobber points of the doomed blocks that cannot reach the current
/// block of a walk over the layout (`enter`): an error return's call of
/// `returnError` is not on the path from a value to its use on the
/// success path after it. A doomed block cannot reach a block after its
/// `reach` in the layout.
// ast-grep-ignore: public-struct-field-default -- counters: the dead-arm pass starts at zero
pub const DeadArms = struct {
    /// Doomed blocks with clobber points, by `reach`.
    blocks: []Block.Index,
    next: u32 = 0,
    /// A Fenwick tree over block starts of the clobber points in the
    /// blocks entered so far, and their total.
    sums: []u32,
    total: u32 = 0,
    doom: []const Doom,
    func_blocks: []const Block,

    pub fn init(gpa: Allocator, f: *const Ssa) Allocator.Error!DeadArms {
        var n: usize = 0;
        for (f.doom.items) |d| n += @intFromBool(d.clobbers != 0);
        const blocks = try gpa.alloc(Block.Index, n);
        errdefer gpa.free(blocks);
        n = 0;
        for (f.doom.items, 0..) |d, i| if (d.clobbers != 0) {
            blocks[n] = @fromBackingInt(@intCast(i));
            n += 1;
        };
        const sums = try gpa.alloc(u32, if (n == 0) 0 else f.values.len + 1);
        @memset(sums, 0);
        std.sort.pdq(Block.Index, blocks, f.doom.items, struct {
            fn lt(doom: []const Doom, a: Block.Index, b: Block.Index) bool {
                return doom[@backingInt(a)].reach < doom[@backingInt(b)].reach;
            }
        }.lt);
        return .{ .blocks = blocks, .sums = sums, .doom = f.doom.items, .func_blocks = f.blocks.items };
    }

    pub fn deinit(d: *DeadArms, gpa: Allocator) void {
        gpa.free(d.blocks);
        gpa.free(d.sums);
        d.* = undefined;
    }

    /// Moves the walk to the block at layout index `k`, which no block
    /// left so far reaches.
    pub fn enter(d: *DeadArms, k: usize) void {
        while (d.next < d.blocks.len) : (d.next += 1) {
            const block = @backingInt(d.blocks[d.next]);
            if (d.doom[block].reach >= k) break;
            const c = d.doom[block].clobbers;
            d.total += c;
            var i = d.func_blocks[block].start + 1;
            while (i < d.sums.len) : (i += i & -%i) d.sums[i] += c;
        }
    }

    /// Whether a use at position `pos` in the current block crosses a
    /// clobber point in a doomed block after position `lo`, not counting
    /// `own` at `pos`.
    pub fn crossed(d: *const DeadArms, cl: []const [2]u32, lo: u32, pos: u32, own: u32) bool {
        const at = cl[pos][1] - own;
        if (at == cl[lo][1] or lo >= pos) return at != cl[lo][1];
        // The blocks left that start after `lo`, all of whose clobber
        // points lie after it.
        var left = d.total;
        var k = (lo + 1) / 2;
        while (k > 0) : (k -= k & -%k) left -= d.sums[k];
        return at - cl[lo][1] > left;
    }
};

/// The index of the value at position `pos` (`valuePos`).
fn valueIndex(pos: u32) u32 {
    return (pos - 2) / 2;
}

/// Dominators of the blocks, for `plan`'s forwarding of variables.
const Doms = struct {
    /// Per block, its immediate dominator (itself for the entry, `none` if
    /// unreached); per value, its block.
    idom: []u32,
    block_of: []u32,

    const none = std.math.maxInt(u32);

    fn deinit(d: *Doms, gpa: Allocator) void {
        gpa.free(d.idom);
        gpa.free(d.block_of);
        d.* = undefined;
    }

    /// Whether value `a`'s block dominates value `b`'s, which comes after
    /// `a` in the layout.
    fn dominates(d: *const Doms, a: u32, b: u32) bool {
        const ba = d.block_of[a];
        var x = d.block_of[b];
        while (x != ba) {
            if (d.idom[x] == none or d.idom[x] == x) return false;
            x = d.idom[x];
        }
        return true;
    }
};

/// The blocks' dominators, as Cooper, Harvey and Kennedy's iteration
/// over reverse postorder computes them.
fn dominators(f: *const Ssa, gpa: Allocator, ir: *const Ir) Allocator.Error!Doms {
    const nb = f.blocks.items.len;
    const none = Doms.none;
    const block_of = try gpa.alloc(u32, f.values.len);
    errdefer gpa.free(block_of);
    for (f.layout.items) |block| {
        const b = f.blocks.items[@backingInt(block)];
        @memset(block_of[b.start..][0..b.len], @backingInt(block));
    }
    // Successors, then predecessors, each a slice per block of one array.
    var succs: std.ArrayList(u32) = .empty;
    defer succs.deinit(gpa);
    const succ_start = try gpa.alloc(u32, nb + 1);
    defer gpa.free(succ_start);
    for (f.blocks.items, 0..) |b, bi| {
        succ_start[bi] = @intCast(succs.items.len);
        switch (b.term.tag) {
            .jump, .fallthrough => try succs.append(gpa, b.term.succ[0]),
            .branch => try succs.appendSlice(gpa, &b.term.succ),
            .switch_br => {
                const n = ir.extraData(Ir.SwitchBr, ir.instructions.items(.data)[@backingInt(b.term.inst)].pl_op.payload).data.cases_len;
                for (f.switchCases(b.term, n)) |c| try succs.append(gpa, @backingInt(c));
                try succs.append(gpa, b.term.succ[1]);
            },
            .ret, .unreach, .noreturn => {},
        }
    }
    succ_start[nb] = @intCast(succs.items.len);
    const pred_start = try gpa.alloc(u32, nb + 1);
    defer gpa.free(pred_start);
    @memset(pred_start, 0);
    for (succs.items) |t| pred_start[t + 1] += 1;
    for (1..nb + 1) |i| pred_start[i] += pred_start[i - 1];
    const preds = try gpa.alloc(u32, succs.items.len);
    defer gpa.free(preds);
    const fill = try gpa.dupe(u32, pred_start[0..nb]);
    defer gpa.free(fill);
    for (0..nb) |p| for (succs.items[succ_start[p]..succ_start[p + 1]]) |t| {
        preds[fill[t]] = @intCast(p);
        fill[t] += 1;
    };
    // Postorder numbers from a depth-first walk from the entry.
    const po = try gpa.alloc(u32, nb);
    defer gpa.free(po);
    @memset(po, none);
    var order: std.ArrayList(u32) = .empty;
    defer order.deinit(gpa);
    var stack: std.ArrayList([2]u32) = .empty;
    defer stack.deinit(gpa);
    const entry = @backingInt(f.layout.items[0]);
    const seen = try gpa.alloc(bool, nb);
    defer gpa.free(seen);
    @memset(seen, false);
    seen[entry] = true;
    try stack.append(gpa, .{ entry, succ_start[entry] });
    while (stack.items.len > 0) {
        const top = &stack.items[stack.items.len - 1];
        if (top[1] < succ_start[top[0] + 1]) {
            const t = succs.items[top[1]];
            top[1] += 1;
            if (!seen[t]) {
                seen[t] = true;
                try stack.append(gpa, .{ t, succ_start[t] });
            }
        } else {
            po[top[0]] = @intCast(order.items.len);
            try order.append(gpa, top[0]);
            _ = stack.pop();
        }
    }
    const idom = try gpa.alloc(u32, nb);
    @memset(idom, none);
    idom[entry] = entry;
    var changed = true;
    while (changed) {
        changed = false;
        var k = order.items.len;
        while (k > 0) {
            k -= 1;
            const bi = order.items[k];
            if (bi == entry) continue;
            var new: u32 = none;
            for (preds[pred_start[bi]..pred_start[bi + 1]]) |p| {
                if (idom[p] == none) continue;
                if (new == none) {
                    new = p;
                    continue;
                }
                var x = p;
                var y = new;
                while (x != y) {
                    while (po[x] < po[y]) x = idom[x];
                    while (po[y] < po[x]) y = idom[y];
                }
                new = x;
            }
            if (new != none and idom[bi] != new) {
                idom[bi] = new;
                changed = true;
            }
        }
    }
    return .{ .idom = idom, .block_of = block_of };
}

const LiveWalk = struct {
    uses: []u32,
    weight: []u32,
    def: []u32,
    end: []u32,
    born: []u32,
    crosses: []bool,
    clobbers: []const [2]u32,
    arms: *const DeadArms,
    loops: []const Loop,
    /// The innermost loop around the current block, and the position of
    /// the current use.
    loop: u32,
    pos: u32,
    /// In a block that does not continue: the position before its first
    /// value.
    dead_start: ?u32,

    /// A block result is written by its `br`s, the first of which every
    /// path to a read passes after the clobber points before it.
    fn bornAt(w: *const LiveWalk, inst: u32) u32 {
        return if (w.born[inst] == no_tie) w.def[inst] else w.born[inst];
    }

    fn use(w: *LiveWalk, ref: Inst.Ref) void {
        const inst = @backingInt(ref.toIndex() orelse return);
        w.uses[inst] += 1;
        var depth: u32 = 0;
        var q = w.loop;
        while (q != no_loop and depth < 6) : (q = w.loops[q].parent) depth += 1;
        w.weight[inst] +|= @as(u32, 1) << @intCast(3 * depth);
        if (w.dead_start) |start| {
            if (w.arms.crossed(w.clobbers, @max(start, w.bornAt(inst)), w.pos, 0)) w.crosses[inst] = true;
        }
        // Live through the end of every loop around the use that does not
        // contain the definition.
        const d = w.def[inst];
        var end = w.pos;
        var l = w.loop;
        while (l != no_loop and w.loops[l].start > d) : (l = w.loops[l].parent) end = w.loops[l].end;
        w.end[inst] = @max(w.end[inst], end);
    }
};

/// Calls `ctx.use(ref)` for each operand that the values of `block` and
/// its terminator read, with `ctx.pos` the position that reads it.
pub fn blockUses(f: *const Ssa, ir: *const Ir, block: Block.Index, ctx: anytype) void {
    const datas = ir.instructions.items(.data);
    const tags = ir.instructions.items(.tag);
    const b = f.blocks.items[@backingInt(block)];
    const term_pos = 2 * (b.start + b.len) + 1;
    const term_data = datas[@backingInt(b.term.inst)];
    const cond: ?Inst.Index = if (b.term.tag == .branch) branchCond(ir, b.term).toIndex() else null;
    // The condition a `not` negates may be fused into the branch with
    // it (`plan`).
    const negated: ?Inst.Index = if (cond) |c| if (tags[@backingInt(c)] == .not) datas[@backingInt(c)].ty_op.operand.toIndex() else null else null;
    for (f.values.items(.inst)[b.start..][0..b.len], b.start..) |inst, i| {
        ctx.pos = if ((cond != null and cond.? == inst) or (negated != null and negated.? == inst)) term_pos else valuePos(i);
        forEachOperand(ir, inst, ctx);
    }
    ctx.pos = term_pos;
    switch (b.term.tag) {
        .jump => if (tags[@backingInt(b.term.inst)] == .br) ctx.use(term_data.br.operand),
        .branch => ctx.use(branchCond(ir, b.term)),
        .switch_br => ctx.use(term_data.pl_op.operand),
        .ret => ctx.use(term_data.un_op),
        .fallthrough, .noreturn, .unreach => {},
    }
}

/// Calls `ctx.use(ref)` for each operand of the value `inst` (not for a
/// terminator's operands, nor for the bodies a `block` or `loop` holds).
pub fn forEachOperand(ir: *const Ir, inst: Inst.Index, ctx: anytype) void {
    const Read = struct {
        ctx: @TypeOf(ctx),
        const Self = @This();
        pub inline fn use(r: Self, p: *Inst.Ref) void {
            r.ctx.use(p.*);
        }
    };
    forEachOperandPtr(ir, inst, Read{ .ctx = ctx });
}

/// As `forEachOperand`, with `ctx.use(ptr)` given where the operand is
/// stored, so that it can be replaced.
pub fn forEachOperandPtr(ir: *const Ir, inst: Inst.Index, ctx: anytype) void {
    const datas = ir.instructions.items(.data);
    const data = &datas[@backingInt(inst)];
    const extra = @constCast(ir.extra);
    const at = struct {
        fn f(x: []u32, i: usize) *Inst.Ref {
            return @ptrCast(&x[i]);
        }
    }.f;
    switch (ir.instructions.items(.tag)[@backingInt(inst)]) {
        .arg, .alloc, .dbg_stmt, .dbg_inline_begin, .dbg_inline_end, .ret_addr, .frame_addr, .extern_ptr, .extern_pcrel, .extern_tls, .tls_ptr => {},
        .err_return_trace, .save_err_return_trace_index, .breakpoint, .c_va_start, .block, .loop => {},
        .repeat, .unreach, .trap, .comptime_tick, .comptime_quota, .comptime_dep, .comptime_effect => {},
        .br => ctx.use(&data.br.operand),
        .ret, .error_name, .cmp_lt_errors_len, .int_from_bool, .int_from_ptr, .is_non_null, .is_non_err, .set_err_return_trace => ctx.use(&data.un_op),
        .neg_float, .sqrt, .sin, .cos, .tan, .exp, .exp2, .log, .log2, .log10, .abs_float, .floor, .ceil, .round, .trunc_float => ctx.use(&data.un_op),
        .load, .not, .intcast, .trunc, .float_cast, .float_from_int, .int_from_float, .bitcast, .clz, .ctz, .popcount, .byte_swap, .bit_reverse => ctx.use(&data.ty_op.operand),
        .ptr_from_int, .atomic_load, .slice_ptr, .slice_len, .optional_payload, .optional_payload_ptr, .optional_payload_ptr_set, .wrap_optional => ctx.use(&data.ty_op.operand),
        .unwrap_errunion_payload, .unwrap_errunion_err, .unwrap_errunion_payload_ptr, .errunion_payload_ptr_set => ctx.use(&data.ty_op.operand),
        .wrap_errunion_payload, .wrap_errunion_err, .get_union_tag, .tag_name, .c_va_arg, .c_va_copy, .comptime_ref => ctx.use(&data.ty_op.operand),
        .store, .add_wrap, .sub_wrap, .mul_wrap, .add_float, .sub_float, .mul_float, .div_float, .div_trunc, .div_floor, .div_ceil, .rem, .mod => {
            ctx.use(&data.bin_op.lhs);
            ctx.use(&data.bin_op.rhs);
        },
        .min_float, .max_float, .min_int, .max_int, .bit_and, .bit_or, .xor, .shl, .shr, .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq => {
            ctx.use(&data.bin_op.lhs);
            ctx.use(&data.bin_op.rhs);
        },
        .atomic_store, .slice_elem_val, .array_elem_val, .set_union_tag, .memcpy, .memmove, .memset => {
            ctx.use(&data.bin_op.lhs);
            ctx.use(&data.bin_op.rhs);
        },
        .add_with_overflow, .sub_with_overflow, .mul_with_overflow, .ptr_elem_ptr, .slice_elem_ptr, .slice, .ptr_add => {
            ctx.use(at(extra, data.ty_pl.payload));
            ctx.use(at(extra, data.ty_pl.payload + 1));
        },
        .mul_add, .vector_store_elem => {
            ctx.use(&data.pl_op.operand);
            ctx.use(at(extra, data.pl_op.payload));
            ctx.use(at(extra, data.pl_op.payload + 1));
        },
        .cond_br, .switch_br, .comptime_exit => ctx.use(&data.pl_op.operand),
        .struct_field_ptr, .struct_field_val, .union_init => ctx.use(at(extra, data.ty_pl.payload)),
        .atomic_rmw => {
            ctx.use(at(extra, data.ty_pl.payload));
            ctx.use(at(extra, data.ty_pl.payload + 1));
        },
        .cmpxchg, .select => for (0..3) |k| ctx.use(at(extra, data.ty_pl.payload + k)),
        .cmp_vector, .shuffle => {
            ctx.use(at(extra, data.ty_pl.payload));
            ctx.use(at(extra, data.ty_pl.payload + 1));
        },
        .reduce => ctx.use(at(extra, data.ty_pl.payload)),
        .aggregate_init => {
            const x = ir.extraData(Ir.Aggregate, data.ty_pl.payload);
            for (0..x.data.len) |k| ctx.use(at(extra, x.end + k));
        },
        .call => {
            const x = ir.extraData(Ir.Call, data.pl_op.payload);
            ctx.use(&data.pl_op.operand);
            for (0..x.data.args_len) |k| ctx.use(at(extra, x.end + k));
        },
        .assembly => {
            const x = ir.extraData(Ir.Asm, data.ty_pl.payload);
            var i = x.end;
            for (0..x.data.outputs_len + x.data.inputs_len) |_| {
                if (@as(Inst.Ref, @fromBackingInt(ir.extra[i + 2])) != .none) ctx.use(at(extra, i + 2));
                i += 3;
            }
        },
    }
}

/// Linear-scan register allocation (Poletto and Sarkar) over the values
/// `liveness` gave intervals and the architecture marked `want_reg` or
/// `want_pair`, with `n` general-purpose registers (indices 0 to n - 1),
/// and `want_float` and `want_vec`, with `n_float` floating-point ones
/// (the next indices, of which `want_vec` takes those outside
/// `survives`), in order of definition. Only the
/// registers in `survives` may hold a value that crosses a clobber point;
/// a value that crosses none prefers the others. When none is free, the
/// value whose interval ends last among those holding a register it could
/// use is kept in memory for its whole life. A pair gets two free
/// registers or stays in memory; it evicts none, and when it is evicted
/// both its registers are freed. Values stay in
/// their registers through their last use, so a result shares a register
/// only with its tied operand or, for a load of a promoted variable, with
/// the variable (`Live.share`). A free register the value's `hint` names
/// comes before the others. A `want_fold` value takes no register when
/// the value `fold` gives for it has one, which is then never evicted, or
/// is itself folded. A crossing value in `split` may also take a register
/// outside `survives` when none in it is free, which the architecture
/// saves and restores around each clobber point it crosses. Each of
/// `restrictions` keeps a value out of its registers when one of its
/// lowerings lies in the value's interval, at its definition, or at its
/// last use (only the last two for `Restriction.endpoints_only`). Returns
/// the mask of registers used.
pub fn allocate(f: *Ssa, n: u8, n_float: u8, survives: u32, fold: []const u32, split: *const std.bit_set.Dynamic, restrictions: []const Restriction) u32 {
    const total = n + n_float;
    assert(total <= max_regs);
    const gprs: u32 = (@as(u32, 1) << @intCast(n)) - 1;
    const floats: u32 = ((@as(u32, 1) << @intCast(n_float)) - 1) << @intCast(n);
    const s = f.live.slice();
    const reg = s.items(.reg);
    const reg2 = s.items(.reg2);
    const def = s.items(.def);
    const end = s.items(.end);
    const tie = s.items(.tie);
    const crosses = s.items(.crosses);
    const share = s.items(.share);
    const hint = s.items(.hint);
    const weight = s.items(.weight);
    var active: [max_regs]u32 = undefined;
    // Per register: the last end of the loads sharing it with its current
    // holder (`Live.share`), which may not be evicted before then. Loads
    // that share are not in `active`; their holder outlives them.
    var held: [max_regs]u32 = @splat(0);
    // A value whose tied user crosses a clobber point prefers a register
    // that survives it, which the user can then take over. The registers
    // values not yet allocated are hinted to (arguments, all at the
    // start) are `pending`, which the others avoid while they can.
    var pending: u32 = 0;
    {
        const insts = f.values.items(.inst);
        var k = insts.len;
        while (k > 0) {
            k -= 1;
            const x = @backingInt(insts[k]);
            if (!wants(reg[x])) continue;
            pending |= regBit(hint[x][0]) | regBit(hint[x][1]);
            if (!(crosses[x] or hint[x][0] == hint_saved)) continue;
            const t = tie[x];
            if (t == no_tie or end[t] != def[x] or crosses[t] or reg[t] != reg[x] or hint[t][0] != no_reg) continue;
            hint[t][0] = hint_saved;
        }
    }
    var active_len: u8 = 0;
    var free: u32 = gprs | floats;
    var used: u32 = 0;
    const fate = s.items(.fate);
    for (f.values.items(.inst), 0..) |inst_index, idx| {
        // An overflow pair's fields are allocated at the operation, which
        // writes them: in order of definition, so that no register is
        // freed before them that is still read at the operation.
        var order: [2]u32 = .{ @backingInt(inst_index), no_tie };
        if (fate[order[0]] == .pair) order = f.pairs.get(order[0]).? else if (def[order[0]] != valuePos(idx)) continue;
        for (order) |inst| {
            if (inst == no_tie) continue;
            if (reg[inst] == want_fold) {
                const b = fold[inst];
                if (reg[b] < total) {
                    // An evicted value would be in memory for its whole
                    // interval, under the folded value's users too.
                    held[reg[b]] = @max(held[reg[b]], end[b]);
                    reg[inst] = folded;
                    continue;
                }
                reg[inst] = if (reg[b] == folded) folded else want_reg;
                if (reg[inst] == folded) continue;
            }
            if (!wants(reg[inst])) continue;
            var j: u8 = 0;
            while (j < active_len) {
                const a = active[j];
                if (end[a] < def[inst]) {
                    free |= @as(u32, 1) << @intCast(reg[a]);
                    if (reg2[a] != no_reg) free |= @as(u32, 1) << @intCast(reg2[a]);
                    active_len -= 1;
                    active[j] = active[active_len];
                } else j += 1;
            }
            const h = hint[inst];
            pending &= ~(regBit(h[0]) | regBit(h[1]));
            const splits = crosses[inst] and split.isSet(inst);
            var keep_out: u32 = 0;
            for (restrictions) |r| {
                const rc = r.counts;
                const at_ends = rc[def[inst]] != rc[def[inst] - 1] or rc[end[inst]] != rc[end[inst] - 1];
                if (at_ends or (!r.endpoints_only and rc[end[inst]] != rc[def[inst]])) keep_out |= r.regs;
            }
            const class: u32 = switch (reg[inst]) {
                want_float => floats,
                want_vec => floats & ~survives,
                else => gprs,
            };
            const usable: u32 = class & ~keep_out & if (crosses[inst] and !splits) survives else ~@as(u32, 0);
            const v = share[inst];
            if (v != no_tie and reg[v] < total) {
                reg[inst] = reg[v];
                held[reg[v]] = @max(held[reg[v]], end[inst]);
                if (reg2[v] != no_reg) reg2[inst] = reg2[v];
                continue;
            }
            if (reg[inst] == want_pair) {
                // Take over a tied pair's registers, which die here.
                const t = tie[inst];
                if (t != no_tie and end[t] == def[inst] and reg[t] < total and reg2[t] != no_reg and
                    usable >> @intCast(reg[t]) & 1 != 0 and usable >> @intCast(reg2[t]) & 1 != 0 and
                    (share[t] == no_tie or reg[share[t]] != reg[t]))
                {
                    const k = std.mem.findScalar(u32, active[0..active_len], t).?;
                    reg[inst] = reg[t];
                    reg2[inst] = reg2[t];
                    active[k] = inst;
                    continue;
                }
                // Two registers or none; a pair evicts none.
                const avail = free & usable;
                if (@popCount(avail) < 2) {
                    reg[inst] = no_reg;
                    continue;
                }
                const cheap = if (@popCount(avail & ~survives) >= 2 and !crosses[inst]) avail & ~survives else avail;
                const pick = if (@popCount(cheap & ~pending) >= 2) cheap & ~pending else cheap;
                const lo: u8 = if (h[0] < max_regs and avail >> @intCast(h[0]) & 1 != 0) h[0] else @intCast(@ctz(pick & ~regBit(h[1])));
                const rest = avail & ~regBit(lo);
                const hi: u8 = if (h[1] < max_regs and rest >> @intCast(h[1]) & 1 != 0) h[1] else @intCast(@ctz(if (pick & rest != 0) pick & rest else rest));
                const bits = @as(u32, 1) << @intCast(lo) | @as(u32, 1) << @intCast(hi);
                free &= ~bits;
                used |= bits;
                reg[inst] = lo;
                reg2[inst] = hi;
                active[active_len] = inst;
                active_len += 1;
                continue;
            }
            const t = tie[inst];
            // Not a register a load shares, which its variable still holds.
            if (t != no_tie and end[t] == def[inst] and reg[t] < total and usable >> @intCast(reg[t]) & 1 != 0 and
                reg2[t] == no_reg and (share[t] == no_tie or reg[share[t]] != reg[t]))
            {
                // Take over the tied operand's register, which dies here.
                const k = std.mem.findScalar(u32, active[0..active_len], t).?;
                reg[inst] = reg[t];
                active[k] = inst;
                continue;
            }
            if (free & usable != 0) {
                const cheap = if ((h[0] == hint_saved or splits) and free & usable & survives != 0)
                    free & usable & survives
                else if (free & usable & ~survives != 0 and !crosses[inst]) free & usable & ~survives else free & usable;
                const pick = if (cheap & ~pending != 0) cheap & ~pending else if (free & usable & ~pending != 0) free & usable & ~pending else cheap;
                const r: u8 = if (h[0] < max_regs and (free & usable) >> @intCast(h[0]) & 1 != 0) h[0] else @intCast(@ctz(pick));
                free &= ~(@as(u32, 1) << @intCast(r));
                used |= @as(u32, 1) << @intCast(r);
                reg[inst] = r;
                active[active_len] = inst;
                active_len += 1;
                continue;
            }
            // Out of registers: a value used a loop level less often than the
            // others goes to memory, else the one that ends last. A pair that
            // goes frees both its registers.
            var last: ?u8 = null;
            for (active[0..active_len], 0..) |a, k| {
                if (usable & (regBit(reg[a]) | regBit(reg2[a])) == 0 or held[reg[a]] >= def[inst] or hint[a][1] == hint_pinned) continue;
                if (last == null or spillsBefore(weight, end, a, active[last.?])) last = @intCast(k);
            }
            const victim = if (last) |l| active[l] else {
                reg[inst] = no_reg;
                continue;
            };
            if (spillsBefore(weight, end, victim, inst)) {
                const lo = usable >> @intCast(reg[victim]) & 1 != 0;
                reg[inst] = if (lo) reg[victim] else reg2[victim];
                if (reg2[victim] != no_reg) free |= regBit(if (lo) reg2[victim] else reg[victim]);
                reg[victim] = no_reg;
                reg2[victim] = no_reg;
                active[last.?] = inst;
            } else reg[inst] = no_reg;
        }
    }
    return used;
}

/// Whether value `a` goes to memory before value `b` when registers run
/// out: its uses weigh at most an eighth of `b`'s (a loop level less),
/// or, unless `b`'s weigh that little against `a`'s, it ends later.
fn spillsBefore(weight: []const u32, end: []const u32, a: u32, b: u32) bool {
    const wa: u64 = weight[a];
    const wb: u64 = weight[b];
    if (8 * wa <= wb) return true;
    if (8 * wb <= wa) return false;
    return end[a] > end[b];
}

pub const max_regs = 32;

/// Registers that some lowerings write (r11 as x86_64's scratch, the
/// registers inline assembly names or takes for its operands), and per
/// position (as `clobbers`) how many of those lowerings come at or before
/// it. A value may not take them when such a lowering lies in its
/// interval, or, with `endpoints_only`, only when one computes it or
/// reads it last: for clobber points, which the values that cross them
/// survive in `survives` or are saved around (`split`).
// ast-grep-ignore: public-struct-field-default -- options bag: the endpoints-only knob
pub const Restriction = struct { regs: u32, counts: []const u32, endpoints_only: bool = false };

/// The mask of register `r`, or 0 for `no_reg`.
fn regBit(r: u8) u32 {
    return if (r < max_regs) @as(u32, 1) << @intCast(r) else 0;
}

/// Frame slots shared by lifetime (pass 7): a value's slot is free for
/// another value once the position passes the end of its interval. Slots
/// are classed by size, rounded up to 8 bytes (16 for 16-byte aligned
/// values), up to `max_slot` bytes; larger values get their own.
// ast-grep-ignore: public-struct-field-default -- accumulator: free lists filled by alloc
pub const Slots = struct {
    free: [2 * max_slot / 8]std.ArrayList(i32) = @splat(.empty),
    /// Slots in use, a min-heap by `end`.
    active: std.ArrayList(Active) = .empty,

    const Active = struct { end: u32, off: i32, class: u16 };
};

pub const max_slot = 512;

/// A slot's class and its size and alignment, or null if it is not shared.
pub const SlotClass = struct { index: u16, size: u32, alignment: u32 };

pub fn slotClass(size: u64, alignment: u64) ?SlotClass {
    const a: u32 = if (alignment > 8) 16 else 8;
    const rounded = std.mem.alignForward(u64, @max(size, 1), a);
    if (rounded > max_slot) return null;
    return .{ .index = @intCast((rounded / 8 - 1) * 2 + @intFromBool(a == 16)), .size = @intCast(rounded), .alignment = a };
}

/// A free slot of `class` for value `inst`, reusing one whose value's
/// interval ended before `inst`'s definition, or null if there is none
/// (the caller then allocates one and records it with `holdSlot`).
pub fn takeSlot(f: *Ssa, gpa: Allocator, inst: Inst.Index, class: SlotClass) Allocator.Error!?i32 {
    const pos = f.live.items(.def)[@backingInt(inst)];
    const s = &f.slots;
    while (s.active.items.len != 0 and s.active.items[0].end < pos) {
        const top = s.active.items[0];
        try s.free[top.class].append(gpa, top.off);
        const last = s.active.pop().?;
        if (s.active.items.len == 0) break;
        // Sift `last` down from the root.
        const h = s.active.items;
        var i: usize = 0;
        while (true) {
            var c = 2 * i + 1;
            if (c >= h.len) break;
            if (c + 1 < h.len and h[c + 1].end < h[c].end) c += 1;
            if (h[c].end >= last.end) break;
            h[i] = h[c];
            i = c;
        }
        h[i] = last;
    }
    return s.free[class.index].pop();
}

/// Records that value `inst` holds the slot at `off` until its interval
/// ends.
pub fn holdSlot(f: *Ssa, gpa: Allocator, inst: Inst.Index, off: i32, class: SlotClass) Allocator.Error!void {
    const s = &f.slots;
    const end = f.live.items(.end)[@backingInt(inst)];
    try s.active.append(gpa, undefined);
    const h = s.active.items;
    var i = h.len - 1;
    while (i > 0) {
        const parent = (i - 1) / 2;
        if (h[parent].end <= end) break;
        h[i] = h[parent];
        i = parent;
    }
    h[i] = .{ .end = end, .off = off, .class = class.index };
}

const Builder = struct {
    f: *Ssa,
    gpa: Allocator,
    ir: *const Ir,
    /// The block being filled, if any: after a terminator, the next value
    /// starts a new block (code no branch reaches, which is still emitted).
    cur: Block.Index = .none,
    /// The last IR instruction seen.
    last: Inst.Index = undefined,
    /// The innermost loop being built.
    loop: u32 = no_loop,

    fn newBlock(b: *Builder) Allocator.Error!Block.Index {
        try b.f.blocks.append(b.gpa, .{ .start = 0, .len = 0, .term = undefined });
        try b.f.block_loop.append(b.gpa, b.loop);
        return @fromBackingInt(@intCast(b.f.blocks.items.len - 1));
    }

    /// Starts filling `block`, which comes next in the layout. A block
    /// still open (after an empty body) falls through into it.
    fn open(b: *Builder, block: Block.Index) Allocator.Error!void {
        if (b.cur != .none) try b.terminate(.{ .tag = .fallthrough, .inst = b.last, .succ = .{ @backingInt(block), 0 } });
        b.f.blocks.items[@backingInt(block)].start = @intCast(b.f.values.len);
        try b.f.layout.append(b.gpa, block);
        b.cur = block;
    }

    fn value(b: *Builder, inst: Inst.Index) Allocator.Error!void {
        if (b.cur == .none) try b.open(try b.newBlock());
        b.f.values.appendAssumeCapacity(.{ .inst = inst });
    }

    fn terminate(b: *Builder, term: Term) Allocator.Error!void {
        if (b.cur == .none) try b.open(try b.newBlock());
        const block = &b.f.blocks.items[@backingInt(b.cur)];
        block.len = @intCast(b.f.values.len - block.start);
        block.term = term;
        b.cur = .none;
    }

    /// A body that is not empty ends with an instruction that does not
    /// return; if that one is a value, it ends its block. An empty body
    /// leaves its block open, to fall through into the next one.
    fn body(b: *Builder, insts: []const Inst.Index) Allocator.Error!void {
        for (insts, 1..) |inst, next| try b.instruction(inst, insts[next..]);
        if (insts.len != 0 and b.cur != .none) try b.terminate(.{ .tag = .noreturn, .inst = insts[insts.len - 1] });
    }

    /// The condition of `blk` if it is a safety check of a compare (for
    /// `checked_casts`): a block whose body is one `cond_br` whose else
    /// side ends in `unreach` or `trap`, comparing with `<=` or `<`.
    fn checkOf(ir: *const Ir, blk: Inst.Index) Inst.Ref {
        const tags = ir.instructions.items(.tag);
        const datas = ir.instructions.items(.data);
        const x = ir.extraData(Ir.Block, datas[@backingInt(blk)].ty_pl.payload);
        const blk_body = ir.bodySlice(x.end, x.data.body_len);
        if (blk_body.len != 1 or tags[@backingInt(blk_body[0])] != .cond_br) return .none;
        const cb = datas[@backingInt(blk_body[0])].pl_op;
        const c = cb.operand.toIndex() orelse return .none;
        switch (tags[@backingInt(c)]) {
            .cmp_lte, .cmp_lt => {},
            else => return .none,
        }
        const cx = ir.extraData(Ir.CondBr, cb.payload);
        const then_body = ir.bodySlice(cx.end, cx.data.then_body_len);
        const else_body = ir.bodySlice(cx.end + then_body.len, cx.data.else_body_len);
        if (else_body.len == 0 or then_body.len == 0) return .none;
        const isEnd = struct {
            fn f(t: Inst.Tag) bool {
                return t == .unreach or t == .trap;
            }
        }.f;
        if (!isEnd(tags[@backingInt(else_body[else_body.len - 1])]) or isEnd(tags[@backingInt(then_body[then_body.len - 1])])) return .none;
        return cb.operand;
    }

    /// A narrowing cast right after the check of its operand, past only
    /// `dbg_stmt`s in `rest`, the instructions after block `blk`
    /// (`checked_casts`).
    fn checkedCast(b: *Builder, blk: Inst.Index, rest: []const Inst.Index) Allocator.Error!void {
        const ir = b.ir;
        const tags = ir.instructions.items(.tag);
        const cast = for (rest) |r| switch (tags[@backingInt(r)]) {
            .dbg_stmt => {},
            .intcast => break r,
            else => return,
        } else return;
        const c = checkOf(ir, blk);
        const datas = ir.instructions.items(.data);
        if (c != .none and datas[@backingInt(c.toIndex().?)].bin_op.lhs == datas[@backingInt(cast)].ty_op.operand)
            try b.f.checked_casts.put(b.gpa, @backingInt(cast), c);
    }

    /// `rest` is the instructions after `inst` in its body.
    fn instruction(b: *Builder, inst: Inst.Index, rest: []const Inst.Index) Allocator.Error!void {
        b.last = inst;
        const ir = b.ir;
        const data = ir.instructions.items(.data)[@backingInt(inst)];
        switch (ir.instructions.items(.tag)[@backingInt(inst)]) {
            .block => {
                // The value holds the block's result, which each `br` writes.
                try b.value(inst);
                const extra = ir.extraData(Ir.Block, data.ty_pl.payload);
                const exit = try b.newBlock();
                b.f.targets.items[@backingInt(inst)] = exit;
                try b.body(ir.bodySlice(extra.end, extra.data.body_len));
                try b.open(exit);
                try b.checkedCast(inst, rest);
            },
            .loop => {
                try b.value(inst);
                const extra = ir.extraData(Ir.Block, data.ty_pl.payload);
                const loop: u32 = @intCast(b.f.loops.items.len);
                try b.f.loops.append(b.gpa, .{ .start = undefined, .end = undefined, .parent = b.loop });
                b.loop = loop;
                const header = try b.newBlock();
                b.f.targets.items[@backingInt(inst)] = header;
                // Falls through into the header.
                try b.open(header);
                b.f.loops.items[loop].start = 2 * @as(u32, @intCast(b.f.values.len)) + 2;
                try b.body(ir.bodySlice(extra.end, extra.data.body_len));
                b.f.loops.items[loop].end = 2 * @as(u32, @intCast(b.f.values.len)) + 1;
                b.loop = b.f.loops.items[loop].parent;
            },
            .br => try b.terminate(.{ .tag = .jump, .inst = inst, .succ = .{ @backingInt(b.f.targets.items[@backingInt(data.br.block_inst)]), 0 } }),
            .repeat => try b.terminate(.{ .tag = .jump, .inst = inst, .succ = .{ @backingInt(b.f.targets.items[@backingInt(data.repeat.loop_inst)]), 0 } }),
            .cond_br => {
                const extra = ir.extraData(Ir.CondBr, data.pl_op.payload);
                const then_body = ir.bodySlice(extra.end, extra.data.then_body_len);
                const else_body = ir.bodySlice(extra.end + then_body.len, extra.data.else_body_len);
                // A condition the rewrite rules made constant: only the
                // taken body has code, in a block of its own (cold if it
                // panics).
                if (data.pl_op.operand.toInterned()) |c| if (c == .bool_true or c == .bool_false) {
                    try b.open(try b.newBlock());
                    return b.body(if (c == .bool_true) then_body else else_body);
                };
                const then_block = try b.newBlock();
                const else_block = try b.newBlock();
                try b.terminate(.{ .tag = .branch, .inst = inst, .succ = .{ @backingInt(then_block), @backingInt(else_block) } });
                try b.open(then_block);
                try b.body(then_body);
                try b.open(else_block);
                try b.body(else_body);
            },
            .switch_br => {
                const extra = ir.extraData(Ir.SwitchBr, data.pl_op.payload);
                const cases_start: u32 = @intCast(b.f.extra.items.len);
                for (0..extra.data.cases_len) |_| try b.f.extra.append(b.gpa, try b.newBlock());
                const else_block = try b.newBlock();
                try b.terminate(.{ .tag = .switch_br, .inst = inst, .succ = .{ cases_start, @backingInt(else_block) } });
                // The else body comes first in the layout, then the cases
                // in IR order.
                var it = ir.switchCases(data.pl_op.payload);
                while (it.next()) |_| {}
                try b.open(else_block);
                try b.body(it.elseBody());
                it = ir.switchCases(data.pl_op.payload);
                var c: u32 = 0;
                while (it.next()) |case| : (c += 1) {
                    try b.open(b.f.extra.items[cases_start + c]);
                    try b.body(case.body);
                }
            },
            .ret => try b.terminate(.{ .tag = .ret, .inst = inst }),
            .unreach, .trap => try b.terminate(.{ .tag = .unreach, .inst = inst }),
            else => try b.value(inst),
        }
    }
};

const test_empty: Ssa = .{ .values = .empty, .blocks = .empty, .layout = .empty, .order = .empty, .cold_start = 0, .cold = .empty, .fwd = .empty, .doom = .empty, .unreached = .empty, .covered = .empty, .extra = .empty, .targets = .empty, .loops = .empty, .block_loop = .empty, .no_regs = false, .live = .empty, .slots = .{}, .clobbers = .empty, .pairs = .empty, .candidates = .empty, .var_loads = .empty, .var_undefs = .empty, .var_load_loops = .empty, .fills = .{}, .checked_casts = .empty };

test "allocation: every live position has at most one owner per register without ties" {
    const gpa = testing.allocator;
    var f = test_empty;
    defer f.deinit(gpa);
    const n = 12;
    try f.live.resize(gpa, n);
    for (0..n) |i| try f.values.append(gpa, .{ .inst = @fromBackingInt(@intCast(i)) });
    var split: std.bit_set.Dynamic = try .initEmpty(gpa, n);
    defer split.deinit(gpa);
    const classes = [_]u8{ want_reg, want_pair, want_float, want_vec };
    const survives = 0b010_011;
    for (0..256) |seed| {
        errdefer print("allocation seed {d}\n", .{seed});
        var rng: std.Random.DefaultPrng = .init(seed);
        const rand = rng.random();
        // With disjoint lifetimes no later value can evict this one.
        const disjoint = seed % 8 == 0;
        var wants_reg: [n]u8 = undefined;
        for (&wants_reg, 0..) |*kind, i| {
            kind.* = classes[rand.int(u2)];
            f.live.set(i, .{
                .def = valuePos(i),
                .end = valuePos(if (disjoint) i else rand.intRangeAtMost(usize, i, n - 1)),
                .uses = 1,
                .weight = if (rand.boolean()) 8 else 1,
                .crosses = rand.boolean(),
                .reg = kind.*,
                .reg2 = no_reg,
                .hint = @splat(no_reg),
                .tie = no_tie,
                .share = no_tie,
                .fwd = no_tie,
                .fate = .normal,
            });
        }
        const used = f.allocate(3, 3, survives, &.{}, &split, &.{});
        // Check a time-by-register grid instead of reproducing linear scan.
        var occupied: [2 * n + 1]u32 = @splat(0);
        for (wants_reg, 0..) |kind, i| {
            const v = f.live.get(i);
            const allowed: u32 = switch (kind) {
                want_float => 0b111_000,
                want_vec => 0b101_000,
                else => 0b000_111,
            };
            const legal = if (v.crosses) allowed & survives else allowed;
            const need: u32 = if (kind == want_pair) 2 else 1;
            if (disjoint) try testing.expectEqual(@popCount(legal) >= need, v.reg != no_reg);
            if (v.reg == no_reg) {
                try testing.expectEqual(no_reg, v.reg2);
                continue;
            }
            const mask = regBit(v.reg) | regBit(v.reg2);
            try testing.expectEqual(need, @popCount(mask));
            try testing.expectEqual(mask, mask & legal & used);
            for (occupied[v.def .. v.end + 1]) |*at| {
                try testing.expectEqual(0, at.* & mask);
                at.* |= mask;
            }
        }
    }
}

test "blocks follow the structured IR's layout" {
    // fn f(c: bool) void { block { loop { cond_br(c, { br block }, { repeat }) } } ret }
    const gpa = testing.allocator;
    var insts: std.MultiArrayList(Inst) = .empty;
    defer insts.deinit(gpa);
    // Instructions: 0 arg, 1 block, 2 loop, 3 cond_br, 4 br, 5 repeat, 6 ret.
    const extra = [_]u32{
        1, 1, 0, 4, 5, // 0: cond_br: then { br }, else { repeat }
        1, 3, // 5: loop body { cond_br }
        1, 2, // 7: block body { loop }
        3, 0, 1, 6, // 9: main body { arg, block, ret }
    };
    const c = Inst.Index.toRef(@fromBackingInt(0));
    try insts.append(gpa, .{ .tag = .arg, .data = .{ .arg = .{ .ty = .bool_type, .index = 0 } } });
    try insts.append(gpa, .{ .tag = .block, .data = .{ .ty_pl = .{ .ty = .void_type, .payload = 7 } } });
    try insts.append(gpa, .{ .tag = .loop, .data = .{ .ty_pl = .{ .ty = .noreturn_type, .payload = 5 } } });
    try insts.append(gpa, .{ .tag = .cond_br, .data = .{ .pl_op = .{ .operand = c, .payload = 0 } } });
    try insts.append(gpa, .{ .tag = .br, .data = .{ .br = .{ .block_inst = @fromBackingInt(1), .operand = .void_value } } });
    try insts.append(gpa, .{ .tag = .repeat, .data = .{ .repeat = .{ .loop_inst = @fromBackingInt(2) } } });
    try insts.append(gpa, .{ .tag = .ret, .data = .{ .un_op = .void_value } });
    const ir: Ir = .{ .instructions = insts.slice(), .extra = &extra, .func = .none, .main_block = 9, .rbrace_line = 0, .rbrace_column = 0, .disable_instrumentation = false, .disable_intrinsics = false, .ret_lens = &.{} };
    var f = test_empty;
    defer f.deinit(gpa);
    try f.build(gpa, &ir);

    // entry [arg, block, loop] -fallthrough-> header [] -branch-> then
    // [] -jump-> exit, else [] -jump-> header; exit [] ret.
    const L = f.layout.items;
    try testing.expectEqual(5, L.len);
    const term = struct {
        fn of(fp: *const Ssa, blk: Block.Index) Term {
            return fp.blocks.items[@backingInt(blk)].term;
        }
    }.of;
    try testing.expectEqualSlices(Inst.Index, &.{ @fromBackingInt(0), @fromBackingInt(1), @fromBackingInt(2) }, f.blockInsts(L[0]));
    try testing.expectEqual(Term.Tag.fallthrough, term(&f, L[0]).tag);
    try testing.expectEqual(@backingInt(L[1]), term(&f, L[0]).succ[0]);
    try testing.expectEqual(Term.Tag.branch, term(&f, L[1]).tag);
    try testing.expectEqual([2]u32{ @backingInt(L[2]), @backingInt(L[3]) }, term(&f, L[1]).succ);
    // then: br to the block's exit; else: repeat to the loop header.
    try testing.expectEqual(@backingInt(L[4]), term(&f, L[2]).succ[0]);
    try testing.expectEqual(@backingInt(L[1]), term(&f, L[3]).succ[0]);
    try testing.expectEqual(Term.Tag.ret, term(&f, L[4]).tag);
}

test "an empty body falls through" {
    // Sema leaves `block(void, {})` for a comptime block in a runtime body.
    const gpa = testing.allocator;
    var insts: std.MultiArrayList(Inst) = .empty;
    defer insts.deinit(gpa);
    const extra = [_]u32{
        0, // 0: block body {}
        2, 0, 1, // 1: main body { block, ret }
    };
    try insts.append(gpa, .{ .tag = .block, .data = .{ .ty_pl = .{ .ty = .void_type, .payload = 0 } } });
    try insts.append(gpa, .{ .tag = .ret, .data = .{ .un_op = .void_value } });
    const ir: Ir = .{ .instructions = insts.slice(), .extra = &extra, .func = .none, .main_block = 1, .rbrace_line = 0, .rbrace_column = 0, .disable_instrumentation = false, .disable_intrinsics = false, .ret_lens = &.{} };
    var f = test_empty;
    defer f.deinit(gpa);
    try f.build(gpa, &ir);

    const L = f.layout.items;
    try testing.expectEqual(2, L.len);
    const entry = f.blocks.items[@backingInt(L[0])];
    try testing.expectEqualSlices(Inst.Index, &.{@fromBackingInt(0)}, f.blockInsts(L[0]));
    try testing.expectEqual(Term.Tag.fallthrough, entry.term.tag);
    try testing.expectEqual(@backingInt(L[1]), entry.term.succ[0]);
    try testing.expectEqual(Term.Tag.ret, f.blocks.items[@backingInt(L[1])].term.tag);
}

test "liveness extends over loops and ignores clobbers on paths that end" {
    // fn f(c: bool, x: u64) void {
    //     block { loop { cond_br(c, { not(x); br block }, { breakpoint; trap }) } }
    //     ret
    // }
    const gpa = testing.allocator;
    var insts: std.MultiArrayList(Inst) = .empty;
    defer insts.deinit(gpa);
    const extra = [_]u32{
        2, 2, 0, 5, 6, 7, 8, // 0: cond_br: then { not, br }, else { breakpoint, trap }
        1, 4, // 7: loop body { cond_br }
        1, 3, // 9: block body { loop }
        4, 0, 1, 2, 9, // 11: main body { arg, arg, block, ret }
    };
    const ref = Inst.Index.toRef;
    try insts.append(gpa, .{ .tag = .arg, .data = .{ .arg = .{ .ty = .bool_type, .index = 0 } } });
    try insts.append(gpa, .{ .tag = .arg, .data = .{ .arg = .{ .ty = .u64_type, .index = 1 } } });
    try insts.append(gpa, .{ .tag = .block, .data = .{ .ty_pl = .{ .ty = .void_type, .payload = 9 } } });
    try insts.append(gpa, .{ .tag = .loop, .data = .{ .ty_pl = .{ .ty = .noreturn_type, .payload = 7 } } });
    try insts.append(gpa, .{ .tag = .cond_br, .data = .{ .pl_op = .{ .operand = ref(@fromBackingInt(0)), .payload = 0 } } });
    try insts.append(gpa, .{ .tag = .not, .data = .{ .ty_op = .{ .ty = .u64_type, .operand = ref(@fromBackingInt(1)) } } });
    try insts.append(gpa, .{ .tag = .br, .data = .{ .br = .{ .block_inst = @fromBackingInt(2), .operand = .void_value } } });
    try insts.append(gpa, .{ .tag = .breakpoint, .data = .{ .no_op = {} } });
    try insts.append(gpa, .{ .tag = .trap, .data = .{ .no_op = {} } });
    try insts.append(gpa, .{ .tag = .ret, .data = .{ .un_op = .void_value } });
    const ir: Ir = .{ .instructions = insts.slice(), .extra = &extra, .func = .none, .main_block = 11, .rbrace_line = 0, .rbrace_column = 0, .disable_instrumentation = false, .disable_intrinsics = false, .ret_lens = &.{} };
    var f = test_empty;
    defer f.deinit(gpa);
    try f.build(gpa, &ir);
    try f.live.resize(gpa, ir.instructions.len);

    // Clobber points: the breakpoint, which is on the path that traps,
    // and optionally the `not` in the loop.
    const Ctx = struct {
        not_clobbers: bool,
        const Self = @This();
        pub fn clobbers(c: Self, inst: Inst.Index) bool {
            return switch (@backingInt(inst)) {
                7 => true,
                5 => c.not_clobbers,
                else => false,
            };
        }
        pub fn termClobbers(_: Self, _: Block.Index) bool {
            return false;
        }
    };
    try f.liveness(gpa, &ir, Ctx{ .not_clobbers = false });
    const x = 1;
    // x is defined before the loop and read in it: live through the loop's
    // last terminator, not just to its read.
    try testing.expectEqual(f.loops.items[0].end, f.live.items(.end)[x]);
    try testing.expect(f.live.items(.end)[x] > f.live.items(.def)[5]);
    try testing.expect(!f.live.items(.crosses)[x]);
    try f.liveness(gpa, &ir, Ctx{ .not_clobbers = true });
    try testing.expect(f.live.items(.crosses)[x]);
}
