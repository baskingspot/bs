// A threadlocal variable's address is runtime-known in comptime code too:
// what needs only its type compiles, and what needs its value is an error.
threadlocal var byte: u8 = 5;
threadlocal var buf: [96]u8 = undefined;
const S = struct { p: *u8 };

const len: [96]u8 = @as([buf.len]u8, undefined);
const Ptr = @TypeOf(&byte);
const address = &byte;
const field: S = .{ .p = &byte };
const slice: []u8 = &buf;
const optional: ?*const anyopaque = &byte;
const value = byte;

export fn useTypes() void {
    _ = &len;
    _ = Ptr;
}

export fn useAddress() void {
    _ = &address;
}

export fn useField() void {
    _ = &field;
}

export fn useSlice() void {
    _ = &slice;
}

export fn useOptional() void {
    _ = &optional;
}

export fn useValue() void {
    _ = &value;
}

export fn inComptimeBlock() u8 {
    const p = comptime &byte;
    return p.*;
}

export fn unusedInComptimeBlock() void {
    comptime {
        _ = &byte;
    }
}

pub fn main() void {}

// error
// threadlocal.zig:9:17: error[comptime-required]: unable to resolve comptime value
//   | const address = &byte;
//   note threadlocal.zig:9:17: initializer of container-level variable must be comptime-known
//   ref: useAddress threadlocal.zig:21:10
// threadlocal.zig:10:19: error[comptime-required]: unable to evaluate comptime expression
//   | const field: S = .{ .p = &byte };
//   note threadlocal.zig:10:22: operation is runtime due to this operand
//   note threadlocal.zig:10:19: initializer of container-level variable must be comptime-known
//   ref: useField threadlocal.zig:25:10
// threadlocal.zig:11:21: error[comptime-required]: unable to evaluate comptime expression
//   | const slice: []u8 = &buf;
//   note threadlocal.zig:11:21: initializer of container-level variable must be comptime-known
//   ref: useSlice threadlocal.zig:29:10
// threadlocal.zig:12:37: error[comptime-required]: unable to evaluate comptime expression
//   | const optional: ?*const anyopaque = &byte;
//   note threadlocal.zig:12:37: initializer of container-level variable must be comptime-known
//   ref: useOptional threadlocal.zig:33:10
// threadlocal.zig:13:15: error[comptime-required]: unable to resolve comptime value
//   | const value = byte;
//   note threadlocal.zig:13:15: initializer of container-level variable must be comptime-known
//   ref: useValue threadlocal.zig:37:10
// threadlocal.zig:41:15: error[comptime-required]: unable to resolve comptime value
//   | const p = comptime &byte;
//   note threadlocal.zig:41:15: 'comptime' keyword forces comptime evaluation
// 6 errors
