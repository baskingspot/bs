const testing = @import("std").testing;

const atom = @import("atom");

pub const executable_cache = @import("build/executable_cache/root.zig");
pub const diagnostic = @import("common/diagnostic/root.zig");
pub const enum_tags = @import("compiler/enum_tags/root.zig");
pub const ir = @import("compiler/ir/root.zig");
pub const packed_value = @import("compiler/packed_value/root.zig");
pub const pointer_type = @import("compiler/pointer_type/root.zig");
pub const vector_scan = @import("compiler/vector_scan/root.zig");
pub const wide_literal = @import("compiler/wide_literal/root.zig");
pub const cli = @import("driver/cli/root.zig");
pub const elf = @import("link/elf/root.zig");
pub const elf_relocatable = @import("link/elf_relocatable/root.zig");
pub const objects = @import("link/objects/root.zig");
pub const atom_cache = @import("session/atom_cache/root.zig");
pub const declaration_cache = @import("session/declaration_cache/root.zig");

comptime {
    testing.refAllDecls(@This());
}

test "object reader recovers a function entry and an interior data address" {
    const gpa = testing.allocator;
    const image = try elf_relocatable.link(gpa, &.{.{ .name = "entry", .file = "a.zig", .line = 9, .code = "\xc3", .calls = &.{} }}, &.{
        .rodata("prefix", "x", 1),
        .initialized("table", .data, "................", 8, &.{
            .{ .offset = 0, .target = "entry", .encoding = .callback64, .target_offset = 0 },
            .{ .offset = 8, .target = "a:bytes", .encoding = .abs64, .target_offset = 2 },
        }),
        .rodata("a:bytes", "abc", 16),
    });
    defer gpa.free(image);
    var result = try objects.resolve(gpa, &.{}, &.{.{ .name = "a.o", .bytes = image }}, &.{}, "entry");
    defer result.deinit();
    try testing.expectEqual(2, result.data.len);
    const ro = result.data[0];
    try testing.expect(ro.kind == .rodata and ro.alignment == 16 and ro.bytes[18] == 'c');
    try testing.expectEqualDeep(@as([]const atom.Pointer, &.{
        .{ .offset = 0, .target = "entry", .encoding = .abs64, .target_offset = 0 },
        .{ .offset = 8, .target = ro.name, .encoding = .abs64, .target_offset = 18 },
    }), result.data[1].pointers);
}

test "a typed function pointer cannot name an object or an interior instruction" {
    const gpa = testing.allocator;
    const code = [_]atom.Atom{.{ .name = "entry", .file = "a.zig", .line = 1, .code = "\x90\xc3", .calls = &.{} }};
    var ptr: atom.Pointer = .{ .offset = 0, .target = "bytes", .encoding = .callback64, .target_offset = 0 };
    const data = [_]atom.Data{ .initialized("ops", .rodata, "........", 8, &.{ptr}), .rodata("bytes", "x", 1) };
    try testing.expectError(error.WrongSymbolKind, elf.linkWithData(gpa, &code, &data, "entry"));
    try testing.expectError(error.WrongSymbolKind, elf_relocatable.link(gpa, &code, &data));
    ptr.target = "entry";
    ptr.target_offset = 1;
    try testing.expectError(error.InvalidAtom, atom.Data.initialized("ops", .rodata, "........", 8, &.{ptr}).validate());
}
