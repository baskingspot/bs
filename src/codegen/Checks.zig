//! `bs --unproven`: the safety checks each function keeps after
//! `prove.run`, by where the source makes them. A check is counted at the
//! function that contains it, so one in an inlined callee counts there,
//! once per copy, as do a generic function's instances. Shared by the
//! CodeGen workers.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const InternPool = @import("../InternPool.zig");
const Index = InternPool.Index;
const Ir = @import("../Ir.zig");
const Inst = Ir.Inst;
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const Checks = @This();

gpa: Allocator,
io: Io,
mutex: Io.Mutex,
sites: std.array_hash_map.Auto(Site, Count),

/// Line and column count from 0. `handler` is the function of
/// `std.lang.panic`, or of the root's `panic`, that a failed check calls.
pub const Site = struct { file: u32, line: u32, column: u32, handler: InternPool.String };

pub const Count = struct {
    /// The check's copies, and those it remains in.
    copies: u32,
    left: u32,
    /// Of an index check that remains.
    bounds: ?Bounds,
};

/// What the types say, where every copy that remains agrees.
pub const Bounds = struct {
    /// The integer type the index has in the source, unless it is `usize`.
    index: ?Type.IntInfo,
    len: ?u64,
};

pub fn init(gpa: Allocator, io: Io) Checks {
    return .{ .gpa = gpa, .io = io, .mutex = .init, .sites = .empty };
}

pub fn deinit(c: *Checks) void {
    c.sites.deinit(c.gpa);
    c.* = undefined;
}

/// Counts the checks of a function `prove.run` is done with.
pub fn add(c: *Checks, zcu: *const Zcu, ir: *const Ir) Allocator.Error!void {
    var w: Walker = .{ .checks = c, .zcu = zcu, .ir = ir, .at = .of(zcu, ir.func), .open = .empty };
    defer w.open.deinit(c.gpa);
    c.mutex.lockUncancelable(c.io);
    defer c.mutex.unlock(c.io);
    try w.body(ir.mainBody());
}

const Walker = struct {
    checks: *Checks,
    zcu: *const Zcu,
    ir: *const Ir,
    at: Position,
    /// Where the open inlined calls were made.
    open: std.ArrayList(Position),

    const Position = struct {
        file: u32,
        base_line: u32,
        line: u32 = 0,
        column: u32 = 0,

        fn of(zcu: *const Zcu, func: Index) Position {
            const nav = zcu.ip.getNav(zcu.ip.keyPayload(.func, func).owner_nav);
            return .{ .file = nav.file, .base_line = zcu.file(nav.file).zir.getDeclaration(nav.zir_inst).src_line };
        }
    };

    fn body(w: *Walker, insts: []const Inst.Index) Allocator.Error!void {
        const ir = w.ir;
        const outer = w.at;
        const depth = w.open.items.len;
        // A body that does not return leaves its inlined calls open.
        defer {
            w.at = outer;
            w.open.shrinkRetainingCapacity(depth);
        }
        for (insts) |inst| {
            const data = ir.instructions.items(.data)[@backingInt(inst)];
            switch (ir.instructions.items(.tag)[@backingInt(inst)]) {
                .dbg_stmt => {
                    w.at.line = data.dbg_stmt.line;
                    w.at.column = data.dbg_stmt.column;
                },
                .dbg_inline_begin => {
                    try w.open.append(w.checks.gpa, w.at);
                    w.at = .of(w.zcu, data.dbg_inline.func);
                },
                .dbg_inline_end => w.at = w.open.pop().?,
                .block, .loop => {
                    const x = ir.extraData(Ir.Block, data.ty_pl.payload);
                    try w.body(ir.bodySlice(x.end, x.data.body_len));
                },
                .switch_br => {
                    var cases = ir.switchCases(data.pl_op.payload);
                    while (cases.next()) |case| try w.body(case.body);
                    try w.body(cases.elseBody());
                },
                .cond_br => {
                    const x = ir.extraData(Ir.CondBr, data.pl_op.payload);
                    const then = ir.bodySlice(x.end, x.data.then_body_len);
                    const other = ir.bodySlice(x.end + then.len, x.data.else_body_len);
                    if (w.failure(then) orelse w.failure(other)) |call| try w.count(call, data.pl_op.operand.toIndex() != null);
                    try w.body(then);
                    try w.body(other);
                },
                else => {},
            }
        }
    }

    /// The call of a panic handler that is all `insts` does besides
    /// computing its arguments. An explicit `@panic` is the program's own
    /// decision, not a check.
    fn failure(w: *const Walker, insts: []const Inst.Index) ?Inst.Index {
        const ir = w.ir;
        const tags = ir.instructions.items(.tag);
        if (insts.len < 2 or tags[@backingInt(insts[insts.len - 1])] != .unreach) return null;
        const call = insts[insts.len - 2];
        if (tags[@backingInt(call)] != .call) return null;
        for (insts[0 .. insts.len - 2]) |inst| if (tags[@backingInt(inst)] == .call) return null;
        const name = w.zcu.ip.stringSlice(w.handler(call) orelse return null);
        return if (kinds.has(name)) call else null;
    }

    fn handler(w: *const Walker, call: Inst.Index) ?InternPool.String {
        const ip = &w.zcu.ip;
        const callee = w.ir.instructions.items(.data)[@backingInt(call)].pl_op.operand.toInterned() orelse return null;
        if (ip.keyTag(callee) != .func) return null;
        return ip.getNav(ip.keyPayload(.func, callee).owner_nav).name;
    }

    fn count(w: *Walker, call: Inst.Index, left: bool) Allocator.Error!void {
        const c = w.checks;
        const site: Site = .{ .file = w.at.file, .line = w.at.base_line + w.at.line, .column = w.at.column, .handler = w.handler(call).? };
        const known = if (left) w.bounds(call) else null;
        const entry = try c.sites.getOrPut(c.gpa, site);
        const n = entry.value_ptr;
        if (!entry.found_existing) n.* = .{ .copies = 0, .left = 0, .bounds = null };
        if (left) {
            n.bounds = if (n.left == 0 or std.meta.eql(n.bounds, known)) known else null;
            n.left += 1;
        }
        n.copies += 1;
    }

    fn bounds(w: *const Walker, call: Inst.Index) ?Bounds {
        const ir = w.ir;
        const ip = &w.zcu.ip;
        if (!std.mem.eql(u8, ip.stringSlice(w.handler(call).?), "outOfBounds")) return null;
        const x = ir.extraData(Ir.Call, ir.instructions.items(.data)[@backingInt(call)].pl_op.payload);
        const args = ir.refSlice(x.end, x.data.args_len);
        if (args.len < 2) return null;
        var index = args[args.len - 2];
        const len = args[args.len - 1];
        while (index.toIndex()) |i| {
            if (ir.instructions.items(.tag)[@backingInt(i)] != .intcast) break;
            index = ir.instructions.items(.data)[@backingInt(i)].ty_op.operand;
        }
        const ty = ir.typeOf(index, ip);
        if (!Type.isInt(ip, ty)) return null;
        return .{
            .index = if (ty == .usize_type) null else Type.intInfo(ip, ty),
            .len = if (len.toInterned()) |v| if (ip.keyTag(v) == .int) ip.intValue(u64, v) else null else null,
        };
    }
};

/// What the program does where the check fails, by handler.
pub const kinds: std.StaticStringMap([]const u8) = .initComptime(.{
    .{ "outOfBounds", "the index may be out of bounds" },
    .{ "startGreaterThanEnd", "the slice's start may be past its end" },
    .{ "integerOverflow", "the arithmetic may overflow" },
    .{ "integerOutOfBounds", "the integer may not fit the cast's type" },
    .{ "integerPartOutOfBounds", "the float may not fit the cast's type" },
    .{ "shlOverflow", "the left shift may shift out bits" },
    .{ "shrOverflow", "the right shift may shift out bits" },
    .{ "shiftRhsTooBig", "the shift amount may be too large" },
    .{ "divideByZero", "the divisor may be zero" },
    .{ "exactDivisionRemainder", "the exact division may have a remainder" },
    .{ "unwrapNull", "the optional may be null" },
    .{ "castToNull", "the pointer may be null" },
    .{ "unwrapError", "the value may be an error" },
    .{ "incorrectAlignment", "the pointer may be misaligned" },
    .{ "inactiveUnionField", "another field of the union may be active" },
    .{ "invalidEnumValue", "the enum may hold no named value" },
    .{ "corruptSwitch", "the enum may hold no named value" },
    .{ "invalidErrorCode", "the integer may be no error" },
    .{ "unexpectedErrorCode", "the error may not be in the set" },
    .{ "reachedUnreachable", "the unreachable code may be reached" },
    .{ "sentinelMismatch", "the sentinel may be missing" },
    .{ "sliceCastLenRemainder", "the slice's length may not divide evenly" },
    .{ "forLenMismatch", "the lengths may differ" },
    .{ "copyLenMismatch", "the lengths may differ" },
    .{ "memcpyAlias", "the copied memory may overlap" },
});
