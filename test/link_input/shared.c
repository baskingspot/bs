/* A shared library that bs's executables import from (build.zig,
 * `addPrograms`): versioned functions, and a data object with an
 * alias that the library's own code uses. */
int shared_counter = 41;
extern int shared_counter_alias __attribute__((alias("shared_counter")));
int shared_get(void) { return ++shared_counter_alias; }
int (*shared_getter(void))(void) { return shared_get; }
/* shared_twice, and what it was in the version before. */
int shared_new(int x) { return 2 * x; }
int shared_old(int x) { return 3 * x; }
__asm__(".symver shared_new, shared_twice@@SHARED_2\n.symver shared_old, shared_twice@SHARED_1");
