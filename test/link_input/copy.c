/* Reads glibc's data PC-relative, as GCC's -fPIE does, which needs copy
 * relocations (build.zig, `addPrograms`), and a thread-local by its offset
 * from the thread pointer, on aarch64 one of 32 bits. */
#include <stdio.h>
extern char **environ;
static __thread int calls = 0x12345;
void *c_stdout_addr(void) { return (void *)&stdout; }
int c_copy_test(void) {
    fputs("via stdout\n", stdout);
    fflush(stdout);
    if (++calls != 0x12346) return 0;
    return environ != 0 && environ[0] != 0;
}
