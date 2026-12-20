//! Adapt resolved types to bit_cast. Retain nominal identities so only errors
//! need to resolve names and declaration spans, before lowering to carriers.

const bit_cast = @import("bit_cast");
const Ast = @import("frontend").Ast;
const Inst = @import("frontend").Zir.Inst;
const ir = @import("ir");
const Int = @import("types").Int;

const Files = @import("Files.zig");
const Program = @import("Program.zig");
const Sema = @import("Sema.zig");
const scalarTypeValue = Sema.scalarTypeValue;

pub const BitCastType = union(enum) {
    integer: Int,
    float: ir.Width,
    boolean,
    void_value,
    container: struct { file: *const Files.File, index: Inst.Index, bits: ?u16 },
    extended: Inst.Ref,
    invalid: Inst.Ref,
    pointer: Program.TypeValue,
    array: Program.ArrayInfo,
    vector: Program.Vector,

    pub fn invalidType(ty: Program.TypeValue) ?BitCastType {
        return switch (ty) {
            .ref => |ref| switch (ref) {
                .comptime_float_type, .comptime_int_type, .type_type, .noreturn_type, .undefined_type, .null_type, .enum_literal_type => .{ .invalid = ref },
                else => null,
            },
            .single_pointer, .pointer, .optional => .{ .pointer = ty },
            else => null,
        };
    }

    fn shape(t: BitCastType) bit_cast.Type {
        return switch (t) {
            .integer => |ty| .{ .integer = ty.bits() },
            .float => |width| .{ .float = @backingInt(width) },
            .extended => |ref| .{ .float = Program.ExtendedFloat.carrier(ref).bits() },
            .boolean => .boolean,
            .void_value => .void_value,
            .container => |c| .{ .record = c.bits },
            .invalid => |ref| if (ref == .comptime_int_type) .comptime_int else .invalid,
            .pointer => |ty| if (ty == .optional or (ty == .single_pointer and ty.single_pointer.optional)) .optional else .pointer,
            .array => |a| if (a.mode != .value) .pointer else .{ .array = .{ .len = a.ty.len, .sentinel = a.sentinel != null, .elem_bits = switch (a.ty.elem) {
                .integer => |ty| ty.bits(),
                .float => |width| @backingInt(width),
                .boolean => 1,
                .void_value => 0,
                else => return .invalid,
            } } },
            .vector => |v| if (v.lane.isPointer()) .pointer_vector else .{ .vector = .{ .len = v.len, .lane_bits = v.lane.bits() catch return .invalid } },
        };
    }

    fn name(t: BitCastType, s: *Sema) ![]const u8 {
        return switch (t) {
            .integer => |ty| s.typeSpelling(try scalarTypeValue(.{ .integer = ty })),
            .float => |width| s.typeSpelling(try scalarTypeValue(.{ .float = width })),
            .extended => |ref| s.typeSpelling(.{ .ref = ref }),
            .boolean => "bool",
            .void_value => "void",
            .container => |c| s.containerName(c.file, c.index),
            .invalid => |ref| switch (ref) {
                .null_type => "@TypeOf(null)",
                .enum_literal_type => "@EnumLiteral()",
                else => s.typeSpelling(.{ .ref = ref }),
            },
            .vector => |v| s.arena.print("@Vector({d}, {s})", .{ v.len, try s.typeSpelling(v.lane.child()) }),
            .pointer => |ty| if (ty == .optional) s.arena.print("?{s}", .{try s.typeSpelling(try scalarTypeValue(ty.optional.scalar()))}) else s.typeSpelling(ty),
            .array => |a| s.arena.print("{s}[{d}{s}]{s}", .{ switch (a.mode) {
                .value => "",
                .read_only => "*const ",
                .writable => "*",
            }, a.ty.len, if (a.sentinel) |v| try s.arena.print(":{d}", .{v}) else "", try s.typeSpelling(try scalarTypeValue(a.ty.elem)) }),
        };
    }

    fn note(t: BitCastType, s: *Sema) !void {
        if (t != .container) return;
        const c = t.container;
        const p = &c.file.program;
        if (p.tag(c.index) != .extended) return;
        switch (p.data(c.index).extended.opcode) {
            .struct_decl => try s.addNote(&s.diagnostic.?, c.file, p.tree.nodeToSpan(p.zir.getStructDecl(c.index).src_node), "struct declared here"),
            .union_decl => try s.addNote(&s.diagnostic.?, c.file, p.tree.nodeToSpan(p.zir.getUnionDecl(c.index).src_node), "union declared here"),
            else => {},
        }
    }

    pub fn checkAt(to: BitCastType, s: *Sema, file: *const Files.File, baseline: Ast.Node.Index, i: Inst.Index, from: ?BitCastType) !void {
        const issue = bit_cast.check(to.shape(), if (from) |t| t.shape() else null) orelse return;
        const tree = file.program.tree;
        const node = file.program.data(i).pl_node.src_node.toAbsolute(baseline);
        const alloc = s.evaluation.scratch;
        var span = tree.nodeToSpan(node);
        switch (issue) {
            .destination => |hint| {
                s.report(file, span, .{ .lowering = try alloc.print("cannot @bitCast to '{s}'", .{try to.name(s)}) });
                try to.note(s);
                if (hint) |h| try s.addNote(&s.diagnostic.?, file, span, try alloc.print("use @{s} to cast from '{s}'", .{ @tagName(h), try from.?.name(s) }));
            },
            .source => |hint| {
                var buf: [2]Ast.Node.Index = undefined;
                if (tree.builtinCallParams(&buf, node)) |args| span = tree.nodeToSpan(args[0]);
                s.report(file, span, .{ .lowering = try alloc.print("cannot @bitCast from '{s}'", .{try from.?.name(s)}) });
                try from.?.note(s);
                if (hint) |h| try s.addNote(&s.diagnostic.?, file, span, try alloc.print("use @{s} to cast to '{s}'", .{ @tagName(h), try to.name(s) }));
            },
            .mismatch => |m| {
                s.report(file, span, .{ .lowering = try alloc.print("@bitCast size mismatch: destination type '{s}' has {d} bits but source type '{s}' has {d} bits", .{ try to.name(s), m.dest, try from.?.name(s), m.src }) });
                try to.note(s);
                try from.?.note(s);
            },
        }
        return error.InvalidBitCast;
    }
};
