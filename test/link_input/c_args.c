// C arguments that need more than 8-byte alignment or two registers, passed
// both ways between C and c_args.zig. bs's callers and callees could agree on
// a wrong place, so one side of each call is Clang's.
#include <stdarg.h>

typedef struct { _Alignas(16) long a; } A16;
typedef struct { _Alignas(32) long a; } A32;
typedef struct { _Alignas(64) long a; } A64;
// The inner union is in memory, and so the outer one, though its other member
// makes both eightbytes integers.
typedef union { struct { long a; _Bool b; } pair; union { long double x; short y; } wide; } Nested;

extern long zig_fixed(long, long, long, long, long, long, long, A32, long, A64);
extern long zig_variadic(int, ...);
extern long zig_split(__int128, __int128, long, __int128, A16);
extern long zig_nested(Nested, long);
extern int zig_calls_c(void);

long c_fixed(long a, long b, long c, long d, long e, long f, long g, A32 h, long i, A64 j) {
    return a + b + c + d + e + f + 10 * g + 100 * h.a + 1000 * i + 10000 * j.a;
}

long c_variadic(int n, ...) {
    va_list ap;
    va_start(ap, n);
    long sum = 0;
    while (n--) {
        sum += va_arg(ap, long);
        sum += 10 * va_arg(ap, A32).a;
        sum += 100 * va_arg(ap, A64).a;
    }
    va_end(ap);
    return sum;
}

// `d` does not fit the one register left, which `e` then gets.
long c_split(__int128 a, __int128 b, long c, __int128 d, A16 e) {
    return a + b + c + 10 * (long)d + 100 * e.a;
}

long c_nested(Nested a, long b) {
    return a.pair.a + 10 * a.pair.b + 100 * b;
}

__attribute__((noinline)) static int c_calls_zig(void) {
    A16 a = { 5 };
    A32 b = { 2 };
    A64 c = { 3 };
    if (zig_fixed(0, 0, 0, 0, 0, 1, 1, b, 4, c) != 34211) return 1;
    if (zig_variadic(2, 1L, b, c, 4L, b, c) != 645) return 2;
    if (zig_split(1, 0, 1, 3, a) != 532) return 3;
    Nested d = { { 2, 1 } };
    if (zig_nested(d, 4) != 412) return 7;
    return 0;
}

// Moves the stack by `below` bytes, because an address that is only aligned to
// 16 is right some of the time. Clang misplaces such arguments itself in a
// function that calls alloca, so this one passes none.
__attribute__((noinline)) static int at(int below) {
    volatile char *space = __builtin_alloca(below);
    space[0] = 0;
    int failed = c_calls_zig();
    return failed ? failed : zig_calls_c();
}

int c_check(void) {
    for (int below = 16; below <= 64; below += 16) {
        int failed = at(below);
        if (failed) return failed;
    }
    return 42;
}
