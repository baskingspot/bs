//! signal: ABRT
//! stderr: "panic: integer overflow\n"
//! Proving checks (docs/slop/architecture.md, "Proving checks"):
//! `list.items.len += 1` reads the length `list.items` had when it was
//! compared, unless something was stored since. The store through `other`
//! may be to the same list, and here is, so the addition keeps its check.
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

const List = struct { items: []u8, capacity: usize };

var bytes: [4]u8 = @splat(1);
var one: List = .{ .items = bytes[0..2], .capacity = 4 };
var same: *List = &one;
var most: usize = ~@as(usize, 0);

noinline fn grow(list: *List, other: *List) void {
    if (list.items.len >= list.capacity) return;
    other.items.len = most;
    list.items.len += 1;
}

fn main() callconv(.c) noreturn {
    grow(&one, same);
    rt.exit(@truncate(one.items.len));
}
