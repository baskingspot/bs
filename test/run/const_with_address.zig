//! exit: 0
//! A constant that holds an address is writable, as upstream links it: std's
//! `Io.Reader.discardRemaining` stores to the constant that
//! `Io.Reader.ending` points to, for an HTTP request without a body (zigcord).
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

const Reader = struct { vtable: *const [2]u8, seek: usize, end: usize };
const ending_instance: Reader = .{ .vtable = &.{ 1, 2 }, .seek = 0, .end = 0 };
const ending: *Reader = @constCast(&ending_instance);

noinline fn discard(r: *Reader) usize {
    r.seek = r.end;
    return r.seek + r.vtable[1];
}

fn main() callconv(.c) noreturn {
    rt.exit(if (discard(ending) == 2) 0 else 1);
}
