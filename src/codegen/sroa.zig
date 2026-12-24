//! Scalar replacement of aggregates (docs/slop/architecture.md, "Rewrite
//! rules"): a local struct whose address never escapes, used only through
//! its fields' pointers and whole loads and stores, becomes one local per
//! field, which CodeGen then keeps in registers. A field that is a struct
//! is split too, so the locals are the leaves of the struct's tree of
//! fields, in order. Inlining makes most of them: a callee's struct
//! parameters and result become the caller's temporaries (nbody's `Vec`
//! arithmetic).
//!
//! A leaf's pointer becomes its local (through the rewrite walk's
//! substitutions); a load of the struct, or of one in it, becomes the
//! leaves' loads and an `aggregate_init` of them, which the rewrite rules
//! fold into each field read; a store of one becomes a store per leaf.
//! Runs on the Sema thread before the rewrite rules, and may intern.

const std = @import("std");
const Allocator = std.mem.Allocator;

const InternPool = @import("../InternPool.zig");
const Index = InternPool.Index;
const Ir = @import("../Ir.zig");
const Inst = Ir.Inst;
const Type = @import("../Type.zig");
const Ssa = @import("Ssa.zig");

/// The most leaves a split struct has.
const max_leaves = 8;

/// An instruction the rewrite walk replaces with another value.
pub const Seed = struct { inst: Inst.Index, ref: Inst.Ref };

// ast-grep-ignore: public-struct-field-default -- scratch: filled by the pass
pub const Scratch = struct {
    words: std.ArrayList(u32) = .empty,
    /// Instructions `run` inserts, grouped by the instruction they precede.
    ins: std.ArrayList(Inst.Index) = .empty,
    /// The loads, stores, and field pointers of candidate structs.
    events: std.ArrayList(Inst.Index) = .empty,
    seeds: std.ArrayList(Seed) = .empty,
    /// Stores to other memory of blocks' or loads' values (`Scan.scan`).
    stores: std.ArrayList(Inst.Index) = .empty,

    pub fn deinit(s: *Scratch, gpa: Allocator) void {
        s.stores.deinit(gpa);
        s.words.deinit(gpa);
        s.ins.deinit(gpa);
        s.events.deinit(gpa);
        s.seeds.deinit(gpa);
        s.* = undefined;
    }
};

const none = std.math.maxInt(u32);
/// `Editor.group` of an instruction to leave out of its body.
const dropped = none - 1;

/// Splits the structs of `ir` that qualify; the field pointers to replace
/// are left in `scratch.seeds`. Returns how many structs were split.
pub fn run(gpa: Allocator, ip: *InternPool, tid: InternPool.Tid, ir: *Ir, scratch: *Scratch) Allocator.Error!u32 {
    scratch.seeds.clearRetainingCapacity();
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    // Most functions have no candidate; finding none costs one pass over
    // the tags.
    for (tags, datas) |tag, data| {
        if (tag == .alloc and candidate(ip, data.ty) != 0) break;
    } else return 0;

    const n = ir.instructions.len;
    try scratch.words.resize(gpa, 5 * n);
    var s: Scan = .{
        .ir = ir,
        .ip = ip,
        .root = scratch.words.items[0..n],
        .leaves = scratch.words.items[n .. 2 * n],
        .agg = @ptrCast(scratch.words.items[4 * n .. 5 * n]),
        .events = &scratch.events,
        .gpa = gpa,
    };
    @memset(s.root, none);
    @memset(s.leaves, 0);
    scratch.events.clearRetainingCapacity();
    if (!try s.scan(&scratch.stores)) return 0;

    var e: Editor = .{
        .gpa = gpa,
        .insts = ir.instructions.toMultiArrayList(),
        .extra = .fromOwnedSlice(@constCast(ir.extra)),
        .group = @ptrCast(scratch.words.items[2 * n .. 4 * n]),
        .ins = &scratch.ins,
        .n = @intCast(n),
    };
    defer {
        ir.instructions = e.insts.slice();
        ir.extra = e.extra.allocatedSlice();
    }
    @memset(e.group, .{ none, 0 });
    scratch.ins.clearRetainingCapacity();
    var split: u32 = 0;
    var changed = false;
    for (scratch.events.items) |inst| {
        const ii = @backingInt(inst);
        const tag = e.insts.items(.tag)[ii];
        const data = e.insts.items(.data)[ii];
        switch (tag) {
            .alloc => {
                if (s.leaves[ii] == 0) continue;
                split += 1;
                changed = true;
                const info = Type.ptrInfo(ip, data.ty);
                var buf: [max_leaves]Index = undefined;
                const tys = leafTypes(ip, info.child, &buf);
                // Leaf locals from the second on: new allocs before this
                // one, which becomes the first's. `leaves` then holds the
                // first new one.
                const first: u32 = @intCast(e.insts.len);
                e.begin(inst);
                for (tys[1..]) |ty| _ = try e.add(.{ .tag = .alloc, .data = .{ .ty = try ptrTo(ip, tid, ty, info.flags.is_const) } });
                e.insts.items(.data)[ii].ty = try ptrTo(ip, tid, tys[0], info.flags.is_const);
                s.leaves[ii] = first;
                s.agg[ii] = info.child;
            },
            .struct_field_ptr => {
                const r = s.root[ii];
                if (s.leaves[r] == 0) continue;
                // A leaf's uses take its local, which this would point
                // past; a struct's are all replaced below.
                if (!isStruct(ip, Type.ptrInfo(ip, data.ty_pl.ty).child)) {
                    try scratch.seeds.append(gpa, .{ .inst = inst, .ref = leafLocal(&s, r, s.leaves[ii]).toRef() });
                }
                e.group[ii][0] = dropped;
            },
            .load => {
                const agg = data.ty_op.ty;
                var refs: [max_leaves]Inst.Ref = undefined;
                var next: u32 = 0;
                if (s.root[ii] == ii | load_bit) {
                    // A load from other memory.
                    if (s.leaves[ii] == 0) continue;
                    e.begin(inst);
                    try e.loadLeaves(ip, tid, data.ty_op.operand, agg, &refs, &next);
                } else {
                    const at = s.place(data.ty_op.operand).?;
                    if (s.leaves[at.root] == 0) continue;
                    var buf: [max_leaves]Index = undefined;
                    const tys = leafTypes(ip, agg, &buf);
                    // For stores of this load's value (`Editor.storeLeaves`).
                    s.leaves[ii] = @intCast(e.insts.len);
                    e.begin(inst);
                    for (tys, refs[0..tys.len], at.leaf..) |ty, *ref, leaf| {
                        ref.* = (try e.add(.{ .tag = .load, .data = .{ .ty_op = .{ .ty = ty, .operand = leafLocal(&s, at.root, @intCast(leaf)).toRef() } } })).toRef();
                    }
                }
                changed = true;
                next = 0;
                e.insts.set(ii, try e.initOf(ip, agg, &refs, &next));
            },
            .store => {
                const bin = data.bin_op;
                // A constant address (a global's) is other memory too.
                if (s.place(bin.lhs)) |at| {
                    if (s.leaves[at.root] == 0) continue;
                    const ptr = @backingInt(bin.lhs.toIndex().?);
                    const agg = if (ptr == at.root) s.agg[ptr] else Type.ptrInfo(ip, e.insts.items(.data)[ptr].ty_pl.ty).child;
                    e.begin(inst);
                    var leaf = at.leaf;
                    try e.storeParts(ip, tid, &s, at.root, &leaf, agg, bin.rhs);
                } else {
                    // A split struct's load, to other memory.
                    const l = s.leaves[ii];
                    // 0 if the struct was not split.
                    var load = s.leaves[l];
                    if (load == 0) continue;
                    e.begin(inst);
                    try e.storeLeaves(ip, tid, bin.lhs, e.insts.items(.data)[l].ty_pl.ty, &load);
                }
                e.replaceWithLast(inst);
                changed = true;
            },
            else => unreachable,
        }
    }
    if (!changed) return 0;
    try e.rebuild(ir);
    return split;
}

/// Leaf `leaf`'s local of the split struct allocated by `r`.
fn leafLocal(s: *const Scan, r: u32, leaf: u32) Inst.Index {
    return @fromBackingInt(if (leaf == 0) r else s.leaves[r] + leaf - 1);
}

fn ptrTo(ip: *InternPool, tid: InternPool.Tid, child: Index, is_const: bool) Allocator.Error!Index {
    return ip.get(tid, .{ .ptr_type = .{ .child = child, .flags = .{ .is_const = is_const } } });
}

/// The number of leaves of the struct an alloc of type `ptr_ty` holds, if
/// it may be split, else 0.
fn candidate(ip: *const InternPool, ptr_ty: Index) u32 {
    if (ptr_ty == .none or !plainPtr(ip, ptr_ty)) return 0;
    const ty = Type.ptrInfo(ip, ptr_ty).child;
    return if (isStruct(ip, ty)) leafCount(ip, ty) else 0;
}

/// Whether a pointer to a struct also points to each field as a pointer of
/// the field's type does.
fn plainPtr(ip: *const InternPool, ptr_ty: Index) bool {
    const info = Type.ptrInfo(ip, ptr_ty);
    return info.flags.size == .one and !info.flags.is_volatile and !info.flags.is_allowzero and info.flags.alignment == 0 and info.packed_offset.host_size == 0;
}

/// Whether `ty` is a struct whose fields are in memory of their own, or a
/// tuple.
fn isStruct(ip: *const InternPool, ty: Index) bool {
    return switch (ip.keyTag(ty)) {
        .struct_type => ip.structInfo(ty).layout != .@"packed",
        .tuple_type => true,
        else => false,
    };
}

/// The number of locals a local of type `ty` becomes: 1 for a scalar
/// (integers and enums up to 64 bits, `f32`, `f64`, `bool`, pointers,
/// slices), the sum of its runtime fields' for a struct or tuple with its
/// fields at their natural alignment, and 0 for a type that may not be
/// split or has more than `max_leaves`.
fn leafCount(ip: *const InternPool, ty: Index) u32 {
    switch (Type.class(ip, ty)) {
        .bool => return 1,
        .int => return @intFromBool(Type.intInfo(ip, ty).bits -% 1 < 64),
        .@"enum" => return @intFromBool(Type.abiSize(ip, ty) -% 1 < 8),
        .float => return @intFromBool(ty == .f32_type or ty == .f64_type),
        .pointer => {
            const pi = Type.ptrInfo(ip, ty);
            return @intFromBool(pi.flags.size != .c and pi.packed_offset.host_size == 0);
        },
        .@"struct" => {
            const si = ip.structInfo(ty);
            if (si.layout == .@"packed" or si.status != .have_layout or si.field_aligns.len != 0) return 0;
        },
        .tuple => {},
        else => return 0,
    }
    const k = Type.fieldCount(ip, ty);
    if (k > max_leaves) return 0;
    var leaves: u32 = 0;
    for (0..k) |f| {
        if (Type.comptimeFieldValue(ip, ty, f) != .none) return 0;
        const n = leafCount(ip, Type.fieldType(ip, ty, f));
        if (n == 0) return 0;
        leaves += n;
        if (leaves > max_leaves) return 0;
    }
    return leaves;
}

/// The types of the leaves of `ty`, whose `leafCount` is not 0.
fn leafTypes(ip: *const InternPool, ty: Index, buf: *[max_leaves]Index) []Index {
    const add = struct {
        fn f(pool: *const InternPool, t: Index, out: []Index) usize {
            if (!isStruct(pool, t)) {
                out[0] = t;
                return 1;
            }
            var len: usize = 0;
            for (0..Type.fieldCount(pool, t)) |i| len += f(pool, Type.fieldType(pool, t, i), out[len..]);
            return len;
        }
    }.f;
    return buf[0..add(ip, ty, buf)];
}

/// Field `f`, of type `ty`, of struct `v` if that is a constant: `undefined`
/// keeps each leaf's 0xaa bytes.
fn constPart(ip: *InternPool, tid: InternPool.Tid, v: Inst.Ref, f: usize, ty: Index) Allocator.Error!?Inst.Ref {
    const c = v.toInterned() orelse return null;
    return switch (ip.keyTag(c)) {
        .undef => .fromInterned(try ip.get(tid, .{ .undef = ty })),
        .aggregate => switch (ip.keyPayload(.aggregate, c).storage) {
            .elems => |elems| .fromInterned(elems[f]),
            .repeated_elem => |elem| .fromInterned(elem),
            .bytes => null,
        },
        else => null,
    };
}

/// The load whose value `v` is, directly or as an argument of Sema's
/// inline call (a field of an `aggregate_init`).
fn wholeLoad(ir: *const Ir, v: Inst.Ref) ?u32 {
    const tags = ir.instructions.items(.tag);
    const datas = ir.instructions.items(.data);
    var i = @backingInt(v.toIndex() orelse return null);
    if (tags[i] == .struct_field_val) {
        const sf = ir.extraData(Ir.StructField, datas[i].ty_pl.payload).data;
        const agg = @backingInt(sf.operand.toIndex() orelse return null);
        if (tags[agg] != .aggregate_init) return null;
        const x = ir.extraData(Ir.Aggregate, datas[agg].ty_pl.payload);
        if (sf.index >= x.data.len) return null;
        i = @backingInt(ir.refSlice(x.end, x.data.len)[sf.index].toIndex() orelse return null);
    }
    return if (tags[i] == .load) i else null;
}

/// `Scan.root` of a load from other memory than a candidate's, with the
/// load, and of the structs read out of its value.
const load_bit: u32 = 1 << 31;

/// Finds the candidate structs whose every use allows splitting, the loads
/// of structs used only by field reads and stores, and the stores of
/// candidates' loads to other memory.
const Scan = struct {
    ir: *const Ir,
    ip: *const InternPool,
    gpa: Allocator,
    /// For a candidate alloc, itself; for a pointer to a field at any depth
    /// of one, the alloc; for another load of a struct, and a struct field
    /// of its value, the load with `load_bit`; else `none`.
    root: []u32,
    /// For a candidate alloc or another load of a struct: its leaf count,
    /// or 0 once a use rules it out. For a field pointer of a candidate:
    /// the first leaf it points to. For a block: its `br`s. For a store of
    /// a candidate's load to other memory: the load (`resolve`). Once
    /// split, for an alloc or its load: the first leaf's new local or load.
    leaves: []u32,
    /// For a split alloc: its struct type.
    agg: []Index,
    events: *std.ArrayList(Inst.Index),
    user: Inst.Tag = undefined,
    operand: u32 = 0,
    /// The instruction being scanned.
    cur: u32 = 0,
    /// Whether an operand did not come before its user.
    out_of_order: bool = false,

    pub fn use(s: *Scan, p: *Inst.Ref) void {
        defer s.operand += 1;
        const i = @backingInt(p.toIndex() orelse return);
        if (i >= s.cur) s.out_of_order = true;
        const r = s.root[i];
        if (r == none) return;
        if (r & load_bit != 0) {
            // As a stored value, or a field read.
            switch (s.user) {
                .store => if (s.operand == 1) return,
                .struct_field_val => return,
                else => {},
            }
            s.leaves[r & ~load_bit] = 0;
            return;
        }
        const ok = switch (s.user) {
            .load => true,
            // As the destination only.
            .store => s.operand == 0,
            // Not a slice's `ptr` or `len`.
            .struct_field_ptr => r == i or isStruct(s.ip, Type.ptrInfo(s.ip, s.ir.instructions.items(.data)[i].ty_pl.ty).child),
            else => false,
        };
        if (!ok) s.leaves[r] = 0;
    }

    /// Scans every instruction once, in index order, where each operand
    /// comes before its user (a function where one does not is left
    /// alone). The events follow the same order, so each struct's alloc
    /// comes before its field pointers, loads, and stores; then the stores
    /// of candidates' loads to other memory, once every block's `br`s are
    /// counted. Returns false if the order does not hold.
    fn scan(s: *Scan, stores: *std.ArrayList(Inst.Index)) Allocator.Error!bool {
        const ir = s.ir;
        const tags = ir.instructions.items(.tag);
        const datas = ir.instructions.items(.data);
        stores.clearRetainingCapacity();
        for (tags, datas, 0..) |tag, data, i| {
            const ii: u32 = @intCast(i);
            const inst: Inst.Index = @fromBackingInt(ii);
            s.user = tag;
            s.operand = 0;
            s.cur = ii;
            Ssa.forEachOperandPtr(ir, inst, s);
            switch (tag) {
                .alloc => {
                    const k = candidate(s.ip, data.ty);
                    if (k == 0) continue;
                    s.root[i] = ii;
                    s.leaves[i] = k;
                    try s.events.append(s.gpa, inst);
                },
                .struct_field_ptr => {
                    const sf = ir.extraData(Ir.StructField, data.ty_pl.payload).data;
                    const at = s.place(sf.operand) orelse continue;
                    // Ruled out already, or a slice's `ptr` or `len`.
                    if (s.leaves[at.root] == 0) continue;
                    const agg = Type.ptrInfo(s.ip, ir.typeOf(sf.operand, s.ip)).child;
                    s.root[i] = at.root;
                    s.leaves[i] = at.leaf;
                    for (0..sf.index) |f| s.leaves[i] += leafCount(s.ip, Type.fieldType(s.ip, agg, f));
                    try s.events.append(s.gpa, inst);
                },
                .load => {
                    if (!isStruct(s.ip, data.ty_op.ty)) continue;
                    if (s.place(data.ty_op.operand) == null) {
                        if (!plainPtr(s.ip, ir.typeOf(data.ty_op.operand, s.ip))) continue;
                        const k = leafCount(s.ip, data.ty_op.ty);
                        if (k == 0) continue;
                        s.root[i] = ii | load_bit;
                        s.leaves[i] = k;
                    }
                    try s.events.append(s.gpa, inst);
                },
                .struct_field_val => {
                    const v = ir.extraData(Ir.StructField, data.ty_pl.payload).data.operand.toIndex() orelse continue;
                    const r = s.root[@backingInt(v)];
                    if (r != none and isStruct(s.ip, data.ty_pl.ty)) s.root[i] = r;
                },
                .store => if (s.place(data.bin_op.lhs)) |at| {
                    if (!isStruct(s.ip, ir.typeOf(data.bin_op.rhs, s.ip))) continue;
                    try s.events.append(s.gpa, inst);
                    // A `const` copy of other memory than a candidate's is
                    // left whole: when nothing writes that memory while
                    // the copy is read, `forward` reads it there instead.
                    if (@backingInt(data.bin_op.lhs.toIndex().?) != at.root or !Type.ptrInfo(s.ip, datas[at.root].ty).flags.is_const) continue;
                    const l = wholeLoad(ir, data.bin_op.rhs) orelse continue;
                    if (s.place(datas[l].ty_op.operand) != null) continue;
                    s.leaves[at.root] = 0;
                    if (s.root[l] == l | load_bit) s.leaves[l] = 0;
                } else if (data.bin_op.rhs.toIndex()) |v| switch (tags[@backingInt(v)]) {
                    .block, .load => try stores.append(s.gpa, inst),
                    else => {},
                },
                .br => s.leaves[@backingInt(data.br.block_inst)] += 1,
                else => {},
            }
        }
        if (s.out_of_order) return false;
        for (stores.items) |inst| {
            const bin = datas[@backingInt(inst)].bin_op;
            const l = s.resolve(bin.rhs) orelse continue;
            if (!plainPtr(s.ip, ir.typeOf(bin.lhs, s.ip))) continue;
            s.leaves[@backingInt(inst)] = l;
            try s.events.append(s.gpa, inst);
        }
        return true;
    }

    /// The load of a candidate alloc that `ref` is, directly or as the
    /// result of blocks exited only by a `br` that ends them.
    fn resolve(s: *const Scan, ref: Inst.Ref) ?u32 {
        const ir = s.ir;
        var cur = ref;
        for (0..8) |_| {
            const i = @backingInt(cur.toIndex() orelse return null);
            const data = ir.instructions.items(.data)[i];
            switch (ir.instructions.items(.tag)[i]) {
                .load => return if (s.place(data.ty_op.operand) != null and isStruct(s.ip, data.ty_op.ty)) i else null,
                .block => {
                    if (s.leaves[i] != 1) return null;
                    const x = ir.extraData(Ir.Block, data.ty_pl.payload);
                    if (x.data.body_len == 0) return null;
                    const last = ir.extra[x.end + x.data.body_len - 1];
                    if (ir.instructions.items(.tag)[last] != .br or @backingInt(ir.instructions.items(.data)[last].br.block_inst) != i) return null;
                    cur = ir.instructions.items(.data)[last].br.operand;
                },
                else => return null,
            }
        }
        return null;
    }

    /// The candidate alloc `ref` points into, and the first leaf it points
    /// to.
    fn place(s: *const Scan, ref: Inst.Ref) ?struct { root: u32, leaf: u32 } {
        const i = @backingInt(ref.toIndex() orelse return null);
        const r = s.root[i];
        if (r & load_bit != 0) return null;
        return .{ .root = r, .leaf = if (r == i) 0 else s.leaves[i] };
    }
};

/// Inserts instructions before others: appends them to the IR, then
/// rewrites every body with them in place.
const Editor = struct {
    gpa: Allocator,
    insts: std.MultiArrayList(Inst),
    extra: std.ArrayList(u32),
    /// Per original instruction: the start and length of the group in
    /// `ins` inserted before it; start `none` for none, or `dropped`.
    group: [][2]u32,
    ins: *std.ArrayList(Inst.Index),
    /// The number of original instructions.
    n: u32,
    /// The instruction the next `add`s go before.
    cur: u32 = none,

    fn begin(e: *Editor, before: Inst.Index) void {
        e.cur = @backingInt(before);
        e.group[e.cur] = .{ @intCast(e.ins.items.len), 0 };
    }

    fn add(e: *Editor, inst: Inst) Allocator.Error!Inst.Index {
        const i: Inst.Index = @fromBackingInt(@as(u32, @intCast(e.insts.len)));
        try e.insts.append(e.gpa, inst);
        try e.ins.append(e.gpa, i);
        e.group[e.cur][1] += 1;
        return i;
    }

    /// Makes `inst`, which the last `add`s go before, the last of them.
    fn replaceWithLast(e: *Editor, inst: Inst.Index) void {
        _ = e.ins.pop();
        e.group[e.cur][1] -= 1;
        e.insts.set(@backingInt(inst), e.insts.pop().?);
    }

    /// Field `f` of `operand`, a struct's pointer or value (`tag`).
    fn field(e: *Editor, tag: Inst.Tag, operand: Inst.Ref, f: usize, ty: Index) Allocator.Error!Inst.Ref {
        const payload: u32 = @intCast(e.extra.items.len);
        try e.extra.appendSlice(e.gpa, &.{ @backingInt(operand), @intCast(f) });
        return (try e.add(.{ .tag = tag, .data = .{ .ty_pl = .{ .ty = ty, .payload = payload } } })).toRef();
    }

    /// Loads the leaves of the struct of type `agg` at `ptr` into
    /// `refs[next..]`.
    fn loadLeaves(e: *Editor, ip: *InternPool, tid: InternPool.Tid, ptr: Inst.Ref, agg: Index, refs: *[max_leaves]Inst.Ref, next: *u32) Allocator.Error!void {
        for (0..Type.fieldCount(ip, agg)) |f| {
            const ty = Type.fieldType(ip, agg, f);
            const fp = try e.field(.struct_field_ptr, ptr, f, try ptrTo(ip, tid, ty, true));
            if (isStruct(ip, ty)) {
                try e.loadLeaves(ip, tid, fp, ty, refs, next);
                continue;
            }
            refs[next.*] = (try e.add(.{ .tag = .load, .data = .{ .ty_op = .{ .ty = ty, .operand = fp } } })).toRef();
            next.* += 1;
        }
    }

    /// The `aggregate_init` of a struct of type `agg` from its leaves
    /// `refs[next..]`, once those of the structs in it are added.
    fn initOf(e: *Editor, ip: *const InternPool, agg: Index, refs: *const [max_leaves]Inst.Ref, next: *u32) Allocator.Error!Inst {
        var buf: [max_leaves]Inst.Ref = undefined;
        const parts = buf[0..Type.fieldCount(ip, agg)];
        for (parts, 0..) |*part, f| {
            const ty = Type.fieldType(ip, agg, f);
            if (isStruct(ip, ty)) {
                part.* = (try e.add(try e.initOf(ip, ty, refs, next))).toRef();
                continue;
            }
            part.* = refs[next.*];
            next.* += 1;
        }
        const payload: u32 = @intCast(e.extra.items.len);
        try e.extra.append(e.gpa, @intCast(parts.len));
        try e.extra.appendSlice(e.gpa, @ptrCast(parts));
        return .{ .tag = .aggregate_init, .data = .{ .ty_pl = .{ .ty = agg, .payload = payload } } };
    }

    /// Stores the leaves of `v`, of struct type `agg`, to the locals of
    /// split struct `r` from `leaf` on.
    fn storeParts(e: *Editor, ip: *InternPool, tid: InternPool.Tid, s: *const Scan, r: u32, leaf: *u32, agg: Index, v: Inst.Ref) Allocator.Error!void {
        for (0..Type.fieldCount(ip, agg)) |f| {
            const ty = Type.fieldType(ip, agg, f);
            const part = try constPart(ip, tid, v, f, ty) orelse try e.field(.struct_field_val, v, f, ty);
            if (isStruct(ip, ty)) {
                try e.storeParts(ip, tid, s, r, leaf, ty, part);
                continue;
            }
            _ = try e.add(.{ .tag = .store, .data = .{ .bin_op = .{ .lhs = leafLocal(s, r, leaf.*).toRef(), .rhs = part } } });
            leaf.* += 1;
        }
    }

    /// Stores the values of instructions `load..`, the leaves of a struct
    /// of type `agg`, to it at `ptr`.
    fn storeLeaves(e: *Editor, ip: *InternPool, tid: InternPool.Tid, ptr: Inst.Ref, agg: Index, load: *u32) Allocator.Error!void {
        for (0..Type.fieldCount(ip, agg)) |f| {
            const ty = Type.fieldType(ip, agg, f);
            const fp = try e.field(.struct_field_ptr, ptr, f, try ptrTo(ip, tid, ty, false));
            if (isStruct(ip, ty)) {
                try e.storeLeaves(ip, tid, fp, ty, load);
                continue;
            }
            _ = try e.add(.{ .tag = .store, .data = .{ .bin_op = .{ .lhs = fp, .rhs = @as(Inst.Index, @fromBackingInt(load.*)).toRef() } } });
            load.* += 1;
        }
    }

    fn rebuild(e: *Editor, ir: *Ir) Allocator.Error!void {
        const old = ir.main_block;
        const len = e.extra.items[old];
        if (!try e.nested(old + 1, len)) return;
        const p: u32 = @intCast(e.extra.items.len);
        try e.extra.append(e.gpa, 0);
        const len_new = try e.list(old + 1, len);
        e.extra.items[p] = len_new;
        ir.main_block = p;
    }

    /// Rewrites the payloads of the instructions in the body at
    /// `extra[start..][0..len]` whose bodies change; returns whether this
    /// body changes itself.
    fn nested(e: *Editor, start: u32, len: u32) Allocator.Error!bool {
        var changes = false;
        for (start..start + len) |k| {
            const ii = e.extra.items[k];
            if (ii >= e.n) continue;
            if (e.group[ii][0] != none) changes = true;
            const datas = e.insts.items(.data);
            switch (e.insts.items(.tag)[ii]) {
                .block, .loop => {
                    const old = datas[ii].ty_pl.payload;
                    const body_len = e.extra.items[old];
                    if (!try e.nested(old + 1, body_len)) continue;
                    const p: u32 = @intCast(e.extra.items.len);
                    try e.extra.append(e.gpa, 0);
                    const len_new = try e.list(old + 1, body_len);
                    e.extra.items[p] = len_new;
                    datas[ii].ty_pl.payload = p;
                },
                .cond_br => {
                    const old = datas[ii].pl_op.payload;
                    const then_len = e.extra.items[old];
                    const else_len = e.extra.items[old + 1];
                    const then_changes = try e.nested(old + 3, then_len);
                    if (!try e.nested(old + 3 + then_len, else_len) and !then_changes) continue;
                    const p: u32 = @intCast(e.extra.items.len);
                    try e.extra.appendSlice(e.gpa, &.{ 0, 0, e.extra.items[old + 2] });
                    const then_new = try e.list(old + 3, then_len);
                    e.extra.items[p] = then_new;
                    const else_new = try e.list(old + 3 + then_len, else_len);
                    e.extra.items[p + 1] = else_new;
                    datas[ii].pl_op.payload = p;
                },
                .switch_br => {
                    const old = datas[ii].pl_op.payload;
                    const cases_len = e.extra.items[old];
                    const else_len = e.extra.items[old + 1];
                    var any = false;
                    // Each case: `items_len`, `ranges_len`, `body_len`,
                    // the items and ranges' values, the body (`Ir.SwitchBr`).
                    var at = old + 2;
                    for (0..cases_len) |_| {
                        const values_len = e.extra.items[at] + 2 * e.extra.items[at + 1];
                        const body_len = e.extra.items[at + 2];
                        if (try e.nested(at + 3 + values_len, body_len)) any = true;
                        at += 3 + values_len + body_len;
                    }
                    if (try e.nested(at, else_len)) any = true;
                    if (!any) continue;
                    const p: u32 = @intCast(e.extra.items.len);
                    try e.extra.appendSlice(e.gpa, &.{ cases_len, 0 });
                    at = old + 2;
                    for (0..cases_len) |_| {
                        const values_len = e.extra.items[at] + 2 * e.extra.items[at + 1];
                        const body_len = e.extra.items[at + 2];
                        const h: u32 = @intCast(e.extra.items.len);
                        try e.extra.appendSlice(e.gpa, &.{ e.extra.items[at], e.extra.items[at + 1], 0 });
                        for (0..values_len) |j| try e.extra.append(e.gpa, e.extra.items[at + 3 + j]);
                        const body_new = try e.list(at + 3 + values_len, body_len);
                        e.extra.items[h + 2] = body_new;
                        at += 3 + values_len + body_len;
                    }
                    const else_new = try e.list(at, else_len);
                    e.extra.items[p + 1] = else_new;
                    datas[ii].pl_op.payload = p;
                },
                else => {},
            }
        }
        return changes;
    }

    /// Appends the body at `extra[start..][0..len]` with the inserted
    /// instructions; returns its new length.
    fn list(e: *Editor, start: u32, len: u32) Allocator.Error!u32 {
        var out: u32 = 0;
        for (start..start + len) |k| {
            // `extra` may move while it grows: index it afresh.
            const ii = e.extra.items[k];
            if (ii < e.n and e.group[ii][0] == dropped) continue;
            if (ii < e.n and e.group[ii][0] != none) {
                const g = e.group[ii];
                for (e.ins.items[g[0]..][0..g[1]]) |i| try e.extra.append(e.gpa, @backingInt(i));
                out += g[1];
            }
            try e.extra.append(e.gpa, ii);
            out += 1;
        }
        return out;
    }
};
