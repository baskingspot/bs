// MachOInput's test input (src/link/MachOInput.zig): a static function, a
// constructor, a GOT load of a variable another object defines, a global
// absolute symbol, and pointers with a tag in the top byte, as Clang marks a
// type_info's name, and with a negative offset.
extern int second;
__attribute__((noinline)) static int helper(int x) { return x * 3; }
__attribute__((constructor)) static void init(void) { second += 1; }
int read_second(void) { return helper(second); }
__asm__(".globl _macho_abs\n.set _macho_abs, 0x1234");
__asm__(".section __DATA,__const\n.p2align 3\n.globl _tagged\n_tagged:\n"
        ".quad _read_second + 0x8000000000000004\n.quad _read_second - 8\n.text");
