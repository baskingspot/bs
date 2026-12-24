/* main.zig's calls, for upstream's linker on aarch64-linux: a C program takes
 * upstream 0.1 s, and one of Zig with std 4 s of LLVM. */
#include <stdio.h>
unsigned bs_add(unsigned a, unsigned b);
unsigned bs_call_c(unsigned x);
unsigned char bs_overflow(unsigned char x);
extern unsigned long shared;
unsigned c_twice(unsigned x) { return 2 * x; }
int main(int argc, char **argv) {
    if (argc > 1) bs_overflow(10);
    unsigned sum = bs_add(5, 1);
    unsigned long data = shared;
    printf("%u %lu %u\n", sum, data, bs_call_c(20));
    return 0;
}
