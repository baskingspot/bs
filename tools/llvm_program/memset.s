# Freestanding SysV memset for compiler-generated calls, including Zig's
# initialization of aggregate defaults. The ABI guarantees DF is clear.
.text
.globl memset
.type memset, @function
memset:
    mov %rdi, %r8
    mov %rdx, %rcx
    mov %esi, %eax
    rep stosb
    mov %r8, %rax
    ret
.size memset, .-memset
.section .note.GNU-stack,"",@progbits
