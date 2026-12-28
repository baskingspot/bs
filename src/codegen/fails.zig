//! Reports the safety checks that `prove.run` shows to fail whenever they
//! run (`Scratch.fails`): each is an error at the check, or, for a check in
//! the Zig library or an `assert`, at the call that leads to it. Behind a
//! branch, only if each copy of the check in the function fails.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;

const Emit = @import("../Emit.zig");
const InternPool = @import("../InternPool.zig");
const Index = InternPool.Index;
const Ir = @import("../Ir.zig");
const Inst = Ir.Inst;
const Zcu = @import("../Zcu.zig");
const prove = @import("prove.zig");

/// Reports `fails`, in `ir`'s function. Not in one of the Zig library's: the
/// user cannot change those.
pub fn report(emit: *Emit, ir: *const Ir, fails: []const prove.Fail) Allocator.Error!void {
    const at: Position = .of(emit.zcu, ir.func);
    if (at.inLib(emit.zcu)) return;
    var w: Walker = .{ .emit = emit, .ir = ir, .fails = fails, .at = at };
    defer w.open.deinit(emit.gpa);
    defer w.others.deinit(emit.gpa);
    try w.body(ir.mainBody());
    w.reports = true;
    try w.body(ir.mainBody());
}

/// Line and column count from 0, the line from `func`'s declaration.
const Position = struct {
    func: Index,
    file: u32,
    base_line: u32,
    line: u32 = 0,
    column: u32 = 0,

    fn of(zcu: *const Zcu, func: Index) Position {
        const nav = zcu.ip.getNav(zcu.ip.keyPayload(.func, func).owner_nav);
        return .{ .func = func, .file = nav.file, .base_line = zcu.file(nav.file).zir.getDeclaration(nav.zir_inst).src_line };
    }

    fn inLib(p: Position, zcu: *const Zcu) bool {
        return zcu.fe.module(zcu.file(p.file).module).cache == .global;
    }

    fn span(p: Position, zcu: *Zcu) Allocator.Error!Ast.Span {
        const tree = try zcu.fe.tree(@fromBackingInt(p.file));
        var offset: usize = 0;
        for (0..p.base_line + p.line) |_| offset = (std.mem.findScalarPos(u8, tree.source, offset, '\n') orelse return .{ .start = 0, .end = 0, .main = 0 }) + 1;
        offset += p.column;
        const starts = tree.tokens.items(.start);
        var t: u32 = 0;
        while (t + 1 < starts.len and starts[t] < offset) t += 1;
        return tree.tokenToSpan(t);
    }
};

const Walker = struct {
    emit: *Emit,
    ir: *const Ir,
    fails: []const prove.Fail,
    at: Position,
    /// Where the open inlined calls were made.
    open: std.ArrayList(Position) = .empty,
    /// The places (`place`) of the checks not in `fails`, which a first walk
    /// collects before a second one `reports`.
    others: std.AutoHashMapUnmanaged(u64, void) = .empty,
    reports: bool = false,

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
                    try w.open.append(w.emit.gpa, w.at);
                    w.at = .of(w.emit.zcu, data.dbg_inline.func);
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
                    if (w.message(then) orelse w.message(other)) |msg| {
                        const f = for (w.fails) |f| {
                            if (f.inst == inst) break f;
                        } else null;
                        if (!w.reports) {
                            if (f == null) try w.others.put(w.emit.gpa, w.place(), {});
                        } else if (f) |found| if (!found.branched or !w.others.contains(w.place())) try w.fail(found, msg);
                    }
                    try w.body(then);
                    try w.body(other);
                },
                else => {},
            }
        }
    }

    /// The source place here, in its inlined calls: the same in each copy of
    /// the code that unrolling a loop makes.
    fn place(w: *const Walker) u64 {
        var h: std.hash.Wyhash = .init(0);
        for (w.open.items) |p| std.hash.autoHash(&h, p);
        std.hash.autoHash(&h, w.at);
        return h.final();
    }

    /// What a check says that fails with `insts`, or null if they are not a
    /// panic handler's call: a `@panic` or an exit is the program's choice.
    fn message(w: *const Walker, insts: []const Inst.Index) ?[]const u8 {
        const ip = &w.emit.zcu.ip;
        for (insts) |inst| if (w.ir.instructions.items(.tag)[@backingInt(inst)] == .call) {
            const callee = w.ir.instructions.items(.data)[@backingInt(inst)].pl_op.operand.toInterned() orelse return null;
            if (ip.keyTag(callee) != .func) return null;
            return messages.get(ip.stringSlice(ip.getNav(ip.keyPayload(.func, callee).owner_nav).name));
        };
        return null;
    }

    fn isAssert(zcu: *const Zcu, func: Index) bool {
        return std.mem.eql(u8, zcu.ip.stringSlice(zcu.ip.getNav(zcu.ip.keyPayload(.func, func).owner_nav).name), "assert");
    }

    fn fail(w: *Walker, f: prove.Fail, msg: []const u8) Allocator.Error!void {
        const zcu = w.emit.zcu;
        // The innermost place that is not the library's or in an `assert`, else
        // the outermost.
        var n = w.open.items.len;
        var at = w.at;
        const in_assert = isAssert(zcu, w.at.func);
        while (n > 0 and (at.inLib(zcu) or isAssert(zcu, at.func))) {
            n -= 1;
            at = w.open.items[n];
        }
        const arena = w.emit.allocator();
        var notes: std.ArrayList(Zcu.ErrorMsg.Note) = .empty;
        if (n != w.open.items.len and !in_assert)
            try notes.append(arena, .{ .file = w.at.file, .span = try w.at.span(zcu), .msg = "in this call, the check is here" });
        while (n > 0) {
            n -= 1;
            const from = w.open.items[n];
            try notes.append(arena, .{ .file = from.file, .span = try from.span(zcu), .msg = "called inline here", .call = .@"inline" });
        }
        const span = try at.span(zcu);
        if (in_assert and n != w.open.items.len)
            try w.emit.failError(at.file, span, notes.items, "this assertion always fails", .{})
        else if (std.mem.eql(u8, msg, messages.get("outOfBounds").?) and f.args[0] != null and f.args[1] != null)
            try w.emit.failError(at.file, span, notes.items, "index {d} is always out of bounds for length {d}", .{ f.args[0].?, f.args[1].? })
        else
            try w.emit.failError(at.file, span, notes.items, "{s}", .{msg});
    }
};

/// By the handler in `std.lang.panic` that the check calls.
const messages: std.StaticStringMap([]const u8) = .initComptime(.{
    .{ "outOfBounds", "this index is always out of bounds" },
    .{ "startGreaterThanEnd", "this slice's start is always past its end" },
    .{ "integerOverflow", "this arithmetic always overflows" },
    .{ "integerOutOfBounds", "the integer never fits this cast's type" },
    .{ "shlOverflow", "this left shift always shifts out bits" },
    .{ "shrOverflow", "this right shift always shifts out bits" },
    .{ "shiftRhsTooBig", "this shift amount is always too large" },
    .{ "divideByZero", "this always divides by zero" },
    .{ "exactDivisionRemainder", "this exact division always has a remainder" },
    .{ "unwrapNull", "this optional is always null" },
    .{ "castToNull", "this pointer is always null" },
    .{ "unwrapError", "this is always an error" },
    .{ "inactiveUnionField", "another field of this union is always active" },
    .{ "reachedUnreachable", "this unreachable code is always reached" },
    .{ "sentinelMismatch", "this slice's sentinel is always missing" },
    .{ "forLenMismatch", "these lengths always differ" },
    .{ "copyLenMismatch", "these lengths always differ" },
});
