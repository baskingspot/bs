/// The operations supported by both the scalar and two-word float ABIs.
pub const Op = enum {
    add,
    sub,
    mul,
    div,

    pub fn apply(op: Op, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
        return switch (op) {
            .add => a + b,
            .sub => a - b,
            .mul => a * b,
            .div => a / b,
        };
    }

    pub fn bits(op: Op, comptime F: type, a: u128, b: u128) u128 {
        const U = @Int(.unsigned, @bitSizeOf(F));
        const x: F = @bitCast(@as(U, @truncate(a)));
        const y: F = @bitCast(@as(U, @truncate(b)));
        return @as(U, @bitCast(op.apply(x, y)));
    }

    pub fn symbol(op: Op, quad: bool) []const u8 {
        return switch (op) {
            inline else => |tag| if (quad) "__bs2_" ++ @tagName(tag) ++ "128" else "__bs2_" ++ @tagName(tag) ++ "80",
        };
    }
};
