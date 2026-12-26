//! exit: 0
//! stdout: "same\n"
//! A type that two creators name differently (it captures nothing that
//! tells them apart) is named after the least creator by key, not the
//! first, so that the name does not depend on analysis order. Its name is
//! read before the second creator makes it (`F(u8).S` has the lesser key,
//! so the name changes after the read): the build is redone with the
//! final names pinned, and both reads see the same name, as upstream's,
//! which are its first creator's.
//! `F(F(u8))` may be `F(u8)`, which is then not named after itself, and of
//! `F(G(u8))` and `G(F(u8))` each may be named after the other (ray).
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

fn F(comptime T: type) type {
    return struct {
        const S = struct {};
        const t: T = 0;
    };
}

const early = @typeName(F(u16).S);
const late = blk: {
    _ = F(u8);
    break :blk @typeName(F(u8).S);
};

/// Its functions differ for each `n`, and so does which name has the least key.
fn Pair(comptime n: u8) type {
    return struct {
        fn F(comptime T: type) type {
            _ = T;
            return struct {
                const id = n;
            };
        }
        fn G(comptime T: type) type {
            _ = T;
            return struct {
                const id = n;
            };
        }
    };
}

fn main() callconv(.c) noreturn {
    rt.print(if (eql(early, late)) "same\n" else "different\n");
    inline for (0..8) |n| {
        const P = Pair(n);
        if (!endsWith(@typeName(P.F(P.F(u8))), ").F(u8)")) rt.exit(1);
        const Q = Pair(n + 8);
        if (Q.F(Q.G(u8)) != Q.F(u8) or Q.G(Q.F(u8)) != Q.G(u8)) rt.exit(2);
        if (@typeName(Q.F(u8)).len > 100 or @typeName(Q.G(u8)).len > 100) rt.exit(3);
    }
    rt.exit(0);
}

fn eql(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (x != y) return false;
    return true;
}

fn endsWith(a: []const u8, end: []const u8) bool {
    return a.len >= end.len and eql(a[a.len - end.len ..], end);
}
