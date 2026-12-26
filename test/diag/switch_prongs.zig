const E = enum { a, b, c };
const U = union(enum) { a: u8, b: void, @"c d": u8 };
const Err = error{ X, Y };
fn lines(e: E) u8 {
    return switch (e) {
        .a => 1,
    };
}
fn oneLine(e: E) u8 {
    return switch (e) { .a => 1 };
}
fn tagged(x: U) u8 {
    return switch (x) {
        .a => |v| v,
    };
}
fn errors(x: Err!u8) u8 {
    return x catch |err| switch (err) {
        error.X => 1,
    };
}
fn anyErr(x: anyerror) u8 {
    return switch (x) {
        error.X => 1,
    };
}
const Mixed = union(enum) { a: u8, b: i8, c: u16 };
fn captureGroup(x: Mixed) void {
    switch (x) {
        .a, .b => |v| _ = v,
        .c => {},
    }
}
fn captureGroupOfKnown() void {
    switch (@as(Mixed, .{ .a = 1 })) {
        .a, .b => |v| _ = v,
        .c => {},
    }
}
fn captureGroupByRef(x: *Mixed) void {
    switch (x.*) {
        .a, .c => |*v| _ = v,
        .b => {},
    }
}
pub fn main() void {
    captureGroup(.{ .a = 1 });
    captureGroupOfKnown();
    var x: Mixed = .{ .a = 1 };
    captureGroupByRef(&x);
    _ = lines(.a);
    _ = oneLine(.a);
    _ = tagged(.{ .a = 1 });
    _ = errors(1);
    _ = anyErr(error.X);
}

// error
// switch_prongs.zig:5:12: error[switch-incomplete]: switch must handle all possibilities
//   | return switch (e) {
//   note switch_prongs.zig:1:21: unhandled enumeration value: 'b'
//   note switch_prongs.zig:1:24: unhandled enumeration value: 'c'
//   note switch_prongs.zig:1:11: enum 'switch_prongs.E' declared here: const E = enum { a, b, c };
//   fix? switch_prongs.zig:7:1-7:1: "        .b => @panic(\"TODO\"),\n        .c => @panic(\"TODO\"),\n"
//   ref: main switch_prongs.zig:51:14 (+3 std frames)
// switch_prongs.zig:10:12: error[switch-incomplete]: switch must handle all possibilities
//   | return switch (e) { .a => 1 };
//   note switch_prongs.zig:1:21: unhandled enumeration value: 'b'
//   note switch_prongs.zig:1:24: unhandled enumeration value: 'c'
//   note switch_prongs.zig:1:11: enum 'switch_prongs.E' declared here: const E = enum { a, b, c };
//   fix? switch_prongs.zig:10:32-10:32: ", .b => @panic(\"TODO\"), .c => @panic(\"TODO\"),"
//   ref: main switch_prongs.zig:52:16 (+3 std frames)
// switch_prongs.zig:13:12: error[switch-incomplete]: switch must handle all possibilities
//   | return switch (x) {
//   note switch_prongs.zig:2:32: unhandled enumeration value: 'b'
//   note switch_prongs.zig:2:41: unhandled enumeration value: 'c d'
//   note switch_prongs.zig:2:11: enum '@typeInfo(switch_prongs.U).@"union".tag_type.?' declared here: const U = union(enum) { a: u8, b: void, @"c d": u8 };
//   fix? switch_prongs.zig:15:1-15:1: "        .b => @panic(\"TODO\"),\n        .@\"c d\" => @panic(\"TODO\"),\n"
//   ref: main switch_prongs.zig:53:15 (+3 std frames)
// switch_prongs.zig:18:26: error[switch-incomplete]: switch must handle all possibilities
//   | return x catch |err| switch (err) {
//   note switch_prongs.zig:18:26: unhandled error value: 'error.Y'
//   fix? switch_prongs.zig:20:1-20:1: "        error.Y => @panic(\"TODO\"),\n"
//   ref: main switch_prongs.zig:54:15 (+3 std frames)
// switch_prongs.zig:23:12: error[switch-incomplete]: else prong required when switching on type 'anyerror'
//   | return switch (x) {
//   ref: main switch_prongs.zig:55:15 (+3 std frames)
// switch_prongs.zig:30:20: error[type-mismatch]: capture group with incompatible types
//   | .a, .b => |v| _ = v,
//   note switch_prongs.zig:30:20: incompatible types: 'u8' and 'i8'
//   note switch_prongs.zig:30:10: type 'u8' here
//   note switch_prongs.zig:30:14: type 'i8' here
//   ref: main switch_prongs.zig:47:17 (+3 std frames)
// switch_prongs.zig:36:20: error[type-mismatch]: capture group with incompatible types
//   | .a, .b => |v| _ = v,
//   note switch_prongs.zig:36:20: incompatible types: 'u8' and 'i8'
//   note switch_prongs.zig:36:10: type 'u8' here
//   note switch_prongs.zig:36:14: type 'i8' here
//   ref: main switch_prongs.zig:48:24 (+3 std frames)
// switch_prongs.zig:42:20: error[type-mismatch]: capture group with incompatible types
//   | .a, .c => |*v| _ = v,
//   note switch_prongs.zig:42:20: incompatible types: '*u8' and '*u16'
//   note switch_prongs.zig:42:10: type '*u8' here
//   note switch_prongs.zig:42:14: type '*u16' here
//   note switch_prongs.zig:42:20: this coercion is only possible when capturing by value
//   ref: main switch_prongs.zig:50:22 (+3 std frames)
// 8 errors
