fn f(_: u8) void {}
fn pointer() void {
    var p: *const fn (u8) void = &f;
    _ = &p;
    p(1, 2);
}
fn builtin() void {
    @call(.auto, f, .{});
}
fn notFunction() void {
    @call(.auto, 1, .{});
}
pub fn main() void {
    _ = .{ &pointer, &builtin, &notFunction };
}

// error
// arg_count_indirect.zig:5:5: error[arg-count]: expected 1 argument(s), found 2
//   | p(1, 2);
//   ref: main arg_count_indirect.zig:14:13 (+3 std frames)
// arg_count_indirect.zig:8:18: error[arg-count]: expected 1 argument(s), found 0
//   | @call(.auto, f, .{});
//   note arg_count_indirect.zig:1:1: function declared here: fn f(_: u8) void {}
//   ref: main arg_count_indirect.zig:14:23 (+3 std frames)
// arg_count_indirect.zig:11:18: error[bad-call]: type 'comptime_int' not a function
//   | @call(.auto, 1, .{});
//   ref: main arg_count_indirect.zig:14:33 (+3 std frames)
// 3 errors
