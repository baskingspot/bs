//! Undefined types, pointers and compiler options, which have no value for
//! the compiler to act on.
const S = struct { a: u8 };
const U = union { a: u8 };
const no_type: type = undefined;
fn initType() void {
    const t: type = .{ .a = 1 };
    _ = t;
}
fn compareType() bool {
    return no_type == u8;
}
fn declOfType() void {
    _ = no_type.a;
}
fn readField(_: u8) u8 {
    const p: *const S = undefined;
    return p.a;
}
fn addressField(_: u8) *const u8 {
    const p: *const U = undefined;
    return &p.a;
}
fn writeField() void {
    const p: *S = undefined;
    p.a = 1;
}
fn readElement() u8 {
    const p: *const [2]u8 = undefined;
    return p[0];
}
fn dereference() S {
    const p: *const S = undefined;
    return p.*;
}
fn callee() void {
    @call(undefined, callee, .{});
}
fn order(p: *u8) u8 {
    return @atomicLoad(u8, p, undefined);
}
fn operation(p: *u8) u8 {
    return @atomicRmw(u8, p, undefined, 1, .seq_cst);
}
fn floatMode() void {
    @setFloatMode(undefined);
}
fn alignment() void {
    const x: u8 align(undefined) = 1;
    _ = &x;
}
fn convention() callconv(undefined) void {}
fn inferredTag() void {
    const E = enum { a, b };
    _ = asm (""
        : [e] "=r" (-> E),
    );
}
// Only the types of these are read, and a runtime parameter is not
// undefined where a later type names it.
fn accepted(p: *const S, q: *const [2]u8, a: @TypeOf(p.a), b: @TypeOf(q[0]), c: @TypeOf(p.*)) u8 {
    const E = enum(u8) { a, b };
    const e = asm (""
        : [e] "=r" (-> E),
    );
    return a + b + c.a + @backingInt(e);
}
pub fn main() void {
    _ = .{ &initType, &compareType, &declOfType, &readField, &addressField, &writeField, &readElement, &dereference };
    _ = .{ &callee, &order, &operation, &floatMode, &alignment, &inferredTag, &accepted, &convention };
}

// error
// undefined_types.zig:7:29: error[bad-init]: type 'type' does not support struct initialization syntax
//   | const t: type = .{ .a = 1 };
//   ref: main undefined_types.zig:69:13 (+3 std frames)
// undefined_types.zig:11:12: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return no_type == u8;
//   ref: main undefined_types.zig:69:24 (+3 std frames)
// undefined_types.zig:14:16: error[undefined-value]: use of undefined value here causes illegal behavior
//   | _ = no_type.a;
//   ref: main undefined_types.zig:69:38 (+3 std frames)
// undefined_types.zig:18:13: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return p.a;
//   ref: main undefined_types.zig:69:51 (+3 std frames)
// undefined_types.zig:22:14: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return &p.a;
//   ref: main undefined_types.zig:69:63 (+3 std frames)
// undefined_types.zig:26:6: error[undefined-value]: use of undefined value here causes illegal behavior
//   | p.a = 1;
//   ref: main undefined_types.zig:69:78 (+3 std frames)
// undefined_types.zig:30:12: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return p[0];
//   ref: main undefined_types.zig:69:91 (+3 std frames)
// undefined_types.zig:34:13: error[undefined-value]: cannot dereference undefined value
//   | return p.*;
//   ref: main undefined_types.zig:69:105 (+3 std frames)
// undefined_types.zig:37:11: error[undefined-value]: use of undefined value here causes illegal behavior
//   | @call(undefined, callee, .{});
//   ref: main undefined_types.zig:70:13 (+3 std frames)
// undefined_types.zig:40:31: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return @atomicLoad(u8, p, undefined);
//   ref: main undefined_types.zig:70:22 (+3 std frames)
// undefined_types.zig:43:30: error[undefined-value]: use of undefined value here causes illegal behavior
//   | return @atomicRmw(u8, p, undefined, 1, .seq_cst);
//   ref: main undefined_types.zig:70:30 (+3 std frames)
// undefined_types.zig:46:19: error[undefined-value]: use of undefined value here causes illegal behavior
//   | @setFloatMode(undefined);
//   ref: main undefined_types.zig:70:42 (+3 std frames)
// undefined_types.zig:49:23: error[undefined-value]: use of undefined value here causes illegal behavior
//   | const x: u8 align(undefined) = 1;
//   ref: main undefined_types.zig:70:54 (+3 std frames)
// undefined_types.zig:52:26: error[undefined-value]: use of undefined value here causes illegal behavior
//   | fn convention() callconv(undefined) void {}
//   ref: main undefined_types.zig:70:91 (+3 std frames)
// undefined_types.zig:56:24: error[bad-asm]: invalid inline assembly output type 'undefined_types.inferredTag.E'
//   | : [e] "=r" (-> E),
//   note undefined_types.zig:54:15: enum declared here: const E = enum { a, b };
//   note undefined_types.zig:56:24: integer tag type of enum is inferred
//   note undefined_types.zig:56:24: consider explicitly specifying the integer tag type
//   ref: main undefined_types.zig:70:66 (+3 std frames)
// 15 errors
