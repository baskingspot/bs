//! Fixed-width Zig integers and resolved ABI layouts.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const builtin = @import("builtin");

pub const Extrema = @import("Extrema.zig");
pub const Transfer = @import("Transfer.zig");

/// Eligibility after peer resolution. A vector uses its lane's rule. Null
/// tests inspect presence alone; comparing payloads needs child equality.
pub const Comparison = enum {
    number,
    c_pointer,
    pointer,
    boolean,
    function,
    type_value,
    void_value,
    enumeration,
    error_set,
    packed_record,
    record,
    slice,
    array,

    pub fn allows(kind: Comparison, op: std.math.CompareOperator, optional: bool) bool {
        const equality = op == .eq or op == .neq;
        if (optional and !equality) return false;
        return switch (kind) {
            .number, .c_pointer => true,
            .pointer, .boolean, .function, .type_value, .void_value, .enumeration, .error_set, .packed_record => equality,
            .record, .slice, .array => false,
        };
    }
};

test "comparison eligibility distinguishes ordering, equality and incomparable payloads" {
    for (std.enums.values(std.math.CompareOperator)) |op| {
        const equality = op == .eq or op == .neq;
        try testing.expect(Comparison.number.allows(op, false));
        try testing.expect(Comparison.c_pointer.allows(op, false));
        try testing.expectEqual(equality, Comparison.number.allows(op, true));
        for ([_]Comparison{ .pointer, .boolean, .function, .type_value, .void_value, .enumeration, .error_set, .packed_record }) |kind|
            try testing.expectEqual(equality, kind.allows(op, false));
        for ([_]Comparison{ .record, .slice, .array }) |kind| {
            try testing.expect(!kind.allows(op, false));
            try testing.expect(!kind.allows(op, true));
        }
    }
}

test {
    _ = Extrema;
    _ = Transfer;
}

pub fn declaredAlignment(n: Int.Literal) !std.mem.Alignment {
    const bytes = std.math.cast(u29, n) orelse return error.OutOfRange;
    if (bytes == 0) return error.ZeroAlignment;
    if (!std.math.isPowerOfTwo(bytes)) return error.NonPowerOfTwo;
    return .fromByteUnits(bytes);
}

test "declared alignment coerces to u29 before checking the byte count" {
    try testing.expectError(error.OutOfRange, declaredAlignment(-1));
    try testing.expectError(error.ZeroAlignment, declaredAlignment(0));
    try testing.expectError(error.NonPowerOfTwo, declaredAlignment(3));
    try testing.expectError(error.OutOfRange, declaredAlignment(1 << 29));
    for (0..29) |shift| {
        const n = @as(u32, 1) << @intCast(shift);
        try testing.expectEqual(n, (try declaredAlignment(n)).toByteUnits());
    }
}

pub const NumericCast = enum {
    float_cast,
    float_from_int,
    int_from_float,
    int_cast,
    truncate,

    pub const Kind = union(enum) { integer: Int, float, comptime_int, comptime_float, other };
    pub const Issue = union(enum) { result: []const u8, operand: []const u8, signedness, runtime_cast, needs_int, needs_float };

    pub fn result(op: NumericCast, to: Kind) ?[]const u8 {
        return switch (op) {
            .int_cast, .truncate, .int_from_float => if (to == .integer or to == .comptime_int) null else if (op == .int_from_float) "integer result type" else "integer or vector",
            .float_cast, .float_from_int => if (to == .float or to == .comptime_float) null else if (op == .float_cast) "float or vector type" else "float result type",
        };
    }

    pub fn check(op: NumericCast, to: Kind, from: Kind, known: bool) ?Issue {
        if (op.result(to)) |expected| return .{ .result = expected };
        switch (op) {
            .int_cast, .truncate, .float_from_int => {
                if (from != .integer and from != .comptime_int)
                    return .{ .operand = if (op == .float_from_int) "integer type" else "integer or vector" };
                if (op == .truncate and to == .integer and from == .integer and !from.integer.canTruncateTo(to.integer)) return .signedness;
            },
            // An untyped integer literal can be used directly as a float.
            .float_cast, .int_from_float => if (from != .float and from != .comptime_float and from != .comptime_int)
                return .{ .operand = if (op == .float_cast) "float or vector type" else "float type" },
        }
        if (known) return null;
        if (to == .comptime_int) return if (op == .int_cast) .runtime_cast else .needs_int;
        if (to == .comptime_float) return if (op == .float_cast) .runtime_cast else .needs_float;
        return null;
    }
};

test "numeric casts check the result before the operand and preserve comptime requirements" {
    const Cast = NumericCast;
    const unsigned: Cast.Kind = .{ .integer = .usize };
    const signed: Cast.Kind = .{ .integer = .isize };
    try testing.expectEqualStrings("integer result type", Cast.check(.int_from_float, .float, unsigned, false).?.result);
    try testing.expectEqualStrings("float or vector type", Cast.check(.float_cast, .comptime_float, unsigned, true).?.operand);
    try testing.expect(Cast.check(.float_cast, .float, .comptime_int, true) == null);
    try testing.expect(Cast.check(.float_cast, .comptime_float, .float, false).? == .runtime_cast);
    try testing.expect(Cast.check(.int_from_float, .comptime_int, .float, false).? == .needs_int);
    try testing.expect(Cast.check(.float_from_int, .comptime_float, unsigned, false).? == .needs_float);
    try testing.expect(Cast.check(.float_from_int, .comptime_float, unsigned, true) == null);
    try testing.expect(Cast.check(.int_from_float, unsigned, .float, false) == null);
    try testing.expect(Cast.check(.truncate, .comptime_int, signed, false).? == .needs_int);
    try testing.expect(Cast.check(.int_cast, .comptime_int, signed, false).? == .runtime_cast);
    for ([_]bool{ false, true }) |known| {
        try testing.expect(Cast.check(.int_cast, unsigned, signed, known) == null);
        try testing.expect(Cast.check(.truncate, unsigned, signed, known).? == .signedness);
        try testing.expect(Cast.check(.truncate, signed, unsigned, known).? == .signedness);
        try testing.expect(Cast.check(.truncate, .{ .integer = try Int.init(.unsigned, 0) }, signed, known) == null);
    }
}

pub const Unary = enum {
    negate,
    negate_wrap,
    bit_not,
    bit_count,
    bool_not,

    pub const Lane = enum { signed, unsigned, comptime_int, float, boolean, other };
    pub const Issue = enum { negation, wrapping_float, bitwise, integer, integer_vector, boolean, expected_bool };

    pub fn check(op: Unary, lane: Lane, vector: bool) ?Issue {
        return switch (op) {
            .negate, .negate_wrap => switch (lane) {
                .signed, .comptime_int => null,
                .float => if (op == .negate_wrap) .wrapping_float else null,
                .unsigned => if (op == .negate_wrap) null else .negation,
                .boolean, .other => .negation,
            },
            .bit_not => switch (lane) {
                .signed, .unsigned, .boolean => null,
                else => .bitwise,
            },
            .bit_count => switch (lane) {
                .signed, .unsigned => null,
                else => if (vector) .integer_vector else .integer,
            },
            .bool_not => if (lane == .boolean) null else if (vector) .boolean else .expected_bool,
        };
    }
};

test "unary operators check lane types; only scalar ! coerces to bool" {
    for ([_]bool{ false, true }) |vector| {
        try testing.expectEqual(.negation, Unary.negate.check(.unsigned, vector));
        try testing.expectEqual(null, Unary.negate_wrap.check(.unsigned, vector));
        try testing.expectEqual(null, Unary.negate.check(.signed, vector));
        try testing.expectEqual(null, Unary.negate.check(.float, vector));
        try testing.expectEqual(.wrapping_float, Unary.negate_wrap.check(.float, vector));
        try testing.expectEqual(.negation, Unary.negate_wrap.check(.other, vector));
        try testing.expectEqual(.bitwise, Unary.bit_not.check(.float, vector));
        try testing.expectEqual(null, Unary.bit_not.check(.boolean, vector));
        try testing.expectEqual(null, Unary.bool_not.check(.boolean, vector));
    }
    try testing.expectEqual(.bitwise, Unary.bit_not.check(.comptime_int, false));
    try testing.expectEqual(.integer, Unary.bit_count.check(.float, false));
    try testing.expectEqual(.integer_vector, Unary.bit_count.check(.boolean, true));
    try testing.expectEqual(null, Unary.bit_count.check(.signed, true));
    try testing.expectEqual(.expected_bool, Unary.bool_not.check(.unsigned, false));
    try testing.expectEqual(.boolean, Unary.bool_not.check(.unsigned, true));
}

pub const Layout = struct {
    size: u32,
    alignment: u32,

    /// Count includes the sentinel, if any. Element size already includes tail padding.
    pub fn array(element: Layout, count: u64) error{ Overflow, InvalidAlignment }!Layout {
        if (@popCount(element.alignment) != 1) return error.InvalidAlignment;
        const size = std.math.cast(u32, @as(u96, element.size) * count) orelse return error.Overflow;
        return .{ .size = size, .alignment = element.alignment };
    }

    // Zig 0.17.1 stage2_x86_64, baseline CPU. Only bool packs bits;
    // even u1 occupies a whole byte per lane before register padding.
    pub fn vector(len: u32, lane: union(enum) { boolean, numeric: u16 }) error{Overflow}!Layout {
        const bytes: u64 = switch (lane) {
            .boolean => @divCeil(len, 8),
            .numeric => |bits| blk: {
                if (bits == 0) break :blk 0;
                const raw = @divCeil(@as(u32, bits), 8);
                const stride = if (raw < 16) std.math.ceilPowerOfTwoAssert(u32, raw) else std.mem.alignForward(u32, raw, 16);
                break :blk @as(u64, stride) * len;
            },
        };
        if (bytes == 0) return .{ .size = 0, .alignment = 1 };
        const alignment = if (lane == .boolean and bytes < 16) std.math.ceilPowerOfTwoAssert(u32, @intCast(bytes)) else 16;
        return .{ .size = std.math.cast(u32, std.mem.alignForward(u64, bytes, alignment)) orelse return error.Overflow, .alignment = alignment };
    }

    pub fn slice(target: *const std.Target) Layout {
        const bits = target.ptrBitWidth();
        return .{ .size = @divExact(bits, 8) * 2, .alignment = std.zig.target.intAlignment(target, bits) };
    }

    pub const Order = enum { auto, @"extern", tuple };
    const local_capacity = 32;

    /// Auto layout promises only the declared field alignment. Extern
    /// offsets also expose stronger guarantees from the parent pointer.
    pub fn fieldPointer(parent: Layout, order: Order, base: ?std.mem.Alignment, offset: u32, natural: u32, explicit: ?std.mem.Alignment) ?std.mem.Alignment {
        const bytes = if (base) |a| a.toByteUnits() else parent.alignment;
        if (order == .@"extern") {
            const actual = std.math.gcd(bytes, @as(usize, offset));
            if (base == null and explicit == null and actual == natural) return null;
            return .fromByteUnits(actual);
        }
        if (bytes < (if (explicit) |a| a.toByteUnits() else natural)) return .fromByteUnits(bytes);
        return explicit;
    }

    /// The presence byte follows the padded child. Children with a null
    /// niche and uninhabited children need no additional storage.
    pub fn withPresence(child: Layout, separate: bool) error{Overflow}!Layout {
        if (!separate) return child;
        return .{ .size = try std.math.add(u32, child.size, child.alignment), .alignment = child.alignment };
    }

    pub const UnionPayload = struct {
        extent: Layout = .{ .size = 0, .alignment = 1 },
        inhabited: usize = 0,

        /// Include void, but skip noreturn. An explicit alignment replaces
        /// the field's natural alignment without changing its byte size.
        pub fn add(payload: *UnionPayload, field: Layout, explicit: ?std.mem.Alignment) void {
            const alignment: u32 = if (explicit) |a| @intCast(a.toByteUnits()) else field.alignment;
            payload.extent.size = @max(payload.extent.size, field.size);
            payload.extent.alignment = @max(payload.extent.alignment, alignment);
            payload.inhabited += 1;
        }

        pub fn finish(payload: UnionPayload, target: *const std.Target, auto: bool, declared: usize, backing: ?Int) !Union {
            return unionStorage(payload.extent, try payload.tagLayout(target, auto, declared, backing));
        }

        pub fn tagLayout(payload: UnionPayload, target: *const std.Target, auto: bool, declared: usize, backing: ?Int) !?Layout {
            if (!auto or payload.inhabited < 2) return null;
            // Discriminants retain their original numbers across noreturn arms.
            const tag = backing orelse try Int.init(.unsigned, std.math.log2_int_ceil(usize, declared));
            return .{ .size = tag.abiSize(target), .alignment = tag.abiAlignment(target) };
        }
    };

    pub const Union = struct { layout: Layout, payload_offset: u32, tag_offset: ?u32 };

    /// The largest field and the most aligned field may differ. Don't
    /// round the payload until the Debug safety tag has been placed.
    pub fn unionStorage(payload: Layout, tag: ?Layout) error{ Overflow, InvalidAlignment }!Union {
        if (@popCount(payload.alignment) != 1) return error.InvalidAlignment;
        const t = tag orelse Layout{ .size = 0, .alignment = 1 };
        if (@popCount(t.alignment) != 1) return error.InvalidAlignment;
        const alignment = @max(payload.alignment, t.alignment);
        const end = @as(u64, payload.size) + t.size;
        const size = std.math.cast(u32, std.mem.alignForward(u64, end, alignment)) orelse return error.Overflow;
        const tag_first = t.alignment >= payload.alignment;
        return .{
            .layout = .{ .size = size, .alignment = alignment },
            .payload_offset = if (tag_first) t.size else 0,
            .tag_offset = if (tag == null) null else if (tag_first) 0 else payload.size,
        };
    }

    pub const ErrorUnion = struct { layout: Layout, error_offset: u32, payload_offset: u32 };

    /// Unlike a tagged union, an error union puts the payload first on a tie.
    pub fn errorUnion(payload: Layout, code: Layout) !ErrorUnion {
        const code_first = code.alignment > payload.alignment;
        const fields = if (code_first) [2]Layout{ code, payload } else [2]Layout{ payload, code };
        var offsets: [2]u32 = undefined;
        const layout = try structure(.@"extern", &fields, &offsets);
        return .{ .layout = layout, .error_offset = if (code_first) 0 else offsets[1], .payload_offset = if (code_first) offsets[1] else 0 };
    }

    /// Number of u32 slots, including scratch for large auto structs.
    pub fn storageLen(order: Order, count: u32) usize {
        return if (order == .auto and count > local_capacity) 2 * @as(usize, count) else count;
    }

    /// Pass fields with resolved alignments in declaration order. Omit comptime
    /// fields for records; retain zero-size placeholders for tuples.
    /// On success storage[0..fields.len] contains byte offsets in that same order.
    pub fn structure(order: Order, fields: []const Layout, storage: []u32) error{ Overflow, NoSpaceLeft, InvalidAlignment }!Layout {
        const count = std.math.cast(u32, fields.len) orelse return error.Overflow;
        if (storage.len < storageLen(order, count)) return error.NoSpaceLeft;
        var local: [local_capacity]u32 = undefined;
        const indices = if (order == .auto) blk: {
            const indices = if (count <= local.len) local[0..count] else storage[count..][0..count];
            for (indices, 0..) |*index, i| index.* = @intCast(i);
            // Zig 0.17.1 uses this unstable sort. Declaration order is not a tie-breaker.
            std.mem.sortUnstable(u32, indices, fields, greaterAlignment);
            break :blk indices;
        } else null;

        var alignment: u32 = 1;
        var empty_alignment: u32 = 1;
        var end: u64 = 0;
        for (0..count) |i| {
            const index = if (indices) |sorted| sorted[i] else i;
            const field = fields[index];
            if (@popCount(field.alignment) != 1) return error.InvalidAlignment;
            if (order == .tuple and field.size == 0) {
                // A [0]T can raise @alignOf without affecting tail padding.
                empty_alignment = @max(empty_alignment, field.alignment);
                storage[index] = 0;
                continue;
            }
            alignment = @max(alignment, field.alignment);
            const offset = std.mem.alignForward(u64, end, field.alignment);
            storage[index] = std.math.cast(u32, offset) orelse return error.Overflow;
            end = offset + field.size;
        }
        const size = std.math.cast(u32, std.mem.alignForward(u64, end, alignment)) orelse return error.Overflow;
        return .{ .size = size, .alignment = @max(alignment, empty_alignment) };
    }

    fn greaterAlignment(fields: []const Layout, a: u32, b: u32) bool {
        return fields[a].alignment > fields[b].alignment;
    }
};

fn native(comptime T: type) Layout {
    return .{ .size = @sizeOf(T), .alignment = @alignOf(T) };
}

test "error union stride and code placement across the alignment tie" {
    inline for (.{ void, u8, u16, anyerror!noreturn, u64 }, .{ 0, 0, 2, 2, 8 }) |T, offset| {
        const result = try Layout.errorUnion(native(T), native(anyerror));
        try testing.expectEqual(native(anyerror!T), result.layout);
        try testing.expectEqual(offset, result.error_offset);
        if (T != void) try testing.expectEqual(if (T == u8) 2 else 0, result.payload_offset);
    }
}

test "optional storage follows the padded payload unless null fits" {
    inline for (.{ void, [0]u64, struct { a: u32, b: u8 }, *allowzero u8, ?*u8 }) |Child| {
        try testing.expectEqual(native(?Child), try native(Child).withPresence(true));
    }
    inline for (.{ *u8, []u8, anyerror }) |Child| {
        try testing.expectEqual(native(?Child), try native(Child).withPresence(false));
    }
    try testing.expectEqual(native(?noreturn), try native(u0).withPresence(false));
    const full: Layout = .{ .size = std.math.maxInt(u32), .alignment = 1 };
    try testing.expectError(error.Overflow, full.withPresence(true));
    try testing.expectEqual(full, try full.withPresence(false));
}

test "union storage distinguishes void from noreturn and honors explicit tag width" {
    var payload: Layout.UnionPayload = .{};
    payload.add(native(void), null);
    const single = try payload.finish(&builtin.target, true, 2, null);
    try testing.expectEqual(native(union(enum) { dead: noreturn, live: void }), single.layout);
    try testing.expectEqual(null, single.tag_offset);
    payload.add(native(void), null);
    try testing.expectEqual(native(union(enum) { a, b }), (try payload.finish(&builtin.target, true, 2, null)).layout);
    const wide = try payload.finish(&builtin.target, true, 2, try Int.init(.unsigned, 16));
    try testing.expectEqual(native(union(enum(u16)) { a, b }), wide.layout);
}

test "union storage replaces natural field alignment in either direction" {
    inline for (.{ 1, 16 }) |alignment| {
        const U = union(enum) { a: u64 align(alignment), b: u8 };
        var value: U = .{ .a = 42 };
        var payload: Layout.UnionPayload = .{};
        payload.add(native(u64), .fromByteUnits(alignment));
        payload.add(native(u8), null);
        const result = try payload.finish(&builtin.target, true, 2, null);
        try testing.expectEqual(native(U), result.layout);
        try testing.expectEqual(@intFromPtr(&value.a) - @intFromPtr(&value), result.payload_offset);
    }
}

test "Debug union tag placement and final stride" {
    var payload: Layout.UnionPayload = .{};
    payload.add(native([9]u8), null);
    payload.add(native(u32), null);
    const ordinary = try payload.finish(&builtin.target, true, 2, null);
    try testing.expectEqual(native(union { a: [9]u8, b: u32 }), ordinary.layout);
    try testing.expectEqual(9, ordinary.tag_offset.?);
    try testing.expectEqual(0, ordinary.payload_offset);
    const external = try payload.finish(&builtin.target, false, 2, null);
    try testing.expectEqual(native(extern union { a: [9]u8, b: u32 }), external.layout);
    try testing.expectEqual(null, external.tag_offset);
    const tie = try Layout.unionStorage(native(u8), native(u8));
    try testing.expectEqual(native(union { a: u8, b: u8 }), tie.layout);
    try testing.expectEqual(0, tie.tag_offset.?);
    try testing.expectEqual(1, tie.payload_offset);
    try testing.expectError(error.Overflow, Layout.unionStorage(.{ .size = std.math.maxInt(u32), .alignment = 1 }, native(u8)));
}

test "baseline Debug vector storage matches Zig at byte and register boundaries" {
    if (builtin.zig_backend == .stage2_x86_64 and !builtin.cpu.has(.x86, .avx)) {
        inline for (.{ bool, u0, u1, i13, f32, f80, u129 }) |Lane| {
            inline for (.{ 0, 1, 8, 9, 16, 17, 64, 65, 128, 129 }) |n| {
                try testing.expectEqual(native(@Vector(n, Lane)), try Layout.vector(n, if (Lane == bool) .boolean else .{ .numeric = @bitSizeOf(Lane) }));
            }
        }
    }
    try testing.expectEqual(Layout{ .size = 48, .alignment = 16 }, try Layout.vector(33, .{ .numeric = 1 }));
    try testing.expectError(error.Overflow, Layout.vector(std.math.maxInt(u32), .{ .numeric = 8 }));
}

fn checkStructure(comptime T: type) !void {
    const info = @typeInfo(T).@"struct";
    const order: Layout.Order = if (info.is_tuple) .tuple else if (info.layout == .auto) .auto else .@"extern";
    var fields: [info.field_names.len]Layout = undefined;
    inline for (&fields, info.field_types, info.field_attrs) |*field, F, attrs| {
        field.* = if (attrs.@"comptime") native(void) else .{ .size = @sizeOf(F), .alignment = attrs.@"align" orelse @alignOf(F) };
    }
    var storage: [Layout.storageLen(order, fields.len)]u32 = undefined;
    if (storage.len != 0) try testing.expectError(error.NoSpaceLeft, Layout.structure(order, &fields, storage[0 .. storage.len - 1]));
    try testing.expectEqual(native(T), try Layout.structure(order, &fields, &storage));
    inline for (info.field_names, info.field_attrs, 0..) |name, attrs, i| {
        if (!attrs.@"comptime") try testing.expectEqual(@offsetOf(T, name), storage[i]);
    }
}

test "field borrows retain explicit alignment and respect a weaker parent" {
    inline for (.{
        struct { x: u8 align(64), y: u32 align(1), z: u16 align(2), k: u64 },
        extern struct { x: u8 align(64), y: u32 align(1), z: u16 align(2), k: u64 },
    }) |T| {
        try checkStructure(T);
        const info = @typeInfo(T).@"struct";
        inline for (.{ *T, *align(1) T }) |P| {
            var value: T = undefined;
            const ptr: P = &value;
            const base: ?std.mem.Alignment = if (@typeInfo(P).pointer.attrs.@"align") |a| .fromByteUnits(a) else null;
            inline for (info.field_names, info.field_types, info.field_attrs) |name, F, attrs| {
                const explicit: ?std.mem.Alignment = if (attrs.@"align") |a| .fromByteUnits(a) else null;
                const expected = @typeInfo(@TypeOf(&@field(ptr, name))).pointer.attrs.@"align";
                const actual = native(T).fieldPointer(if (info.layout == .auto) .auto else .@"extern", base, @offsetOf(T, name), @alignOf(F), explicit);
                try testing.expectEqual(expected, if (actual) |a| a.toByteUnits() else null);
            }
        }
    }
}

test "union field pointer alignment matches native Zig across layouts" {
    inline for (.{ union { x: u16, y: u64 }, union(enum) { x: u16, y: u64 }, extern union { x: u16, y: u64 }, packed union { x: u16 } }) |U| {
        var value: U align(64) = .{ .x = 1 };
        inline for (.{ *U, *align(1) U, *align(2) U, *align(64) U }) |P| {
            const ptr: P = &value;
            const base: ?std.mem.Alignment = if (@typeInfo(P).pointer.attrs.@"align") |a| .fromByteUnits(a) else null;
            const expected = @typeInfo(@TypeOf(&ptr.x)).pointer.attrs.@"align";
            const actual = native(U).fieldPointer(if (@typeInfo(U).@"union".layout == .auto) .auto else .@"extern", base, 0, @alignOf(u16), null);
            try testing.expectEqual(expected, if (actual) |a| a.toByteUnits() else null);
        }
    }
}

test "struct sizes, alignments and declaration offsets match native Zig" {
    try checkStructure(struct {});
    try checkStructure(struct { u8, comptime u64 = 9, u32, void, u8 });
    try checkStructure(@Tuple(&.{ u8, [0]u64, u16, u0 }));
    try checkStructure(struct { a: void, b: [0]u64, c: u0 });
    try checkStructure(struct { a: u8, b: u64, c: [3]u8, d: u16, e: void, f: []u8 });
    try checkStructure(struct { a: u8 align(8), b: u32, c: [0]u16, d: u8 });
    try checkStructure(extern struct { a: u8, b: u64, c: [3]u8, d: u16, e: u8 });
    try checkStructure(extern struct { a: u8, b: [0]u64, c: u8 });
    // Cross PDQ's insertion-sort threshold with many equal alignments.
    try checkStructure(struct {
        a: u8,
        b: u64,
        c: u32,
        d: u16,
        e: u8,
        f: u64,
        g: u32,
        h: u16,
        i: u8,
        j: u64,
        k: u32,
        l: u16,
        m: u8,
        n: u64,
        o: u32,
        p: u16,
        q: u8,
        r: u64,
        s: u32,
        t: u16,
        u: u8,
        v: u64,
        w: u32,
        x: u16,
        y: u8,
        z: u64,
        aa: u32,
        ab: u16,
        ac: u8,
        ad: u64,
        ae: u32,
        af: u16,
        ag: [0]u64,
    });
}

test "arrays preserve stride and slices use the target pointer ABI" {
    inline for (.{ u0, u24, u64, extern struct { a: u32, b: u8 } }) |T| {
        try testing.expectEqual(native([0]T), try native(T).array(0));
        try testing.expectEqual(native([7]T), try native(T).array(7));
        try testing.expectEqual(native([]T), Layout.slice(&builtin.target));
    }
}

test "checked layout rejects invalid alignments and exhausted byte offsets" {
    const max = std.math.maxInt(u32);
    const full = try native(u8).array(max);
    try testing.expectEqual(max, full.size);
    try testing.expectEqual(0, (try native(void).array(std.math.maxInt(u64))).size);
    try testing.expectError(error.Overflow, native(u64).array(1 << 61));
    var offsets: [2]u32 = undefined;
    try testing.expectEqual(full, try Layout.structure(.auto, &.{ full, native(void) }, &offsets));
    try testing.expectEqual(max, offsets[1]);
    try testing.expectError(error.Overflow, Layout.structure(.auto, &.{ full, native(u8) }, &offsets));
    try testing.expectError(error.Overflow, Layout.structure(.@"extern", &.{ full, native([0]u16) }, &offsets));
    try testing.expectError(error.Overflow, Layout.structure(.auto, &.{ native([0]u16), full }, &offsets));
    for ([_]u32{ 0, 3 }) |alignment| {
        const bad: Layout = .{ .size = 0, .alignment = alignment };
        try testing.expectError(error.InvalidAlignment, bad.array(0));
        try testing.expectError(error.InvalidAlignment, Layout.structure(.auto, &.{bad}, &offsets));
    }
}

/// Negative values denote signed types. Outside Zig's width range, each
/// named integer has its own identity, paired with its unsigned counterpart.
pub const Int = enum(i18) {
    isize = -65536,
    usize = 65536,
    c_short = -65537,
    c_ushort = 65537,
    c_int = -65538,
    c_uint = 65538,
    c_long = -65539,
    c_ulong = 65539,
    c_longlong = -65540,
    c_ulonglong = 65540,
    c_char = -65541,
    _,

    pub fn init(sign: std.lang.Signedness, width: u32) error{InvalidWidth}!Int {
        if (width > std.math.maxInt(u16) or (width == 0 and sign == .signed)) return error.InvalidWidth;
        const n: i17 = @intCast(width);
        return @fromBackingInt(if (sign == .signed) -n else n);
    }

    pub fn signedness(t: Int) std.lang.Signedness {
        return if (@backingInt(t) < 0) .signed else .unsigned;
    }

    pub fn bits(t: Int) u16 {
        // x86_64-linux LP64, including signed plain char, regardless of host.
        return switch (t) {
            .c_char => 8,
            .c_short, .c_ushort => 16,
            .c_int, .c_uint => 32,
            .isize, .usize, .c_long, .c_ulong, .c_longlong, .c_ulonglong => 64,
            else => @intCast(@abs(@backingInt(t))),
        };
    }

    pub fn magnitude(t: Int) Int {
        // Zig has no c_uchar. @abs(c_char) yields u8.
        if (t == .c_char) return init(.unsigned, 8) catch unreachable;
        return @fromBackingInt(@as(i18, @intCast(@abs(@backingInt(t)))));
    }

    /// Private calls carry the low word first and extend the high word
    /// according to the logical integer's signedness.
    pub fn isWordPair(t: Int) bool {
        return t.bits() > 64 and t.bits() <= 128;
    }

    pub fn shiftCount(t: Int) Int {
        return Int.init(.unsigned, std.math.log2_int_ceil(u16, @max(1, t.bits()))) catch unreachable;
    }

    /// Unlike a shift amount, a bit count can equal the input width.
    pub fn bitCount(t: Int) Int {
        return Int.init(.unsigned, @bitSizeOf(u16) - @clz(t.bits())) catch unreachable;
    }

    // A sign and one guard bit beyond u128 let 1 << 128 reach the range check.
    pub const Literal = i130;

    pub fn maximum(t: Int) Literal {
        assert(t.bits() <= 128);
        return (@as(Literal, 1) << @intCast(t.bits() - @intFromBool(t.signedness() == .signed))) - 1;
    }

    pub fn fits(t: Int, value: Literal) bool {
        if (value < 0 and t.signedness() == .unsigned) return false;
        // Complement negatives to count only the bits below the sign extension.
        const payload = if (value < 0) ~value else value;
        return @bitSizeOf(Literal) - @clz(payload) + @intFromBool(t.signedness() == .signed) <= t.bits();
    }

    /// True when every source value is representable without a runtime check.
    pub fn canCoerceTo(src: Int, dst: Int) bool {
        if (src.signedness() == dst.signedness()) return src.bits() <= dst.bits();
        return src.signedness() == .unsigned and src.bits() < dst.bits();
    }

    pub fn canTruncateTo(src: Int, dst: Int) bool {
        return dst.bits() == 0 or src.signedness() == dst.signedness();
    }

    /// All bits starting at `first` must equal the source sign (sign_fill)
    /// or zero. Include the destination sign bit, and never lose a negative
    /// source sign even when converting to a wider unsigned type.
    pub fn castGuard(src: Int, dst: Int) ?struct { first: u16, sign_fill: bool } {
        if (src.canCoerceTo(dst)) return null;
        const signed = dst.signedness() == .signed;
        return .{
            .first = @min(src.bits() - 1, dst.bits() - @intFromBool(signed)),
            .sign_fill = signed and src.signedness() == .signed,
        };
    }

    pub fn peer(lhs: Int, rhs: Int) error{UnsupportedMixedSign}!Int {
        // Equal ranges keep the first type, even when their ABI is identical.
        if (rhs.canCoerceTo(lhs)) return lhs;
        if (lhs.canCoerceTo(rhs)) return rhs;
        return error.UnsupportedMixedSign;
    }

    pub fn abiSize(t: Int, target: *const std.Target) u16 {
        return std.zig.target.intByteSize(target, t.bits());
    }

    pub fn abiAlignment(t: Int, target: *const std.Target) u16 {
        return std.zig.target.intAlignment(target, t.bits());
    }
};

test "integer peers preserve equal ranges and require a lossless conversion" {
    const unsigned = try Int.init(.unsigned, 5);
    const signed = try Int.init(.signed, 6);
    try testing.expectEqual(signed, try unsigned.peer(signed));
    try testing.expectEqual(signed, try signed.peer(unsigned));
    try testing.expectEqual(Int.usize, try Int.usize.peer(.c_ulong));
    try testing.expectEqual(Int.c_ulong, try Int.c_ulong.peer(.usize));
    try testing.expectError(error.UnsupportedMixedSign, signed.peer(signed.magnitude()));
}

test "bit count types match Zig across lane and limb boundaries" {
    inline for (.{ u0, u1, i5, u7, i8, u16, i33, u63, i64, u65, u128 }) |T| {
        const t = try Int.init(@typeInfo(T).int.signedness, @bitSizeOf(T));
        const Count = @TypeOf(@clz(@as(T, 0)));
        try testing.expectEqual(try Int.init(@typeInfo(Count).int.signedness, @bitSizeOf(Count)), t.bitCount());
    }
}

test "canonical widths cover Zig's integer type domain" {
    try testing.expectError(error.InvalidWidth, Int.init(.signed, 0));
    for ([_]std.lang.Signedness{ .unsigned, .signed }) |sign| {
        try testing.expectError(error.InvalidWidth, Int.init(sign, 65536));
        for (0..65536) |n| {
            if (sign == .signed and n == 0) continue;
            const t = try Int.init(sign, @intCast(n));
            try testing.expectEqual(sign, t.signedness());
            try testing.expectEqual(n, t.bits());
        }
    }
}

test "range boundaries and coercions agree with inclusion of Zig integer intervals" {
    @setEvalBranchQuota(2000);
    const types = .{ u0, u1, i1, u2, i2, u7, i7, u8, i8, u31, i32, u64, i65, u126, i127, i128, u128 };
    inline for (types) |S| {
        const src = try Int.init(@typeInfo(S).int.signedness, @bitSizeOf(S));
        const lo = std.math.minInt(S);
        const hi = std.math.maxInt(S);
        try testing.expectEqual(hi, src.maximum());
        try testing.expectEqual(@sizeOf(S) == 16, src.isWordPair());
        try testing.expect(!src.fits(lo - 1));
        try testing.expect(src.fits(lo));
        try testing.expect(src.fits(hi));
        try testing.expect(!src.fits(hi + 1));
        inline for (types) |D| {
            const dst = try Int.init(@typeInfo(D).int.signedness, @bitSizeOf(D));
            try testing.expectEqual(lo >= std.math.minInt(D) and hi <= std.math.maxInt(D), src.canCoerceTo(dst));
        }
    }
}

test "cast guards accept exactly the destination interval" {
    const types = .{ u0, i1, u7, i64, u128, i129, u140, i256, u257 };
    inline for (types) |S| {
        const src = try Int.init(@typeInfo(S).int.signedness, @bitSizeOf(S));
        inline for (types) |D| {
            const dst = try Int.init(@typeInfo(D).int.signedness, @bitSizeOf(D));
            const lo = std.math.minInt(D);
            const hi = std.math.maxInt(D);
            for ([_]i259{ std.math.minInt(S), lo - 1, lo, -1, 0, hi, hi + 1, std.math.maxInt(S) }) |n| {
                if (n < std.math.minInt(S) or n > std.math.maxInt(S)) continue;
                const fits = if (src.castGuard(dst)) |g|
                    (n >> @intCast(g.first)) == @as(i259, if (g.sign_fill and n < 0) -1 else 0)
                else
                    true;
                try testing.expectEqual(lo <= n and n <= hi, fits);
            }
        }
    }
}

test "ABI agrees with the compiling Zig target at padding and alignment boundaries" {
    comptime {
        @setEvalBranchQuota(10000);
        const target = &builtin.target;
        for (.{ u0, i1, u8, u9, i16, i17, u24, u32, i33, u64, i65, u128, u129, i257, u65535 }) |T| {
            const t = try Int.init(@typeInfo(T).int.signedness, @bitSizeOf(T));
            try testing.expectEqual(@sizeOf(T), t.abiSize(target));
            try testing.expectEqual(@alignOf(T), t.abiAlignment(target));
        }
    }
}
