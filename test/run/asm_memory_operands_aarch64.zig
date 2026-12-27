//! exit: 0
//! stderr: "{ 100, 1111, 5, 7000, 1009, 107 }\n9 50\n"
//! targets: aarch64-macos aarch64-linux
//! Operands with an "m" constraint, which the template takes as `[xN]`:
//! inputs that were in registers, behind a pointer, passed by reference
//! and constant, next to operands of each other kind, and outputs, which
//! it writes in place.
const std = @import("std");

const S = extern struct { a: u64, b: u64, c: u64 };

noinline fn inputs(p: [*]const u64, k: u64, s: S, pin: u64) [6]u64 {
    var out: [6]u64 = undefined;
    out[0] = asm ("ldr %[r], %[k]"
        : [r] "=r" (-> u64),
        : [k] "m" (k),
    );
    out[1] = asm (
        \\ldr %[r], %[k]
        \\ldr x9, %[m]
        \\add %[r], %[r], x9
        \\add %[r], %[r], %[q]
        : [r] "=&r" (-> u64),
        : [k] "m" (p[1]),
          [m] "m" (k),
          [q] "r" (pin),
        : .{ .x9 = true });
    out[2] = asm ("ldr %[r], %[s]"
        : [r] "=r" (-> u64),
        : [s] "m" (s),
    );
    out[3] = asm (
        \\ldr x0, %[b]
        \\ldr x1, %[c]
        \\mul x0, x0, x1
        : [r] "={x0}" (-> u64),
        : [b] "m" (p[0]),
          [c] "m" (@as(u64, 1000)),
          [d] "{x16}" (k),
        : .{ .x1 = true });
    // SIMD operands are loaded between the memory one and its address.
    out[4] = asm (
        \\ldr d31, %[f]
        \\fadd d31, d31, %[g:d]
        \\fcvtzs %[r], d31
        : [r] "=r" (-> u64),
        : [f] "m" (@as(f64, @floatFromInt(pin))),
          [g] "w" (@as(f64, @floatFromInt(s.c))),
        : .{ .v31 = true });
    out[5] = asm (
        \\ldp %[r], x9, %[s]
        \\add %[r], %[r], x9
        \\add %[r], %[r], #96
        : [r] "=&r" (-> u64),
        : [s] "m" (s),
        : .{ .x9 = true });
    return out;
}

pub fn main() void {
    const xs = [_]u64{ 7, 11 };
    std.debug.print("{any}\n", .{inputs(&xs, 100, .{ .a = 5, .b = 6, .c = 9 }, 1000)});
    var stored: u64 = 0;
    var counted: u64 = 2;
    asm volatile (
        \\str %[v], %[m]
        \\ldr x9, %[n]
        \\add x9, x9, #48
        \\str x9, %[n]
        : [m] "=m" (stored),
          [n] "+m" (counted),
        : [v] "r" (xs[0] + 2),
        : .{ .x9 = true });
    std.debug.print("{d} {d}\n", .{ stored, counted });
}
