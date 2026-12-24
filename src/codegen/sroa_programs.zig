//! Random programs over nested structs for testing `sroa`, and `run`, which
//! evaluates a function's IR: splitting its locals must not change what the
//! function returns or leaves in memory. Every scalar is a `u32`.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const InternPool = @import("../InternPool.zig");
const Index = InternPool.Index;
const Ir = @import("../Ir.zig");
const Inst = Ir.Inst;
const Type = @import("../Type.zig");

pub const prelude =
    \\const P = struct { a: u32, b: u32 };
    \\const T = struct { u32, P };
    \\const R = struct { s: P, k: u32, t: T };
    \\const known_p: P = .{ .a = 21, .b = 22 };
    \\const known_t: T = .{ 23, .{ .a = 24, .b = 24 } };
    \\const known_r: R = .{ .s = known_p, .k = 25, .t = known_t };
    \\
;
/// The words of an `R`.
pub const words = 6;

const Kind = enum { word, p, t, r };

/// A program's places: three locals and what `p` points to.
const roots = [_][]const u8{ "x", "y", "z", "p" };
const paths = [_]struct { []const u8, Kind }{
    .{ "", .r },           .{ ".s", .p },         .{ ".t", .t },      .{ ".t[1]", .p },
    .{ ".k", .word },      .{ ".s.a", .word },    .{ ".s.b", .word }, .{ ".t[0]", .word },
    .{ ".t[1].a", .word }, .{ ".t[1].b", .word },
};

pub const Random = struct {
    r: std.Random,
    w: *Io.Writer,

    pub fn program(g: Random, name: []const u8) !void {
        try g.w.print("export fn {s}(p: *R, a: u32) u32 {{\n    var x: R = p.*;\n    var y: R = undefined;\n    var z = x;\n    _ = &x;\n    _ = &z;\n    y = z;\n", .{name});
        for (0..g.r.intRangeAtMost(u32, 4, 12)) |_| try g.statement(2);
        // Every leaf counts, with its own weight.
        try g.w.writeAll("    var h: u32 = a;\n");
        for (roots[0..3]) |root| for (paths) |path| if (path[1] == .word) {
            try g.w.print("    h = h *% 31 +% {s}{s};\n", .{ root, path[0] });
        };
        try g.w.writeAll("    return h;\n}\n");
    }

    fn statement(g: Random, depth: u32) Io.Writer.Error!void {
        if (depth != 0 and g.r.uintLessThan(u8, 5) == 0) {
            try g.w.print("    if (a & {d} != 0) {{\n", .{@as(u32, 1) << g.r.int(u2)});
            try g.statement(depth - 1);
            try g.w.writeAll("    } else {\n");
            try g.statement(depth - 1);
            return g.w.writeAll("    }\n");
        }
        const path = paths[g.r.uintLessThan(usize, paths.len)];
        const root = roots[g.r.uintLessThan(usize, roots.len)];
        const suffix = if (root[0] == 'p' and path[0].len == 0) ".*" else path[0];
        try g.w.print("    {s}{s} = ", .{ root, suffix });
        try g.value(path[1], 2);
        try g.w.writeAll(";\n");
    }

    fn value(g: Random, kind: Kind, depth: u32) Io.Writer.Error!void {
        const pick = g.r.uintLessThan(u8, 8);
        if (depth != 0) switch (pick) {
            0 => {
                try g.w.writeAll("if (a & 2 != 0) ");
                try g.value(kind, 0);
                try g.w.writeAll(" else ");
                return g.value(kind, 0);
            },
            // The value of a block, as an inlined call's result.
            1 => {
                try g.w.writeAll("blk: { var q = ");
                try g.value(kind, 0);
                try g.w.writeAll("; _ = &q; break :blk q; }");
                return;
            },
            2 => switch (kind) {
                .word => return g.w.print("a +% {d}", .{g.r.int(u8)}),
                .p => return g.fields(&.{ ".a = ", ".b = " }, &.{ .word, .word }, depth),
                .t => return g.fields(&.{ "", "" }, &.{ .word, .p }, depth),
                .r => return g.fields(&.{ ".s = ", ".k = ", ".t = " }, &.{ .p, .word, .t }, depth),
            },
            3 => return if (kind == .word) g.w.print("{d}", .{g.r.int(u8)}) else g.w.print("known_{t}", .{kind}),
            4 => if (kind != .word) return g.w.print("@as(@TypeOf(known_{t}), undefined)", .{kind}),
            else => {},
        };
        const start = g.r.uintLessThan(usize, paths.len);
        const path = for (0..paths.len) |i| {
            const path = paths[(start + i) % paths.len];
            if (path[1] == kind) break path[0];
        } else unreachable;
        const root = roots[g.r.uintLessThan(usize, roots.len)];
        try g.w.print("{s}{s}", .{ root, if (root[0] == 'p' and path.len == 0) ".*" else path });
    }

    fn fields(g: Random, names: []const []const u8, kinds: []const Kind, depth: u32) Io.Writer.Error!void {
        try g.w.writeAll(".{ ");
        for (names, kinds) |name, kind| {
            try g.w.writeAll(name);
            try g.value(kind, depth - 1);
            try g.w.writeAll(", ");
        }
        try g.w.writeAll("}");
    }
};

pub const Error = error{ OutOfMemory, Unsupported, WrongType };

/// A value's words, or for a pointer the words it points to.
const Machine = struct {
    ip: *const InternPool,
    ir: *const Ir,
    arena: Allocator,
    values: [][]u32,
    args: [2][]u32,
    /// What the last `br` or `ret` left, and with which value.
    target: ?Inst.Index,
    result: []u32,

    fn body(m: *Machine, insts: []const Inst.Index) Error!void {
        const ir = m.ir;
        for (insts) |inst| {
            const i = @backingInt(inst);
            const data = ir.instructions.items(.data)[i];
            const v = &m.values[i];
            switch (ir.instructions.items(.tag)[i]) {
                .dbg_stmt, .dbg_inline_begin, .dbg_inline_end => {},
                .arg => v.* = m.args[if (Type.class(m.ip, data.arg.ty) == .pointer) 0 else 1],
                .alloc => {
                    v.* = try m.arena.alloc(u32, count(m.ip, Type.ptrInfo(m.ip, data.ty).child));
                    @memset(v.*, 0xdead);
                },
                .load => {
                    try m.expect(data.ty_op.operand, data.ty_op.ty);
                    const from = try m.get(data.ty_op.operand);
                    v.* = if (Type.class(m.ip, data.ty_op.ty) == .pointer) from else try m.arena.dupe(u32, from);
                },
                .store => {
                    try m.expect(data.bin_op.lhs, ir.typeOf(data.bin_op.rhs, m.ip));
                    const from = try m.get(data.bin_op.rhs);
                    // A local that holds `p`: its words are what `p` points to.
                    if (Type.class(m.ip, ir.typeOf(data.bin_op.rhs, m.ip)) == .pointer) {
                        m.values[@backingInt(data.bin_op.lhs.toIndex().?)] = from;
                    } else @memcpy(try m.get(data.bin_op.lhs), from);
                },
                .bitcast => v.* = try m.get(data.ty_op.operand),
                .struct_field_ptr, .struct_field_val => |tag| {
                    const sf = ir.extraData(Ir.StructField, data.ty_pl.payload).data;
                    const op_ty = ir.typeOf(sf.operand, m.ip);
                    const agg = if (tag == .struct_field_ptr) Type.ptrInfo(m.ip, op_ty).child else op_ty;
                    var at: usize = 0;
                    for (0..sf.index) |f| at += count(m.ip, Type.fieldType(m.ip, agg, f));
                    v.* = (try m.get(sf.operand))[at..][0..count(m.ip, Type.fieldType(m.ip, agg, sf.index))];
                },
                .aggregate_init => {
                    const x = ir.extraData(Ir.Aggregate, data.ty_pl.payload);
                    var list: std.ArrayList(u32) = .empty;
                    for (ir.refSlice(x.end, x.data.len), 0..) |ref, f| {
                        if (ir.typeOf(ref, m.ip) != Type.fieldType(m.ip, data.ty_pl.ty, f)) return error.WrongType;
                        try list.appendSlice(m.arena, try m.get(ref));
                    }
                    v.* = list.items;
                },
                .add_wrap, .mul_wrap, .bit_and, .cmp_eq, .cmp_neq => |tag| {
                    const a = (try m.get(data.bin_op.lhs))[0];
                    const b = (try m.get(data.bin_op.rhs))[0];
                    v.* = try m.arena.dupe(u32, &.{switch (tag) {
                        .add_wrap => a +% b,
                        .mul_wrap => a *% b,
                        .bit_and => a & b,
                        .cmp_eq => @intFromBool(a == b),
                        else => @intFromBool(a != b),
                    }});
                },
                .block => {
                    const x = ir.extraData(Ir.Block, data.ty_pl.payload);
                    try m.body(ir.bodySlice(x.end, x.data.body_len));
                    if (m.target != inst) return;
                    v.* = m.result;
                },
                .br => {
                    m.target = data.br.block_inst;
                    m.result = try m.get(data.br.operand);
                    return;
                },
                .ret => {
                    m.target = null;
                    m.result = try m.get(data.un_op);
                    return;
                },
                .cond_br => {
                    const x = ir.extraData(Ir.CondBr, data.pl_op.payload);
                    const taken = (try m.get(data.pl_op.operand))[0] != 0;
                    return m.body(if (taken) ir.bodySlice(x.end, x.data.then_body_len) else ir.bodySlice(x.end + x.data.then_body_len, x.data.else_body_len));
                },
                else => return error.Unsupported,
            }
        }
    }

    /// Fails unless `ptr` points to a `ty`.
    fn expect(m: *Machine, ptr: Inst.Ref, ty: Index) Error!void {
        if (Type.ptrInfo(m.ip, m.ir.typeOf(ptr, m.ip)).child != ty) return error.WrongType;
    }

    fn get(m: *Machine, ref: Inst.Ref) Error![]u32 {
        if (ref.toIndex()) |i| return m.values[@backingInt(i)];
        var list: std.ArrayList(u32) = .empty;
        try m.constant(ref.toInterned().?, &list);
        return list.items;
    }

    fn constant(m: *Machine, v: Index, list: *std.ArrayList(u32)) Error!void {
        const ip = m.ip;
        switch (v) {
            .void_value => return,
            .bool_true, .bool_false => return list.append(m.arena, @intFromBool(v == .bool_true)),
            else => {},
        }
        switch (ip.keyTag(v)) {
            .undef => try list.appendNTimes(m.arena, 0xaaaa_aaaa, count(ip, ip.typeOf(v))),
            .int => try list.append(m.arena, ip.intValue(u32, v).?),
            .aggregate => for (0..Type.fieldCount(ip, ip.typeOf(v))) |f| switch (ip.keyPayload(.aggregate, v).storage) {
                .elems => |elems| try m.constant(elems[f], list),
                .repeated_elem => |elem| try m.constant(elem, list),
                .bytes => return error.Unsupported,
            },
            else => return error.Unsupported,
        }
    }
};

fn count(ip: *const InternPool, ty: Index) usize {
    switch (Type.class(ip, ty)) {
        .@"struct", .tuple => {},
        .void => return 0,
        else => return 1,
    }
    var n: usize = 0;
    for (0..Type.fieldCount(ip, ty)) |f| n += count(ip, Type.fieldType(ip, ty, f));
    return n;
}

/// What a program `Random` wrote returns for `a`, given and leaving `p`.
pub fn run(gpa: Allocator, ip: *const InternPool, ir: *const Ir, p: *[words]u32, a: u32) Error!u32 {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var arg = [1]u32{a};
    var m: Machine = .{ .ip = ip, .ir = ir, .arena = arena, .values = try arena.alloc([]u32, ir.instructions.len), .args = .{ p, &arg }, .target = null, .result = &.{} };
    try m.body(ir.mainBody());
    return m.result[0];
}
