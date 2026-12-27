//! exit: 0
//! stderr: "{ 100, 1111, 5, 7000, 6, 1217 }\n1f80\n"
//! targets: x86_64-linux
//! Operands with an "m" constraint, which the template takes as memory
//! (mpy6a's `clflush %[addr]`): inputs that were in registers, behind a
//! pointer, passed by reference and constant, next to operands that take
//! every scratch register, and outputs, which it writes in place.
const std = @import("std");

const S = extern struct { a: u64, b: u64, c: u64 };

noinline fn inputs(p: [*]const u64, k: u64, s: S, pin: u64) [6]u64 {
    var out: [6]u64 = undefined;
    out[0] = asm ("movq %[k], %[r]"
        : [r] "=r" (-> u64),
        : [k] "m" (k),
    );
    out[1] = asm ("movq %[k], %[r]\n addq %[m], %[r]\n addq %[q], %[r]"
        : [r] "=&r" (-> u64),
        : [k] "m" (p[1]),
          [m] "m" (k),
          [q] "r" (pin),
    );
    out[2] = asm ("movq %[s], %[r]"
        : [r] "=r" (-> u64),
        : [s] "m" (s),
    );
    out[3] = asm ("movq %[b], %%rax\n imulq %[c], %%rax"
        : [r] "={rax}" (-> u64),
        : [b] "m" (p[0]),
          [c] "m" (@as(u64, 1000)),
          [d] "{rdi}" (k),
    );
    out[4] = asm ("movq %[f], %[r]\n subq %[g], %[r]\n shrq $52, %[r]"
        : [r] "=&r" (-> u64),
        : [f] "m" (@as(f64, @floatFromInt(pin))),
          [g] "m" (@as(f64, @floatFromInt(s.c))),
    );
    // The clobbers leave the output's address a register that values live in.
    var sum = s.b;
    asm volatile ("movq %[k], %%rax\n addq %[m], %%rax\n addq %%rax, %[o]"
        : [o] "+m" (sum),
        : [k] "m" (k),
          [m] "m" (p[1]),
        : .{ .rax = true, .rcx = true, .rdx = true, .rsi = true, .rdi = true, .r8 = true, .r9 = true, .r10 = true, .r11 = true, .memory = true });
    out[5] = sum + k + pin;
    return out;
}

pub fn main() void {
    const xs = [_]u64{ 7, 11 };
    std.debug.print("{any}\n", .{inputs(&xs, 100, .{ .a = 5, .b = 6, .c = 9 }, 1000)});
    var mxcsr: u32 = 0;
    asm volatile ("stmxcsr %[m]"
        : [m] "=m" (mxcsr),
    );
    std.debug.print("{x}\n", .{mxcsr});
}
