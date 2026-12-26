// Operands with no value, and values of the wrong type, that upstream
// refuses though a careless evaluator has an answer for them.
extern var flag: bool;
fn boolOr() bool {
    return flag or undefined;
}
fn boolAnd() bool {
    const u: bool = undefined;
    return flag and u;
}
fn rightOperand() bool {
    return flag or 1;
}
fn orelseUndef() u8 {
    return @as(?u8, undefined) orelse 1;
}
fn unwrapUndef() u8 {
    return @as(?u8, undefined).?;
}
fn undefNull() bool {
    return undefined == null;
}
fn undefBool() u1 {
    return @intFromBool(undefined);
}
fn undefDiff() usize {
    return comptime @as([*]u8, undefined) - @as([*]u8, undefined);
}
comptime {
    // Upstream crashes here.
    _ = undefined | 1;
}
fn scalarShift(v: @Vector(2, u8)) @Vector(2, u8) {
    return v <<| 1;
}
fn pointerVector(v: @Vector(2, *u8)) void {
    _ = v + v;
}
fn truncated() comptime_int {
    return @truncate(1.0);
}
fn arrayPtr() void {
    var a: [2]u8 = .{ 1, 2 };
    _ = (&a).ptr;
    _ = a.ptr;
}
fn atomicChild(p: *u32) u8 {
    return @atomicLoad(u8, p, .monotonic);
}
fn roundLength(v: @Vector(2, f32)) @Vector(4, u8) {
    return @round(v);
}
fn roundScalar(x: f32) @Vector(2, u8) {
    return @round(x);
}
fn sliceSingle(p: *u8) void {
    _ = p[0..true];
}
fn indexTuple(t: *const *const struct { u8, u16 }) void {
    _ = t.*[undefined];
}
fn indexSlice(s: []const u8) void {
    _ = &s[undefined];
}
fn lessThan(s: *const struct { u8 }) bool {
    return s < undefined;
}
fn switchItem(x: u8) void {
    switch (x) {
        1, undefined => {},
        else => {},
    }
}
fn enumLiteral() enum { a, b } {
    const literal: @EnumLiteral() = undefined;
    return literal;
}
fn pointerBits(x: [2]*u8) [16]u8 {
    return @bitCast(x);
}
pub fn main() void {
    _ = .{ boolOr(), boolAnd(), rightOperand(), orelseUndef(), unwrapUndef(), undefNull(), undefBool(), undefDiff() };
    _ = .{ &scalarShift, &pointerVector, &arrayPtr, &atomicChild, &roundLength, &roundScalar, &sliceSingle, &indexTuple, &indexSlice, &lessThan };
    _ = .{ &switchItem, enumLiteral(), &pointerBits };
    _ = truncated();
}
export fn switchPackedUnion(x: u8) void {
    const U = packed union { a: u8, b: i8 };
    switch (@as(U, .{ .a = x })) {
        .{ .a = undefined } => {},
        else => {},
    }
}
export fn errorCode() void {
    _ = @errorFromInt(undefined);
}

// error
// undefined_operands.zig:5:20: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return flag or undefined;
//   ref: main undefined_operands.zig:82:18 (+3 std frames)
// undefined_operands.zig:9:21: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return flag and u;
//   ref: main undefined_operands.zig:82:29 (+3 std frames)
// undefined_operands.zig:12:20: error[type-mismatch]: expected type 'bool', found 'comptime_int'
//   | return flag or 1;
//   ref: main undefined_operands.zig:82:45 (+3 std frames)
// undefined_operands.zig:15:32: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return @as(?u8, undefined) orelse 1;
//   ref: main undefined_operands.zig:82:60 (+3 std frames)
// undefined_operands.zig:18:31: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return @as(?u8, undefined).?;
//   ref: main undefined_operands.zig:82:75 (+3 std frames)
// undefined_operands.zig:21:22: error[bad-operands]: comparison of '@TypeOf(undefined)' with null
//   | return undefined == null;
//   ref: main undefined_operands.zig:82:88 (+3 std frames)
// undefined_operands.zig:24:12: error[type-mismatch]: expected 'bool', found 'undefined'
//   | return @intFromBool(undefined);
//   ref: main undefined_operands.zig:82:101 (+3 std frames)
// undefined_operands.zig:27:21: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return comptime @as([*]u8, undefined) - @as([*]u8, undefined);
//   ref: main undefined_operands.zig:82:114 (+3 std frames)
// undefined_operands.zig:31:9: error[undefined-value]: use of undefined value here causes illegal behavior
//   | _ = undefined | 1;
// undefined_operands.zig:34:14: error[bad-operands]: mixed scalar and vector operands: '@Vector(2, u8)' and 'comptime_int'
//   | return v <<| 1;
//   ref: main undefined_operands.zig:83:13 (+3 std frames)
// undefined_operands.zig:37:11: error[bad-operands]: invalid operands to binary expression: '@Vector(2, *u8)' and '@Vector(2, *u8)'
//   | _ = v + v;
//   ref: main undefined_operands.zig:83:27 (+3 std frames)
// undefined_operands.zig:40:22: error[operand-type]: expected integer or vector, found 'comptime_float'
//   | return @truncate(1.0);
//   call: undefined_operands.zig:85:18 comptime
// undefined_operands.zig:45:11: error[no-member]: no member named 'ptr' in '[2]u8'
//   | _ = a.ptr;
//   ref: main undefined_operands.zig:83:43 (+3 std frames)
// undefined_operands.zig:48:28: error[type-mismatch]: expected type '*const u8', found '*u32'
//   | return @atomicLoad(u8, p, .monotonic);
//   note undefined_operands.zig:48:28: pointer type child 'u32' cannot cast into pointer type child 'u8'
//   note undefined_operands.zig:48:28: unsigned 8-bit int cannot represent all possible unsigned 32-bit values
//   ref: main undefined_operands.zig:83:54 (+3 std frames)
// undefined_operands.zig:51:19: error[length-mismatch]: vector length mismatch
//   | return @round(v);
//   note undefined_operands.zig:51:12: length 4 here
//   note undefined_operands.zig:51:19: length 2 here
//   ref: main undefined_operands.zig:83:68 (+3 std frames)
// undefined_operands.zig:54:19: error[bad-operands]: mixed scalar and vector operands: '@Vector(2, u8)' and 'f32'
//   | return @round(x);
//   note undefined_operands.zig:54:12: vector here
//   note undefined_operands.zig:54:19: scalar here
//   ref: main undefined_operands.zig:83:82 (+3 std frames)
// undefined_operands.zig:57:14: error[type-mismatch]: expected type 'usize', found 'bool'
//   | _ = p[0..true];
//   ref: main undefined_operands.zig:83:96 (+3 std frames)
// undefined_operands.zig:60:13: error[undefined-value]: use of undefined value here causes illegal behavior
//   | _ = t.*[undefined];
//   ref: main undefined_operands.zig:83:110 (+3 std frames)
// undefined_operands.zig:63:12: error[undefined-value]: use of undefined value here causes illegal behavior
//   | _ = &s[undefined];
//   ref: main undefined_operands.zig:83:123 (+3 std frames)
// undefined_operands.zig:66:14: error[bad-operands]: operator < not allowed for type '*const struct { u8 }'
//   | return s < undefined;
//   ref: main undefined_operands.zig:83:136 (+3 std frames)
// undefined_operands.zig:70:12: error[undefined-value]: use of undefined value here causes illegal behavior
//   | 1, undefined => {},
//   ref: main undefined_operands.zig:84:13 (+3 std frames)
// undefined_operands.zig:76:12: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return literal;
//   ref: main undefined_operands.zig:84:36 (+3 std frames)
// undefined_operands.zig:79:21: error[bad-cast]: cannot @bitCast from '[2]*u8'
//   | return @bitCast(x);
//   ref: main undefined_operands.zig:84:41 (+3 std frames)
// undefined_operands.zig:90:10: error[undefined-value]: use of undefined value here causes illegal behavior
//   | .{ .a = undefined } => {},
// undefined_operands.zig:95:23: error[undefined-value]: use of undefined value here causes illegal behavior
//   | _ = @errorFromInt(undefined);
// 25 errors
