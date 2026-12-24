// The arguments of the builtins that make types are checked as the source
// of a declared type is, each error at its argument.
const Undefined = @Struct(.auto, null, &.{"a"}, &.{u8}, &.{.{ .default_value_ptr = undefined }});
const Backed = @Struct(.auto, u8, &.{"a"}, &.{u8}, &@splat(.{}));
const Extern = @Struct(.@"extern", null, &.{"a"}, &.{[]u8}, &@splat(.{}));
const Empty = @Enum(u8, .exhaustive, &.{}, &.{});
const Full = @Enum(u1, .nonexhaustive, &.{ "a", "b" }, &.{ 0, 1 });
const Opaque = @Tuple(&.{anyopaque});
const NoReturn = struct { noreturn };
const Signed = @Int(.signed, 0);
const Sentinel = @Pointer(.many, .{}, u8, undefined);
const Declared = [2:undefined]u8;
const Param = @Fn(&.{anyopaque}, &@splat(.{}), u8, .{});
const Noalias = @Fn(&.{u8}, &.{.{ .@"noalias" = true }}, u8, .{});
const Return = @Fn(&.{}, &.{}, anyopaque, .{});
const Slice = @Fn(&.{u8}, &@splat(.{}), []u8, .{ .@"callconv" = .c });
fn call(f: *const Slice) void {
    _ = f(1);
}
comptime {
    _ = @sizeOf(Undefined);
}
comptime {
    _ = @sizeOf(Backed);
}
comptime {
    _ = @sizeOf(Extern);
}
comptime {
    _ = Empty;
}
comptime {
    _ = Full;
}
comptime {
    _ = Opaque;
}
comptime {
    _ = NoReturn;
}
comptime {
    _ = Signed;
}
comptime {
    _ = Sentinel;
}
comptime {
    _ = Declared;
}
comptime {
    _ = Param;
}
comptime {
    _ = Noalias;
}
comptime {
    _ = Return;
}
pub fn main() void {
    _ = &call;
}

// error
// reified_args.zig:3:57: error[undefined-value]: use of undefined value here causes illegal behavior
//   | const Undefined = @Struct(.auto, null, &.{"a"}, &.{u8}, &.{.{ .default_value_ptr = undefined }});
//   ref: comptime reified_args.zig:21:17
// reified_args.zig:4:31: error[bad-container]: non-packed struct does not support backing integer type
//   | const Backed = @Struct(.auto, u8, &.{"a"}, &.{u8}, &@splat(.{}));
//   ref: comptime reified_args.zig:24:17
// reified_args.zig:5:51: error[bad-type]: extern structs cannot contain fields of type '[]u8'
//   | const Extern = @Struct(.@"extern", null, &.{"a"}, &.{[]u8}, &@splat(.{}));
//   note reified_args.zig:5:51: slices have no guaranteed in-memory representation
// reified_args.zig:6:21: error[bad-container]: empty exhaustive enums must be backed by 'noreturn'
//   | const Empty = @Enum(u8, .exhaustive, &.{}, &.{});
//   ref: comptime reified_args.zig:30:9
// reified_args.zig:7:14: error[bad-container]: non-exhaustive enum specifies every value
//   | const Full = @Enum(u1, .nonexhaustive, &.{ "a", "b" }, &.{ 0, 1 });
//   ref: comptime reified_args.zig:33:9
// reified_args.zig:8:23: error[bad-container]: opaque types have unknown size and therefore cannot be directly embedded in tuples
//   | const Opaque = @Tuple(&.{anyopaque});
//   ref: comptime reified_args.zig:36:9
// reified_args.zig:9:18: error[bad-container]: tuple fields cannot be 'noreturn'
//   | const NoReturn = struct { noreturn };
//   ref: comptime reified_args.zig:39:9
// reified_args.zig:10:30: error[bad-type]: signed integer cannot have bit width 0
//   | const Signed = @Int(.signed, 0);
//   ref: comptime reified_args.zig:42:9
// reified_args.zig:11:43: error[undefined-value]: use of undefined value here causes illegal behavior
//   | const Sentinel = @Pointer(.many, .{}, u8, undefined);
//   ref: comptime reified_args.zig:45:9
// reified_args.zig:12:21: error[undefined-value]: use of undefined value here causes illegal behavior
//   | const Declared = [2:undefined]u8;
//   ref: comptime reified_args.zig:48:9
// reified_args.zig:13:19: error[bad-fn-type]: parameter of opaque type 'anyopaque' not allowed
//   | const Param = @Fn(&.{anyopaque}, &@splat(.{}), u8, .{});
//   ref: comptime reified_args.zig:51:9
// reified_args.zig:14:21: error[bad-fn-type]: non-pointer parameter declared noalias
//   | const Noalias = @Fn(&.{u8}, &.{.{ .@"noalias" = true }}, u8, .{});
//   ref: comptime reified_args.zig:54:9
// reified_args.zig:15:32: error[bad-fn-type]: opaque return type 'anyopaque' not allowed
//   | const Return = @Fn(&.{}, &.{}, anyopaque, .{});
//   ref: comptime reified_args.zig:57:9
// reified_args.zig:18:9: error[bad-fn-type]: return type '[]u8' not allowed in function with calling convention 'x86_64_sysv'
//   | _ = f(1);
//   note reified_args.zig:18:9: slices have no guaranteed in-memory representation
//   ref: main reified_args.zig:60:10 (+3 std frames)
// 14 errors
