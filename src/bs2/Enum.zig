//! Aliases share one resolved declaration for the lifetime of a lowering.
//! Inlined arguments borrow it; a replay must resolve it in the new revision.

const std = @import("std");

const Inst = @import("frontend").Zir.Inst;
const ir = @import("ir");
const Int = @import("types").Int;
const Number = @import("wide_literal").Number;

const Files = @import("Files.zig");
const Program = @import("Program.zig");

const Enum = @This();

pub const Key = struct {
    file: *const Files.File,
    index: Inst.Index,
    capture: ?union(enum) { integer: Int, scope: *const Program.Enclosing },

    pub fn scope(key: Key) ?*const Program.Enclosing {
        const captured = key.capture orelse return null;
        return if (captured == .scope) captured.scope else null;
    }
};

pub const Reification = struct {
    site: Key,
    nonexhaustive: bool,
    labels: []const []const u8,
    values: []const Int.Literal,

    pub const Map = std.HashMapUnmanaged(Reification, *const Enum, Context, std.hash_map.default_max_load_percentage);

    const Context = struct {
        pub fn hash(_: Context, key: Reification) u64 {
            var h = std.hash.Wyhash.init(0);
            std.hash.autoHash(&h, key.site);
            std.hash.autoHash(&h, key.nonexhaustive);
            for (key.values) |value| std.hash.autoHash(&h, value);
            for (key.labels) |label| {
                std.hash.autoHash(&h, label.len);
                h.update(label);
            }
            return h.final();
        }

        pub fn eql(_: Context, a: Reification, b: Reification) bool {
            if (!std.meta.eql(a.site, b.site) or a.nonexhaustive != b.nonexhaustive) return false;
            if (a.labels.len != b.labels.len or !std.mem.eql(Int.Literal, a.values, b.values)) return false;
            for (a.labels, b.labels) |x, y| if (!std.mem.eql(u8, x, y)) return false;
            return true;
        }
    };
};

key: Key,
name: ?[]const u8,
tag: Int,
nonexhaustive: bool,
fields: std.array_hash_map.String(Int.Literal),
// Beyond a register pair, non-addressable named values use a field
// index. Only the declaration owns the arbitrary-precision integers.
large_values: ?[]Number = null,

// Separate lowerings may resolve one declaration twice. Reified enums can
// share an instruction without sharing a type.
pub fn sameType(a: *const Enum, b: *const Enum) bool {
    if (a == b) return true;
    if (a.key.file != b.key.file or a.key.index != b.key.index or !a.hasDeclarationIdentity()) return false;
    // A constructor evaluated in a fresh graph rebuilds the member scope.
    // Its symbol includes the enclosing factory specialization.
    if (a.key.scope()) |scope| return std.mem.eql(u8, scope.prefix, (b.key.scope() orelse return false).prefix);
    return std.meta.eql(a.key.capture, b.key.capture);
}

pub fn hasDeclarationIdentity(a: *const Enum) bool {
    const p = &a.key.file.program;
    if (p.tag(a.key.index) != .extended) return false;
    return switch (p.data(a.key.index).extended.opcode) {
        .enum_decl => true,
        // The generated tag's key does not encode the union's captures.
        .union_decl => p.zir.getUnionDecl(a.key.index).captures.len == 0,
        else => false,
    };
}

// The declaration alone names this type, as an address in a table does.
pub fn identity(e: *const Enum) ?*const Inst.Data {
    if (e.key.capture != null) return null;
    const p = &e.key.file.program;
    if (p.tag(e.key.index) != .extended or p.data(e.key.index).extended.opcode != .enum_decl) return null;
    return &p.zir.instructions.items(.data)[@backingInt(e.key.index)];
}

// A queued specialization can borrow only declaration-owned field names.
pub fn canQueue(e: *const Enum) bool {
    return e.key.capture == null and e.large_values == null and e.hasDeclarationIdentity();
}

pub fn number(e: *const Enum, index: usize) Number {
    if (e.large_values) |values| return values[index];
    return .{ .small = e.fields.values()[index] };
}

pub fn namespace(e: *const Enum, files: *const Files) !Files.Namespace {
    return .init(files.by_path.getIndex(e.key.file.path).?, e.key.index, e.name orelse return error.UnsupportedEnum);
}

// Layout queries need only the bit count. Values need an IR carrier.
pub fn runtimeTag(e: *const Enum) !Int {
    if (ir.Width.forBits(e.tag.bits()) == null) return error.UnsupportedEnum;
    return e.tag;
}
