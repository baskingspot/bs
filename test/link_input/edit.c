/* The object that src/compile_tests/edits.zig changes between builds:
 * CODE, MOVED and HELPER each make another version of it. */
int c_pad = 1;
#ifdef MOVED
int c_w = 3;
__thread int c_tls0 = 1;
#endif
int c_y = 7;
/* A section whose bounds the program reads, and which grows. */
#ifdef MOVED
__attribute__((section("edit_set"), used)) static int c_set[3] = {1, 2, 3};
#else
__attribute__((section("edit_set"), used)) static int c_set[2] = {1, 2};
#endif
__thread int c_tls = 5;
const char c_msg[] = "extern data";
double fmod(double a, double b);
long c_fn(long x) {
#ifdef HELPER
    return (long)fmod(x, 4);
#elif defined(CODE)
    return x + 2;
#else
    return x + 1;
#endif
}
long c_other(long x) { return x; }
