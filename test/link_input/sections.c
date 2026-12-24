/* Fills sections that sections_main.zig fills too, and reads the bounds
 * the linker gives one (build.zig, `addPrograms`). */
int order;
__attribute__((constructor(200))) static void early(void) { order = order * 10 + 2; }
__attribute__((constructor)) static void third(void) { order = order * 10 + 3; }
__attribute__((section("entries"), used)) static const int c1 = 1000;
__attribute__((section("entries"), used)) static const int c2 = 1000;
extern const int __start_entries[], __stop_entries[];
int c_sum(void) {
    int sum = 0;
    for (const int *p = __start_entries; p < __stop_entries; p++) sum += *p;
    return sum;
}
/* Whether the linker's symbols for the image bound what they name. */
extern const char __ehdr_start[], etext[], edata[], __bss_start[], end[];
/* Whether _DYNAMIC is where PT_DYNAMIC says, or null in a static program. */
extern const char _DYNAMIC[] __attribute__((weak));
static int dynamic(void) {
    const char *ph = __ehdr_start + *(const long *)(__ehdr_start + 32);
    for (int n = *(const unsigned short *)(__ehdr_start + 56); n > 0; n--, ph += 56)
        if (*(const int *)ph == 2) return _DYNAMIC == (const char *)*(const long *)(ph + 16);
    return !_DYNAMIC;
}
int image_bounds(void) {
    static int data = 1;
    const char *volatile code = (const char *)image_bounds, *volatile zero = (const char *)&order, *volatile word = (const char *)&data;
    return dynamic() && __ehdr_start[1] == 'E' && code > __ehdr_start && code < etext && word >= etext && word < edata && zero >= __bss_start && zero < end;
}
