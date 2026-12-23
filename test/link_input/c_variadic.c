#include <stdarg.h>
extern int va_sum(int, ...);
// Check AL before the C prologue can overwrite it. The last
// stack argument leaves 32 there if the caller forgets.
__attribute__((naked)) int observe(int n, ...) {
    __asm__("test %al, %al; jz check_args; ud2");
}
__attribute__((no_stack_protector, used))
static int check_args(int n, ...) {
    va_list ap;
    va_start(ap, n);
    if (n != 7 || va_arg(ap, int) != -3) return 1;
    for (unsigned i = 2; i <= 16; i *= 2) if (va_arg(ap, int) != (int)i) return 2;
    int *p = va_arg(ap, int *);
    if (va_arg(ap, int) != 32) return 3;
    va_end(ap);
    if (va_sum(-1, p) != 11) return 4;
    return va_sum(6, -2, 3, 5, 7, 8, 10, p);
}
