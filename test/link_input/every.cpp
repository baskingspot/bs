// What a C++ object for aarch64 can hold: thread-locals, literals, a common
// symbol, a weak function, a constructor, unwind entries with a personality
// and an LSDA, and an FDE for a frame that compact unwind cannot say.
// src/link/MachOInput.zig and src/link/ElfInput.zig damage the object.
__thread int tls = 3;
static __thread int zeroed_tls;
extern __thread int tls;
static int zeroed[9];
int data = 4;
const char *text = "hello";
extern "C" int external(int);
extern "C" __attribute__((weak)) int weak_import(void);
struct Guard {
    ~Guard();
};
Guard::~Guard() { zeroed[data] = 1; }
template <class T> T twice(T x) { return x * 2.5; }
__attribute__((constructor)) static void init(void) { zeroed_tls = data; }
int run(int x) {
    Guard g;
    try {
        if (x) throw x;
        return external(tls + zeroed_tls + zeroed[x]) + (weak_import ? weak_import() : 0);
    } catch (int e) {
        return twice<double>(e) + text[0];
    }
}
#ifdef __APPLE__
#define COMMON ".comm _common,16,3"
#define GOT(x) x "@GOTPAGE"
#define GOT_LO(x) x "@GOTPAGEOFF"
#else
#define COMMON ".comm _common,16,8"
#define GOT(x) ":got:" x
#define GOT_LO(x) ":got_lo12:" x
#endif
__asm__(COMMON "\n.globl _frame\n.p2align 2\n_frame:\n.cfi_startproc\n"
        "sub sp, sp, #32\n.cfi_def_cfa_offset 32\nstr x20, [sp, #8]\n.cfi_offset x20, -24\n"
        "adrp x0, " GOT("_common") "\nldr x0, [x0, " GOT_LO("_common") "]\nldr x20, [sp, #8]\n"
        "add sp, sp, #32\nret\n.cfi_endproc");
