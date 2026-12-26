//! exit: 0
//! stdout: "16\n"
//! Constant arrays converted to vectors in inlined calls. An array constant
//! is aligned as its elements, so the constants of other sizes between them
//! leave some of these at addresses that are not multiples of 16.
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

inline fn toVector(a: [4]f32) @Vector(4, f32) {
    return a;
}

fn eql(a: [4]f32, b: [4]f32) bool {
    return @reduce(.And, toVector(a) == toVector(b));
}

noinline fn use(p: *const anyopaque) void {
    asm volatile (""
        :
        : [p] "r" (p),
        : .{ .memory = true });
}

fn main() callconv(.c) noreturn {
    var equal: u64 = 0;
    inline for (0..16) |i| {
        const a: [4]f32 = comptime .{ i, 1, 2, 3 };
        var b = a;
        use(&b);
        use(&@as([1 + i]u8, @splat(i)));
        if (eql(a, b)) equal += 1;
    }
    rt.printInt(equal);
    rt.exit(0);
}
