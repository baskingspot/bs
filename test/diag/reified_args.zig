// The arguments of the builtins that make types are checked as the source
// of a declared type is, each error at its argument.
const Undefined = @Struct(.auto, null, &.{"a"}, &.{u8}, &.{.{ .default_value_ptr = undefined }});
const Backed = @Struct(.auto, u8, &.{"a"}, &.{u8}, &@splat(.{}));
const Extern = @Struct(.@"extern", null, &.{"a"}, &.{[]u8}, &@splat(.{}));
const Empty = @Enum(u8, .exhaustive, &.{}, &.{});
const Full = @Enum(u1, .nonexhaustive, &.{ "a", "b" }, &.{ 0, 1 });
const Float = @Enum(f32, .exhaustive, &.{}, &.{});
const Taken = @Enum(u1, .exhaustive, &.{ "a", "b" }, &.{ 0, 0 });
const Twice = @Enum(u1, .exhaustive, &.{ "a", "a" }, &.{ 0, 1 });
const TwiceStruct = @Struct(.auto, null, &.{ "a", "a" }, &.{ u8, u8 }, &@splat(.{}));
const TwiceUnion = @Union(.auto, null, &.{ "a", "a" }, &.{ u8, u8 }, &@splat(.{}));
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
    _ = @sizeOf(Empty);
}
comptime {
    _ = @sizeOf(Full);
}
comptime {
    _ = @sizeOf(Float);
}
comptime {
    _ = @sizeOf(Taken);
}
comptime {
    _ = @sizeOf(Twice);
}
comptime {
    _ = @sizeOf(TwiceStruct);
}
comptime {
    _ = @sizeOf(TwiceUnion);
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
//   ref: comptime reified_args.zig:26:17
// reified_args.zig:4:31: error[bad-container]: non-packed struct does not support backing integer type
//   | const Backed = @Struct(.auto, u8, &.{"a"}, &.{u8}, &@splat(.{}));
//   ref: comptime reified_args.zig:29:17
// reified_args.zig:5:51: error[bad-type]: extern structs cannot contain fields of type '[]u8'
//   | const Extern = @Struct(.@"extern", null, &.{"a"}, &.{[]u8}, &@splat(.{}));
//   note reified_args.zig:5:51: slices have no guaranteed in-memory representation
// reified_args.zig:6:21: error[bad-container]: empty exhaustive enums must be backed by 'noreturn'
//   | const Empty = @Enum(u8, .exhaustive, &.{}, &.{});
// reified_args.zig:7:14: error[bad-container]: non-exhaustive enum specifies every value
//   | const Full = @Enum(u1, .nonexhaustive, &.{ "a", "b" }, &.{ 0, 1 });
// reified_args.zig:8:21: error[operand-type]: expected integer tag type, found 'f32'
//   | const Float = @Enum(f32, .exhaustive, &.{}, &.{});
// reified_args.zig:9:54: error[bad-container]: enum tag value '0' for field 'b' already taken
//   | const Taken = @Enum(u1, .exhaustive, &.{ "a", "b" }, &.{ 0, 0 });
//   note reified_args.zig:9:54: previous occurrence in field 'a'
// reified_args.zig:10:38: error[bad-container]: duplicate enum field 'a' at index '1'
//   | const Twice = @Enum(u1, .exhaustive, &.{ "a", "a" }, &.{ 0, 1 });
//   note reified_args.zig:10:38: previous field at index '0'
// reified_args.zig:11:42: error[bad-container]: duplicate struct field 'a' at index '1'
//   | const TwiceStruct = @Struct(.auto, null, &.{ "a", "a" }, &.{ u8, u8 }, &@splat(.{}));
//   note reified_args.zig:11:42: previous field at index '0'
// reified_args.zig:12:40: error[bad-container]: duplicate union field 'a' at index '1'
//   | const TwiceUnion = @Union(.auto, null, &.{ "a", "a" }, &.{ u8, u8 }, &@splat(.{}));
//   note reified_args.zig:12:40: previous field at index '0'
// reified_args.zig:13:23: error[bad-container]: opaque types have unknown size and therefore cannot be directly embedded in tuples
//   | const Opaque = @Tuple(&.{anyopaque});
//   ref: comptime reified_args.zig:56:9
// reified_args.zig:14:18: error[bad-container]: tuple fields cannot be 'noreturn'
//   | const NoReturn = struct { noreturn };
//   ref: comptime reified_args.zig:59:9
// reified_args.zig:15:30: error[bad-type]: signed integer cannot have bit width 0
//   | const Signed = @Int(.signed, 0);
//   ref: comptime reified_args.zig:62:9
// reified_args.zig:16:43: error[undefined-value]: use of undefined value here causes illegal behavior
//   | const Sentinel = @Pointer(.many, .{}, u8, undefined);
//   ref: comptime reified_args.zig:65:9
// reified_args.zig:17:21: error[undefined-value]: use of undefined value here causes illegal behavior
//   | const Declared = [2:undefined]u8;
//   ref: comptime reified_args.zig:68:9
// reified_args.zig:18:19: error[bad-fn-type]: parameter of opaque type 'anyopaque' not allowed
//   | const Param = @Fn(&.{anyopaque}, &@splat(.{}), u8, .{});
//   ref: comptime reified_args.zig:71:9
// reified_args.zig:19:21: error[bad-fn-type]: non-pointer parameter declared noalias
//   | const Noalias = @Fn(&.{u8}, &.{.{ .@"noalias" = true }}, u8, .{});
//   ref: comptime reified_args.zig:74:9
// reified_args.zig:20:32: error[bad-fn-type]: opaque return type 'anyopaque' not allowed
//   | const Return = @Fn(&.{}, &.{}, anyopaque, .{});
//   ref: comptime reified_args.zig:77:9
// reified_args.zig:23:9: error[bad-fn-type]: return type '[]u8' not allowed in function with calling convention 'x86_64_sysv'
//   | _ = f(1);
//   note reified_args.zig:23:9: slices have no guaranteed in-memory representation
//   ref: main reified_args.zig:80:10 (+3 std frames)
// 19 errors
