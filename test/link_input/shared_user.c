/* Reads and writes the shared library's data object PC-relative, as
 * GCC's -fPIE does: the executable copies it, and the library's code,
 * through its alias, uses the copy (build.zig, `addPrograms`). It takes
 * a function's address the same way, which must be the one the library
 * has for it. */
extern int shared_counter, shared_counter_alias;
extern int (*shared_getter(void))(void);
extern int shared_get(void);
extern int shared_twice_v1(int x);
__asm__(".symver shared_twice_v1, shared_twice@SHARED_1");
int c_shared_v1(int x) { return shared_twice_v1(x); }
int c_shared(void) { shared_counter += 100; return shared_get(); }
int c_shared_alias(void) { return shared_counter_alias; }
int c_shared_same(void) { return shared_getter() == shared_get; }
