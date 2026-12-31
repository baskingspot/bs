//! Copy elision for values that live in memory, as both backends that bs
//! has of its own decide it (docs/slop/architecture.md, "Copy elision"):
//! which local or value is the function's result memory, which `*const`
//! locals are their initializer's memory, which loads are read in place,
//! and which aggregates and call results are built where they are stored.
//! These are decisions over the IR and `Ssa`; the backend keeps them and
//! acts on them when it emits.
//!
//! `cg` is a backend's `CodeGen`. It has the fields `ir`, `ip`, `ssa`,
//! `gpa`, `fn_ty` and `homes` (whose `.none` is a value no pass placed and
//! whose `.result` is an offset into the result), the results of these
//! passes (`rvo_alloc`, `copy_of`, `copy_private`, `slot_alias`,
//! `payload_region` and `in_place`), and these functions:
//! - `typeOf`, `passInRegs`, `inPair`, `inFloat`, `inVec`, `autoClass` and
//!   `extendsWide`, about types; `allocAlignment`, `calleeCc`.
//! - `readResult(load, last)`: `load` of `rvo_alloc` reads the result's
//!   memory; `last` when only the `ret` right after it reads it.
//! - `readInPlace(load)` places a load where its pointer points, and
//!   `placed` says whether an instruction has a home already.
//! - `loadsInPlace(ty)`: whether a load of `ty` is a copy of memory.
//! - `keptPointer(p)`: the value that has to stay alive for the memory at
//!   `p` to be read later, or null if it cannot be: a variable that
//!   `Ssa.plan` may keep in a register has none.
//! - `deferOperands(value, before)`: the backend's own loads read in place.
//! - `aliased(alloc)`: an alloc that the backend made another value's
//!   memory. `convertsInPlace(v)`: a bitcast that can write any memory.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Error = Allocator.Error;

const InternPool = @import("../InternPool.zig");
const Index = InternPool.Index;
const Ir = @import("../Ir.zig");
const Inst = Ir.Inst;
const Ref = Inst.Ref;
const Type = @import("../type.zig");
const Ssa = @import("Ssa.zig");

/// Before liveness, in a function that returns through memory: an `alloc`
/// of the result type whose load every `ret` returns (the load being the
/// last value of the `ret`'s block, so nothing else reads it, or see
/// `rvoEarlyLoad`) is the result's memory (`rvo_alloc`): its home is the
/// pointer the caller passed, and the load and the copy at the `ret` go.
/// The caller's result memory is a slot of its own, which nothing else can
/// reach.
pub fn resultAlloc(cg: anytype) void {
    const ir = cg.ir;
    const ip = cg.ip;
    const f = cg.ssa;
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    const ret_ty = cg.fn_ty.return_type;
    if (cg.fn_ty.cc != .auto or cg.autoClass(ret_ty) != .memory or cg.extendsWide(ret_ty)) return;
    var rvo: ?Inst.Index = null;
    for (f.layout.items) |block| {
        const b = f.blocks.items[@backingInt(block)];
        if (b.term.tag != .ret) continue;
        // A constant is copied to the result's memory as usual.
        const l = datas[@backingInt(b.term.inst)].un_op.toIndex() orelse continue;
        const last = lastComputed(cg, block);
        // An error in a slot of its own is copied as usual: it does not
        // overlap the result's memory.
        if (tags[@backingInt(l)] == .wrap_errunion_err) continue;
        // A call's result that the callee writes there (`planRetCalls`).
        if (retCall(cg, l) != null) continue;
        if (tags[@backingInt(l)] != .load) return;
        const a = datas[@backingInt(l)].ty_op.operand.toIndex() orelse return;
        if (tags[@backingInt(a)] != .alloc or datas[@backingInt(a)].ty == .none) return;
        const a_ty = datas[@backingInt(a)].ty;
        // A `*const` one is forwarded instead (`Ssa.plan`).
        const flags = Type.ptrInfo(ip, a_ty).flags;
        if (Type.ptrInfo(ip, a_ty).child != ret_ty or flags.is_volatile or flags.is_const) return;
        if (cg.allocAlignment(a_ty) > @min(Type.abiAlignment(ip, ret_ty), 16)) return;
        if (rvo != null and rvo.? != a) return;
        if (last != l and !rvoEarlyLoad(cg, l, a)) return;
        rvo = a;
    }
    const a = rvo orelse return;
    cg.rvo_alloc = a;
    for (f.layout.items) |block| {
        const b = f.blocks.items[@backingInt(block)];
        if (b.term.tag != .ret) continue;
        const l = datas[@backingInt(b.term.inst)].un_op.toIndex() orelse continue;
        if (tags[@backingInt(l)] != .load) continue;
        // A load read before its block (an error union's check for
        // the error return trace) reads the result's memory.
        cg.readResult(l, lastComputed(cg, block) == l);
    }
}

/// The last value of `block`, ignoring lines.
fn lastComputed(cg: anytype, block: Ssa.Block.Index) ?Inst.Index {
    const values = cg.ssa.blockInsts(block);
    return for (0..values.len) |k| {
        const v = values[values.len - 1 - k];
        if (cg.ir.instructions.items(.tag)[@backingInt(v)] != .dbg_stmt) break v;
    } else null;
}

/// Before liveness: a `*const` alloc stored to once, with a value that
/// always lives in memory, is that memory (`copy_of`) if the value is in
/// place when the alloc is emitted; its slot is not shared
/// (`copy_private`), and values do not change, so the memory holds the
/// initializer for as long as the alloc's address is used. A value
/// initializes at most one alloc, so allocs keep distinct addresses.
pub fn initializers(cg: anytype) Error!void {
    const ir = cg.ir;
    const ip = cg.ip;
    const f = cg.ssa;
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    const gpa = cg.gpa;
    for (f.values.items(.inst)) |inst| {
        if (tags[@backingInt(inst)] != .store) continue;
        const bin = datas[@backingInt(inst)].bin_op;
        const a = bin.lhs.toIndex() orelse continue;
        if (tags[@backingInt(a)] != .alloc) {
            // A store into part of an alloc: it is not a copy.
            if (frameRoot(ir, bin.lhs)) |root| try cg.copy_of.put(gpa, @backingInt(root), no_copy);
            continue;
        }
        if (datas[@backingInt(a)].ty == .none) continue;
        const info = Type.ptrInfo(ip, datas[@backingInt(a)].ty);
        if (!info.flags.is_const or info.flags.is_volatile or a == cg.rvo_alloc) continue;
        const gop = try cg.copy_of.getOrPut(gpa, @backingInt(a));
        if (gop.found_existing) {
            gop.value_ptr.* = no_copy;
            continue;
        }
        gop.value_ptr.* = no_copy;
        const v = bin.rhs.toIndex() orelse continue;
        const ty = cg.typeOf(bin.rhs);
        const size = Type.abiSize(ip, ty);
        if (size == 0 or cg.passInRegs(ty) or cg.inPair(ty)) continue;
        if ((try cg.copy_private.getOrPut(gpa, @backingInt(v))).found_existing) continue;
        gop.value_ptr.* = @backingInt(v);
    }
}

/// Before liveness: the value that a block's only `br` passes, in memory,
/// is computed in the block's slot (`slot_alias`), which is not shared.
/// Then `planPayloadRegions`.
pub fn blockResults(cg: anytype) Error!void {
    const ir = cg.ir;
    const ip = cg.ip;
    const f = cg.ssa;
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    const gpa = cg.gpa;
    var brs: std.array_hash_map.Auto(u32, u32) = .empty;
    defer brs.deinit(gpa);
    for (f.layout.items) |block| {
        const t = f.blocks.items[@backingInt(block)].term;
        if (t.tag != .jump or tags[@backingInt(t.inst)] != .br) continue;
        const br = datas[@backingInt(t.inst)].br;
        if (datas[@backingInt(br.block_inst)].ty_pl.ty == .void_type) continue; // Most: no slot.
        const gop = try brs.getOrPut(gpa, @backingInt(br.block_inst));
        gop.value_ptr.* = if (gop.found_existing) no_copy else if (br.operand.toIndex()) |v| @backingInt(v) else no_copy;
    }
    for (brs.keys(), brs.values()) |blk, v| {
        if (v == no_copy) continue;
        const ty = datas[blk].ty_pl.ty;
        if (ir.typeOfIndex(@fromBackingInt(v), ip) != ty) continue;
        if (Type.abiSize(ip, ty) == 0 or cg.passInRegs(ty) or cg.inPair(ty) or cg.inFloat(ty) or cg.inVec(ty)) continue;
        try cg.copy_private.put(gpa, blk, {});
        try cg.slot_alias.put(gpa, v, blk);
    }
    try planPayloadRegions(cg);
}

/// `var x = f() catch unreachable` and the like, with a result in memory:
/// alloc `x` stored once, outside loops, with a block whose only `br`
/// passes the payload of call `f()`'s error union, which is otherwise only
/// tested for an error. The call's result, the block's and `x` share one
/// frame region (`payload_region`): the error union, whose payload is the
/// block's result and `x`, so neither the unwrap nor the store copies.
/// The call is the block's and the alloc's first writer: every other use of
/// `x` comes after the store in the layout, and outside loops a block
/// comes after the ones that reach it.
fn planPayloadRegions(cg: anytype) Error!void {
    const ir = cg.ir;
    const ip = cg.ip;
    const f = cg.ssa;
    const gpa = cg.gpa;
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    var any = false;
    var it = cg.slot_alias.iterator();
    while (it.next()) |e| {
        const v = e.key_ptr.*;
        if (tags[v] != .unwrap_errunion_payload) continue;
        const w = datas[v].ty_op.operand.toIndex() orelse continue;
        if (tags[@backingInt(w)] == .call) any = true;
    }
    if (!any) return;
    // Uses by instruction, and the one user of those used once (the last
    // one seen otherwise), with the user's layout position.
    const n = ir.instructions.len;
    const scratch = try gpa.alloc(u32, 3 * n);
    defer gpa.free(scratch);
    const uses = scratch[0..n];
    const user = scratch[n .. 2 * n];
    const pos = scratch[2 * n ..];
    @memset(uses, 0);
    @memset(pos, std.math.maxInt(u32));
    const Count = struct {
        uses: []u32,
        user: []u32,
        at: u32,
        const Self = @This();
        pub fn use(c: Self, r: Ref) void {
            const i = @backingInt(r.toIndex() orelse return);
            c.uses[i] += 1;
            c.user[i] = c.at;
        }
    };
    var p: u32 = 0;
    for (f.layout.items) |block| {
        for (f.blockInsts(block)) |inst| {
            pos[@backingInt(inst)] = p;
            p += 1;
            Ssa.forEachOperand(ir, inst, Count{ .uses = uses, .user = user, .at = @backingInt(inst) });
        }
        const t = f.blocks.items[@backingInt(block)].term;
        if (t.tag != .fallthrough and t.tag != .noreturn) Ssa.forEachOperand(ir, t.inst, Count{ .uses = uses, .user = user, .at = @backingInt(t.inst) });
        p += 1;
    }
    var it2 = cg.slot_alias.iterator();
    while (it2.next()) |e| {
        const v = e.key_ptr.*;
        const blk = e.value_ptr.*;
        if (tags[v] != .unwrap_errunion_payload or uses[v] != 1 or uses[blk] != 1) continue;
        const w = @backingInt(datas[v].ty_op.operand.toIndex() orelse continue);
        if (tags[w] != .call or pos[w] == std.math.maxInt(u32)) continue;
        const eu_ty = ir.typeOfIndex(@fromBackingInt(w), ip);
        if (cg.passInRegs(eu_ty) or cg.inPair(eu_ty) or Type.abiAlignment(ip, eu_ty) > 16) continue;
        const st = user[blk];
        if (tags[st] != .store or datas[st].bin_op.rhs.toIndex() != @as(Inst.Index, @fromBackingInt(blk))) continue;
        const x = @backingInt(datas[st].bin_op.lhs.toIndex() orelse continue);
        if (tags[x] != .alloc or datas[x].ty == .none or pos[x] == std.math.maxInt(u32) or pos[x] > pos[w]) continue;
        if (cg.rvo_alloc) |r| if (@backingInt(r) == x) continue;
        const info = Type.ptrInfo(ip, datas[x].ty);
        if (info.flags.is_volatile or info.child != ir.typeOfIndex(@fromBackingInt(v), ip) or cg.allocAlignment(datas[x].ty) > 16) continue;
        if (cg.copy_of.get(x)) |c| if (c != no_copy) continue;
        if (cg.aliased(x)) continue;
        // The store is outside loops; the call's other users test it.
        const ok = for (f.layout.items) |block| {
            const values = f.blockInsts(block);
            if (values.len != 0 and pos[@backingInt(values[0])] <= pos[st] and pos[st] <= pos[@backingInt(values[values.len - 1])]) {
                break f.block_loop.items[@backingInt(block)] == Ssa.no_loop;
            }
        } else false;
        if (!ok) continue;
        // Every use of `x` other than the store comes after it, and the
        // call's users are the unwrap and error tests.
        const Check = struct {
            x: u32,
            w: u32,
            v: u32,
            st: u32,
            at: u32,
            pos: []const u32,
            tags: []const Inst.Tag,
            bad: *bool,
            const Self = @This();
            pub fn use(c: Self, r: Ref) void {
                const i = @backingInt(r.toIndex() orelse return);
                if (i == c.x and c.at != c.st and !(c.pos[c.at] != std.math.maxInt(u32) and c.pos[c.at] > c.pos[c.st])) c.bad.* = true;
                if (i == c.w and c.at != c.v) switch (c.tags[c.at]) {
                    .is_non_err, .unwrap_errunion_err => {},
                    else => c.bad.* = true,
                };
            }
        };
        var bad = false;
        for (f.layout.items) |block| {
            for (f.blockInsts(block)) |inst| {
                Ssa.forEachOperand(ir, inst, Check{ .x = x, .w = w, .v = v, .st = st, .at = @backingInt(inst), .pos = pos, .tags = tags, .bad = &bad });
            }
            const t = f.blocks.items[@backingInt(block)].term;
            if (t.tag != .fallthrough and t.tag != .noreturn) {
                // A terminator that reads `x` or the call (other than the
                // unwrap's `br`, which passes `v`) keeps the copies.
                var tr = false;
                const Reads = struct {
                    a: u32,
                    b: u32,
                    found: *bool,
                    const Self = @This();
                    pub fn use(c: Self, r: Ref) void {
                        const i = @backingInt(r.toIndex() orelse return);
                        if (i == c.a or i == c.b) c.found.* = true;
                    }
                };
                Ssa.forEachOperand(ir, t.inst, Reads{ .a = x, .b = w, .found = &tr });
                if (tr) bad = true;
            }
            if (bad) break;
        }
        if (bad) continue;
        try cg.payload_region.put(gpa, x, .{ w, blk });
        try cg.copy_private.put(gpa, w, {});
    }
}

/// Whether load `l` of alloc `a`, returned by a `ret` in a later block,
/// still holds `a`'s memory wherever it is used, so that `a` can be the
/// result's memory (`rvo_alloc`) with `l` read in place: `l` is in no
/// loop, its other users only test it for an error, and `a`'s address
/// (or one derived from it) is only loaded from, or stored to before `l`,
/// in the layout, which puts a block after the ones that reach it outside
/// loops.
fn rvoEarlyLoad(cg: anytype, l: Inst.Index, a: Inst.Index) bool {
    const ir = cg.ir;
    const f = cg.ssa;
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    const Uses = struct {
        target: Inst.Index,
        found: bool = false,
        const Self = @This();
        pub fn use(u: *Self, r: Ref) void {
            if (r.toIndex() == u.target) u.found = true;
        }
    };
    var before = true;
    // The pointers derived from `a`, by layout position; few.
    var derived: [128]Inst.Index = undefined;
    derived[0] = a;
    var n: usize = 1;
    for (f.layout.items) |block| {
        const values = f.blockInsts(block);
        for (values) |v| {
            const vi = @backingInt(v);
            if (v == l) {
                if (f.block_loop.items[@backingInt(block)] != Ssa.no_loop) return false;
                before = false;
                continue;
            }
            var u: Uses = .{ .target = l };
            Ssa.forEachOperand(ir, v, &u);
            if (u.found) switch (tags[vi]) {
                .is_non_err => {},
                else => return false,
            };
            for (derived[0..n]) |d| {
                var du: Uses = .{ .target = d };
                Ssa.forEachOperand(ir, v, &du);
                if (!du.found) continue;
                switch (tags[vi]) {
                    .load => {},
                    .store => if (datas[vi].bin_op.lhs != d.toRef() or datas[vi].bin_op.rhs == d.toRef() or !before) return false,
                    .struct_field_ptr, .errunion_payload_ptr_set, .optional_payload_ptr_set, .ptr_elem_ptr, .ptr_add => {
                        if (tags[vi] == .errunion_payload_ptr_set or tags[vi] == .optional_payload_ptr_set) {
                            if (!before) return false;
                        }
                        if (tags[vi] == .ptr_elem_ptr or tags[vi] == .ptr_add) {
                            if (ir.extraData(Ir.Bin, datas[vi].ty_pl.payload).data.lhs != d.toRef()) return false;
                        }
                        if (n == derived.len) return false;
                        derived[n] = v;
                        n += 1;
                    },
                    else => return false,
                }
                break;
            }
        }
        const t = f.blocks.items[@backingInt(block)].term;
        if (t.tag != .ret) {
            var u: Uses = .{ .target = l };
            Ssa.forEachOperand(ir, t.inst, &u);
            if (u.found and t.tag != .fallthrough and t.tag != .noreturn) return false;
            for (derived[0..n]) |d| {
                var du: Uses = .{ .target = d };
                Ssa.forEachOperand(ir, t.inst, &du);
                if (du.found and t.tag != .fallthrough and t.tag != .noreturn) return false;
            }
        }
    }
    return !before;
}

/// Before allocation, copies decided with liveness:
/// - A load of a value that lives in memory whose only user is a later
///   `.auto` call, a store, or the `ret` of a function that returns
///   through memory, in the same block or the next one on its path (whose
///   only predecessor it is), with nothing between that may write memory,
///   is not copied to a slot of its own: the call, store or `ret` copies
///   the value from where the load points (`Home.deferred`). The pointer
///   then lives until that use. The call copies its arguments one at a
///   time, and neither the outgoing area nor the caller's result memory
///   overlaps the memory read. A store's destination must be the memory
///   read or not overlap it (`sameOrDisjoint`): the copy goes forward,
///   where upstream's ReleaseSafe build copies with `memmove`.
/// - An aggregate or union in memory whose only user is a store right
///   after it is built in the stored-to memory (`in_place`). The store's
///   pointer is live across the aggregate's lowering, which clobbers, so
///   it is not in a register the lowering writes. The elements are values
///   already computed, and none is read from memory lazily (a load is read
///   in place only by a call, a store, a `ret`, a vector operation or a
///   read of part of it), so writing the memory early changes nothing. So
///   is one that a `ret` right after it returns, in this function's result
///   memory, which nothing else in the function points to (`planRetCalls`
///   keeps its values out of it there).
/// - A call that returns in memory, whose only user is a store right after
///   it to a fresh `var`, writes its result there: the alloc comes right
///   before the call, so nothing has its address yet, the callee included.
pub fn planDeferred(cg: anytype, pred: []u32) Error!void {
    const ir = cg.ir;
    const f = cg.ssa;
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    const fate = f.live.items(.fate);
    const ret_deferred = cg.fn_ty.cc == .auto and cg.autoClass(cg.fn_ty.return_type) == .memory;
    // Each block's predecessor when it has exactly one, after forwarding.
    const pos = try cg.gpa.alloc(u32, f.blocks.items.len);
    defer cg.gpa.free(pos);
    const none = std.math.maxInt(u32);
    @memset(pred[0..f.blocks.items.len], none);
    for (f.layout.items, 0..) |block, li| pos[@backingInt(block)] = @intCast(li);
    for (f.blocks.items, 0..) |b, bi| {
        // An empty block forwarded to its target emits nothing.
        if (@backingInt(f.fwd.items[bi]) != bi) continue;
        const t = b.term;
        switch (t.tag) {
            .jump, .fallthrough => addPred(cg, pred, t.succ[0], @intCast(bi)),
            .branch => for (t.succ) |x| addPred(cg, pred, x, @intCast(bi)),
            .switch_br => {
                const extra = ir.extraData(Ir.SwitchBr, datas[@backingInt(t.inst)].pl_op.payload);
                for (f.switchCases(t, extra.data.cases_len)) |c| addPred(cg, pred, @backingInt(c), @intCast(bi));
                addPred(cg, pred, t.succ[1], @intCast(bi));
            },
            .noreturn, .ret, .unreach => {},
        }
    }
    for (f.layout.items, 0..) |block, li| {
        const b = f.blocks.items[@backingInt(block)];
        // A load may also be read where it is used in the next block on
        // its path, if that block's only predecessor, earlier in the
        // layout, branches to it without writing memory.
        const prev: []const Inst.Index = if (pred[@backingInt(block)] < none - 1 and pos[pred[@backingInt(block)]] < li) prev: {
            const p: Ssa.Block.Index = @fromBackingInt(pred[@backingInt(block)]);
            const t = f.blocks.items[@backingInt(p)].term;
            if (t.tag == .jump) {
                if (tags[@backingInt(t.inst)] != .br) break :prev &.{};
                const ty = cg.typeOf(datas[@backingInt(t.inst)].br.operand);
                if (Type.abiSize(cg.ip, ty) != 0 and !cg.passInRegs(ty)) break :prev &.{};
            }
            break :prev f.blockInsts(p);
        } else &.{};
        const values = f.blockInsts(block);
        for (values, 0..) |u, k| {
            if (fate[@backingInt(u)] != .normal) continue;
            switch (tags[@backingInt(u)]) {
                .call => {
                    const data = datas[@backingInt(u)];
                    if (cg.calleeCc(data) != .auto) continue;
                    const extra = ir.extraData(Ir.Call, data.pl_op.payload);
                    for (ir.refSlice(extra.end, extra.data.args_len)) |arg| deferLoad(cg, arg, values[0..k], prev, f.live.items(.def)[@backingInt(u)]);
                },
                .store => {
                    const bin = datas[@backingInt(u)].bin_op;
                    // Not the initializer of a `*const` alloc that is its
                    // memory (`initializers`), which needs a slot.
                    if (bin.rhs.toIndex()) |l| if (tags[@backingInt(l)] == .load and !cg.copy_private.contains(@backingInt(l)) and
                        sameOrDisjoint(cg, datas[@backingInt(l)].ty_op.operand, bin.lhs))
                        deferLoad(cg, bin.rhs, values[0..k], prev, f.live.items(.def)[@backingInt(u)]);
                    try storeInPlace(cg, u, values[0..k]);
                },
                else => cg.deferOperands(u, values[0..k]),
            }
        }
        if (ret_deferred and b.term.tag == .ret and tags[@backingInt(b.term.inst)] == .ret) {
            deferLoad(cg, datas[@backingInt(b.term.inst)].un_op, values, prev, 2 * (b.start + b.len) + 1);
            try retInPlace(cg, datas[@backingInt(b.term.inst)].un_op, values);
        }
    }
}

/// Defers load `arg` (`planDeferred`) if it is one of the last `before`
/// values, or of the `prev` values that run before them, with only values
/// that write no memory after it, and its only user is at position `at`.
pub fn deferLoad(cg: anytype, arg: Ref, before: []const Inst.Index, prev: []const Inst.Index, at: u32) void {
    const ir = cg.ir;
    const f = cg.ssa;
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    const live = f.live.slice();
    const uses = live.items(.uses);
    const def = live.items(.def);
    const end = live.items(.end);
    const crosses = live.items(.crosses);
    const fate = live.items(.fate);
    const share = live.items(.share);
    const fwd = live.items(.fwd);
    const cl = f.clobbers.items;
    const l = arg.toIndex() orelse return;
    const li = @backingInt(l);
    if (tags[li] != .load or uses[li] != 1 or fate[li] != .normal or fwd[li] != Ssa.no_tie) return;
    if (cg.placed(l)) return; // the result's own alloc
    const ty = datas[li].ty_op.ty;
    if (Type.abiSize(cg.ip, ty) == 0 or !cg.loadsInPlace(ty)) return;
    if (!Ssa.removable(ir, cg.ip, l)) return; // volatile
    const found = for (0..@min(before.len + prev.len, 32)) |j| {
        const v = if (j < before.len) before[before.len - 1 - j] else prev[prev.len + before.len - 1 - j];
        if (v == l) break true;
        switch (tags[@backingInt(v)]) {
            .dbg_stmt, .dbg_inline_begin, .dbg_inline_end => {},
            // A block's result is written by its `br`s, which are
            // terminators.
            .block => {},
            else => if (!Ssa.removable(ir, cg.ip, v)) break false,
        }
    } else false;
    if (!found) return;
    const ptr = datas[li].ty_op.operand;
    if (ptr.toIndex()) |p0| {
        // The pointer a forwarded load reads may be a folded address.
        const held = if (fwd[@backingInt(p0)] != Ssa.no_tie) fwd[@backingInt(p0)] else @backingInt(p0);
        const p = cg.keptPointer(held) orelse return;
        if (share[p] != Ssa.no_tie or fate[p] != .normal) return;
        end[p] = @max(end[p], at);
        crosses[p] = crosses[p] or cl[at][0] != cl[def[p]][0] or cl[at][1] != cl[def[p]][1];
    }
    cg.readInPlace(l);
}

/// Whether value `v`, an aggregate or a call, may be built in place: its
/// only user is the store or `ret` that follows it, and it lives in
/// memory with no home planned yet.
fn buildsInPlace(cg: anytype, v: Inst.Index, before: []const Inst.Index) bool {
    const vi = @backingInt(v);
    const live = cg.ssa.live.slice();
    if (live.items(.uses)[vi] != 1 or live.items(.fate)[vi] != .normal) return false;
    if (lastOf(cg.ir, before) != v) return false;
    const ty = cg.ir.typeOfIndex(v, cg.ip);
    if (Type.abiSize(cg.ip, ty) == 0 or cg.passInRegs(ty) or cg.inPair(ty) or cg.inFloat(ty) or cg.inVec(ty)) return false;
    // A store must not write a vector's padding.
    if (cg.ip.keyTag(ty) == .vector_type and Type.laneBytes(cg.ip, ty) != Type.abiSize(cg.ip, ty)) return false;
    // An initializer that is its `*const` alloc's memory (`initializers`).
    if (cg.copy_private.count() != 0 and cg.copy_private.contains(vi)) return false;
    return !cg.placed(v);
}

/// Builds the aggregate that store `st` stores in place (`planDeferred`)
/// if it is the last of the `before` values, ignoring debug markers.
fn storeInPlace(cg: anytype, st: Inst.Index, before: []const Inst.Index) Error!void {
    const ir = cg.ir;
    const ip = cg.ip;
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    const bin = datas[@backingInt(st)].bin_op;
    const v = bin.rhs.toIndex() orelse return;
    const vi = @backingInt(v);
    // `x.* = try f()`: the payload of a call's result is copied straight
    // to the store's memory; the call's own memory does not overlap it.
    const unwrap = tags[vi] == .unwrap_errunion_payload and if (datas[vi].ty_op.operand.toIndex()) |c| tags[@backingInt(c)] == .call else false;
    if (tags[vi] == .call) {
        // `var x = f()`: the call's result memory is x if nothing has x's
        // address yet. A `*const` alloc already shares the call's memory
        // (`initializers`).
        const a = bin.lhs.toIndex() orelse return;
        if (tags[@backingInt(a)] != .alloc or a == cg.rvo_alloc) return;
        const info = Type.ptrInfo(ip, datas[@backingInt(a)].ty);
        if (info.flags.is_const or info.flags.is_volatile) return;
        if (cg.copy_of.count() != 0) if (cg.copy_of.get(@backingInt(a))) |c| if (c != no_copy) return;
        if (cg.calleeCc(datas[vi]) != .auto or cg.autoClass(cg.typeOf(bin.rhs)) != .memory) return;
        if (cg.ssa.live.items(.fate)[@backingInt(a)] != .normal) return;
        const k = std.mem.findScalar(Inst.Index, before, v) orelse return;
        if (lastOf(ir, before[0..k]) != a) return;
        const extra = ir.extraData(Ir.Call, datas[vi].pl_op.payload);
        for (ir.refSlice(extra.end, extra.data.args_len)) |arg| if (arg == bin.lhs or frameRoot(ir, arg) == a) return;
    } else if (tags[vi] != .aggregate_init and tags[vi] != .union_init and !unwrap and !(tags[vi] == .bitcast and cg.convertsInPlace(v))) return;
    if (!buildsInPlace(cg, v, before)) return;
    if (Type.ptrInfo(ip, cg.typeOf(bin.lhs)).flags.is_volatile) return;
    try cg.in_place.put(cg.gpa, vi, bin.lhs);
}

/// Builds the aggregate that a `ret` returns in this function's result
/// memory (`planDeferred`) if it is the last of the block's `values`.
fn retInPlace(cg: anytype, operand: Ref, values: []const Inst.Index) Error!void {
    const v = operand.toIndex() orelse return;
    const tag = cg.ir.instructions.items(.tag)[@backingInt(v)];
    if (tag != .aggregate_init and tag != .union_init) return;
    if (!buildsInPlace(cg, v, values)) return;
    try cg.in_place.put(cg.gpa, @backingInt(v), .none);
}

/// The last of the `before` values, ignoring debug markers.
fn lastOf(ir: *const Ir, before: []const Inst.Index) ?Inst.Index {
    const tags = ir.instructions.items(.tag);
    for (0..before.len) |j| {
        const x = before[before.len - 1 - j];
        switch (tags[@backingInt(x)]) {
            .dbg_stmt, .dbg_inline_begin, .dbg_inline_end => {},
            else => return x,
        }
    }
    return null;
}

/// Records `from` as a predecessor of block `to` (`planDeferred`):
/// `pred` holds the only one, or `maxInt - 1` once there are several.
fn addPred(cg: anytype, pred: []u32, to: u32, from: u32) void {
    const t = @backingInt(cg.ssa.fwd.items[to]);
    pred[t] = if (pred[t] == std.math.maxInt(u32)) from else std.math.maxInt(u32) - 1;
}

/// The call whose result `ret` operand `v` is: a call of an `.auto`
/// function that returns it in memory, as it is, through bitcasts
/// between error unions of one payload type (an inferred error set's),
/// or as the payload of an error union (`wrap_errunion_payload`).
fn retCall(cg: anytype, v0: Inst.Index) ?Inst.Index {
    const ir = cg.ir;
    const ip = cg.ip;
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    var v = v0;
    while (true) switch (tags[@backingInt(v)]) {
        .call => {
            // A tail call's result goes where the caller's does.
            if (ir.extraData(Ir.Call, datas[@backingInt(v)].pl_op.payload).data.flags.always_tail) return null;
            if (cg.calleeCc(datas[@backingInt(v)]) != .auto or cg.autoClass(ir.typeOfIndex(v, ip)) != .memory) return null;
            return v;
        },
        .bitcast => {
            const src = datas[@backingInt(v)].ty_op.operand.toIndex() orelse return null;
            const a = ir.typeOfIndex(src, ip);
            const b = datas[@backingInt(v)].ty_op.ty;
            if (a != b and (ip.keyTag(a) != .error_union_type or ip.keyTag(b) != .error_union_type or
                ip.keyPayload(.error_union_type, a).payload_type != ip.keyPayload(.error_union_type, b).payload_type)) return null;
            v = src;
        },
        // `return try f(x)`: the payload is unwrapped where it is wrapped.
        .wrap_errunion_payload, .unwrap_errunion_payload => v = datas[@backingInt(v)].ty_op.operand.toIndex() orelse return null,
        else => return null,
    };
}

/// Before allocation, in a function that returns in memory: a call whose
/// result a `ret` returns (`retCall`) gets the function's own result
/// memory as its result (`Home.result`), and so do the values between
/// them, so the callee writes it there and nothing copies it. Upstream
/// does the same; without it, each level of `return f(x)` with a large
/// result held one more copy of it in its frame (sandopolis's 64 MiB test
/// stack overflowed). The result's memory holds one such value at a time:
/// calls whose values live at the same time as another's, or as the
/// result's own alloc (`rvo_alloc`), keep their slots.
pub fn planRetCalls(cg: anytype) Error!void {
    if (cg.fn_ty.cc != .auto or cg.autoClass(cg.fn_ty.return_type) != .memory) return;
    const f = cg.ssa;
    const ir = cg.ir;
    const ip = cg.ip;
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    const live = f.live.slice();
    const def = live.items(.def);
    const end = live.items(.end);
    const fate = live.items(.fate);
    const Chain = struct { ret_val: Inst.Index, call: Inst.Index, lo: u32, hi: u32, ok: bool };
    var chains: std.ArrayList(Chain) = .empty;
    defer chains.deinit(cg.gpa);
    for (f.layout.items) |block| {
        const b = f.blocks.items[@backingInt(block)];
        if (b.term.tag != .ret) continue;
        const o = datas[@backingInt(b.term.inst)].un_op.toIndex() orelse continue;
        const c = retCall(cg, o) orelse continue;
        var v = o;
        var hi: u32 = 0;
        var off: u32 = 0;
        const ok = while (true) {
            const vi = @backingInt(v);
            if (tags[vi] == .wrap_errunion_payload) off += @intCast(Type.errorUnionLayout(ip, datas[vi].ty_op.ty).payload_offset);
            if (tags[vi] == .unwrap_errunion_payload) {
                const p: u32 = @intCast(Type.errorUnionLayout(ip, ir.typeOf(datas[vi].ty_op.operand, ip)).payload_offset);
                if (off < p) break false;
                off -= p;
            }
            if (fate[vi] != .normal or cg.homes[vi] != .none) break false;
            hi = @max(hi, end[vi]);
            if (v == c) break true;
            v = datas[vi].ty_op.operand.toIndex().?;
        };
        // One `ret` may be reached from several blocks' values only
        // through a block result, which is not a chain.
        if (ok) try chains.append(cg.gpa, .{ .ret_val = o, .call = c, .lo = def[@backingInt(c)], .hi = hi, .ok = true });
    }
    // The result's own alloc is read until the `ret`s of its loads, which
    // may come long before them (`rvoEarlyLoad`).
    var rvo_end: u32 = 0;
    if (cg.rvo_alloc) |a| {
        rvo_end = end[@backingInt(a)];
        for (f.layout.items) |block| {
            const b = f.blocks.items[@backingInt(block)];
            if (b.term.tag != .ret) continue;
            const l = datas[@backingInt(b.term.inst)].un_op.toIndex() orelse continue;
            if (tags[@backingInt(l)] == .load) rvo_end = @max(rvo_end, end[@backingInt(l)]);
        }
    }
    for (chains.items, 0..) |*x, i| {
        for (chains.items[i + 1 ..]) |*y| {
            if (x.call == y.call) continue;
            if (x.lo <= y.hi and y.lo <= x.hi) {
                x.ok = false;
                y.ok = false;
            }
        }
        if (cg.rvo_alloc) |a| if (x.lo <= rvo_end and def[@backingInt(a)] <= x.hi) {
            x.ok = false;
        };
        // Nor as an aggregate built in the result's memory (`retInPlace`).
        var it = cg.in_place.iterator();
        while (it.next()) |e| if (e.value_ptr.* == .none and x.lo <= def[e.key_ptr.*] and def[e.key_ptr.*] <= x.hi) {
            x.ok = false;
        };
    }
    for (chains.items) |x| {
        if (!x.ok) continue;
        var v = x.ret_val;
        var off: u32 = 0;
        while (true) {
            cg.homes[@backingInt(v)] = .{ .result = off };
            if (v == x.call) break;
            if (tags[@backingInt(v)] == .wrap_errunion_payload) off += @intCast(Type.errorUnionLayout(ip, datas[@backingInt(v)].ty_op.ty).payload_offset);
            if (tags[@backingInt(v)] == .unwrap_errunion_payload) off -= @intCast(Type.errorUnionLayout(ip, ir.typeOf(datas[@backingInt(v)].ty_op.operand, ip)).payload_offset);
            v = datas[@backingInt(v)].ty_op.operand.toIndex().?;
        }
    }
}

/// Whether pointers `a` and `b` to values of one type point to the same
/// memory or to memory that does not overlap: elements of one array,
/// memory in different locals or global variables, or a local and what a
/// pointer argument points to, which was there before the local.
fn sameOrDisjoint(cg: anytype, a: Ref, b: Ref) bool {
    if (a == b) return true;
    const ir = cg.ir;
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    if (a.toIndex()) |ai| if (b.toIndex()) |bi| {
        const ta = tags[@backingInt(ai)];
        if ((ta == .ptr_elem_ptr or ta == .slice_elem_ptr) and tags[@backingInt(bi)] == ta and
            ir.extraData(Ir.Bin, datas[@backingInt(ai)].ty_pl.payload).data.lhs == ir.extraData(Ir.Bin, datas[@backingInt(bi)].ty_pl.payload).data.lhs)
            return true;
    };
    const ra = ptrRoot(cg, a);
    const rb = ptrRoot(cg, b);
    if (ra == .none or rb == .none) return false;
    if (ra == .arg or rb == .arg) return ra == .alloc or rb == .alloc;
    return !std.meta.eql(ra, rb);
}

/// The object pointer `ref` points into, if `sameOrDisjoint` can tell:
/// a local (an `alloc`), a global variable or constant, or any object that
/// is not a local of this function (`arg`).
const PtrRoot = union(enum) { none, arg, alloc: u32, nav: InternPool.NavIndex, uav: Index };

fn ptrRoot(cg: anytype, ref: Ref) PtrRoot {
    const ir = cg.ir;
    const ip = cg.ip;
    const tags = ir.instructions.items(.tag);
    const fwd = cg.ssa.live.items(.fwd);
    var cur = ref;
    for (0..8) |_| {
        if (cur.toInterned()) |v0| {
            var v = v0;
            for (0..8) |_| {
                if (ip.keyTag(v) != .ptr) return .none;
                switch (ip.keyPayload(.ptr, v).base) {
                    .nav => |n| {
                        // Extern declarations of one name are one object.
                        // By the declaration, not its value: a variable
                        // whose address code took may have only its type
                        // resolved (see `ptrToZeroBit`), and the Sema
                        // thread resolves the value whenever it gets to
                        // it, so the code must not depend on when.
                        if (ip.getNav(n).linkage == .@"extern") return .none;
                        return .{ .nav = n };
                    },
                    .uav => |u| return if (ip.keyTag(u.val) == .extern_var or ip.keyTag(u.val) == .extern_func) .none else .{ .uav = u.val },
                    .field => |f| v = f.base,
                    .elem => |el| v = el.base,
                    else => return .none,
                }
            }
            return .none;
        }
        var i = cur.toIndex() orelse return .none;
        // A load of a parameter reads the argument itself.
        if (tags[@backingInt(i)] == .load and fwd[@backingInt(i)] != Ssa.no_tie) i = @fromBackingInt(fwd[@backingInt(i)]);
        const data = ir.instructions.items(.data)[@backingInt(i)];
        switch (tags[@backingInt(i)]) {
            .alloc => return .{ .alloc = @backingInt(i) },
            .arg => return .arg,
            .struct_field_ptr => cur = ir.extraData(Ir.StructField, data.ty_pl.payload).data.operand,
            .ptr_elem_ptr, .slice_elem_ptr, .ptr_add => cur = ir.extraData(Ir.Bin, data.ty_pl.payload).data.lhs,
            else => return .none,
        }
    }
    return .none;
}

/// A `copy_of` entry for an alloc that is not a copy.
pub const no_copy = std.math.maxInt(u32);

/// The `alloc` that pointer `ref` is a field or element of, if any.
pub fn frameRoot(ir: *const Ir, ref: Ref) ?Inst.Index {
    var cur = ref;
    for (0..8) |_| {
        const i = cur.toIndex() orelse return null;
        const data = ir.instructions.items(.data)[@backingInt(i)];
        switch (ir.instructions.items(.tag)[@backingInt(i)]) {
            .alloc => return i,
            .struct_field_ptr => cur = ir.extraData(Ir.StructField, data.ty_pl.payload).data.operand,
            .ptr_elem_ptr, .ptr_add => cur = ir.extraData(Ir.Bin, data.ty_pl.payload).data.lhs,
            else => return null,
        }
    }
    return null;
}
