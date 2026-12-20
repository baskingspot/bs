const std = @import("std");
const testing = std.testing;

const Int = @import("types").Int;

pub const Conversion = @import("Conversion.zig");
pub const Peers = @import("Peers.zig");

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
    zero_read_only,
    zero_writable,
    zero_many,
    zero_mutable_many,
    zero_slice,
    zero_mutable_slice,
    zero_many_z,
    zero_mutable_many_z,

    pub fn allowZero(self: Passing) bool {
        return switch (self) {
            .zero_read_only, .zero_writable, .zero_many, .zero_mutable_many, .zero_many_z, .zero_mutable_many_z, .zero_slice, .zero_mutable_slice => true,
            else => false,
        };
    }

    pub fn acceptsZero(self: Passing) bool {
        return self.isC() or self.allowZero();
    }

    /// A borrowed slot needs no check on the outer pointer's address,
    /// but every possible read and (if writable) write must be valid.
    pub fn canViewSlot(src: Passing, dst: Passing, writable: bool) bool {
        if (src == dst) return true;
        if (!src.isC() and !dst.isC()) return false;
        if (src.isVolatile() or dst.isVolatile() or dst.terminated()) return false;
        if (writable) return src.acceptsZero() == dst.acceptsZero() and src.writableAddress() == dst.writableAddress();
        return (!src.acceptsZero() or dst.acceptsZero()) and (!dst.writableAddress() or src.writableAddress());
    }

    pub fn writableAddress(self: Passing) bool {
        return self.writableSingle() or self.isMutableMany();
    }

    pub fn optionalTagged(self: Passing, nested: bool) bool {
        return nested or self.acceptsZero();
    }

    /// Both sides have the same optional depth. Reusing the stored address
    /// requires the same null encoding, even when erasing the pointee.
    pub fn checkOptionalQualifiers(src: Passing, dest: Passing, nested: bool) !void {
        if (dest.terminated() and !src.terminated()) return error.TypeMismatch;
        if (src.isVolatile() and !dest.isVolatile()) return error.TypeMismatch;
        if (src.isC() != dest.isC()) return error.TypeMismatch;
        if (src.optionalTagged(nested) != dest.optionalTagged(nested)) return error.TypeMismatch;
        if (dest.writableAddress() and !src.writableAddress()) return error.TypeMismatch;
    }

    pub fn addressPeer(x: Passing, y: Passing) !Passing {
        if (x.isC() or y.isC()) {
            const other = if (x.isC()) y else x;
            if (!other.isSingle() and !other.isMany()) return error.TypeMismatch;
            if (other.isVolatile()) return error.UnsupportedSignature;
            if (x == .c or y == .c) return .c;
            return if (other.writableAddress()) .mutable_c else .c;
        }
        if (x.isSingle() != y.isSingle()) return error.TypeMismatch;
        const mode: Passing = if (x.isSingle())
            .forSingle(x.writableSingle() and y.writableSingle(), x.isVolatile() or y.isVolatile())
        else
            .forMany(!x.isMutableMany() or !y.isMutableMany(), x.terminated() and y.terminated());
        return mode.qualified(x.allowZero() or y.allowZero());
    }

    pub fn qualified(self: Passing, allow_zero: bool) !Passing {
        if (!allow_zero or self.isC()) return self;
        return switch (self) {
            .read_only => .zero_read_only,
            .writable => .zero_writable,
            .many => .zero_many,
            .mutable_many => .zero_mutable_many,
            .many_z => .zero_many_z,
            .mutable_many_z => .zero_mutable_many_z,
            .slice => .zero_slice,
            .mutable_slice => .zero_mutable_slice,
            else => error.UnsupportedSignature,
        };
    }

    pub fn forSingle(writable: bool, is_volatile: bool) Passing {
        if (is_volatile) return if (writable) .volatile_writable else .volatile_read_only;
        return if (writable) .writable else .read_only;
    }

    pub fn isVolatile(self: Passing) bool {
        return self == .volatile_writable or self == .volatile_read_only;
    }

    pub fn isSingle(self: Passing) bool {
        return self.writableSingle() or self == .read_only or self == .zero_read_only or self.isVolatile();
    }

    pub fn writableSingle(self: Passing) bool {
        return self == .writable or self == .volatile_writable or self == .zero_writable;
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
        return self == .slice or self == .zero_slice or self == .slice_z or self == .slice_string or self.isMutableSlice();
    }

    pub fn isMutableSlice(self: Passing) bool {
        return self == .mutable_slice or self == .zero_mutable_slice or self == .mutable_slice_z;
    }

    pub fn terminated(self: Passing) bool {
        return self == .slice_z or self == .mutable_slice_z or self == .many_z or self == .mutable_many_z or self == .zero_many_z or self == .zero_mutable_many_z;
    }

    pub fn isMany(self: Passing) bool {
        return self == .many or self == .zero_many or self == .many_z or self == .zero_many_z or self == .c or self.isMutableMany();
    }

    pub fn isMutableMany(self: Passing) bool {
        return self == .mutable_many or self == .zero_mutable_many or self == .mutable_many_z or self == .zero_mutable_many_z or self == .mutable_c;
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

pub fn nullPeer(size: Size) enum { zero_address, optional } {
    return if (size == .c) .zero_address else .optional;
}

test {
    _ = Conversion;
    _ = Peers;
}

pub const Attributes = struct { is_const: bool, is_volatile: bool, allow_zero: bool, alignment: ?std.mem.Alignment = null };

/// File-independent type of an integer slice, many pointer or C pointer.
pub const Info = struct {
    child: Int,
    size: Size,
    attrs: Attributes,
    sentinel: ?u64,

    pub fn init(child: Int, size: Size, attrs: Attributes, sentinel: ?u64) !Info {
        if (size == .one or attrs.is_volatile) return error.UnsupportedSignature;
        if (sentinel != null and (size == .c or (size == .slice and attrs.allow_zero))) return error.UnsupportedSignature;
        if (child.bits() > 64 or (child.bits() == 0 and size == .c)) return error.UnsupportedSignature;
        var resolved = attrs;
        resolved.allow_zero = attrs.allow_zero or size == .c;
        return .{ .child = child, .size = size, .attrs = resolved, .sentinel = sentinel };
    }

    pub fn fromPassing(child: Int, mode: Passing, explicit: ?std.mem.Alignment) !Info {
        if (mode == .slice_string or (!mode.isSlice() and !mode.isMany())) return error.UnsupportedSignature;
        const size: Size = if (mode.isSlice()) .slice else if (mode.isC()) .c else .many;
        return init(child, size, .{ .is_const = !mode.isMutableSlice() and !mode.isMutableMany(), .is_volatile = false, .allow_zero = mode.allowZero(), .alignment = explicit }, if (mode.terminated()) 0 else null);
    }

    pub fn passing(info: Info) Passing {
        if (info.size == .c) return if (info.attrs.is_const) .c else .mutable_c;
        const mode = if (info.size == .slice) Passing.forSlice(info.attrs.is_const, info.sentinel != null) else Passing.forMany(info.attrs.is_const, info.sentinel != null);
        return mode.qualified(info.attrs.allow_zero) catch unreachable;
    }

    pub fn alignment(info: Info) usize {
        if (info.attrs.alignment) |a| return a.toByteUnits();
        if (info.child.bits() == 0) return 1;
        return std.math.ceilPowerOfTwoAssert(usize, (info.child.bits() + 7) / 8);
    }
};

/// A single pointer has no length. A byte subscript checks the starting
/// index, but only a known allocation can disprove that the wider load fits.
pub fn canWiden(remaining: ?usize, width: usize, indexed_byte: bool) bool {
    return if (remaining) |n| width <= n else indexed_byte;
}

test "a known allocation takes precedence over an indexed byte address" {
    for ([_]bool{ false, true }) |indexed| {
        for ([_]usize{ 2, 4, 8 }) |width| {
            try testing.expectEqual(indexed, canWiden(null, width, indexed));
            for (0..10) |offset| {
                try testing.expectEqual(offset + width <= 9, canWiden(9 - offset, width, indexed));
            }
        }
    }
}

/// Divide first for exact casts: after cancellation the denominator must
/// divide the count, and no intermediate byte count can overflow.
pub const Stride = struct {
    mul: u32,
    div: u32,

    pub fn cast(from: u32, to: u32, same: bool) !Stride {
        if (same) return .{ .mul = 1, .div = 1 };
        if (to == 0) return error.TypeMismatch;
        if (from == 0) return .{ .mul = 0, .div = 1 };
        const common = std.math.gcd(from, to);
        return .{ .mul = from / common, .div = to / common };
    }
};

test "cast strides preserve every byte and reject partial elements" {
    for (0..17) |from| for (1..17) |to| {
        const scale = try Stride.cast(@intCast(from), @intCast(to), false);
        for (0..33) |n| {
            const bytes = n * from;
            try testing.expectEqual(bytes % to == 0, n % scale.div == 0);
            if (bytes % to == 0) try testing.expectEqual(bytes / to, n / scale.div * scale.mul);
        }
    };
    try testing.expectEqualDeep(Stride{ .mul = 1, .div = 1 }, try Stride.cast(0, 0, true));
    try testing.expectError(error.TypeMismatch, Stride.cast(0, 0, false));
    try testing.expectError(error.TypeMismatch, Stride.cast(1, 0, false));
}

/// A runtime index proves only the stride. A known positive offset also
/// rules out address zero for valid, non-wrapping pointer arithmetic.
pub const Offset = struct {
    alignment: ?std.mem.Alignment,
    allow_zero: bool,

    pub fn at(base: Offset, stride: u32, index: ?Int.Literal) Offset {
        if (index == 0 or stride == 0) return base;
        return .{
            .alignment = if (base.alignment) |a| @fromBackingInt(@intCast(@min(@backingInt(a), @ctz(index orelse 1) + @ctz(stride)))) else null,
            .allow_zero = base.allow_zero and index == null,
        };
    }
};

test "address peers preserve zero and const independently of order" {
    try testing.expectEqual(Passing.zero_read_only, try Passing.read_only.addressPeer(.zero_writable));
    try testing.expectEqual(Passing.zero_read_only, try Passing.zero_writable.addressPeer(.read_only));
    try testing.expectEqual(Passing.zero_many, try Passing.zero_mutable_many.addressPeer(.many_z));
    try testing.expectError(error.TypeMismatch, Passing.zero_writable.addressPeer(.zero_many));
}

test "optional address views can add const or volatile and drop a sentinel" {
    for ([_][2]Passing{
        .{ .writable, .read_only },
        .{ .writable, .volatile_writable },
        .{ .volatile_writable, .volatile_read_only },
        .{ .mutable_many_z, .mutable_many },
        .{ .zero_mutable_many_z, .zero_many_z },
        .{ .mutable_c, .c },
    }) |pair| {
        const src, const dest = pair;
        try src.checkOptionalQualifiers(dest, false);
        try testing.expectError(error.TypeMismatch, dest.checkOptionalQualifiers(src, false));
    }
    // Both have room for a present zero, but only one is a C pointer.
    try testing.expectError(error.TypeMismatch, Passing.zero_many.checkOptionalQualifiers(.c, false));
    try testing.expectError(error.TypeMismatch, Passing.c.checkOptionalQualifiers(.zero_many, false));
}

test "optional coercion cannot reinterpret the null tag" {
    inline for (.{ *u8, *allowzero u8, [*]u8, [*]allowzero u8, @Pointer(.c, .{}, u8, null) }, .{
        Passing.writable, Passing.zero_writable, Passing.mutable_many, Passing.zero_mutable_many, Passing.mutable_c,
    }) |P, mode| {
        try testing.expectEqual(@sizeOf(?P) > @sizeOf(P), mode.optionalTagged(false));
        try testing.expectEqual(@sizeOf(??P) > @sizeOf(P), mode.optionalTagged(true));
    }
    try testing.expectError(error.TypeMismatch, Passing.writable.checkOptionalQualifiers(.zero_writable, false));
    try testing.expectError(error.TypeMismatch, Passing.zero_writable.checkOptionalQualifiers(.writable, false));
    try Passing.writable.checkOptionalQualifiers(.zero_writable, true);
}

test "C slot views preserve legal reads and writes independently" {
    try testing.expect(Passing.mutable_many.canViewSlot(.c, false));
    try testing.expect(!Passing.mutable_many.canViewSlot(.mutable_c, true));
    try testing.expect(!Passing.many.canViewSlot(.mutable_c, false));
    try testing.expect(!Passing.c.canViewSlot(.many, false));
    try testing.expect(Passing.mutable_c.canViewSlot(.zero_mutable_many, true));
    try testing.expect(!Passing.mutable_c.canViewSlot(.zero_many, true));
}

test "only C pointers absorb null without an optional, even with allowzero" {
    const MutableC = @Pointer(.c, .{}, u8, null);
    const ConstC = @Pointer(.c, .{ .@"const" = true }, u8, null);
    inline for (.{ MutableC, ConstC, [*]allowzero u8, *allowzero u8, []u8 }) |P| {
        const p: P = undefined;
        const T = @TypeOf(p, null);
        try testing.expect(T == @TypeOf(null, p));
        try testing.expect(switch (nullPeer(@typeInfo(P).pointer.size)) {
            .zero_address => T == P,
            .optional => T == ?P,
        });
    }
}

test "C address peers match Zig in both orders" {
    const MutableC = @Pointer(.c, .{}, u8, null);
    const ConstC = @Pointer(.c, .{ .@"const" = true }, u8, null);
    inline for (.{ MutableC, ConstC }, .{ Passing.mutable_c, Passing.c }) |C, c| {
        inline for (.{
            .{ *u8, Passing.writable },
            .{ *const u8, Passing.read_only },
            .{ [*]u8, Passing.mutable_many },
            .{ [*]const u8, Passing.many },
            .{ [*:0]u8, Passing.mutable_many_z },
            .{ *allowzero u8, Passing.zero_writable },
            .{ MutableC, Passing.mutable_c },
            .{ ConstC, Passing.c },
        }) |case| {
            const P, const p = case;
            const T = @TypeOf(@as(C, undefined), @as(P, undefined));
            const expected: Passing = if (T == MutableC) .mutable_c else if (T == ConstC) .c else @compileError("unexpected C peer");
            try testing.expectEqual(expected, try c.addressPeer(p));
            try testing.expectEqual(expected, try p.addressPeer(c));
        }
    }
    try testing.expectError(error.UnsupportedSignature, Passing.mutable_c.addressPeer(.volatile_writable));
    try testing.expectError(error.TypeMismatch, Passing.slice.addressPeer(.c));
}

test "offset proofs match Zig element pointer types" {
    const p: [*]allowzero align(16) u32 = @ptrFromInt(0);
    var i: usize = 0;
    _ = &i;
    const base: Offset = .{ .alignment = .@"16", .allow_zero = true };
    inline for (.{ @TypeOf(&p[0]), @TypeOf(&p[1]), @TypeOf(&p[2]), @TypeOf(&p[i]) }, .{ 0, 1, 2, null }) |T, index| {
        const attrs = @typeInfo(T).pointer.attrs;
        try testing.expectEqualDeep(Offset{ .alignment = .fromByteUnits(attrs.@"align".?), .allow_zero = attrs.@"allowzero" }, base.at(4, index));
    }
}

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
        .{ []u0, .mutable_slice },                     .{ [*]const u0, .many },
        .{ []u32, .mutable_slice },                    .{ []const u32, .slice },
        .{ [:0]u32, .mutable_slice_z },                .{ [:0]const u32, .slice_z },
        .{ [*]u32, .mutable_many },                    .{ [*]const u32, .many },
        .{ MutableC, .mutable_c },                     .{ ConstC, .c },
        .{ [*:0]u32, .mutable_many_z },                .{ [*:0]const u32, .many_z },
        .{ [*:0]allowzero u32, .zero_mutable_many_z }, .{ [*:0]allowzero const u32, .zero_many_z },
    }) |case| {
        const T, const expected = case;
        const base = @typeInfo(T).pointer;
        inline for (.{ null, 1, 4, 16 }) |explicit| {
            const P = @Pointer(base.size, .{ .@"const" = base.attrs.@"const", .@"align" = explicit, .@"allowzero" = base.attrs.@"allowzero" }, base.child, base.sentinel());
            const ptr = @typeInfo(P).pointer;
            const child = try Int.init(.unsigned, @bitSizeOf(ptr.child));
            const align_attr: ?std.mem.Alignment = if (ptr.attrs.@"align") |a| .fromByteUnits(a) else null;
            const info = try Info.init(child, ptr.size, .{ .is_const = ptr.attrs.@"const", .is_volatile = ptr.attrs.@"volatile", .allow_zero = ptr.attrs.@"allowzero", .alignment = align_attr }, if (ptr.sentinel()) |bits| bits else null);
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

test "ordinary pointers exclude other passing modes, sizes and non-scalar integers" {
    const child = try Int.init(.signed, 16);
    for ([_]Passing{ .value, .minimal, .many_string, .slice_string, .const_array, .mutable_array, .array_value, .read_only, .writable }) |mode| {
        try testing.expectError(error.UnsupportedSignature, Info.fromPassing(child, mode, null));
    }
    try testing.expectError(error.UnsupportedSignature, Info.init(child, .one, .{ .is_const = true, .is_volatile = false, .allow_zero = false }, null));
    try testing.expectError(error.UnsupportedSignature, Info.fromPassing(try Int.init(.unsigned, 0), .c, null));
    try testing.expectError(error.UnsupportedSignature, Info.fromPassing(try Int.init(.unsigned, 65), .mutable_slice, null));
}

test "integer pointers use the padded storage alignment without widening their child" {
    inline for (.{ u1, i9, u24, i33, u63 }) |T| {
        const child = try Int.init(@typeInfo(T).int.signedness, @bitSizeOf(T));
        const info = try Info.fromPassing(child, .mutable_slice, null);
        try testing.expectEqual(@alignOf(T), info.alignment());
        try testing.expectEqual(child, info.child);
    }
}
