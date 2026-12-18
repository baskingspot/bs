const std = @import("std");
const testing = std.testing;

const Int = @import("types").Int;

pub const Passing = enum {
    value,
    minimal,
    many_string,
    slice_string,
    slice,
    slice_z,
    mutable_slice,
    mutable_slice_z,
    many,
    many_z,
    mutable_many,
    mutable_many_z,
    c,
    mutable_c,
    const_array,
    mutable_array,
    array_value,
    read_only,
    writable,
    volatile_read_only,
    volatile_writable,

    pub fn forSingle(writable: bool, is_volatile: bool) Passing {
        if (is_volatile) return if (writable) .volatile_writable else .volatile_read_only;
        return if (writable) .writable else .read_only;
    }

    pub fn isVolatile(self: Passing) bool {
        return self == .volatile_writable or self == .volatile_read_only;
    }

    pub fn isSingle(self: Passing) bool {
        return self == .writable or self == .read_only or self.isVolatile();
    }

    pub fn writableSingle(self: Passing) bool {
        return self == .writable or self == .volatile_writable;
    }

    pub fn words(self: Passing) usize {
        return if (self == .minimal) 4 else if (self.isSlice()) 2 else 1;
    }

    pub fn isArray(self: Passing) bool {
        return self == .const_array or self == .mutable_array or self == .array_value;
    }

    pub fn isWritableSequence(self: Passing) bool {
        return self.isMutableSlice() or self == .mutable_array;
    }

    pub fn isSlice(self: Passing) bool {
        return self == .slice or self == .slice_z or self == .slice_string or self.isMutableSlice();
    }

    pub fn isMutableSlice(self: Passing) bool {
        return self == .mutable_slice or self == .mutable_slice_z;
    }

    pub fn terminated(self: Passing) bool {
        return self == .slice_z or self == .mutable_slice_z or self == .many_z or self == .mutable_many_z;
    }

    pub fn isMany(self: Passing) bool {
        return self == .many or self == .many_z or self == .c or self.isMutableMany();
    }

    pub fn isMutableMany(self: Passing) bool {
        return self == .mutable_many or self == .mutable_many_z or self == .mutable_c;
    }

    pub fn isC(self: Passing) bool {
        return self == .c or self == .mutable_c;
    }

    /// Only array-to-view coercions may drop const and strengthen alignment
    /// at length zero. A plain slice hides a stored sentinel; an unbounded
    /// pointer would still expose it.
    pub fn emptyView(self: Passing, array_ptr: bool, len: ?Int.Literal, sentinel: ?u64) bool {
        if (!array_ptr or len != 0 or self.terminated()) return false;
        return self.isSlice() or (self.isMany() and sentinel == null);
    }

    pub fn forSlice(is_const: bool, zero: bool) Passing {
        if (zero) return if (is_const) .slice_z else .mutable_slice_z;
        return if (is_const) .slice else .mutable_slice;
    }

    pub fn forMany(is_const: bool, zero: bool) Passing {
        if (zero) return if (is_const) .many_z else .mutable_many_z;
        return if (is_const) .many else .mutable_many;
    }
};

pub const Size = std.lang.Type.Pointer.Size;
pub const Attributes = struct { is_const: bool, is_volatile: bool, allow_zero: bool, alignment: ?std.mem.Alignment = null };

/// File-independent type of an integer slice, many pointer or C pointer.
pub const Info = struct {
    child: Int,
    size: Size,
    attrs: Attributes,
    terminated: bool,

    pub fn init(child: Int, size: Size, attrs: Attributes) !Info {
        if (size == .one or attrs.is_volatile) return error.UnsupportedSignature;
        if (child.bits() != 8 and child.bits() != 16 and child.bits() != 32 and child.bits() != 64) return error.UnsupportedSignature;
        if (attrs.allow_zero and size != .c) return error.UnsupportedSignature;
        var resolved = attrs;
        resolved.allow_zero = size == .c;
        return .{ .child = child, .size = size, .attrs = resolved, .terminated = false };
    }

    pub fn fromPassing(child: Int, mode: Passing, explicit: ?std.mem.Alignment) !Info {
        if (mode == .slice_string or (!mode.isSlice() and !mode.isMany())) return error.UnsupportedSignature;
        const size: Size = if (mode.isSlice()) .slice else if (mode.isC()) .c else .many;
        var info = try init(child, size, .{ .is_const = !mode.isMutableSlice() and !mode.isMutableMany(), .is_volatile = false, .allow_zero = mode.isC(), .alignment = explicit });
        info.terminated = mode.terminated();
        return info;
    }

    pub fn passing(info: Info) Passing {
        if (info.size == .c) return if (info.attrs.is_const) .c else .mutable_c;
        if (info.size == .slice) return .forSlice(info.attrs.is_const, info.terminated);
        return .forMany(info.attrs.is_const, info.terminated);
    }

    pub fn alignment(info: Info) usize {
        return if (info.attrs.alignment) |a| a.toByteUnits() else info.child.bits() / 8;
    }
};

test "only empty array views hide all writable storage" {
    try testing.expect(Passing.mutable_slice.emptyView(true, 0, 7));
    try testing.expect(Passing.mutable_many.emptyView(true, 0, null));
    try testing.expect(!Passing.mutable_many.emptyView(true, 0, 7));
    try testing.expect(!Passing.mutable_array.emptyView(true, 0, null));
    try testing.expect(!Passing.mutable_slice_z.emptyView(true, 0, 0));
    try testing.expect(!Passing.mutable_slice.emptyView(false, 0, null));
    try testing.expect(!Passing.mutable_slice.emptyView(true, null, null));
    try testing.expect(!Passing.mutable_slice.emptyView(true, 1, null));
}

test "integer pointer passing preserves Zig type information and word count" {
    const MutableC = @Pointer(.c, .{}, u32, null);
    const ConstC = @Pointer(.c, .{ .@"const" = true }, u32, null);
    inline for (.{
        .{ []u32, .mutable_slice },     .{ []const u32, .slice },
        .{ [:0]u32, .mutable_slice_z }, .{ [:0]const u32, .slice_z },
        .{ [*]u32, .mutable_many },     .{ [*]const u32, .many },
        .{ MutableC, .mutable_c },      .{ ConstC, .c },
        .{ [*:0]u32, .mutable_many_z }, .{ [*:0]const u32, .many_z },
    }) |case| {
        const T, const expected = case;
        const base = @typeInfo(T).pointer;
        inline for (.{ null, 1, 4, 16 }) |explicit| {
            const P = @Pointer(base.size, .{ .@"const" = base.attrs.@"const", .@"align" = explicit }, base.child, base.sentinel());
            const ptr = @typeInfo(P).pointer;
            const child = try Int.init(.unsigned, 32);
            const align_attr: ?std.mem.Alignment = if (ptr.attrs.@"align") |a| .fromByteUnits(a) else null;
            var info = try Info.init(child, ptr.size, .{ .is_const = ptr.attrs.@"const", .is_volatile = ptr.attrs.@"volatile", .allow_zero = ptr.attrs.@"allowzero", .alignment = align_attr });
            info.terminated = ptr.sentinel() != null;
            const mode = info.passing();
            try testing.expectEqual(expected, mode);
            try testing.expectEqual(@sizeOf(P) / @sizeOf(usize), mode.words());
            try testing.expectEqual(ptr.size == .c, mode.isC());
            try testing.expectEqual(ptr.size != .slice, mode.isMany());
            try testing.expectEqual(ptr.size == .slice, mode.isSlice());
            try testing.expectEqual(ptr.size != .slice and !ptr.attrs.@"const", mode.isMutableMany());
            try testing.expectEqual(ptr.size == .slice and !ptr.attrs.@"const", mode.isMutableSlice());
            try testing.expectEqual(ptr.sentinel() != null, mode.terminated());
            try testing.expectEqual(align_attr, info.attrs.alignment);
            try testing.expectEqual(ptr.attrs.@"allowzero", info.attrs.allow_zero);
            try testing.expectEqual(ptr.attrs.@"align" orelse @alignOf(ptr.child), info.alignment());
            try testing.expectEqualDeep(info, try Info.fromPassing(child, mode, align_attr));
        }
    }
}

test "ordinary pointers exclude other passing modes, sizes and padded integers" {
    const child = try Int.init(.signed, 16);
    for ([_]Passing{ .value, .minimal, .many_string, .slice_string, .const_array, .mutable_array, .array_value, .read_only, .writable }) |mode| {
        try testing.expectError(error.UnsupportedSignature, Info.fromPassing(child, mode, null));
    }
    try testing.expectError(error.UnsupportedSignature, Info.init(child, .one, .{ .is_const = true, .is_volatile = false, .allow_zero = false }));
    try testing.expectError(error.UnsupportedSignature, Info.init(try Int.init(.unsigned, 24), .slice, .{ .is_const = false, .is_volatile = false, .allow_zero = false }));
}
