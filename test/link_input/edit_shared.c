/* The shared library that src/compile_tests/edits.zig changes: CODE and
 * GONE each make another version of it. */
int shared_get(void) { return 40; }
#ifndef GONE
#ifdef CODE
int shared_twice(int x) { return x + x + 1; }
#else
int shared_twice(int x) { return 2 * x; }
#endif
#endif
