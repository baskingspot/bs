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
pub fn main() void {
    _ = .{ boolOr(), boolAnd(), rightOperand(), orelseUndef(), unwrapUndef(), undefNull(), undefBool(), undefDiff() };
    _ = .{ &scalarShift, &pointerVector, &arrayPtr, &atomicChild, &roundLength, &roundScalar, &sliceSingle };
    _ = truncated();
}

// error
// undefined_operands.zig:5:20: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return flag or undefined;
//   ref: main undefined_operands.zig:60:18 (+3 std frames)
// undefined_operands.zig:9:21: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return flag and u;
//   ref: main undefined_operands.zig:60:29 (+3 std frames)
// undefined_operands.zig:12:20: error[type-mismatch]: expected type 'bool', found 'comptime_int'
//   | return flag or 1;
//   ref: main undefined_operands.zig:60:45 (+3 std frames)
// undefined_operands.zig:15:32: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return @as(?u8, undefined) orelse 1;
//   ref: main undefined_operands.zig:60:60 (+3 std frames)
// undefined_operands.zig:18:31: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return @as(?u8, undefined).?;
//   ref: main undefined_operands.zig:60:75 (+3 std frames)
// undefined_operands.zig:21:22: error[bad-operands]: comparison of '@TypeOf(undefined)' with null
//   | return undefined == null;
//   ref: main undefined_operands.zig:60:88 (+3 std frames)
// undefined_operands.zig:24:12: error[type-mismatch]: expected 'bool', found 'undefined'
//   | return @intFromBool(undefined);
//   ref: main undefined_operands.zig:60:101 (+3 std frames)
// undefined_operands.zig:27:21: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return comptime @as([*]u8, undefined) - @as([*]u8, undefined);
//   ref: main undefined_operands.zig:60:114 (+3 std frames)
// undefined_operands.zig:31:9: error[undefined-value]: use of undefined value here causes illegal behavior
//   | _ = undefined | 1;
// undefined_operands.zig:34:14: error[bad-operands]: mixed scalar and vector operands: '@Vector(2, u8)' and 'comptime_int'
//   | return v <<| 1;
//   ref: main undefined_operands.zig:61:13 (+3 std frames)
// undefined_operands.zig:37:11: error[bad-operands]: invalid operands to binary expression: '@Vector(2, *u8)' and '@Vector(2, *u8)'
//   | _ = v + v;
//   ref: main undefined_operands.zig:61:27 (+3 std frames)
// undefined_operands.zig:40:22: error[operand-type]: expected integer type, found 'comptime_float'
//   | return @truncate(1.0);
//   call: undefined_operands.zig:62:18 comptime
// undefined_operands.zig:45:11: error[no-member]: no member named 'ptr' in '[2]u8'
//   | _ = a.ptr;
//   ref: main undefined_operands.zig:61:43 (+3 std frames)
// undefined_operands.zig:48:28: error[type-mismatch]: expected type '*const u8', found '*u32'
//   | return @atomicLoad(u8, p, .monotonic);
//   note undefined_operands.zig:48:28: pointer type child 'u32' cannot cast into pointer type child 'u8'
//   note undefined_operands.zig:48:28: unsigned 8-bit int cannot represent all possible unsigned 32-bit values
//   ref: main undefined_operands.zig:61:54 (+3 std frames)
// undefined_operands.zig:51:12: error[length-mismatch]: vector length mismatch: 4 and 2
//   | return @round(v);
//   ref: main undefined_operands.zig:61:68 (+3 std frames)
// undefined_operands.zig:54:19: error[type-mismatch]: expected type '@Vector(2, u8)', found 'f32'
//   | return @round(x);
//   ref: main undefined_operands.zig:61:82 (+3 std frames)
// undefined_operands.zig:57:14: error[type-mismatch]: expected type 'usize', found 'bool'
//   | _ = p[0..true];
//   ref: main undefined_operands.zig:61:96 (+3 std frames)
// 17 errors
