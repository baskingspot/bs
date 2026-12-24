/* Reads and writes the shared library's data object PC-relative, as
 * GCC's -fPIE does: the executable copies it, and the library's code,
 * through its alias, uses the copy (build.zig, `addPrograms`). */
extern int shared_counter;
extern int shared_get(void);
extern int shared_twice_v1(int x);
__asm__(".symver shared_twice_v1, shared_twice@SHARED_1");
int c_shared_v1(int x) { return shared_twice_v1(x); }
int c_shared(void) { shared_counter += 100; return shared_get(); }
