//! exit: 0
//! stdout: "11\n2\n5\n15\n1\n"
//! A value that one branch passes to its last call, and that another branch
//! reads after a call of its own only to return it or to branch on it. It
//! must survive the other branch's call.
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

var sink: u64 = 0;

noinline fn mix(x: u64, y: u64) u64 {
    return x *% 31 +% y;
}

noinline fn mixFloat(x: f64, y: f64) f64 {
    return x * 2 + y;
}

noinline fn both(x: bool, y: u64) bool {
    return x and y == 3;
}

noinline fn returned(c: bool, x: u64, y: u64) u64 {
    if (c) {
        sink = mix(y, 7);
        return x;
    } else return mix(x, y);
}

/// The comparison is computed before the call and read by the branch.
noinline fn compared(c: bool, x: u64, y: u64) u64 {
    if (c) {
        const small = x < 10;
        sink = mix(y, 7);
        if (small) return 1;
        return 2;
    } else return mix(x, y);
}

noinline fn tested(c: bool, x: bool, y: u64) u64 {
    if (c) {
        sink = mix(y, 7);
        if (x) return 6;
        return 5;
    } else return @intFromBool(both(x, y));
}

noinline fn returnedFloat(c: bool, x: f64, y: f64) f64 {
    if (c) {
        sink = @intFromFloat(mixFloat(y, 7));
        return x;
    } else return mixFloat(x, y);
}

const Node = struct { priority: u32, left: ?*Node = null, right: ?*Node = null };

noinline fn merge(a: ?*Node, b: ?*Node) ?*Node {
    const x = a orelse return b;
    const y = b orelse return a;
    if (x.priority > y.priority) {
        x.right = merge(x.right, b);
        return a;
    } else {
        y.left = merge(a, y.left);
        return b;
    }
}

fn main() callconv(.c) noreturn {
    rt.printInt(returned(true, 11, 22));
    rt.printInt(compared(true, 50, 1));
    rt.printInt(tested(true, false, 1));
    rt.printInt(@as(u64, @intFromFloat(returnedFloat(true, 1.5, 9) * 10)));
    var a: Node = .{ .priority = 5 };
    var b: Node = .{ .priority = 3 };
    rt.printInt(@intFromBool(merge(&a, &b) == &a and a.right == &b));
    rt.exit(0);
}
