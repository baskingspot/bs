// Casts between types they do not take, and casts with no result type.
fn id(x: anytype) @TypeOf(x) {
    return x;
}
export fn intOfPtr(x: [*]u8) void {
    _ = @as(u8, @intCast(x));
}
export fn truncateToFloat(x: u32) void {
    _ = @as(f32, @truncate(x));
}
export fn intOfFloats(x: *const @Vector(2, f32)) void {
    _ = @as(@Vector(2, u8), @intCast(x.*));
}
export fn intOfVector(x: *const @Vector(2, u32)) void {
    _ = @as(u8, @intCast(x.*));
}
export fn lengths(x: *const @Vector(2, u32)) void {
    _ = @as(@Vector(3, f32), @floatFromInt(x.*));
}
export fn roundScalar(x: f32) void {
    _ = @as(@Vector(2, u32), @round(x));
}
export fn floatOfInts(x: *const @Vector(2, u32)) void {
    _ = @as(@Vector(2, f32), @floatCast(x.*));
}
export fn address() void {
    _ = @as(i32, @ptrFromInt(-1));
}
export fn sqrtOfInt(x: u32) void {
    _ = @sqrt(x);
}
export fn unknownFloat(x: f32) void {
    _ = id(@floatCast(x));
}
export fn unknownInt(x: f32) void {
    _ = id(@intFromFloat(x));
}
export fn unknownError() void {
    _ = id(@errorCast(@as(anyerror, error.A)));
}
export fn callOptional() void {
    @as(?u8, 1)();
}
pub fn main() void {}

// error
// cast_types.zig:6:26: error[operand-type]: expected integer or vector, found '[*]u8'
//   | _ = @as(u8, @intCast(x));
// cast_types.zig:9:18: error[operand-type]: expected integer or vector, found 'f32'
//   | _ = @as(f32, @truncate(x));
// cast_types.zig:12:39: error[operand-type]: expected vector of integers; found vector of 'f32'
//   | _ = @as(@Vector(2, u8), @intCast(x.*));
// cast_types.zig:15:27: error[bad-operands]: mixed scalar and vector operands: 'u8' and '@Vector(2, u32)'
//   | _ = @as(u8, @intCast(x.*));
//   note cast_types.zig:15:17: scalar here
//   note cast_types.zig:15:27: vector here
// cast_types.zig:18:45: error[length-mismatch]: vector length mismatch
//   | _ = @as(@Vector(3, f32), @floatFromInt(x.*));
//   note cast_types.zig:18:30: length 3 here
//   note cast_types.zig:18:45: length 2 here
// cast_types.zig:21:37: error[bad-operands]: mixed scalar and vector operands: '@Vector(2, u32)' and 'f32'
//   | _ = @as(@Vector(2, u32), @round(x));
//   note cast_types.zig:21:30: vector here
//   note cast_types.zig:21:37: scalar here
// cast_types.zig:24:42: error[operand-type]: expected float or vector type, found '@Vector(2, u32)'
//   | _ = @as(@Vector(2, f32), @floatCast(x.*));
// cast_types.zig:27:30: error[lossy-conversion]: type 'usize' cannot represent integer value '-1'
//   | _ = @as(i32, @ptrFromInt(-1));
//   note cast_types.zig:27:30: 'usize' holds 0 to 18446744073709551615; the smallest integer type that holds -1 is i1; @truncate keeps its low 64 bits
// cast_types.zig:30:15: error[operand-type]: expected vector of floats or float type, found 'u32'
//   | _ = @sqrt(x);
// cast_types.zig:33:12: error[no-result-type]: @floatCast must have a known result type
//   | _ = id(@floatCast(x));
//   note cast_types.zig:33:11: result type is unknown due to anytype parameter
//   note cast_types.zig:33:12: use @as to provide explicit result type
// cast_types.zig:36:12: error[no-result-type]: @intFromFloat must have a known result type
//   | _ = id(@intFromFloat(x));
//   note cast_types.zig:36:11: result type is unknown due to anytype parameter
//   note cast_types.zig:36:12: use @as to provide explicit result type
// cast_types.zig:39:12: error[no-result-type]: @errorCast must have a known result type
//   | _ = id(@errorCast(@as(anyerror, error.A)));
//   note cast_types.zig:39:11: result type is unknown due to anytype parameter
//   note cast_types.zig:39:12: use @as to provide explicit result type
// cast_types.zig:42:5: error[bad-call]: type '?u8' not a function
//   | @as(?u8, 1)();
// 13 errors
