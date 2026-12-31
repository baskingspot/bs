//! Removing checks that facts prove (docs/slop/architecture.md, "Proving
//! checks"), as Go's `prove`: one walk over a function's IR that keeps the
//! comparisons known to hold at each point, from the branches that lead
//! there and from the checks already passed, and turns a safety check
//! whose condition they prove into an unconditional branch, which
//! `Ssa.build` then builds without its failing side. Only checks proven
//! true go, and nothing moves: the walk changes a `cond_br`'s condition to
//! a constant and nothing else.
//!
//! Values are compared by what they are, not by instruction: a load of a
//! variable (an alloc only loaded and stored) is, where it runs, the value
//! its last store stored when that store is known, else the variable at a
//! version that changes at each store, at each loop entry (a later store
//! in the loop reaches the loop's start), and after each merge of paths
//! that stored it. A `*const` alloc is the value stored to it, a load of
//! one of its fields that field of the value, and
//! `slice_len` of equal slices are equal. A field reached through a
//! pointer is a variable too, until a write that may be to its memory
//! (`Walker.state`); nothing is taken from its type, which promises a
//! valid value and proves none. `BS_PROVE=off` turns the pass
//! off. Each rule says next to it why it holds.
//!
//! Proven: compares (bounds checks `i < len`, `start <= end`) from facts on
//! the same values or constant bounds, and the overflow checks of
//! additions, subtractions, and multiplications whose operands' bounds
//! exclude overflow (`i + 1` after `i < len`, `n - 1` after `n >= 2`),
//! and the same through constant offsets (`s[i..][0..16]` after `i + 32 <
//! s.len`, `offsetHolds`) and chains of facts (`chain`), with facts from
//! before a loop, and what its counters and sums are at most (`counters`),
//! kept at its start when they hold again at its back edges
//! (`speculate`), and what held of a value on each of several paths kept
//! where they merge (`Join`).
//! Runs on the CodeGen worker, before `CodeGen.generate`; reads the
//! InternPool only.

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const InternPool = @import("../InternPool.zig");
const Index = InternPool.Index;
const Ir = @import("../Ir.zig");
const Inst = Ir.Inst;
const Type = @import("../type.zig");
const Ssa = @import("Ssa.zig");

// ast-grep-ignore: public-struct-field-default -- counters: the pass adds to zero
pub const Stats = struct {
    /// Safety checks (Sema's branches with a failing side), and those
    /// whose condition was proven.
    checks: u32 = 0,
    proven: u32 = 0,
    /// Of those, the ones whose condition was not a compare, which may
    /// leave a block nothing reads (`deadblock.run`).
    proven_other: u32 = 0,
};

/// Arrays kept from one function to the next on a worker.
// ast-grep-ignore: public-struct-field-default -- scratch: filled by the pass
pub const Scratch = struct {
    kind: std.ArrayList(Kind) = .empty,
    /// Per variable: its version, and the value its last store stored
    /// (`Term.none` when not known); per `*const` alloc, the value.
    version: std.ArrayList(u32) = .empty,
    value: std.ArrayList(Term) = .empty,
    facts: std.ArrayList(Fact) = .empty,
    exits: std.ArrayList(Exit) = .empty,
    /// Per `bool` `block` exited only with constants so far: their
    /// bounds; `poisoned` once exited with another value.
    results: std.AutoHashMapUnmanaged(u32, Walker.Range) = .empty,
    exit_facts: std.ArrayList(Fact) = .empty,
    /// Variables and `*const` allocs stored, in walk order, so a merge
    /// can forget them.
    stored: std.ArrayList(u32) = .empty,
    /// Per load: its term, taken when the walk reaches it (`Term.none`
    /// before), since what the variable holds changes after.
    loads: std.ArrayList(Term) = .empty,
    /// Additions known not to wrap: overflow operations whose check the
    /// walk passed (`checkedOp`), and the value reads `wrap` made
    /// wrapping operations.
    exact: std.bit_set.Dynamic = .{},
    /// The loops walked with candidate facts at their start
    /// (`Walker.spec`): the candidates, the instructions their decisions
    /// changed, and the enclosing blocks' exits before each.
    cands: std.ArrayList(Cand) = .empty,
    undo: std.ArrayList(Undo) = .empty,
    saved_exits: std.ArrayList(Exit) = .empty,
    /// Per instruction numbered (`Walker.number`): the term of the first
    /// instruction that computed the same value (`Term.none` if none).
    canon: std.ArrayList(Term) = .empty,
    /// The first instruction per value computed (`Key`), among those
    /// that run on every path to the point walked (`Walker.number`).
    numbers: Numbers = .{},
    /// What `numbers` added in a block held at its first `br`
    /// (`Exit.nsnap`).
    nsnaps: std.ArrayList(NumberSnap) = .empty,
    /// Per `bool` block: what held at each of its exits with a value that
    /// may be true, and with one that may be false (`cond_exit_facts`),
    /// then, once walked, both (`block_facts`, from `start`).
    cond_exit_facts: std.ArrayList(Fact) = .empty,
    snaps: std.ArrayList(Snap) = .empty,
    /// What `Walker.setVar` changed: each variable's version and value
    /// before.
    vlog: std.ArrayList(VarState) = .empty,
    block_facts: std.ArrayList(Fact) = .empty,
    bool_blocks: std.AutoHashMapUnmanaged(u32, BoolFacts) = .empty,
    /// The exits of integer blocks (`Exit.ints`), each linked to the
    /// block's one before, and per walked block with a constant exit and
    /// at most `max_int_exits`, its last (`Walker.restoreExits`).
    int_exits: std.ArrayList(IntExit) = .empty,
    int_blocks: std.AutoHashMapUnmanaged(u32, IntBlock) = .empty,
    /// Per load of a slice whose length a store just before wrote
    /// (`Walker.forwardStore`): that length.
    load_lens: std.AutoHashMapUnmanaged(u32, Term) = .empty,
    /// Per loop scanned (`Walker.scanLoops`): its index in `loop_stored`;
    /// and the loops open in the scan.
    loop_index: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    loop_stored: std.ArrayList(LoopStored) = .empty,
    loop_stack: std.ArrayList(u32) = .empty,
    /// Per instruction the scan reached: how many it had reached with it,
    /// else 0.
    place: std.ArrayList(u32) = .empty,
    /// The steps the scan counted, for the ends of branches (`Steps`).
    paths: std.ArrayList(Steps) = .empty,
    /// Per instruction: how many were walked before it (`Walker.seq`).
    order: std.ArrayList(u32) = .empty,
    /// What open blocks' exits have in common so far (`Exit.joins`), and
    /// per value merged from several exits, what held at all of them.
    joins: std.ArrayList(Join) = .empty,
    phis: std.AutoHashMapUnmanaged(Term, Phi) = .empty,
    /// Per pointer instruction: where it points (`Walker.locOf`), its
    /// `place` `unresolved` before; and the field pointer that stands for
    /// each place (`Loc.place`).
    locs: std.ArrayList(Loc) = .empty,
    places: std.AutoHashMapUnmanaged(Step, u32) = .empty,
    /// Per alloc stored once: the instruction that stores to it.
    init_store: std.ArrayList(u32) = .empty,
    /// The checks that fail whenever they run (`Walker.failing`).
    fails: std.ArrayList(Fail) = .empty,
    /// `Walker.path` at the start of each open inlined call.
    frames: std.ArrayList(Path) = .empty,

    pub fn deinit(s: *Scratch, gpa: Allocator) void {
        s.fails.deinit(gpa);
        s.frames.deinit(gpa);
        s.locs.deinit(gpa);
        s.places.deinit(gpa);
        s.init_store.deinit(gpa);
        s.paths.deinit(gpa);
        s.place.deinit(gpa);
        s.order.deinit(gpa);
        s.joins.deinit(gpa);
        s.phis.deinit(gpa);
        s.loop_index.deinit(gpa);
        s.loop_stored.deinit(gpa);
        s.loop_stack.deinit(gpa);
        s.load_lens.deinit(gpa);
        s.canon.deinit(gpa);
        s.numbers.log.deinit(gpa);
        gpa.free(s.numbers.heads);
        s.nsnaps.deinit(gpa);
        s.cond_exit_facts.deinit(gpa);
        s.snaps.deinit(gpa);
        s.vlog.deinit(gpa);
        s.block_facts.deinit(gpa);
        s.bool_blocks.deinit(gpa);
        s.int_exits.deinit(gpa);
        s.int_blocks.deinit(gpa);
        s.kind.deinit(gpa);
        s.version.deinit(gpa);
        s.value.deinit(gpa);
        s.facts.deinit(gpa);
        s.exits.deinit(gpa);
        s.exit_facts.deinit(gpa);
        s.results.deinit(gpa);
        s.stored.deinit(gpa);
        s.loads.deinit(gpa);
        s.exact.deinit(gpa);
        s.cands.deinit(gpa);
        s.undo.deinit(gpa);
        s.saved_exits.deinit(gpa);
        s.* = undefined;
    }
};

/// A check that fails whenever it runs: its `cond_br`, and what is known
/// of the first two integers its handler gets (an index and a length).
/// `branched`: a branch of the function chose the path to it, so in one of
/// several copies of its code (an unrolled loop's) it need not run.
pub const Fail = struct { inst: Inst.Index, args: [2]?i128, branched: bool };

/// How the walk came to a point: `straight` from the function's start,
/// through a `branch`, or through one in code that is a `copy` for one
/// caller: an inlined call, or an instance of a generic function. Such a
/// branch may be there for other callers, so what follows it need not run
/// in this copy, even if the facts do not show that.
const Path = enum(u2) { straight, branch, copy };

/// `constant`: a `*const` alloc stored at most once (`stored_once` while
/// `classify` counts). `field`: a field pointer that stands for a place
/// that holds one value (`Loc`); `fields`, for a struct's. `local`: an
/// alloc used only through its own loads and stores and those of its
/// fields, which no other pointer reaches.
const Kind = enum(u8) { other, variable, constant, stored_once, local, field, fields };

const none = std.math.maxInt(u32);

/// What a pointer points to: field `place`, at any depth, of what `root`
/// points to, both instructions; or `root` itself; and all of it when
/// `exact`, else some part (a packed field, or a payload). A root is any
/// pointer not known to be into what another points to: two may point to
/// one memory, or into it.
const Loc = struct {
    root: u32,
    place: u32,
    exact: bool,

    const unresolved: Loc = .{ .root = none, .place = none, .exact = false };
};

/// Field `field` of the struct at place `of`.
const Step = struct { of: u32, field: u32 };

/// What a pointer that is a root may point to: a local, memory that was
/// there before any local (a parameter's or a global), or any.
const Reach = enum {
    local,
    outer,
    any,

    fn meets(a: Reach, b: Reach) bool {
        return a == .any or b == .any or (a == .outer and b == .outer);
    }
};

/// When memory that a root of each `Reach` may point to was last written
/// through another root: per reach, by `root` at `last`, and by any other
/// at `other`.
const Writes = struct {
    by: [3]By = @splat(.{}),

    const By = struct { last: u32 = 0, root: u32 = none, other: u32 = 0 };

    /// After a write at clock `at` through `root` of reach `reach`, or
    /// (`none`) through a pointer that is no root.
    fn add(x: *Writes, reach: Reach, root: u32, at: u32) void {
        for (&x.by, 0..) |*b, i| {
            // Two locals are never one, but a local is itself.
            if (!reach.meets(@fromBackingInt(@intCast(i)))) continue;
            if (root == none or b.root != root) {
                b.other = if (root == none) at else b.last;
                b.root = root;
            }
            b.last = at;
        }
    }

    /// When a write not through `root`, of reach `reach`, last ran that
    /// may reach what it points to.
    fn outside(x: *const Writes, reach: Reach, root: u32) u32 {
        const b = x.by[@backingInt(reach)];
        return if (b.root == root) b.other else b.last;
    }

    /// The writes in `y` since clock `from`, as at `at`.
    fn again(x: *Writes, y: *const Writes, from: u32, at: u32) void {
        for (&x.by, y.by) |*b, o| {
            if (o.last <= from) continue;
            const root = if (o.other > from) none else o.root;
            if (root == none or b.root != root) {
                b.other = if (root == none) at else b.last;
                b.root = root;
            }
            b.last = at;
        }
    }
};

/// A value, compared exactly. Every term stands for one mathematical
/// integer at the point it is used: a constant for its value (`konst` a
/// `u64`, `neg` a negative `i64`, whatever the type it was written in), an
/// instruction for the value it computed (IR values never change), a
/// variable at a version for what it held then.
const Term = struct {
    tag: enum(u8) { none, konst, neg, inst, variable, interned, len_inst, len_variable, len_interned },
    a: u32 = 0,
    b: u32 = 0,

    const none: Term = .{ .tag = .none };

    fn eql(x: Term, y: Term) bool {
        return x.tag == y.tag and x.a == y.a and x.b == y.b;
    }

    fn konst(v: u64) Term {
        return .{ .tag = .konst, .a = @truncate(v), .b = @truncate(v >> 32) };
    }

    fn neg(v: i64) Term {
        const u: u64 = @bitCast(v);
        return .{ .tag = .neg, .a = @truncate(u), .b = @truncate(u >> 32) };
    }

    fn isConst(t: Term) bool {
        return t.tag == .konst or t.tag == .neg;
    }

    /// A constant's value.
    fn value(t: Term) i128 {
        const u = @as(u64, t.b) << 32 | t.a;
        return if (t.tag == .neg) @as(i64, @bitCast(u)) else u;
    }
};

/// `a op b` holds between the operands' values, compared as integers of
/// `signed` and `bits` (the compare's operand type), which bound a value
/// that only the fact bounds.
const Fact = struct {
    op: Op,
    signed: bool,
    bits: u8,
    a: Term,
    b: Term,
};

const Op = enum(u8) { lt, le, eq, ne };

/// A `block` being walked: how many `br`s exit it so far, and the facts
/// found inside it (above `depth`) that held at all of them
/// (`exit_facts[facts.start..][0..facts.len]`, with `facts.count` the
/// number of `br`s).
const Exit = struct {
    block: Inst.Index,
    depth: u32,
    facts: Span = .{},
    /// The value of the last `br` (the block's value when `count` is 1).
    operand: Inst.Ref = undefined,
    /// For a `bool` block: per truth, how many `br`s may exit it with
    /// that value, and the facts that held at all of them, the value's
    /// own included (`cond_exit_facts[start..][0..len]`).
    is_bool: bool = false,
    cond: [2]Span = .{ .{}, .{} },
    /// `stored`'s length at the block's start, and for its first `br`,
    /// when at most 32 variables were stored since: what they held there
    /// (`snaps[snap.start..][0..snap.len]`, with `snap.count` 1), and
    /// the memory version.
    from: u32 = 0,
    snap: Span = .{},
    snap_mem: u32 = 0,
    snap_writes: Writes = .{},
    /// `Walker.writes` at the block's start.
    writes: Writes = .{},
    /// `numbers.log`'s length at the block's start, and for its first `br`,
    /// when `numbers` added at most 64 values since: those values
    /// (`nsnaps[nsnap.start..][0..nsnap.len]`, with `nsnap.count` 1).
    nfrom: u32 = 0,
    nsnap: Span = .{},
    /// For an integer block: how many `br`s exit it so far, and the last
    /// one's `IntExit` (`int_exits`), while at most `max_int_exits`.
    is_int: bool = false,
    ints: u32 = 0,
    last_int: u32 = 0,
    /// What the block's value and the variables stored in it have in
    /// common at the `br`s so far (`joins[joins.start..][0..joins.len]`);
    /// and at the block's start, the length of `vlog`, the innermost
    /// loop's entry, `clock` and `seq`. `closed`: a variable not in
    /// `joins` may not have held at every `br` what it held at the
    /// block's start.
    joins: Span = .{},
    vfrom: u32 = 0,
    stamp: u32 = 0,
    clock: u32 = 0,
    seq: u32 = 0,
    closed: bool = false,
    /// Whether a path that may run leaves the block by a `br` to it, and
    /// whether one leaves it for a place after it.
    live: bool = false,
    escaped: bool = false,
};

/// At most, or at least, `x + k`.
const Near = struct { x: Term, k: u64 };

/// What is known of a value that is one of several (`Join`): its bounds;
/// that it is at most each of `ups`, and at least `low`.
const Phi = struct {
    lo: i128,
    hi: i128,
    ups: [2]Near = undefined,
    n_ups: u8 = 0,
    low: ?Near = null,
    /// The bounds of another value less this one.
    gap: ?Gap = null,
};

const Gap = struct { y: Term, lo: i128, hi: i128 };

/// `value op y` (`left`) or `y op value`.
const Rel = struct { op: Op, left: bool, signed: bool, bits: u8, y: Term };

/// What holds of a value at every `br` to a block so far: of variable `v`,
/// or of the block's own value (`own_value`). `same`: the one value it had
/// at all of them (`Term.none` when they differ).
const Join = struct {
    v: u32,
    info: Type.IntInfo,
    same: Term,
    phi: Phi,
    /// No `br` had more than a constant so far, so `phi.ups` names none.
    consts: bool,
    rels: [3]Rel = undefined,
    n_rels: u8 = 0,

    const own_value = std.math.maxInt(u32);
};

/// A `br` to an integer block: its value, and unless a constant, what
/// held there (`exit_facts[facts.start..][0..facts.len]`) and what
/// `numbers` added in the block (`nsnaps`, `nums.count` 0 when more than
/// 64); `prev`, the block's `br` before.
const IntExit = struct { value: Term, facts: Span, nums: Span, prev: u32 };

const max_int_exits = 4;

/// A walked integer block's last `IntExit` and how many it has.
const IntBlock = struct { last: u32, n: u32 };

/// `hash` is `key`'s, and `next` the entry before it on its chain in
/// `Numbers`, or `none`.
const NumberSnap = struct { key: Key, value: Term, hash: u32, next: u32 };

/// A map that forgets its newest entries, which the walk does at the end
/// of every branch: the entries in the order added, chained by hash. (In
/// std's map each one removed leaves a tombstone, and in a large function
/// a lookup came to pass thousands of them.)
const Numbers = struct {
    log: std.ArrayList(NumberSnap) = .empty,
    /// Per hash, its newest entry or `none`. A power of two long, and at
    /// least as long as `log`.
    heads: []u32 = &.{},

    fn hashOf(key: Key) u32 {
        return @truncate(std.hash_map.getAutoHashFn(Key, void)({}, key));
    }

    fn head(m: *const Numbers, hash: u32) *u32 {
        return &m.heads[hash & (m.heads.len - 1)];
    }

    fn get(m: *const Numbers, key: Key) ?Term {
        return m.find(key, hashOf(key));
    }

    fn find(m: *const Numbers, key: Key, hash: u32) ?Term {
        if (m.log.items.len == 0) return null;
        var i = m.head(hash).*;
        while (i != none) : (i = m.log.items[i].next) {
            const e = &m.log.items[i];
            if (e.hash == hash and std.meta.eql(e.key, key)) return e.value;
        }
        return null;
    }

    /// `key`'s value, which is `value` if it had none.
    fn getOrAdd(m: *Numbers, gpa: Allocator, key: Key, value: Term) Allocator.Error!Term {
        const hash = hashOf(key);
        if (m.find(key, hash)) |v| return v;
        if (m.log.items.len == m.heads.len) {
            const heads = try gpa.alloc(u32, @max(64, 2 * m.heads.len));
            gpa.free(m.heads);
            m.heads = heads;
            @memset(heads, none);
            for (m.log.items, 0..) |*e, i| {
                const h = m.head(e.hash);
                e.next = h.*;
                h.* = @intCast(i);
            }
        }
        const h = m.head(hash);
        try m.log.append(gpa, .{ .key = key, .value = value, .hash = hash, .next = h.* });
        h.* = @intCast(m.log.items.len - 1);
        return value;
    }

    /// Forgets all but the first `len` entries.
    fn drop(m: *Numbers, len: usize) void {
        while (m.log.items.len > len) {
            const e = m.log.pop().?;
            m.head(e.hash).* = e.next;
        }
    }
};

const VarState = struct {
    v: u32,
    version: u32,
    value: Term,

    /// A write at `at` of memory `v` is in, if newer.
    fn newer(st: *VarState, at: u32) void {
        if (at < st.version) return;
        st.version = at;
        st.value = .none;
    }
};

/// What variable or `*const` alloc `v` held at a block's first `br`
/// (`Exit.snap`).
const Snap = struct { v: u32, value: Term };

const Span = struct { count: u32 = 0, start: u32 = 0, len: u32 = 0 };

/// What held where a walked `bool` block's value was false (`[0]`) and
/// true (`[1]`): `block_facts[start..]`, the false facts first.
const BoolFacts = struct { start: u32, len: [2]u32 };

/// A value an instruction computes, from what it computes it from: the
/// operation, its result type, its operands' terms, and a field index,
/// or for a load the memory version it reads (`Walker.mem`).
const Key = struct {
    tag: Inst.Tag,
    ty: Index,
    x: u32,
    a: Term,
    b: Term,
};

/// A candidate fact at a loop's start: `v + c op y` (`upper`), with `v`
/// variable `v`'s value there (`base`, the variable at the loop's entry
/// stamp), `c` added exactly, and `y` and `bits` as in a `Fact`
/// (unsigned); `y op v` (`lower`, `c` 0); `v % c == y` (`stride`); `v <=
/// y` for variable `w`'s value there `y` (`pair`); or `v <= lim + c * ((y -
/// from) / step)`, for the same `y` (`sum`).
const Cand = struct {
    v: u32,
    base: Term,
    c: u64,
    op: Op,
    bits: u8,
    y: Term,
    kind: enum(u8) { upper, lower, stride, pair, sum } = .upper,
    w: u32 = 0,
    lim: i128 = 0,
    from: i128 = 0,
    step: u64 = 0,
};

/// What a loop's body (with the bodies in it) stores to variables: per
/// variable stored, whether each store is likely no smaller than the value
/// before (`grows`: a sum, an `|`, a maximum, or a constant) and the
/// steps it changes by; `all` past `vars`' room (every variable may be
/// stored, none grows). Filled for a loop and those nested in it by one
/// scan (`Walker.scanLoops`), the first time one is entered.
const LoopStored = struct {
    n: u8 = 0,
    all: bool = false,
    vars: [32]LoopVar = undefined,
    /// The places (`Scratch.place`) of the instructions in it: above
    /// `start`, up to `end`.
    start: u32 = 0,
    end: u32 = 0,
    /// The fields loaded in it (`Kind.field`), the first few.
    loaded: [16]u32 = undefined,
    n_loaded: u8 = 0,
    /// Its writes through pointers, at clocks from 1.
    writes: Writes = .{},

    fn contains(ls: *const LoopStored, place: u32) bool {
        return place > ls.start and place <= ls.end;
    }

    fn find(ls: *const LoopStored, a: u32) ?*const LoopVar {
        for (ls.vars[0..ls.n]) |*lv| if (lv.v == a) return lv;
        return null;
    }

    fn has(ls: *const LoopStored, a: u32) bool {
        return ls.all or ls.find(a) != null;
    }
};

const LoopVar = struct {
    v: u32,
    grows: bool = true,
    /// The greatest common divisor of the constants added (1 when a
    /// store adds something else or is an `|` or a maximum; 0 for none).
    step: u64 = 0,
    /// The first constant stored, and the greatest common divisor of the
    /// others' differences from it.
    first: ?i128 = null,
    spread: u64 = 0,
    /// Whether every store adds a constant to the variable, and whether a
    /// loop in this one stores it.
    steps: bool = true,
    inner: bool = false,
    /// The most one iteration adds to the variable, likely: along each
    /// path, the sum of what its stores add, a constant stored counted as
    /// added, and a value of variable `copy`; the largest `u64` when a
    /// store does anything else.
    total: u64 = 0,
    copy: ?u32 = null,
};

/// A change of `LoopVar.total` in the scan: of variable `v` of loop
/// `loop`, from `old`, and to `new` at the end of the branch it is in.
const Steps = struct { loop: u32, v: u8, old: u64, new: u64 = 0 };

/// `gcd(a, b)`, with 0 standing for no value.
fn gcd0(a: u64, b: u64) u64 {
    if (a == 0) return b;
    if (b == 0) return a;
    return std.math.gcd(a, b);
}

/// An instruction as it was before a speculative walk changed it.
const Undo = struct {
    i: u32,
    tag: Inst.Tag,
    data: Inst.Data,
    exact: bool,
};

/// `x + c`, through additions of constants to unsigned values of `bits`
/// (0 when there is no addition).
const Offset = struct { x: Term, c: u64, bits: u16 };

/// `fuzz`: under `-ffuzz`, branches the user wrote are coverage points
/// and stay.
pub fn run(gpa: Allocator, ip: *const InternPool, ir: *Ir, scratch: *Scratch, fuzz: bool) Allocator.Error!Stats {
    scratch.fails.clearRetainingCapacity();
    // No branch, no check.
    if (std.mem.findScalar(Inst.Tag, ir.instructions.items(.tag), .cond_br) == null) return .{};
    const n = ir.instructions.len;
    try scratch.kind.resize(gpa, n);
    try scratch.version.resize(gpa, n);
    try scratch.value.resize(gpa, n);
    scratch.frames.clearRetainingCapacity();
    scratch.facts.clearRetainingCapacity();
    scratch.exits.clearRetainingCapacity();
    scratch.results.clearRetainingCapacity();
    scratch.exit_facts.clearRetainingCapacity();
    scratch.stored.clearRetainingCapacity();
    try scratch.loads.resize(gpa, n);
    @memset(scratch.loads.items, .none);
    try scratch.exact.resize(gpa, n, false);
    scratch.exact.unsetAll();
    try scratch.canon.resize(gpa, n);
    @memset(scratch.canon.items, .none);
    scratch.numbers.drop(0);
    scratch.nsnaps.clearRetainingCapacity();
    scratch.cond_exit_facts.clearRetainingCapacity();
    scratch.snaps.clearRetainingCapacity();
    scratch.vlog.clearRetainingCapacity();
    scratch.block_facts.clearRetainingCapacity();
    scratch.bool_blocks.clearRetainingCapacity();
    scratch.int_exits.clearRetainingCapacity();
    scratch.int_blocks.clearRetainingCapacity();
    scratch.load_lens.clearRetainingCapacity();
    scratch.loop_index.clearRetainingCapacity();
    scratch.loop_stored.clearRetainingCapacity();
    scratch.cands.clearRetainingCapacity();
    scratch.undo.clearRetainingCapacity();
    scratch.saved_exits.clearRetainingCapacity();
    scratch.joins.clearRetainingCapacity();
    scratch.phis.clearRetainingCapacity();
    scratch.places.clearRetainingCapacity();
    try scratch.locs.resize(gpa, n);
    @memset(scratch.locs.items, .unresolved);
    try scratch.init_store.resize(gpa, n);
    try scratch.order.resize(gpa, n);
    try scratch.place.resize(gpa, n);
    @memset(scratch.place.items, 0);
    classify(ip, ir, scratch.kind.items, scratch.init_store.items);
    var w: Walker = .{ .gpa = gpa, .ip = ip, .ir = ir, .s = scratch, .fuzz = fuzz, .instance = ip.keyPayload(.func, ir.func).generic_owner != .none };
    try w.body(ir.mainBody());
    return w.stats;
}

/// Which allocs are variables (only loaded from and stored to, never
/// volatile) and which `*const` allocs hold one value, read also through
/// field pointers and casts to their own type (`allocOf`). Any other use
/// of an alloc (an address taken, passed, cast, or stored) makes it `other`,
/// so nothing but its own loads and stores can read or write a variable:
/// no call, store through a pointer, or other thread reaches it.
fn classify(ip: *const InternPool, ir: *const Ir, kind: []Kind, init_store: []u32) void {
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    @memset(init_store, none);
    for (tags, datas, kind) |tag, data, *k| {
        k.* = .other;
        if (tag != .alloc or data.ty == .none) continue;
        const p = Type.ptrInfo(ip, data.ty);
        if (p.flags.is_volatile) continue;
        k.* = if (p.flags.is_const) .constant else .variable;
    }
    const Escape = struct {
        ir: *const Ir,
        ip: *const InternPool,
        kind: []Kind,
        const Self = @This();
        pub fn use(e: Self, r: Inst.Ref) void {
            const a = allocOf(e.ir, e.ip, r, true) orelse return;
            e.kind[a] = .other;
        }

        /// A use of a field pointer, or a field pointer made: the alloc it
        /// is of is no variable.
        fn part(e: Self, r: Inst.Ref) void {
            const a = allocOf(e.ir, e.ip, r, true) orelse return;
            if (e.kind[a] != .other) e.kind[a] = .local;
        }
    };
    const e: Escape = .{ .ir = ir, .ip = ip, .kind = kind };
    for (tags, datas, 0..) |tag, data, i| switch (tag) {
        .load => {},
        .store => {
            // A pointer into a `*const` alloc stored as a value (an
            // inlined `*const` parameter) reads it only: what loads it
            // back is a `*const` pointer, and writing through one is
            // illegal. Only initializing stores write a `*const` alloc,
            // through the alloc or its field pointers themselves.
            if (!constPtr(ir, ip, data.bin_op.rhs)) e.use(data.bin_op.rhs);
            const p = data.bin_op.lhs.toIndex() orelse continue;
            // A store into a field of a `*const` alloc (an initialization
            // field by field) makes it `other`.
            if (tags[@backingInt(p)] != .alloc) {
                e.part(data.bin_op.lhs);
                continue;
            }
            // A `*const` alloc stored twice (on two paths) is a variable.
            const k = &kind[@backingInt(p)];
            init_store[@backingInt(p)] = @intCast(i);
            k.* = switch (k.*) {
                .constant => .stored_once,
                .stored_once => .variable,
                else => k.*,
            };
        },
        // A field pointer into a `*const` alloc, or the alloc cast to its
        // own type (a copy `forward.run` forwarded), reads it only through
        // its own loads; any other use of it is a use of the alloc.
        .struct_field_ptr, .bitcast => {
            const r = @as(Inst.Index, @fromBackingInt(@intCast(i))).toRef();
            if (allocOf(ir, ip, r, false) != null) continue;
            if (allocOf(ir, ip, r, true) != null) e.part(r) else Ssa.forEachOperand(ir, @fromBackingInt(@intCast(i)), e);
        },
        else => Ssa.forEachOperand(ir, @fromBackingInt(@intCast(i)), e),
    };
    for (kind) |*k| if (k.* == .stored_once) {
        k.* = .constant;
    };
}

/// The alloc `r` is, or a field pointer into, through casts to its own
/// type: with `all`, of any kind, else only a `*const` one when `r` is
/// derived from it (a variable's field pointer is a use of it).
fn allocOf(ir: *const Ir, ip: *const InternPool, r: Inst.Ref, all: bool) ?u32 {
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    var cur = r;
    var derived = false;
    while (cur.toIndex()) |idx| {
        const i = @backingInt(idx);
        switch (tags[i]) {
            .alloc => {
                if (derived and !Type.ptrInfo(ip, datas[i].ty).flags.is_const) return if (all) i else null;
                return i;
            },
            .struct_field_ptr => cur = ir.extraData(Ir.StructField, datas[i].ty_pl.payload).data.operand,
            .bitcast => {
                if (datas[i].ty_op.ty != ir.typeOf(datas[i].ty_op.operand, ip)) return null;
                cur = datas[i].ty_op.operand;
            },
            else => return null,
        }
        derived = true;
    }
    return null;
}

/// Whether `r` is a `*const` pointer to a `*const` alloc or into one
/// (`allocOf`).
fn constPtr(ir: *const Ir, ip: *const InternPool, r: Inst.Ref) bool {
    const a = allocOf(ir, ip, r, false) orelse return false;
    const alloc_ty = ir.instructions.items(.data)[a].ty;
    if (!Type.ptrInfo(ip, alloc_ty).flags.is_const) return false;
    return Type.ptrInfo(ip, ir.typeOf(r, ip)).flags.is_const;
}

/// The alloc `r` is, through casts to its own type, but not a field
/// pointer into one.
fn allocCast(ir: *const Ir, ip: *const InternPool, r: Inst.Ref) ?u32 {
    var cur = r;
    while (cur.toIndex()) |idx| {
        const i = @backingInt(idx);
        const data = ir.instructions.items(.data)[i];
        switch (ir.instructions.items(.tag)[i]) {
            .alloc => return i,
            .bitcast => {
                if (data.ty_op.ty != ir.typeOf(data.ty_op.operand, ip)) return null;
                cur = data.ty_op.operand;
            },
            else => return null,
        }
    }
    return null;
}

/// A loop walked assuming candidates `Scratch.cands[first..][0..n]`.
const Spec = struct {
    loop: Inst.Index,
    first: usize,
    n: usize,
    /// A bit per candidate that did not hold at a `repeat`.
    failed: u32 = 0,
    /// The one around it.
    outer: ?*Spec,
};

const Walker = struct {
    gpa: Allocator,
    ip: *const InternPool,
    ir: *Ir,
    s: *Scratch,
    fuzz: bool,
    /// Numbers versions and loop entries.
    clock: u32 = 1,
    /// The entry of the innermost loop being walked: a variable not stored
    /// since may hold what the loop's last iteration stored.
    stamp: u32 = 0,
    stats: Stats = .{},
    /// The overflow operation of the overflow check `decide` decided.
    checked_op: ?Inst.Index = null,
    /// The overflow operation walked last, while nothing after it branched
    /// yet: a branch here runs wherever the operation did.
    fresh: ?Inst.Index = null,
    /// `step`'s count, and how deep in `assume` and `decide` it is.
    steps: u32 = 0,
    nest: u32 = 0,
    /// The innermost loop being walked with candidate facts at its start.
    spec: ?*Spec = null,
    /// How many instructions the scan of loops reached (`Scratch.place`).
    places: u32 = 0,
    /// How many instructions were walked (`Scratch.order`).
    seq: u32 = 0,
    /// The version of memory (all but variables and `*const` allocs, which
    /// only their own loads and stores reach) that a load reads here: it
    /// changes at each instruction that may write memory or let another
    /// thread's writes be seen (`writesMemory`), at each loop entry, and
    /// after each merge of paths one of which changed it. Between two
    /// changes no write happens on the path walked, so two loads of one
    /// address read one value (a write by another thread in between
    /// would be a data race, which is illegal; volatile loads are never
    /// numbered).
    mem: u32 = 1,
    /// When `mem` last changed, on any path walked.
    mem_changed: u32 = 0,
    /// The writes on the path walked that may reach a field through
    /// another pointer than its root, and those on any path walked.
    writes: Writes = .{},
    writes_any: Writes = .{},
    /// Whether the facts show that no input reaches this point.
    dead: bool = false,
    path: Path = .straight,
    /// Whether the function is an instance of a generic one.
    instance: bool = false,

    fn tick(w: *Walker) u32 {
        w.clock += 1;
        return w.clock;
    }

    /// A write through a pointer that may point anywhere.
    fn changeMem(w: *Walker) void {
        w.changeAt(.any, none);
    }

    /// A write through a pointer of reach `reach`, `root` unless `none`,
    /// whose own fields the caller sees to.
    fn changeAt(w: *Walker, reach: Reach, root: u32) void {
        w.newMem();
        w.writes.add(reach, root, w.mem);
        w.writes_any.add(reach, root, w.mem);
    }

    /// What root `i` may point to.
    fn reachOf(w: *const Walker, i: u32) Reach {
        return switch (w.ir.instructions.items(.tag)[i]) {
            .alloc => .local,
            .arg => .outer,
            else => .any,
        };
    }

    /// Loads after this are numbered anew.
    fn newMem(w: *Walker) void {
        w.mem = w.tick();
        w.mem_changed = w.mem;
    }

    /// After paths that started at clock `from` merge: if one changed
    /// memory, what a load reads here is a new version.
    fn mergeMem(w: *Walker, from: u32) void {
        if (w.mem_changed <= from) return;
        // Through one pointer alone on every path, or several.
        w.newMem();
        w.writes.again(&w.writes_any, from, w.mem);
    }

    /// Walks a check's failing side, which only calls a `noreturn`
    /// handler (nothing in it reaches past it), without its memory
    /// changes.
    fn coldBody(w: *Walker, insts: []const Inst.Index) Allocator.Error!void {
        if (!isPanic(w.ir, insts)) return w.body(insts);
        const mem = w.mem;
        const changed = w.mem_changed;
        const writes = w.writes;
        const writes_any = w.writes_any;
        try w.body(insts);
        w.mem = mem;
        w.mem_changed = changed;
        w.writes = writes;
        w.writes_any = writes_any;
    }

    fn body(w: *Walker, insts: []const Inst.Index) Allocator.Error!void {
        const frames = w.s.frames.items.len;
        for (insts) |inst| try w.instruction(inst);
        // A body that does not return leaves its inlined calls open.
        w.closeFrames(frames);
    }

    fn closeFrames(w: *Walker, n: usize) void {
        if (w.s.frames.items.len <= n) return;
        w.path = w.s.frames.items[n];
        w.s.frames.shrinkRetainingCapacity(n);
    }

    /// A branch that is not a check.
    fn guard(w: *Walker) void {
        if (w.instance or w.s.frames.items.len != 0) w.path = .copy else if (w.path == .straight) w.path = .branch;
    }

    /// Paths leave the open blocks from `n` on for code after them.
    fn escape(w: *Walker, n: usize) void {
        if (!w.dead) for (w.s.exits.items[n..]) |*e| {
            e.escaped = true;
        };
    }

    /// Notes check `inst`, which the facts decide toward its failing side
    /// `cold`, unless this copy of it may never run.
    fn failing(w: *Walker, inst: Inst.Index, cold: []const Inst.Index) Allocator.Error!void {
        if (w.dead or w.path == .copy or !isPanic(w.ir, cold)) return;
        var f: Fail = .{ .inst = inst, .args = @splat(null), .branched = w.path == .branch };
        for (cold) |i| if (w.ir.instructions.items(.tag)[@backingInt(i)] == .call) {
            const x = w.ir.extraData(Ir.Call, w.ir.instructions.items(.data)[@backingInt(i)].pl_op.payload);
            const args = w.ir.refSlice(x.end, x.data.args_len);
            var n: usize = 0;
            for (args) |a| if (w.intInfo(a)) |info| {
                if (n == f.args.len) break;
                const b = w.range(w.term(a), info);
                if (b.lo == b.hi) f.args[n] = b.lo;
                n += 1;
            };
        };
        try w.s.fails.append(w.gpa, f);
    }

    /// Forgets the values of the variables stored since `from` in
    /// `stored`: paths that stored them merge here, so after this point a
    /// variable may hold any of their values, and gets a version no fact
    /// names.
    fn merge(w: *Walker, from: usize) Allocator.Error!void {
        const s = w.s;
        if (s.stored.items.len == from) return;
        const v = w.tick();
        for (s.stored.items[from..]) |a| try w.setVar(a, v, .none);
        // Still stored, for an enclosing merge.
    }

    /// Sets what variable (or `*const` alloc) `a` holds, logging what it
    /// held for `rollback`.
    fn setVar(w: *Walker, a: u32, version: u32, value: Term) Allocator.Error!void {
        const s = w.s;
        try s.vlog.append(w.gpa, .{ .v = a, .version = s.version.items[a], .value = s.value.items[a] });
        s.version.items[a] = version;
        s.value.items[a] = value;
    }

    /// Undoes `setVar`s back to `vlog`'s length `log`: what the variables
    /// held where another side of a branch starts.
    fn rollback(w: *Walker, log: usize) void {
        const s = w.s;
        while (s.vlog.items.len > log) {
            const e = s.vlog.pop().?;
            s.version.items[e.v] = e.version;
            s.value.items[e.v] = e.value;
        }
    }

    fn instruction(w: *Walker, inst: Inst.Index) Allocator.Error!void {
        const ir = w.ir;
        const s = w.s;
        const ii = @backingInt(inst);
        const data = ir.instructions.items(.data)[ii];
        s.order.items[ii] = w.seq;
        w.seq += 1;
        const fresh = w.fresh;
        switch (ir.instructions.items(.tag)[ii]) {
            .add_with_overflow, .sub_with_overflow, .mul_with_overflow => w.fresh = inst,
            .cond_br, .switch_br, .loop, .br, .repeat => w.fresh = null,
            else => {},
        }
        switch (ir.instructions.items(.tag)[ii]) {
            .alloc => switch (s.kind.items[ii]) {
                .variable => {
                    s.version.items[ii] = w.tick();
                    s.value.items[ii] = .none;
                },
                .constant => s.value.items[ii] = .none,
                .other, .stored_once, .local, .field, .fields => {},
            },
            // A store changes only its own alloc: a variable's address
            // goes nowhere else (`classify`), so no other store, call, or
            // write through a pointer reaches it. The variable's next
            // version holds the stored value; an undefined value is
            // unknown, since two undefined values need not be equal.
            .store => {
                const p = data.bin_op.lhs.toIndex() orelse {
                    w.changeAt(.outer, none);
                    return w.forwardStore(data.bin_op.lhs, data.bin_op.rhs);
                };
                const pi = @backingInt(p);
                const v: Term = if (w.isUndef(data.bin_op.rhs)) .none else w.term(data.bin_op.rhs);
                switch (s.kind.items[pi]) {
                    .variable => {
                        try w.setVar(pi, w.tick(), v);
                        try s.stored.append(w.gpa, pi);
                    },
                    // Stored on one path, read after paths merge, it holds
                    // nothing known there (`merge`).
                    .constant => {
                        try w.setVar(pi, s.version.items[pi], v);
                        try s.stored.append(w.gpa, pi);
                    },
                    .other, .stored_once, .local, .field, .fields => {
                        try w.write(data.bin_op.lhs, v);
                        try w.forwardStore(data.bin_op.lhs, data.bin_op.rhs);
                    },
                }
            },
            .load => {
                s.loads.items[ii] = try w.loadTerm(inst, data);
                // The length a store wrote into the slice loaded, or a load
                // of its `len` field read (`loadTerm`); else its own, which
                // a later load of the `len` field reads. A volatile load's
                // length is its own: the next one may read another.
                const t = s.loads.items[ii];
                if (t.tag == .inst and Type.isSlice(w.ip, data.ty_op.ty) and !Type.ptrInfo(w.ip, w.ir.typeOf(data.ty_op.operand, w.ip)).flags.is_volatile) {
                    _ = s.load_lens.remove(t.a);
                    const own = w.lenOf(t).?;
                    const len = try w.numberOf(w.lenKey(w.term(data.ty_op.operand)), own);
                    if (!len.eql(own)) try s.load_lens.put(w.gpa, t.a, len);
                }
            },
            .block => {
                const x = ir.extraData(Ir.Block, data.ty_pl.payload);
                const insts = ir.bodySlice(x.end, x.data.body_len);
                const depth = s.facts.items.len;
                const from = s.stored.items.len;
                const clock = w.clock;
                try s.exits.append(w.gpa, .{
                    .block = inst,
                    .depth = @intCast(depth),
                    .is_bool = data.ty_pl.ty == .bool_type,
                    .is_int = data.ty_pl.ty != .bool_type and w.intInfo(inst.toRef()) != null,
                    .from = @intCast(from),
                    .nfrom = @intCast(s.numbers.log.items.len),
                    .vfrom = @intCast(s.vlog.items.len),
                    .stamp = w.stamp,
                    .clock = w.clock,
                    .seq = w.seq,
                    .writes = w.writes,
                });
                const path = w.path;
                try w.body(insts);
                const exit = s.exits.pop().?;
                w.dead = !exit.live and insts.len != 0 and ir.typeOfIndex(insts[insts.len - 1], w.ip) == .noreturn_type;
                w.path = path;
                if (exit.escaped) w.guard();
                s.facts.shrinkRetainingCapacity(depth);
                // A block exited by one `br` has its value. (A walk of it
                // under other assumptions may have left another.)
                s.canon.items[ii] = .none;
                if (exit.facts.count == 1 and data.ty_pl.ty != .void_type and data.ty_pl.ty != .noreturn_type)
                    s.canon.items[ii] = w.term(exit.operand);
                if (exit.is_bool) {
                    const start: u32 = @intCast(s.block_facts.items.len);
                    for (exit.cond) |c| try s.block_facts.appendSlice(w.gpa, s.cond_exit_facts.items[c.start..][0..c.len]);
                    try s.bool_blocks.put(w.gpa, ii, .{ .start = start, .len = .{ exit.cond[0].len, exit.cond[1].len } });
                }
                if (exit.is_int) try w.intBlock(ii, exit, insts);
                // A body whose only exit is the `br` to this block that ends
                // it ran every store at its top level before leaving, so
                // they hold after it; stores in nested bodies were merged
                // there. Any other shape merges.
                const last: ?Inst.Index = if (insts.len == 0) null else insts[insts.len - 1];
                const straight = exit.facts.count == 1 and last != null and
                    ir.instructions.items(.tag)[@backingInt(last.?)] == .br and
                    ir.instructions.items(.data)[@backingInt(last.?)].br.block_inst == inst;
                const closed = last != null and ir.typeOfIndex(last.?, w.ip) == .noreturn_type;
                if (exit.facts.count == 1 and exit.snap.count == 1 and closed and !straight) {
                    // Left only by its one `br` (the body does not end
                    // continuing): what held there holds after it, as a
                    // new version (a variable loaded in a loop there was
                    // the variable at the loop's entry, which a value
                    // names, not its version).
                    // Stores after it in the walk were on other paths.
                    w.mem = exit.snap_mem;
                    w.writes = exit.snap_writes;
                    try w.merge(from);
                    const v = w.tick();
                    for (s.snaps.items[exit.snap.start..][0..exit.snap.len]) |sn| try w.setVar(sn.v, v, sn.value);
                } else if (!straight) {
                    w.mergeMem(clock);
                    try w.merge(from);
                }
                // Values numbered in the body: a straight body ran its own
                // (those of the bodies nested in it are forgotten there);
                // a body left by one `br` ran those numbered on the way to
                // it; else none is known to have run.
                if (!straight) {
                    w.dropNumbers(exit.nfrom);
                    if (exit.facts.count == 1 and exit.nsnap.count == 1 and closed)
                        for (s.nsnaps.items[exit.nsnap.start..][0..exit.nsnap.len]) |n| {
                            _ = try w.numberOf(n.key, n.value);
                        };
                }
                // What held at every `br` to the block holds after it,
                // when those are its only exits: its body ends in an
                // instruction that does not continue.
                if (exit.facts.count != 0 and closed) try s.facts.appendSlice(w.gpa, s.exit_facts.items[exit.facts.start..][0..exit.facts.len]);
                // A walk of the block under other assumptions may have
                // left one.
                if (exit.is_int) _ = s.phis.remove(.{ .tag = .inst, .a = ii });
                if (exit.facts.count >= 2 and closed) for (s.joins.items[exit.joins.start..][0..exit.joins.len]) |j| try w.joined(ii, j);
            },
            // The body is walked once. Facts found in it are dropped at its
            // end: they held in one iteration, not before the next. Loads
            // in it of variables not stored since its entry are the
            // variable at the entry stamp, which no fact from before the
            // loop names, since a later store reaches them through the
            // back edge.
            //
            // Facts from before the loop on a variable it loads become
            // candidates at its start (`speculate`): the body is walked
            // assuming them, and they are kept if they hold again at every
            // `repeat`, by induction over the iterations. Otherwise every
            // decision of that walk is undone and the body walked again
            // without them.
            .loop => {
                const x = ir.extraData(Ir.Block, data.ty_pl.payload);
                const insts = ir.bodySlice(x.end, x.data.body_len);
                const depth = s.facts.items.len;
                const from = s.stored.items.len;
                const outer = w.stamp;
                const nlen = s.numbers.log.items.len;
                const ls = try w.loopInfo(inst, insts);
                // A write later in the loop reaches its start.
                w.newMem();
                w.writes.again(&ls.writes, 0, w.mem);
                // In a loop walked with candidates, only while the walk took
                // few steps: each level of nesting may walk it again.
                if ((w.spec == null or w.seq < max_walks * ir.instructions.len) and try w.speculate(inst, insts, &ls)) {
                    s.facts.shrinkRetainingCapacity(depth);
                    w.dropNumbers(nlen);
                    w.newMem();
                    try w.merge(from);
                    return;
                }
                w.stamp = w.tick();
                try w.pinInvariant(&ls, outer);
                try w.storesAhead(&ls);
                try w.body(insts);
                w.stamp = outer;
                s.facts.shrinkRetainingCapacity(depth);
                w.dropNumbers(nlen);
                w.newMem();
                try w.merge(from);
            },
            // A back edge of the loop walked with candidates: each must
            // hold for the variable's value here, the next iteration's
            // start (`repeatHolds`).
            .repeat => {
                w.escape(0);
                var spec = w.spec;
                while (spec) |sp| : (spec = sp.outer) if (sp.loop == data.repeat.loop_inst) {
                    for (s.cands.items[sp.first..][0..sp.n], 0..) |g, k| if (!w.repeatHolds(g)) {
                        sp.failed |= @as(u32, 1) << @intCast(k);
                    };
                };
            },
            .ret => w.escape(0),
            .br => {
                var k = s.exits.items.len;
                while (k > 0) {
                    k -= 1;
                    if (s.exits.items[k].block != data.br.block_inst) continue;
                    if (!w.dead) s.exits.items[k].live = true;
                    w.escape(k + 1);
                    break;
                }
                try w.exitTo(data.br.block_inst, data.br.operand);
                try w.result(data.br.block_inst, data.br.operand);
            },
            .cond_br => {
                const x = ir.extraData(Ir.CondBr, data.pl_op.payload);
                const then_body = ir.bodySlice(x.end, x.data.then_body_len);
                const else_body = ir.bodySlice(x.end + then_body.len, x.data.else_body_len);
                const cond = data.pl_op.operand;
                // Sema's own branches, and the user's (`if (!ok)
                // unreachable`, `std.debug.assert`) but under `-ffuzz`,
                // where they are coverage points.
                const check = cond.toIndex() != null and (!w.fuzz or @as(u32, @bitCast(x.data.cover)) == 0) and (isCold(ir, then_body) or isCold(ir, else_body));
                // A check is decided only when a fact proves which side
                // runs, and only toward the side that passes: the failing
                // side never becomes the only one. Otherwise each side
                // learns its condition (and the negation), and the stores
                // of the then side are forgotten before the else side.
                if (check) w.stats.checks += 1;
                const then_cold = isCold(ir, then_body);
                // A failing side that can break out leads to code after this,
                // where the value may have wrapped.
                const op = if (check and isPanic(ir, if (then_cold) then_body else else_body)) w.checkedOp(cond, then_cold, fresh) else null;
                const known = w.decide(cond);
                const fails = check and if (known) |c| isCold(ir, if (c) then_body else else_body) and !isCold(ir, if (c) else_body else then_body) else false;
                if (fails) try w.failing(inst, if (known.?) then_body else else_body);
                if (check) if (known) |c| if (!fails and !isCold(ir, if (c) then_body else else_body)) {
                    // The check passes (never decided toward its failure).
                    w.stats.proven += 1;
                    switch (ir.instructions.items(.tag)[@backingInt(cond.toIndex().?)]) {
                        .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq => {},
                        else => w.stats.proven_other += 1,
                    }
                    if (w.checked_op) |o| try w.wrap(o, o == fresh);
                    if (op) |o| s.exact.set(o);
                    try w.changing(ii);
                    ir.instructions.items(.data)[ii].pl_op.operand = .fromInterned(if (c) .bool_true else .bool_false);
                    return w.body(if (c) then_body else else_body);
                };
                // A check of `a and b` (a switch prong's range) with `a`
                // proven checks `b` alone.
                if (check) if (cond.toIndex()) |ci| if (ir.instructions.items(.tag)[@backingInt(ci)] == .bit_and) {
                    const both = ir.instructions.items(.data)[@backingInt(ci)].bin_op;
                    if (w.decide(both.lhs) == true) {
                        try w.changing(ii);
                        ir.instructions.items(.data)[ii].pl_op.operand = both.rhs;
                    } else if (w.decide(both.rhs) == true) {
                        try w.changing(ii);
                        ir.instructions.items(.data)[ii].pl_op.operand = both.lhs;
                    }
                };
                const depth = s.facts.items.len;
                const from = s.stored.items.len;
                const mem = w.mem;
                const writes = w.writes;
                const clock = w.clock;
                const log = s.vlog.items.len;
                const nlen = s.numbers.log.items.len;
                // Not in the failing side, which reads the wrapped value.
                if (op) |o| s.exact.setValue(o, !then_cold);
                const dead = w.dead;
                if (!check) w.guard();
                w.dead = dead or known == false;
                try w.assume(cond, true);
                try w.side(then_body);
                w.dead = dead or known == true;
                if (op) |o| s.exact.setValue(o, then_cold);
                s.facts.shrinkRetainingCapacity(depth);
                w.dropNumbers(nlen);
                // The other side does not see the stores of this one.
                w.rollback(log);
                w.mem = mem;
                w.writes = writes;
                try w.assume(cond, false);
                try w.side(else_body);
                if (op) |o| s.exact.set(o);
                s.facts.shrinkRetainingCapacity(depth);
                w.dropNumbers(nlen);
                w.mergeMem(clock);
                try w.merge(from);
            },
            // Each case, like each side of a `cond_br`, sees neither the
            // facts nor the stores of the others. A case knows the operand is
            // from its least item to its largest; the else body, that
            // it is none of the items and outside the ranges that reach an
            // end of its type.
            .switch_br => {
                const from = s.stored.items.len;
                const depth = s.facts.items.len;
                const mem = w.mem;
                const writes = w.writes;
                const clock = w.clock;
                const log = s.vlog.items.len;
                const nlen = s.numbers.log.items.len;
                const dead = w.dead;
                w.guard();
                const op = data.pl_op.operand;
                // A switch on an undefined value decides nothing.
                const info = if (w.isUndef(op)) null else w.intInfo(op);
                const t = w.term(op);
                var it = ir.switchCases(data.pl_op.payload);
                while (it.next()) |c| {
                    if (info) |i| if (w.caseBounds(c.items, c.ranges)) |r| {
                        if (r[0].eql(r[1])) {
                            try s.facts.append(w.gpa, fact(.cmp_eq, t, r[0], i));
                        } else {
                            try s.facts.append(w.gpa, fact(.cmp_gte, t, r[0], i));
                            try s.facts.append(w.gpa, fact(.cmp_lte, t, r[1], i));
                        }
                    };
                    w.dead = dead or if (info) |i| w.empty(t, i) else false;
                    try w.side(c.body);
                    s.facts.shrinkRetainingCapacity(depth);
                    w.dropNumbers(nlen);
                    w.rollback(log);
                    w.mem = mem;
                    w.writes = writes;
                }
                if (info) |i| {
                    const signed = i.signedness == .signed;
                    const min: i128 = if (signed) -(@as(i128, 1) << @intCast(i.bits - 1)) else 0;
                    const max: i128 = (@as(i128, 1) << @intCast(i.bits - @intFromBool(signed))) - 1;
                    var cases = ir.switchCases(data.pl_op.payload);
                    // At most 16, as few as an `else` usually needs.
                    while (cases.next()) |c| {
                        if (s.facts.items.len - depth >= 16) break;
                        for (c.items[0..@min(c.items.len, 16)]) |item| try s.facts.append(w.gpa, fact(.cmp_neq, t, w.term(item), i));
                        var k: usize = 0;
                        while (k < c.ranges.len) : (k += 2) {
                            const lo = w.term(c.ranges[k]);
                            const hi = w.term(c.ranges[k + 1]);
                            if (lo.isConst() and lo.value() == min) try s.facts.append(w.gpa, fact(.cmp_gt, t, hi, i));
                            if (hi.isConst() and hi.value() == max) try s.facts.append(w.gpa, fact(.cmp_lt, t, lo, i));
                        }
                    }
                }
                w.dead = dead or if (info) |i| w.empty(t, i) else false;
                try w.side(it.elseBody());
                s.facts.shrinkRetainingCapacity(depth);
                w.dropNumbers(nlen);
                w.mergeMem(clock);
                try w.merge(from);
            },
            .dbg_inline_begin => try s.frames.append(w.gpa, w.path),
            .dbg_inline_end => w.closeFrames(s.frames.items.len -| 1),
            // Writes through a pointer: into one place, or anywhere.
            .set_union_tag, .optional_payload_ptr_set, .errunion_payload_ptr_set => |tag| try w.write(if (tag == .set_union_tag) data.bin_op.lhs else data.ty_op.operand, .none),
            else => |tag| if (writesMemory(tag)) w.changeMem() else try w.number(inst, tag, data),
        }
    }

    /// Whether the facts leave `t` no value.
    fn empty(w: *const Walker, t: Term, info: Type.IntInfo) bool {
        const b = w.range(t, info);
        return b.lo > b.hi;
    }

    /// The least and the largest value of a switch's case, if all are
    /// constants.
    fn caseBounds(w: *const Walker, items: []const Inst.Ref, ranges: []const Inst.Ref) ?[2]Term {
        var r: ?[2]Term = null;
        for ([2][]const Inst.Ref{ items, ranges }) |list| for (list) |item| {
            const t = w.term(item);
            if (!t.isConst()) return null;
            if (r) |*x| {
                if (t.value() < x[0].value()) x[0] = t;
                if (t.value() > x[1].value()) x[1] = t;
            } else r = .{ t, t };
        };
        return r;
    }

    /// One side of a branch: a check's failing side without its memory
    /// changes (`coldBody`).
    fn side(w: *Walker, insts: []const Inst.Index) Allocator.Error!void {
        return if (isCold(w.ir, insts)) w.coldBody(insts) else w.body(insts);
    }

    /// Numbers a value an instruction that writes no memory computes: an
    /// instruction computing the same operation on equal operands (and
    /// for a load, from memory of the same version) computes the same
    /// value, so its term is the first one's. Rules that read an
    /// instruction's operands (`offset`, `plusOne`) then read the first
    /// one's, which are equal. Some values are simpler terms: `(a + b) -
    /// a` is `b` and `(x - c) + c` is `x`, wrapping or not, in one type.
    fn number(w: *Walker, inst: Inst.Index, tag: Inst.Tag, data: Inst.Data) Allocator.Error!void {
        const ir = w.ir;
        const ii = @backingInt(inst);
        var key: Key = .{ .tag = tag, .ty = .none, .x = 0, .a = .none, .b = .none };
        switch (tag) {
            .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor, .shl, .shr, .rem, .mod, .div_trunc, .div_floor, .array_elem_val, .min_int, .max_int => {
                key.ty = ir.typeOfIndex(inst, w.ip);
                key.a = w.term(data.bin_op.lhs);
                key.b = w.term(data.bin_op.rhs);
                if (w.simplify(tag, key.ty, key.a, key.b) orelse w.fold(tag, key.ty, key.a, key.b)) |t| {
                    w.s.canon.items[ii] = t;
                    return;
                }
            },
            // The operands' type decides what a compare compares.
            .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq => {
                key.ty = ir.typeOf(data.bin_op.lhs, w.ip);
                key.a = w.term(data.bin_op.lhs);
                key.b = w.term(data.bin_op.rhs);
            },
            .is_non_null, .is_non_err, .int_from_ptr, .int_from_bool => {
                key.ty = ir.typeOf(data.un_op, w.ip);
                key.a = w.term(data.un_op);
            },
            // Loads of memory: of the same version.
            .slice_elem_val => {
                if (Type.ptrInfo(w.ip, ir.typeOf(data.bin_op.lhs, w.ip)).flags.is_volatile) return;
                key.ty = ir.typeOfIndex(inst, w.ip);
                key.a = w.term(data.bin_op.lhs);
                key.b = w.term(data.bin_op.rhs);
                key.x = w.mem;
            },
            .struct_field_ptr, .struct_field_val => {
                const sf = ir.extraData(Ir.StructField, data.ty_pl.payload).data;
                key.ty = data.ty_pl.ty;
                // A field pointer is the struct's address and the field:
                // keyed by the struct type, not the field pointer's type,
                // which differs with the operand's constness
                // (`constBitcast`).
                if (tag == .struct_field_ptr) key.ty = Type.ptrInfo(w.ip, ir.typeOf(sf.operand, w.ip)).child;
                key.a = w.term(sf.operand);
                key.x = sf.index;
                // `(x - c) + c` is `x`, and `0 + 1` is 1.
                if (tag == .struct_field_val and sf.index == 0) if (sf.operand.toIndex()) |op| {
                    const wrapping: ?Inst.Tag = switch (ir.instructions.items(.tag)[@backingInt(op)]) {
                        .add_with_overflow => .add_wrap,
                        .sub_with_overflow => .sub_wrap,
                        .mul_with_overflow => .mul_wrap,
                        else => null,
                    };
                    if (wrapping) |wt| {
                        const bin = ir.extraData(Ir.Bin, ir.instructions.items(.data)[@backingInt(op)].ty_pl.payload).data;
                        const a = w.term(bin.lhs);
                        const b = w.term(bin.rhs);
                        if (w.simplify(wt, data.ty_pl.ty, a, b) orelse w.fold(wt, data.ty_pl.ty, a, b)) |t| {
                            w.s.canon.items[ii] = t;
                            return;
                        }
                    }
                };
            },
            .add_with_overflow, .sub_with_overflow, .mul_with_overflow, .slice, .ptr_add, .ptr_elem_ptr, .slice_elem_ptr => {
                const bin = ir.extraData(Ir.Bin, data.ty_pl.payload).data;
                key.ty = data.ty_pl.ty;
                key.a = w.term(bin.lhs);
                key.b = w.term(bin.rhs);
            },
            .slice_ptr, .optional_payload, .optional_payload_ptr, .unwrap_errunion_payload, .unwrap_errunion_err, .unwrap_errunion_payload_ptr, .bitcast, .trunc, .intcast, .not, .get_union_tag, .wrap_optional => {
                // A widening `intcast` is its operand (`term`).
                if (tag == .intcast and w.widens(inst.toRef(), data.ty_op.operand)) return;
                // A `bitcast` to the operand's own type is the operand (a
                // copy `forward.run` turned into the memory it copies).
                if (tag == .bitcast and (data.ty_op.ty == ir.typeOf(data.ty_op.operand, w.ip) or w.constBitcast(data.ty_op.ty, data.ty_op.operand) or w.tagBitcast(data.ty_op.ty, data.ty_op.operand))) {
                    w.s.canon.items[ii] = w.term(data.ty_op.operand);
                    return;
                }
                key.ty = data.ty_op.ty;
                key.a = w.term(data.ty_op.operand);
            },
            else => return,
        }
        // Two undefined values need not be equal.
        for ([2]Term{ key.a, key.b }) |t| if (t.tag == .interned and w.ip.keyTag(@fromBackingInt(t.a)) == .undef) return;
        const own: Term = .{ .tag = .inst, .a = ii };
        const first = try w.numberOf(key, own);
        w.s.canon.items[ii] = if (first.eql(own)) .none else first;
    }

    /// The term of the first instruction that computed the value `key`
    /// names on every path here, else `own`, which is then that first one.
    fn numberOf(w: *Walker, key: Key, own: Term) Allocator.Error!Term {
        return w.s.numbers.getOrAdd(w.gpa, key, own);
    }

    /// Forgets the values `numbers` added since its log had length `len`:
    /// where the walk goes next, their instructions may not have run.
    /// Knowledge about an instruction that holds only where it ran (an
    /// overflow operation's `exact`, its checked overflow bit) is then
    /// read only where it did: a later instruction is numbered as the
    /// first one only where the first one ran.
    fn dropNumbers(w: *Walker, len: usize) void {
        w.s.numbers.drop(len);
    }

    /// `a op b` (wrapping, in type `ty`) as a simpler term: `(a +% b) -% a`
    /// is `b`, and `(x -% c) +% c` is `x`, in two's complement, when the
    /// inner operation is of the same type (an overflow operation's value
    /// is the wrapped result).
    fn simplify(w: *const Walker, tag: Inst.Tag, ty: Index, a: Term, b: Term) ?Term {
        if (tag != .add_wrap and tag != .sub_wrap) return null;
        const inner = w.wrapOperands(a, ty) orelse return null;
        if (tag == .sub_wrap and inner.tag == .add_wrap) {
            if (inner.a.eql(b)) return inner.b;
            if (inner.b.eql(b)) return inner.a;
        }
        if (tag == .add_wrap and inner.tag == .sub_wrap and inner.b.eql(b)) return inner.a;
        return null;
    }

    /// `a op b` (wrapping, in type `ty`) of two constants, as a constant,
    /// when the exact result is within the type: then nothing wrapped. A
    /// count that starts at 0 and that unrolled code adds constants to
    /// (`inline for (fields) |f| n += 1`) is a constant at each step.
    fn fold(w: *const Walker, tag: Inst.Tag, ty: Index, a: Term, b: Term) ?Term {
        if (!a.isConst() or !b.isConst() or Type.class(w.ip, ty) != .int) return null;
        const info = Type.intInfo(w.ip, ty);
        if (info.bits > 64 or info.bits == 0) return null;
        const v = switch (tag) {
            .add_wrap => a.value() + b.value(),
            .sub_wrap => a.value() - b.value(),
            .mul_wrap => std.math.mul(i128, a.value(), b.value()) catch return null,
            else => return null,
        };
        const lim = limits(info);
        if (v < lim.lo or v > lim.hi) return null;
        return if (v >= 0) .konst(@intCast(v)) else .neg(@intCast(v));
    }

    /// For `t` the value of an overflow operation `tag` (or the wrapping
    /// operation `wrap` made of one) that cannot have wrapped (its check
    /// passed: `exact`), its operands' terms.
    fn exactOperands(w: *const Walker, t: Term, tag: Inst.Tag) ?[2]Term {
        if (t.tag != .inst) return null;
        const ir = w.ir;
        const data = ir.instructions.items(.data)[t.a];
        switch (ir.instructions.items(.tag)[t.a]) {
            .add_wrap, .sub_wrap, .mul_wrap => |wt| {
                const want: Inst.Tag = switch (tag) {
                    .add_with_overflow => .add_wrap,
                    .sub_with_overflow => .sub_wrap,
                    else => .mul_wrap,
                };
                if (!w.s.exact.isSet(t.a) or wt != want) return null;
                return .{ w.term(data.bin_op.lhs), w.term(data.bin_op.rhs) };
            },
            .struct_field_val => {
                const sf = ir.extraData(Ir.StructField, data.ty_pl.payload).data;
                const op = sf.operand.toIndex() orelse return null;
                if (sf.index != 0 or ir.instructions.items(.tag)[@backingInt(op)] != tag or !w.s.exact.isSet(@backingInt(op))) return null;
                const bin = ir.extraData(Ir.Bin, ir.instructions.items(.data)[@backingInt(op)].ty_pl.payload).data;
                return .{ w.term(bin.lhs), w.term(bin.rhs) };
            },
            else => return null,
        }
    }

    const WrapOp = struct { tag: Inst.Tag, a: Term, b: Term };

    /// For a term computed by an addition or subtraction of type `ty`
    /// (wrapping, or an overflow operation's value), the operation as
    /// wrapping and its operands' terms.
    fn wrapOperands(w: *const Walker, t: Term, ty: Index) ?WrapOp {
        if (t.tag != .inst) return null;
        const ir = w.ir;
        const data = ir.instructions.items(.data)[t.a];
        switch (ir.instructions.items(.tag)[t.a]) {
            .add_wrap, .sub_wrap => |tag| {
                if (ir.typeOf(data.bin_op.lhs, w.ip) != ty) return null;
                return .{ .tag = tag, .a = w.term(data.bin_op.lhs), .b = w.term(data.bin_op.rhs) };
            },
            .struct_field_val => {
                const sf = ir.extraData(Ir.StructField, data.ty_pl.payload).data;
                if (sf.index != 0 or data.ty_pl.ty != ty) return null;
                const op = sf.operand.toIndex() orelse return null;
                const tag: Inst.Tag = switch (ir.instructions.items(.tag)[@backingInt(op)]) {
                    .add_with_overflow => .add_wrap,
                    .sub_with_overflow => .sub_wrap,
                    else => return null,
                };
                const bin = ir.extraData(Ir.Bin, ir.instructions.items(.data)[@backingInt(op)].ty_pl.payload).data;
                return .{ .tag = tag, .a = w.term(bin.lhs), .b = w.term(bin.rhs) };
            },
            else => return null,
        }
    }

    /// A `br` to `block`: the facts that hold here hold after it, if they
    /// hold at its other `br`s too. Facts name values, not places (a
    /// variable's term has its version), so one that held at every `br`
    /// still holds after the block; a store after it makes a new version
    /// no fact names.
    fn exitTo(w: *Walker, block: Inst.Index, operand: Inst.Ref) Allocator.Error!void {
        const s = w.s;
        var k = s.exits.items.len;
        while (k > 0) {
            k -= 1;
            const e = &s.exits.items[k];
            if (e.block != block) continue;
            e.operand = operand;
            if (e.facts.count == 0 and s.stored.items.len - e.from <= 32) {
                e.snap = .{ .count = 1, .start = @intCast(s.snaps.items.len) };
                for (s.stored.items[e.from..]) |v| if (w.isVar(v) or s.kind.items[v] == .constant) try s.snaps.append(w.gpa, .{
                    .v = v,
                    .value = if (w.isVar(v)) w.varTerm(v) else s.value.items[v],
                });
                e.snap.len = @intCast(s.snaps.items.len - e.snap.start);
                e.snap_mem = w.mem;
                e.snap_writes = w.writes;
            }
            if (e.facts.count == 0 and s.numbers.log.items.len - e.nfrom <= 64) {
                e.nsnap = .{ .count = 1, .start = @intCast(s.nsnaps.items.len) };
                try s.nsnaps.appendSlice(w.gpa, s.numbers.log.items[e.nfrom..]);
                e.nsnap.len = @intCast(s.nsnaps.items.len - e.nsnap.start);
            }
            // A `bool` block: what held here, and what its value being
            // true (or false) adds, holds after it where it is true (or
            // false), if it held at every `br` that may exit it so.
            if (e.is_bool) {
                const truth = w.boolValue(operand);
                for ([2]bool{ false, true }) |t| if (truth == null or truth == t) {
                    const depth = s.facts.items.len;
                    try w.assume(operand, t);
                    const all = s.facts.items[e.depth..];
                    try w.meet(&s.cond_exit_facts, &s.exits.items[k].cond[@intFromBool(t)], all[all.len -| 16..]);
                    s.facts.shrinkRetainingCapacity(depth);
                };
            }
            // Only the facts found inside the block (those from before it
            // hold after it anyway), at most the 16 most recent.
            const all = s.facts.items[e.depth..];
            const inside = all[all.len -| 16..];
            try w.joinExit(k, operand);
            if (e.is_int) try w.intExit(k, operand, inside);
            try w.meet(&s.exit_facts, &s.exits.items[k].facts, inside);
            return;
        }
    }

    /// A `br` to block `exits[k]` with `operand`: joins what is known here
    /// of the block's value and of the variables stored in the block with
    /// what held at its other `br`s. Like `meet`'s, a span of `joins` is
    /// never written once made.
    fn joinExit(w: *Walker, k: usize, operand: Inst.Ref) Allocator.Error!void {
        const s = w.s;
        const e = s.exits.items[k];
        // This `br` leaves a loop in the block, so any store in the loop may
        // have run before it; or more were stored than are looked at below.
        if (w.stamp != e.stamp or s.stored.items.len - e.from > 32) s.exits.items[k].closed = true;
        if (!e.is_int and s.stored.items.len == e.from) return;
        const first = e.facts.count == 0;
        const start: u32 = @intCast(s.joins.items.len);
        // Those joined before.
        for (0..e.joins.len) |i| {
            var j = s.joins.items[e.joins.start + i];
            w.join(&j, &e, if (j.v == Join.own_value) w.term(operand) else w.varTerm(j.v));
            try s.joins.append(w.gpa, j);
        }
        if (first and e.is_int and !w.isUndef(operand))
            try s.joins.append(w.gpa, w.newJoin(&e, Join.own_value, w.intInfo(e.block.toRef()).?, w.term(operand)));
        // A variable first stored after the earlier `br`s held there what
        // it held at the block's start.
        if (!e.closed) {
            const stored = s.stored.items[e.from..];
            next: for (0..@min(stored.len, 32)) |i| {
                const v = stored[stored.len - 1 - i];
                if (!w.isVar(v) or s.joins.items.len - start >= 8) continue;
                for (s.joins.items[start..]) |j| if (j.v == v) continue :next;
                const info = w.varInfo(v) orelse continue;
                if (first) {
                    try s.joins.append(w.gpa, w.newJoin(&e, v, info, w.varTerm(v)));
                } else {
                    // The facts found in the block since hold on the path
                    // here, not at the earlier `br`s.
                    if (!w.heldBefore(&e, v)) continue;
                    const n = s.facts.items.len;
                    s.facts.items.len = e.depth;
                    var j = w.newJoin(&e, v, info, w.startTerm(&e, v));
                    s.facts.items.len = n;
                    w.join(&j, &e, w.varTerm(v));
                    try s.joins.append(w.gpa, j);
                }
            }
        }
        s.exits.items[k].joins = .{ .start = start, .len = @intCast(s.joins.items.len - start) };
    }

    /// What variable `v` held at the start of block `e`, on the path
    /// walked: what the first store since then replaced, else what it
    /// holds here.
    fn startTerm(w: *const Walker, e: *const Exit, v: u32) Term {
        const s = w.s;
        var st = w.stateAt(e, v);
        if (s.kind.items[v] == .field) {
            var p = v;
            while (w.placeOf(p)) |of| {
                p = of;
                st.newer(w.stateAt(e, p).version);
            }
            if (s.kind.items[p] != .local) st.newer(e.writes.outside(w.reachOf(p), p));
        }
        if (st.version <= e.stamp) return .{ .tag = .variable, .a = v, .b = e.stamp };
        return if (st.value.tag != .none) st.value else .{ .tag = .variable, .a = v, .b = st.version };
    }

    /// What `setVar` had set of `v` at the start of block `e`.
    fn stateAt(w: *const Walker, e: *const Exit, v: u32) VarState {
        const s = w.s;
        for (s.vlog.items[e.vfrom..]) |x| if (x.v == v) return x;
        return .{ .v = v, .version = s.version.items[v], .value = s.value.items[v] };
    }

    /// Whether variable `v`, first stored on this path to an exit of block
    /// `e`, held at the exits before what it held at the block's start: a
    /// variable does (or it would be in `joins`), and a field when no path
    /// walked since wrote what may be it, through another pointer or as
    /// part of a struct.
    fn heldBefore(w: *const Walker, e: *const Exit, v: u32) bool {
        const s = w.s;
        if (s.kind.items[v] != .field) return true;
        var p = v;
        while (w.placeOf(p)) |of| {
            p = of;
            if (std.mem.findScalar(u32, s.stored.items[e.from..], p) != null) return false;
        }
        return s.kind.items[p] == .local or w.writes_any.outside(w.reachOf(p), p) <= e.clock;
    }

    /// What is known of value `t` (of variable `v`, or `Join.own_value`) at
    /// the first `br` to `e`.
    fn newJoin(w: *const Walker, e: *const Exit, v: u32, info: Type.IntInfo, t: Term) Join {
        const r = w.joinRange(t, info);
        var j: Join = .{ .v = v, .info = info, .same = t, .phi = .{ .lo = r.lo, .hi = r.hi }, .consts = t.isConst() };
        if (info.signedness == .unsigned and !t.isConst()) w.nearest(&j.phi, e, t, 0);
        // Its relations to other values: from the facts found in the
        // block, a constant's from the constants they compare.
        const s = w.s;
        const all = s.facts.items[e.depth..];
        for (all[all.len -| 16..]) |f| {
            if (f.op == .ne or f.signed != (info.signedness == .signed)) continue;
            for ([2]bool{ true, false }) |left| {
                // `x op y`, or `y op x`.
                const x = if (left) f.a else f.b;
                const y = if (left) f.b else f.a;
                if (y.isConst() or !w.definedBefore(e, y)) continue;
                // A fact's type holds the value on its right.
                const bits: u8 = if (left) f.bits else @max(f.bits, @as(u8, @intCast(info.bits)));
                if (x.eql(t)) {
                    addRel(&j, .{ .op = if (f.op == .lt) .lt else .le, .left = left, .signed = f.signed, .bits = bits, .y = y });
                } else if (t.isConst() and x.isConst()) {
                    // Which case a value is in picks the constant (`switch
                    // (reg) { 3...9 => 3, 32...63 => 32 }`), so it is
                    // close to it.
                    if (j.phi.gap == null) j.phi.gap = w.gap(.{ .y = y, .lo = 0, .hi = 0 }, t, info);
                    // `t <= x <= y`, or `y <= x <= t`.
                    if (if (left) t.value() > x.value() else t.value() < x.value()) continue;
                    addRel(&j, .{ .op = if (f.op == .lt or t.value() != x.value()) .lt else .le, .left = left, .signed = f.signed, .bits = bits, .y = y });
                }
            }
        }
        // The loop's candidates on the variable, where they hold here too.
        for (s.cands.items) |g| if (g.kind == .upper and g.c == 0 and g.v == v and !g.y.isConst()) {
            const rel: Rel = .{ .op = g.op, .left = true, .signed = false, .bits = g.bits, .y = g.y };
            if (w.relates(t, rel, info)) addRel(&j, rel);
        };
        return j;
    }

    /// Whether `r` holds of `t`, a value of type `info`: compared as
    /// integers of a type that holds both.
    fn relates(w: *const Walker, t: Term, r: Rel, info: Type.IntInfo) bool {
        const f: Fact = .{ .op = r.op, .signed = r.signed, .bits = r.bits, .a = if (r.left) t else r.y, .b = if (r.left) r.y else t };
        return w.provesDirect(f, .{ .signedness = info.signedness, .bits = @max(r.bits, info.bits) }) == true;
    }

    fn addRel(j: *Join, r: Rel) void {
        if (j.n_rels == j.rels.len) return;
        for (j.rels[0..j.n_rels]) |o| if (std.meta.eql(o, r)) return;
        j.rels[j.n_rels] = r;
        j.n_rels += 1;
    }

    /// Keeps in `j` what holds of `t` too, its value at another `br` to
    /// `e`.
    fn join(w: *const Walker, j: *Join, e: *const Exit, t: Term) void {
        if (!j.same.eql(t)) j.same = .none;
        const r = w.joinRange(t, j.info);
        j.phi.lo = @min(j.phi.lo, r.lo);
        const largest = j.phi.hi;
        j.phi.hi = @max(j.phi.hi, r.hi);
        if (j.info.signedness == .unsigned) {
            if (j.consts and !t.isConst()) {
                // The constants before are at most `x + largest` for every
                // unsigned `x`, but at least none.
                w.nearest(&j.phi, e, t, @intCast(largest));
                j.phi.low = null;
            } else if (!j.consts) {
                var n: u8 = 0;
                for (j.phi.ups[0..j.phi.n_ups]) |u| if (w.above(t, u.x, 3)) |k| {
                    j.phi.ups[n] = .{ .x = u.x, .k = @max(u.k, k) };
                    n += 1;
                };
                j.phi.n_ups = n;
                if (j.phi.low) |*l| if (w.over(t, l.x, 3)) |k| {
                    l.k = @min(l.k, k);
                } else {
                    j.phi.low = null;
                };
            }
        }
        if (j.phi.gap) |old| {
            const g = w.gap(old, t, j.info);
            j.phi.gap = .{ .y = old.y, .lo = @min(old.lo, g.lo), .hi = @max(old.hi, g.hi) };
        }
        j.consts = j.consts and t.isConst();
        var n: u8 = 0;
        for (j.rels[0..j.n_rels]) |q| {
            if (!w.relates(t, q, j.info)) continue;
            j.rels[n] = q;
            n += 1;
        }
        j.n_rels = n;
    }

    /// The bounds of `g.y - t`, for `t` of type `info`, by their own.
    fn gap(w: *const Walker, g: Gap, t: Term, info: Type.IntInfo) Gap {
        const a = w.joinRange(g.y, .{ .signedness = info.signedness, .bits = 64 });
        const b = w.joinRange(t, info);
        return .{ .y = g.y, .lo = a.lo - b.hi, .hi = a.hi - b.lo };
    }

    /// The bounds of `a - b`, from theirs, `ra` and `rb`, from `b` as a
    /// merged value, and from the facts.
    fn lessRange(w: *const Walker, a: Term, b: Term, ra: Range, rb: Range) Range {
        var r: Range = .{ .lo = ra.lo - rb.hi, .hi = ra.hi - rb.lo };
        if (w.phi(b)) |p| if (p.gap) |g| if (g.y.eql(a)) {
            r = .{ .lo = @max(r.lo, g.lo), .hi = @min(r.hi, g.hi) };
        };
        // Known to be apart (`hi - lo` where `lo < hi`).
        if (r.lo < 1) for (w.recent()) |f| {
            if (f.op == .lt and f.a.eql(b) and f.b.eql(a)) r.lo = 1;
        };
        return r;
    }

    /// The bounds of `t` here; those of its type where the facts
    /// contradict each other (a path that never runs).
    fn joinRange(w: *const Walker, t: Term, info: Type.IntInfo) Range {
        const r = w.range(t, info);
        return if (r.hi < r.lo) limits(info) else r;
    }

    /// Sets the values known before `e` that unsigned `t` is near: the
    /// value it adds to, and one that is at most (the loop's `pair`).
    /// `least`, for the constants joined before.
    fn nearest(w: *const Walker, p: *Phi, e: *const Exit, t: Term, least: u64) void {
        var x = t;
        for (0..4) |_| {
            if (w.definedBefore(e, x)) break;
            x = w.addedTo(x) orelse return;
        } else return;
        if (x.isConst()) return;
        if (w.above(t, x, 3)) |k| {
            p.ups[p.n_ups] = .{ .x = x, .k = @max(k, least) };
            p.n_ups += 1;
        }
        if (w.over(t, x, 3)) |k| p.low = .{ .x = x, .k = k };
        for (w.s.cands.items) |g| if (g.kind == .pair and p.n_ups < p.ups.len and g.base.eql(x))
            if (w.above(t, g.y, 3)) |k| {
                p.ups[p.n_ups] = .{ .x = g.y, .k = @max(k, least) };
                p.n_ups += 1;
            };
    }

    /// Whether `t`, a value named on the path here, was computed before
    /// block `e` started. Then every path through the block has it. A
    /// value of one path only must not be compared with another path's:
    /// what is known of it holds where it was computed, and on the other
    /// path it may contradict what holds there.
    fn definedBefore(w: *const Walker, e: *const Exit, t: Term) bool {
        return switch (t.tag) {
            .none => false,
            .konst, .neg, .interned, .len_interned => true,
            .variable, .len_variable => t.b <= e.clock,
            .inst, .len_inst => w.s.order.items[t.a] < e.seq,
        };
    }

    /// The operands of an addition (wrapping or an overflow operation's
    /// value) of unsigned integers.
    fn sumOperands(w: *const Walker, t: Term) ?[2]Term {
        if (t.tag != .inst) return null;
        const ty = w.ir.typeOfIndex(@fromBackingInt(t.a), w.ip);
        if (Type.class(w.ip, ty) != .int) return null;
        const op = w.wrapOperands(t, ty) orelse return null;
        if (op.tag != .add_wrap or Type.intInfo(w.ip, ty).signedness == .signed) return null;
        return .{ op.a, op.b };
    }

    /// The operand of a sum or an exact difference that likely is the
    /// value before, or what `t` is a part of (`partOf`).
    fn addedTo(w: *const Walker, t: Term) ?Term {
        const p = w.sumOperands(t) orelse w.exactOperands(t, .sub_with_overflow) orelse {
            var buf: [2]Part = undefined;
            const parts = w.partOf(t, &buf);
            return if (parts.len == 0) null else parts[0].of;
        };
        return if (p[0].isConst()) p[1] else p[0];
    }

    /// The least `k` found with `t <= x + k`, for unsigned `t` and `x`: a
    /// constant is at most itself above any `x`; `a + b` at most the
    /// largest `b` above what bounds `a`, even when it wrapped, which
    /// makes it less; an exact `a - b` at most `a`; a part (`partOf`) at
    /// most the whole; and a merged value or a loop's `pair` what it is
    /// known to be near.
    fn above(w: *const Walker, t: Term, x: Term, depth: u8) ?u64 {
        if (t.eql(x)) return 0;
        if (t.isConst()) return if (t.value() >= 0) @intCast(t.value()) else null;
        if (depth == 0) return null;
        if (w.sumOperands(t)) |p| {
            const info = w.intInfo(@as(Inst.Index, @fromBackingInt(t.a)).toRef()) orelse return null;
            var least: ?u64 = null;
            for ([2][2]Term{ p, .{ p[1], p[0] } }) |q| {
                if (q[0].isConst()) continue;
                const k = w.above(q[0], x, depth - 1) orelse continue;
                const r = w.range(q[1], info);
                if (r.hi < r.lo) return null;
                least = @min(least orelse std.math.maxInt(u64), std.math.add(u64, k, @intCast(r.hi)) catch continue);
            }
            return least;
        }
        if (w.exactOperands(t, .sub_with_overflow)) |p| if (!p[0].isConst()) {
            const info = w.intInfo(@as(Inst.Index, @fromBackingInt(t.a)).toRef()) orelse return null;
            return if (info.signedness == .signed) null else w.above(p[0], x, depth - 1);
        };
        var buf: [2]Part = undefined;
        for (w.partOf(t, &buf)) |p| if (w.above(p.of, x, depth - 1)) |k| return k;
        if (w.phi(t)) |p| for (p.ups[0..p.n_ups]) |u| if (w.above(u.x, x, depth - 1)) |k| return std.math.add(u64, k, u.k) catch null;
        for (w.s.cands.items) |g| if (g.kind == .pair and g.base.eql(t) and !g.y.eql(t)) if (w.above(g.y, x, depth - 1)) |k| return k;
        return null;
    }

    /// The largest `k` found with `x + k <= t`, for unsigned `t` and `x`:
    /// through sums that did not wrap, and merged values.
    fn over(w: *const Walker, t: Term, x: Term, depth: u8) ?u64 {
        if (t.eql(x)) return 0;
        if (depth == 0) return null;
        if (w.exactOperands(t, .add_with_overflow)) |p| {
            const info = w.intInfo(@as(Inst.Index, @fromBackingInt(t.a)).toRef()) orelse return null;
            if (info.signedness == .signed) return null;
            for ([2][2]Term{ p, .{ p[1], p[0] } }) |q| {
                if (q[0].isConst()) continue;
                const k = w.over(q[0], x, depth - 1) orelse continue;
                const r = w.range(q[1], info);
                // An empty range: the facts contradict, so this code is
                // never reached. Its least value may be above any `u64`.
                if (r.hi < r.lo) return null;
                return std.math.add(u64, k, @intCast(r.lo)) catch null;
            }
            return null;
        }
        // Constants added with `+%` that a fact shows did not wrap (a
        // `for` loop's index).
        const o = w.offset(t, false);
        if (o.c != 0 and w.isExact(t, o)) return std.math.add(u64, w.over(o.x, x, depth - 1) orelse return null, o.c) catch null;
        if (w.phi(t)) |p| if (p.low) |l| return std.math.add(u64, w.over(l.x, x, depth - 1) orelse return null, l.k) catch null;
        return null;
    }

    /// What is known of `t` as a merged value.
    fn phi(w: *const Walker, t: Term) ?*const Phi {
        if (w.s.phis.count() == 0) return null;
        switch (t.tag) {
            .variable => {},
            .inst => if (w.ir.instructions.items(.tag)[t.a] != .block) return null,
            else => return null,
        }
        return w.s.phis.getPtr(t);
    }

    /// After block `ii`, left by at least two `br`s: what held of a value
    /// at each of them (`j`) holds of the merged one.
    fn joined(w: *Walker, ii: u32, j: Join) Allocator.Error!void {
        const s = w.s;
        const t: Term = if (j.v == Join.own_value) blk: {
            // One value at every `br`.
            if (j.same.tag != .none) {
                s.canon.items[ii] = j.same;
                return;
            }
            break :blk .{ .tag = .inst, .a = ii };
        } else blk: {
            if (j.same.tag != .none) return w.setVar(j.v, s.version.items[j.v], j.same);
            // `merge` gave it a new version.
            break :blk w.varTerm(j.v);
        };
        try s.phis.put(w.gpa, t, j.phi);
        for (j.rels[0..j.n_rels]) |r| try s.facts.append(w.gpa, .{
            .op = r.op,
            .signed = r.signed,
            .bits = r.bits,
            .a = if (r.left) t else r.y,
            .b = if (r.left) r.y else t,
        });
    }

    /// Sets `sp` to the facts that held at every exit counted in it and at
    /// this one (`inside`). The list only grows within a function: a span
    /// is never written once made, so a failed speculation restores the
    /// spans alone, and an exit from any enclosing block can make one.
    fn meet(w: *Walker, list: *std.ArrayList(Fact), sp: *Span, inside: []const Fact) Allocator.Error!void {
        const start = list.items.len;
        if (sp.count == 0) {
            try list.appendSlice(w.gpa, inside);
        } else {
            for (sp.start..sp.start + sp.len) |i| {
                const f = list.items[i];
                for (inside) |g| if (std.meta.eql(f, g)) {
                    try list.append(w.gpa, f);
                    break;
                };
            }
        }
        sp.start = @intCast(start);
        sp.len = @intCast(list.items.len - start);
        sp.count += 1;
    }

    /// Records a `br` to integer block `exits[k]` with `operand`: for
    /// any but a constant, what held there (`inside`) and what `numbers`
    /// added in the block, for `restoreExits`.
    fn intExit(w: *Walker, k: usize, operand: Inst.Ref, inside: []const Fact) Allocator.Error!void {
        const s = w.s;
        const e = &s.exits.items[k];
        e.ints += 1;
        if (e.ints > max_int_exits) return;
        const v = w.term(operand);
        var x: IntExit = .{ .value = v, .facts = .{}, .nums = .{}, .prev = e.last_int };
        if (!v.isConst()) {
            x.facts = .{ .count = 1, .start = @intCast(s.exit_facts.items.len), .len = @intCast(inside.len) };
            try s.exit_facts.appendSlice(w.gpa, inside);
            if (s.numbers.log.items.len - e.nfrom <= 64) {
                x.nums = .{ .count = 1, .start = @intCast(s.nsnaps.items.len), .len = @intCast(s.numbers.log.items.len - e.nfrom) };
                try s.nsnaps.appendSlice(w.gpa, s.numbers.log.items[e.nfrom..]);
            }
        }
        e.last_int = @intCast(s.int_exits.items.len);
        try s.int_exits.append(w.gpa, x);
    }

    /// After integer block `ii` is walked: keeps its exits for
    /// `restoreExits` when they are its only ones (its body does not
    /// continue), at most `max_int_exits`, and one is a constant, which a
    /// later fact may exclude.
    fn intBlock(w: *Walker, ii: u32, exit: Exit, insts: []const Inst.Index) Allocator.Error!void {
        const s = w.s;
        const ir = w.ir;
        const closed = insts.len != 0 and ir.typeOfIndex(insts[insts.len - 1], w.ip) == .noreturn_type;
        if (closed and exit.ints >= 2 and exit.ints <= max_int_exits and exit.ints == exit.facts.count) {
            var i = exit.last_int;
            for (0..exit.ints) |_| {
                const x = s.int_exits.items[i];
                if (x.value.isConst()) return s.int_blocks.put(w.gpa, ii, .{ .last = exit.last_int, .n = exit.ints });
                i = x.prev;
            }
        }
        // A walk of the body under other assumptions (`speculate`) may
        // have kept it.
        _ = s.int_blocks.remove(ii);
    }

    /// After fact `f`: when it bounds the value of an integer block
    /// (`intBlock`) so that it cannot be some constant exits' values,
    /// what held at every other exit holds here, and where one is left,
    /// the block's value is that exit's and what `numbers` added before
    /// it is known again. `f` is `b op k` or `k op b` for the block's
    /// value `b`, or the overflow bit of `b - k` (unsigned) being 0,
    /// which is `k <= b`.
    fn restoreExits(w: *Walker, f: Fact) Allocator.Error!void {
        const s = w.s;
        const ir = w.ir;
        var b: Term = f.a;
        var k: Term = f.b;
        var left = true;
        var op = f.op;
        if (!k.isConst()) {
            b = f.b;
            k = f.a;
            left = false;
        }
        if (!k.isConst() or b.tag != .inst) return;
        if (ir.instructions.items(.tag)[b.a] == .struct_field_val) {
            // `@subWithOverflow(b, k)[1] == 0`, unsigned: `k <= b`.
            if (f.op != .eq or !left or k.value() != 0) return;
            const sf = ir.extraData(Ir.StructField, ir.instructions.items(.data)[b.a].ty_pl.payload).data;
            const sub = sf.operand.toIndex() orelse return;
            if (sf.index != 1 or ir.instructions.items(.tag)[@backingInt(sub)] != .sub_with_overflow) return;
            const bin = ir.extraData(Ir.Bin, ir.instructions.items(.data)[@backingInt(sub)].ty_pl.payload).data;
            const info = w.intInfo(bin.lhs) orelse return;
            if (info.signedness == .signed) return;
            b = w.term(bin.lhs);
            k = w.term(bin.rhs);
            if (!k.isConst() or b.tag != .inst) return;
            left = false;
            op = .le;
        }
        const blk = s.int_blocks.get(b.a) orelse return;
        // The exits left.
        var left_exits: [max_int_exits]IntExit = undefined;
        var n: usize = 0;
        var i = blk.last;
        for (0..blk.n) |_| {
            const x = s.int_exits.items[i];
            i = x.prev;
            const possible = !x.value.isConst() or holdsConst(op, if (left) x.value.value() else k.value(), if (left) k.value() else x.value.value());
            if (possible) {
                // A constant exit left: nothing held there was kept.
                if (x.value.isConst()) return;
                left_exits[n] = x;
                n += 1;
            }
        }
        // None excluded, or none left (this path does not run).
        if (n == 0 or n == blk.n) return;
        // What held at every exit left.
        const first = left_exits[0].facts;
        for (s.exit_facts.items[first.start..][0..first.len]) |g| {
            for (left_exits[1..n]) |x| {
                if (for (s.exit_facts.items[x.facts.start..][0..x.facts.len]) |h| (if (std.meta.eql(g, h)) break true) else false) continue;
                break;
            } else try s.facts.append(w.gpa, g);
        }
        if (n != 1) return;
        const x = left_exits[0];
        if (x.nums.count != 0) for (s.nsnaps.items[x.nums.start..][0..x.nums.len]) |nm| {
            _ = try w.numberOf(nm.key, nm.value);
        };
        const info = w.intInfo(@as(Inst.Index, @fromBackingInt(b.a)).toRef()) orelse return;
        try s.facts.append(w.gpa, .{ .op = .eq, .signed = info.signedness == .signed, .bits = @intCast(info.bits), .a = b, .b = x.value });
    }

    /// The value of `bool` `r` if known: a constant, or decided by the facts.
    fn boolValue(w: *Walker, r: Inst.Ref) ?bool {
        if (r.toInterned()) |v| return if (v == .bool_true) true else if (v == .bool_false) false else null;
        return w.decide(r);
    }

    /// A `br` exiting `block` with `operand`: the bounds of the block's
    /// value.
    fn result(w: *Walker, block: Inst.Index, operand: Inst.Ref) Allocator.Error!void {
        // A `bool` value is 0 or 1, decided or not. (An integer's bounds
        // are its `Join`'s.)
        if (w.ir.typeOfIndex(block, w.ip) != .bool_type) return;
        const t: Term = if (w.boolValue(operand)) |b| .konst(@intFromBool(b)) else .none;
        const gop = try w.s.results.getOrPut(w.gpa, @backingInt(block));
        if (!t.isConst()) {
            gop.value_ptr.* = poisoned;
            return;
        }
        const v = t.value();
        if (!gop.found_existing) {
            gop.value_ptr.* = .{ .lo = v, .hi = v };
        } else if (gop.value_ptr.lo <= gop.value_ptr.hi) {
            gop.value_ptr.lo = @min(gop.value_ptr.lo, v);
            gop.value_ptr.hi = @max(gop.value_ptr.hi, v);
        }
    }

    const poisoned: Range = .{ .lo = 1, .hi = 0 };

    /// The value `r` is, as a term.
    fn term(w: *const Walker, r: Inst.Ref) Term {
        const ip = w.ip;
        if (r.toInterned()) |v| {
            const int = if (ip.keyTag(v) == .enum_tag) ip.keyPayload(.enum_tag, v).int else v;
            if (ip.keyTag(int) == .int) {
                if (ip.intValue(u64, int)) |k| return .konst(k);
                if (ip.intValue(i64, int)) |k| return .neg(k);
            }
            return .{ .tag = .interned, .a = @backingInt(v) };
        }
        const ir = w.ir;
        const i = r.toIndex().?;
        const data = ir.instructions.items(.data)[@backingInt(i)];
        switch (ir.instructions.items(.tag)[@backingInt(i)]) {
            // As the walk found it there (`loadTerm`).
            .load => {
                const t = w.s.loads.items[@backingInt(i)];
                if (t.tag != .none) return t;
            },
            // Equal slices have equal lengths; a `slice` has the length
            // it was made with.
            .slice_len => return w.lenOf(w.term(data.ty_op.operand)) orelse .{ .tag = .inst, .a = @backingInt(i) },
            // A widening cast of the same signedness keeps the value (terms
            // are values, not bit patterns; `Fact.bits` bounds them).
            .intcast => if (w.widens(r, data.ty_op.operand)) return w.term(data.ty_op.operand),
            else => {},
        }
        // As the first instruction that computed the same value (`number`).
        const c = w.s.canon.items[@backingInt(i)];
        if (c.tag != .none) return c;
        return .{ .tag = .inst, .a = @backingInt(i) };
    }

    /// The length of slice `t`.
    fn lenOf(w: *const Walker, t: Term) ?Term {
        const ir = w.ir;
        // The length a `slice` was made with (`asBytes`, `@ptrCast`).
        if (t.tag == .inst and ir.instructions.items(.tag)[t.a] == .slice)
            return w.term(ir.extraData(Ir.Bin, ir.instructions.items(.data)[t.a].ty_pl.payload).data.rhs);
        // The length a callee returns: its argument (`Ir.ret_lens`).
        if (w.retLenArg(t)) |arg| return w.term(arg);
        // The length a store wrote (`forwardStore`).
        if (t.tag == .inst) if (w.s.load_lens.get(t.a)) |len| return len;
        return switch (t.tag) {
            .inst => .{ .tag = .len_inst, .a = t.a },
            .variable => .{ .tag = .len_variable, .a = t.a, .b = t.b },
            .interned => .{ .tag = .len_interned, .a = t.a },
            else => null,
        };
    }

    /// What `numbers` holds the length of the slice at pointer `p` under,
    /// in the memory version here.
    fn lenKey(w: *const Walker, p: Term) Key {
        return .{ .tag = .slice_len, .ty = .none, .x = w.mem, .a = p, .b = .none };
    }

    /// After a store of `val` through `ptr`, which changed memory: when
    /// `ptr` is a slice's `len` field, a load of the slice has length
    /// `val` until memory changes again (`self.items.len = n` then
    /// `self.items[old..][0..k]`). In `numbers`, under the new memory
    /// version, so it goes where the store's path ends (`dropNumbers`).
    /// Other stores are not forwarded: recording every store cost 0.2-0.45%
    /// more compile instructions for no measured run-time win.
    fn forwardStore(w: *Walker, ptr: Inst.Ref, val: Inst.Ref) Allocator.Error!void {
        if (w.isUndef(val)) return;
        if (Type.ptrInfo(w.ip, w.ir.typeOf(ptr, w.ip)).flags.is_volatile) return;
        const p = w.slicePtr(ptr) orelse return;
        _ = try w.numberOf(w.lenKey(p), w.term(val));
    }

    /// The pointer to a slice whose `len` field `ptr` points to: of a field
    /// pointer instruction, or a constant field address
    /// (`&global.items.len`).
    fn slicePtr(w: *const Walker, ptr: Inst.Ref) ?Term {
        const ir = w.ir;
        const ip = w.ip;
        const slice_ptr: Inst.Ref = if (ptr.toIndex()) |pi| blk: {
            if (ir.instructions.items(.tag)[@backingInt(pi)] != .struct_field_ptr) return null;
            const sf = ir.extraData(Ir.StructField, ir.instructions.items(.data)[@backingInt(pi)].ty_pl.payload).data;
            if (sf.index != 1) return null;
            break :blk sf.operand;
        } else blk: {
            const c = ptr.toInterned().?;
            if (ip.keyTag(c) != .ptr) return null;
            const k = ip.keyPayload(.ptr, c);
            if (k.byte_offset != 0 or k.base != .field or k.base.field.index != 1) return null;
            break :blk .fromInterned(k.base.field.base);
        };
        if (!Type.isSlice(ip, Type.childType(ip, ir.typeOf(slice_ptr, ip)))) return null;
        return w.term(slice_ptr);
    }

    /// For `t` a call's result, or its error union's payload, where the
    /// callee returns slices of an argument's length (`Ir.ret_lens`):
    /// that argument at the call.
    fn retLenArg(w: *const Walker, t: Term) ?Inst.Ref {
        const ir = w.ir;
        if (ir.ret_lens.len == 0 or t.tag != .inst) return null;
        const tags = ir.instructions.items(.tag);
        const datas = ir.instructions.items(.data);
        var c = t.a;
        if (tags[c] == .unwrap_errunion_payload) {
            const u = w.term(datas[c].ty_op.operand);
            if (u.tag != .inst) return null;
            c = u.a;
        }
        if (tags[c] != .call) return null;
        const callee = datas[c].pl_op.operand.toInterned() orelse return null;
        for (ir.ret_lens) |r| if (r.callee == callee) {
            const x = ir.extraData(Ir.Call, datas[c].pl_op.payload);
            if (r.arg >= x.data.args_len) return null;
            return ir.refSlice(x.end, x.data.args_len)[r.arg];
        };
        return null;
    }

    /// Whether `intcast` `r` of `operand` widens it keeping its sign.
    fn widens(w: *const Walker, r: Inst.Ref, operand: Inst.Ref) bool {
        const from = w.intInfo(operand) orelse return false;
        const to = w.intInfo(r) orelse return false;
        return from.signedness == to.signedness and from.bits <= to.bits;
    }

    /// The term of load `inst` where the walk reaches it: a variable's
    /// value is its last store's when that store is in this iteration of
    /// the innermost loop and known; else the variable at its version,
    /// which changes at every store and merge; else, if no store reached
    /// it since the innermost loop's entry, the variable at that entry
    /// (`stamp`), since a store later in the loop reaches the entry through
    /// the back edge. A `*const` alloc holds the value stored, while no
    /// merge forgot it.
    fn loadTerm(w: *Walker, inst: Inst.Index, data: Inst.Data) Allocator.Error!Term {
        const s = w.s;
        const own: Term = .{ .tag = .inst, .a = @backingInt(inst) };
        if (data.ty_op.operand.toIndex()) |p| {
            const pi = @backingInt(p);
            switch (s.kind.items[pi]) {
                .variable => return w.varTerm(pi),
                // Only its own stores write it, which do not change `mem`.
                .constant => {
                    const v = s.value.items[pi];
                    return if (v.tag != .none) v else own;
                },
                .other, .stored_once, .local, .field, .fields => {},
            }
            if (w.ir.instructions.items(.tag)[pi] == .struct_field_ptr) {
                if (try w.constField(p, own)) |t| return t;
            }
        }
        // Other memory: a load of the same address and type from the same
        // version of memory (`mem`) reads the same value.
        if (Type.ptrInfo(w.ip, w.ir.typeOf(data.ty_op.operand, w.ip)).flags.is_volatile) return own;
        // A load of a slice's `len` field reads the length a load of the
        // whole slice has: the same bytes of one version of memory
        // (`self.items.len += 1` after `assert(self.items.len < n)`).
        const l = w.locOf(data.ty_op.operand);
        const field: ?u32 = if (l.place != none and s.kind.items[l.place] == .field) l.place else null;
        if (w.slicePtr(data.ty_op.operand)) |p| {
            const len = if (field) |v| w.lenOf(w.varTerm(v)) orelse own else own;
            return w.numberOf(w.lenKey(p), len);
        }
        const key: Key = .{ .tag = .load, .ty = data.ty_op.ty, .x = w.mem, .a = w.term(data.ty_op.operand), .b = .none };
        if (field) |v| if (l.exact) {
            const t = w.varTerm(v);
            // A slice whose length alone was stored has that length, which
            // `instruction` gives a load's own term.
            if (!t.eql(.{ .tag = .variable, .a = v, .b = t.b }) or s.numbers.get(w.lenKey(key.a)) == null) return w.numberOf(key, t);
        };
        return w.numberOf(key, own);
    }

    /// Whether `v` holds one value `setVar` tracks.
    fn isVar(w: *const Walker, v: u32) bool {
        return switch (w.s.kind.items[v]) {
            .variable, .field => true,
            else => false,
        };
    }

    /// The place `p` is a field of, unless `p` is a root.
    fn placeOf(w: *const Walker, p: u32) ?u32 {
        const s = w.s;
        switch (s.kind.items[p]) {
            .field, .fields => {},
            else => return null,
        }
        const sf = w.ir.extraData(Ir.StructField, w.ir.instructions.items(.data)[p].ty_pl.payload).data;
        return s.locs.items[@backingInt(sf.operand.toIndex().?)].place;
    }

    /// What is known of variable or field `v`: its version, or that of the
    /// last write that may have changed it.
    fn state(w: *const Walker, v: u32) VarState {
        const s = w.s;
        var st: VarState = .{ .v = v, .version = s.version.items[v], .value = s.value.items[v] };
        if (s.kind.items[v] != .field) return st;
        var p = v;
        while (w.placeOf(p)) |of| {
            p = of;
            st.newer(s.version.items[p]);
        }
        if (s.kind.items[p] != .local) st.newer(w.writes.outside(w.reachOf(p), p));
        return st;
    }

    /// Where pointer `ref` points.
    fn locOf(w: *Walker, ref: Inst.Ref) Loc {
        const s = w.s;
        const ir = w.ir;
        const i = @backingInt(ref.toIndex() orelse return .unresolved);
        if (i >= s.locs.items.len) return .unresolved;
        if (s.locs.items[i].place != none) return s.locs.items[i];
        const data = ir.instructions.items(.data)[i];
        // Any other pointer is a root.
        const l: Loc = switch (ir.instructions.items(.tag)[i]) {
            // A pointer stored once and loaded back (`self`).
            .load => blk: {
                const a = @backingInt(data.ty_op.operand.toIndex() orelse break :blk null);
                if (s.kind.items[a] != .constant) break :blk null;
                if (s.init_store.items[a] == none) break :blk null;
                const l = w.locOf(ir.instructions.items(.data)[s.init_store.items[a]].bin_op.rhs);
                break :blk if (l.place == none) null else l;
            },
            .bitcast => blk: {
                const op = data.ty_op.operand;
                if (data.ty_op.ty != ir.typeOf(op, w.ip) and !w.constBitcast(data.ty_op.ty, op)) break :blk null;
                const l = w.locOf(op);
                break :blk if (l.place == none) null else l;
            },
            .optional_payload_ptr, .unwrap_errunion_payload_ptr => blk: {
                var l = w.locOf(data.ty_op.operand);
                l.exact = false;
                break :blk if (l.place == none) null else l;
            },
            .struct_field_ptr => w.fieldLoc(i, ir.extraData(Ir.StructField, data.ty_pl.payload).data),
            else => null,
        } orelse .{ .root = i, .place = i, .exact = true };
        s.locs.items[i] = l;
        // A root's version is that of the last write of all of it.
        if (l.root == i) switch (s.kind.items[i]) {
            .other, .local => s.version.items[i] = 0,
            else => {},
        };
        return l;
    }

    fn fieldLoc(w: *Walker, i: u32, sf: Ir.StructField) ?Loc {
        const s = w.s;
        const ip = w.ip;
        const l = w.locOf(sf.operand);
        if (l.place == none) return null;
        // Only its own loads read a `*const` alloc (`constField`).
        switch (s.kind.items[l.root]) {
            .other, .local => {},
            else => return null,
        }
        const p = Type.ptrInfo(ip, w.ir.typeOf(sf.operand, ip));
        const plain = p.flags.size == .one and !p.flags.is_volatile and p.flags.address_space == .generic and p.packed_offset.host_size == 0;
        const disjoint = switch (ip.keyTag(p.child)) {
            .struct_type => !Type.isPackedStruct(ip, p.child),
            .tuple_type => true,
            else => false,
        };
        const part: Loc = .{ .root = l.root, .place = l.place, .exact = false };
        if (!l.exact or !plain or !disjoint) return part;
        const gop = s.places.getOrPut(w.gpa, .{ .of = l.place, .field = sf.index }) catch return part;
        if (!gop.found_existing) {
            gop.value_ptr.* = i;
            const child = Type.ptrInfo(ip, w.ir.instructions.items(.data)[i].ty_pl.ty).child;
            s.kind.items[i] = switch (ip.keyTag(child)) {
                .struct_type, .tuple_type => .fields,
                else => .field,
            };
            s.version.items[i] = 0;
            s.value.items[i] = .none;
        }
        return .{ .root = l.root, .place = gop.value_ptr.*, .exact = true };
    }

    /// A write through `ptr` of value `v`, `Term.none` when not known.
    fn write(w: *Walker, ptr: Inst.Ref, v: Term) Allocator.Error!void {
        const s = w.s;
        const l = w.locOf(ptr);
        if (l.place == none) return if (ptr.toIndex() == null) w.changeAt(.outer, none) else w.changeMem();
        if (s.kind.items[l.root] == .local) w.newMem() else w.changeAt(w.reachOf(l.root), l.root);
        try w.setVar(l.place, w.tick(), if (l.exact and s.kind.items[l.place] == .field) v else .none);
        try s.stored.append(w.gpa, l.place);
    }

    /// Whether the loop may write what `v` holds.
    fn loopStores(w: *const Walker, ls: *const LoopStored, v: u32) bool {
        return ls.has(v) or w.loopWrites(ls, v);
    }

    /// Whether the loop may write `v` other than by the stores to it that
    /// `ls` holds: a field, as part of a struct or through another root.
    fn loopWrites(w: *const Walker, ls: *const LoopStored, v: u32) bool {
        const s = w.s;
        if (s.kind.items[v] != .field) return false;
        var p = v;
        while (w.placeOf(p)) |of| {
            p = of;
            if (ls.has(p)) return true;
        }
        return s.kind.items[p] != .local and ls.writes.outside(w.reachOf(p), p) != 0;
    }

    /// Whether `v` is a variable or field that the loop stores, and every
    /// store to it is in `ls`, which candidates are guessed from.
    fn loopSteps(w: *const Walker, ls: *const LoopStored, v: u32) bool {
        return w.isVar(v) and ls.has(v) and !w.loopWrites(ls, v);
    }

    /// Whether a `bitcast` of pointer `op` to `ty` only adds `const`: the
    /// same address, read the same way.
    fn constBitcast(w: *const Walker, ty: Index, op: Inst.Ref) bool {
        var a = w.ip.keyAs(.ptr_type, w.ir.typeOf(op, w.ip)) orelse return false;
        const b = w.ip.keyAs(.ptr_type, ty) orelse return false;
        a.flags.is_const = true;
        return b.flags.is_const and std.meta.eql(a, b);
    }

    /// Whether a `bitcast` of `op` to `ty` is between an enum and its tag's
    /// type, which hold the same integers.
    fn tagBitcast(w: *const Walker, ty: Index, op: Inst.Ref) bool {
        const from = valueInfo(w.ip, w.ir.typeOf(op, w.ip)) orelse return false;
        return std.meta.eql(from, valueInfo(w.ip, ty) orelse return false);
    }

    /// What the field `sfp` points to holds, as `own` when first seen:
    /// in a `*const` alloc stored once, at any depth of fields, that field
    /// of the value stored to it, as `struct_field_val` numbers it, since
    /// nothing writes the alloc after its store. A field of a field is
    /// numbered through the inner field pointer, which stands for the
    /// inner field's value in the `struct_field_val` key only.
    fn constField(w: *Walker, sfp: Inst.Index, own: Term) Allocator.Error!?Term {
        const ir = w.ir;
        const data = ir.instructions.items(.data)[@backingInt(sfp)];
        const sf = ir.extraData(Ir.StructField, data.ty_pl.payload).data;
        const ty = Type.ptrInfo(w.ip, data.ty_pl.ty).child;
        // The pointer the field is in, as numbered: a pointer to it
        // stored to an alloc and loaded back (an inlined `*const`
        // parameter) is the same pointer.
        const base = w.term(sf.operand);
        if (base.tag != .inst) return null;
        const v: Term = v: {
            if (ir.instructions.items(.tag)[base.a] == .struct_field_ptr)
                break :v (try w.constField(@fromBackingInt(base.a), base)) orelse return null;
            const a = allocCast(ir, w.ip, @as(Inst.Index, @fromBackingInt(base.a)).toRef()) orelse return null;
            if (w.s.kind.items[a] != .constant) return null;
            break :v w.s.value.items[a];
        };
        if (v.tag == .none) return null;
        const t = try w.numberOf(.{ .tag = .struct_field_val, .ty = ty, .x = sf.index, .a = v, .b = .none }, own);
        return t;
    }

    /// What variable `pi` holds here (`loadTerm`).
    fn varTerm(w: *const Walker, pi: u32) Term {
        const st = w.state(pi);
        if (st.version > w.stamp) return if (st.value.tag != .none) st.value else .{ .tag = .variable, .a = pi, .b = st.version };
        return .{ .tag = .variable, .a = pi, .b = w.stamp };
    }

    fn isUndef(w: *const Walker, r: Inst.Ref) bool {
        const v = r.toInterned() orelse return false;
        return w.ip.keyTag(v) == .undef;
    }

    /// For `x + 1`, `x`. With `exact`, only an addition that cannot have
    /// wrapped: an overflow operation's value, which is read only after
    /// its check passed (or without safety, where overflow is illegal), or
    /// one `wrap` made from such. Without, also `+%`: `x + 1 <= y` from
    /// `x < y` needs no more, since `x < y <= max` keeps `x + 1` exact.
    fn plusOne(w: *const Walker, t: Term, exact: bool) ?Term {
        if (t.tag != .inst) return null;
        const ir = w.ir;
        const data = ir.instructions.items(.data)[t.a];
        const bin: Ir.Bin = switch (ir.instructions.items(.tag)[t.a]) {
            .add_wrap => if (exact and !w.s.exact.isSet(t.a)) return null else .{ .lhs = data.bin_op.lhs, .rhs = data.bin_op.rhs },
            .struct_field_val => blk: {
                const sf = ir.extraData(Ir.StructField, data.ty_pl.payload).data;
                const op = sf.operand.toIndex() orelse return null;
                if (sf.index != 0 or ir.instructions.items(.tag)[@backingInt(op)] != .add_with_overflow) return null;
                // `@addWithOverflow(x, 1)[0]` without a check wraps.
                if (exact and !w.s.exact.isSet(@backingInt(op))) return null;
                break :blk ir.extraData(Ir.Bin, ir.instructions.items(.data)[@backingInt(op)].ty_pl.payload).data;
            },
            else => return null,
        };
        const l = w.term(bin.lhs);
        const r = w.term(bin.rhs);
        if (r.isConst() and r.value() == 1) return l;
        if (l.isConst() and l.value() == 1) return r;
        return null;
    }

    /// `t` as `x + c`, through additions of a constant to an unsigned value
    /// of one type, at most 8 deep. With `exact`, only through additions
    /// that cannot have wrapped (as `plusOne`), so `t` is `x + c`. Without,
    /// also through `+%`: `t` is then `x + c` only where the caller shows
    /// `x + c` at most the maximum of `bits`, since every partial sum is
    /// at most the whole (the constants are not negative) and so none
    /// wrapped.
    fn offset(w: *const Walker, t: Term, exact: bool) Offset {
        const ir = w.ir;
        var o: Offset = .{ .x = t, .c = 0, .bits = 0 };
        for (0..8) |_| {
            if (o.x.tag != .inst) break;
            const data = ir.instructions.items(.data)[o.x.a];
            const bin: Ir.Bin = switch (ir.instructions.items(.tag)[o.x.a]) {
                .add_wrap => if (exact and !w.s.exact.isSet(o.x.a)) break else .{ .lhs = data.bin_op.lhs, .rhs = data.bin_op.rhs },
                .struct_field_val => blk: {
                    const sf = ir.extraData(Ir.StructField, data.ty_pl.payload).data;
                    const op = sf.operand.toIndex() orelse break;
                    if (sf.index != 0 or ir.instructions.items(.tag)[@backingInt(op)] != .add_with_overflow) break;
                    if (exact and !w.s.exact.isSet(@backingInt(op))) break;
                    break :blk ir.extraData(Ir.Bin, ir.instructions.items(.data)[@backingInt(op)].ty_pl.payload).data;
                },
                else => break,
            };
            const info = w.intInfo(bin.lhs) orelse break;
            if (info.signedness == .signed or (o.bits != 0 and info.bits != o.bits)) break;
            const l = w.term(bin.lhs);
            const r = w.term(bin.rhs);
            const k: u64, const rest = if (r.tag == .konst) .{ @intCast(r.value()), l } else if (l.tag == .konst) .{ @intCast(l.value()), r } else break;
            o.c = std.math.add(u64, o.c, k) catch break;
            o.bits = info.bits;
            o.x = rest;
        }
        return o;
    }

    /// Whether `x + d < y` (`.lt`) or `x + d <= y` (`.le`, when not the
    /// first) follows from a chain of facts, loop candidates and what is
    /// known of merged values, for any `y` when null. For a null `y` only
    /// facts of types at most `bits` wide count: `x + d` is then at most
    /// a value of that type, and so at most its maximum.
    ///
    /// Each step keeps a value `t` and a `k` with `x + k <= t`, starting
    /// from `x` and 0, as integers of any size: from a fact `t + c <= z`
    /// follows `x + (k + c) <= z`, and from `t + c < z` `x + (k + c + 1)
    /// <= z`, integers being whole. The fact's left side must be `t + c`
    /// exactly (`offset`): after a sum that wrapped, `t + c` is above it.
    /// So `x + d <= y` is `d <= k` where `t` is `y`, and `<` is `d < k`.
    /// The chain's facts compare values of one signedness, and steps other
    /// than facts and equalities are of unsigned values only.
    ///
    /// Where `y` is `z - c` and did not wrap, `x + d <= y` is also `x + (d +
    /// c) <= z` (`j <= s.len - 1` from `j < s.len`), and where it is `z +
    /// c`, `x + (d - c) <= z` (`start <= end + 1` from `start <= end`).
    fn bound(w: *const Walker, x: Term, d: u64, y: ?Term, bits: u16) ?Op {
        if (w.chain(x, d, y, bits, false)) |op| return op;
        const b = y orelse return null;
        if (w.exactOperands(b, .sub_with_overflow)) |p| {
            if (p[1].tag != .konst) return null;
            return w.chain(x, std.math.add(u64, d, @intCast(p[1].value())) catch return null, p[0], bits, false);
        }
        const o = w.offset(b, true);
        if (o.c == 0) return null;
        if (d >= o.c) return w.chain(x, d - o.c, o.x, bits, false);
        return if (w.chain(x, 0, o.x, bits, false) != null) .lt else null;
    }

    /// The values a chain goes through, `x` included: each is compared
    /// with every recent fact once, so a chain costs at most this many
    /// passes over them, and has at most one fact less.
    const max_chain = 6;

    fn chain(w: *const Walker, x: Term, d: u64, y: ?Term, bits: u16, signed: bool) ?Op {
        const Link = struct { t: Term, k: i128 };
        const Links = struct {
            buf: [max_chain]Link = undefined,
            n: usize = 0,

            const Self = @This();

            fn add(l: *Self, t: Term, k: i128) void {
                if (l.n == max_chain or t.tag == .none or t.isConst()) return;
                // A chain back to a value adds nothing to it.
                for (l.buf[0..l.n]) |o| if (o.t.eql(t) and o.k >= k) return;
                l.buf[l.n] = .{ .t = t, .k = k };
                l.n += 1;
            }
        };
        var links: Links = .{};
        links.buf[0] = .{ .t = x, .k = 0 };
        links.n = 1;
        var best: ?Op = null;
        var at: usize = 0;
        while (at < links.n) : (at += 1) {
            const l = links.buf[at];
            if (y) |b| if (at != 0 and l.t.eql(b) and l.k >= d) {
                if (l.k > d) return .lt;
                best = .le;
            };
            for (w.recent()) |g| {
                if (g.signed != signed or g.op == .ne) continue;
                for ([2]bool{ true, false }) |forward| {
                    if (!forward and g.op != .eq) break;
                    const left = if (forward) g.a else g.b;
                    const z = if (forward) g.b else g.a;
                    const o: Offset = if (signed) .{ .x = left, .c = 0, .bits = 0 } else w.offset(left, true);
                    // A constant `x` is at most `t + x` for any unsigned `t`
                    // (`0 < n` from `i < n`).
                    const c: i128 = if (o.x.eql(l.t)) o.c else if (at == 0 and !signed and x.tag == .konst) @as(i128, o.c) - x.value() else continue;
                    const k = l.k + c + @intFromBool(g.op == .lt);
                    if (y == null) {
                        if (k >= d and (bits == 0 or g.bits <= bits)) return if (k > d) .lt else .le;
                    } else if (z.eql(y.?) and k >= d) {
                        if (k > d) return .lt;
                        best = .le;
                    }
                    links.add(z, k);
                }
            }
            if (signed) continue;
            for (w.s.cands.items) |g| switch (g.kind) {
                .upper => {
                    const c: i128 = if (g.base.eql(l.t)) g.c else if (at == 0 and x.tag == .konst) @as(i128, g.c) - x.value() else continue;
                    const k = l.k + c + @intFromBool(g.op == .lt);
                    if (y == null) {
                        if (k >= d and (bits == 0 or g.bits <= bits)) return if (k > d) .lt else .le;
                    } else if (g.y.eql(y.?) and k >= d) {
                        if (k > d) return .lt;
                        best = .le;
                    }
                    links.add(g.y, k);
                },
                .pair => if (g.base.eql(l.t)) links.add(g.y, l.k),
                .lower, .stride, .sum => {},
            };
            if (w.phi(l.t)) |p| for (p.ups[0..p.n_ups]) |u| links.add(u.x, l.k - u.k);
            // `t` is at most, or below, what it is a part of; and at most
            // `z` when it is `a + b` with `b` at most `z - a`.
            var buf: [2]Part = undefined;
            for (w.partOf(l.t, &buf)) |p| links.add(p.of, l.k + @intFromBool(p.less));
            if (w.sumOperands(l.t)) |p| for ([2][2]Term{ p, .{ p[1], p[0] } }) |q| if (w.room(q[0], q[1])) |r|
                links.add(r.of, l.k + @intFromBool(r.less));
            // `z - t` did not wrap and is at least `c`, so `t + c <= z`
            // (`end < len` after `len - end != 0`).
            for (w.recent()) |g| for ([2]Term{ g.a, g.b }) |f| {
                const p = w.exactOperands(f, .sub_with_overflow) orelse continue;
                if (!p[1].eql(l.t)) continue;
                const info = w.intInfo(@as(Inst.Index, @fromBackingInt(f.a)).toRef()) orelse continue;
                const least = w.rangeIn(f, info, 0);
                if (least.lo > least.hi) continue;
                const k = l.k + least.lo;
                if (y == null and k >= d and (bits == 0 or info.bits <= bits)) return if (k > d) .lt else .le;
                links.add(p[0], k);
            };
            // `t` is `z - c`, exact, so `t + c <= z` (`for (1..n) |j|`
            // counts to `n - 1`, and `j` is that count plus one); or `z +
            // c`, or less when that wrapped.
            if (w.exactOperands(l.t, .sub_with_overflow)) |p| {
                if (p[1].tag == .konst) links.add(p[0], l.k + p[1].value()) else links.add(p[0], l.k);
            } else {
                const o = w.offset(l.t, false);
                if (o.c != 0) links.add(o.x, l.k - o.c);
            }
        }
        return best;
    }

    /// A value another is at most, or below (`less`).
    const Part = struct { of: Term, less: bool, bits: u16 };

    /// The values unsigned `t` is at most by how it is computed: `a / b`
    /// and `a >> b` at most `a`, and below it when `a` is at least 1 and
    /// what divides it at least 2; `a % b` at most `a`; `a & b` and
    /// `@min(a, b)` at most either.
    fn partOf(w: *const Walker, t: Term, buf: *[2]Part) []const Part {
        if (t.tag != .inst) return &.{};
        const ir = w.ir;
        const tag = ir.instructions.items(.tag)[t.a];
        switch (tag) {
            .div_trunc, .div_floor, .shr, .rem, .mod, .bit_and, .min_int => {},
            else => return &.{},
        }
        const bin = ir.instructions.items(.data)[t.a].bin_op;
        const info = w.intInfo(bin.lhs) orelse return &.{};
        if (info.signedness == .signed) return &.{};
        const a = w.term(bin.lhs);
        const b = w.term(bin.rhs);
        buf[0] = .{ .of = a, .less = false, .bits = info.bits };
        buf[1] = .{ .of = b, .less = false, .bits = info.bits };
        switch (tag) {
            .bit_and, .min_int => return buf,
            .rem, .mod => {},
            else => {
                const least: i128 = if (tag == .shr) 1 else 2;
                const by = w.rangeIn(b, w.intInfo(bin.rhs) orelse return buf[0..1], 1);
                buf[0].less = by.lo >= least and w.rangeIn(a, info, 1).lo >= 1;
            },
        }
        return buf[0..1];
    }

    /// The `z` with `a + b` at most it, or below: when `b` is, or a fact
    /// or `partOf` puts it at most, a difference `z - a` that did not wrap
    /// (`n - i` for `i + b` after `b < n - i`, and `lo + (hi - lo) / 2`).
    fn room(w: *const Walker, a: Term, b: Term) ?Part {
        if (w.lessThis(b, a)) |z| return z;
        var buf: [2]Part = undefined;
        for (w.partOf(b, &buf)) |p| if (w.lessThis(p.of, a)) |z| return .{ .of = z.of, .less = p.less, .bits = z.bits };
        for (w.recent()) |g| {
            if (g.signed or g.op == .ne) continue;
            const d = if (g.a.eql(b)) g.b else if (g.op == .eq and g.b.eql(b)) g.a else continue;
            if (w.lessThis(d, a)) |z| return .{ .of = z.of, .less = g.op == .lt, .bits = z.bits };
        }
        return null;
    }

    /// Whether a fact puts signed `a` at most (`most`), or at least, a signed
    /// difference `z - b` (`widens` keeps signedness) of at most `bits` bits
    /// that did not wrap: `a + b` is then at most, or at least, `z`.
    fn signedRoom(w: *const Walker, a: Term, b: Term, bits: u16, most: bool) bool {
        for (w.recent()) |g| {
            if (!g.signed or g.op == .ne) continue;
            for ([2][2]Term{ .{ g.a, g.b }, .{ g.b, g.a } }, 0..) |q, i| {
                // `q[0] <= q[1]` as written, `q[1] <= q[0]` swapped.
                if (!q[0].eql(a) or (g.op != .eq and (i == 0) != most)) continue;
                const p = w.exactOperands(q[1], .sub_with_overflow) orelse continue;
                if (!p[1].eql(b)) continue;
                const info = w.intInfo(@as(Inst.Index, @fromBackingInt(q[1].a)).toRef()) orelse continue;
                if (info.bits <= bits) return true;
            }
        }
        return false;
    }

    /// For unsigned `d` as `z - a` that did not wrap, `z`, of `bits`.
    fn lessThis(w: *const Walker, d: Term, a: Term) ?Part {
        if (d.tag != .inst) return null;
        const ir = w.ir;
        switch (ir.instructions.items(.tag)[d.a]) {
            .struct_field_val, .sub_wrap => {},
            else => return null,
        }
        const info = w.intInfo(@as(Inst.Index, @fromBackingInt(d.a)).toRef()) orelse return null;
        if (info.signedness == .signed) return null;
        const z = if (w.exactOperands(d, .sub_with_overflow)) |p| (if (p[1].eql(a)) p[0] else return null) else blk: {
            const op = w.wrapOperands(d, ir.typeOfIndex(@fromBackingInt(d.a), w.ip)) orelse return null;
            if (op.tag != .sub_wrap or !op.b.eql(a)) return null;
            if (!w.holds(.{ .op = .le, .signed = false, .bits = @intCast(info.bits), .a = a, .b = op.a })) return null;
            break :blk op.a;
        };
        return .{ .of = z, .less = false, .bits = info.bits };
    }

    /// Whether unsigned `f`, `a < b` or `a <= b`, follows by `bound` from
    /// `a` as `x + d` (`offset`; no addition in it wrapped, since `bound`
    /// shows `x + d` within its type), or holds as `x + c <= x + d` (`<`
    /// when `c < d`) with `a` and `b` exactly those (`isExact`).
    fn offsetHolds(w: *const Walker, f: Fact) bool {
        if (f.op != .lt and f.op != .le) return false;
        if (f.signed) return if (w.chain(f.a, 0, f.b, 0, true)) |op| f.op == .le or op == .lt else false;
        const a = w.offset(f.a, false);
        if (w.bound(a.x, a.c, f.b, a.bits)) |op| if (f.op == .le or op == .lt) return true;
        const b = w.offset(f.b, false);
        if (!a.x.eql(b.x) or a.c > b.c or (f.op == .lt and a.c == b.c)) return false;
        return w.isExact(f.a, a) and w.isExact(f.b, b);
    }

    /// Whether `t` is exactly `o`, its `offset`: no addition in it can have
    /// wrapped, or `bound` shows the sum within its type.
    fn isExact(w: *const Walker, t: Term, o: Offset) bool {
        if (o.c == 0) return true;
        const e = w.offset(t, true);
        return (e.x.eql(o.x) and e.c == o.c) or w.bound(o.x, o.c, null, o.bits) != null;
    }

    /// For a loop about to be walked, candidate facts at its start: each
    /// unsigned `x + c < y` (or `<=`) before it, its left side exactly `x +
    /// c` (`offset`), with `x` what a variable holds there. In the body,
    /// loads of the variable not after a store are the variable at the
    /// loop's entry stamp, which the candidate names. Walks the body
    /// assuming them (`spec`), and where some did not hold at every
    /// `repeat`, undoes what that walk changed and walks it again with the
    /// others; returns whether a walk's candidates all held.
    fn speculate(w: *Walker, loop: Inst.Index, insts: []const Inst.Index, ls: *const LoopStored) Allocator.Error!bool {
        const s = w.s;
        const gpa = w.gpa;
        const stamp = w.tick();
        const first = s.cands.items.len;
        defer s.cands.shrinkRetainingCapacity(first);
        // A variable the loop does not store keeps its value (`pinInvariant`),
        // so facts on it hold in the loop without being candidates.
        for (w.recent()) |g| {
            if (g.signed or (g.op != .lt and g.op != .le)) continue;
            const o = w.offset(g.a, true);
            const v = w.variableOf(o.x) orelse continue;
            if (!w.loopSteps(ls, v)) continue;
            try s.cands.append(gpa, .{ .v = v, .base = .{ .tag = .variable, .a = v, .b = stamp }, .c = o.c, .op = g.op, .bits = g.bits, .y = g.b });
            if (s.cands.items.len - first == 8) break;
        }
        // An unsigned variable's largest value before the loop, when the
        // loop only stores to it what is likely no larger (`shrinks`): a
        // count down (`index -= 2`) or a mask (`idx & mask`).
        const st = s.stored.items;
        for (0..@min(st.len, 16)) |j| {
            if (s.cands.items.len - first >= 12) break;
            const v = st[st.len - 1 - j];
            if (!w.loopSteps(ls, v)) continue;
            if (for (s.cands.items[first..]) |g| (if (g.v == v) break true) else false) continue;
            const info = w.varInfo(v) orelse continue;
            if (info.signedness == .signed) continue;
            const r = w.range(w.varTerm(v), info);
            // An empty range: the facts contradict, so the loop is never
            // reached (code after a checked sub that always overflows).
            if (r.hi < r.lo) continue;
            const hi = r.hi;
            if (hi >= limits(info).hi or !w.shrinks(insts, v, hi)) continue;
            try s.cands.append(gpa, .{ .v = v, .base = .{ .tag = .variable, .a = v, .b = stamp }, .c = 0, .op = .le, .bits = @intCast(info.bits), .y = .konst(@intCast(hi)) });
        }
        // An unsigned variable's constant least value before the loop
        // (`16 <= i` after `while (i < 16)`), and the remainder of its
        // value before the loop by the steps it changes by, when the loop
        // only stores to it what is likely no smaller (`LoopVar.grows`): a count
        // up (`i += 4`).
        for (w.recent()) |g| {
            if (s.cands.items.len - first >= 12) break;
            if (g.signed or (g.op != .lt and g.op != .le) or !g.a.isConst()) continue;
            const v = w.variableOf(g.b) orelse continue;
            if (!g.b.eql(w.varTerm(v)) or !w.loopSteps(ls, v)) continue;
            if (for (s.cands.items[first..]) |c| (if (c.v == v and c.kind == .lower) break true) else false) continue;
            if (!ls.all) if (ls.find(v)) |lv| if (!lv.grows) continue;
            if (ls.all) continue;
            try s.cands.append(gpa, .{ .kind = .lower, .v = v, .base = .{ .tag = .variable, .a = v, .b = stamp }, .c = 0, .op = g.op, .bits = g.bits, .y = g.a });
        }
        for (0..@min(st.len, 16)) |j| {
            if (s.cands.items.len - first >= 12) break;
            const v = st[st.len - 1 - j];
            if (!w.loopSteps(ls, v)) continue;
            const t = w.varTerm(v);
            if (t.tag != .konst) continue;
            const info = w.varInfo(v) orelse continue;
            if (info.signedness == .signed) continue;
            if (for (s.cands.items[first..]) |c| (if (c.v == v and c.kind == .stride) break true) else false) continue;
            if (ls.all) continue;
            const m = stride(ls.find(v) orelse continue, t.value());
            if (m < 2) continue;
            try s.cands.append(gpa, .{ .kind = .stride, .v = v, .base = .{ .tag = .variable, .a = v, .b = stamp }, .c = m, .op = .eq, .bits = @intCast(info.bits), .y = .konst(@intCast(@mod(t.value(), m))) });
        }
        // What a variable the loop only makes less, or may, held before
        // (`hi = mid` in a binary search of `s[0..hi]`).
        if (!ls.all) for (ls.vars[0..ls.n]) |*lv| {
            if (s.cands.items.len - first >= 12) break;
            // Not one that only adds to it.
            if (lv.inner or (lv.copy == null and lv.total != std.math.maxInt(u64)) or !w.loopSteps(ls, lv.v)) continue;
            if (std.mem.findScalar(u32, st[st.len -| 16..], lv.v) == null) continue;
            const info = w.varInfo(lv.v) orelse continue;
            const t = w.varTerm(lv.v);
            if (info.signedness == .signed or t.isConst() or t.tag == .none) continue;
            try s.cands.append(gpa, .{ .v = lv.v, .base = .{ .tag = .variable, .a = lv.v, .b = stamp }, .c = 0, .op = .le, .bits = @intCast(info.bits), .y = t });
        };
        // What a variable the loop only makes greater, or may, held before
        // (`s[start..end]` after `end = start; while (f(end)) end += 1`).
        if (!ls.all) for (ls.vars[0..ls.n]) |*lv| {
            if (s.cands.items.len - first >= 12) break;
            if (lv.inner or !lv.grows or !w.loopSteps(ls, lv.v)) continue;
            if (std.mem.findScalar(u32, st[st.len -| 16..], lv.v) == null) continue;
            const info = w.varInfo(lv.v) orelse continue;
            const t = w.varTerm(lv.v);
            if (info.signedness == .signed or t.tag == .none or (t.isConst() and t.value() == 0)) continue;
            if (for (s.cands.items[first..]) |c| (if (c.v == lv.v and c.kind == .lower) break true) else false) continue;
            try s.cands.append(gpa, .{ .kind = .lower, .v = lv.v, .base = .{ .tag = .variable, .a = lv.v, .b = stamp }, .c = 0, .op = .le, .bits = @intCast(info.bits), .y = t });
        };
        // `i <= n` where the loop runs while `i < n` (or `i != n`), which
        // holds where it ends too: with `count <= i`, `out[0..count]` after
        // it is in bounds.
        if (w.loopLimit(insts, ls)) |l| if (s.cands.items.len - first < 12) {
            const info = w.varInfo(l.v).?;
            const bits: u8 = @intCast(@max(info.bits, l.bits));
            const known = for (s.cands.items[first..]) |g| {
                if (g.v == l.v and g.kind == .upper and g.op == .le and g.y.eql(l.y)) break true;
            } else false;
            if (!known and w.provesDirect(.{ .op = .le, .signed = false, .bits = bits, .a = w.varTerm(l.v), .b = l.y }, .{ .signedness = .unsigned, .bits = bits }) == true)
                try s.cands.append(gpa, .{ .v = l.v, .base = .{ .tag = .variable, .a = l.v, .b = stamp }, .c = 0, .op = .le, .bits = bits, .y = l.y });
        };
        try w.counters(ls, stamp, first);
        for (0..3) |_| {
            if (s.cands.items.len - first == 0) return false;
            const failed = try w.speculateOnce(loop, insts, ls, first);
            if (failed == 0) return true;
            // Those that held may have because of those that did not.
            const again = w.tick();
            var n = first;
            for (s.cands.items[first..], 0..) |g, k| if (failed & (@as(u32, 1) << @intCast(k)) == 0) {
                s.cands.items[n] = g;
                s.cands.items[n].base.b = again;
                if (g.kind == .pair or g.kind == .sum) s.cands.items[n].y.b = again;
                n += 1;
            };
            s.cands.shrinkRetainingCapacity(n);
        }
        return false;
    }

    const Limit = struct { v: u32, y: Term, bits: u16 };

    /// For a loop whose body starts by comparing `v < y`, `v != y` or `v <=
    /// y - c`, with `v` an unsigned variable it only adds constants to, and
    /// `y` a value from before the loop: both.
    fn loopLimit(w: *const Walker, insts: []const Inst.Index, ls: *const LoopStored) ?Limit {
        if (ls.all) return null;
        const ir = w.ir;
        const datas = ir.instructions.items(.data);
        var rest = insts;
        var i: usize = 0;
        for (0..16) |_| {
            if (i == rest.len) return null;
            const ii = @backingInt(rest[i]);
            i += 1;
            switch (ir.instructions.items(.tag)[ii]) {
                .block => {
                    const x = ir.extraData(Ir.Block, datas[ii].ty_pl.payload);
                    rest = ir.bodySlice(x.end, x.data.body_len);
                    i = 0;
                },
                .cmp_lt, .cmp_lte, .cmp_neq => |tag| {
                    const bin = datas[ii].bin_op;
                    const v = w.loadedVar(bin.lhs) orelse return null;
                    const lv = ls.find(v) orelse return null;
                    if (!w.loopSteps(ls, v)) return null;
                    const info = w.varInfo(v) orelse return null;
                    if (!lv.steps or info.signedness == .signed) return null;
                    var y = w.before(bin.rhs, ls) orelse return null;
                    // `v <= z - c` for a `c` of at least 1 is `v < z` or less.
                    if (tag == .cmp_lte) {
                        const p = w.exactOperands(y, .sub_with_overflow) orelse return null;
                        if (p[1].tag != .konst or p[1].value() == 0) return null;
                        y = p[0];
                    }
                    return .{ .v = v, .y = y, .bits = info.bits };
                },
                .cond_br, .switch_br, .loop => return null,
                else => {},
            }
        }
        return null;
    }

    /// The value of `r`, used in the loop about to be walked, when it is
    /// one from before the loop: computed there, or in the loop a load of a
    /// variable the loop does not store or of a `*const` alloc stored
    /// before it, or the length of such a slice.
    fn before(w: *const Walker, r: Inst.Ref, ls: *const LoopStored) ?Term {
        const i = r.toIndex() orelse return w.term(r);
        const s = w.s;
        // An instruction outside the loop used in it ran before it.
        if (!ls.contains(s.place.items[@backingInt(i)])) return w.term(r);
        const data = w.ir.instructions.items(.data)[@backingInt(i)];
        switch (w.ir.instructions.items(.tag)[@backingInt(i)]) {
            .load => {
                const p = w.varAt(data.ty_op.operand) orelse return null;
                switch (s.kind.items[p]) {
                    .variable, .field => return if (w.loopStores(ls, p)) null else w.varTerm(p),
                    .constant => return if (ls.contains(s.place.items[p]) or s.value.items[p].tag == .none) null else s.value.items[p],
                    .other, .stored_once, .local, .fields => return null,
                }
            },
            .slice_len => return w.lenOf(w.before(data.ty_op.operand, ls) orelse return null),
            else => return null,
        }
    }

    /// Adds the candidates on what the loop counts, for each variable `c`
    /// whose stores each add at most a bounded amount (`LoopVar.total`, `S`
    /// for all that one iteration's path runs), and a variable `i` every
    /// store of which adds a constant, at least `I` in all at each
    /// `repeat` (`repeatHolds` shows both):
    ///
    /// - `c <= i` at the loop's start (`pair`), when it holds before the
    ///   loop and `S <= I`: each iteration adds at most as much to `c` as
    ///   to `i`. Then `i < len` bounds `c`, and `c + 1`.
    /// - `c <= c0 + S * ((i - i0) / I)` there (`sum`): `n` iterations have
    ///   added at most `n * S` to `c` and at least `n * I` to `i`.
    ///
    /// `i` does not wrap (`over` counts only additions that cannot). `c`
    /// may: that only makes it less.
    fn counters(w: *Walker, ls: *const LoopStored, stamp: u32, first: usize) Allocator.Error!void {
        const s = w.s;
        if (ls.all or ls.n < 2) return;
        const most = std.math.maxInt(u64);
        for (ls.vars[0..ls.n]) |*c| {
            if (c.inner or c.total == most or !w.loopSteps(ls, c.v)) continue;
            const ci = w.varInfo(c.v) orelse continue;
            if (ci.signedness == .signed) continue;
            const st = s.stored.items;
            const last = st[st.len -| 16..];
            // Stored before the loop (not declared in it).
            if (std.mem.findScalar(u32, last, c.v) == null) continue;
            const c0 = w.varTerm(c.v);
            // The last variables stored before the loop first: a `for`
            // loop's index is.
            var found: usize = 0;
            for (0..last.len) |j| {
                const v = st[st.len - 1 - j];
                if (v == c.v or found == 2 or !w.isVar(v)) continue;
                const i = ls.find(v) orelse continue;
                if (!w.loopSteps(ls, v) or !i.steps or i.inner or i.step == 0 or (c.copy != null and c.copy != v)) continue;
                const ii = w.varInfo(v) orelse continue;
                if (ii.signedness == .signed) continue;
                // Tried already.
                if (std.mem.findScalar(u32, st[st.len - j ..], v) != null) continue;
                found += 1;
                const base: Term = .{ .tag = .variable, .a = c.v, .b = stamp };
                const y: Term = .{ .tag = .variable, .a = v, .b = stamp };
                const bits: u8 = @intCast(@max(ci.bits, ii.bits));
                const wide: Type.IntInfo = .{ .signedness = .unsigned, .bits = bits };
                const y0 = w.varTerm(v);
                if (s.cands.items.len - first < 24 and c.total <= i.step and w.provesDirect(.{ .op = .le, .signed = false, .bits = bits, .a = c0, .b = y0 }, wide) == true)
                    try s.cands.append(w.gpa, .{ .kind = .pair, .v = c.v, .base = base, .c = 0, .op = .le, .bits = bits, .y = y, .w = v });
                const rc = w.range(c0, ci);
                const ri = w.range(y0, ii);
                if (s.cands.items.len - first < 24 and c.copy == null and rc.lo <= rc.hi and ri.lo <= ri.hi and rc.hi < limits(ci).hi)
                    try s.cands.append(w.gpa, .{ .kind = .sum, .v = c.v, .base = base, .c = c.total, .op = .le, .bits = bits, .y = y, .w = v, .lim = rc.hi, .from = ri.lo, .step = i.step });
            }
        }
    }

    /// Walks loop `loop` assuming the candidates; returns a bit for each
    /// that failed at a `repeat`, and then undoes what the walk changed.
    fn speculateOnce(w: *Walker, loop: Inst.Index, insts: []const Inst.Index, ls: *const LoopStored, first: usize) Allocator.Error!u32 {
        const s = w.s;
        const gpa = w.gpa;
        const stamp = s.cands.items[first].base.b;
        // What a failed walk must restore.
        const depth = s.facts.items.len;
        const stats = w.stats;
        const from = s.stored.items.len;
        const undo = s.undo.items.len;
        const saved = s.saved_exits.items.len;
        defer s.saved_exits.shrinkRetainingCapacity(saved);
        try s.saved_exits.appendSlice(gpa, s.exits.items);
        const log = s.vlog.items.len;
        const nlen = s.numbers.log.items.len;
        const writes = w.writes;
        const fails = s.fails.items.len;
        const dead = w.dead;
        const path = w.path;
        // A candidate with no offset is a fact, which every rule reads.
        for (s.cands.items[first..]) |g| switch (g.kind) {
            .upper => if (g.c == 0) try s.facts.append(gpa, .{ .op = g.op, .signed = false, .bits = g.bits, .a = g.base, .b = g.y }),
            .lower => try s.facts.append(gpa, .{ .op = g.op, .signed = false, .bits = g.bits, .a = g.y, .b = g.base }),
            .pair => try s.facts.append(gpa, .{ .op = .le, .signed = false, .bits = g.bits, .a = g.base, .b = g.y }),
            .stride, .sum => {},
        };
        const outer = w.stamp;
        w.stamp = stamp;
        try w.pinInvariant(ls, outer);
        try w.storesAhead(ls);
        var spec: Spec = .{ .loop = loop, .first = first, .n = s.cands.items.len - first, .outer = w.spec };
        w.spec = &spec;
        try w.body(insts);
        w.spec = spec.outer;
        w.stamp = outer;
        if (spec.failed == 0) {
            // Nothing undoes it any more.
            if (w.spec == null) s.undo.clearRetainingCapacity();
            return 0;
        }
        const ir = w.ir;
        var k = s.undo.items.len;
        while (k > undo) {
            k -= 1;
            const u = s.undo.items[k];
            ir.instructions.items(.tag)[u.i] = u.tag;
            ir.instructions.items(.data)[u.i] = u.data;
            s.exact.setValue(u.i, u.exact);
        }
        s.undo.shrinkRetainingCapacity(undo);
        w.stats = stats;
        s.fails.shrinkRetainingCapacity(fails);
        w.dead = dead;
        w.path = path;
        s.facts.shrinkRetainingCapacity(depth);
        // Blocks push and pop their exits in balance.
        @memcpy(s.exits.items, s.saved_exits.items[saved..]);
        // The variables hold again what they held before the loop (the
        // exits' snapshots the walk took stay unused in `snaps`).
        w.rollback(log);
        w.writes = writes;
        w.dropNumbers(nlen);
        s.stored.shrinkRetainingCapacity(from);
        return spec.failed;
    }

    /// What loop `loop` (with body `insts`) stores (`LoopStored`), from
    /// the scan of the outermost loop entered around it.
    fn loopInfo(w: *Walker, loop: Inst.Index, insts: []const Inst.Index) Allocator.Error!LoopStored {
        const s = w.s;
        if (s.loop_index.get(@backingInt(loop))) |k| return s.loop_stored.items[k];
        s.loop_stack.clearRetainingCapacity();
        s.paths.clearRetainingCapacity();
        try w.scanLoop(loop, insts);
        return s.loop_stored.items[s.loop_index.get(@backingInt(loop)).?];
    }

    fn scanLoop(w: *Walker, loop: Inst.Index, insts: []const Inst.Index) Allocator.Error!void {
        const s = w.s;
        const k: u32 = @intCast(s.loop_stored.items.len);
        try s.loop_stored.append(w.gpa, .{ .start = w.places });
        try s.loop_index.put(w.gpa, @backingInt(loop), k);
        try s.loop_stack.append(w.gpa, k);
        try w.scanLoops(insts);
        _ = s.loop_stack.pop();
        s.loop_stored.items[k].end = w.places;
    }

    /// Records each store to a variable in `insts` (and the bodies in
    /// them) in every loop open in the scan (`Scratch.loop_stack`).
    fn scanLoops(w: *Walker, insts: []const Inst.Index) Allocator.Error!void {
        const ir = w.ir;
        const s = w.s;
        for (insts) |inst| {
            const ii = @backingInt(inst);
            const data = ir.instructions.items(.data)[ii];
            w.places += 1;
            s.place.items[ii] = w.places;
            switch (ir.instructions.items(.tag)[ii]) {
                .load => {
                    const l = w.locOf(data.ty_op.operand);
                    if (l.place != none and s.kind.items[l.place] == .field) for (s.loop_stack.items) |k| {
                        const ls = &s.loop_stored.items[k];
                        if (ls.n_loaded == ls.loaded.len or std.mem.findScalar(u32, ls.loaded[0..ls.n_loaded], l.place) != null) continue;
                        ls.loaded[ls.n_loaded] = l.place;
                        ls.n_loaded += 1;
                    };
                },
                .store => {
                    const direct = if (data.bin_op.lhs.toIndex()) |p| s.kind.items[@backingInt(p)] else .other;
                    if (direct == .constant) continue;
                    const loc = if (direct == .variable) Loc.unresolved else w.locOf(data.bin_op.lhs);
                    if (direct != .variable) {
                        if (loc.root == none or s.kind.items[loc.root] != .local) for (s.loop_stack.items) |k| {
                            const reach: Reach = if (loc.root != none) w.reachOf(loc.root) else if (data.bin_op.lhs.toIndex() == null) .outer else .any;
                            const ls = &s.loop_stored.items[k];
                            ls.writes.add(reach, loc.root, w.places);
                        };
                        if (loc.place == none) continue;
                    }
                    const a = if (direct == .variable) @backingInt(data.bin_op.lhs.toIndex().?) else loc.place;
                    // What the store is: a constant, a sum with a constant
                    // step (0 when not), another growing value, or not.
                    const t = w.term(data.bin_op.rhs);
                    var grows = true;
                    var inc: u64 = 0;
                    if (!t.isConst()) inc = blk: {
                        const r = data.bin_op.rhs.toIndex() orelse {
                            grows = false;
                            break :blk 1;
                        };
                        switch (ir.instructions.items(.tag)[@backingInt(r)]) {
                            .bit_or, .max_int, .add_wrap => break :blk 1,
                            .struct_field_val => {
                                const sf = ir.extraData(Ir.StructField, ir.instructions.items(.data)[@backingInt(r)].ty_pl.payload).data;
                                if (sf.operand.toIndex()) |op| if (sf.index == 0 and ir.instructions.items(.tag)[@backingInt(op)] == .add_with_overflow) {
                                    const bin = ir.extraData(Ir.Bin, ir.instructions.items(.data)[@backingInt(op)].ty_pl.payload).data;
                                    const l = w.term(bin.lhs);
                                    const rr = w.term(bin.rhs);
                                    const c = if (rr.tag == .konst) rr else if (l.tag == .konst) l else break :blk 1;
                                    break :blk @max(@as(u64, @intCast(c.value())), 1);
                                };
                                grows = false;
                                break :blk 1;
                            },
                            else => {
                                grows = false;
                                break :blk 1;
                            },
                        }
                    };
                    const added = w.addedBy(a, data.bin_op.rhs, t);
                    for (s.loop_stack.items) |k| {
                        const ls = &s.loop_stored.items[k];
                        if (ls.all) continue;
                        const lv: *LoopVar = for (ls.vars[0..ls.n]) |*lv| {
                            if (lv.v == a) break lv;
                        } else add: {
                            if (ls.n == ls.vars.len) {
                                ls.all = true;
                                continue;
                            }
                            ls.vars[ls.n] = .{ .v = a };
                            ls.n += 1;
                            break :add &ls.vars[ls.n - 1];
                        };
                        lv.grows = lv.grows and grows;
                        lv.steps = lv.steps and added != null and !t.isConst() and added.?.constant;
                        if (k != s.loop_stack.items[s.loop_stack.items.len - 1]) {
                            lv.inner = true;
                        } else {
                            const old = lv.total;
                            lv.total = if (added) |x| old +| x.most else std.math.maxInt(u64);
                            if (added) |x| if (x.copy) |c| {
                                if (lv.copy != null and lv.copy != c) lv.total = std.math.maxInt(u64);
                                lv.copy = c;
                            };
                            if (lv.total != old) try s.paths.append(w.gpa, .{ .loop = k, .v = @intCast(lv - &ls.vars[0]), .old = old });
                        }
                        if (t.isConst()) {
                            if (lv.first) |f0| {
                                lv.spread = gcd0(lv.spread, @intCast(@min(@abs(t.value() - f0), std.math.maxInt(u64))));
                            } else lv.first = t.value();
                        } else lv.step = gcd0(lv.step, inc);
                    }
                },
                .block => {
                    const x = ir.extraData(Ir.Block, data.ty_pl.payload);
                    try w.scanLoops(ir.bodySlice(x.end, x.data.body_len));
                },
                .loop => {
                    const x = ir.extraData(Ir.Block, data.ty_pl.payload);
                    try w.scanLoop(inst, ir.bodySlice(x.end, x.data.body_len));
                },
                .cond_br => {
                    const x = ir.extraData(Ir.CondBr, data.pl_op.payload);
                    const from = s.paths.items.len;
                    try w.scanBranch(ir.bodySlice(x.end, x.data.then_body_len));
                    try w.scanBranch(ir.bodySlice(x.end + x.data.then_body_len, x.data.else_body_len));
                    w.endBranches(from);
                },
                .switch_br => {
                    const from = s.paths.items.len;
                    var it = ir.switchCases(data.pl_op.payload);
                    while (it.next()) |c| try w.scanBranch(c.body);
                    try w.scanBranch(it.elseBody());
                    w.endBranches(from);
                },
                .br, .repeat => {},
                else => |tag| if (writesMemory(tag)) {
                    for (s.loop_stack.items) |k| s.loop_stored.items[k].writes.add(.any, none, w.places);
                },
            }
        }
    }

    /// Scans one side of a branch, and puts each `LoopVar.total` back to
    /// what it was before, for the other sides: one iteration runs one.
    fn scanBranch(w: *Walker, insts: []const Inst.Index) Allocator.Error!void {
        const s = w.s;
        const from = s.paths.items.len;
        // A check's failing side writes nothing that runs after it.
        if (isPanic(w.ir, insts)) {
            const n = s.loop_stack.items.len;
            s.loop_stack.items.len = 0;
            defer s.loop_stack.items.len = n;
            return w.scanLoops(insts);
        }
        try w.scanLoops(insts);
        const paths = s.paths.items[from..];
        for (paths) |*p| p.new = s.loop_stored.items[p.loop].vars[p.v].total;
        var k = paths.len;
        while (k > 0) {
            k -= 1;
            s.loop_stored.items[paths[k].loop].vars[paths[k].v].total = paths[k].old;
        }
    }

    /// After a branch's sides (`scanBranch`, their steps from `from`):
    /// each total is the largest of any side's.
    fn endBranches(w: *Walker, from: usize) void {
        for (w.s.paths.items[from..]) |p| {
            const t = &w.s.loop_stored.items[p.loop].vars[p.v].total;
            t.* = @max(t.*, p.new);
        }
    }

    const Added = struct { most: u64, constant: bool = false, copy: ?u32 = null };

    /// The most a store of `r` (term `t`) to unsigned variable `a` likely
    /// adds to it (`LoopVar.total`); null when it stores anything but a
    /// sum with its value, a constant, or another variable plus one.
    fn addedBy(w: *const Walker, a: u32, r: Inst.Ref, t: Term) ?Added {
        const info = w.varInfo(a) orelse return null;
        if (info.signedness == .signed) return null;
        if (t.isConst()) return .{ .most = @intCast(t.value()) };
        if (w.loadedVar(r)) |v| return if (v == a) .{ .most = 0 } else .{ .most = 0, .copy = v };
        const ir = w.ir;
        const datas = ir.instructions.items(.data);
        const i = r.toIndex() orelse return null;
        const bin: Ir.Bin = switch (ir.instructions.items(.tag)[@backingInt(i)]) {
            .add_wrap => .{ .lhs = datas[@backingInt(i)].bin_op.lhs, .rhs = datas[@backingInt(i)].bin_op.rhs },
            .struct_field_val => blk: {
                const sf = ir.extraData(Ir.StructField, datas[@backingInt(i)].ty_pl.payload).data;
                const op = sf.operand.toIndex() orelse return null;
                if (sf.index != 0 or ir.instructions.items(.tag)[@backingInt(op)] != .add_with_overflow) return null;
                break :blk ir.extraData(Ir.Bin, datas[@backingInt(op)].ty_pl.payload).data;
            },
            else => return null,
        };
        for ([2]Ir.Bin{ bin, .{ .lhs = bin.rhs, .rhs = bin.lhs } }) |b| {
            const v = w.loadedVar(b.lhs) orelse continue;
            const by = w.term(b.rhs);
            const hi = w.rangeIn(by, info, 1).hi;
            if (hi < 0) return null;
            return .{ .most = @intCast(hi), .constant = v == a and by.isConst(), .copy = if (v == a) null else v };
        }
        return null;
    }

    /// The variable `r` is a load of.
    fn loadedVar(w: *const Walker, r: Inst.Ref) ?u32 {
        const i = r.toIndex() orelse return null;
        if (w.ir.instructions.items(.tag)[@backingInt(i)] != .load) return null;
        const v = w.varAt(w.ir.instructions.items(.data)[@backingInt(i)].ty_op.operand) orelse return null;
        return if (w.isVar(v)) v else null;
    }

    /// The variable, `*const` alloc, or field that a load through `ptr`
    /// reads whole.
    fn varAt(w: *const Walker, ptr: Inst.Ref) ?u32 {
        const p = @backingInt(ptr.toIndex() orelse return null);
        switch (w.s.kind.items[p]) {
            .variable, .constant => return p,
            else => {},
        }
        const l = w.s.locs.items[p];
        return if (l.exact and l.place != none and w.s.kind.items[l.place] == .field) l.place else null;
    }

    /// At a loop's start (`stamp` set, `outer` the enclosing one's): the
    /// last variables stored before it that the loop does not store hold
    /// in it what they held before, since nothing else writes a variable.
    /// Their loads there name that value, not the variable at the loop's
    /// entry, so facts from before the loop on them still apply
    /// (`for (0..@min(a.len, b.len)) |i|` indexing `a`).
    fn pinInvariant(w: *Walker, ls: *const LoopStored, outer: u32) Allocator.Error!void {
        if (ls.all) return;
        const s = w.s;
        const st = s.stored.items;
        const ver = w.tick();
        const last = @min(st.len, 32);
        for (0..last + ls.n_loaded) |j| {
            const v = if (j < last) st[st.len - 1 - j] else ls.loaded[j - last];
            if (!w.isVar(v) or w.loopStores(ls, v)) continue;
            const old = w.state(v);
            if (old.version == ver) continue;
            const t: Term = if (old.version > outer) (if (old.value.tag != .none) old.value else .{ .tag = .variable, .a = v, .b = old.version }) else .{ .tag = .variable, .a = v, .b = outer };
            try w.setVar(v, ver, t);
        }
    }

    /// At a loop's start: the variables from before it that it stores count
    /// as stored, which only forgets them sooner. A `break` walked before
    /// the first store (`while (i < n) { if (f(i)) break; i += 1; }`) then
    /// joins what they hold there with what they hold at the other exits
    /// (`joinExit`, `Exit.snap`).
    fn storesAhead(w: *Walker, ls: *const LoopStored) Allocator.Error!void {
        const s = w.s;
        for (ls.vars[0..ls.n]) |lv| {
            // Not one the loop declares, or a field of what it points to
            // anew.
            const of = switch (s.kind.items[lv.v]) {
                .variable => lv.v,
                .field => s.locs.items[lv.v].root,
                else => continue,
            };
            if (ls.contains(s.place.items[of])) continue;
            try s.stored.append(w.gpa, lv.v);
        }
    }

    /// The variable that holds `x` here: `x` itself, or a known value of
    /// one of the last 32 variables stored.
    fn variableOf(w: *const Walker, x: Term) ?u32 {
        const s = w.s;
        if (x.tag == .variable) return if (w.varTerm(x.a).eql(x)) x.a else null;
        if (x.tag == .none) return null;
        const st = s.stored.items;
        for (0..@min(st.len, 32)) |j| {
            const v = st[st.len - 1 - j];
            if (w.isVar(v) and w.varTerm(v).eql(x)) return v;
        }
        return null;
    }

    /// Whether candidate `g` holds at a `repeat`, for what its variable
    /// holds here: unchanged since the loop's start, by `bound` on the
    /// value itself, or as `x + c0` (`offset`) with `x + c0 + c op y` from
    /// `bound`, which also shows no addition in `x + c0` wrapped.
    fn repeatHolds(w: *const Walker, g: Cand) bool {
        const now = w.varTerm(g.v);
        switch (g.kind) {
            .upper => {},
            // At least the constant by the value's own bounds (`i + 1`
            // exact, with `i` at least it).
            .lower => {
                // Or at least the value at the start.
                if (w.over(now, g.base, 3) != null) return true;
                if (!g.y.isConst()) return w.provesDirect(.{ .op = g.op, .signed = false, .bits = g.bits, .a = g.y, .b = now }, .{ .signedness = .unsigned, .bits = g.bits }) == true;
                const lo = w.range(now, .{ .signedness = .unsigned, .bits = g.bits }).lo;
                return lo > g.y.value() or (g.op == .le and lo == g.y.value());
            },
            // The value at the start plus a multiple of the step,
            // exactly, or a constant of the same remainder.
            .stride => {
                if (now.eql(g.base)) return true;
                if (now.tag == .konst and @mod(now.value(), g.c) == g.y.value()) return true;
                const o = w.offset(now, true);
                return o.x.eql(g.base) and o.c % g.c == 0;
            },
            // At most `i + k`, `i` the index at the start, which holds at
            // least `i + k` now. (`above` reads `c <= i` at the start.)
            .pair => {
                const least = w.over(w.varTerm(g.w), g.y, 3) orelse return false;
                return (w.above(now, g.y, 4) orelse return false) <= least;
            },
            // At most `c + S`, with the index at least `i + I`: then
            // `c0 + S * ((i - i0) / I) + S <= c0 + S * ((i + I - i0) / I)`.
            .sum => {
                const least = w.over(w.varTerm(g.w), g.y, 3) orelse return false;
                return least >= g.step and (w.above(now, g.base, 4) orelse return false) <= g.c;
            },
        }
        if (now.eql(g.base)) return true;
        // Within a constant bound by the value's own bounds.
        if (g.c == 0 and g.y.isConst()) {
            const hi = w.range(now, .{ .signedness = .unsigned, .bits = g.bits }).hi;
            if (hi < g.y.value() or (g.op == .le and hi == g.y.value())) return true;
        }
        // A fact on the value itself.
        if (w.bound(now, g.c, g.y, 0)) |op| if (g.op == .le or op == .lt) return true;
        const o = w.offset(now, false);
        const c = std.math.add(u64, o.c, g.c) catch return false;
        const op = w.bound(o.x, c, g.y, o.bits) orelse return false;
        return g.op == .le or op == .lt;
    }

    /// The integer type variable `v` (an alloc) holds, if at most 64 bits.
    fn varInfo(w: *const Walker, v: u32) ?Type.IntInfo {
        return valueInfo(w.ip, Type.ptrInfo(w.ip, w.ir.typeOfIndex(@fromBackingInt(v), w.ip)).child);
    }

    /// Whether every store in `insts` (and the bodies in them) to variable
    /// `v` stores a constant at most `hi`, or a value no larger than one
    /// of its operands: a difference from `v` that did not wrap, a
    /// remainder, a mask, a minimum. Only a guess, which `repeatHolds`
    /// checks.
    fn shrinks(w: *const Walker, insts: []const Inst.Index, v: u32, hi: i128) bool {
        const ir = w.ir;
        for (insts) |inst| {
            const ii = @backingInt(inst);
            const data = ir.instructions.items(.data)[ii];
            switch (ir.instructions.items(.tag)[ii]) {
                .store => if (w.varAt(data.bin_op.lhs) == v) {
                    const t = w.term(data.bin_op.rhs);
                    if (t.isConst()) {
                        if (t.value() > hi) return false;
                        continue;
                    }
                    const r = data.bin_op.rhs.toIndex() orelse return false;
                    switch (ir.instructions.items(.tag)[@backingInt(r)]) {
                        .bit_and, .rem, .min_int => {},
                        .struct_field_val => {
                            const sf = ir.extraData(Ir.StructField, ir.instructions.items(.data)[@backingInt(r)].ty_pl.payload).data;
                            const op = sf.operand.toIndex() orelse return false;
                            if (sf.index != 0 or ir.instructions.items(.tag)[@backingInt(op)] != .sub_with_overflow) return false;
                        },
                        else => return false,
                    }
                },
                .block, .loop => {
                    const x = ir.extraData(Ir.Block, data.ty_pl.payload);
                    if (!w.shrinks(ir.bodySlice(x.end, x.data.body_len), v, hi)) return false;
                },
                .cond_br => {
                    const x = ir.extraData(Ir.CondBr, data.pl_op.payload);
                    if (!w.shrinks(ir.bodySlice(x.end, x.data.then_body_len + x.data.else_body_len), v, hi)) return false;
                },
                .switch_br => {
                    var it = ir.switchCases(data.pl_op.payload);
                    while (it.next()) |c| if (!w.shrinks(c.body, v, hi)) return false;
                    if (!w.shrinks(it.elseBody(), v, hi)) return false;
                },
                else => {},
            }
        }
        return true;
    }

    /// The steps a variable stored in a loop changes by there, from its
    /// value `start` before the loop: the greatest common divisor of the
    /// constants it adds and the constants' differences from `start`; 0
    /// when it is not stored, 1 when other values are.
    fn stride(lv: *const LoopVar, start: i128) u64 {
        var m = lv.step;
        if (lv.first) |f0| {
            m = gcd0(m, lv.spread);
            m = gcd0(m, @intCast(@min(@abs(f0 - start), std.math.maxInt(u64))));
        }
        return m;
    }

    /// Records instruction `i` before a speculative walk changes it.
    fn changing(w: *Walker, i: u32) Allocator.Error!void {
        if (w.spec == null) return;
        const ir = w.ir;
        try w.s.undo.append(w.gpa, .{ .i = i, .tag = ir.instructions.items(.tag)[i], .data = ir.instructions.items(.data)[i], .exact = w.s.exact.isSet(i) });
    }

    /// The integer type of `r`, if at most 64 bits (`valueInfo`).
    fn intInfo(w: *const Walker, r: Inst.Ref) ?Type.IntInfo {
        return valueInfo(w.ip, w.ir.typeOf(r, w.ip));
    }

    /// Records what holds where `cond` is `truth`: `!a` is `a` false, `a
    /// and b` true is both true, `a or b` false is both false, and a
    /// compare of integers is its fact, or the negation.
    fn assume(w: *Walker, cond: Inst.Ref, truth: bool) Allocator.Error!void {
        if (!w.step()) return;
        defer w.nest -= 1;
        return w.assumeStep(cond, truth);
    }

    /// Counts one step of `assume` or `decide`, which walk conditions as
    /// trees: one shared by many `and`s and `or`s would take exponential
    /// time. A top-level call gets `max_steps`; past them, nothing more is
    /// assumed or decided.
    fn step(w: *Walker) bool {
        if (w.nest == 0) w.steps = max_steps;
        if (w.steps == 0) return false;
        w.steps -= 1;
        w.nest += 1;
        return true;
    }

    const max_steps = 256;

    /// How many times over a function's instructions are walked before
    /// loops in loops take no candidates.
    const max_walks = 8;

    fn assumeStep(w: *Walker, cond: Inst.Ref, truth: bool) Allocator.Error!void {
        if (cond.toIndex() == null) return;
        const ir = w.ir;
        // The instruction that computed the value first (`number`) has
        // equal operands.
        const c = w.term(cond);
        if (c.tag != .inst) return;
        const data = ir.instructions.items(.data)[c.a];
        switch (ir.instructions.items(.tag)[c.a]) {
            .not => return w.assume(data.ty_op.operand, !truth),
            .bit_and => if (truth) {
                try w.assume(data.bin_op.lhs, true);
                try w.assume(data.bin_op.rhs, true);
            },
            .bit_or => if (!truth) {
                try w.assume(data.bin_op.lhs, false);
                try w.assume(data.bin_op.rhs, false);
            },
            // A compare of undefined values decides nothing.
            .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq => |tag| {
                const info = w.intInfo(data.bin_op.lhs) orelse return;
                if (w.isUndef(data.bin_op.lhs) or w.isUndef(data.bin_op.rhs)) return;
                var f = fact(tag, w.term(data.bin_op.lhs), w.term(data.bin_op.rhs), info);
                if (!truth) f = negate(f);
                try w.s.facts.append(w.gpa, f);
                if (w.s.int_blocks.count() != 0) try w.restoreExits(f);
                return;
            },
            // What held at every exit of a `bool` block (`a and b`, an
            // inlined call) with this value.
            .block => if (w.s.bool_blocks.get(c.a)) |b| {
                const start = b.start + if (truth) b.len[0] else 0;
                try w.s.facts.appendSlice(w.gpa, w.s.block_facts.items[start..][0..b.len[@intFromBool(truth)]]);
            },
            else => {},
        }
        // Any other `bool` value is `truth` (`decide` reads it back).
        if (ir.typeOfIndex(@fromBackingInt(c.a), w.ip) == .bool_type)
            try w.s.facts.append(w.gpa, .{ .op = .eq, .signed = false, .bits = 1, .a = c, .b = .konst(@intFromBool(truth)) });
    }

    /// The overflow operation that `cond` checks, of a branch whose failing
    /// side (the then side if `then_cold`) is where it overflowed: past
    /// it, the operation's value did not wrap. Only `fresh`, since a
    /// program may read the bits of one after a branch, and then the
    /// check says nothing of the paths around it.
    fn checkedOp(w: *const Walker, cond: Inst.Ref, then_cold: bool, fresh: ?Inst.Index) ?u32 {
        const ir = w.ir;
        const op = fresh orelse return null;
        const i = cond.toIndex() orelse return null;
        switch (ir.instructions.items(.tag)[@backingInt(i)]) {
            .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte => {},
            else => return null,
        }
        const bit = ir.instructions.items(.data)[@backingInt(i)].bin_op.lhs.toIndex() orelse return null;
        if (ir.instructions.items(.tag)[@backingInt(bit)] != .struct_field_val) return null;
        const sf = ir.extraData(Ir.StructField, ir.instructions.items(.data)[@backingInt(bit)].ty_pl.payload).data;
        if (sf.index != 1 or sf.operand != op.toRef()) return null;
        const true_if_ovf = Ssa.ovfBitCmp(ir, w.ip, i, @backingInt(bit)) orelse return null;
        return if (true_if_ovf == then_cold) @backingInt(op) else null;
    }

    /// An overflow operation proven not to overflow: its value field,
    /// which Sema reads right after it, becomes the wrapping operation, so
    /// the overflow bit is not computed. With `always`, it was proven for
    /// every path the operation runs on.
    fn wrap(w: *Walker, op: Inst.Index, always: bool) Allocator.Error!void {
        const ir = w.ir;
        const next = @backingInt(op) + 1;
        if (next >= ir.instructions.len or ir.instructions.items(.tag)[next] != .struct_field_val) return;
        const sf = ir.extraData(Ir.StructField, ir.instructions.items(.data)[next].ty_pl.payload).data;
        if (sf.index != 0 or sf.operand != op.toRef()) return;
        try w.changing(next);
        const bin = ir.extraData(Ir.Bin, ir.instructions.items(.data)[@backingInt(op)].ty_pl.payload).data;
        ir.instructions.items(.tag)[next] = switch (ir.instructions.items(.tag)[@backingInt(op)]) {
            .add_with_overflow => .add_wrap,
            .sub_with_overflow => .sub_wrap,
            else => .mul_wrap,
        };
        ir.instructions.items(.ty)[next] = ir.instructions.items(.data)[next].ty_pl.ty;
        ir.instructions.items(.data)[next] = .{ .bin_op = .{ .lhs = bin.lhs, .rhs = bin.rhs } };
        if (always) w.s.exact.set(next);
    }

    /// Whether the facts decide condition `cond`.
    fn decide(w: *Walker, cond: Inst.Ref) ?bool {
        if (!w.step()) {
            w.checked_op = null;
            return null;
        }
        defer w.nest -= 1;
        return w.decideStep(cond);
    }

    fn decideStep(w: *Walker, cond: Inst.Ref) ?bool {
        w.checked_op = null;
        const i = cond.toIndex() orelse return null;
        const ir = w.ir;
        switch (ir.instructions.items(.tag)[@backingInt(i)]) {
            .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq => |tag| {
                const data = ir.instructions.items(.data)[@backingInt(i)];
                const lhs = data.bin_op.lhs;
                const rhs = data.bin_op.rhs;
                const info = w.intInfo(lhs) orelse return null;
                // An overflow check: `cmp_eq(bit, 0)` and the like. Proven
                // by the bounds of its operands, or by a fact on the bit
                // (the same operation's check passed before).
                if (lhs.toIndex()) |bit| if (ir.instructions.items(.tag)[@backingInt(bit)] == .struct_field_val) {
                    const sf = ir.extraData(Ir.StructField, ir.instructions.items(.data)[@backingInt(bit)].ty_pl.payload).data;
                    if (sf.index == 1) if (sf.operand.toIndex()) |op| if (Ssa.ovfBitCmp(ir, w.ip, i, @backingInt(bit))) |true_if_ovf| {
                        if (w.noOverflow(op)) {
                            w.checked_op = op;
                            return !true_if_ovf;
                        }
                        if (w.overflows(op)) return true_if_ovf;
                        const r = w.proves(fact(tag, w.term(lhs), w.term(rhs), info), info) orelse return null;
                        if (r != true_if_ovf) w.checked_op = op;
                        return r;
                    };
                };
                if (w.isUndef(lhs) or w.isUndef(rhs)) return null;
                return w.proves(fact(tag, w.term(lhs), w.term(rhs), info), info);
            },
            else => {},
        }
        // Through the instruction that computed the value first.
        const c = w.term(cond);
        if (c.tag != .inst) return null;
        const data = ir.instructions.items(.data)[c.a];
        switch (ir.instructions.items(.tag)[c.a]) {
            .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq => if (c.a != @backingInt(i)) {
                // Its overflow operation is not this one to `wrap`.
                const b = w.decide(@as(Inst.Index, @fromBackingInt(c.a)).toRef());
                w.checked_op = null;
                return b;
            },
            // `a and b` is false also when `b` is false wherever `a` is
            // true (`!(lt and gt)`), and `a or b` true when `b` is true
            // wherever `a` is false.
            .bit_and, .bit_or => |tag| {
                const l = w.decide(data.bin_op.lhs);
                const r = w.decide(data.bin_op.rhs);
                w.checked_op = null;
                const absorb = tag == .bit_or;
                if (l == absorb or r == absorb) return absorb;
                if (l == !absorb and r == !absorb) return !absorb;
                if (l != null) return null;
                const depth = w.s.facts.items.len;
                defer w.s.facts.shrinkRetainingCapacity(depth);
                w.assume(data.bin_op.lhs, !absorb) catch return null;
                const b = w.decide(data.bin_op.rhs);
                w.checked_op = null;
                if (b == absorb) return absorb;
            },
            .not => {
                const b = w.decide(data.ty_op.operand);
                w.checked_op = null;
                if (b) |v| return !v;
            },
            // Exited only with one value (`result`).
            .block => if (w.s.results.get(c.a)) |r| if (r.lo == r.hi and ir.typeOfIndex(@fromBackingInt(c.a), w.ip) == .bool_type) return r.lo != 0,
            else => {},
        }
        if (ir.typeOfIndex(@fromBackingInt(c.a), w.ip) != .bool_type) return null;
        const b = w.proves(.{ .op = .eq, .signed = false, .bits = 1, .a = c, .b = .konst(1) }, .{ .signedness = .unsigned, .bits = 1 });
        w.checked_op = null;
        return b;
    }

    /// Whether addition or subtraction `op` overflows whatever its operands
    /// are within their bounds.
    fn overflows(w: *const Walker, op: Inst.Index) bool {
        const ir = w.ir;
        const tag = ir.instructions.items(.tag)[@backingInt(op)];
        if (tag != .add_with_overflow and tag != .sub_with_overflow) return false;
        const bin = ir.extraData(Ir.Bin, ir.instructions.items(.data)[@backingInt(op)].ty_pl.payload).data;
        const info = w.intInfo(bin.lhs) orelse return false;
        if (w.isUndef(bin.lhs) or w.isUndef(bin.rhs)) return false;
        const a = w.range(w.term(bin.lhs), info);
        const b = w.range(w.term(bin.rhs), info);
        // The facts contradict: this never runs.
        if (a.lo > a.hi or b.lo > b.hi) return false;
        const lim = limits(info);
        const add = tag == .add_with_overflow;
        return (if (add) a.lo + b.lo else a.lo - b.hi) > lim.hi or (if (add) a.hi + b.hi else a.hi - b.lo) < lim.lo;
    }

    /// Whether overflow operation `op` provably does not overflow.
    fn noOverflow(w: *const Walker, op: Inst.Index) bool {
        const ir = w.ir;
        const tag = ir.instructions.items(.tag)[@backingInt(op)];
        switch (tag) {
            .add_with_overflow, .sub_with_overflow, .mul_with_overflow => {},
            else => return false,
        }
        const bin = ir.extraData(Ir.Bin, ir.instructions.items(.data)[@backingInt(op)].ty_pl.payload).data;
        if (tag == .mul_with_overflow) if (w.wideProduct(bin.lhs, bin.rhs)) |fits| return fits;
        const info = w.intInfo(bin.lhs) orelse return false;
        const signed = info.signedness == .signed;
        const a = w.term(bin.lhs);
        const b = w.term(bin.rhs);
        const ra = w.range(a, info);
        const rb = w.range(b, info);
        const lim = limits(info);
        // The exact result's bounds, from the operands' (in i128, which
        // holds any sum, difference, or product of 64-bit values but the
        // largest products, which `mul` rejects), within the type's.
        switch (tag) {
            .add_with_overflow => {
                if (ra.hi + rb.hi <= lim.hi and ra.lo + rb.lo >= lim.lo) return true;
                // `(x - k) + k` when `x - k` did not wrap: the sum is `x`.
                if (w.exactOperands(a, .sub_with_overflow)) |p| if (p[1].eql(b)) return true;
                if (w.exactOperands(b, .sub_with_overflow)) |p| if (p[1].eql(a)) return true;
                // At most a value `z` that `z - a` was computed from, in
                // this type or a narrower one.
                if (!signed) for ([2][2]Term{ .{ a, b }, .{ b, a } }) |q| if (w.room(q[0], q[1])) |r| if (r.bits <= info.bits) return true;
                // Signed: at most `z` after `a <= z - b`, or at least `z`
                // after `z - b <= a`, and within the other limit by bounds.
                if (signed) for ([2][2]Term{ .{ a, b }, .{ b, a } }) |q| {
                    if (ra.lo + rb.lo >= lim.lo and w.signedRoom(q[0], q[1], info.bits, true)) return true;
                    if (ra.hi + rb.hi <= lim.hi and w.signedRoom(q[0], q[1], info.bits, false)) return true;
                };
                // `t + k`, `t` as `x + c` (`offset`), when `bound` gives `x +
                // c + k <= y` from a fact of a type no wider than this one
                // (or the chain's), so the sum is at most its maximum.
                if (!signed) if (if (b.tag == .konst) .{ a, b } else if (a.tag == .konst) .{ b, a } else null) |p| {
                    const o = w.offset(p[0], false);
                    const c = std.math.add(u64, o.c, @intCast(p[1].value())) catch return false;
                    const bits: u16 = if (o.bits == 0) info.bits else @min(o.bits, info.bits);
                    if (w.bound(o.x, c, null, bits) != null) return true;
                };
                return false;
            },
            .sub_with_overflow => {
                const r = w.lessRange(a, b, ra, rb);
                if (r.lo >= lim.lo and r.hi <= lim.hi) return true;
                // `a - b` with `b <= a`, unsigned: `0 <= a - b <= a`.
                if (!signed and w.holds(.{ .op = .le, .signed = false, .bits = @intCast(info.bits), .a = b, .b = a })) return true;
                return false;
            },
            else => {
                // Unsigned, so both operands are at least 0.
                if (signed) return false;
                const p = std.math.mul(i128, ra.hi, rb.hi) catch lim.hi + 1;
                if (p <= lim.hi) return true;
                // `c * x` at most an exact `c' * x` with `c <= c'`, of a
                // type no wider (`2 * n` after `4 * n`).
                const c, const x = if (a.tag == .konst) .{ a, b } else if (b.tag == .konst) .{ b, a } else return false;
                return w.multipleOf(x, c.value(), info.bits) != null;
            },
        }
    }

    /// For a product of unsigned integers wider than 64 bits (at most
    /// 128), whether it fits its type, when both operands are values of
    /// at most 64 bits widened (`intcast`, or constants): from their
    /// bounds, whose product fits a `u128`. Null for other products.
    fn wideProduct(w: *const Walker, lhs: Inst.Ref, rhs: Inst.Ref) ?bool {
        const ty = w.ir.typeOf(lhs, w.ip);
        if (Type.class(w.ip, ty) != .int) return null;
        const info = Type.intInfo(w.ip, ty);
        if (info.signedness != .unsigned or info.bits <= 64 or info.bits > 128) return null;
        const a = w.narrowMax(lhs) orelse return null;
        const b = w.narrowMax(rhs) orelse return null;
        const max = @as(u128, std.math.maxInt(u128)) >> @intCast(128 - info.bits);
        return @as(u128, a) * b <= max;
    }

    /// The largest value of `r`, an unsigned integer wider than 64 bits,
    /// when it is a constant or a widened value of at most 64 bits.
    fn narrowMax(w: *const Walker, r: Inst.Ref) ?u64 {
        const t = w.term(r);
        if (t.isConst()) return if (t.value() >= 0) @intCast(t.value()) else null;
        // The value's term (a variable's stored value) is the `intcast`.
        if (t.tag != .inst or w.ir.instructions.items(.tag)[t.a] != .intcast) return null;
        const operand = w.ir.instructions.items(.data)[t.a].ty_op.operand;
        const from = w.intInfo(operand) orelse return null;
        if (from.signedness != .unsigned or from.bits > 64) return null;
        const span = w.range(w.term(operand), from);
        // An empty range: the facts contradict, so this code is never
        // reached; decide nothing on it.
        if (span.hi < span.lo) return null;
        return @intCast(span.hi);
    }

    const Range = struct { lo: i128, hi: i128 };

    /// The most a `sum` is while its loop's index is at most `i` (at
    /// least where it starts): the index has grown by at least `step` in
    /// each iteration before, so there were at most `(i - from) / step`,
    /// each adding at most `c`.
    fn sumLimit(g: Cand, i: i128) i128 {
        const trips = @divFloor(i - g.from, g.step);
        return g.lim +| @as(i128, g.c) *| trips;
    }

    /// How many bits it takes to write `v`, 0 for 0.
    fn bitLen(v: i128) u8 {
        return 128 - @as(u8, @clz(@as(u128, @intCast(v))));
    }

    fn limits(info: Type.IntInfo) Range {
        const bits: u7 = @intCast(info.bits);
        return if (info.signedness == .signed)
            .{ .lo = -(@as(i128, 1) << (bits - 1)), .hi = (@as(i128, 1) << (bits - 1)) - 1 }
        else
            .{ .lo = 0, .hi = (@as(i128, 1) << bits) - 1 };
    }

    /// The bounds of the value of `t`, an operand of type `info`: those
    /// of the type (a term shared with a narrower value through a widening
    /// cast has a value within them too), narrowed by each fact on `t` with
    /// a constant on the other side, and by `t < u` to one less than the
    /// largest value of `u`'s type (the fact's, not `info`), and `u < t`
    /// likewise. A block exited only with constants (all its `br`s are
    /// walked before its value is used) has their bounds. A wrapping
    /// addition or subtraction whose operands' bounds keep the exact
    /// result within its own type (not `info`, which may be wider) computed
    /// the exact result, so it has the exact result's bounds.
    fn range(w: *const Walker, t: Term, info: Type.IntInfo) Range {
        return w.rangeIn(t, info, 2);
    }

    fn rangeIn(w: *const Walker, t: Term, info: Type.IntInfo, depth: u8) Range {
        if (t.isConst()) {
            const v = t.value();
            return .{ .lo = v, .hi = v };
        }
        const signed = info.signedness == .signed;
        var r = limits(info);
        if (t.tag == .variable) if (w.varInfo(t.a)) |own| {
            const lim = limits(own);
            r = .{ .lo = @max(r.lo, lim.lo), .hi = @min(r.hi, lim.hi) };
        };
        if (t.tag == .inst) {
            const ir = w.ir;
            const data = ir.instructions.items(.data)[t.a];
            // A value is within its own type's bounds (a widening cast's
            // term is its narrower operand).
            if (w.intInfo(@as(Inst.Index, @fromBackingInt(@intCast(t.a))).toRef())) |own| {
                const lim = limits(own);
                r = .{ .lo = @max(r.lo, lim.lo), .hi = @min(r.hi, lim.hi) };
            }
            blk_none: switch (ir.instructions.items(.tag)[t.a]) {
                .add_wrap, .sub_wrap, .mul_wrap => |tag| if (depth > 0) if (w.intInfo(@as(Inst.Index, @fromBackingInt(@intCast(t.a))).toRef())) |own| {
                    const a = w.rangeIn(w.term(data.bin_op.lhs), own, depth - 1);
                    const b = w.rangeIn(w.term(data.bin_op.rhs), own, depth - 1);
                    const exact: Range = switch (tag) {
                        .add_wrap => .{ .lo = a.lo + b.lo, .hi = a.hi + b.hi },
                        .sub_wrap => w.lessRange(w.term(data.bin_op.lhs), w.term(data.bin_op.rhs), a, b),
                        // Unsigned operands only (a product's bounds are
                        // its operands' then). Two 64-bit operands' sum
                        // fits an i128, but even their smallest product
                        // may not.
                        else => if (a.lo >= 0 and b.lo >= 0) .{
                            .lo = std.math.mul(i128, a.lo, b.lo) catch break :blk_none,
                            .hi = std.math.mul(i128, a.hi, b.hi) catch break :blk_none,
                        } else break :blk_none,
                    };
                    const lim = limits(own);
                    const fits = exact.lo >= lim.lo and exact.hi <= lim.hi;
                    if (fits) r = .{ .lo = @max(r.lo, exact.lo), .hi = @min(r.hi, exact.hi) };
                    // An exact product (its check passed) of a constant.
                    if (tag == .mul_wrap and (fits or w.s.exact.isSet(t.a)) and own.signedness == .unsigned)
                        r.lo = @max(r.lo, w.leastProduct(w.term(data.bin_op.lhs), w.term(data.bin_op.rhs)));
                },
                // An addition or subtraction that did not wrap computed
                // the exact result.
                .struct_field_val => if (depth > 0) {
                    const add = w.exactOperands(t, .add_with_overflow);
                    const sub = if (add == null) w.exactOperands(t, .sub_with_overflow) else null;
                    const p = add orelse sub orelse w.exactOperands(t, .mul_with_overflow) orelse break :blk_none;
                    const own = w.intInfo(@as(Inst.Index, @fromBackingInt(@intCast(t.a))).toRef()) orelse break :blk_none;
                    const a = w.rangeIn(p[0], own, depth - 1);
                    const b = w.rangeIn(p[1], own, depth - 1);
                    var exact: Range = if (add != null)
                        .{ .lo = a.lo + b.lo, .hi = a.hi + b.hi }
                    else if (sub != null)
                        w.lessRange(p[0], p[1], a, b)
                    else if (a.lo >= 0 and b.lo >= 0)
                        .{ .lo = std.math.mul(i128, a.lo, b.lo) catch break :blk_none, .hi = std.math.mul(i128, a.hi, b.hi) catch break :blk_none }
                    else
                        break :blk_none;
                    if (add == null and sub == null and exact.lo == 0 and own.signedness == .unsigned) exact.lo = w.leastProduct(p[0], p[1]);
                    r = .{ .lo = @max(r.lo, exact.lo), .hi = @min(r.hi, exact.hi) };
                },
                // A value-preserving `intcast` keeps its operand's bounds,
                // and so does a `trunc` whose operand fits.
                .intcast, .trunc => if (depth > 0) {
                    const from = w.intInfo(data.ty_op.operand) orelse break :blk_none;
                    const own = w.intInfo(@as(Inst.Index, @fromBackingInt(@intCast(t.a))).toRef()) orelse break :blk_none;
                    const a = w.rangeIn(w.term(data.ty_op.operand), from, depth - 1);
                    const lim = limits(own);
                    if (ir.instructions.items(.tag)[t.a] == .intcast or (a.lo >= lim.lo and a.hi <= lim.hi)) r = .{ .lo = @max(r.lo, a.lo), .hi = @min(r.hi, a.hi) };
                },
                // An unsigned `a << b` that shifts out no bits, by the
                // bounds of `a` and of `b`, is `a * 2^b`.
                .shl => if (depth > 0) if (w.intInfo(@as(Inst.Index, @fromBackingInt(@intCast(t.a))).toRef())) |own| {
                    if (own.signedness == .signed) break :blk_none;
                    const a = w.rangeIn(w.term(data.bin_op.lhs), own, depth - 1);
                    const b = w.rangeIn(w.term(data.bin_op.rhs), w.intInfo(data.bin_op.rhs) orelse break :blk_none, depth - 1);
                    // An empty range (hi below lo) is a path the facts
                    // make infeasible: decide nothing on it. Past 64 bits
                    // the shifted bound could overflow i128.
                    if (a.hi < a.lo or b.hi < b.lo or own.bits > 64) break :blk_none;
                    if (a.lo < 0 or b.lo < 0 or b.hi >= own.bits) break :blk_none;
                    const hi = a.hi << @intCast(b.hi);
                    if (hi > limits(own).hi) break :blk_none;
                    r = .{ .lo = @max(r.lo, a.lo << @intCast(b.lo)), .hi = @min(r.hi, hi) };
                },
                .min_int, .max_int => |tag| if (depth > 0) if (w.intInfo(@as(Inst.Index, @fromBackingInt(@intCast(t.a))).toRef())) |own| {
                    const a = w.rangeIn(w.term(data.bin_op.lhs), own, depth - 1);
                    const b = w.rangeIn(w.term(data.bin_op.rhs), own, depth - 1);
                    const m: Range = if (tag == .min_int) .{ .lo = @min(a.lo, b.lo), .hi = @min(a.hi, b.hi) } else .{ .lo = @max(a.lo, b.lo), .hi = @max(a.hi, b.hi) };
                    r = .{ .lo = @max(r.lo, m.lo), .hi = @min(r.hi, m.hi) };
                },
                // `a / b` of values not negative, rounded down: at least
                // the least `a` over the largest `b`, at most the largest
                // `a` over the least `b` (0 divides nothing).
                .div_trunc, .div_floor => if (depth > 0) if (w.intInfo(@as(Inst.Index, @fromBackingInt(@intCast(t.a))).toRef())) |own| {
                    const a = w.rangeIn(w.term(data.bin_op.lhs), own, depth - 1);
                    const b = w.rangeIn(w.term(data.bin_op.rhs), own, depth - 1);
                    if (a.lo < 0 or b.lo < 0 or a.hi < a.lo or b.hi < 1 or b.hi < b.lo) break :blk_none;
                    r = .{ .lo = @max(r.lo, @divFloor(a.lo, b.hi)), .hi = @min(r.hi, @divFloor(a.hi, @max(b.lo, 1))) };
                },
                // Of an unsigned value of `n` bits that takes `k` bits to
                // write (0 for 0): `n - k` leading zeros, at most `n`
                // trailing zeros and below `k` unless it is 0, and at
                // most `k` ones, at least one unless it is 0. More for a
                // larger value.
                .clz, .ctz, .popcount => |tag| if (depth > 0) {
                    const from = w.intInfo(data.ty_op.operand) orelse break :blk_none;
                    if (from.signedness == .signed) break :blk_none;
                    const a = w.rangeIn(w.term(data.ty_op.operand), from, depth - 1);
                    if (a.lo < 0 or a.hi < a.lo) break :blk_none;
                    const n: i128 = from.bits;
                    const lo: i128 = bitLen(a.lo);
                    const hi: i128 = bitLen(a.hi);
                    const m: Range = switch (tag) {
                        .clz => .{ .lo = n - hi, .hi = n - lo },
                        .ctz => .{ .lo = 0, .hi = if (a.lo >= 1) hi - 1 else n },
                        else => .{ .lo = @intFromBool(a.lo >= 1), .hi = hi },
                    };
                    r = .{ .lo = @max(r.lo, m.lo), .hi = @min(r.hi, m.hi) };
                },
                // Unsigned (or not negative) `a % b` is below `b` and at
                // most `a`; `a & b` at most either; `a >> b` at most `a`
                // shifted by `b`'s least value.
                .rem, .mod, .bit_and, .shr => |tag| if (depth > 0) if (w.intInfo(@as(Inst.Index, @fromBackingInt(@intCast(t.a))).toRef())) |own| {
                    const a = w.rangeIn(w.term(data.bin_op.lhs), own, depth - 1);
                    const b = if (tag == .shr)
                        w.rangeIn(w.term(data.bin_op.rhs), w.intInfo(data.bin_op.rhs) orelse break :blk_none, depth - 1)
                    else
                        w.rangeIn(w.term(data.bin_op.rhs), own, depth - 1);
                    if (a.lo < 0 or b.lo < 0) break :blk_none;
                    const hi: i128 = switch (tag) {
                        .rem, .mod => if (b.lo >= 1) @min(a.hi, b.hi - 1) else break :blk_none,
                        .bit_and => @min(a.hi, b.hi),
                        else => if (b.lo < 128) a.hi >> @intCast(b.lo) else 0,
                    };
                    r = .{ .lo = @max(r.lo, 0), .hi = @min(r.hi, hi) };
                },
                else => {},
            }
        }
        // A merged value's bounds, and those of the values it is near.
        if (w.phi(t)) |p| {
            r = .{ .lo = @max(r.lo, p.lo), .hi = @min(r.hi, p.hi) };
            // Those values may be of a wider type than this one (a `u8`
            // count near the loop's `usize` index), so not by its limits.
            const wide: Type.IntInfo = .{ .signedness = info.signedness, .bits = 64 };
            if (depth > 0) {
                for (p.ups[0..p.n_ups]) |u| r.hi = @min(r.hi, w.rangeIn(u.x, wide, depth - 1).hi + u.k);
                if (p.low) |l| r.lo = @max(r.lo, w.rangeIn(l.x, wide, depth - 1).lo + l.k);
            }
        }
        // A loop's sum, by how far its index is.
        if (t.tag == .variable and depth > 0) for (w.s.cands.items) |g| {
            if (g.kind != .sum or !g.base.eql(t)) continue;
            const i = w.rangeIn(g.y, w.varInfo(g.w) orelse continue, depth - 1);
            if (i.hi < g.from) continue;
            r.hi = @min(r.hi, sumLimit(g, i.hi));
        };
        for (w.recent()) |f| {
            if (f.signed != signed) continue;
            const lim = limits(.{ .signedness = info.signedness, .bits = f.bits });
            if (f.a.eql(t)) {
                // `t < u` bounds `t` by one less than `u`'s largest value.
                const k: ?i128 = if (f.b.isConst()) f.b.value() else if (depth > 0 and (f.op == .lt or f.op == .le))
                    w.rangeIn(f.b, .{ .signedness = info.signedness, .bits = f.bits }, depth - 1).hi
                else
                    null;
                switch (f.op) {
                    .lt => r.hi = @min(r.hi, (k orelse lim.hi) - 1),
                    .le => if (k) |v| {
                        r.hi = @min(r.hi, v);
                    },
                    .eq => if (k) |v| {
                        r.lo = @max(r.lo, v);
                        r.hi = @min(r.hi, v);
                    },
                    .ne => {},
                }
            } else if (f.b.eql(t)) {
                const k: ?i128 = if (f.a.isConst()) f.a.value() else if (depth > 0 and (f.op == .lt or f.op == .le))
                    w.rangeIn(f.a, .{ .signedness = info.signedness, .bits = f.bits }, depth - 1).lo
                else
                    null;
                switch (f.op) {
                    .lt => r.lo = @max(r.lo, (k orelse lim.lo) + 1),
                    .le => if (k) |v| {
                        r.lo = @max(r.lo, v);
                    },
                    .eq => if (k) |v| {
                        r.lo = @max(r.lo, v);
                        r.hi = @min(r.hi, v);
                    },
                    .ne => {},
                }
            }
        }
        // `t != k` at an end of the bounds moves that end (`limit != 0`
        // makes `limit - 1` not wrap).
        for (w.recent()) |f| {
            if (f.signed != signed or f.op != .ne) continue;
            const k = if (f.a.eql(t) and f.b.isConst()) f.b.value() else if (f.b.eql(t) and f.a.isConst()) f.a.value() else continue;
            if (r.lo == k) r.lo += 1;
            if (r.hi == k) r.hi -= 1;
        }
        // A loop variable stepping by a constant (`stride`) keeps its
        // remainder by it: below 32 and a multiple of 4, `i` is at most 28.
        if (t.tag == .variable and w.s.cands.items.len != 0) for (w.s.cands.items) |g| {
            if (g.kind != .stride or !g.base.eql(t)) continue;
            const m: i128 = g.c;
            const rem = g.y.value();
            r.lo += @mod(rem - r.lo, m);
            r.hi -= @mod(r.hi - rem, m);
        };
        return r;
    }

    /// The least value of an exact unsigned product `a * b`, one of them
    /// a constant `c`: `c` when another exact product of the other is
    /// above a value (`2 * n` after `i < 4 * n`, so `n >= 1`), else 0.
    fn leastProduct(w: *const Walker, a: Term, b: Term) i128 {
        const c, const x = if (a.tag == .konst) .{ a, b } else if (b.tag == .konst) .{ b, a } else return 0;
        if (c.value() == 0) return 0;
        const m = w.multipleOf(x, 1, 64) orelse return 0;
        return if (m.positive) c.value() else 0;
    }

    /// The operands' terms of a minimum: a vector-style `min_int`, or the
    /// block Sema builds for a scalar `@min(x, y)`, `if (x < y) x else y`.
    fn minOperands(w: *const Walker, i: u32) ?[2]Term {
        const ir = w.ir;
        const tags = ir.instructions.items(.tag);
        const datas = ir.instructions.items(.data);
        switch (tags[i]) {
            .min_int => return .{ w.term(datas[i].bin_op.lhs), w.term(datas[i].bin_op.rhs) },
            .block => {
                const x = ir.extraData(Ir.Block, datas[i].ty_pl.payload);
                const blk_body = ir.bodySlice(x.end, x.data.body_len);
                if (blk_body.len != 1 or tags[@backingInt(blk_body[0])] != .cond_br) return null;
                const cb = datas[@backingInt(blk_body[0])].pl_op;
                const c = cb.operand.toIndex() orelse return null;
                if (tags[@backingInt(c)] != .cmp_lt) return null;
                const cx = ir.extraData(Ir.CondBr, cb.payload);
                if (cx.data.then_body_len != 1 or cx.data.else_body_len != 1) return null;
                const sides = ir.bodySlice(cx.end, 2);
                for (sides) |sd| if (tags[@backingInt(sd)] != .br or datas[@backingInt(sd)].br.block_inst != @as(Inst.Index, @fromBackingInt(i))) return null;
                const cmp = datas[@backingInt(c)].bin_op;
                if (datas[@backingInt(sides[0])].br.operand != cmp.lhs or datas[@backingInt(sides[1])].br.operand != cmp.rhs) return null;
                return .{ w.term(cmp.lhs), w.term(cmp.rhs) };
            },
            else => return null,
        }
    }

    const Multiple = struct { c: i128, positive: bool };

    /// An exact unsigned product `c * x` of at most `bits`, with `c` at
    /// least `min`, that a recent fact names, and whether a fact puts it
    /// above a value (so `x >= 1`).
    fn multipleOf(w: *const Walker, x: Term, min: i128, bits: u16) ?Multiple {
        var best: ?Multiple = null;
        for (w.recent()) |g| {
            if (g.signed) continue;
            for ([2]Term{ g.a, g.b }, 0..) |t, which| {
                const p = w.exactOperands(t, .mul_with_overflow) orelse continue;
                const c, const y = if (p[0].tag == .konst) .{ p[0], p[1] } else if (p[1].tag == .konst) .{ p[1], p[0] } else continue;
                if (!y.eql(x) or c.value() < min) continue;
                const own = w.intInfo(@as(Inst.Index, @fromBackingInt(@intCast(t.a))).toRef()) orelse continue;
                if (own.signedness == .signed or own.bits > bits) continue;
                const positive = which == 1 and g.op == .lt;
                if (best == null or positive) best = .{ .c = c.value(), .positive = positive };
                if (positive) return best;
            }
        }
        return best;
    }

    /// The facts searched: the most recent, which keeps a function with
    /// thousands of checks linear (fewer facts only prove less).
    fn recent(w: *const Walker) []const Fact {
        const all = w.s.facts.items;
        return all[all.len -| 64..];
    }

    /// Whether a fact implies `f`.
    fn holds(w: *const Walker, f: Fact) bool {
        for (w.recent()) |g| {
            if (g.signed != f.signed) continue;
            if (implies(g, f)) return true;
        }
        return false;
    }

    /// True or false if the facts decide `f`, a compare of operands of
    /// type `info`: directly, or for `<` and `<=` from facts on operands
    /// the facts make equal to `f`'s (`equals`), as `j < s.len` from `j <
    /// n` when `s.len == n` was asserted, or from `j < m` when `s.len == n`
    /// and `n == m` were. Facts name values, not places: a load after a
    /// store or a call is another value, which the facts before it do not
    /// name.
    fn proves(w: *const Walker, f: Fact, info: Type.IntInfo) ?bool {
        if (w.provesDirect(f, info)) |r| return r;
        if (f.op != .lt and f.op != .le) return null;
        // The recent equalities of two values, usually none.
        var eqs: [max_equal]Fact = undefined;
        var ne: usize = 0;
        for (w.recent()) |g| {
            if (g.op != .eq or g.signed != f.signed or g.a.isConst() or g.b.isConst()) continue;
            eqs[ne] = g;
            ne += 1;
            if (ne == max_equal) break;
        }
        if (ne == 0) return null;
        var as: [max_equal]Term = undefined;
        var bs: [max_equal]Term = undefined;
        const na = equals(eqs[0..ne], f.a, &as);
        const nb = equals(eqs[0..ne], f.b, &bs);
        for (as[0..na], 0..) |a, i| for (bs[0..nb], 0..) |b, j| {
            if (i == 0 and j == 0) continue;
            if (w.provesFacts(with(f, f.op, a, b))) |r| return r;
        };
        return null;
    }

    const max_equal = 6;

    /// `t`, then the values `eqs` make equal to it, directly and through
    /// one more equality, at most `max_equal` in all; returns how many.
    fn equals(eqs: []const Fact, t: Term, out: *[max_equal]Term) usize {
        out[0] = t;
        var n: usize = 1;
        var k: usize = 0;
        // `out[0]`, then the values equal to it.
        var expand: usize = 1;
        while (k < expand) : (k += 1) {
            for (eqs) |g| {
                const other = if (g.a.eql(out[k])) g.b else if (g.b.eql(out[k])) g.a else continue;
                if (for (out[0..n]) |o| (if (o.eql(other)) break true) else false) continue;
                out[n] = other;
                n += 1;
                if (n == max_equal) return n;
            }
            if (k == 0) expand = n;
        }
        return n;
    }

    /// `proves` from the facts on the operands alone, without their
    /// bounds: a fact on them or on an offset of them (`offsetHolds`),
    /// also for an exact `x - b` as `x` (`provesDirect`).
    fn provesFacts(w: *const Walker, f: Fact) ?bool {
        if (f.a.eql(f.b)) return f.op == .le;
        if (!f.signed) if (w.exactOperands(f.a, .sub_with_overflow)) |p| {
            if (w.holds(with(f, f.op, p[0], f.b)) or w.offsetHolds(with(f, f.op, p[0], f.b))) return true;
        };
        if (w.holds(f) or w.offsetHolds(f)) return true;
        if (w.holds(negate(f)) or w.offsetHolds(negate(f))) return false;
        return null;
    }

    /// `proves` without replacing operands.
    fn provesDirect(w: *const Walker, f: Fact, info: Type.IntInfo) ?bool {
        // Equal terms are one value.
        if (f.a.eql(f.b)) return f.op == .le or f.op == .eq;
        if (!f.signed and (f.op == .le or f.op == .lt)) {
            // Unsigned `a <= a + b` when the addition did not wrap
            // (`start <= end` of `s[start..][0..len]`).
            if (f.op == .le) if (w.exactOperands(f.b, .add_with_overflow)) |p| if (p[0].eql(f.a) or p[1].eql(f.a)) return true;
            // Unsigned `x - b <= y` from `x <= y`, and `x - b < y` from
            // `x < y`, or from `x <= y` when `b >= 1`, when the
            // subtraction did not wrap: then `x - b <= x`, and `< x` when
            // `b >= 1` (`s[j - 1]` after `s[j]`).
            if (w.exactOperands(f.a, .sub_with_overflow)) |p| {
                if (w.holds(with(f, f.op, p[0], f.b)) or w.offsetHolds(with(f, f.op, p[0], f.b))) return true;
                if (f.op == .lt and w.range(p[1], info).lo >= 1 and
                    (w.holds(with(f, .le, p[0], f.b)) or w.offsetHolds(with(f, .le, p[0], f.b)))) return true;
            }
        }
        if (w.holds(f) or w.offsetHolds(f)) return true;
        if (w.holds(negate(f)) or w.offsetHolds(negate(f))) return false;
        if (f.op == .lt or f.op == .le) {
            const ir = w.ir;
            // Unsigned `x % n < n`, `n` at least 1.
            if (!f.signed and f.a.tag == .inst) switch (ir.instructions.items(.tag)[f.a.a]) {
                .rem, .mod => if (w.term(ir.instructions.items(.data)[f.a.a].bin_op.rhs).eql(f.b) and w.range(f.b, info).lo >= 1) return true,
                else => {},
            };
            // `x < y` from `x < @min(y, z)` (or `<=`).
            for (w.recent()) |g| {
                if (g.signed != f.signed or !g.a.eql(f.a) or g.b.tag != .inst) continue;
                if (g.op != .lt and !(g.op == .le and f.op == .le)) continue;
                const m = w.minOperands(g.b.a) orelse continue;
                if (m[0].eql(f.b) or m[1].eql(f.b)) return true;
            }
        }
        // `x + 1 <= y` from `x < y`: then `x + 1 <= y <= max`, so even a
        // wrapping `+%` computed `x + 1` exactly.
        if (f.op == .le) if (w.plusOne(f.a, false)) |x| {
            if (w.holds(with(f, .lt, x, f.b))) return true;
        };
        // `x < y` from `x + 1 <= y` (an earlier slice end check), only for
        // an addition that did not wrap: `maxInt +% 1` is 0.
        if (f.op == .lt) for (w.recent()) |g| {
            if (g.op != .le or g.signed != f.signed or !g.b.eql(f.b)) continue;
            if (w.plusOne(g.a, true)) |x| if (x.eql(f.a)) return true;
        };
        // Bounds: `a < b` when every value of `a` is below every value of
        // `b`, false when none is, and so on.
        const a = w.range(f.a, info);
        const b = w.range(f.b, info);
        return switch (f.op) {
            .lt => if (a.hi < b.lo) true else if (a.lo >= b.hi) false else null,
            .le => if (a.hi <= b.lo) true else if (a.lo > b.hi) false else null,
            .eq => if (a.hi < b.lo or a.lo > b.hi) false else if (a.lo == a.hi and b.lo == b.hi and a.lo == b.lo) true else null,
            .ne => if (a.hi < b.lo or a.lo > b.hi) true else if (a.lo == a.hi and b.lo == b.hi and a.lo == b.lo) false else null,
        };
    }
};

/// The integer type of a value of type `ty`, if of at most 64 bits: an
/// enum's is its tag's. A backend reads either as its width's low bits
/// (docs/slop/architecture.md, "Narrow integers"), so an undefined one is
/// within the type too. That an enum has a name for it is not assumed.
fn valueInfo(ip: *const InternPool, ty: Index) ?Type.IntInfo {
    switch (Type.class(ip, ty)) {
        .int, .@"enum" => {},
        else => return null,
    }
    const info = Type.intInfo(ip, ty);
    return if (info.bits <= 64 and info.bits > 0) info else null;
}

/// Whether an instruction (other than those `Walker.instruction` handles
/// itself) may write memory, or let writes of another thread be seen
/// (atomics). Any tag not known to do neither may.
fn writesMemory(tag: Inst.Tag) bool {
    return switch (tag) {
        .arg, .alloc, .load, .add_wrap, .sub_wrap, .mul_wrap, .add_with_overflow, .sub_with_overflow, .mul_with_overflow, .add_float, .sub_float, .mul_float, .div_float, .div_trunc, .div_floor, .div_ceil, .rem, .mod, .min_float, .max_float, .neg_float, .sqrt, .sin, .cos, .tan, .exp, .exp2, .log, .log2, .log10, .abs_float, .floor, .ceil, .round, .trunc_float, .mul_add, .bit_and, .bit_or, .xor, .shl, .shr, .not, .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq, .cmp_vector, .reduce, .min_int, .max_int, .select, .shuffle, .intcast, .trunc, .float_cast, .float_from_int, .int_from_float, .bitcast, .clz, .ctz, .popcount, .byte_swap, .bit_reverse, .int_from_bool, .int_from_ptr, .ptr_from_int, .ret_addr, .frame_addr, .extern_ptr, .extern_pcrel, .extern_tls, .tls_ptr, .save_err_return_trace_index, .ret, .unreach, .trap, .struct_field_ptr, .struct_field_val, .ptr_elem_ptr, .slice_elem_ptr, .slice_elem_val, .array_elem_val, .slice_ptr, .slice_len, .slice, .ptr_add, .is_non_null, .optional_payload, .optional_payload_ptr, .wrap_optional, .is_non_err, .unwrap_errunion_payload, .unwrap_errunion_err, .unwrap_errunion_payload_ptr, .wrap_errunion_payload, .wrap_errunion_err, .aggregate_init, .union_init, .get_union_tag, .dbg_stmt, .dbg_inline_begin, .dbg_inline_end => false,
        else => true,
    };
}

/// Whether a body is a check's failure: it ends in `unreach` or `trap`.
fn isCold(ir: *const Ir, body: []const Inst.Index) bool {
    if (body.len == 0) return false;
    return switch (ir.instructions.items(.tag)[@backingInt(body[body.len - 1])]) {
        .unreach, .trap => true,
        else => false,
    };
}

/// Whether a body is a check's failure and nothing in it leads past it.
fn isPanic(ir: *const Ir, body: []const Inst.Index) bool {
    if (!isCold(ir, body)) return false;
    for (body) |inst| switch (ir.instructions.items(.tag)[@backingInt(inst)]) {
        .block, .loop, .cond_br, .switch_br, .br, .repeat => return false,
        else => {},
    };
    return true;
}

/// `a tag b` as a fact, for operands of type `info`. `>` and `>=` swap
/// their operands into `<` and `<=`.
fn fact(tag: Inst.Tag, a: Term, b: Term, info: Type.IntInfo) Fact {
    const f: Fact = .{ .op = undefined, .signed = info.signedness == .signed, .bits = @intCast(info.bits), .a = a, .b = b };
    return switch (tag) {
        .cmp_lt => with(f, .lt, a, b),
        .cmp_lte => with(f, .le, a, b),
        .cmp_gt => with(f, .lt, b, a),
        .cmp_gte => with(f, .le, b, a),
        .cmp_eq => with(f, .eq, a, b),
        .cmp_neq => with(f, .ne, a, b),
        else => unreachable,
    };
}

fn with(f: Fact, op: Op, a: Term, b: Term) Fact {
    var g = f;
    g.op = op;
    g.a = a;
    g.b = b;
    return g;
}

/// The fact that holds where `f` does not: integers are totally ordered.
fn negate(f: Fact) Fact {
    return switch (f.op) {
        .lt => with(f, .le, f.b, f.a),
        .le => with(f, .lt, f.b, f.a),
        .eq => with(f, .ne, f.a, f.b),
        .ne => with(f, .eq, f.a, f.b),
    };
}

/// Whether `a op b` holds for constants.
fn holdsConst(op: Op, a: i128, b: i128) bool {
    return switch (op) {
        .lt => a < b,
        .le => a <= b,
        .eq => a == b,
        .ne => a != b,
    };
}

/// Whether fact `g` alone implies `f` (same operands): `a < b` gives
/// `a <= b` and `a != b` both ways, `a == b` gives `a <= b` both ways.
/// Facts compare values, so this holds whatever their types' widths.
fn implies(g: Fact, f: Fact) bool {
    const same = g.a.eql(f.a) and g.b.eql(f.b);
    const swapped = g.a.eql(f.b) and g.b.eql(f.a);
    return switch (f.op) {
        .lt => same and g.op == .lt,
        .le => (same and (g.op == .le or g.op == .lt or g.op == .eq)) or (swapped and g.op == .eq),
        .eq => (same or swapped) and g.op == .eq,
        .ne => (same or swapped) and (g.op == .ne or (g.op == .lt)),
    };
}

test "implies" {
    const x: Term = .{ .tag = .inst, .a = 1 };
    const y: Term = .{ .tag = .inst, .a = 2 };
    const lt: Fact = .{ .op = .lt, .signed = false, .bits = 64, .a = x, .b = y };
    try testing.expect(implies(lt, .{ .op = .le, .signed = false, .bits = 64, .a = x, .b = y }));
    try testing.expect(implies(lt, .{ .op = .ne, .signed = false, .bits = 64, .a = y, .b = x }));
    try testing.expect(!implies(lt, .{ .op = .lt, .signed = false, .bits = 64, .a = y, .b = x }));
    try testing.expect(implies(negate(lt), .{ .op = .le, .signed = false, .bits = 64, .a = y, .b = x }));
}

test "Numbers forgets as a map that is rebuilt" {
    const gpa = testing.allocator;
    var numbers: Numbers = .{};
    defer {
        numbers.log.deinit(gpa);
        gpa.free(numbers.heads);
    }
    // What is there, by `x`, and in the order it was added.
    var model: [300]?u32 = @splat(null);
    var order: [300]u32 = undefined;
    var len: usize = 0;
    var rng: std.Random.DefaultPrng = .init(0);
    const rand = rng.random();
    for (0..3000) |step| {
        const x = rand.uintLessThan(u32, model.len);
        const key: Key = .{ .tag = .load, .ty = .none, .x = x, .a = .none, .b = .none };
        try testing.expectEqual(model[x], if (numbers.get(key)) |t| t.a else null);
        if (model[x] == null) {
            _ = try numbers.getOrAdd(gpa, key, .{ .tag = .inst, .a = @intCast(step) });
            model[x] = @intCast(step);
            order[len] = x;
            len += 1;
        }
        if (step % 500 == 499) {
            const keep = rand.uintAtMost(usize, len);
            numbers.drop(keep);
            for (order[keep..len]) |y| model[y] = null;
            len = keep;
        }
    }
}
