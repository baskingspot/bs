// Errors about an operand, a type or a missing return are at that operand,
// that type or the return type, as upstream, not at the whole call,
// declaration or body.
const T = 5;

fn fill(to: []u8, x: u16) void {
    @memset(to, x);
}

fn localType() void {
    var x: T = 1;
    _ = &x;
}

fn alignedType() void {
    var x: T align(4) = 1;
    _ = &x;
}

fn noTag(x: u8) u8 {
    return @intFromEnum(x);
}

inline fn inlined(x: bool) u8 {
    if (x) return 1;
}

fn partial(x: bool) !u8 {
    if (x) return 1;
}

fn overflow(x: u8) void {
    _ = @addWithOverflow(x, -1);
}

fn shift(x: @Vector(2, u8), y: u3) void {
    _ = @shlWithOverflow(x, y);
}

fn larger(x: @Vector(2, u8), y: u8) void {
    _ = @max(x, y);
}

fn named(x: struct { a: u8 }) void {
    _ = @field(x, "b");
}

fn floatMode() void {
    @setFloatMode(T);
}

comptime {
    _ = .{ &fill, &localType, &alignedType, &noTag, &useInlined };
    _ = .{ &overflow, &shift, &larger, &named, &floatMode };
    _ = partial(false) catch 0;
}

comptime {
    _ = @sizeOf(T);
}

comptime {
    _ = @errorName(T);
}

comptime {
    _ = @hasField(T, "a");
}

comptime {
    _ = @Fn(&.{u8}, undefined, void, .{});
}

fn useInlined(x: bool) u8 {
    return inlined(x);
}

pub fn main() void {}

// error
// operand_places.zig:7:17: error[type-mismatch]: expected type 'u8', found 'u16'
//   | @memset(to, x);
//   note operand_places.zig:7:17: unsigned 8-bit int cannot represent all possible unsigned 16-bit values
//   fix? operand_places.zig:7:17-7:18: "@intCast(x)"
//   ref: comptime operand_places.zig:53:13
// operand_places.zig:11:12: error[type-mismatch]: expected type 'type', found 'comptime_int'
//   | var x: T = 1;
//   ref: comptime operand_places.zig:53:20
// operand_places.zig:16:12: error[type-mismatch]: expected type 'type', found 'comptime_int'
//   | var x: T align(4) = 1;
//   ref: comptime operand_places.zig:53:32
// operand_places.zig:21:25: error[operand-type]: expected enum or tagged union, found 'u8'
//   | return @intFromEnum(x);
//   ref: comptime operand_places.zig:53:46
// operand_places.zig:24:28: error[bad-return]: function with non-void return type 'u8' implicitly returns
//   | inline fn inlined(x: bool) u8 {
//   note operand_places.zig:26:1: control flow reaches end of body here
//   call: operand_places.zig:75:19 inline
//   ref: comptime operand_places.zig:53:54
// operand_places.zig:28:22: error[bad-return]: function with non-void return type '(inferred error set)!u8' implicitly returns
//   | fn partial(x: bool) !u8 {
//   note operand_places.zig:30:1: control flow reaches end of body here
//   call: operand_places.zig:55:16 comptime
// operand_places.zig:33:29: error[lossy-conversion]: type 'u8' cannot represent integer value '-1'
//   | _ = @addWithOverflow(x, -1);
//   note operand_places.zig:33:29: 'u8' holds 0 to 255; the smallest integer type that holds -1 is i1; @truncate keeps its low 8 bits
//   ref: comptime operand_places.zig:54:13
// operand_places.zig:37:9: error[bad-operands]: mixed scalar and vector operands: '@Vector(2, u8)' and 'u3'
//   | _ = @shlWithOverflow(x, y);
//   note operand_places.zig:37:26: vector here
//   note operand_places.zig:37:29: scalar here
//   ref: comptime operand_places.zig:54:24
// operand_places.zig:41:17: error[operand-type]: expected vector, found 'u8'
//   | _ = @max(x, y);
//   ref: comptime operand_places.zig:54:32
// operand_places.zig:45:19: error[no-field]: no field named 'b' in struct 'operand_places.named__struct_1'
//   | _ = @field(x, "b");
//   note operand_places.zig:44:13: struct declared here: fn named(x: struct { a: u8 }) void {
//   candidates: a
//   fix? operand_places.zig:45:20-45:21: "a"
//   ref: comptime operand_places.zig:54:41
// operand_places.zig:49:19: error[type-mismatch]: expected type 'lang.FloatMode', found 'comptime_int'
//   | @setFloatMode(T);
//   note std/lang.zig:950:23: enum declared here: pub const FloatMode = enum {
//   ref: comptime operand_places.zig:54:49
// operand_places.zig:59:17: error[type-mismatch]: expected type 'type', found 'comptime_int'
//   | _ = @sizeOf(T);
// operand_places.zig:63:20: error[type-mismatch]: expected type 'anyerror', found 'comptime_int'
//   | _ = @errorName(T);
// operand_places.zig:67:19: error[type-mismatch]: expected type 'type', found 'comptime_int'
//   | _ = @hasField(T, "a");
// operand_places.zig:71:21: error[undefined-value]: use of undefined value here causes illegal behavior
//   | _ = @Fn(&.{u8}, undefined, void, .{});
// 15 errors
