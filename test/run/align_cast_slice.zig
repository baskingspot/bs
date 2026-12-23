//! signal: ABRT
//! stdout: "4\n0\n17\n17\n18\n"
//! stderr: "panic: incorrect alignment\npanic: incorrect alignment\npanic: incorrect alignment\n"
//! `@alignCast` checks the address of the pointer it casts, also when the
//! result is a slice (from a pointer to an array or another slice) or the
//! operand is one, as upstream's ptrCastFull; an empty slice may have any
//! address (langref's test_incorrect_pointer_alignment). It checks the
//! parent `@fieldParentPtr` computes too, when the field pointer is not to
//! the field it names.
const linux = @import("std").os.linux;
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

var array align(4) = [_]u32{ 0x11111111, 0x11111111 };

noinline fn slice(bytes: []u8, lo: usize, hi: usize) usize {
    const p: []align(4) u8 = @alignCast(bytes[lo..hi]);
    return p.len;
}

noinline fn many(bytes: []u8, lo: usize) u8 {
    const p: [*]align(4) u8 = @alignCast(bytes[lo..].ptr);
    return p[0];
}

noinline fn fromArray(bytes: []u8) u8 {
    const p: []align(4) u8 = @alignCast(bytes[1..5]);
    return p[0];
}

const Named = struct { wide: u64, a: [1]u8, b: [1]u8 };
const Tuple = struct { u32, u8, u8 };

noinline fn named(field: *const [1]u8) *const Named {
    return @alignCast(@fieldParentPtr("b", field));
}

noinline fn tuple(field: *const u8) *const Tuple {
    return @alignCast(@fieldParentPtr("2", field));
}

/// Runs `f`, which panics, in a child process.
fn inChild(f: *const fn () void) void {
    const pid = linux.fork();
    if (pid == 0) {
        f();
        rt.exit(0);
    }
    var status: i32 = undefined;
    _ = linux.waitpid(@intCast(pid), &status, 0);
}

fn wrongNamed() void {
    const v: Named = .{ .wide = 0, .a = .{3}, .b = .{17} };
    rt.printInt(named(&v.a).a[0]);
}

fn wrongTuple() void {
    const v: Tuple = .{ 19, 2, 3 };
    rt.printInt(tuple(&v[1])[0]);
}

fn main() callconv(.c) noreturn {
    const b: []u8 = @ptrCast(array[0..]);
    rt.printInt(slice(b, 4, 8));
    rt.printInt(slice(b, 1, 1));
    rt.printInt(many(b, 4));
    rt.printInt(many(b, 0));
    const v: Named = .{ .wide = 0, .a = .{3}, .b = .{18} };
    rt.printInt(named(&v.b).b[0]);
    inChild(wrongNamed);
    inChild(wrongTuple);
    _ = fromArray(b);
    rt.exit(0);
}
