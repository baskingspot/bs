// In a `comptime` block of a runtime function, an operation on a runtime
// value is an error, although nothing uses the result.
var buf: [4]u8 = .{ 1, 2, 3, 4 };
var i: usize = 1;
var x: u8 = 5;
var f: f32 = 1.5;
const S = struct { a: u8 };
export fn set() void {
    comptime @memset(&buf, 0);
}
export fn copy() void {
    comptime @memcpy(buf[0..2], buf[2..4]);
}
export fn slice() void {
    comptime {
        _ = buf[i..];
    }
}
export fn compare() void {
    comptime {
        _ = x == 5;
    }
}
export fn cast() void {
    comptime {
        _ = @as(u4, @truncate(x));
    }
}
export fn widen() void {
    comptime {
        _ = @as(u16, x);
    }
}
export fn round() void {
    comptime {
        _ = @round(f);
    }
}
export fn literal() void {
    comptime {
        _ = S{ .a = x };
    }
}
var vec: @Vector(4, u8) = .{ 1, 2, 3, 4 };
var flag = false;
// Upstream drops these.
export fn dropped() void {
    comptime {
        _ = x + 1;
        _ = buf[i];
        _ = @min(x, 3);
        _ = .{x};
        _ = [_]u8{x};
        _ = @as(u0, @intCast(x));
        _ = @shuffle(u8, vec, undefined, [2]i32{ 0, 1 });
        _ = flag == true;
        _ = false != flag;
    }
}
pub fn main() void {}

// error
// comptime_dropped.zig:9:14: error[comptime-required]: unable to evaluate comptime expression
//   | comptime @memset(&buf, 0);
//   note comptime_dropped.zig:9:14: 'comptime' keyword forces comptime evaluation
// comptime_dropped.zig:12:14: error[comptime-required]: unable to evaluate comptime expression
//   | comptime @memcpy(buf[0..2], buf[2..4]);
//   note comptime_dropped.zig:12:14: 'comptime' keyword forces comptime evaluation
// comptime_dropped.zig:16:16: error[comptime-required]: unable to evaluate comptime expression
//   | _ = buf[i..];
//   note comptime_dropped.zig:16:16: 'comptime' keyword forces comptime evaluation
// comptime_dropped.zig:21:15: error[comptime-required]: unable to evaluate comptime expression
//   | _ = x == 5;
//   note comptime_dropped.zig:21:15: 'comptime' keyword forces comptime evaluation
// comptime_dropped.zig:26:21: error[comptime-required]: unable to evaluate comptime expression
//   | _ = @as(u4, @truncate(x));
//   note comptime_dropped.zig:26:21: 'comptime' keyword forces comptime evaluation
// comptime_dropped.zig:31:22: error[comptime-required]: unable to evaluate comptime expression
//   | _ = @as(u16, x);
//   note comptime_dropped.zig:31:22: 'comptime' keyword forces comptime evaluation
// comptime_dropped.zig:36:13: error[comptime-required]: unable to evaluate comptime expression
//   | _ = @round(f);
//   note comptime_dropped.zig:36:13: 'comptime' keyword forces comptime evaluation
// comptime_dropped.zig:41:14: error[comptime-required]: unable to evaluate comptime expression
//   | _ = S{ .a = x };
//   note comptime_dropped.zig:41:17: operation is runtime due to this operand
//   note comptime_dropped.zig:41:14: 'comptime' keyword forces comptime evaluation
// 8 errors
