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
