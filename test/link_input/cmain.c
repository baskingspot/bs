// An executable of C only: bs's start code calls this main, and the
// 128-bit division is compiler_rt's __udivti3.
#include <stdio.h>
#include <stdlib.h>
#ifdef OLD_START
// As glibc before 2.34, which leaves the executable's constructors to `init`.
extern char **environ;
static int constructed;
__attribute__((constructor)) static void construct(int argc) { constructed = argc; }
void __libc_start_main(int (*main)(int, char **, char **), int argc, char **argv, void (*init)(int, char **, char **)) {
    if (init) init(argc, argv, environ);
    if (constructed != argc) puts("no constructor ran");
    exit(main(argc, argv, environ));
}
#endif
int main(int argc, char **argv) {
    unsigned __int128 a = (unsigned __int128)strtoul(argv[1], 0, 10) << 70;
    printf("argc=%d q=%llu\n", argc, (unsigned long long)(a / 12345));
    return 7;
}
