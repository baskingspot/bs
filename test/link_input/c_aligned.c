// Structs aligned to more than a call aligns the stack to. The callee may use
// the alignment of an argument's memory and of its result's, so C checks both.
typedef struct { _Alignas(32) long a; long b[4]; } A32;
typedef struct { _Alignas(64) long a; } A64;

A64 c_aligned(A32 a, long b) {
    A64 r;
    r.a = (unsigned long)&a % 32 || (unsigned long)&r % 64 ? -1 : a.a + a.b[3] + b;
    return r;
}

A64 zig_aligned(A32 a, long b);

long c_check(void) {
    A32 a = { 1, { 0, 0, 0, 2 } };
    return zig_aligned(a, 3).a;
}

long c_last(long a, long b, long c, long d, long e, long f, long g, long h, long i, A32 last) {
    return a + b + c + d + e + f + g + h + i + last.a + last.b[3];
}
