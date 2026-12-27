//! What both backends' `CodeGen` do alike, with no machine code of their
//! own: the order they emit blocks in, the debug rows of inlined calls, the
//! symbols a removed load keeps, and names and rules that no architecture
//! changes.
//!
//! `cg` is a backend's `CodeGen`, which has these functions as its own. It
//! has the fields `ip`, `ir`, `ssa`, `emit`, `gpa`, `labels`, `e`
//! (its `Encoder`), `cold_starts`, `cold_open`, `in_cold` and the `dbg_`
//! ones, and the function `genBlock`.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Emit = @import("../Emit.zig");
const InternPool = @import("../InternPool.zig");
const Index = InternPool.Index;
const Ir = @import("../Ir.zig");
const Inst = Ir.Inst;
const Ref = Inst.Ref;
const Atom = @import("../link/Atom.zig");
const SymbolKey = Atom.SymbolKey;
const Type = @import("../Type.zig");
const Ssa = @import("Ssa.zig");

pub const Error = Allocator.Error || error{CodegenFail};

/// An inlined call whose end is not reached yet, and the caller's row to
/// resume after it.
pub const OpenInline = struct { index: u32, line: u32, column: u32, backend: bool };

/// A cold block's place in the layout: its row, and the inlined calls open
/// there (`cold_open[open_start..][0..open_len]`).
pub const ColdStart = struct { line: u32, column: u32, open_start: u32, open_len: u32 };

/// Emits the SSA blocks in `Ssa.order`: the others in layout order, then
/// the cold ones, each with the debug state it has in place.
pub fn emitBlocks(cg: anytype) Error!void {
    const f = cg.ssa;
    const order = f.order.items;
    for (cg.labels) |*l| l.* = try cg.e.newLabel();
    var k: usize = 0; // the next block in `order`
    for (f.layout.items, 0..) |block, i| {
        if (!f.emits(i, block)) {
            try skipInlines(cg, block, true);
            continue;
        }
        if (f.cold.items[@backingInt(block)]) {
            try cg.cold_starts.append(cg.gpa, .{ .line = cg.dbg_line, .column = cg.dbg_column, .open_start = @intCast(cg.cold_open.items.len), .open_len = @intCast(cg.dbg_open.items.len) });
            try cg.cold_open.appendSlice(cg.gpa, cg.dbg_open.items);
            // Nothing runs after it.
            try skipInlines(cg, block, false);
            continue;
        }
        k += 1;
        try cg.genBlock(block, if (k < order.len) order[k] else .none);
    }
    // Inlined calls that nothing ends, since they do not return.
    for (cg.dbg_open.items) |o| cg.dbg_inlines.items[o.index].high = @intCast(cg.e.code.items.len);
    if (k == order.len) return;
    cg.in_cold = true;
    cg.dbg_open.clearRetainingCapacity();
    for (order[k..], cg.cold_starts.items, k..) |block, s, i| {
        // The inlined calls open at the block get entries for its code,
        // with the same call information.
        try reopenInlines(cg, cg.cold_open.items[s.open_start..][0..s.open_len]);
        if (cg.dbg_open.last()) |o| {
            try cg.e.switchLines(cg.dbg_inlines.items[o.index].file, o.index + 1);
        } else {
            try cg.e.switchLines(0, 0);
        }
        cg.dbg_line = s.line;
        cg.dbg_column = s.column;
        try cg.e.line(s.line, s.column);
        try cg.genBlock(block, if (i + 1 < order.len) order[i + 1] else .none);
        const end: u32 = @intCast(cg.e.code.items.len);
        for (cg.dbg_open.items) |o| cg.dbg_inlines.items[o.index].high = end;
        cg.dbg_open.clearRetainingCapacity();
    }
}

/// Ends the inlined calls that end in `block`, whose code is not here, for
/// the blocks after it, and begins those that begin in it and go on past it
/// (`goes_on`: whether any can).
fn skipInlines(cg: anytype, block: Ssa.Block.Index, goes_on: bool) Error!void {
    var begun: u32 = 0;
    for (cg.ssa.blockInsts(block)) |inst| switch (cg.ir.instructions.items(.tag)[@backingInt(inst)]) {
        .dbg_inline_begin => if (goes_on) {
            const call = cg.ir.instructions.items(.data)[@backingInt(inst)].dbg_inline;
            try beginInline(cg, call.func, cg.ir.extraData(Ir.DbgInline, call.payload).data);
        } else {
            begun += 1;
        },
        .dbg_inline_end => if (begun == 0) try endInline(cg) else {
            begun -= 1;
        },
        else => {},
    };
}

/// Opens the inlined calls `opens` again, inside those open now, for code
/// apart from the code they have.
pub fn reopenInlines(cg: anytype, opens: []const OpenInline) Error!void {
    const pc: u32 = @intCast(cg.e.code.items.len);
    for (opens) |o| {
        var copy = cg.dbg_inlines.items[o.index];
        copy.low = pc;
        copy.high = pc;
        copy.parent = if (cg.dbg_open.last()) |p| p.index else Atom.Debug.Inline.none;
        // Copied first: `append` may take the element by reference and
        // read it after growing (and freeing) the buffer.
        const callee = cg.dbg_inline_callees.items[o.index];
        try cg.dbg_inline_callees.append(cg.gpa, callee);
        try cg.dbg_open.append(cg.gpa, .{ .index = @intCast(cg.dbg_inlines.items.len), .line = o.line, .column = o.column, .backend = o.backend });
        try cg.dbg_inlines.append(cg.gpa, copy);
    }
}

/// Starts the code of a call of `func` inlined at `site`, relative to the
/// innermost open call (see `Atom.Debug.inlines`); its rows are relative
/// to `func`'s declaration, in its file.
pub fn beginInline(cg: anytype, func: Index, site: Ir.DbgInline) Error!void {
    const ip = cg.ip;
    const zcu = cg.emit.zcu;
    const nav = ip.getNav(ip.keyPayload(.func, func).owner_nav);
    const own_file = ip.getNav(ip.keyPayload(.func, cg.ir.func).owner_nav).file;
    const file: u32 = if (nav.file == own_file) 0 else for (cg.dbg_files.items, 1..) |f, i| {
        if (f == nav.file) break @intCast(i);
    } else blk: {
        try cg.dbg_files.append(cg.gpa, nav.file);
        break :blk @intCast(cg.dbg_files.items.len);
    };
    const index: u32 = @intCast(cg.dbg_inlines.items.len);
    const name = try cg.emit.funcDebugName(func);
    const callee: SymbolKey = .fromName(ip.stringSlice(nav.key));
    // A callee inlined again in this function shares its name.
    const name_off: u32 = for (cg.dbg_inline_callees.items, cg.dbg_inlines.items) |c, prev| {
        if (c == callee) break prev.name_off;
    } else off: {
        const off: u32 = @intCast(cg.dbg_inline_names.items.len);
        try cg.dbg_inline_names.appendSlice(cg.gpa, name);
        break :off off;
    };
    try cg.dbg_inline_callees.append(cg.gpa, callee);
    try cg.dbg_inlines.append(cg.gpa, .{
        .name_off = name_off,
        .name_len = @intCast(name.len),
        .file = file,
        .base_line = zcu.file(nav.file).zir.getDeclaration(nav.zir_inst).src_line,
        .call_line = site.line,
        .call_column = site.column,
        .low = @intCast(cg.e.code.items.len),
        .high = @intCast(cg.e.code.items.len),
        .parent = if (cg.dbg_open.last()) |o| o.index else Atom.Debug.Inline.none,
        .unit = try cg.emit.inlineUnit(cg.gpa, &cg.dbg_inline_units, own_file, nav.file, site.flags.backend),
    });
    try cg.dbg_open.append(cg.gpa, .{ .index = index, .line = cg.dbg_line, .column = cg.dbg_column, .backend = site.flags.backend });
    try cg.e.switchLines(file, index + 1);
}

/// Ends the innermost inlined call: the code after it is the caller's,
/// from the caller's last statement on.
pub fn endInline(cg: anytype) Error!void {
    const open = cg.dbg_open.pop().?;
    cg.dbg_inlines.items[open.index].high = @intCast(cg.e.code.items.len);
    if (cg.dbg_open.last()) |parent| {
        try cg.e.switchLines(cg.dbg_inlines.items[parent.index].file, parent.index + 1);
    } else {
        try cg.e.switchLines(0, 0);
    }
    cg.dbg_line = open.line;
    cg.dbg_column = open.column;
    try cg.e.line(open.line, open.column);
}

/// Requests the declarations and external symbols that the constant
/// operands of `inst`, which the SSA removed, point to, as if the code
/// were generated: upstream's Debug code keeps such a load, so the
/// declaration's data is linked, and an undefined symbol it names is an
/// error (`_ = p.*` for `var p: *u8 = &undefined_extern`).
pub fn keepSymbols(cg: anytype, inst: Inst.Index) Error!void {
    var refs: std.ArrayList(Ref) = .empty;
    defer refs.deinit(cg.gpa);
    const Collect = struct {
        refs: *std.ArrayList(Ref),
        gpa: Allocator,
        failed: *bool,
        const Self = @This();
        pub fn use(c: Self, ref: Ref) void {
            if (ref.toInterned() != null) c.refs.append(c.gpa, ref) catch {
                c.failed.* = true;
            };
        }
    };
    var failed = false;
    Ssa.forEachOperand(cg.ir, inst, Collect{ .refs = &refs, .gpa = cg.gpa, .failed = &failed });
    if (failed) return error.OutOfMemory;
    const ip = cg.ip;
    for (refs.items) |ref| {
        var v = ref.toInterned().?;
        if (ip.keyTag(v) == .opt) v = ip.keyPayload(.opt, v).val;
        if (v == .none or ip.keyTag(v) != .ptr or Type.isSlice(ip, ip.typeOf(v)) or ptrToZeroBit(ip, v)) continue;
        var root = v;
        while (true) switch (ip.keyPayload(.ptr, root).base) {
            .field => |f| root = f.base,
            .elem => |e| root = e.base,
            else => break,
        };
        switch (ip.keyPayload(.ptr, root).base) {
            .nav => |n| if (ip.getNav(n).linkage != .@"extern") {
                _ = try Emit.ptrTarget(cg.emit, v);
            },
            .uav => |u| switch (ip.keyTag(u.val)) {
                .extern_var => _ = try cg.emit.useExtern(ip.stringSlice(ip.keyPayload(.extern_var, u.val).name), false),
                .extern_func => {
                    const f = ip.keyPayload(.extern_func, u.val);
                    _ = try cg.emit.useExtern(ip.stringSlice(f.name), f.is_weak);
                },
                else => {},
            },
            else => {},
        }
    }
}

/// Whether pointer value `ptr` points into a declaration or constant
/// without runtime bits (not an extern), which has no symbol:
/// as upstream's lowerNavRef and lowerUavRef, such a pointer is undefined
/// bytes.
pub fn ptrToZeroBit(ip: *const InternPool, ptr: Index) bool {
    var v = ptr;
    while (true) {
        const p = ip.keyPayload(.ptr, v);
        switch (p.base) {
            .field => |f| v = f.base,
            .elem => |e| v = e.base,
            .nav => |n| {
                const nav = ip.getNav(n);
                if (nav.linkage == .@"extern") return false;
                // By its type: a declaration whose address code took may
                // have only its type resolved (`Zcu.ensureNavTy`) until
                // `analyzeAll` resolves its value.
                return !(if (Type.class(ip, nav.ty) == .@"fn") Type.fnHasRuntimeBits(ip, nav.ty) else Type.hasRuntimeBits(ip, nav.ty));
            },
            .uav => |u| return switch (ip.keyTag(u.val)) {
                .func => !Type.fnHasRuntimeBits(ip, ip.typeOf(u.val)),
                .extern_func, .extern_var => false,
                else => !Type.hasRuntimeBits(ip, ip.typeOf(u.val)),
            },
            else => return false,
        }
    }
}

/// The alignment of an `alloc` of pointer type `ty`'s memory.
pub fn allocAlignment(cg: anytype, ty: Index) u64 {
    const info = Type.ptrInfo(cg.ip, ty);
    return @max(Type.abiAlignment(cg.ip, info.child), if (info.flags.alignment == 0) 1 else @as(u64, 1) << @intCast(info.flags.alignment - 1));
}

/// The 64-bit extended bits of an integer value.
pub fn intBits(ip: *const InternPool, val: Index) u64 {
    if (ip.intValue(u64, val)) |v| return v;
    if (ip.intValue(i64, val)) |v| return @bitCast(v);
    unreachable; // wider than 64 bits; rejected before codegen
}

/// Of comma-separated alternative constraints, the register one if there
/// is one, else the first.
pub fn asmAlternative(c: []const u8) []const u8 {
    if (std.mem.findScalar(u8, c, ',') == null) return c;
    var it = std.mem.splitScalar(u8, c, ',');
    while (it.next()) |alt| if (std.mem.eql(u8, alt, "r")) return alt;
    return c[0..std.mem.findScalar(u8, c, ',').?];
}

/// Whether template `source` has the operand `%[name]`. An `m` input it
/// does not name, as programs write to order memory, needs no code.
pub fn asmTemplateNames(source: []const u8, name: []const u8) bool {
    var rest = source;
    while (std.mem.find(u8, rest, "%[")) |i| {
        rest = rest[i + 2 ..];
        if (std.mem.startsWith(u8, rest, name) and rest.len > name.len and (rest[name.len] == ']' or rest[name.len] == ':')) return true;
    }
    return false;
}

pub fn regConstraint(c: []const u8) ?[]const u8 {
    if (c.len < 3 or c[0] != '{' or c[c.len - 1] != '}') return null;
    return c[1 .. c.len - 1];
}

/// libm's name for operation `op` on floats of `bits` bits.
pub fn libmName(cg: anytype, op: []const u8, bits: u16) Error![]const u8 {
    const arena = cg.emit.allocator();
    return switch (bits) {
        16 => arena.print("__{s}h", .{op}),
        32 => arena.print("{s}f", .{op}),
        64 => op,
        80 => arena.print("__{s}x", .{op}),
        128 => arena.print("{s}q", .{op}),
        else => unreachable,
    };
}

/// compiler_rt's abbreviation of a float type in helper names.
pub fn rtFloatAbbrev(bits: u16) []const u8 {
    return switch (bits) {
        16 => "hf",
        32 => "sf",
        64 => "df",
        80 => "xf",
        128 => "tf",
        else => unreachable,
    };
}
