//! Aliases share one resolved declaration for the lifetime of a lowering.
//! Inlined arguments borrow it; a replay must resolve it in the new revision.

const std = @import("std");

const Inst = @import("frontend").Zir.Inst;
const ir = @import("ir");
const Int = @import("types").Int;
const Number = @import("wide_literal").Number;

const Files = @import("Files.zig");

const Enum = @This();

pub const Key = struct { file: *const Files.File, index: Inst.Index, capture: ?Int };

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

pub fn number(e: *const Enum, index: usize) Number {
    if (e.large_values) |values| return values[index];
    return .{ .small = e.fields.values()[index] };
}

pub fn namespace(e: *const Enum, files: *const Files) !Files.Namespace {
    return .{
        .file = files.by_path.getIndex(e.key.file.path).?,
        .container = e.key.index,
        .name = e.name orelse return error.UnsupportedEnum,
    };
}

// Layout queries need only the bit count. Values need an IR carrier.
pub fn runtimeTag(e: *const Enum) !Int {
    if (ir.Width.forBits(e.tag.bits()) == null) return error.UnsupportedEnum;
    return e.tag;
}
