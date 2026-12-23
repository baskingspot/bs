/* Who defines hook, whose weak and strong definitions different objects
 * have (src/compile_tests.zig): each define makes one of the objects. */
#ifdef OPTIONAL
extern unsigned char hook(void) __attribute__((weak));
unsigned char (*slot)(void) = hook;
unsigned char probe(void) { return slot != hook ? 99 : hook ? hook() : 7; }
#elif defined(REQUIRED)
unsigned char hook(void);
unsigned char probe(void) { return hook(); }
#elif defined(WEAK)
__attribute__((weak)) unsigned char hook(void) { return 11; }
#else
unsigned char hook(void) { return 31; }
#endif
