# Freestanding SysV helpers for calls introduced by the optimizer.
.text
.globl memcpy
.type memcpy, @function
memcpy:
    mov %rdi, %rax
    mov %rdx, %rcx
    rep movsb
    ret
.size memcpy, .-memcpy

.globl strlen
.type strlen, @function
strlen:
    xor %eax, %eax
1:
    cmpb $0, (%rdi,%rax)
    je 2f
    inc %rax
    jmp 1b
2:
    ret
.size strlen, .-strlen
.section .note.GNU-stack,"",@progbits
