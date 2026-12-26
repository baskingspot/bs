// What a C++ object for macOS can hold: thread-locals, literals, a common
// symbol, a weak function, a constructor, unwind entries with a personality
// and an LSDA, and an FDE for a frame that compact unwind cannot say.
// src/link/MachOInput.zig damages the object.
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
__asm__(".comm _common,16,3\n.globl _frame\n.p2align 2\n_frame:\n.cfi_startproc\n"
        "sub sp, sp, #32\n.cfi_def_cfa_offset 32\nstr x20, [sp, #8]\n.cfi_offset x20, -24\n"
        "adrp x0, _common@GOTPAGE\nldr x0, [x0, _common@GOTPAGEOFF]\nldr x20, [sp, #8]\n"
        "add sp, sp, #32\nret\n.cfi_endproc");
