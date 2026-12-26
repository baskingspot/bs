fn Checked(comptime n: u32) type {
    if (n == 1) @compileError("one");
    return u8;
}

fn make(comptime n: u32) Checked(n) {
    return 0;
}

inline fn makeInline(comptime n: u32) Checked(n) {
    return 0;
}

fn outer(comptime n: u32) u8 {
    return make(n);
}

const contract = outer(1);

pub fn main() void {
    _ = contract;
}

export fn inlined() void {
    _ = makeInline(1);
}

// error
// call_frames_return_type.zig:2:17: error[compile-error]: one
//   | if (n == 1) @compileError("one");
//   call: call_frames_return_type.zig:10:46 comptime, call_frames_return_type.zig:25:19 generic
// call_frames_return_type.zig:2:17: error[compile-error]: one
//   | if (n == 1) @compileError("one");
//   call: call_frames_return_type.zig:6:33 comptime, call_frames_return_type.zig:15:16 generic, call_frames_return_type.zig:18:23 comptime
//   ref: main call_frames_return_type.zig:21:9 (+3 std frames)
// 2 errors
